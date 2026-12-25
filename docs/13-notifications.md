# Lesson 13: Notifications

Someone answers your question, and you find out only if you happen to look. In this
lesson the forum tells you: with a number at the top of every page, and with an email
if you are not around.

This is also a test of the design. A good foundation should let you add a feature
without opening up the old ones. You will add this one without changing a line of
`ElxrBB.Board`.

Start in the project from [lesson 12](12-accounts-and-ownership.md).

## Who wants to know?

First decide what should happen, before you write any code:

- The author of a topic hears about every reply in it.
- The author of a post hears about direct answers to it.
- Nobody hears about the same post twice, or about their own posts.
- If a post is deleted, its notification goes with it.
- Reading the topic counts as having seen the replies.
- An email is for people who are away. If you saw the reply on the page, you do not
  need one. If ten replies come at once, one email is enough.

## Remember who was told

Create `priv/repo/migrations/20260104000000_create_notifications.exs`:

```elixir file=priv/repo/migrations/20260104000000_create_notifications.exs
defmodule ElxrBB.Repo.Migrations.CreateNotifications do
  use Ecto.Migration

  def change do
    create table(:notifications) do
      add :user_id, references(:users), null: false
      add :post_id, references(:posts), null: false
      add :read_at, :utc_datetime_usec
      add :emailed_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    # A person hears about a post once. This also finds a person's notifications.
    create unique_index(:notifications, [:user_id, :post_id])

    alter table(:accounts) do
      add :email_replies, :boolean, null: false, default: true
    end
  end
end
```

A new column needs a value for the accounts that already exist. `default: true` gives
them one.

Create `lib/elxrbb/notifications/notification.ex`:

```elixir file=lib/elxrbb/notifications/notification.ex
defmodule ElxrBB.Notifications.Notification do
  @moduledoc "Tells one user about one post."

  use Ecto.Schema

  @type t :: %__MODULE__{}

  schema "notifications" do
    belongs_to :user, ElxrBB.Board.User
    belongs_to :post, ElxrBB.Board.Post
    field :read_at, :utc_datetime_usec
    field :emailed_at, :utc_datetime_usec
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
```

There is no text in it. Which words to use is up to the page or the email that shows
it, and the post may be edited later.

## Listen to an event that already exists

The board has announced `:reply_posted` since lesson 6. In lesson 11 you made a list
of workers that must not miss an event. So this is all it takes to connect the two. Edit
`lib/elxrbb/events.ex`:

```diff file=lib/elxrbb/events.ex
@@ -16,7 +16,10 @@
   alias ElxrBB.Board.Event
 
   # Each worker, and the types of event that it wants.
-  @workers [{ElxrBB.ChatRoom, [:topic_started]}]
+  @workers [
+    {ElxrBB.ChatRoom, [:topic_started]},
+    {ElxrBB.Notifications.ReplyWorker, [:reply_posted]}
+  ]
 
   @type channel :: :all | {:forum, pos_integer()} | {:topic, pos_integer()}
 
```

Create `lib/elxrbb/notifications/reply_worker.ex`:

```elixir file=lib/elxrbb/notifications/reply_worker.ex
defmodule ElxrBB.Notifications.ReplyWorker do
  @moduledoc "Notifies the people whom a reply answers."

  use Oban.Worker, queue: :notifications

  alias ElxrBB.Notifications

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"type" => "reply_posted", "record_id" => post_id}}) do
    Notifications.notify(post_id)
  end
end
```

Why a job, when saving a few rows is quick? Because posting a reply should not get
slower or break when something is added to it. If there is a mistake in the
notifications, replies still work, and the jobs wait until you have fixed it.

Now the part that does the work. Create `lib/elxrbb/notifications.ex`:

