# Lesson 17: Deleting an account

Someone wants to leave, and take their name and email address with them. In many
countries they have a right to that, and everywhere else it's still decent.

The code for it is short. The hard part is to know where a person has left traces, and
which of them belong to a conversation that other people are still reading.

Start in the project from [lesson 16](16-pagination-and-search.md).

## Where is a person?

Go through the tables, and ask of each what should happen to it:

| Where | What it holds | What happens |
| --- | --- | --- |
| `accounts` | Email address, password hash | Deleted |
| `sessions`, `links` | Browsers, and links that were sent | Deleted |
| `notifications` | What they were told | Deleted |
| `oban_jobs` | The address, in the jobs that sent links | Deleted |
| `users` | Name and bio | Emptied, but the row stays |
| `posts`, `topics` | What they wrote | Stay, without the name |
| `posts` that they deleted | A text that nobody sees | The text goes |
| `audit_entries` | Ids of members, and reasons | Stay |

The row in `users` has to stay because posts point to it. Lesson 5 faced the same
question for a single post, and the answer hasn't changed: Ada may take back what's
hers, but Bob's reply should still have something to reply to.

The audit log can't be changed, and here it doesn't have to be. It holds ids, so when
the name behind an id changes, the log shows the new one. A reason is free text, though.
If a moderator writes a name into it, the name stays.

Two places aren't tables. `Recent` keeps the last 20 events in memory with the name of
whoever did them, and so does every open front page.

## A user without a name

Create `priv/repo/migrations/20260107000000_let_members_leave.exs`:

```elixir file=priv/repo/migrations/20260107000000_let_members_leave.exs
defmodule ElxrBB.Repo.Migrations.LetMembersLeave do
  use Ecto.Migration

  def change do
    alter table(:users), do: add(:deleted_at, :utc_datetime_usec)
  end
end
```

Edit `lib/elxrbb/board/user.ex`:

```diff file=lib/elxrbb/board/user.ex
@@ -18,6 +18,7 @@
     field :bio, :string
     field :role, Ecto.Enum, values: [:member, :moderator, :admin], default: :member
     field :suspended_at, :utc_datetime_usec
+    field :deleted_at, :utc_datetime_usec
     timestamps(type: :utc_datetime_usec, updated_at: false)
   end
 
@@ -40,6 +41,21 @@
     |> unique_constraint(:username)
   end
 
+  @doc """
+  Removes everything from a user that says who they were.
+
+  Nobody can sign up with the new name, because it has spaces in it.
+  """
+  @spec leave(t()) :: Ecto.Changeset.t()
+  def leave(user) do
+    change(user,
+      username: "deleted user #{user.id}",
+      bio: nil,
+      role: :member,
+      deleted_at: DateTime.utc_now()
+    )
+  end
+
   @doc "Checks a new role. `ElxrBB.Board.set_role/3` checks who is asking."
   @spec role(t(), term()) :: Ecto.Changeset.t()
   def role(user, role), do: user |> cast(%{role: role}, [:role]) |> validate_required([:role])
```

The new name has spaces in it, which the sign-up form refuses. With a name such as
`deleted-12`, someone could have registered it first, and the unique index would then
stop member 12 from ever leaving.

## Who may leave?

Edit `lib/elxrbb/board/policy.ex`:

```diff file=lib/elxrbb/board/policy.ex
@@ -16,6 +16,7 @@
           | :open_forum
           | :suspend
           | :set_role
+          | :leave
           | :read_audit_log
 
   @doc """
@@ -27,6 +28,11 @@
   def can?(user, action, record \\ nil)
 
   def can?(nil, _action, _record), do: false
+  def can?(%User{deleted_at: at}, _action, _record) when at != nil, do: false
+  def can?(_user, _action, %User{deleted_at: at}) when at != nil, do: false
+
+  # Suspended members may leave too. An admin first has to find someone who takes over.
+  def can?(user, :leave, %User{} = other), do: user.id == other.id and user.role != :admin
   def can?(%User{suspended_at: at}, _action, _record) when at != nil, do: false
 
   def can?(_user, :start_topic, _forum), do: true
```

