# Lesson 4: Supervision and ETS

In lesson 3 a single process holds the board. If it crashes, two things go
wrong: nobody can use the board, and every post is lost.

This lesson fixes them one at a time. A **supervisor** will restart the process,
and a table that outlives it will keep the records. The table also lets any number
of people read at once.

Start in the project from [lesson 3](03-processes-hold-state.md).

## Let it crash

Elixir programmers often say "let it crash", and it's easy to take that the
wrong way. It doesn't mean that errors don't matter.

There are two kinds of failure. You've already dealt with the first: someone
types a username that's taken, and gets `{:error, …}`. You expected that, so the
code has an answer for it.

The second kind is a bug, or a state that you never thought of, and you can't
write code for a problem that you didn't foresee. If you try, by catching
everything and carrying on, the process continues with data that may be wrong.
It's safer to stop and start again from a state that you know is good, which is
also why turning a device off and on again so often works.

So a process that hits a bug should stop. What you need is something that
notices and starts a new one.

## A supervisor

A supervisor is a process with one job: to start other processes, watch them, and
restart them if they stop. The processes that it looks after are its **children**.

So far you've started the server yourself, in `iex`. Now the application will do
it. Create `lib/elxrbb/application.ex`:

```elixir file=lib/elxrbb/application.ex
defmodule ElxrBB.Application do
  @moduledoc """
  Starts the processes that make up the application.
  """

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      {ElxrBB.Board.Server, name: :board}
    ]

    Supervisor.start_link(children, strategy: :one_for_one, name: ElxrBB.Supervisor)
  end
end
```

And tell Mix to call it when the application starts. Edit `mix.exs`:

```diff file=mix.exs
@@ -21,7 +21,8 @@
   # Run "mix help compile.app" to learn about applications.
   def application do
     [
-      extra_applications: [:logger]
+      extra_applications: [:logger],
+      mod: {ElxrBB.Application, []}
     ]
   end
 
```

An **application** in OTP is a set of modules that can be started and stopped as
a unit. Elixir's own Logger is one, and so is your project, which now has
something to start.

`{ElxrBB.Board.Server, name: :board}` says which module to start and what to pass
to its `start_link`. The supervisor asks the module how it should be run by calling
`child_spec`, which is one of the functions that `use GenServer` wrote for you.

`strategy: :one_for_one` means "if one child stops, restart that one".

This is where the link from lesson 3 matters. `start_link` ties the server to
the process that started it, which is now the supervisor. When the server
crashes, the supervisor is told. An ordinary process would be stopped too, but a
supervisor is set up to receive the news as a message and act on it.

### Crash it

Start a new `iex -S mix`, because an application's children are started only
once. The server is already running, so stop it by force:

```elixir iex
iex> alias ElxrBB.Board.Server
iex> {:ok, _forum} = Server.create_forum(:board, %{name: "Elixir"})
iex> old = Process.whereis(:board)
iex> Process.exit(old, :kill)
iex> Process.sleep(100)
iex> Process.whereis(:board) == old
false
iex> Server.list_forums(:board)
[]
```

`Process.whereis` finds the pid behind a name. The sleep gives the supervisor time
to do its work, which takes far less than 100 milliseconds.

There's a new process, and it answers to the old name. That's why the name
matters: a pid would now point at a process that no longer exists, but `:board`
still works.

The forum is gone, though. The new server started from `Board.new()`, because
that's all it knows. The board needs to be somewhere that a crash of the server
can't reach.

## A table outside the process

**ETS** (Erlang Term Storage) is a set of in-memory tables built into the BEAM.
Each row is a tuple, and the first element is its key:

```elixir iex
iex> table = :ets.new(:colours, [])
iex> :ets.insert(table, {:sky, "blue"})
true
iex> :ets.insert(table, {:sky, "grey"})
true
iex> :ets.lookup(table, :sky)
[{:sky, "grey"}]
iex> :ets.lookup(table, :grass)
[]
```

`:ets` is an Erlang module, and you call it like any other. Erlang module names
are atoms that start with a small letter.

ETS is the exception to a rule. The second `insert` changed the table that
`table` refers to, so an ETS table **can** change. The values in it still can't.
A lookup copies a row into your process, and nothing you do to your copy affects
the table.

Two facts decide how to use it here:

- A table belongs to the process that created it, and disappears when that
  process ends.
- Other processes can read it directly. They don't send the owner a message, so
  they don't wait in line.

