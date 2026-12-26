# Lesson 3: Processes hold state

Lesson 2 ended with a race condition. Two people replied at the same moment, and
you were left with two boards that each had one of the replies.

In this lesson one process will hold the current board, and everyone will ask it
to make changes. You'll write that process by hand first, using three basic
tools built into Elixir. Then you'll replace it with a **GenServer**, the
version that comes with OTP, and by that point you'll know what it does for you.

Start in the project from [lesson 2](02-the-board-as-plain-data.md).

## What a process is

A **process** is a piece of running code with its own memory. All Elixir code
runs in one, including whatever you type into `iex`.

These aren't the processes that your operating system lists. The BEAM manages
its own, and they're small enough (a new one takes less than 3 KB) that a busy
server can have hundreds of thousands. They share your processor's cores, so
many can run at once.

`spawn` starts one, and gives you back its **pid** (process identifier):

```elixir iex
iex> pid = spawn(fn -> 1 + 1 end)
iex> is_pid(pid)
true
```

That process worked out `1 + 1`, had nothing left to do, and ended without
anyone seeing the answer. A process can't read another one's variables, so if
you want the answer, the process has to send it to you:

```elixir iex
iex> parent = self()
iex> spawn(fn -> send(parent, {:sum, 1 + 1}) end)
iex> receive do
...>   {:sum, number} -> number
...> end
2
```

- `self()` is the pid of the process that calls it. It's called outside the `fn`
  because inside it, `self()` would be the new process.
- `send` puts a **message** in another process's **mailbox**. It doesn't wait
  for anyone to read it. A message can be any Elixir value.
- `receive` takes a message out of the mailbox of the process that runs it. Its
  clauses work like the clauses of a function: the first one that fits runs. If
  no message fits, it waits until one arrives.

If you've written threaded object-oriented code, you'll have met locks, which
stop two threads from changing the same object at once. Processes have no
objects in common, so there's nothing to lock. They only send each other
messages.

## A process that remembers

The process above ended after one piece of work. To stay alive, it has to keep
waiting for messages, and to remember something, it has to carry a value from
one message to the next. A function that calls itself does both.

Create `lib/elxrbb/board/server.ex`:

```elixir file=lib/elxrbb/board/server.ex
defmodule ElxrBB.Board.Server do
  @moduledoc """
  A process that holds the board, written by hand.
  """

  alias ElxrBB.Board

  def start do
    spawn(fn -> loop(Board.new()) end)
  end

  def create_forum(server, attrs), do: call(server, {:create_forum, attrs})
  def list_forums(server), do: call(server, :list_forums)

  # These run in the process that asks.

  defp call(server, request) do
    ref = make_ref()
    send(server, {:request, self(), ref, request})

    receive do
      {^ref, reply} -> reply
    after
      5_000 -> exit(:timeout)
    end
  end

  # These run in the process that holds the board.

  defp loop(board) do
    receive do
      {:request, from, ref, request} ->
        {reply, board} = handle(request, board)
        send(from, {ref, reply})
        loop(board)
    end
  end

  defp handle({:create_forum, attrs}, board) do
    case Board.create_forum(board, attrs) do
      {:ok, forum, board} -> {{:ok, forum}, board}
      {:error, reason} -> {{:error, reason}, board}
    end
  end

  defp handle(:list_forums, board), do: {Board.list_forums(board), board}
end
```

Start with `loop`. It waits for a request, works out the reply and the new
board, sends the reply, and calls itself with the new board. No value is ever
changed: the board that this process "holds" is just the argument of the current
call.

A function that calls itself forever looks as if it should run out of memory. It
doesn't, because the call is the very last thing that `loop` does. With nothing
to come back to, Elixir reuses the space instead of adding to a pile of
unfinished calls. This is a **tail call**, and it's how every long-lived process
works.

Now follow one request:

1. You call `create_forum(server, attrs)`. This runs in **your** process.
2. `call` sends the server a message. It includes `self()`, so that the server
   knows where to reply, and a **reference**, which is a value that will never be
   made again.
3. The server takes the message out of its mailbox, does the work and replies.
4. Your process has been waiting in `receive` for a message that starts with that
   same reference. The pin in `^ref` makes sure of it. A reply to some other
   request stays in the mailbox.

