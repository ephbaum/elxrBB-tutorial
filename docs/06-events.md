# Lesson 6: Events

When Bob replies to Ada, more than one part of a forum may care. Ada's page should show
the reply, and the front page has a list of recent activity. Later, Ada should get an
email, and moderators will want a record of who did what.

You could call each of those from the code that saves a reply, but then that code would
have to know about every feature that you ever add. This lesson turns it around: the
board says what happened, and the parts that care listen.

The rest of the application is built on this idea, so it comes before there's a web page
or a database. It's easy to build in now and hard to add later.

Start in the project from [lesson 5](05-threads-edits-and-soft-deletion.md).

## Name what happened

An **event** is a record of something that has happened. Create
`lib/elxrbb/board/event.ex`:

```elixir file=lib/elxrbb/board/event.ex
defmodule ElxrBB.Board.Event do
  @moduledoc """
  Something that happened on a board.

  The type is a fact in the past tense. `:record` is what it happened to, as a
  reader may see it, and `:actor_id` is the user who did it. `:forum_id` and
  `:topic_id` say where it happened, if it happened in one.
  """

  alias ElxrBB.Board

  @enforce_keys [:type, :record, :at]
  defstruct [:type, :record, :at, :actor_id, :forum_id, :topic_id]

  @type type ::
          :user_joined
          | :forum_created
          | :topic_started
          | :reply_posted
          | :post_edited
          | :post_deleted

  @type t :: %__MODULE__{
          type: type(),
          record: Board.board_record(),
          at: DateTime.t(),
          actor_id: Board.id() | nil,
          forum_id: Board.id() | nil,
          topic_id: Board.id() | nil
        }
end
```

Look at the names. `reply_posted` says what a person did, where `post_inserted` would
say what the storage did. Starting a topic also stores a post, but nobody replied to
anything, so it's a single event: `topic_started`. A listener should never have to work
out what people did from which records were touched.

The names are in the past tense because an event is a fact. You can refuse a request,
but an event has already happened.

Every event has the same shape, so a listener that doesn't know a type can still see
when it happened, where, and who did it.

## Let the board announce it

The board already keeps a note of the records that changed. Now it keeps a note of
what happened too. Edit `lib/elxrbb/board.ex`:

