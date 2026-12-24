# Lesson 7: Presence

Most forums show who is online. It looks like a small feature, but it is awkward to
build on top of a database, and here you will need about 20 lines of working code.

Start in the project from [lesson 6](06-events.md).

## The low-tech way

Plain HTTP has no "goodbye". Someone asks for a page, gets it, and the server hears
no more from them. They may be reading, or they may have closed the laptop. A forum
that has only page loads to go on usually does this:

1. Each time someone loads a page, write the time to a `last_seen_at` column.
2. Treat everyone seen in the last five minutes as online.
3. Run a job now and then to clean up old rows.

That is a database write for every page view, and the answer is still a guess. For
up to five minutes, someone who has left is shown as online. Someone who spends ten
minutes on a long topic is shown as gone.

It is simple, and it works anywhere. If all you want is "active today", it is still
a good choice.

## Keep the line open

A **WebSocket** removes most of the guesswork. It is a connection between the browser
and the server that stays open, and either side can send a message at any time. The
server no longer has to work out who is there from old page loads:

- **Closing.** When a tab is closed, the connection closes, and the server knows
  within moments.
- **Heartbeats.** If a laptop loses its network, nothing says goodbye. So the browser
  sends a small message at regular times, and the server gives up when they stop.
  Phoenix sends one every 30 seconds, and closes a connection that has been silent
  for 60.
- **Activity.** An open tab does not mean that someone is looking at it. The browser
  can also report that the tab is hidden, or that nobody has touched the keyboard for
  a while. That is how chat programs tell "online" from "away".

You still need somewhere to keep the answer. Many systems store it in a fast shared
database such as Redis, where each entry expires unless a heartbeat renews it. On the
BEAM there is a shorter way.

## A page is a process

From lesson 9, every open page will have a WebSocket, and a process on the server at
the other end of it. Phoenix calls this LiveView. When the connection closes, or its
heartbeats stop, the process ends.

So the question "is Ada online?" becomes "is there a live process that belongs to
Ada?" The BEAM always knows which processes are alive. In lesson 6 you used `:pg`,
which takes a process out of its groups when it ends. That was a convenience for
events. For presence, it is the whole feature.

Create `lib/elxrbb/presence.ex`:

```elixir file=lib/elxrbb/presence.ex
defmodule ElxrBB.Presence do
  @moduledoc """
  Knows who is on a board right now, on every connected node.

  A process enters on behalf of a user, and is taken out when it ends. Nothing has
  to tidy up. A place is the whole `:board` or one `{:topic, id}`. Visitors who are
  not signed in enter with `nil` as their user id.
  """

  @type place :: :board | {:topic, pos_integer()}
  @type user_id :: pos_integer() | nil

  @doc false
  def child_spec(_arg) do
    %{id: __MODULE__, start: {:pg, :start_link, [__MODULE__]}}
  end

  @doc "Marks the calling process as `user_id` being in `place`."
  @spec enter(atom(), user_id(), place()) :: :ok
  def enter(board, user_id, place \\ :board) do
    :pg.join(__MODULE__, {board, place, user_id}, self())
  end

  @doc "Takes the calling process out again, if it is going to live on."
  @spec leave(atom(), user_id(), place()) :: :ok
  def leave(board, user_id, place \\ :board) do
    _ = :pg.leave(__MODULE__, {board, place, user_id}, self())
    :ok
  end

  @doc "Lists the ids of the users in `place`. A user with two pages open is listed once."
  @spec users(atom(), place()) :: [pos_integer()]
  def users(board, place \\ :board) do
    ids =
      for {^board, ^place, user_id} when user_id != nil <- :pg.which_groups(__MODULE__),
          do: user_id

    Enum.sort(ids)
  end

  @doc "Counts the pages in `place` that visitors have open without signing in."
  @spec guests(atom(), place()) :: non_neg_integer()
  def guests(board, place \\ :board) do
    length(:pg.get_members(__MODULE__, {board, place, nil}))
  end

  @doc """
  Tells the calling process when anyone comes or goes, on any board.

  It receives `{ref, :join | :leave, {board, place, user_id}, pids}`, where `ref` is
  the value returned here. Take that as a sign to ask for `users/2` again.
  """
  @spec watch() :: reference()
  def watch do
    {ref, _groups} = :pg.monitor_scope(__MODULE__)
    ref
  end
end
```

The name of each group holds the answer. A group is called
`{board, place, user_id}`, so the list of groups is a list of who is where.

- **Two tabs.** If Ada has two pages open, two processes are in one group. She is
  listed once, and she stays until both are closed. No code was needed for that.
- **Guests.** All visitors who have not signed in share the group with `nil` as its
  user id. You can count its members, but there is no one to list.