The order of the clauses matters here. Someone who is gone can do nothing, and nothing
can be done to them. Leaving comes before the rule about suspended members, because
being suspended doesn't take away the right to go.

An admin can't leave, and can't change their own role either. So another admin has to do
it first, and there's always one left.

Edit `lib/elxrbb/board.ex`:

```diff file=lib/elxrbb/board.ex
@@ -40,6 +40,30 @@
     end)
   end
 
+  @doc """
+  Takes the name off a user who leaves. Their posts stay where they are, but the text
+  of those that they deleted themselves is now really gone.
+
+  Pass a function as `also` to delete something else in the same transaction.
+  """
+  @spec leave(id(), (User.t() -> {:ok, term()} | {:error, term()})) ::
+          {:ok, User.t()} | not_found() | not_allowed()
+  def leave(user_id, also \\ fn _user -> {:ok, nil} end) do
+    change(:user_left, fn ->
+      with {:ok, user} <- fetch_user(user_id),
+           :ok <- allow(user, :leave, user),
+           {:ok, user} <- user |> User.leave() |> Repo.update(),
+           {:ok, _result} <- also.(user) do
+        Repo.update_all(
+          from(p in Post, where: p.deleted_by_id == p.user_id and p.user_id == ^user.id),
+          set: [body: ""]
+        )
+
+        {:ok, {user, user}}
+      end
+    end)
+  end
+
   @doc """
   Adds a forum. Names that produce the same slug count as the same name.
 
```

This has the same shape as `create_user` in lesson 12, the other way around. The board
takes off the name, and `also` lets someone else delete the rest in the same
transaction. The board still doesn't know what an account is.

## Tell the open pages

The new event needs a type, in `lib/elxrbb/board/event.ex`:

```diff file=lib/elxrbb/board/event.ex
@@ -15,6 +15,7 @@
 
   @type type ::
           :user_joined
+          | :user_left
           | :forum_created
           | :topic_started
           | :reply_posted
```

It's news for the front page and for the member's own page. Edit `lib/elxrbb/events.ex`:

```diff file=lib/elxrbb/events.ex
@@ -79,6 +79,8 @@
        when type in [:user_suspended, :user_restored, :role_changed],
        do: [{:user, user.id}]
 
+  defp channels(%Event{type: :user_left, record: user}), do: [:all, {:user, user.id}]
+
   defp channels(event) do
     [:all] ++
       if(event.forum_id, do: [{:forum, event.forum_id}], else: []) ++
```

Edit `lib/elxrbb/board/recent.ex`:

```diff file=lib/elxrbb/board/recent.ex
@@ -23,6 +23,17 @@
   @spec list(GenServer.server()) :: [Event.t()]
   def list(recent \\ __MODULE__), do: GenServer.call(recent, :list)
 
+  @doc """
+  Puts an event at the front of a list.
+
+  Old events hold the name of whoever did them, so they go when that person leaves.
+  """
+  @spec add([Event.t()], Event.t()) :: [Event.t()]
+  def add(events, %Event{type: :user_left, actor_id: id}),
+    do: Enum.reject(events, &(&1.actor_id == id))
+
+  def add(events, event), do: [event | events] |> Enum.uniq() |> Enum.take(@limit)
+
   @impl true
   def init(board) do
     :ok = Events.subscribe(board)
@@ -33,7 +44,5 @@
   def handle_call(:list, _from, events), do: {:reply, events, events}
 
   @impl true
-  def handle_info({:event, event}, events) do
-    {:noreply, Enum.take([event | events], @limit)}
-  end
+  def handle_info({:event, event}, events), do: {:noreply, add(events, event)}
 end
```

`add` is a plain function, so the front page can use it for its own list. Edit
`lib/elxrbb_web/live/forums_live.ex`:

```diff file=lib/elxrbb_web/live/forums_live.ex
@@ -33,7 +33,7 @@
 
   @impl true
   def handle_info({:event, event}, socket) do
-    recent = Enum.take(Enum.uniq([event | socket.assigns.recent]), 20)
+    recent = Recent.add(socket.assigns.recent, event)
     {:noreply, assign(socket, forums: Board.list_forums(), recent: recent)}
   end
 
```

