# Lesson 11: Reliable events with Oban

An event reaches every page that's open right now, and that's all it promises. If the
server stops between saving a post and announcing it, nobody hears about it. If a
listener is down, it misses the event for good.

For a page that's fine, because the page reads the board again when it comes back. Other
work gets no second look. In this lesson the forum tells a chat room about each new
topic. The chat service may be down for an hour, and the message should still arrive.

Start in the project from [lesson 10](10-postgresql-behind.md).

## Why not a process?

You could write a GenServer that subscribes to events and sends a request for each
one. Think about how it would fail:

- The chat service is down. The GenServer has to remember the message, wait and try
  again. If it restarts in the meantime, its memory is empty.
- The server loses power after saving the topic. The event was never sent.
- Two servers run the forum, and both hear the event. The chat room gets the message
  twice.

Lesson 10 had a rule for this: what must outlive a process belongs in the database. So
write down the work itself. A **job** is a row in a table that says what has to be done.
If you save it in the same transaction as the topic, there's no gap, because either both
exist or neither does.

**[Oban](https://hexdocs.pm/oban)** is a library that keeps jobs in PostgreSQL, runs
them, and tries again when one fails.

## Install it

Edit `mix.exs`. **Req** is an HTTP client:

```diff file=mix.exs
@@ -52,6 +52,8 @@
       {:bandit, "~> 1.5"},
       {:ecto_sql, "~> 3.13"},
       {:postgrex, "~> 0.20"},
+      {:oban, "~> 2.24"},
+      {:req, "~> 0.7"},
       {:lazy_html, "~> 0.1", only: :test}
     ]
   end
```

```console run
$ mix deps.get
```

Jobs need a table, and Oban brings the migration for it. Create
`priv/repo/migrations/20260102000000_add_jobs.exs`:

```elixir file=priv/repo/migrations/20260102000000_add_jobs.exs
defmodule ElxrBB.Repo.Migrations.AddJobs do
  use Ecto.Migration

  def up, do: Oban.Migration.up(version: 14)
  def down, do: Oban.Migration.down(version: 1)
end
```

The version number matters. When a later Oban needs a change to its table, you write a
new migration with the new number, and this one keeps its meaning.

Edit `config/config.exs`:

```diff file=config/config.exs
@@ -2,6 +2,14 @@
 
 config :elxrbb, ecto_repos: [ElxrBB.Repo]
 
+# Jobs are kept in the database. Finished ones are deleted after a week, and a job
+# whose server disappeared while it ran is started again.
+config :elxrbb, Oban,
+  repo: ElxrBB.Repo,
+  queues: [chat: 1],
+  pruner: [max_age: {7, :days}],
+  lifeline: [rescue_after: {5, :minutes}]
+
 config :elxrbb, ElxrBBWeb.Endpoint,
   adapter: Bandit.PhoenixAdapter,
   url: [host: "localhost"],
```

A **queue** is a line of jobs with a limit. `chat: 1` runs one at a time on each server.
Work of another kind would get a queue of its own, so that a slow chat service can't
hold it up.

The last two settings look after the table. The pruner deletes old jobs that are
finished. The lifeline finds jobs that have been running for five minutes, which here
can only mean that their server disappeared, and lets another one take them.

Add Oban to `lib/elxrbb/application.ex`:

```diff file=lib/elxrbb/application.ex
@@ -10,6 +10,7 @@
     children = [
       ElxrBB.Repo,
       {ElxrBB.Board.Supervisor, :board},
+      {Oban, Application.fetch_env!(:elxrbb, Oban)},
       {Phoenix.PubSub, name: ElxrBB.PubSub},
       ElxrBBWeb.Endpoint
     ]
```

## Save the job with the change

Edit `lib/elxrbb/events.ex`:

```diff file=lib/elxrbb/events.ex
@@ -6,12 +6,18 @@
   `ElxrBB.Board.Event`. It can listen to a whole board (`:all`), to one forum
   (`{:forum, id}`) or to one topic (`{:topic, id}`).
 
-  Nothing is stored. A process hears only what happens while it is subscribed, so
-  subscribe first and read the board second.
+  A process hears only what happens while it is subscribed, so subscribe first and
+  read the board second.
+
+  Work that must not be lost is a job instead. `enqueue/1` saves one for each worker
+  in `@workers` that wants the event, in the same transaction as the change.
   """
 
   alias ElxrBB.Board.Event
 
+  # Each worker, and the types of event that it wants.
+  @workers [{ElxrBB.ChatRoom, [:topic_started]}]
+
   @type channel :: :all | {:forum, pos_integer()} | {:topic, pos_integer()}
 
   @doc false
@@ -31,6 +37,30 @@
     :ok
   end
 
+  @doc """
+  Saves the jobs that `event` leads to. Call this inside the transaction that makes
+  the change, so that both are saved or neither is.
+  """
+  @spec enqueue(Event.t()) :: :ok
+  def enqueue(%Event{} = event) do
+    jobs = for {worker, types} <- @workers, event.type in types, do: worker.new(args(event))
+    Oban.insert_all(jobs)
+    :ok
+  end
+
+  # A job is stored as JSON and may run much later. It gets ids, and looks up the
+  # records when it runs.
+  defp args(event) do
+    %{
+      type: event.type,
+      at: event.at,
+      record_id: event.record.id,
+      actor_id: event.actor_id,
+      forum_id: event.forum_id,
+      topic_id: event.topic_id
+    }
+  end
+
   @doc "Sends `event` once to each process that listens to any of its channels."
   @spec publish(atom(), Event.t()) :: :ok
   def publish(board, %Event{} = event) do
```

`@workers` is the list of who must not miss what. A **worker** is a module that knows
how to do one kind of job. Each worker gets a job of its own, so if one fails, the
others aren't repeated.

The job holds ids and not records. It's stored as JSON, which knows nothing of your
structs, and it may run hours later, when a copied title could be out of date.

The board needs a bigger change. The event has to be ready while the transaction is
still open, and every function must do the same steps in the same order, which is a good
reason to write the order down once. Edit `lib/elxrbb/board.ex`:

```diff file=lib/elxrbb/board.ex
@@ -2,8 +2,8 @@
   @moduledoc """
   The bulletin board: every change that can be made to it, and every way to read it.
 
-  A change runs in a database transaction. When it has been saved, `ElxrBB.Events`
-  announces it.
+  A change runs in a database transaction, together with the jobs that it leads to.
+  When it has been saved, `ElxrBB.Events` announces it.
   """
 
   import Ecto.Query
@@ -24,17 +24,21 @@
   @doc "Adds a user. Usernames that differ only by case count as the same name."
   @spec create_user(map()) :: {:ok, User.t()} | invalid()
   def create_user(attrs) do
-    with {:ok, user} <- %User{} |> User.changeset(attrs) |> Repo.insert() do
-      announce(:user_joined, user, user)
-    end
+    change(:user_joined, fn ->
+      with {:ok, user} <- %User{} |> User.changeset(attrs) |> Repo.insert() do
+        {:ok, {user, user}}
+      end
+    end)
   end
 
   @doc "Adds a forum. Names that produce the same slug count as the same name."
   @spec create_forum(map()) :: {:ok, Forum.t()} | invalid()
   def create_forum(attrs) do
-    with {:ok, forum} <- %Forum{} |> Forum.changeset(attrs) |> Repo.insert() do
-      announce(:forum_created, nil, forum)
-    end
+    change(:forum_created, fn ->
+      with {:ok, forum} <- %Forum{} |> Forum.changeset(attrs) |> Repo.insert() do
+        {:ok, {nil, forum}}
+      end
+    end)
   end
 
   @doc """
@@ -44,11 +48,13 @@
   """
   @spec create_topic(id(), id(), map()) :: {:ok, Topic.t()} | invalid() | not_found()
   def create_topic(forum_id, user_id, attrs) do
-    with {:ok, _forum} <- fetch_forum(forum_id),
-         {:ok, user} <- fetch_user(user_id),
-         {:ok, topic} <- Repo.transact(fn -> insert_topic(forum_id, user, attrs) end) do
-      announce(:topic_started, user, topic)
-    end
+    change(:topic_started, fn ->
+      with {:ok, _forum} <- fetch_forum(forum_id),
+           {:ok, user} <- fetch_user(user_id),
+           {:ok, topic} <- insert_topic(forum_id, user, attrs) do
+        {:ok, {user, topic}}
+      end
+    end)
   end
 
   defp insert_topic(forum_id, user, attrs) do
@@ -68,11 +74,13 @@
   """
   @spec create_post(id(), id(), map()) :: {:ok, Post.t()} | invalid() | not_found()
   def create_post(topic_id, user_id, attrs) do
-    with {:ok, topic} <- fetch_topic(topic_id),
-         {:ok, user} <- fetch_user(user_id),
-         {:ok, post} <- Repo.transact(fn -> insert_post(topic, user, attrs) end) do
-      announce(:reply_posted, user, post)
-    end
+    change(:reply_posted, fn ->
+      with {:ok, topic} <- fetch_topic(topic_id),
+           {:ok, user} <- fetch_user(user_id),
+           {:ok, post} <- insert_post(topic, user, attrs) do
+        {:ok, {user, post}}
+      end
+    end)
   end
 
   # The post and the numbers on its topic change together, or not at all. Two replies
@@ -111,29 +119,24 @@
   @spec edit_post(id(), id(), map()) ::
           {:ok, Post.t()} | invalid() | not_found() | not_allowed()
   def edit_post(post_id, user_id, attrs) do
-    result =
-      Repo.transact(fn ->
-        with {:ok, post} <- lock_own_post(post_id, user_id) do
-          post |> Post.edit(attrs) |> Repo.update()
-        end
-      end)
-
-    with {:ok, post} <- result, do: announce(:post_edited, post.user, post)
+    change(:post_edited, fn ->
+      with {:ok, post} <- lock_own_post(post_id, user_id),
+           {:ok, post} <- post |> Post.edit(attrs) |> Repo.update() do
+        {:ok, {post.user, post}}
+      end
+    end)
   end
 
   @doc "Deletes a post, leaving its place in the topic. Only its author may do this."
   @spec delete_post(id(), id()) :: {:ok, Post.t()} | not_found() | not_allowed()
   def delete_post(post_id, user_id) do
-    result =
-      Repo.transact(fn ->
-        with {:ok, post} <- lock_own_post(post_id, user_id),
-             {:ok, post} <- post |> Post.delete() |> Repo.update() do
-          Repo.update_all(from(t in Topic, where: t.id == ^post.topic_id), inc: [post_count: -1])
-          {:ok, Post.redact(post)}
-        end
-      end)
-
-    with {:ok, post} <- result, do: announce(:post_deleted, post.user, post)
+    change(:post_deleted, fn ->
+      with {:ok, post} <- lock_own_post(post_id, user_id),
+           {:ok, post} <- post |> Post.delete() |> Repo.update() do
+        Repo.update_all(from(t in Topic, where: t.id == ^post.topic_id), inc: [post_count: -1])
+        {:ok, {post.user, Post.redact(post)}}
+      end
+    end)
   end
 
   # Nobody else can change the post until this transaction ends. Without the lock,
@@ -217,14 +220,31 @@
     |> Enum.map(&Post.redact/1)
   end
 
-  ## Announcing
+  ## Saving and announcing
+
+  # Every change goes through here. `fun` makes the change, and returns who did it
+  # and what it happened to. The jobs are saved with it. Open pages hear about it
+  # after the commit, because until then nobody else can see it.
+  defp change(type, fun) do
+    result =
+      Repo.transact(fn ->
+        with {:ok, {actor, record}} <- fun.() do
+          event = event(type, actor, record)
+          Events.enqueue(event)
+          {:ok, event}
+        end
+      end)
+
+    with {:ok, event} <- result do
+      Events.publish(:board, event)
+      {:ok, event.record}
+    end
+  end
 
-  # Call this after the transaction, never inside it. Until the change is committed,
-  # nobody else can see it.
-  defp announce(type, actor, record) do
+  defp event(type, actor, record) do
     {forum_id, topic_id} = location(record)
 
-    Events.publish(:board, %Event{
+    %Event{
       type: type,
       record: record,
       at: DateTime.utc_now(),
@@ -232,9 +252,7 @@
       actor: actor,
       forum_id: forum_id,
       topic_id: topic_id
-    })
-
-    {:ok, record}
+    }
   end
 
   defp location(%User{}), do: {nil, nil}
```

Read `change` near the end first. It takes a function, `fun`, that makes the change:

1. Open a transaction.
2. Make the change.
3. Save the jobs that it leads to.
4. Commit. From here on, nothing can be lost.
5. Tell the open pages.

If step 2 or 3 fails, the transaction undoes both. If the server stops between 4 and 5,
the pages miss an announcement, but the job is safe.

The functions above it only say what's different about them. A new kind of change can't
forget to announce itself, because `change` does it.

## Tell the chat room

Slack and several other chat services offer a **webhook**: an address that posts a
message to a channel when you send it a request. Create `lib/elxrbb/chat_room.ex`:

```elixir file=lib/elxrbb/chat_room.ex
defmodule ElxrBB.ChatRoom do
  @moduledoc """
  Tells a chat room, such as a Slack channel, about each new topic.

  It posts to the address in `CHAT_URL`. Without one it does nothing.

  A message can arrive twice. If the answer to a request gets lost, nobody can know
  whether the message was posted, and the job tries again.
  """

  # With 15 attempts, each after a longer wait, a job keeps trying for nine hours.
  use Oban.Worker, queue: :chat, max_attempts: 15
  use ElxrBBWeb, :verified_routes

  alias ElxrBB.Board

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"type" => "topic_started"} = args}) do
    case config()[:url] do
      nil -> :ok
      url -> tell(url, args)
    end
  end

  # A job that hangs would block the queue.
  @impl Oban.Worker
  def timeout(_job), do: :timer.seconds(30)

  defp tell(url, args) do
    with {:ok, topic} <- Board.fetch_topic(args["topic_id"]),
         {:ok, user} <- Board.fetch_user(args["actor_id"]) do
      text = "#{user.username} started “#{escape(topic.title)}”: #{url(~p"/topics/#{topic}")}"
      post(url, text)
    else
      {:error, reason} -> {:cancel, reason}
    end
  end

  # Oban does the retrying, so Req must not. A redirect could lead anywhere.
  defp post(url, text) do
    [url: url, json: %{text: text}, retry: false, redirect: false, receive_timeout: 10_000]
    |> Keyword.merge(Keyword.take(config(), [:plug]))
    |> Req.post()
    |> case do
      {:ok, %{status: status}} when status in 200..299 -> :ok
      {:ok, %{status: status}} when status in [408, 429] or status >= 500 -> {:error, status}
      {:ok, %{status: status}} -> {:cancel, status}
      {:error, exception} -> {:error, exception}
    end
  end

  # In Slack's format these three have a meaning: "<!channel>" alerts everyone.
  defp escape(text) do
    text
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end

  defp config, do: Application.get_env(:elxrbb, __MODULE__, [])
end
```

What `perform` returns decides what happens to the job:

| Result | Meaning | Here |
| --- | --- | --- |
| `:ok` | Done | The message was accepted |
| `{:error, reason}` | Try again later | No connection, or the service is busy |
| `{:cancel, reason}` | Stop, because trying again can't help | The channel was removed |

An exception counts as an error too. Don't rescue it, because Oban writes it down with
the job and tries again.

After each failure Oban waits about twice as long as before, which is called
**backoff**. The first tries come within a minute, in case it was a short hiccup, and
the last ones are hours apart. That way a service that's struggling isn't flooded with
requests.

### At least once

A job can run twice. Suppose the chat service posts the message, and then the connection
breaks before it can answer. The worker sees an error and tries again. No library can
prevent that, because from here you can't tell whether the message was posted. You get
to choose between "maybe never" and "maybe twice". Oban gives you the second, which is
called **at least once**.

So ask of every worker: what if this runs twice? For a chat message, a rare duplicate
does no harm. For a job that changes the database, make it **idempotent**, which means
that doing it twice has the same result as doing it once. "Set the status to sent" is
idempotent. "Add one to the count" isn't.

### The address

The worker needs addresses such as `~p"/topics/#{topic}"`, which were private to the
web modules. Edit `lib/elxrbb_web.ex`:

```diff file=lib/elxrbb_web.ex
@@ -3,7 +3,7 @@
   The setup that the web modules share.
 
   `use ElxrBBWeb, :live_view` is short for the lines in `live_view/0` below, and in
-  the same way for `:router` and `:html`.
+  the same way for `:router`, `:html` and `:verified_routes`.
   """
 
   def router do
@@ -35,7 +35,7 @@
     end
   end
 
-  defp verified_routes do
+  def verified_routes do
     quote do
       use Phoenix.VerifiedRoutes,
         endpoint: ElxrBBWeb.Endpoint,
```

Create `config/runtime.exs`:

```elixir file=config/runtime.exs
import Config

# This file is read when the application starts, not when it is compiled.
#
# Anyone who knows the address of the chat room can post there, so it is a secret
# and comes from the environment.
if config_env() != :test do
  config :elxrbb, ElxrBB.ChatRoom, url: System.get_env("CHAT_URL")
end
```

The other config files are read when the code is compiled. This one is read at every
start, so the same build can run in different places. Keep secrets out of the
repository, and out of the job too, since its arguments are stored in plain text.

## Test it

Edit `config/test.exs`:

```diff file=config/test.exs
@@ -11,6 +11,13 @@
 # The application's own counter must not save while no test lets it use the database.
 config :elxrbb, ElxrBB.Board.Views, interval: :timer.hours(1)
 
+# Jobs wait in the database until a test runs them, and requests go to the test.
+config :elxrbb, Oban, testing: :manual
+
+config :elxrbb, ElxrBB.ChatRoom,
+  url: "http://chat.test/secret",
+  plug: {Req.Test, ElxrBB.ChatRoom}
+
 # The tests call the endpoint directly, without opening a port.
 config :elxrbb, ElxrBBWeb.Endpoint,
   server: false,
```

With `testing: :manual`, a job stays in its table until the test runs it. `Req.Test`
answers the requests, so no test touches the network.

Edit `test/support/data_case.ex`:

```diff file=test/support/data_case.ex
@@ -12,6 +12,8 @@
 
   using do
     quote do
+      use Oban.Testing, repo: ElxrBB.Repo
+
       import ElxrBB.DataCase
     end
   end
```

Create `test/elxrbb/chat_room_test.exs`:

```elixir file=test/elxrbb/chat_room_test.exs
defmodule ElxrBB.ChatRoomTest do
  use ElxrBB.DataCase, async: true

  alias ElxrBB.{Board, ChatRoom}

  setup do
    {:ok, ada} = Board.create_user(%{username: "ada"})
    {:ok, forum} = Board.create_forum(%{name: "Elixir"})
    %{ada: ada, forum: forum}
  end

  test "a new topic is saved together with its job", %{ada: ada, forum: forum} do
    {:ok, topic} = Board.create_topic(forum.id, ada.id, %{title: "Hello", body: "First"})

    assert [_only_one] = all_enqueued(worker: ChatRoom)
    assert_enqueued(worker: ChatRoom, args: %{type: "topic_started", topic_id: topic.id})
  end

  test "a topic that is not saved leaves no job", %{ada: ada, forum: forum} do
    {:error, _changeset} = Board.create_topic(forum.id, ada.id, %{title: "Hello", body: ""})
    refute_enqueued(worker: ChatRoom)
  end

  test "a reply is not news for the chat room", %{ada: ada, forum: forum} do
    {:ok, topic} = Board.create_topic(forum.id, ada.id, %{title: "Hello", body: "First"})
    {:ok, _post} = Board.create_post(topic.id, ada.id, %{body: "Second"})
    assert [_only_one] = all_enqueued(worker: ChatRoom)
  end

  test "the message has the author, the title and a link", context do
    test = self()

    Req.Test.stub(ChatRoom, fn conn ->
      send(test, {:message, JSON.decode!(Req.Test.raw_body(conn))["text"]})
      Req.Test.text(conn, "ok")
    end)

    topic = start_topic(context, "Tabs & <!channel>")

    assert Oban.drain_queue(queue: :chat) == %{
             success: 1,
             failure: 0,
             cancelled: 0,
             discard: 0,
             snoozed: 0
           }

    assert_received {:message, text}

    assert text ==
             "ada started “Tabs &amp; &lt;!channel&gt;”: " <>
               "http://localhost/topics/#{topic.id}-tabs-channel"
  end

  test "it tries again after a failure that may pass", context do
    start_topic(context, "Hello")

    Req.Test.stub(ChatRoom, &Req.Test.transport_error(&1, :econnrefused))
    assert %{failure: 1} = Oban.drain_queue(queue: :chat)

    Req.Test.stub(ChatRoom, &Plug.Conn.send_resp(&1, 503, "busy"))
    assert %{failure: 1} = Oban.drain_queue(queue: :chat, with_scheduled: true)

    Req.Test.stub(ChatRoom, &Req.Test.text(&1, "ok"))
    assert %{success: 1} = Oban.drain_queue(queue: :chat, with_scheduled: true)
  end

  test "it gives up when the chat room says no", context do
    start_topic(context, "Hello")

    Req.Test.stub(ChatRoom, &Plug.Conn.send_resp(&1, 404, "no such room"))
    assert %{cancelled: 1} = Oban.drain_queue(queue: :chat)
  end

  defp start_topic(%{ada: ada, forum: forum}, title) do
    {:ok, topic} = Board.create_topic(forum.id, ada.id, %{title: title, body: "First"})
    topic
  end
end
```

The second test is why the job is saved inside the transaction: a topic that wasn't
saved leaves no job behind. In the test for failures, the same job survives a broken
connection and a busy server, and succeeds the third time.

The tests that save for real now leave a job as well. Edit
`test/elxrbb/board/concurrency_test.exs`:

```diff file=test/elxrbb/board/concurrency_test.exs
@@ -13,7 +13,7 @@
   setup do
     on_exit(fn ->
       Sandbox.unboxed_run(Repo, fn ->
-        Enum.each([Post, Topic, Forum, User], &Repo.delete_all/1)
+        Enum.each([Oban.Job, Post, Topic, Forum, User], &Repo.delete_all/1)
       end)
     end)
 
```

```console run
$ mix check
Result: 69 passed (3 doctests, 66 tests)
```

## Break it

Update your database:

```console run
$ mix ecto.migrate
```

You don't need a Slack account to see this work. Start the forum with an address where
nobody answers:

```console
$ CHAT_URL=http://localhost:9999 iex -S mix phx.server
```

In PowerShell, run `$env:CHAT_URL = "http://localhost:9999"` first, and then the rest.
Start a topic:

```elixir example
alias ElxrBB.Board
Board.create_topic(1, 1, %{title: "Is anyone there?", body: "Hello?"})
```

Then look at the job:

```elixir example
import Ecto.Query
ElxrBB.Repo.all(from j in Oban.Job, select: {j.state, j.attempt, j.errors})
```

It's `"retryable"`, and the error says `econnrefused`: the connection was refused. Now
be cruel. Close the terminal window without stopping anything. Open a new one, start the
forum in the same way, and give it a chat room. This one prints what it receives:

```elixir example
chat = fn conn, _opts ->
  {:ok, body, conn} = Plug.Conn.read_body(conn)
  IO.puts("The chat room got: " <> body)
  Plug.Conn.send_resp(conn, 200, "ok")
end

Bandit.start_link(plug: chat, port: 9999)
```

Within a few minutes the message arrives. If you don't want to wait, tell Oban to try
the jobs that failed again now:

```elixir example
import Ecto.Query
Oban.retry_all_jobs(from j in Oban.Job, where: j.state == "retryable")
```

The process that started this work is long gone, and the work was done anyway.

To use a real channel, create an
[incoming webhook](https://docs.slack.dev/messaging/sending-messages-using-incoming-webhooks)
in Slack and put its address in `CHAT_URL`.

## Which one to use

You now have two ways to react to something that happened:

| | Events | Jobs |
| --- | --- | --- |
| Who gets it | Every process that listens now | One worker, on one server |
| If nobody is there | It's gone | It waits |
| If it fails | Nothing happens | It's tried again |
| Speed | At once | Usually well under a second |
| Use it for | Open pages, lists in memory | Email, other services, slow work |

Don't make everything a job. An open page wants to know now or not at all, and a job to
refresh a page that was closed an hour ago is wasted work.

## What is missing

Everyone who can reach `iex` can post as anybody. The forum needs accounts, so that
visitors can write for themselves, and only as themselves. Lesson 12 lets them sign in,
and lesson 13 lets them write.

## What to take away

- If work must not be lost, save it in the same transaction as the change that causes
  it.
- Put ids in a job, and look up the records when it runs.
- Return an error if trying again may help, and cancel if it can't.
- A job runs at least once. Decide what happens if it runs twice.
- Use events for who is listening now, and jobs for what must happen.

## Exercises

1. Tell the chat room about new members too. What do you have to change, and what do
   you not have to touch?
2. When a service answers 429, it often says how long to wait, in a header called
   `retry-after`. Read about `{:snooze, seconds}` in Oban's documentation and obey the
   header.
3. A job runs for a topic whose title was changed after it was created. Which title
   does the chat room see? When would you want the other one?

---

Next: [Lesson 12, "Accounts and signing in"](12-accounts-and-signing-in.md).