- **`for` with pins.** `{^board, ^place, user_id} when user_id != nil` picks only the
  groups that fit. As in lesson 2, whatever does not match is skipped. A guard works
  here as well.

`watch` tells a process when anyone comes or goes, so that a page can update its
list. It is not an event on the board. "Ada opened a tab" changes nothing that
needs to be kept, and there would be a great many of them. Lesson 6 was about things
that **happened**. This is about what is **true now**, and you can always ask again.

`Presence` has its own `:pg`, apart from the one for events. Start it in
`lib/elxrbb/application.ex`:

```diff file=lib/elxrbb/application.ex
@@ -8,10 +8,12 @@
   @impl true
   def start(_type, _args) do
     # Each child needs the ones above it, and restarts if one of them does. The
-    # store needs nothing, so no other crash can reach the data.
+    # store needs nothing, so no other crash can reach the data. Presence is above
+    # the server, because open pages stay open when the server crashes.
     children = [
       {ElxrBB.Board.Store, :board},
       ElxrBB.Events,
+      ElxrBB.Presence,
       {ElxrBB.Board.Server, :board},
       {ElxrBB.Board.Recent, board: :board, name: ElxrBB.Board.Recent}
     ]
```

Its place in the list matters. If it were below the server, a crash of the server
would restart it with an empty list. Everyone's pages would still be open, but
nobody would be shown as online. Before you add a child to a `:rest_for_one` list,
ask what should happen to it when each of the ones above it stops.

## Use it

There are no web pages yet, so this makes a process that stands in for one. It says
that it has entered, and then sleeps for as long as the "page" is open. Restart
`iex -S mix` first:

```elixir iex
iex> alias ElxrBB.Presence
iex> open_page = fn user_id ->
...>   me = self()
...>   page = spawn(fn ->
...>     Presence.enter(:board, user_id)
...>     send(me, :entered)
...>     Process.sleep(:infinity)
...>   end)
...>   receive do
...>     :entered -> page
...>   end
...> end
iex> ada = open_page.(1)
iex> _ada_again = open_page.(1)
iex> bob = open_page.(2)
iex> Presence.users(:board)
[1, 2]
iex> Process.exit(ada, :kill)
iex> Process.exit(bob, :kill)
iex> Process.sleep(100)
iex> Presence.users(:board)
[1]
```

`:kill` ends a process with no chance to say goodbye, which is what happens when a
laptop loses its connection or the page crashes. Bob is gone. Ada still has one page
open.

## When a whole server disappears

`:pg` shares its groups between nodes, so people on every node are in the list. If a
node goes away, all of its processes go with it, and the others remove them.

That is worth a test, because it is easy to get wrong. When presence is stored in a
table, the rows of a dead server stay behind until they are too old. Edit `test/elxrbb/cluster_test.exs`:

```diff file=test/elxrbb/cluster_test.exs
@@ -2,7 +2,7 @@
   use ExUnit.Case
 
   alias ElxrBB.Board.{Event, Server}
-  alias ElxrBB.Events
+  alias ElxrBB.{Events, Presence}
 
   @moduletag :cluster
 
@@ -34,6 +34,22 @@
     assert Server.fetch_forum(:board, forum.id) == {:error, {:not_found, :forum}}
   end
 
+  test "people on a node that goes away are no longer online", %{peer: peer, node: node} do
+    ref = Presence.watch()
+
+    # An agent is a process that holds a value and runs functions on it. This one
+    # holds :board, so it calls Presence.enter(:board, 42) on the other node.
+    {:ok, page} = :erpc.call(node, Agent, :start, [Function, :identity, [:board]])
+    :ok = :erpc.call(node, Agent, :get, [page, Presence, :enter, [42]])
+
+    assert_receive {^ref, :join, {:board, :board, 42}, [^page]}, 1_000
+    assert Presence.users(:board) == [42]
+
+    :peer.stop(peer)
+    assert_receive {^ref, :leave, {:board, :board, 42}, [^page]}, 1_000
+    assert Presence.users(:board) == []
+  end
+
   defp wait_until(check, tries \\ 100) do
     cond do
       check.() -> :ok
```

An **agent** is a small GenServer from the standard library that only holds a value.
You need one here because `:erpc.call` runs a function in a temporary process.
If that process entered, it would be gone again at once.

## What it cannot tell you

**How long ago someone was here.** Once a process has ended, nothing is left. "Last
seen on Tuesday" needs a stored time, written once when the last page closes rather
than on every view.

**That a machine has lost its power.** When a node stops normally, its connections
close and the others know at once. If the power fails or a cable is cut, nothing
closes. The others notice when it stops answering, which takes about a minute by
default.