One module holds code for two processes. That's normal in Elixir, and it
confuses almost everyone at first. A module is where code is written, and a
process is where it runs. When you read a file like this, keep asking which
process runs each function.

Try it. If `iex` is already open, run `recompile()` first:

```elixir iex
iex> alias ElxrBB.Board.Server
iex> server = Server.start()
iex> {:ok, _forum} = Server.create_forum(server, %{name: "Elixir"})
iex> {:ok, _forum} = Server.create_forum(server, %{name: "Off topic"})
iex> for forum <- Server.list_forums(server), do: forum.name
["Elixir", "Off topic"]
```

You never touched a board. All you have is a pid, and you can give it to as many
other processes as you like. Their messages line up in one mailbox and the
server deals with them one by one, so two changes can no longer start from the
same board.

## Where it falls short

What if the server is gone? This stops it, and then asks it a question. The answer
takes five seconds:

```elixir iex
iex> alias ElxrBB.Board.Server
iex> server = Server.start()
iex> Process.exit(server, :kill)
iex> try do
...>   Server.list_forums(server)
...> catch
...>   :exit, reason -> reason
...> end
:timeout
```

Sending a message to a process that has ended isn't an error: the message just
disappears. `call` had no way to know that, so it waited for the full time
before it gave up.

Giving up here means an **exit**, which is how a process stops because of a
problem. Unless something catches it, as `try … catch` does in this example, the
process that called `exit` ends.

There's more to fix:

- A message that `loop` has no clause for stays in the mailbox for good. Enough
  of them would fill the memory.
- There's no way to stop the server politely.
- Nothing notices if the server crashes.

You could add all of this yourself, but it would be the same in every server you
ever wrote, so OTP has already done it.

## The same thing with GenServer

A GenServer ("generic server") is the loop you just wrote, with those problems
solved. You supply the parts that are particular to a board. Replace the whole
of `lib/elxrbb/board/server.ex` with this version, which also covers everything
that a board can do:

```elixir file=lib/elxrbb/board/server.ex
defmodule ElxrBB.Board.Server do
  @moduledoc """
  The process that holds the current board.

  It handles one request at a time, so two people can never change the same board
  at once. The rules are all in `ElxrBB.Board`; this module only decides who holds
  the result.

  The functions that change something return `{:ok, record}`. The new board stays
  in the process.
  """

  use GenServer

  alias ElxrBB.Board
  alias ElxrBB.Board.{Forum, Post, Topic, User}

  @type server :: GenServer.server()

  ## Client: these run in the process that asks.

  @doc "Starts a server with an empty board. Pass `:name` to register it."
  @spec start_link(GenServer.options()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, nil, opts)
  end

  @spec create_user(server(), map()) :: {:ok, User.t()} | Board.invalid()
  def create_user(server, attrs) when is_map(attrs) do
    GenServer.call(server, {:create_user, attrs})
  end

  @spec create_forum(server(), map()) :: {:ok, Forum.t()} | Board.invalid()
  def create_forum(server, attrs) when is_map(attrs) do
    GenServer.call(server, {:create_forum, attrs})
  end

  @spec create_topic(server(), Board.id(), Board.id(), map()) ::
          {:ok, Topic.t()} | Board.invalid() | Board.not_found()
  def create_topic(server, forum_id, user_id, attrs) when is_map(attrs) do
    GenServer.call(server, {:create_topic, forum_id, user_id, attrs})
  end

  @spec create_post(server(), Board.id(), Board.id(), map()) ::
          {:ok, Post.t()} | Board.invalid() | Board.not_found()
  def create_post(server, topic_id, user_id, attrs) when is_map(attrs) do
    GenServer.call(server, {:create_post, topic_id, user_id, attrs})
  end

  @spec fetch_user(server(), Board.id()) :: {:ok, User.t()} | Board.not_found()
  def fetch_user(server, id), do: GenServer.call(server, {:fetch_user, id})

  @spec fetch_forum(server(), Board.id()) :: {:ok, Forum.t()} | Board.not_found()
  def fetch_forum(server, id), do: GenServer.call(server, {:fetch_forum, id})

  @spec fetch_topic(server(), Board.id()) :: {:ok, Topic.t()} | Board.not_found()
  def fetch_topic(server, id), do: GenServer.call(server, {:fetch_topic, id})

  @spec list_forums(server()) :: [Forum.t()]
  def list_forums(server), do: GenServer.call(server, :list_forums)

  @spec list_topics(server(), Board.id()) :: [Topic.t()]
  def list_topics(server, forum_id), do: GenServer.call(server, {:list_topics, forum_id})

  @spec list_posts(server(), Board.id()) :: [Post.t()]
  def list_posts(server, topic_id), do: GenServer.call(server, {:list_posts, topic_id})

  ## Server: these run in the process that holds the board.

  @impl true
  def init(nil), do: {:ok, Board.new()}

  @impl true
  def handle_call({:create_user, attrs}, _from, board) do
    board |> Board.create_user(attrs) |> keep(board)
  end

  def handle_call({:create_forum, attrs}, _from, board) do
    board |> Board.create_forum(attrs) |> keep(board)
  end

  def handle_call({:create_topic, forum_id, user_id, attrs}, _from, board) do
    board |> Board.create_topic(forum_id, user_id, attrs) |> keep(board)
  end

  def handle_call({:create_post, topic_id, user_id, attrs}, _from, board) do
    board |> Board.create_post(topic_id, user_id, attrs) |> keep(board)
  end

  def handle_call({:fetch_user, id}, _from, board) do
    {:reply, Board.fetch_user(board, id), board}
  end

  def handle_call({:fetch_forum, id}, _from, board) do
    {:reply, Board.fetch_forum(board, id), board}
  end

  def handle_call({:fetch_topic, id}, _from, board) do
    {:reply, Board.fetch_topic(board, id), board}
  end

  def handle_call(:list_forums, _from, board) do
    {:reply, Board.list_forums(board), board}
  end

  def handle_call({:list_topics, forum_id}, _from, board) do
    {:reply, Board.list_topics(board, forum_id), board}
  end

  def handle_call({:list_posts, topic_id}, _from, board) do
    {:reply, Board.list_posts(board, topic_id), board}
  end

  # A change that worked replaces the board. One that failed leaves it alone.
  defp keep({:ok, record, board}, _old_board), do: {:reply, {:ok, record}, board}
  defp keep({:error, reason}, board), do: {:reply, {:error, reason}, board}
end
```

It's longer because the board has ten functions, but each piece matches one that
you wrote. (The `\\` in `opts \\ []` gives an argument a default value.)

| By hand | With GenServer |
| --- | --- |
| `spawn(fn -> loop(Board.new()) end)` | `GenServer.start_link`, which runs `init` |
| `call`, with its reference and time limit | `GenServer.call` |
| `loop` | Inside GenServer; you no longer see it |
| `handle` | `handle_call` |
| `{reply, board}` | `{:reply, reply, board}` |

### Callbacks

You write `init` and `handle_call`, but you never call them. GenServer does, so
they're known as **callbacks**. A set of callbacks that a module agrees to
provide is a **behaviour**, much like an interface in other languages. `@impl
true` says "this function is one of them", and the compiler warns you if it
isn't.

`use GenServer` puts some standard code into your module. That includes the
`child_spec` function that the tests need below.

`handle_call` gets three things: the request, details of who asked, and the
current **state**. The state is whatever the process carries from one message to
the next, and here it's the board. The `_` in `_from` marks an argument that
isn't used.

### Starting it

`start_link` starts the process and **links** it to yours, so if one of the two
crashes, the other is stopped as well. That may sound like a bad idea, but
lesson 4 depends on it.

It returns `{:ok, pid}`. You can also give the server a **name** and use that in
place of the pid:

```elixir iex
iex> alias ElxrBB.Board.Server
iex> {:ok, _pid} = Server.start_link(name: :lounge)
iex> {:ok, _forum} = Server.create_forum(:lounge, %{name: "Elixir"})
iex> for forum <- Server.list_forums(:lounge), do: forum.name
["Elixir"]
```

### Asking a server that has stopped

```elixir iex
iex> alias ElxrBB.Board.Server
iex> {:ok, server} = Server.start_link()
iex> GenServer.stop(server)
:ok
iex> try do
...>   Server.list_forums(server)
...> catch
...>   :exit, {reason, _call} -> reason
...> end
:noproc
```