```diff file=lib/elxrbb/board.ex
@@ -7,12 +7,13 @@
   board that was passed in is untouched.
 
   A board also remembers which records changed. Whoever saves them elsewhere calls
-  `take_changes/1` to collect them, and `from_records/1` to rebuild the board.
+  `take_changes/1` to collect them, and `from_records/1` to rebuild the board. In the
+  same way, `take_events/1` collects what happened, for whoever announces it.
   """
 
-  alias ElxrBB.Board.{Forum, Post, Topic, User, Validation}
+  alias ElxrBB.Board.{Event, Forum, Post, Topic, User, Validation}
 
-  defstruct next_id: 1, users: %{}, forums: %{}, topics: %{}, posts: %{}, changes: %{}
+  defstruct next_id: 1, users: %{}, forums: %{}, topics: %{}, posts: %{}, changes: %{}, events: []
 
   @type id :: pos_integer()
   @type kind :: :user | :forum | :topic | :post
@@ -22,7 +23,8 @@
           forums: %{id() => Forum.t()},
           topics: %{id() => Topic.t()},
           posts: %{id() => Post.t()},
-          changes: %{id() => board_record()}
+          changes: %{id() => board_record()},
+          events: [Event.t()]
         }
   @type board_record :: User.t() | Forum.t() | Topic.t() | Post.t()
   @type not_found :: {:error, {:not_found, kind()}}
@@ -46,13 +48,17 @@
   @spec take_changes(t()) :: {[board_record()], t()}
   def take_changes(board), do: {Map.values(board.changes), %{board | changes: %{}}}
 
+  @doc "Returns what happened since the last call, oldest first, and forgets it."
+  @spec take_events(t()) :: {[Event.t()], t()}
+  def take_events(board), do: {Enum.reverse(board.events), %{board | events: []}}
+
   @doc "Adds a user. Usernames that differ only by case count as the same name."
   @spec create_user(t(), map()) :: {:ok, User.t(), t()} | invalid()
   def create_user(board, attrs) do
     with {:ok, user} <- User.new(attrs),
          :ok <- ensure_username_free(board, user.username) do
       {user, board} = insert(board, user)
-      {:ok, user, board}
+      {:ok, user, announce(board, :user_joined, user.id, user)}
     end
   end
 
@@ -62,7 +68,7 @@
     with {:ok, forum} <- Forum.new(attrs),
          :ok <- ensure_slug_free(board, forum.slug) do
       {forum, board} = insert(board, forum)
-      {:ok, forum, board}
+      {:ok, forum, announce(board, :forum_created, nil, forum)}
     end
   end
 
@@ -79,7 +85,8 @@
          {:ok, post} <- Post.new(attrs) do
       {topic, board} = insert(board, %{topic | forum_id: forum_id, user_id: user_id})
       {post, board} = add_post(board, topic, user_id, post)
-      {:ok, %{topic | last_post_id: post.id}, board}
+      topic = %{topic | last_post_id: post.id}
+      {:ok, topic, announce(board, :topic_started, user_id, topic)}
     end
   end
 
@@ -96,7 +103,7 @@
          {:ok, post} <- Post.new(attrs),
          :ok <- ensure_parent(board, topic_id, post.parent_id) do
       {post, board} = add_post(board, topic, user_id, post)
-      {:ok, post, board}
+      {:ok, post, announce(board, :reply_posted, user_id, post)}
     end
   end
 
@@ -107,7 +114,7 @@
     with {:ok, post} <- fetch_live_post(board, post_id),
          :ok <- ensure_author(post, user_id),
          {:ok, post} <- Post.edit(post, attrs) do
-      {:ok, post, put(board, post)}
+      {:ok, post, board |> put(post) |> announce(:post_edited, user_id, post)}
     end
   end
 
@@ -116,8 +123,9 @@
   def delete_post(board, post_id, user_id) do
     with {:ok, post} <- fetch_live_post(board, post_id),
          :ok <- ensure_author(post, user_id) do
-      post = Post.delete(post)
-      {:ok, Post.redact(post), put(board, post)}
+      board = put(board, Post.delete(post))
+      {:ok, post} = fetch_post(board, post_id)
+      {:ok, post, announce(board, :post_deleted, user_id, post)}
     end
   end
 
@@ -192,6 +200,26 @@
   defp key(%Topic{}), do: :topics
   defp key(%Post{}), do: :posts
 
+  defp announce(board, type, actor_id, record) do
+    {forum_id, topic_id} = location(board, record)
+
+    event = %Event{
+      type: type,
+      record: record,
+      at: DateTime.utc_now(),
+      actor_id: actor_id,
+      forum_id: forum_id,
+      topic_id: topic_id
+    }
+
+    %{board | events: [event | board.events]}
+  end
+
+  defp location(_board, %User{}), do: {nil, nil}
+  defp location(_board, %Forum{id: id}), do: {id, nil}
+  defp location(_board, %Topic{id: id, forum_id: forum_id}), do: {forum_id, id}
+  defp location(board, %Post{topic_id: id}), do: location(board, Map.fetch!(board.topics, id))
+
   defp add_post(board, topic, user_id, post) do
     {post, board} = insert(board, %{post | topic_id: topic.id, user_id: user_id})
     {post, put(board, %{topic | last_post_id: post.id})}
```

The board doesn't send anything. It only adds events to a list, so it's still plain data
and you can test it without a single process.

`announce` puts each new event at the **front** of the list, and `take_events` turns the
list around. A list is a chain that you hold by its first link, so adding to the front
is quick however long it is, while adding to the end means copying all of it.

`location` finds where something happened. For a post, it looks up the topic and
asks the same question about that.

A deleted post is hidden before it goes into the event. Events travel to every
listener, so the text must not be in there.

## Deliver it

Something has to know who is listening, and Erlang comes with a tool for that. **`:pg`**
(process groups) keeps named groups of processes. A process joins a group, and anyone
can ask who is in it. When a process ends, it's taken out of its groups automatically.

Create `lib/elxrbb/events.ex`:

```elixir file=lib/elxrbb/events.ex
defmodule ElxrBB.Events do
  @moduledoc """
  Tells processes what happens on a board, on every connected node.

  A subscriber receives `{:event, event}`, where `event` is an
  `ElxrBB.Board.Event`. It can listen to a whole board (`:all`), to one forum
  (`{:forum, id}`) or to one topic (`{:topic, id}`).

  Nothing is stored. A process hears only what happens while it is subscribed, so
  subscribe first and read the board second.
  """

  alias ElxrBB.Board.Event

  @type channel :: :all | {:forum, pos_integer()} | {:topic, pos_integer()}

  @doc false
  def child_spec(_arg) do
    %{id: __MODULE__, start: {:pg, :start_link, [__MODULE__]}}
  end

  @doc "Subscribes the calling process. The subscription ends when the process does."
  @spec subscribe(atom(), channel()) :: :ok
  def subscribe(board, channel \\ :all) do
    :pg.join(__MODULE__, {board, channel}, self())
  end

  @spec unsubscribe(atom(), channel()) :: :ok
  def unsubscribe(board, channel \\ :all) do
    _ = :pg.leave(__MODULE__, {board, channel}, self())
    :ok
  end

  @doc "Sends `event` once to each process that listens to any of its channels."
  @spec publish(atom(), Event.t()) :: :ok
  def publish(board, %Event{} = event) do
    event
    |> channels()
    |> Enum.flat_map(&:pg.get_members(__MODULE__, {board, &1}))
    |> Enum.uniq()
    |> Enum.each(&send(&1, {:event, event}))
  end

  defp channels(event) do
    [:all] ++
      if(event.forum_id, do: [{:forum, event.forum_id}], else: []) ++
      if(event.topic_id, do: [{:topic, event.topic_id}], else: [])
  end
end
```

`publish` finds the members of each group and sends each of them an ordinary message.
That's all there is to it. This is **publish and subscribe**, or PubSub, and you may
know it as the observer pattern. The difference is that the subscribers here are
processes, possibly on other machines, and the board holds no references to them.
Phoenix has a library for it, which you'll meet in lesson 9, and by default it's built
on `:pg` too.

A process that listens both to a topic and to the forum around it is in two groups.
`Enum.uniq` makes sure that it gets each event once.

`child_spec` tells a supervisor how to start this module. Until now `use GenServer`
wrote that function for you, but here the process to start is `:pg` itself, so you write
it by hand. `@doc false` leaves it out of the documentation.

Now make the server publish. Edit `lib/elxrbb/board/server.ex`:

```diff file=lib/elxrbb/board/server.ex
@@ -4,7 +4,8 @@
 
   Changes go through the process one at a time, so two people can never change the
   same board at once. The rules are all in `ElxrBB.Board`. Each change is saved in
-  `ElxrBB.Board.Store`, and reading goes straight there without waiting.
+  `ElxrBB.Board.Store`, and reading goes straight there without waiting. Then
+  `ElxrBB.Events` announces it.
 
   One name identifies both the process and its table.
   """
@@ -13,6 +14,7 @@
 
   alias ElxrBB.Board
   alias ElxrBB.Board.{Forum, Post, Store, Topic, User}
+  alias ElxrBB.Events
 
   @type name :: atom()
 
@@ -131,11 +133,14 @@
     state.board |> Board.delete_post(post_id, user_id) |> keep(state)
   end
 
-  # A change that worked is saved before the caller hears about it, so the caller
-  # can read it straight away. One that failed leaves everything alone.
+  # A change that worked is saved before anyone hears about it, so whoever does can
+  # read it straight away. One that failed leaves everything alone.
   defp keep({:ok, record, board}, state) do
     {changes, board} = Board.take_changes(board)
+    {events, board} = Board.take_events(board)
+
     :ok = Store.put(state.table, changes)
+    Enum.each(events, &Events.publish(state.table, &1))
 
     {:reply, {:ok, record}, %{state | board: board}}
   end
```

Save first, then announce. The other way round, a listener could hear about a post, go
to read it, and not find it.

## A feature that nobody has to know about

Here's what this gives you. Suppose the front page needs a list of recent activity.
Create `lib/elxrbb/board/recent.ex`:

```elixir file=lib/elxrbb/board/recent.ex
defmodule ElxrBB.Board.Recent do
  @moduledoc """
  Remembers the latest events on a board, for a "recent activity" list.

  It learns everything from `ElxrBB.Events`. Nothing else knows that it exists.
  """

  use GenServer

  alias ElxrBB.Board.Event
  alias ElxrBB.Events

  @limit 20

  @doc "Starts a list for the board named by `:board`. Pass `:name` to register it."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    {board, opts} = Keyword.pop!(opts, :board)
    GenServer.start_link(__MODULE__, board, opts)
  end

  @doc "Lists up to #{@limit} events, newest first."
  @spec list(GenServer.server()) :: [Event.t()]
  def list(recent \\ __MODULE__), do: GenServer.call(recent, :list)

  @impl true
  def init(board) do
    :ok = Events.subscribe(board)
    {:ok, []}
  end

  @impl true
  def handle_call(:list, _from, events), do: {:reply, events, events}

  @impl true
  def handle_info({:event, event}, events) do
    {:noreply, Enum.take([event | events], @limit)}
  end
end
```