The first fact means that the server must not own the table, or both would go
together. So give the table a process of its own that does nothing else. A
process that does no work has very little chance to crash.

Create `lib/elxrbb/board/store.ex`:

```elixir file=lib/elxrbb/board/store.ex
defmodule ElxrBB.Board.Store do
  @moduledoc """
  An ETS table with every record on a board.

  The process here owns the table and does nothing else, so it has no reason to
  crash. The other functions run in the process that calls them. Any process may
  read. Only `ElxrBB.Board.Server` should write, because it checks the rules.
  """

  use GenServer

  @doc "Creates the table and keeps it alive. `table` is its name."
  @spec start_link(atom()) :: GenServer.on_start()
  def start_link(table) when is_atom(table), do: GenServer.start_link(__MODULE__, table)

  @doc "Saves the records together. A reader sees all of them or none."
  @spec put(atom(), [struct()]) :: :ok
  def put(table, records) do
    :ets.insert(table, for(record <- records, do: {{record.__struct__, record.id}, record}))
    :ok
  end

  @doc "Finds the record of type `module` with this `id`."
  @spec fetch(atom(), module(), pos_integer()) :: {:ok, struct()} | :error
  def fetch(table, module, id) do
    case :ets.lookup(table, {module, id}) do
      [{_key, record}] -> {:ok, record}
      [] -> :error
    end
  end

  @doc "Lists the records of type `module` whose fields equal `fields`, in no order."
  @spec list(atom(), module(), map()) :: [struct()]
  def list(table, module, fields \\ %{}) do
    for {_key, record} <- :ets.match_object(table, {{module, :_}, fields}), do: record
  end

  @doc "Lists every record, in no order."
  @spec all(atom()) :: [struct()]
  def all(table) do
    for {_key, record} <- :ets.tab2list(table), do: record
  end

  @impl true
  def init(table) do
    :ets.new(table, [:named_table, :public, read_concurrency: true])
    {:ok, table}
  end
end
```

Look at which process runs what. Only `init` runs in the store's process: it
creates the table, and then the process waits for messages that never come.
`put`, `fetch` and `list` run in whichever process calls them.

- `:named_table` lets everyone refer to the table by its name.
- `:public` lets any process write. The server has to, and it isn't the owner.
  Nothing but good manners stops others from writing too, which is why the
  module's documentation says who should.
- `read_concurrency: true` tunes the table for many readers at once.

The key is a pair such as `{ElxrBB.Board.Topic, 3}`. Records of every kind share
one table, because `:ets.insert` with a list saves all of it as a single step,
so a new topic and its opening post appear together. With two tables, someone
could load the page between the two writes and find a topic with no posts.

`:ets.match_object` returns the rows that fit a pattern. In that pattern `:_`
means "anything", and the map lists only the fields that have to be equal.

## Which records changed?

After each change, the server has to save the records that are different. When
someone replies, that's the new post and also the topic, since its
`last_post_id` has moved.

The server could work that out for each kind of request, but then every new
feature would have to remember to do it, and one day someone would forget. The
board already knows what it changed, so let it keep a list. Edit
`lib/elxrbb/board.ex`:

```diff file=lib/elxrbb/board.ex
@@ -5,11 +5,14 @@
   Every function takes a board and returns a result. The ones that change
   something return `{:ok, record, board}`, where `board` is a new value; the
   board that was passed in is untouched.
+
+  A board also remembers which records changed. Whoever saves them elsewhere calls
+  `take_changes/1` to collect them, and `from_records/1` to rebuild the board.
   """
 
   alias ElxrBB.Board.{Forum, Post, Topic, User, Validation}
 
-  defstruct next_id: 1, users: %{}, forums: %{}, topics: %{}, posts: %{}
+  defstruct next_id: 1, users: %{}, forums: %{}, topics: %{}, posts: %{}, changes: %{}
 
   @type id :: pos_integer()
   @type kind :: :user | :forum | :topic
@@ -18,8 +21,10 @@
           users: %{id() => User.t()},
           forums: %{id() => Forum.t()},
           topics: %{id() => Topic.t()},
-          posts: %{id() => Post.t()}
+          posts: %{id() => Post.t()},
+          changes: %{id() => board_record()}
         }
+  @type board_record :: User.t() | Forum.t() | Topic.t() | Post.t()
   @type not_found :: {:error, {:not_found, kind()}}
   @type invalid :: {:error, Validation.errors()}
 
@@ -27,12 +32,25 @@
   @spec new() :: t()
   def new, do: %__MODULE__{}
 
+  @doc "Builds a board from records that were saved earlier, in any order."
+  @spec from_records([board_record()]) :: t()
+  def from_records(records) do
+    board = Enum.reduce(records, new(), &put(&2, &1))
+    last_id = records |> Enum.map(& &1.id) |> Enum.max(fn -> 0 end)
+
+    %{board | next_id: last_id + 1, changes: %{}}
+  end
+
+  @doc "Returns the records that changed since the last call, and forgets them."
+  @spec take_changes(t()) :: {[board_record()], t()}
+  def take_changes(board), do: {Map.values(board.changes), %{board | changes: %{}}}
+
   @doc "Adds a user. Usernames that differ only by case count as the same name."
   @spec create_user(t(), map()) :: {:ok, User.t(), t()} | invalid()
   def create_user(board, attrs) do
     with {:ok, user} <- User.new(attrs),
          :ok <- ensure_username_free(board, user.username) do
-      {user, board} = insert(board, :users, user)
+      {user, board} = insert(board, user)
       {:ok, user, board}
     end
   end
@@ -42,7 +60,7 @@
   def create_forum(board, attrs) do
     with {:ok, forum} <- Forum.new(attrs),
          :ok <- ensure_slug_free(board, forum.slug) do
-      {forum, board} = insert(board, :forums, forum)
+      {forum, board} = insert(board, forum)
       {:ok, forum, board}
     end
   end
@@ -58,7 +76,7 @@
          {:ok, _user} <- fetch_user(board, user_id),
          {:ok, topic} <- Topic.new(attrs),
          {:ok, post} <- Post.new(attrs) do
-      {topic, board} = insert(board, :topics, %{topic | forum_id: forum_id, user_id: user_id})
+      {topic, board} = insert(board, %{topic | forum_id: forum_id, user_id: user_id})
       {post, board} = add_post(board, topic, user_id, post)
       {:ok, %{topic | last_post_id: post.id}, board}
     end
@@ -96,9 +114,13 @@
     board.topics
     |> Map.values()
     |> Enum.filter(&(&1.forum_id == forum_id))
-    |> Enum.sort_by(& &1.last_post_id, :desc)
+    |> sort_topics()
   end
 
+  @doc "Puts the most recently posted in topic first."
+  @spec sort_topics([Topic.t()]) :: [Topic.t()]
+  def sort_topics(topics), do: Enum.sort_by(topics, & &1.last_post_id, :desc)
+
   @doc "Lists a topic's posts, oldest first."
   @spec list_posts(t(), id()) :: [Post.t()]
   def list_posts(board, topic_id) do
@@ -115,22 +137,26 @@
     end
   end
 
-  defp insert(board, key, record) do
+  defp insert(board, record) do
     record = %{record | id: board.next_id, inserted_at: DateTime.utc_now()}
+    {record, put(%{board | next_id: board.next_id + 1}, record)}
+  end
 
-    board =
-      board
-      |> Map.update!(key, &Map.put(&1, record.id, record))
-      |> Map.update!(:next_id, &(&1 + 1))
-
-    {record, board}
+  # Every change to a board goes through here, so none can be missed.
+  defp put(board, record) do
+    board
+    |> Map.update!(key(record), &Map.put(&1, record.id, record))
+    |> Map.update!(:changes, &Map.put(&1, record.id, record))
   end
 
-  defp add_post(board, topic, user_id, post) do
-    {post, board} = insert(board, :posts, %{post | topic_id: topic.id, user_id: user_id})
-    topic = %{topic | last_post_id: post.id}
+  defp key(%User{}), do: :users
+  defp key(%Forum{}), do: :forums
+  defp key(%Topic{}), do: :topics
+  defp key(%Post{}), do: :posts
 
-    {post, %{board | topics: Map.put(board.topics, topic.id, topic)}}
+  defp add_post(board, topic, user_id, post) do
+    {post, board} = insert(board, %{post | topic_id: topic.id, user_id: user_id})
+    {post, put(board, %{topic | last_post_id: post.id})}
   end
 
   defp ensure_username_free(board, username) do
```

Every change now goes through `put`, which files the record in the right place and
also notes it in `changes`. A record that changes twice is noted once, in its final
form, because the note is stored under its id.

`key` picks the place by looking at the kind of struct. `%User{}` as a pattern
matches any user.