A topic page that's already open shows the old name until it next loads its posts. You
could tell those pages too, but a screenshot would keep the name just as well.

## Delete the rest

Edit `lib/elxrbb/notifications.ex`:

```diff file=lib/elxrbb/notifications.ex
@@ -82,6 +82,13 @@
     if count > 0, do: tell(user_id), else: :ok
   end
 
+  @doc "Deletes all notifications of a user."
+  @spec forget(pos_integer()) :: :ok
+  def forget(user_id) do
+    Repo.delete_all(from n in Notification, where: n.user_id == ^user_id)
+    :ok
+  end
+
   ## Email
 
   @doc "Lists what a user has neither seen nor been sent, oldest first."
```

Edit `lib/elxrbb/accounts.ex`:

```diff file=lib/elxrbb/accounts.ex
@@ -9,7 +9,7 @@
   import Ecto.Query
 
   alias ElxrBB.Accounts.{Account, Link, Session, SignInEmail, Token}
-  alias ElxrBB.{Board, Repo}
+  alias ElxrBB.{Board, Notifications, Repo}
 
   @link_minutes 15
   @session_days 14
@@ -143,6 +143,39 @@
     DateTime.diff(DateTime.utc_now(), session.inserted_at, :minute) < @recent_minutes
   end
 
+  ## Leaving
+
+  @doc """
+  Deletes a member's account, and everything that is only there because of it.
+
+  Their posts stay, without their name. Returns the sessions that ended. As with a
+  password, the member has to have signed in recently.
+  """
+  @spec delete_account(Session.t()) ::
+          {:ok, [Session.t()]} | {:error, :sign_in_again | :not_allowed}
+  def delete_account(%Session{account: account} = session) do
+    if recent?(session) do
+      sessions = Repo.all(from s in Session, where: s.account_id == ^account.id)
+
+      with {:ok, _user} <- Board.leave(account.user_id, fn _user -> forget(account) end) do
+        {:ok, sessions}
+      end
+    else
+      {:error, :sign_in_again}
+    end
+  end
+
+  # The database deletes the sessions together with the account.
+  defp forget(account) do
+    Repo.delete_all(from l in Link, where: l.email == ^account.email)
+    Repo.delete_all(from j in sign_in_jobs(), where: j.args["email"] == ^account.email)
+    Notifications.forget(account.user_id)
+    Repo.delete_all(from a in Account, where: a.id == ^account.id)
+    {:ok, nil}
+  end
+
+  defp sign_in_jobs, do: from(j in Oban.Job, where: j.worker == ^inspect(SignInEmail))
+
   ## Preferences
 
   @spec set_preferences(Account.t(), map()) ::
@@ -193,11 +226,21 @@
     List.first(sessions)
   end
 
-  @doc "Deletes links and sessions that are too old to use."
+  @doc """
+  Deletes links and sessions that are too old to use, and the addresses in the jobs
+  that sent the links.
+  """
   @spec delete_expired() :: :ok
   def delete_expired do
     Repo.delete_all(from l in Link, where: l.inserted_at <= ago(@link_minutes, "minute"))
     Repo.delete_all(from s in Session, where: s.inserted_at <= ago(@session_days, "day"))
+
+    Repo.delete_all(
+      from j in sign_in_jobs(),
+        where: j.state in ["completed", "cancelled", "discarded"],
+        where: j.inserted_at <= ago(1, "hour")
+    )
+
     :ok
   end
 end
```

- **The sessions are read before the transaction.** Their rows disappear with the
  account, because the migration in lesson 12 said `on_delete: :delete_all`. You need
  them afterwards, to close the pages that are open.
- **A session that starts in between does no harm.** It's deleted as well. If its page
  stays open, the board reads the user again for every change, as it has since lesson
  15, and refuses.
- **An email about replies may still be waiting.** Its job holds only a user id. When it
  runs, `reply_address` finds no account, and nothing is sent.

### Addresses in finished jobs

Oban keeps finished jobs for a week, which helps when you want to know what went wrong.
But a sign-in job holds an email address, and not only those of members: anyone can type
any address into that form. Those people have no account to delete.