This is a GenServer with a new callback. `handle_call` is for requests that expect a
reply, and **`handle_info`** is for any other message. Events are plain messages, so
they arrive here. It returns `{:noreply, state}`, because nobody is waiting for an
answer.

You didn't touch the board or the server to make this work, and neither of them knows
that it exists. You could delete the file and they wouldn't notice. In lesson 14 you'll
add notifications in the same way.

Start both in `lib/elxrbb/application.ex`:

```diff file=lib/elxrbb/application.ex
@@ -7,11 +7,13 @@
 
   @impl true
   def start(_type, _args) do
-    # The server fills its board from the store, so it starts second. It also
-    # restarts if the store does.
+    # Each child needs the ones above it, and restarts if one of them does. The
+    # store needs nothing, so no other crash can reach the data.
     children = [
       {ElxrBB.Board.Store, :board},
-      {ElxrBB.Board.Server, :board}
+      ElxrBB.Events,
+      {ElxrBB.Board.Server, :board},
+      {ElxrBB.Board.Recent, board: :board, name: ElxrBB.Board.Recent}
     ]
 
     Supervisor.start_link(children, strategy: :rest_for_one, name: ElxrBB.Supervisor)
```

Remember that `:rest_for_one` restarts everything **below** the child that stopped.
If `:pg` stops, all subscriptions are lost. The two processes below it start again,
and `Recent` subscribes again in its `init`. The store is above it, so the data is
safe.

## Try it

Restart `iex -S mix`. Your `iex` session is a process, so it can subscribe too:

```elixir iex
iex> alias ElxrBB.Board.{Recent, Server}
iex> alias ElxrBB.Events
iex> {:ok, ada} = Server.create_user(:board, %{username: "ada"})
iex> {:ok, forum} = Server.create_forum(:board, %{name: "Elixir"})
iex> {:ok, topic} = Server.create_topic(:board, forum.id, ada.id, %{title: "Hello", body: "First"})
iex> Events.subscribe(:board, {:topic, topic.id})
:ok
iex> {:ok, _reply} = Server.create_post(:board, topic.id, ada.id, %{body: "Anyone here?"})
iex> receive do
...>   {:event, event} -> {event.type, event.record.body}
...> end
{:reply_posted, "Anyone here?"}
iex> for event <- Recent.list(), do: event.type
[:reply_posted, :topic_started, :forum_created, :user_joined]
```

## On another computer

A running BEAM is called a **node**, and nodes can connect to each other. A pid can
belong to a process on a different node, and `send` works just the same. `:pg` shares
its groups between connected nodes, so the code that you've already written works across
several servers with no changes.

Open two terminals in the project. In the first:

```console
$ iex --sname first -S mix
```

And in the second:

```console
$ iex --sname second -S mix
```

The prompt shows each node's full name, such as `first@laptop`. In the second one,
connect to the first by using the name that **your** first terminal shows, and
subscribe:

```elixir example
iex(second@laptop)1> Node.connect(:"first@laptop")
true
iex(second@laptop)2> ElxrBB.Events.subscribe(:board)
:ok
```

Now create a forum in the first:

```elixir example
iex(first@laptop)1> ElxrBB.Board.Server.create_forum(:board, %{name: "Far away"})
```

And back in the second, look in the mailbox. `flush()` is an `iex` helper that prints
every message and empties the mailbox:

```elixir example
iex(second@laptop)3> flush()
{:event, %ElxrBB.Board.Event{type: :forum_created, ...}}
iex(second@laptop)4> ElxrBB.Board.Server.list_forums(:board)
[]
```

The event arrived, but the forum isn't there. **The nodes share events, but not data.**
Each has its own store. A real cluster needs one place that every node reads from, which
is the main reason for the database in lesson 10.

Connected nodes trust each other completely, and any of them can run any code on the
others. They must all know the same secret, called the **cookie**, which is created for
you in a file in your home directory. That's enough on your own machine, but never leave
the port open to the internet.

## What can go wrong

**Nobody was listening.** An event is only a message. If no process is subscribed at
that moment, it's gone, and it isn't sent again later. The same happens if the server
crashes after it saves a post and before it announces it.

For a page that updates itself, this doesn't matter much: the post is safe, and the next
visit will show it. For an email it does matter, and lesson 11 deals with that by
storing the work along with the post.