`from_records` goes the other way and builds a board from a list of records. It
uses `Enum.reduce`, which walks through a list and carries a result along. The
result starts as an empty board, and each record is put into it in turn. Then
`next_id` is set past the highest id in use.

The board is still plain data. It doesn't know what an ETS table is.

## Put them together

Replace `lib/elxrbb/board/server.ex`:

```elixir file=lib/elxrbb/board/server.ex
defmodule ElxrBB.Board.Server do
  @moduledoc """
  The process that holds the current board, and the way to use it.

  Changes go through the process one at a time, so two people can never change the
  same board at once. The rules are all in `ElxrBB.Board`. Each change is saved in
  `ElxrBB.Board.Store`, and reading goes straight there without waiting.

  One name identifies both the process and its table.
  """

  use GenServer

  alias ElxrBB.Board
  alias ElxrBB.Board.{Forum, Post, Store, Topic, User}

  @type name :: atom()

  ## Changing: these run in the process that asks, and send the server a request.

  @doc "Starts a server for the board in the table `name`, which must exist."
  @spec start_link(name()) :: GenServer.on_start()
  def start_link(name) when is_atom(name) do
    GenServer.start_link(__MODULE__, name, name: name)
  end

  @spec create_user(name(), map()) :: {:ok, User.t()} | Board.invalid()
  def create_user(name, attrs) when is_map(attrs) do
    GenServer.call(name, {:create_user, attrs})
  end

  @spec create_forum(name(), map()) :: {:ok, Forum.t()} | Board.invalid()
  def create_forum(name, attrs) when is_map(attrs) do
    GenServer.call(name, {:create_forum, attrs})
  end

  @spec create_topic(name(), Board.id(), Board.id(), map()) ::
          {:ok, Topic.t()} | Board.invalid() | Board.not_found()
  def create_topic(name, forum_id, user_id, attrs) when is_map(attrs) do
    GenServer.call(name, {:create_topic, forum_id, user_id, attrs})
  end

  @spec create_post(name(), Board.id(), Board.id(), map()) ::
          {:ok, Post.t()} | Board.invalid() | Board.not_found()
  def create_post(name, topic_id, user_id, attrs) when is_map(attrs) do
    GenServer.call(name, {:create_post, topic_id, user_id, attrs})
  end

  ## Reading: these also run in the process that asks, and skip the server.

  @spec fetch_user(name(), Board.id()) :: {:ok, User.t()} | Board.not_found()
  def fetch_user(name, id), do: fetch(name, User, :user, id)

  @spec fetch_forum(name(), Board.id()) :: {:ok, Forum.t()} | Board.not_found()
  def fetch_forum(name, id), do: fetch(name, Forum, :forum, id)

  @spec fetch_topic(name(), Board.id()) :: {:ok, Topic.t()} | Board.not_found()
  def fetch_topic(name, id), do: fetch(name, Topic, :topic, id)

  @doc "Lists forums, oldest first."
  @spec list_forums(name()) :: [Forum.t()]
  def list_forums(name) do
    name |> Store.list(Forum) |> Enum.sort_by(& &1.id)
  end

  @doc "Lists a forum's topics, the most recently posted in first."
  @spec list_topics(name(), Board.id()) :: [Topic.t()]
  def list_topics(name, forum_id) do
    name |> Store.list(Topic, %{forum_id: forum_id}) |> Board.sort_topics()
  end

  @doc "Lists a topic's posts, oldest first."
  @spec list_posts(name(), Board.id()) :: [Post.t()]
  def list_posts(name, topic_id) do
    name |> Store.list(Post, %{topic_id: topic_id}) |> Enum.sort_by(& &1.id)
  end

  defp fetch(name, module, kind, id) do
    with :error <- Store.fetch(name, module, id) do
      {:error, {:not_found, kind}}
    end
  end

  ## Server: these run in the process that holds the board.

  @impl true
  def init(name) do
    {:ok, %{table: name, board: name |> Store.all() |> Board.from_records()}}
  end

  @impl true
  def handle_call({:create_user, attrs}, _from, state) do
    state.board |> Board.create_user(attrs) |> keep(state)
  end

  def handle_call({:create_forum, attrs}, _from, state) do
    state.board |> Board.create_forum(attrs) |> keep(state)
  end

  def handle_call({:create_topic, forum_id, user_id, attrs}, _from, state) do
    state.board |> Board.create_topic(forum_id, user_id, attrs) |> keep(state)
  end

  def handle_call({:create_post, topic_id, user_id, attrs}, _from, state) do
    state.board |> Board.create_post(topic_id, user_id, attrs) |> keep(state)
  end

  # A change that worked is saved before the caller hears about it, so the caller
  # can read it straight away. One that failed leaves everything alone.
  defp keep({:ok, record, board}, state) do
    {changes, board} = Board.take_changes(board)
    :ok = Store.put(state.table, changes)

    {:reply, {:ok, record}, %{state | board: board}}
  end

  defp keep({:error, reason}, state), do: {:reply, {:error, reason}, state}
end
```