```elixir file=lib/elxrbb/notifications.ex
defmodule ElxrBB.Notifications do
  @moduledoc """
  Tells members that somebody answered them.

  The board knows nothing about this. `ElxrBB.Events` starts a job for each reply, and
  the job calls `notify/1`.
  """

  import Ecto.Query

  alias ElxrBB.Board.Post
  alias ElxrBB.Notifications.{EmailWorker, Notification}
  alias ElxrBB.{PubSub, Repo}

  @doc """
  Notifies the author of the topic, and of the post that this one answers.

  It is safe to call this twice for the same post. The second time does nothing.
  """
  @spec notify(pos_integer()) :: :ok | {:error, term()}
  def notify(post_id) do
    post =
      Repo.one(from p in visible_posts(), where: p.id == ^post_id, preload: [:topic, :parent])

    # The post may have been deleted before the job ran.
    if post, do: save(post, recipients(post)), else: :ok
  end

  defp recipients(post) do
    [post.topic.user_id, post.parent && post.parent.user_id]
    |> Enum.uniq()
    |> Enum.reject(&(&1 in [nil, post.user_id]))
  end

  defp save(post, user_ids) do
    now = DateTime.utc_now()
    rows = for id <- user_ids, do: %{user_id: id, post_id: post.id, inserted_at: now}

    result =
      Repo.transact(fn ->
        # Only the rows that are new come back.
        {_count, new} =
          Repo.insert_all(Notification, rows,
            on_conflict: :nothing,
            conflict_target: [:user_id, :post_id],
            returning: [:user_id]
          )

        Enum.each(new, &Oban.insert!(EmailWorker.later(&1.user_id)))
        {:ok, new}
      end)

    with {:ok, new} <- result, do: Enum.each(new, &tell(&1.user_id))
  end

  ## Reading

  @doc "Lists the latest notifications of a user, newest first."
  @spec list(pos_integer()) :: [Notification.t()]
  def list(user_id) do
    Repo.all(
      from n in for_user(user_id),
        order_by: [desc: n.id],
        limit: 50,
        preload: [post: [:user, :topic]]
    )
  end

  @spec count_unread(pos_integer()) :: non_neg_integer()
  def count_unread(user_id), do: user_id |> unread() |> Repo.aggregate(:count)

  @doc "Marks everything as read, or only what is about the topic `:topic_id`."
  @spec mark_read(pos_integer(), topic_id: pos_integer()) :: :ok
  def mark_read(user_id, filters \\ []) do
    query =
      case filters[:topic_id] do
        nil -> unread(user_id)
        id -> from [post: p] in unread(user_id), where: p.topic_id == ^id
      end

    {count, _} = Repo.update_all(query, set: [read_at: DateTime.utc_now()])
    if count > 0, do: tell(user_id), else: :ok
  end

  ## Email

  @doc "Lists what a user has neither seen nor been sent, oldest first."
  @spec list_to_email(pos_integer()) :: [Notification.t()]
  def list_to_email(user_id) do
    Repo.all(
      from n in unread(user_id),
        where: is_nil(n.emailed_at),
        order_by: n.id,
        preload: [post: [:user, :topic]]
    )
  end

  @spec mark_emailed([Notification.t()]) :: :ok
  def mark_emailed(notifications) do
    ids = Enum.map(notifications, & &1.id)
    now = DateTime.utc_now()
    Repo.update_all(from(n in Notification, where: n.id in ^ids), set: [emailed_at: now])
    :ok
  end

  ## Queries

  defp unread(user_id), do: from(n in for_user(user_id), where: is_nil(n.read_at))

  # Nobody should be sent to a post that is gone.
  defp for_user(user_id) do
    from n in Notification,
      join: p in ^visible_posts(),
      on: p.id == n.post_id,
      as: :post,
      where: n.user_id == ^user_id
  end

  defp visible_posts, do: from(p in Post, where: is_nil(p.deleted_at))

  ## Open pages

  @doc """
  Subscribes the calling process to changes for one user.

  It receives `:notifications_changed`, and can then count or list them again.
  """
  @spec subscribe(pos_integer()) :: :ok | {:error, term()}
  def subscribe(user_id), do: Phoenix.PubSub.subscribe(PubSub, channel(user_id))

  defp tell(user_id) do
    Phoenix.PubSub.broadcast(PubSub, channel(user_id), :notifications_changed)
  end

  defp channel(user_id), do: "notifications:#{user_id}"
end
```

### Twice is the same as once

Lesson 11 promised that a job runs at least once, and warned that this can mean twice.
Here is what to do about it. The unique index allows one notification for each person
and post. `on_conflict: :nothing` tells PostgreSQL to skip a row that already exists
instead of raising an error. An insert that says what to do about an existing row is
often called an **upsert**.

`returning` then gives back only the rows that were really added. The email and the
message to open pages depend on those. The second time the job runs, the list is
empty, and nothing happens. That is what idempotent looks like in practice.

### A channel for one person

You have your own `Events` for things that happen on the board. This message is
different. It is meant for one person, and nobody else should receive it. So it goes
through `Phoenix.PubSub`, which has been running since lesson 9. The two work alike:
you subscribe to a name, and get what is sent to that name, on every node.

The message has no content. It says that something changed, and the page then asks the
database. You have used that idea since lesson 9.

## An email, but not yet

Create `lib/elxrbb/notifications/email_worker.ex`:

```elixir file=lib/elxrbb/notifications/email_worker.ex
defmodule ElxrBB.Notifications.EmailWorker do
  @moduledoc """
  Sends one email about all the replies that a member has not seen.

  The job waits for ten minutes. While it waits, a second job for the same person is
  not saved, so ten replies in ten minutes are one email. Someone who has read them
  by then gets no email at all.
  """

  use Oban.Worker,
    queue: :email,
    max_attempts: 10,
    unique: [period: :infinity, keys: [:user_id], states: [:scheduled, :available, :retryable]]

  use ElxrBBWeb, :verified_routes

  import Swoosh.Email

  alias ElxrBB.{Accounts, Mailer, Notifications}

  @wait_seconds 10 * 60

  @doc "The job for a user, to be done after a while."
  def later(user_id), do: new(%{user_id: user_id}, schedule_in: @wait_seconds)

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"user_id" => user_id}}) do
    with {:ok, address} <- Accounts.reply_address(user_id),
         [_ | _] = notifications <- Notifications.list_to_email(user_id),
         {:ok, _receipt} <- notifications |> email(address) |> Mailer.deliver() do
      Notifications.mark_emailed(notifications)
    else
      {:error, reason} -> {:error, reason}
      _nothing_to_send -> :ok
    end
  end

  @impl Oban.Worker
  def timeout(_job), do: :timer.seconds(30)

  defp email(notifications, address) do
    new()
    |> to(address)
    |> from(Application.fetch_env!(:elxrbb, Mailer)[:from])
    |> subject(subject(notifications))
    |> text_body("""
    #{Enum.map_join(notifications, "\n", &line/1)}

    You can turn these emails off in your settings: #{url(~p"/settings")}
    """)
  end

  defp subject([%{post: post}]), do: "#{post.user.username} replied to you"
  defp subject(notifications), do: "#{length(notifications)} replies to you"

  defp line(%{post: post}) do
    """
    #{post.user.username} in “#{post.topic.title}”:
    #{url(~p"/topics/#{post.topic}")}#post-#{post.id}
    """
  end
end
```

Two of Oban's options do most of the work:

- `schedule_in` saves the job now and runs it later. You need no timer and no process
  that sleeps, and a restart in the meantime changes nothing.
- `unique` with these `states` means: if a job for this person is still waiting, do not
  save another. The states leave out `executing`, because a job that is already
  writing its email could miss a reply that arrives at that moment.

When the ten minutes are over, the job looks at what is true **then**. Someone who has
read everything gets no email. Otherwise one email covers everything that is new,
which is called a **digest**. That is why the job holds a user id and not a list of
posts.

The receipt from the mail service comes first, and `mark_emailed` second. If the
server stops in between, the same email is sent again. The other order could mean that
it is never sent. For an email about a reply, twice is better than never.

### Whose address?

`Notifications` knows users, and users have no address. It has to ask `Accounts`, and
`Accounts` can say no. Edit `lib/elxrbb/accounts.ex`:

```diff file=lib/elxrbb/accounts.ex
@@ -143,6 +143,23 @@
     DateTime.diff(DateTime.utc_now(), session.inserted_at, :minute) < @recent_minutes
   end
 
+  ## Preferences
+
+  @spec set_preferences(Account.t(), map()) ::
+          {:ok, Account.t()} | {:error, Ecto.Changeset.t()}
+  def set_preferences(account, attrs) do
+    account |> Account.preferences(attrs) |> Repo.update()
+  end
+
+  @doc "Finds the address for emails about replies, unless the member turned them off."
+  @spec reply_address(pos_integer()) :: {:ok, String.t()} | :none
+  def reply_address(user_id) do
+    case Repo.get_by(Account, user_id: user_id, email_replies: true) do
+      nil -> :none
+      account -> {:ok, account.email}
+    end
+  end
+
   ## Sessions
 
   defp create_session(account) do
```

Edit `lib/elxrbb/accounts/account.ex`:

```diff file=lib/elxrbb/accounts/account.ex
@@ -17,6 +17,7 @@
     field :email, :string
     field :password, :string, virtual: true, redact: true
     field :password_hash, :string, redact: true
+    field :email_replies, :boolean, default: true
     timestamps(type: :utc_datetime_usec, updated_at: false)
   end
 
@@ -47,6 +48,12 @@
     |> hash_password()
   end
 
+  @doc "Checks a change to what the member wants to be told."
+  @spec preferences(t(), map()) :: Ecto.Changeset.t()
+  def preferences(account, attrs) do
+    account |> cast(attrs, [:email_replies]) |> validate_required([:email_replies])
+  end
+
   @doc "Returns an address in the form that the database keeps."
   @spec normalize(String.t() | nil) :: String.t() | nil
   def normalize(nil), do: nil
```

Anyone who gets an email that they did not ask for must be able to stop it. In many
countries that is the law, and it is good manners everywhere.

Two workers send emails now, so the sender's address moves to a place that they share.
Edit `config/config.exs`:

```diff file=config/config.exs
@@ -6,14 +6,16 @@
 # whose server disappeared while it ran is started again.
 config :elxrbb, Oban,
   repo: ElxrBB.Repo,
-  queues: [chat: 1, email: 5, cleanup: 1],
+  queues: [chat: 1, email: 5, cleanup: 1, notifications: 5],
   cron: [crontab: [{"@daily", ElxrBB.Accounts.Cleanup}]],
   pruner: [max_age: {7, :days}],
   lifeline: [rescue_after: {5, :minutes}]
 
 # Emails are kept in memory, to read at /dev/mailbox.
-config :elxrbb, ElxrBB.Mailer, adapter: Swoosh.Adapters.Local
-config :elxrbb, ElxrBB.Accounts.SignInEmail, from: {"elxrBB", "forum@localhost"}
+config :elxrbb, ElxrBB.Mailer,
+  adapter: Swoosh.Adapters.Local,
+  from: {"elxrBB", "forum@localhost"}
+
 config :swoosh, :api_client, Swoosh.ApiClient.Req
 
 # How slow it is to hash a password. This is what OWASP recommends for SHA-512.
```

And `lib/elxrbb/accounts/sign_in_email.ex`:

```diff file=lib/elxrbb/accounts/sign_in_email.ex
@@ -21,7 +21,7 @@
 
     new()
     |> to(email)
-    |> from(Application.fetch_env!(:elxrbb, __MODULE__)[:from])
+    |> from(Application.fetch_env!(:elxrbb, Mailer)[:from])
     |> subject("Sign in to elxrBB")
     |> text_body("""
     Open this page to sign in:
```

The notifications have a queue of their own. If a mail service is slow, the numbers on
the pages are still up to date.

## The number at the top

Create `lib/elxrbb_web/unread.ex`:

```elixir file=lib/elxrbb_web/unread.ex
defmodule ElxrBBWeb.Unread do
  @moduledoc """
  Keeps `@unread` up to date on every page: how many replies a member has not seen.

  The router runs `on_mount/4` after `ElxrBBWeb.Auth`, which says who the visitor is.
  """

  import Phoenix.Component, only: [assign: 2]
  import Phoenix.LiveView, only: [attach_hook: 4, connected?: 1]

  alias ElxrBB.Notifications
  alias ElxrBBWeb.NotificationsLive

  def on_mount(:default, _params, _session, %{assigns: %{current_account: nil}} = socket) do
    {:cont, assign(socket, unread: 0)}
  end

  def on_mount(:default, _params, _session, socket) do
    if connected?(socket), do: Notifications.subscribe(socket.assigns.current_account.user_id)
    {:cont, socket |> count() |> attach_hook(:unread, :handle_info, &handle_info/2)}
  end

  # The list of notifications wants this message as well. No other page needs it.
  defp handle_info(:notifications_changed, %{view: NotificationsLive} = socket) do
    {:cont, count(socket)}
  end

  defp handle_info(:notifications_changed, socket), do: {:halt, count(socket)}
  defp handle_info(_message, socket), do: {:cont, socket}

  defp count(socket) do
    assign(socket, unread: Notifications.count_unread(socket.assigns.current_account.user_id))
  end
end
```

This is the third `on_mount`, and they build on each other: who is this, who else is
here, and what is new for them. Edit `lib/elxrbb_web/router.ex`:

```diff file=lib/elxrbb_web/router.ex
@@ -17,7 +17,7 @@
   scope "/", ElxrBBWeb do
     pipe_through :browser
 
-    live_session :public, on_mount: [ElxrBBWeb.Auth, ElxrBBWeb.Online] do
+    live_session :public, on_mount: [ElxrBBWeb.Auth, ElxrBBWeb.Online, ElxrBBWeb.Unread] do
       live "/", ForumsLive
       live "/forums/:id", ForumLive
       live "/topics/:id", TopicLive
@@ -25,8 +25,10 @@
       live "/sign-in/:token", LinkLive
     end
 
-    live_session :members, on_mount: [{ElxrBBWeb.Auth, :required}, ElxrBBWeb.Online] do
+    live_session :members,
+      on_mount: [{ElxrBBWeb.Auth, :required}, ElxrBBWeb.Online, ElxrBBWeb.Unread] do
       live "/settings", SettingsLive
+      live "/notifications", NotificationsLive
     end
 
     post "/session", SessionController, :create
```

Edit `lib/elxrbb_web/components/layouts.ex`:

```diff file=lib/elxrbb_web/components/layouts.ex
@@ -34,6 +34,7 @@
   attr :flash, :map, required: true
   attr :online, :integer, required: true
   attr :account, :any, required: true, doc: "The account of the visitor, or nil"
+  attr :unread, :integer, required: true
   slot :inner_block, required: true
 
   def app(assigns) do
@@ -44,6 +45,11 @@
       <span id="online">{@online} online</span>
       <nav aria-label="Account">
         <.link :if={!@account} navigate={~p"/sign-in"}>Sign in</.link>
+        <span :if={@account} id="unread" role="status">
+          <.link href={~p"/notifications"}>
+            Replies<span :if={@unread > 0}> ({@unread} new)</span>
+          </.link>
+        </span>
         <.link :if={@account} href={~p"/settings"}>{@account.user.username}</.link>
         <.form :if={@account} for={%{}} id="sign-out" action={~p"/sign-out"}>
           <button>Sign out</button>
```