So `delete_expired` now removes sign-in jobs once they're finished and an hour old. The
job has to stay for its first minute at least, because `unique` looks for it to stop a
second email. Edit `lib/elxrbb/accounts/cleanup.ex`:

```diff file=lib/elxrbb/accounts/cleanup.ex
@@ -1,5 +1,5 @@
 defmodule ElxrBB.Accounts.Cleanup do
-  @moduledoc "Deletes links and sessions that are too old to use."
+  @moduledoc "Deletes links, sessions and email addresses that nobody needs any more."
 
   use Oban.Worker, queue: :cleanup, max_attempts: 3
 
```

And run it every hour instead of every day, in `config/config.exs`:

```diff file=config/config.exs
@@ -7,7 +7,7 @@
 config :elxrbb, Oban,
   repo: ElxrBB.Repo,
   queues: [chat: 1, email: 5, cleanup: 1, notifications: 5],
-  cron: [crontab: [{"@daily", ElxrBB.Accounts.Cleanup}]],
+  cron: [crontab: [{"@hourly", ElxrBB.Accounts.Cleanup}]],
   pruner: [max_age: {7, :days}],
   lifeline: [rescue_after: {5, :minutes}]
 
```

An address now stays for two hours or so, and not for a week.

## The button

Deleting the account has to end the session in the cookie, so it goes through the
controller, like signing out. Edit `lib/elxrbb_web/session_controller.ex`:

```diff file=lib/elxrbb_web/session_controller.ex
@@ -3,7 +3,7 @@
   Signs people in and out.
 
   Only the answer to an ordinary request can set a cookie, and a live page is not
-  one. So these are the two requests that do not go to a LiveView.
+  one. So these are the requests that do not go to a LiveView.
   """
 
   use ElxrBBWeb, :controller
@@ -35,6 +35,27 @@
     conn |> Auth.sign_out() |> put_flash(:info, "You are signed out.") |> redirect(to: ~p"/")
   end
 
+  def delete_account(conn, _params) do
+    with {:ok, session} <- Accounts.fetch_session(get_session(conn, :token)),
+         {:ok, ended} <- Accounts.delete_account(session) do
+      Auth.disconnect(ended)
+
+      conn
+      |> Auth.sign_out()
+      |> put_flash(:info, "Your account is deleted.")
+      |> redirect(to: ~p"/")
+    else
+      :error ->
+        refuse(conn, "Sign in first.")
+
+      {:error, :sign_in_again} ->
+        refuse(conn, "Sign in again first. That proves it is still you.")
+
+      {:error, _reason} ->
+        conn |> put_flash(:error, "You cannot do that.") |> redirect(to: ~p"/settings")
+    end
+  end
+
   defp welcome(conn, token) do
     conn |> Auth.sign_in(token) |> put_flash(:info, "You are signed in.") |> redirect(to: ~p"/")
   end
```

Edit `lib/elxrbb_web/router.ex`:

```diff file=lib/elxrbb_web/router.ex
@@ -40,6 +40,7 @@
 
     post "/session", SessionController, :create
     post "/sign-out", SessionController, :delete
+    post "/delete-account", SessionController, :delete_account
   end
 
   if Mix.env() == :dev do
```

And `lib/elxrbb_web/live/settings_live.ex`:

```diff file=lib/elxrbb_web/live/settings_live.ex
@@ -1,9 +1,10 @@
 defmodule ElxrBBWeb.SettingsLive do
-  @moduledoc "Where members set a password, if they want one."
+  @moduledoc "Where members choose what they are told, set a password, or leave."
 
   use ElxrBBWeb, :live_view
 
   alias ElxrBB.Accounts
+  alias ElxrBB.Board.Policy
   alias ElxrBBWeb.Auth
 
   @impl true
@@ -34,6 +35,7 @@
     {:noreply, assign(socket, current_account: account)}
   end
 
+  defp may_leave?(user), do: Policy.can?(user, :leave, user)
   defp empty_form, do: to_form(%{}, as: "account")
 
   @impl true
@@ -73,6 +75,28 @@
         />
         <button>Set password</button>
       </.form>
+
+      <h2>Delete your account</h2>
+      <p>
+        This deletes your email address, your password and your notifications, and takes your
+        name off your posts. The posts stay. If you want one gone, delete it first.
+      </p>
+      <p :if={!may_leave?(@current_account.user)}>
+        You are an admin. Ask another admin to change your role first.
+      </p>
+      <p :if={!@recent}>
+        To delete your account, <.link href={~p"/sign-in"}>sign in again</.link> first.
+      </p>
+      <.form
+        :if={@recent and may_leave?(@current_account.user)}
+        for={%{}}
+        id="delete-form"
+        action={~p"/delete-account"}
+      >
+        <button data-confirm="Delete your account? Nobody can bring it back.">
+          Delete my account
+        </button>
+      </.form>
     </Layouts.app>
     """
   end
```