This time the answer comes at once. `:noproc` means "no process".
`GenServer.call` **monitors** the server, which means that it asks the BEAM for
a message when that process ends. If it has already ended, the message comes
straight away.

## Two people reply at once

Here's the problem from the end of lesson 2 again, this time with two real
processes:

```elixir iex
iex> alias ElxrBB.Board.Server
iex> {:ok, server} = Server.start_link()
iex> {:ok, ada} = Server.create_user(server, %{username: "ada"})
iex> {:ok, forum} = Server.create_forum(server, %{name: "Elixir"})
iex> {:ok, topic} = Server.create_topic(server, forum.id, ada.id, %{title: "Hello", body: "First"})
iex> one = Task.async(fn -> Server.create_post(server, topic.id, ada.id, %{body: "From one visitor"}) end)
iex> two = Task.async(fn -> Server.create_post(server, topic.id, ada.id, %{body: "From another"}) end)
iex> [{:ok, _}, {:ok, _}] = Task.await_many([one, two])
iex> length(Server.list_posts(server, topic.id))
3
```

The opening post and both replies are there.

A **task** is a process that does one job and sends back the result. `Task.async`
is `spawn` and `send`, and `Task.await_many` is `receive`, for several at a time.

The board's rules didn't change at all. `ElxrBB.Board` still knows nothing about
processes, and its tests from lesson 2 still pass. Keep it that way in your own
code: put the decisions in plain functions, which are far easier to test, and
let the process do nothing but hold the result.

## A crash costs more now

In lesson 2, a bug in the board lost you one function call. Now it would stop
the server, which holds everyone's posts, so it's worth being stricter about
what gets in.

### Mistakes in the code

Look at `when is_map(attrs)` on the client functions. The board needs a map, and
would crash if it got something else. The guard runs in the caller's process, so a
caller that passes the wrong thing gets a `FunctionClauseError`, and the server
never hears about it.

The compiler reads guards as well. If you write
`Server.create_forum(server, name: "Elixir")`, which passes a keyword list, you
get a warning before the code even runs.

### Bad data from outside

Anything that a visitor can type should end in `{:error, …}` and never in a
crash. The board has a hole there. In Elixir, `<<255, 255, 255>>` is a string of
three bytes, but those bytes aren't valid **UTF-8**, the encoding that Elixir
uses for text. Nothing stops a browser from sending them:

```elixir iex
iex> ElxrBB.Board.Topic.new(%{title: <<255, 255, 255>>})
** (ArgumentError) argument error
```

The regular expression in `slugify` refuses to read text that isn't valid, so
one bad title would stop the server and take the whole board with it.

The check for "is this text?" only looked at whether the value was a binary. Edit
`lib/elxrbb/board/validation.ex`:

```diff file=lib/elxrbb/board/validation.ex
@@ -38,7 +38,7 @@
 
     cond do
       blank?(value) -> []
-      not is_binary(value) -> [{field, "must be text"}]
+      not text?(value) -> [{field, "must be text"}]
       String.length(value) < min -> [{field, "must be at least #{min} characters"}]
       String.length(value) > max -> [{field, "must be at most #{max} characters"}]
       true -> []
@@ -72,4 +72,6 @@
   defp trim(value), do: value
 
   defp blank?(value), do: value in [nil, ""]
+
+  defp text?(value), do: is_binary(value) and String.valid?(value)
 end
```

And add the case to `test/elxrbb/board/validation_test.exs`:

```diff file=test/elxrbb/board/validation_test.exs
@@ -27,6 +27,7 @@
 
   test "a value that is not text is an error, not a crash" do
     assert User.new(%{username: 42}) == {:error, [username: "must be text"]}
+    assert Topic.new(%{title: <<255, 255, 255>>}) == {:error, [title: "must be text"]}
   end
 
   test "a username cannot smuggle in a second line" do
```

## Test it

Create `test/elxrbb/board/server_test.exs`:

```elixir file=test/elxrbb/board/server_test.exs
defmodule ElxrBB.Board.ServerTest do
  use ExUnit.Case, async: true

  alias ElxrBB.Board.Server

  setup do
    server = start_supervised!(Server)
    {:ok, ada} = Server.create_user(server, %{username: "ada"})
    {:ok, forum} = Server.create_forum(server, %{name: "Elixir & OTP"})
    {:ok, topic} = Server.create_topic(server, forum.id, ada.id, %{title: "Hello", body: "First"})

    %{server: server, ada: ada, forum: forum, topic: topic}
  end

  test "remembers what earlier requests did", context do
    %{server: server, ada: ada, forum: forum, topic: topic} = context

    assert Server.fetch_user(server, ada.id) == {:ok, ada}
    assert Server.fetch_forum(server, forum.id) == {:ok, forum}
    assert Server.fetch_topic(server, topic.id) == {:ok, topic}
    assert Server.list_forums(server) == [forum]
    assert Server.list_topics(server, forum.id) == [topic]
    assert [%{body: "First"}] = Server.list_posts(server, topic.id)
  end

  test "a change that fails leaves the board as it was", %{server: server, forum: forum} do
    assert Server.create_forum(server, %{name: ""}) == {:error, [name: "is required"]}
    assert Server.list_forums(server) == [forum]
  end

  test "replies sent at the same moment are all kept", context do
    %{server: server, ada: ada, topic: topic} = context

    1..100
    |> Enum.map(fn n ->
      Task.async(fn -> Server.create_post(server, topic.id, ada.id, %{body: "Reply #{n}"}) end)
    end)
    |> Task.await_many()

    posts = Server.list_posts(server, topic.id)
    assert length(posts) == 101
    assert posts |> Enum.uniq_by(& &1.id) |> length() == 101
  end

  test "only one of many people can claim a username", %{server: server} do
    results =
      1..50
      |> Enum.map(fn _ ->
        Task.async(fn -> Server.create_user(server, %{username: "bob"}) end)
      end)
      |> Task.await_many()

    assert Enum.count(results, &match?({:ok, _user}, &1)) == 1
  end

  # Written out in the call, this mistake would be a compiler warning. The tag
  # hides it, so the guard has to catch it while the test runs.
  @tag attrs: [name: "A list, not a map"]
  test "a caller's mistake stops the caller, not the server", context do
    %{server: server, forum: forum, attrs: attrs} = context

    assert_raise FunctionClauseError, fn -> Server.create_forum(server, attrs) end
    assert Server.list_forums(server) == [forum]
  end
end
```

`start_supervised!` starts a server for one test and stops it when the test ends.
Each test has its own, so they can all run at the same time.

The third and fourth tests are why the server exists. A hundred replies arrive
together and none are lost. Fifty people ask for the same username and one gets
it. Checking that a name is free and then taking it are two steps, but the
server finishes one request before it starts the next, so nothing can come
between them.

```console run
$ mix check
Result: 30 passed (4 doctests, 26 tests)
```

## What is missing

The board is now safe from two people changing it at once. Two problems are left:

- **Everything is in one process's memory.** If the server stops, for any
  reason, every post is gone.
- **Everyone waits in the same line.** That's what you want for changes. But
  reading a topic also has to wait its turn, although reading can't harm
  anything.

In lesson 4 you'll crash the server on purpose, have it restarted for you, and
move the data to a place where many processes can read it at once.

## What to take away

- A process has its own memory. Processes affect each other only by sending
  messages.
- A process remembers by calling itself with a new value.
- A GenServer is that loop with the difficult parts done. You write the
  callbacks.
- The client functions run in the caller, and the callbacks run in the server.
- One process that handles one message at a time needs no locks. It's also a
  line that everyone has to stand in.

## Exercises

1. Go back to the hand-written server and make it notice at once that the server
   has gone. Look up `Process.monitor/1`. How close does your `call` get to
   `GenServer.call`?
2. Add a `:slow` request whose `handle_call` runs `Process.sleep(3_000)`. Send
   it from a task, then call `list_forums`. How long do you wait? What happens
   if the sleep is six seconds?
3. Send the server a message that it doesn't expect: `send(server, :hello)`.
   What does GenServer do with it? Find the callback that lets you decide.

---

Next: [Lesson 4, "Supervision and ETS"](04-supervision-and-ets.md).