This server differs from lesson 3's in three ways:

- **Reading skips the server.** `list_posts` runs entirely in the process that
  calls it. A hundred people can read at the same time and none of them waits.
- **Writing saves first and replies second.** By the time you hear that your
  post was accepted, it's in the table, so you can read it back at once.
- **`init` loads what is already there.** The first time, the table is empty and
  so is the board. After a crash, the new server carries on from the last change
  that was saved.

The functions that you call are the same as before, so you can change how a
board is kept without the people who use it knowing. In lesson 10 a database
will replace this table, and the server along with it. What you've learned here
stays useful: later lessons are full of processes and supervisors, and you'll be
able to tell when you need one.

The state is now a map with two entries, and `%{state | board: board}` returns a
copy with one of them replaced.

There are now two copies of every record: one in the server, for checking the
rules, and one in the table, for reading. That costs memory, but it keeps the
rules in plain functions that are easy to test.

Last, start the store. Edit `lib/elxrbb/application.ex`:

```diff file=lib/elxrbb/application.ex
@@ -7,10 +7,13 @@
 
   @impl true
   def start(_type, _args) do
+    # The server fills its board from the store, so it starts second. It also
+    # restarts if the store does.
     children = [
-      {ElxrBB.Board.Server, name: :board}
+      {ElxrBB.Board.Store, :board},
+      {ElxrBB.Board.Server, :board}
     ]
 
-    Supervisor.start_link(children, strategy: :one_for_one, name: ElxrBB.Supervisor)
+    Supervisor.start_link(children, strategy: :rest_for_one, name: ElxrBB.Supervisor)
   end
 end
```

The order of the list now matters. Children start from top to bottom, and the
server reads the table as soon as it starts.

The strategy changes as well. If the **store** crashes, the table goes with it,
and the server would be left holding a board that no reader can see. With
`:rest_for_one`, when a child stops, the ones after it in the list are restarted
too:

| What stops | What is restarted | What is lost |
| --- | --- | --- |
| The server | The server | At most the request that it was working on |
| The store | The store, then the server | Everything |

You now have a **supervision tree**: a supervisor with its children below it. In a
larger application some of those children are supervisors themselves, each looking
after one part of the system.

## Crash it again

Leave `iex` and start it again, so that the new children are running. Then do the
same as before:

```elixir iex
iex> alias ElxrBB.Board.Server
iex> {:ok, _forum} = Server.create_forum(:board, %{name: "Elixir"})
iex> old = Process.whereis(:board)
iex> Process.exit(old, :kill)
iex> Process.sleep(100)
iex> Process.whereis(:board) == old
false
iex> for forum <- Server.list_forums(:board), do: forum.name
["Elixir"]
```

A new server, and the forum is still there.

You can also see that readers don't depend on the server. `:sys.suspend` makes a
GenServer stop taking requests until you call `:sys.resume`:

```elixir iex
iex> alias ElxrBB.Board.Server
iex> {:ok, forum} = Server.create_forum(:board, %{name: "Off topic"})
iex> :sys.suspend(:board)
:ok
iex> Server.fetch_forum(:board, forum.id) == {:ok, forum}
true
iex> :sys.resume(:board)
:ok
```

## What a supervisor can't do

**It can't fix a crash that keeps happening.** If the saved data itself makes
the server crash, a restart leads to the same crash. By default a supervisor
gives up after more than three restarts in five seconds, and stops too. The
supervisor above it then has a go. Ours is at the top, so the whole application
stops, which is better than restarting forever while everything looks fine from
the outside.

**It can't save a request that was in progress.** The caller was waiting for a
reply, and gets an exit instead.

**It can't protect you from the machine.** ETS is memory. Stop `iex`, and the
board is gone.

## Test it

The tests have to start a store as well. Edit
`test/elxrbb/board/server_test.exs`:

```diff file=test/elxrbb/board/server_test.exs
@@ -1,10 +1,13 @@
 defmodule ElxrBB.Board.ServerTest do
   use ExUnit.Case, async: true
 
-  alias ElxrBB.Board.Server
+  alias ElxrBB.Board.{Server, Store}
+
+  # Every test has its own name, and so its own server and table.
+  setup %{test: server} do
+    start_supervised!({Store, server})
+    start_supervised!({Server, server})
 
-  setup do
-    server = start_supervised!(Server)
     {:ok, ada} = Server.create_user(server, %{username: "ada"})
     {:ok, forum} = Server.create_forum(server, %{name: "Elixir & OTP"})
     {:ok, topic} = Server.create_topic(server, forum.id, ada.id, %{title: "Hello", body: "First"})
@@ -28,6 +31,31 @@
     assert Server.list_forums(server) == [forum]
   end
 
+  test "a new server carries on from what the last one saved", context do
+    %{server: server, ada: ada, forum: forum, topic: topic} = context
+    posts = Server.list_posts(server, topic.id)
+
+    :ok = stop_supervised!(Server)
+    start_supervised!({Server, server})
+
+    assert Server.list_posts(server, topic.id) == posts
+
+    assert Server.create_user(server, %{username: "ada"}) ==
+             {:error, [username: "has already been taken"]}
+
+    assert {:ok, reply} = Server.create_post(server, topic.id, ada.id, %{body: "Still here"})
+    assert reply.id > List.last(posts).id
+    assert [%{last_post_id: id}] = Server.list_topics(server, forum.id)
+    assert id == reply.id
+  end
+
+  test "reading does not wait for the server", %{server: server, forum: forum} do
+    :sys.suspend(server)
+    assert Server.list_forums(server) == [forum]
+    assert Server.fetch_topic(server, 999) == {:error, {:not_found, :topic}}
+    :sys.resume(server)
+  end
+
   test "replies sent at the same moment are all kept", context do
     %{server: server, ada: ada, topic: topic} = context
 
```

ExUnit gives `setup` the name of the test, which is an atom. No two tests have the
same one, so it makes a good name for a server and a table that belong to a single
test.

The board has a new promise to keep: its changes are enough to rebuild it. Edit
`test/elxrbb/board_test.exs`:

```diff file=test/elxrbb/board_test.exs
@@ -27,6 +27,17 @@
              {:error, [name: "has already been taken"]}
   end
 
+  test "a board can be rebuilt from its changes", %{board: board, ada: ada, forum: forum} do
+    {:ok, _topic, board} =
+      Board.create_topic(board, forum.id, ada.id, %{title: "Hello", body: "World"})
+
+    {records, board} = Board.take_changes(board)
+
+    assert length(records) == 4
+    assert Board.from_records(records) == board
+    assert Board.take_changes(board) == {[], board}
+  end
+
   describe "create_topic/4" do
     test "stores the topic with its opening post", %{board: board, ada: ada, forum: forum} do
       attrs = %{title: "Why processes?", body: "Because failure is local."}
```

```console run
$ mix check
Result: 33 passed (4 doctests, 29 tests)
```

## What is missing

The board survives a bug now, but not a restart of the application. That takes a
disk, which arrives with PostgreSQL in lesson 10.

The forum itself is still quite basic, too. You can reply to a topic but not to
a person, and nobody can fix a typo or take back what they said. Lesson 5 adds
all three, and works out what should happen to the replies when the post above
them is deleted.

## What to take away

- Return errors for the failures that you expect. Let a process crash on the
  ones that you don't.
- A supervisor restarts its children. The new process starts from whatever
  `init` can find, so decide where that comes from.
- An ETS table lives as long as its owner. Give data that matters an owner that
  does nothing else.
- Send changes through one process. Let readers go straight to the table.

## Exercises

1. Crash the server four times within five seconds. What does `iex` tell you, and
   what does `Server.list_forums(:board)` do afterwards? Bring the application back
   with `Application.ensure_all_started(:elxrbb)`.
2. Stop the store instead of the server. `:ets.info(:board, :owner)` gives you its
   pid. Check the table above against what you see.
3. `list_posts` looks at every post on the board to find the ones in a topic. Read
   about `:ordered_set` in the documentation for `:ets`. What key would keep the
   posts of one topic next to each other, and already in order?

---

Next: [Lesson 5, "Threads, edits and soft deletion"](05-threads-edits-and-soft-deletion.md).