The page says what will happen before it happens, including what won't. Someone who
expects their posts to vanish should find that out now, while they can still delete
them.

## Try it

```console run
$ mix ecto.migrate
```

```console
$ iex -S mix phx.server
```

1. Sign in with a new address, and write a post and a reply.
2. Open the forum in a second tab, and the front page in a private window.
3. Delete the account in the settings. The front page forgets what you did at once, and
   the second tab notices within ten seconds or so.
4. Open the topic. Your post is there, by "deleted user" and a number.
5. Sign in with the same address again. The forum doesn't know you, and asks you to
   choose a name.

## Test it

Create `test/elxrbb/leaving_test.exs`:

```elixir file=test/elxrbb/leaving_test.exs
defmodule ElxrBB.LeavingTest do
  use ElxrBB.DataCase, async: true

  alias ElxrBB.{Accounts, Board, Events, Notifications, Repo}
  alias ElxrBB.Accounts.{Cleanup, Session, SignInEmail}
  alias ElxrBB.Board.Recent

  @email "ada@example.com"

  setup do
    session = join("ada")
    {:ok, bob} = Board.create_user(%{username: "bob"})
    {:ok, forum} = Board.create_forum(%{name: "Elixir"})
    ada = session.account.user
    {:ok, topic} = Board.create_topic(forum.id, ada.id, %{title: "Hello", body: "First"})
    {:ok, reply} = Board.create_post(topic.id, bob.id, %{body: "Hello, you"})

    %{session: session, ada: ada, bob: bob, forum: forum, topic: topic, reply: reply}
  end

  test "no table holds the address or the name afterwards", context do
    %{session: session, ada: ada, topic: topic, reply: reply} = context
    Accounts.create_link(@email)
    Accounts.request_link(%{"email" => @email})
    Notifications.notify(reply.id)

    # This looks everywhere, so that a table which is added later cannot be forgotten.
    assert Enum.sort(tables_with(@email)) == ["accounts", "links", "oban_jobs"]
    assert "users" in tables_with("ada")

    assert {:ok, [_ended]} = Accounts.delete_account(session)
    assert tables_with(@email) == []
    assert tables_with("ada") == []
    assert Notifications.list(ada.id) == []
    assert [%{body: "First", user: author}, _reply] = Board.list_posts(topic.id)
    assert author.username == "deleted user #{ada.id}"
  end

  test "the text of posts that they deleted is gone too", context do
    %{session: session, ada: ada, topic: topic} = context
    {:ok, regret} = Board.create_post(topic.id, ada.id, %{body: "Regrettable"})
    {:ok, _post} = Board.delete_post(regret.id, ada.id)
    assert "posts" in tables_with("Regrettable")

    {:ok, _ended} = Accounts.delete_account(session)
    assert tables_with("Regrettable") == []
  end

  test "every session ends, and a page that is still open can do nothing", context do
    %{session: session, ada: ada, forum: forum} = context
    {:ok, _token} = Accounts.sign_in_with_link(Accounts.create_link(@email))

    assert {:ok, [_, _]} = Accounts.delete_account(session)
    assert Repo.aggregate(Session, :count) == 0

    assert Board.create_topic(forum.id, ada.id, %{title: "Still here", body: "x"}) ==
             {:error, :not_allowed}

    assert Accounts.delete_account(session) == {:error, :not_allowed}
  end

  test "the address and the name can be used again", %{session: session, ada: ada} do
    {:ok, _ended} = Accounts.delete_account(session)
    assert join("ada").account.user_id != ada.id
  end

  test "nobody can take the name of someone who will leave", %{ada: ada} do
    assert %{username: [_message]} =
             errors_on(Board.create_user(%{username: "deleted user #{ada.id}"}))
  end

  test "it needs a recent sign-in", %{session: session} do
    old = %{session | inserted_at: DateTime.add(DateTime.utc_now(), -20, :minute)}
    assert Accounts.delete_account(old) == {:error, :sign_in_again}
    assert "accounts" in tables_with(@email)
  end

  test "an admin has to hand over first", %{session: session, ada: ada} do
    {:ok, _user} = Board.set_role(:system, ada.id, :admin)
    assert Accounts.delete_account(session) == {:error, :not_allowed}
    assert "accounts" in tables_with(@email)
  end

  test "recent activity forgets them", %{session: session, ada: ada, bob: bob, topic: topic} do
    Events.subscribe(:board, {:user, ada.id})
    Events.subscribe(:board, {:topic, topic.id})
    {:ok, _post} = Board.create_post(topic.id, ada.id, %{body: "Bye"})
    {:ok, _post} = Board.create_post(topic.id, bob.id, %{body: "Bye, you"})
    assert_receive {:event, %{type: :reply_posted, actor: %{username: "ada"}} = by_ada}
    assert_receive {:event, %{type: :reply_posted, actor: %{username: "bob"}} = by_bob}

    {:ok, _ended} = Accounts.delete_account(session)
    assert_receive {:event, %{type: :user_left} = left}
    assert Enum.reduce([by_ada, by_bob, left], [], &Recent.add(&2, &1)) == [by_bob]
  end

  test "finished sign-in jobs lose their address after an hour, whoever asked" do
    Accounts.request_link(%{"email" => "stranger@example.com"})
    Oban.drain_queue(queue: :email)
    assert perform_job(Cleanup, %{}) == :ok
    assert "oban_jobs" in tables_with("stranger@example.com")

    Repo.update_all(Oban.Job, set: [inserted_at: DateTime.add(DateTime.utc_now(), -1, :hour)])
    Accounts.request_link(%{"email" => "waiting@example.com"})
    assert perform_job(Cleanup, %{}) == :ok
    refute "oban_jobs" in tables_with("stranger@example.com")
    assert [%{args: %{"email" => "waiting@example.com"}}] = all_enqueued(worker: SignInEmail)
  end

  defp join(username) do
    link = Accounts.create_link("#{username}@example.com")
    {:ok, _user} = Accounts.register(link, %{"username" => username})
    {:ok, token} = Accounts.sign_in_with_link(link)
    {:ok, session} = Accounts.fetch_session(token)
    session
  end

  # The names of all tables with a row in which `text` is a whole word.
  defp tables_with(text) do
    %{rows: tables} =
      Repo.query!("SELECT tablename FROM pg_tables WHERE schemaname = 'public'")

    for [table] <- tables,
        %{rows: [[true]]} <- [
          Repo.query!(
            ~s|SELECT EXISTS (SELECT 1 FROM "#{table}" t WHERE t::text ~ $1)|,
            ["\\m#{Regex.escape(text)}\\M"]
          )
        ],
        do: table
  end
end
```