**You read first and subscribed second.** Suppose a page loads the posts, and then
subscribes. A reply that comes between the two is in neither. If you subscribe first and
then load, that reply may be in both, and you can recognize it by its id. Getting
something twice is a small problem, but if you miss it, nobody tells you.

## Test it

Create `test/elxrbb/events_test.exs`:

```elixir file=test/elxrbb/events_test.exs
defmodule ElxrBB.EventsTest do
  use ExUnit.Case, async: true

  alias ElxrBB.Board.{Event, Recent, Server, Store}
  alias ElxrBB.Events

  setup %{test: board} do
    start_supervised!({Store, board})
    start_supervised!({Server, board})
    {:ok, ada} = Server.create_user(board, %{username: "ada"})
    {:ok, forum} = Server.create_forum(board, %{name: "Elixir"})
    {:ok, topic} = Server.create_topic(board, forum.id, ada.id, %{title: "Hello", body: "First"})

    %{board: board, ada: ada, forum: forum, topic: topic}
  end

  test "a subscriber hears what happened, and can already read it", context do
    %{board: board, ada: ada, topic: topic} = context
    Events.subscribe(board, {:topic, topic.id})
    {:ok, reply} = Server.create_post(board, topic.id, ada.id, %{body: "Hi"})

    assert_receive {:event, %Event{type: :reply_posted, record: ^reply} = event}
    assert event.actor_id == ada.id
    assert Server.fetch_post(board, event.record.id) == {:ok, reply}
  end

  test "a subscriber hears only its own channel", context do
    %{board: board, ada: ada, forum: forum, topic: topic} = context
    Events.subscribe(board, {:topic, topic.id})

    {:ok, _topic} = Server.create_topic(board, forum.id, ada.id, %{title: "Other", body: "x"})
    refute_receive {:event, _event}, 50
  end

  test "an event arrives once, however many of its channels you listen to", context do
    %{board: board, ada: ada, forum: forum, topic: topic} = context

    for channel <- [:all, {:forum, forum.id}, {:topic, topic.id}],
        do: Events.subscribe(board, channel)

    {:ok, _reply} = Server.create_post(board, topic.id, ada.id, %{body: "Hi"})
    assert_receive {:event, _event}
    refute_receive {:event, _event}, 50
  end

  test "nothing is announced when a change fails", %{board: board, ada: ada, topic: topic} do
    Events.subscribe(board)
    {:error, _reason} = Server.create_post(board, topic.id, ada.id, %{body: ""})
    refute_receive {:event, _event}, 50
  end

  test "you hear nothing more after you unsubscribe", %{board: board} do
    Events.subscribe(board)
    Events.unsubscribe(board)
    {:ok, _user} = Server.create_user(board, %{username: "bob"})
    refute_receive {:event, _event}, 50
  end

  test "recent activity lists the newest events first, up to a limit", %{board: board} do
    recent = start_supervised!({Recent, board: board})
    for n <- 1..25, do: {:ok, _user} = Server.create_user(board, %{username: "user#{n}"})

    names = for event <- Recent.list(recent), do: event.record.username
    assert length(names) == 20
    assert hd(names) == "user25"
  end
end
```

The test itself is the subscriber. `assert_receive` waits for a message that fits
the pattern, and `refute_receive` checks that none comes in the time that you give
it, here 50 milliseconds.

Edit `test/elxrbb/board_test.exs`:

```diff file=test/elxrbb/board_test.exs
@@ -32,12 +32,32 @@
       Board.create_topic(board, forum.id, ada.id, %{title: "Hello", body: "World"})
 
     {records, board} = Board.take_changes(board)
+    {_events, board} = Board.take_events(board)
 
     assert length(records) == 4
     assert Board.from_records(records) == board
     assert Board.take_changes(board) == {[], board}
   end
 
+  test "a board says what happened, in order", %{board: board, ada: ada, forum: forum} do
+    {:ok, topic, board} =
+      Board.create_topic(board, forum.id, ada.id, %{title: "Hello", body: "World"})
+
+    {:ok, reply, board} = Board.create_post(board, topic.id, ada.id, %{body: "Secret"})
+    {:ok, _post, board} = Board.edit_post(board, reply.id, ada.id, %{body: "Still secret"})
+    {:ok, _post, board} = Board.delete_post(board, reply.id, ada.id)
+    {events, board} = Board.take_events(board)
+
+    assert Enum.map(events, & &1.type) ==
+             [:user_joined, :forum_created, :topic_started] ++
+               [:reply_posted, :post_edited, :post_deleted]
+
+    deleted = List.last(events)
+    assert deleted.record.body == nil
+    assert {deleted.actor_id, deleted.forum_id, deleted.topic_id} == {ada.id, forum.id, topic.id}
+    assert Board.take_events(board) == {[], board}
+  end
+
   describe "create_topic/4" do
     test "stores the topic with its opening post", %{board: board, ada: ada, forum: forum} do
       attrs = %{title: "Why processes?", body: "Because failure is local."}
```

