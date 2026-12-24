# Lesson 8: Counters

A list of topics usually shows two numbers next to each title: how many posts it
has, and how many times it has been viewed. They look alike, but they need opposite
treatment.

In this lesson you count both, and decide for each one what it would cost to be
wrong.

Start in the project from [lesson 7](07-presence.md).

## Two numbers

| | Posts | Views |
| --- | --- | --- |
| Changes | When someone writes | Every time anyone looks |
| If it is wrong | People see "3 posts" above four posts | Nobody can tell |
| So it should be | Always right | Cheap |

A number that anyone can check has to be exact. A number that nobody can check may
be a few seconds late, and may even lose a little when something crashes.

It is tempting to treat both in the same way because both are "counters". If you put
the number of posts in the cheap one, a crash would one day leave a topic that
claims to have no posts. If you put the views in the exact one, every reader would
have to wait in line for the board server.

## Posts: count with the change

The board already changes the topic whenever someone posts, to set `last_post_id`.
The count goes in the same place. Edit `lib/elxrbb/board/topic.ex`:

```diff file=lib/elxrbb/board/topic.ex
@@ -3,13 +3,25 @@
   A thread of posts inside a forum.
 
   `:last_post_id` is kept on the topic so a forum page can put busy topics first
-  without looking at every post. `ElxrBB.Board` updates it with each new post.
+  without looking at every post. `:post_count` is the number of posts that are not
+  deleted. `ElxrBB.Board` updates both together with the posts, so they are always
+  right. `:view_count` arrives in batches and may be a few seconds behind.
   """
 
   alias ElxrBB.Board.{Slug, Validation}
 
   @enforce_keys [:title, :slug]
-  defstruct [:id, :forum_id, :user_id, :title, :slug, :last_post_id, :inserted_at]
+  defstruct [
+    :id,
+    :forum_id,
+    :user_id,
+    :title,
+    :slug,
+    :last_post_id,
+    :inserted_at,
+    post_count: 0,
+    view_count: 0
+  ]
 
   @type t :: %__MODULE__{
           id: pos_integer() | nil,
@@ -18,7 +30,9 @@
           title: String.t(),
           slug: String.t(),
           last_post_id: pos_integer() | nil,
-          inserted_at: DateTime.t() | nil
+          inserted_at: DateTime.t() | nil,
+          post_count: non_neg_integer(),
+          view_count: non_neg_integer()
         }
 
   @doc "Validates `attrs` and builds a topic, deriving the slug from the title."
```

`defstruct` can mix names with defaults, but the ones without a default have to come
first.

Now edit `lib/elxrbb/board.ex`:

```diff file=lib/elxrbb/board.ex
@@ -85,7 +85,7 @@
          {:ok, post} <- Post.new(attrs) do
       {topic, board} = insert(board, %{topic | forum_id: forum_id, user_id: user_id})
       {post, board} = add_post(board, topic, user_id, post)
-      topic = %{topic | last_post_id: post.id}
+      {:ok, topic} = fetch_topic(board, post.topic_id)
       {:ok, topic, announce(board, :topic_started, user_id, topic)}
     end
   end
@@ -123,12 +123,34 @@
   def delete_post(board, post_id, user_id) do
     with {:ok, post} <- fetch_live_post(board, post_id),
          :ok <- ensure_author(post, user_id) do
-      board = put(board, Post.delete(post))
+      topic = Map.fetch!(board.topics, post.topic_id)
+
+      board =
+        board
+        |> put(Post.delete(post))
+        |> put(%{topic | post_count: topic.post_count - 1})
+
       {:ok, post} = fetch_post(board, post_id)
       {:ok, post, announce(board, :post_deleted, user_id, post)}
     end
   end
 
+  @doc """
+  Adds views to topics. `counts` maps the id of each topic to a number.
+
+  Topics that do not exist are skipped. This is not an event: nobody did anything
+  that another part of the forum should react to.
+  """
+  @spec add_views(t(), %{id() => pos_integer()}) :: t()
+  def add_views(board, counts) do
+    Enum.reduce(counts, board, fn {topic_id, count}, board ->
+      case fetch_topic(board, topic_id) do
+        {:ok, topic} -> put(board, %{topic | view_count: topic.view_count + count})
+        {:error, _reason} -> board
+      end
+    end)
+  end
+
   @spec fetch_user(t(), id()) :: {:ok, User.t()} | not_found()
   def fetch_user(board, id), do: fetch(board.users, :user, id)
 
@@ -222,7 +244,8 @@
 
   defp add_post(board, topic, user_id, post) do
     {post, board} = insert(board, %{post | topic_id: topic.id, user_id: user_id})
-    {post, put(board, %{topic | last_post_id: post.id})}
+    topic = %{topic | last_post_id: post.id, post_count: topic.post_count + 1}
+    {post, put(board, topic)}
   end
 
   defp fetch_live_post(board, id) do
```