**What is on the other side of a broken network.** If two nodes cannot reach each
other, each believes that the other is gone and shows only its own people. When the
connection returns, the lists are joined again. For a list of who is online that is
fine. For something like a bank balance it would not be.

## Where this fits

This is a simple version of presence. It knows one thing, which is whether someone
has a page open. For a forum that is enough. Larger systems add more:

- **More detail.** `Phoenix.Presence` comes with Phoenix. It keeps extra information
  with each person, such as "away" or "typing", and sends browsers only what changed.
  It does not use `:pg`. Each node keeps its own list and regularly tells the others
  what is new.
- **Patience.** On a train, a phone may lose its connection and return five seconds
  later. Here that person leaves and enters again, and the list flickers. Many
  systems wait a little before they show that someone has left.
- **Activity.** Our list counts a tab that was forgotten yesterday. You would need the
  signals from the browser that are described above.

All of them rest on the same idea as the code in this lesson: a connection has a
process, and when the process ends, the person has left.

## Test it

Create `test/elxrbb/presence_test.exs`:

```elixir file=test/elxrbb/presence_test.exs
defmodule ElxrBB.PresenceTest do
  use ExUnit.Case, async: true

  alias ElxrBB.Presence

  # Each test uses its own name as the board, so that they do not see each other.
  setup %{test: board} do
    %{board: board, ref: Presence.watch()}
  end

  test "a user is present for as long as the page is open", %{board: board, ref: ref} do
    page = open_page(board, 1)
    assert Presence.users(board) == [1]

    Process.exit(page, :kill)
    assert_receive {^ref, :leave, {^board, :board, 1}, [^page]}
    assert Presence.users(board) == []
  end

  test "a user with two pages open is listed once, until both close", context do
    %{board: board, ref: ref} = context
    [one, two] = [open_page(board, 1), open_page(board, 1)]
    assert Presence.users(board) == [1]

    Process.exit(one, :kill)
    assert_receive {^ref, :leave, {^board, :board, 1}, [^one]}
    assert Presence.users(board) == [1]

    Process.exit(two, :kill)
    assert_receive {^ref, :leave, {^board, :board, 1}, [^two]}
    assert Presence.users(board) == []
  end

  test "each topic has its own readers", %{board: board} do
    open_page(board, 2, {:topic, 7})
    open_page(board, 1, {:topic, 7})
    open_page(board, 3, {:topic, 8})

    assert Presence.users(board, {:topic, 7}) == [1, 2]
    assert Presence.users(board) == []
  end

  test "guests are counted, not listed", %{board: board} do
    for _ <- 1..3, do: open_page(board, nil)

    assert Presence.guests(board) == 3
    assert Presence.users(board) == []
  end

  test "a process can leave without ending", %{board: board} do
    Presence.enter(board, 1)
    assert Presence.users(board) == [1]
    Presence.leave(board, 1)
    assert Presence.users(board) == []
  end

  # Starts a process that stands in for an open page, and waits until it is present.
  defp open_page(board, user_id, place \\ :board) do
    test = self()

    page =
      spawn(fn ->
        Presence.enter(board, user_id, place)
        send(test, {:entered, self()})
        Process.sleep(:infinity)
      end)

    assert_receive {:entered, ^page}
    on_exit(fn -> Process.exit(page, :kill) end)
    page
  end
end
```

None of these tests sleeps for a fixed time and hopes that it was long enough. They
wait for the message from `watch`, which arrives after the list is up to date.

```console run
$ mix check
Result: 56 passed (4 doctests, 52 tests)
```

## What is missing

You know who is reading a topic at this moment. You do not know how many people have
ever read it. That is a number that goes up all day, on every page, and it must not
turn back into a database write for each view. Lesson 8 is about counting, and about
the counts that you can afford to get slightly wrong.

## What to take away

- If something should last exactly as long as a page is open, tie it to the process
  behind the page.
- Do not write code to tidy up when the BEAM already does it.
- Events are for what happened. Presence is for what is true now. Do not use one to
  imitate the other.
- A stored "last seen" time is a guess. An open connection with heartbeats is much
  closer to the truth. Whether anyone is looking at the page is a third question.
- In a cluster, "gone" and "cannot be reached" look the same.

## Exercises

1. Add `Presence.places(board, user_id)`, which lists the places where a user is now.
2. `users/2` looks through every group on every board. How would you find the
   readers of one topic if there were 50,000 groups? Think about what the group's
   name would have to be.
3. Suppose the browser tells a page's process when its tab is hidden and when it is
   shown again. How would you list Ada as "away"? She may have two tabs, and only one
   of them hidden.
4. Add "Bob is typing" to a topic. Which process should enter, where, and when should
   it leave?

---

Next: [Lesson 8, "Counters"](08-counters.md).