The claim about two nodes needs a test as well. Create `test/elxrbb/cluster_test.exs`:

```elixir file=test/elxrbb/cluster_test.exs
defmodule ElxrBB.ClusterTest do
  use ExUnit.Case

  alias ElxrBB.Board.{Event, Server}
  alias ElxrBB.Events

  @moduletag :cluster

  # Starts a second BEAM with the application running, and connects the two.
  setup do
    erts = "erts-#{:erlang.system_info(:version)}"
    {_output, 0} = System.cmd(Path.join([:code.root_dir(), erts, "bin", "epmd"]), ["-daemon"])
    {:ok, _pid} = Node.start(:"first@127.0.0.1")
    on_exit(&Node.stop/0)

    cookie = Atom.to_charlist(Node.get_cookie())

    {:ok, peer, node} =
      :peer.start_link(%{name: :second, host: ~c"127.0.0.1", args: [~c"-setcookie", cookie]})

    :ok = :erpc.call(node, :code, :add_paths, [:code.get_path()])
    {:ok, _apps} = :erpc.call(node, Application, :ensure_all_started, [:elxrbb])

    %{peer: peer, node: node}
  end

  test "events cross to another node, but the board does not", %{node: node} do
    Events.subscribe(:board)
    wait_until(fn -> self() in :erpc.call(node, :pg, :get_members, [Events, {:board, :all}]) end)

    {:ok, forum} = :erpc.call(node, Server, :create_forum, [:board, %{name: "Far away"}])

    assert_receive {:event, %Event{type: :forum_created, record: ^forum}}, 1_000
    assert Server.fetch_forum(:board, forum.id) == {:error, {:not_found, :forum}}
  end

  defp wait_until(check, tries \\ 100) do
    cond do
      check.() -> :ok
      tries == 0 -> flunk("gave up waiting")
      true -> Process.sleep(20) && wait_until(check, tries - 1)
    end
  end
end
```

Erlang's `:peer` module starts a second BEAM, and `:erpc.call` runs a function on it.
`epmd` is a small program that helps nodes find each other. It comes with Erlang, and
`iex --sname` starts it for you.

This test takes longer than the others, so it has a tag. Edit `test/test_helper.exs`
to leave it out of a plain `mix test`:

```diff file=test/test_helper.exs
@@ -1 +1 @@
-ExUnit.start()
+ExUnit.start(exclude: [:cluster])
```

And have `mix check` include it. Edit `mix.exs`:

```diff file=mix.exs
@@ -28,7 +28,11 @@
 
   defp aliases do
     [
-      check: ["format --check-formatted", "compile --warnings-as-errors", "test"]
+      check: [
+        "format --check-formatted",
+        "compile --warnings-as-errors",
+        "test --include cluster"
+      ]
     ]
   end
 
```

```console run
$ mix check
Result: 50 passed (4 doctests, 46 tests)
```

## What is missing

You can tell that Bob replied, but not that Bob is here, reading, right now. Nothing
happened, so there's no event. Lesson 7 looks at that, and finds that `:pg` has already
done most of the work.

## What to take away

- An event says what someone did, in the past tense. It doesn't say which records
  changed.
- The code that makes a change announces it. It doesn't know who listens.
- Save first and announce second. When you listen, subscribe first and read second.
- These events can be lost. Use them for things that can catch up later.
- Messages work the same between nodes. Shared data doesn't come for free.

## Exercises

1. Write a `ElxrBB.Board.Stats` process that counts how many events of each type have
   happened. Did you have to change any existing file other than `application.ex`?
2. `Recent` starts empty after a crash. Where could it get the last 20 events from? What
   would you have to store that you don't store now?
3. Subscribe from `iex`, then have another process post 10,000 replies while you do
   nothing. Look at `Process.info(self(), :message_queue_len)`. What does a slow
   listener cost, and who pays for it?

---

Next: [Lesson 7, "Presence"](07-presence.md).