The first test is the one to keep. It doesn't check the tables that you thought of. It
asks PostgreSQL for all of them, turns each row into text and looks for the address. If
you add a table next year and forget that it holds an email address, a test like this
can find it, as long as the test puts something into that table.

Create `test/elxrbb_web/leaving_test.exs`:

```elixir file=test/elxrbb_web/leaving_test.exs
defmodule ElxrBBWeb.LeavingTest do
  use ElxrBBWeb.ConnCase, async: true

  alias ElxrBB.Board

  test "a member deletes their account in the settings", %{conn: conn} do
    name = "ada#{System.unique_integer([:positive])}"
    {member, user} = sign_in(conn, name)
    {:ok, forum} = Board.create_forum(%{name: "Forum of #{name}"})
    {:ok, topic} = Board.create_topic(forum.id, user.id, %{title: "Hello", body: "First"})
    {:ok, profile, _html} = live(conn, "/users/#{user.id}")
    {:ok, page, _html} = live(member, "/settings")

    member = page |> form("#delete-form") |> submit_form(member)
    assert redirected_to(member) == "/"
    assert Plug.Conn.get_session(member, :token) == nil
    assert has_element?(profile, "h1", "deleted user #{user.id}")

    {:ok, page, _html} = live(member, "/")
    assert has_element?(page, ".flash[role=status]", "Your account is deleted.")
    assert has_element?(page, "nav a", "Sign in")

    {:ok, _page, html} = live(conn, "/topics/#{topic.id}")
    assert html =~ "First"
    refute html =~ name
  end

  test "an admin sees why they cannot", %{conn: conn} do
    {admin, user} = sign_in(conn, "admin#{System.unique_integer([:positive])}")
    {:ok, _user} = Board.set_role(:system, user.id, :admin)

    {:ok, page, html} = live(admin, "/settings")
    assert html =~ "Ask another admin"
    refute has_element?(page, "#delete-form")
    assert admin |> post("/delete-account") |> redirected_to() == "/settings"
    assert {:ok, %{deleted_at: nil}} = Board.fetch_user(user.id)
  end

  test "a visitor has nothing to delete", %{conn: conn} do
    assert conn |> post("/delete-account") |> redirected_to() == "/sign-in"
  end
end
```