The new post and the new count are part of one change. The store saves them in one
step, and a crash can lose both or neither. They cannot disagree.

There is one more function here, `add_views`. It takes a whole batch: a map such as
`%{12 => 340, 15 => 8}`, which means 340 more views for topic 12 and 8 more for
topic 15.

## Views: count now, save later

A thousand people open the same topic. You would like to write to the board once.
The way to do that is to add the views up somewhere cheap, and save the total every
few seconds.

ETS can add to a number in a single step. **`:ets.update_counter`** reads the
number, adds to it and stores the result, and nothing can come in between. That
property is called **atomic**. Compare it with doing it yourself:

1. Read the number: 41.
2. Someone else reads it too: 41.
3. You write 42.
4. They write 42.

Two views, and the number went up by one. It is the problem from the end of lesson 2
again. In lesson 3 you solved it by sending everything through one process. Here you
do not need to, because ETS does the one thing that you want in a single step.

Create `lib/elxrbb/board/views.ex`:

```elixir file=lib/elxrbb/board/views.ex
defmodule ElxrBB.Board.Views do
  @moduledoc """
  Counts how often topics are viewed, without a write to the board for each view.

  Views are added up in an ETS table. Every few seconds the totals go to the board as
  one change. A crash loses the views since the last time, and nothing else.
  """

  use GenServer

  alias ElxrBB.Board.Server

  @interval 10_000

  @doc """
  Starts counting for the board named by `:board`.

  `:name` names both the process and its table. `:interval` is the time between
  saves, in milliseconds.
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.fetch!(opts, :name))
  end

  @doc """
  Counts one view of a topic. Runs in the process that calls it, and always returns
  `:ok`: a page must not fail because its view could not be counted.
  """
  @spec add(atom(), pos_integer()) :: :ok
  def add(name \\ __MODULE__, topic_id) when is_integer(topic_id) do
    :ets.update_counter(name, topic_id, 1, {topic_id, 0})
    :ok
  rescue
    # The table is missing while this process restarts.
    ArgumentError -> :ok
  end

  @doc "Saves the views counted so far, without waiting for the next time."
  @spec flush(atom()) :: :ok
  def flush(name \\ __MODULE__), do: GenServer.call(name, :flush)

  @impl true
  def init(opts) do
    # Without this, a supervisor's request to stop would end the process at once,
    # and terminate/2 would not run.
    Process.flag(:trap_exit, true)

    name = Keyword.fetch!(opts, :name)
    :ets.new(name, [:named_table, :public, write_concurrency: true])

    state = %{
      table: name,
      board: Keyword.fetch!(opts, :board),
      interval: Keyword.get(opts, :interval, @interval)
    }

    schedule(state)
    {:ok, state}
  end

  @impl true
  def handle_call(:flush, _from, state) do
    save(state)
    {:reply, :ok, state}
  end

  @impl true
  def handle_info(:flush, state) do
    save(state)
    schedule(state)
    {:noreply, state}
  end

  @impl true
  def terminate(_reason, state), do: save(state)

  defp schedule(state), do: Process.send_after(self(), :flush, state.interval)

  # take/2 reads a row and removes it in one step. A view that arrives after that
  # starts a new row, so none is lost in between.
  defp save(state) do
    counts =
      for {topic_id, _} <- :ets.tab2list(state.table),
          {^topic_id, count} <- :ets.take(state.table, topic_id),
          into: %{},
          do: {topic_id, count}

    if counts != %{}, do: Server.add_views(state.board, counts), else: :ok
  end
end
```

Take it one part at a time.

### Adding a view

`add` runs in the process of whoever is looking at the page. It sends no message and
waits for nobody. `{topic_id, 0}` is the row to start from if there is none yet.
`write_concurrency: true` tunes the table for many writers.

`add` also does something that lesson 4 warned you about: it **rescues** an error.
`rescue` catches an exception, and here it ignores it. The rule was to let a process
crash when it meets something that you did not expect. But this case is expected. If
the counting process is restarting, the table is missing for a moment. The process
that would crash is not the one with the problem. It is some visitor's page, and a
view is not worth a broken page.

Keep a `rescue` as narrow as this one. It covers one line, names one kind of error,
and a comment says when it happens.

### Saving the total

`Process.send_after` sends a message after a delay. The process sends one to itself,
handles it in `handle_info`, and then schedules the next one. This is the usual way
to do something every few seconds.

`save` has to empty the table while others are still adding to it. Reading a row and
then deleting it would lose any view that arrived between the two. `:ets.take` does
both in one step.

### Stopping politely

When you deploy a new version, the old one is asked to stop. The last few seconds of
views would be lost each time. **`terminate`** is a callback that runs as a GenServer
stops, so it can save them.