`role="status"` makes a screen reader say "Replies (1 new)" when the number changes. A
red dot would tell those people nothing, so the number is text.

Every page passes the number on to the layout. Edit
`lib/elxrbb_web/live/forums_live.ex`:

```diff file=lib/elxrbb_web/live/forums_live.ex
@@ -22,7 +22,7 @@
   @impl true
   def render(assigns) do
     ~H"""
-    <Layouts.app flash={@flash} online={@online} account={@current_account}>
+    <Layouts.app flash={@flash} online={@online} account={@current_account} unread={@unread}>
       <h1>Forums</h1>
       <p :if={@forums == []}>There are no forums yet.</p>
       <ul class="cards">
```

`lib/elxrbb_web/live/forum_live.ex`:

```diff file=lib/elxrbb_web/live/forum_live.ex
@@ -60,7 +60,7 @@
   @impl true
   def render(assigns) do
     ~H"""
-    <Layouts.app flash={@flash} online={@online} account={@current_account}>
+    <Layouts.app flash={@flash} online={@online} account={@current_account} unread={@unread}>
       <h1>{@forum.name}</h1>
       <p :if={@forum.description}>{@forum.description}</p>
       <p :if={@topics == []}>There are no topics yet.</p>
```

`lib/elxrbb_web/live/sign_in_live.ex`:

```diff file=lib/elxrbb_web/live/sign_in_live.ex
@@ -30,7 +30,7 @@
   @impl true
   def render(assigns) do
     ~H"""
-    <Layouts.app flash={@flash} online={@online} account={@current_account}>
+    <Layouts.app flash={@flash} online={@online} account={@current_account} unread={@unread}>
       <h1>Sign in</h1>
       <p :if={@sent_to} id="sent" role="status">
         We sent a link to {@sent_to}. It works for {Accounts.link_minutes()} minutes.
```

And `lib/elxrbb_web/live/link_live.ex`:

```diff file=lib/elxrbb_web/live/link_live.ex
@@ -50,7 +50,7 @@
   @impl true
   def render(assigns) do
     ~H"""
-    <Layouts.app flash={@flash} online={@online} account={@current_account}>
+    <Layouts.app flash={@flash} online={@online} account={@current_account} unread={@unread}>
       <h1>{if @kind == :new, do: "Welcome", else: "Welcome back"}</h1>
       <p>You are signing in as {@email}.</p>
 
```

If you forget one, the compiler tells you, because the layout says `required: true`.

The topic page also marks its replies as read. Edit
`lib/elxrbb_web/live/topic_live.ex`:

```diff file=lib/elxrbb_web/live/topic_live.ex
@@ -3,7 +3,7 @@
 
   use ElxrBBWeb, :live_view
 
-  alias ElxrBB.{Board, Events}
+  alias ElxrBB.{Board, Events, Notifications}
   alias ElxrBB.Board.{Thread, Views}
   alias ElxrBBWeb.{Limits, NotFoundError, Online, Param}
   alias Phoenix.LiveView.JS
@@ -15,7 +15,10 @@
 
     case Board.fetch_topic(id) do
       {:ok, topic} ->
-        if connected?(socket), do: Views.add(id)
+        if connected?(socket) do
+          Views.add(id)
+          mark_read(socket.assigns.current_account, id)
+        end
 
         socket =
           socket
@@ -37,6 +40,9 @@
     {:noreply, socket |> assign(news: describe(event)) |> load()}
   end
 
+  defp mark_read(nil, _topic_id), do: :ok
+  defp mark_read(account, id), do: Notifications.mark_read(account.user_id, topic_id: id)
+
   # A page without a form can still send events. This is the check that counts.
   @impl true
   def handle_event(_event, _params, %{assigns: %{current_account: nil}} = socket) do
@@ -121,7 +127,7 @@
   @impl true
   def render(assigns) do
     ~H"""
-    <Layouts.app flash={@flash} online={@online} account={@current_account}>
+    <Layouts.app flash={@flash} online={@online} account={@current_account} unread={@unread}>
       <h1>{@topic.title}</h1>
       <p class="meta" id="readers">{@readers} reading this now</p>
       <.threads threads={@threads} user_id={@current_account && @current_account.user_id} />
```

## The list, and the switch

Create `lib/elxrbb_web/live/notifications_live.ex`:

```elixir file=lib/elxrbb_web/live/notifications_live.ex
defmodule ElxrBBWeb.NotificationsLive do
  @moduledoc "The replies to a member."

  use ElxrBBWeb, :live_view

  alias ElxrBB.Notifications

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(page_title: "Replies") |> load()}
  end

  @impl true
  def handle_info(:notifications_changed, socket), do: {:noreply, load(socket)}

  @impl true
  def handle_event("mark_read", _params, socket) do
    Notifications.mark_read(socket.assigns.current_account.user_id)
    {:noreply, socket}
  end

  defp load(socket) do
    assign(socket, notifications: Notifications.list(socket.assigns.current_account.user_id))
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} online={@online} account={@current_account} unread={@unread}>
      <h1>Replies to you</h1>
      <p :if={@notifications == []}>Nobody has replied to you yet.</p>
      <button :if={@unread > 0} phx-click="mark_read">Mark all as read</button>
      <ul class="cards">
        <li
          :for={%{post: post} = notification <- @notifications}
          id={"notification-#{notification.id}"}
        >
          <strong :if={!notification.read_at}>New:</strong>
          {post.user.username} in
          <.link href={~p"/topics/#{post.topic}" <> "#post-#{post.id}"}>{post.topic.title}</.link>
          <.time at={post.inserted_at} />
        </li>
      </ul>
    </Layouts.app>
    """
  end
end
```

The link ends in `#post-` and the id, so the browser scrolls to the right post. The
threads have had those ids since lesson 9.

Edit `lib/elxrbb_web/live/settings_live.ex`:

```diff file=lib/elxrbb_web/live/settings_live.ex
@@ -28,15 +28,34 @@
     end
   end
 
+  def handle_event("set_preferences", %{"account" => params}, socket) do
+    {:ok, account} = Accounts.set_preferences(socket.assigns.current_account, params)
+    socket = put_flash(socket, :info, "Saved.")
+    {:noreply, assign(socket, current_account: account)}
+  end
+
   defp empty_form, do: to_form(%{}, as: "account")
 
   @impl true
   def render(assigns) do
     ~H"""
-    <Layouts.app flash={@flash} online={@online} account={@current_account}>
+    <Layouts.app flash={@flash} online={@online} account={@current_account} unread={@unread}>
       <h1>Settings</h1>
       <p>You sign in with {@current_account.email}.</p>
 
+      <h2>Email</h2>
+      <.form for={%{}} id="preferences-form" phx-change="set_preferences">
+        <label class="check">
+          <input type="hidden" name="account[email_replies]" value="false" />
+          <input
+            type="checkbox"
+            name="account[email_replies]"
+            value="true"
+            checked={@current_account.email_replies}
+          /> Email me about replies that I have not seen after ten minutes
+        </label>
+      </.form>
+
       <h2>Password</h2>
       <p :if={!@recent}>
         To set a password, <.link href={~p"/sign-in"}>sign in again</.link>
```

The hidden field is an old trick. A browser sends nothing at all for a box that is not
ticked. With the hidden field it sends "false", and a ticked box sends "true" after it,
which wins.

Add a line to the end of `priv/static/app.css`:

```diff file=priv/static/app.css
@@ -53,3 +53,4 @@
 .actions button { font-size: 0.875rem; padding: 0.1rem 0.5rem; }
 .error { color: light-dark(#a3182a, #ff9aa5); margin: 0.25rem 0 0; }
 .flash { border: 1px solid var(--line); padding: 0.5rem 0.75rem; }
+.check input { width: auto; }
```

## Test it

Create `test/elxrbb/notifications_test.exs`:

```elixir file=test/elxrbb/notifications_test.exs
defmodule ElxrBB.NotificationsTest do
  use ElxrBB.DataCase, async: true

  import Swoosh.TestAssertions

  alias ElxrBB.{Accounts, Board, Notifications}
  alias ElxrBB.Notifications.{EmailWorker, ReplyWorker}

  setup do
    ada = join("ada")
    bob = join("bob")
    eve = join("eve")
    {:ok, forum} = Board.create_forum(%{name: "Elixir"})
    {:ok, topic} = Board.create_topic(forum.id, ada.id, %{title: "Hello", body: "First"})
    [post] = Board.list_posts(topic.id)

    %{ada: ada, bob: bob, eve: eve, topic: topic, post: post}
  end

  describe "who is notified" do
    test "the author of the topic, once the job has run", context do
      %{ada: ada, bob: bob, topic: topic} = context
      reply = reply(topic, bob, "Hi")
      assert Notifications.list(ada.id) == []

      run_jobs()
      assert [%{post_id: post_id, read_at: nil}] = Notifications.list(ada.id)
      assert post_id == reply.id
      assert Notifications.count_unread(bob.id) == 0
    end

    test "the author of the post that was answered, and of the topic", context do
      %{ada: ada, bob: bob, eve: eve, topic: topic} = context
      reply = reply(topic, bob, "Hi")
      reply(topic, eve, "Hi bob", reply)
      run_jobs()

      assert {unread(ada), unread(bob), unread(eve)} == {2, 1, 0}
    end

    test "one person once, and nobody about themselves", context do
      %{ada: ada, bob: bob, topic: topic, post: post} = context
      reply(topic, bob, "Hi", post)
      reply(topic, ada, "I answer myself", post)
      run_jobs()

      assert unread(ada) == 1
    end

    test "nobody, if the post was deleted before the job ran", context do
      %{ada: ada, bob: bob, topic: topic} = context
      reply = reply(topic, bob, "Oops")
      {:ok, _post} = Board.delete_post(reply.id, bob.id)
      run_jobs()

      assert unread(ada) == 0
    end
  end

  test "a job that runs twice notifies once", %{ada: ada, bob: bob, topic: topic} do
    reply = reply(topic, bob, "Hi")
    Notifications.subscribe(ada.id)
    args = %{type: "reply_posted", record_id: reply.id}

    assert perform_job(ReplyWorker, args) == :ok
    assert_received :notifications_changed
    assert perform_job(ReplyWorker, args) == :ok
    refute_received :notifications_changed

    assert unread(ada) == 1
    assert [_only_one] = all_enqueued(worker: EmailWorker)
  end

  test "notifications can be read by topic, or all at once", context do
    %{ada: ada, bob: bob, topic: topic} = context
    {:ok, other} = Board.create_topic(topic.forum_id, ada.id, %{title: "Other", body: "x"})
    reply(topic, bob, "One")
    reply(other, bob, "Two")
    run_jobs()

    Notifications.mark_read(ada.id, topic_id: topic.id)
    assert unread(ada) == 1
    Notifications.mark_read(ada.id)
    assert unread(ada) == 0
    assert length(Notifications.list(ada.id)) == 2
  end

  test "a notification disappears with its post", %{ada: ada, bob: bob, topic: topic} do
    reply = reply(topic, bob, "Hi")
    run_jobs()
    {:ok, _post} = Board.delete_post(reply.id, bob.id)

    assert Notifications.list(ada.id) == []
    assert unread(ada) == 0
  end

  describe "email" do
    test "several replies are one email, after ten minutes", context do
      %{ada: ada, bob: bob, topic: topic} = context
      reply = reply(topic, bob, "One")
      reply(topic, bob, "Two")
      run_jobs()

      assert [job] = all_enqueued(worker: EmailWorker)
      assert_in_delta DateTime.diff(job.scheduled_at, DateTime.utc_now()), 600, 5

      send_emails()

      assert_email_sent(fn email ->
        assert email.to == [{"", "ada@example.com"}]
        assert email.subject == "2 replies to you"
        assert email.text_body =~ "/topics/#{topic.id}-hello#post-#{reply.id}"
      end)

      # The next one is only about what is new.
      reply(topic, bob, "Three")
      run_jobs()
      send_emails()
      assert_email_sent(subject: "bob replied to you")
      assert unread(ada) == 3
    end

    test "nobody gets an email about what they have read", context do
      %{ada: ada, bob: bob, topic: topic} = context
      reply(topic, bob, "Hi")
      run_jobs()
      Notifications.mark_read(ada.id)
      send_emails()

      assert_no_email_sent()
    end

    test "a member can turn it off", %{ada: ada, bob: bob, topic: topic} do
      account = ElxrBB.Repo.get_by!(Accounts.Account, user_id: ada.id)
      {:ok, _account} = Accounts.set_preferences(account, %{"email_replies" => "false"})
      reply(topic, bob, "Hi")
      run_jobs()
      send_emails()

      assert_no_email_sent()
      assert unread(ada) == 1
    end
  end

  defp join(username) do
    link = Accounts.create_link("#{username}@example.com")
    {:ok, user} = Accounts.register(link, %{username: username})
    user
  end

  defp reply(topic, user, body, parent \\ nil) do
    attrs = %{body: body, parent_id: parent && parent.id}
    {:ok, post} = Board.create_post(topic.id, user.id, attrs)
    post
  end

  defp run_jobs, do: %{failure: 0} = Oban.drain_queue(queue: :notifications)

  # with_scheduled runs the jobs now, without waiting ten minutes.
  defp send_emails, do: %{failure: 0} = Oban.drain_queue(queue: :email, with_scheduled: true)

  defp unread(user), do: Notifications.count_unread(user.id)
end
```

Compare the tests with the list at the start of the lesson. Each line has one. "A job
that runs twice notifies once" does exactly what its name says.

No test waits for ten minutes. One checks **when** the job is planned, and the others
run it at once.

Create `test/elxrbb_web/notifications_test.exs`:

```elixir file=test/elxrbb_web/notifications_test.exs
defmodule ElxrBBWeb.NotificationsTest do
  use ElxrBBWeb.ConnCase, async: true

  alias ElxrBB.{Board, Notifications}

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    {member, ada} = sign_in(conn, "ada#{n}")
    {:ok, bob} = Board.create_user(%{username: "bob#{n}"})
    {:ok, forum} = Board.create_forum(%{name: "Forum #{n}"})
    {:ok, topic} = Board.create_topic(forum.id, ada.id, %{title: "Topic #{n}", body: "By ada"})

    %{member: member, ada: ada, bob: bob, topic: topic}
  end

  test "a reply shows on every page that is open, and in the list", context do
    %{member: member, bob: bob, topic: topic} = context
    pages = for path <- ["/", "/settings", "/notifications"], do: open(member, path)
    refute has_element?(hd(pages), "#unread", "new")

    reply(topic, bob)
    for page <- pages, do: assert(has_element?(page, "#unread[role=status]", "(1 new)"))

    list = List.last(pages)
    assert has_element?(list, "li", "New: #{bob.username} in #{topic.title}")
    list |> element("button", "Mark all as read") |> render_click()
    for page <- pages, do: refute(has_element?(page, "#unread", "new"))
    assert has_element?(list, "li", "#{bob.username} in #{topic.title}")
  end

  test "opening the topic marks its replies as read", context do
    %{member: member, ada: ada, bob: bob, topic: topic} = context
    reply(topic, bob)
    front = open(member, "/")
    assert has_element?(front, "#unread", "(1 new)")

    open(member, "/topics/#{topic.id}")
    refute has_element?(front, "#unread", "new")
    assert Notifications.count_unread(ada.id) == 0
  end

  test "a visitor has no list", %{conn: conn} do
    refute conn |> open("/") |> has_element?("#unread")
    assert {:error, {:redirect, %{to: "/sign-in"}}} = live(conn, "/notifications")
  end

  test "a member can turn off the emails", %{member: member, ada: ada} do
    page = open(member, "/settings")
    page |> form("#preferences-form") |> render_change(%{account: %{email_replies: "false"}})

    assert ElxrBB.Accounts.reply_address(ada.id) == :none
    refute has_element?(page, "input[type=checkbox][checked]")
  end

  defp open(conn, path) do
    {:ok, page, _html} = live(conn, path)
    page
  end

  defp reply(topic, user) do
    {:ok, _post} = Board.create_post(topic.id, user.id, %{body: "Hi"})
    Oban.drain_queue(queue: :notifications)
  end
end
```

And edit `test/elxrbb/board/concurrency_test.exs`, which has one more table to tidy up:

```diff file=test/elxrbb/board/concurrency_test.exs
@@ -6,6 +6,7 @@
   alias Ecto.Adapters.SQL.Sandbox
   alias ElxrBB.{Accounts, Board}
   alias ElxrBB.Board.{Forum, Post, Topic, User}
+  alias ElxrBB.Notifications.Notification
   alias ElxrBB.Repo
 
   # In the sandbox a test has one connection, so its requests can never meet. These
@@ -13,7 +14,10 @@
   setup do
     on_exit(fn ->
       Sandbox.unboxed_run(Repo, fn ->
-        Enum.each([Oban.Job, Post, Topic, Forum, Accounts.Account, User], &Repo.delete_all/1)
+        Enum.each(
+          [Oban.Job, Notification, Post, Topic, Forum, Accounts.Account, User],
+          &Repo.delete_all/1
+        )
       end)
     end)
 
```

```console run
$ mix check
Result: 116 passed (3 doctests, 113 tests)
```

## Try it

```console run
$ mix ecto.migrate
```

```console
$ iex -S mix phx.server
```

1. Sign in as two people, one of them in a private window.
2. Start a topic as the first, and then go to the settings page.
3. Reply as the second. The number appears at the top of the settings page.

Do not open the reply. Wait ten minutes, or tell Oban to run what is waiting now:

```elixir example
import Ecto.Query
Oban.retry_all_jobs(from j in Oban.Job, where: j.state == "scheduled")
```

The email is at <http://localhost:4000/dev/mailbox>.

## What did you have to change?

The board did not change, and neither did the way that posts are saved. You added one
line to a list of workers, and one attribute to the pages. Everything else is new code
in new files.

That is the reason to announce facts, such as "a reply was posted", and not
instructions, such as "notify ada". The board does not know what its events are used
for. A fact stays true when the next listener comes along with a different idea.

There is a price. If you read `create_post`, you cannot see that it leads to an email.
You have to know about the list in `Events`. That list is short, and in one place, for
this reason.

## What is missing

Everyone behaves well so far. A public forum will not be that lucky. In lesson 14 it
gets moderators, who can remove what does not belong, and a record of what they did.

## What to take away

- Announce facts. Let the listeners decide what to do about them.
- Make a job idempotent with a unique index, and act only on the rows that are new.
- Save a job for later, and check what is still true when it runs.
- Combine what belongs together, and let people turn it off.
- Send first and mark second, if twice is better than never.

## Exercises

1. Notify people who are mentioned with `@name` in a post. Which part finds the names,
   and what happens if a post is edited to add one?
2. Let members follow a topic that they did not start, and stop following one that they
   did. What changes in `recipients`?
3. A reply arrives while you are looking at its topic, and still counts as new. Would
   you mark it as read at once? What if the window is hidden behind another?

---

Next: [Lesson 14, "Roles and moderation"](14-roles-and-moderation.md).