And add the new rules to `test/elxrbb/board/policy_test.exs`:

```diff file=test/elxrbb/board/policy_test.exs
@@ -32,6 +32,10 @@
           {[], :suspend, @admin},
           {[@admin], :set_role, @other_admin},
           {[], :set_role, @admin},
+          {[@member], :leave, @member},
+          {[], :leave, @other_member},
+          {[], :leave, @admin},
+          {[], :set_role, %{@other_member | deleted_at: ~U[2026-01-01 00:00:00Z]}},
           {[], :something_new, nil}
         ] do
       may = Enum.filter(@everyone, &Policy.can?(&1, action, record))
@@ -46,4 +50,13 @@
     refute Policy.can?(suspended, :edit, %Post{user_id: suspended.id})
     refute Policy.can?(suspended, :read_audit_log)
   end
+
+  test "someone who is suspended may still leave, and then do nothing at all" do
+    suspended = %{@member | suspended_at: DateTime.utc_now()}
+    assert Policy.can?(suspended, :leave, suspended)
+
+    gone = %{@member | deleted_at: DateTime.utc_now()}
+    refute Policy.can?(gone, :leave, gone)
+    refute Policy.can?(gone, :start_topic)
+  end
 end
```

```console run
$ mix check
Result: 165 passed (3 doctests, 162 tests)
```

## What you can't take back

Tell your members the truth about what's out of reach:

- Emails that were already sent, and messages in the chat room.
- Posts in which other people wrote the name, or quoted the text.
- Copies in search engines.
- Backups. They're the one that you can do something about, and lesson 18 comes back to
  them.

The laws differ from country to country, and this lesson isn't legal advice. If you run
a forum for real, find out what applies to you.

## What is missing

The forum still runs on your machine, started from `iex`. Lesson 18 puts it on servers:
how to build it, how to start it, and how to replace it with a new version while people
are using it.

## What to take away

- Make a list of every place that holds something about a person, and decide for each
  one.
- Keep personal data in few places. Ids can stay, because they lose their meaning with
  the name.
- Look at jobs, logs and memory too, and not only at your own tables.
- Delete everything in one transaction, so that nobody is half gone.
- Test with a search through the whole database.

## Exercises

1. Let members choose to delete all their posts as they leave. What do you do with a
   topic that they started, and with its title?
2. Let members download what the forum knows about them before they go. The table at the
   start of the lesson tells you where to look.
3. The old name is free again, so someone else can take it and be mistaken for the
   person who left. How would you prevent that without storing the name?

---

Next: [Lesson 18, "A clustered deployment"](18-a-clustered-deployment.md).