A supervisor stops a child by sending it an **exit signal**, and by default a process
that gets one ends at once. `Process.flag(:trap_exit, true)` asks for the signal to
arrive as a message instead. GenServer then calls `terminate` before it ends.

A supervisor stops its children from the last to the first. `Views` comes after the
server in the list, so the server is still there to receive the final batch.

Never rely on `terminate` for anything important. It does not run when a process is
killed or when the machine loses power. It is right for this, because the worst that
can happen is that ten seconds of views are missing.

## Connect them

Edit `lib/elxrbb/board/server.ex`:

```diff file=lib/elxrbb/board/server.ex
@@ -60,6 +60,12 @@
     GenServer.call(name, {:delete_post, post_id, user_id})
   end
 
+  @doc "Adds views to topics. `counts` maps the id of each topic to a number."
+  @spec add_views(name(), %{Board.id() => pos_integer()}) :: :ok
+  def add_views(name, counts) when is_map(counts) do
+    GenServer.call(name, {:add_views, counts})
+  end
+
   ## Reading: these also run in the process that asks, and skip the server.
 
   @spec fetch_user(name(), Board.id()) :: {:ok, User.t()} | Board.not_found()
@@ -133,17 +139,22 @@
     state.board |> Board.delete_post(post_id, user_id) |> keep(state)
   end
 
+  def handle_call({:add_views, counts}, _from, state) do
+    {:reply, :ok, save(state, Board.add_views(state.board, counts))}
+  end
+
   # A change that worked is saved before anyone hears about it, so whoever does can
   # read it straight away. One that failed leaves everything alone.
-  defp keep({:ok, record, board}, state) do
+  defp keep({:ok, record, board}, state), do: {:reply, {:ok, record}, save(state, board)}
+  defp keep({:error, reason}, state), do: {:reply, {:error, reason}, state}
+
+  defp save(state, board) do
     {changes, board} = Board.take_changes(board)
     {events, board} = Board.take_events(board)
 
     :ok = Store.put(state.table, changes)
     Enum.each(events, &Events.publish(state.table, &1))
 
-    {:reply, {:ok, record}, %{state | board: board}}
+    %{state | board: board}
   end
-
-  defp keep({:error, reason}, state), do: {:reply, {:error, reason}, state}
 end
```

Saving is now in a function of its own, because a batch of views has no record to
reply with.

And start the new process, in `lib/elxrbb/application.ex`:

```diff file=lib/elxrbb/application.ex
@@ -15,7 +15,8 @@
       ElxrBB.Events,
       ElxrBB.Presence,
       {ElxrBB.Board.Server, :board},
-      {ElxrBB.Board.Recent, board: :board, name: ElxrBB.Board.Recent}
+      {ElxrBB.Board.Recent, board: :board, name: ElxrBB.Board.Recent},
+      {ElxrBB.Board.Views, board: :board, name: ElxrBB.Board.Views}
     ]
 
     Supervisor.start_link(children, strategy: :rest_for_one, name: ElxrBB.Supervisor)
```

## Use it

Restart `iex -S mix`:

```elixir iex
iex> alias ElxrBB.Board.{Server, Views}
iex> {:ok, ada} = Server.create_user(:board, %{username: "ada"})
iex> {:ok, forum} = Server.create_forum(:board, %{name: "Elixir"})
iex> {:ok, topic} = Server.create_topic(:board, forum.id, ada.id, %{title: "Hello", body: "First"})
iex> tasks = for _ <- 1..1_000, do: Task.async(fn -> Views.add(topic.id) end)
iex> _ = Task.await_many(tasks)
iex> Views.flush()
:ok
iex> {:ok, topic} = Server.fetch_topic(:board, topic.id)
iex> {topic.post_count, topic.view_count}
{1, 1000}
```

A thousand processes each counted a view, and the board had one request to handle.

## Test it

Create `test/elxrbb/board/views_test.exs`:

```elixir file=test/elxrbb/board/views_test.exs
defmodule ElxrBB.Board.ViewsTest do
  use ExUnit.Case, async: true

  alias ElxrBB.Board.{Server, Store, Views}
  alias ElxrBB.Events

  setup %{test: board} do
    views = :"#{board} views"
    start_supervised!({Store, board})
    start_supervised!({Server, board})
    start_supervised!({Views, board: board, name: views})

    {:ok, ada} = Server.create_user(board, %{username: "ada"})
    {:ok, forum} = Server.create_forum(board, %{name: "Elixir"})
    {:ok, topic} = Server.create_topic(board, forum.id, ada.id, %{title: "Hello", body: "First"})

    %{board: board, views: views, topic: topic}
  end

  test "views at the same moment are all counted", context do
    %{board: board, views: views, topic: topic} = context

    1..1_000
    |> Enum.map(fn _ -> Task.async(fn -> Views.add(views, topic.id) end) end)
    |> Task.await_many()

    assert view_count(board, topic) == 0
    Views.flush(views)
    assert view_count(board, topic) == 1_000
  end

  test "views that arrive during a save are not lost", context do
    %{board: board, views: views, topic: topic} = context
    adding = Task.async(fn -> for _ <- 1..20_000, do: Views.add(views, topic.id) end)

    for _ <- 1..50, do: Views.flush(views)
    Task.await(adding)
    Views.flush(views)

    assert view_count(board, topic) == 20_000
  end

  test "the count is saved without being asked", %{board: board, topic: topic} do
    start_supervised!({Views, board: board, name: :"#{board} fast", interval: 10}, id: :fast)
    Views.add(:"#{board} fast", topic.id)
    Process.sleep(200)

    assert view_count(board, topic) == 1
  end

  test "stopping in good order saves what was counted", context do
    %{board: board, views: views, topic: topic} = context
    Views.add(views, topic.id)
    :ok = stop_supervised!(Views)

    assert view_count(board, topic) == 1
    assert Views.add(views, topic.id) == :ok
  end

  test "a topic that does not exist is ignored, and nothing is announced", context do
    %{board: board, views: views, topic: topic} = context
    Events.subscribe(board)
    Views.add(views, topic.id)
    Views.add(views, 999)
    assert Views.flush(views) == :ok

    assert view_count(board, topic) == 1
    refute_receive {:event, _event}, 50
  end

  defp view_count(board, topic) do
    {:ok, topic} = Server.fetch_topic(board, topic.id)
    topic.view_count
  end
end
```

The second test is the one to look at. It adds 20,000 views while another process
keeps emptying the table. Change `:ets.take` to a lookup followed by a delete, and
it can fail, though perhaps not every time. Mistakes in timing are like that, which
is why it is better to use one step than to test two steps well.

Then edit `test/elxrbb/board_test.exs`:

```diff file=test/elxrbb/board_test.exs
@@ -186,4 +186,27 @@
                Board.create_post(board, topic.id, ada.id, %{body: "x", parent_id: post.id})
     end
   end
+
+  test "the post count always equals the number of posts that are not deleted", context do
+    %{board: board, ada: ada, forum: forum} = context
+
+    {:ok, topic, board} =
+      Board.create_topic(board, forum.id, ada.id, %{title: "Hello", body: "First"})
+
+    assert topic.post_count == 1
+
+    # Post ten replies, and delete every third one.
+    board =
+      Enum.reduce(1..10, board, fn n, board ->
+        {:ok, post, board} = Board.create_post(board, topic.id, ada.id, %{body: "Reply #{n}"})
+        if rem(n, 3) == 0, do: elem(Board.delete_post(board, post.id, ada.id), 2), else: board
+      end)
+
+    {:ok, topic} = Board.fetch_topic(board, topic.id)
+
+    assert topic.post_count ==
+             Enum.count(Board.list_posts(board, topic.id), &(&1.deleted_at == nil))
+
+    assert topic.post_count == 8
+  end
 end
```

This test does not check one particular change. It makes a series of them, and then
checks something that must be true whatever happened.

```console run
$ mix check
Result: 62 passed (4 doctests, 58 tests)
```

## What you have built

This is the end of the first part. You have a forum with no framework and no
dependencies:

```text
ElxrBB.Supervisor
├── Store       the table of records; does nothing, so nothing can go wrong
├── Events      who is listening
├── Presence    who is here
├── Server      the board; one change at a time
├── Recent      the latest events
└── Views       views that have not been saved yet
```

Each process is there for a reason that you can name: to put changes in order, to
own a table, or to do something at its own pace. Everything else is plain functions.
If you cannot say why something needs to be a process, it should probably be a
module.

Two things are missing. Nobody can see the forum, and it forgets everything when it
stops. The next part deals with both. Phoenix comes first, and you will find that a
page in Phoenix is a process that subscribes to events, enters a place, and handles
messages. You have already written all of those.

## What to take away

- Ask what a wrong number would cost before you decide how to count.
- Keep an exact count in the same change as the thing that it counts.
- For counts that may lag, add them up in ETS and save the total now and then.
- Reading and then writing is two steps, and something can happen in between. Look
  for one operation that does both.
- `terminate` is a courtesy, not a guarantee.

## Exercises

1. Reloading a page counts as another view. How could you count each user at most
   once an hour? What would you have to remember, and when could you forget it?
2. `view_count` can be ten seconds behind. Add `Views.pending(topic_id)` so that a
   page can show the exact number. Is it worth it?
3. Every batch of views writes to each topic that was viewed. If 50,000 topics were
   viewed in ten seconds, how long would the server be busy? Measure it with
   `:timer.tc`. What would you change?

---

Next: Lesson 9, "Phoenix in front". It is
[planned](00a-outline.md) but not written yet.
