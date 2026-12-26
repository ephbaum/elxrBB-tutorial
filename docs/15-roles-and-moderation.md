# Lesson 15: Roles and moderation

Sooner or later someone posts an advertisement, or an insult, and a forum needs people
who can do something about it. Those people have power over others, so it should be
clear what they may do, and there should be a record of what they did.

In this lesson you give members roles, put the rules in one place, and write an audit
log that nobody can change.

Start in the project from [lesson 14](14-notifications.md).

## The rules

The role has been in the user record since lesson 2 without anything using it. Now it
gets a meaning:

| | Member | Moderator | Admin |
| --- | --- | --- | --- |
| Write topics and replies | yes | yes | yes |
| Edit a post | their own | their own | their own |
| Delete a post | their own | any | any |
| Lock a topic, and write in a locked one | | yes | yes |
| Suspend someone | | members | members and moderators |
| Read the audit log | | yes | yes |
| Open a forum | | | yes |
| Give out roles | | | yes, but not to themselves |

Nobody can edit another person's words, not even an admin. Removing a post says "this
does not belong here". Editing one would make a person say something that they didn't
say.

Admins can't change their own role. It sounds petty, but it means that there's always at
least one admin left when only one is at work.

A **policy** is the code for a table like this. Create `lib/elxrbb/board/policy.ex`:

```elixir file=lib/elxrbb/board/policy.ex
defmodule ElxrBB.Board.Policy do
  @moduledoc """
  Who may do what. These rules are the only place that decides it.

  The board asks before every change, and pages ask to know which buttons to show.
  """

  alias ElxrBB.Board.{Post, Topic, User}

  @type action ::
          :start_topic
          | :reply
          | :edit
          | :delete
          | :lock
          | :open_forum
          | :suspend
          | :set_role
          | :read_audit_log

  @doc """
  Says whether `user` may do `action` to `record`. A visitor is `nil`.

  Whatever no rule allows is forbidden.
  """
  @spec can?(User.t() | nil, action(), term()) :: boolean()
  def can?(user, action, record \\ nil)

  def can?(nil, _action, _record), do: false
  def can?(%User{suspended_at: at}, _action, _record) when at != nil, do: false

  def can?(_user, :start_topic, _forum), do: true
  def can?(user, :reply, %Topic{locked_at: at}), do: at == nil or staff?(user)

  # A moderator can remove words, but never put them in someone's mouth.
  def can?(user, :edit, %Post{} = post), do: post.user_id == user.id
  def can?(user, :delete, %Post{} = post), do: post.user_id == user.id or staff?(user)

  def can?(user, :lock, %Topic{}), do: staff?(user)
  def can?(user, :read_audit_log, _record), do: staff?(user)
  def can?(user, :open_forum, _record), do: user.role == :admin

  # This also means that nobody can do it to themselves.
  def can?(user, :suspend, %User{} = other), do: rank(user) > rank(other)
  def can?(user, :set_role, %User{} = other), do: user.role == :admin and user.id != other.id

  def can?(_user, _action, _record), do: false

  @doc "Says whether a user is a moderator or an admin."
  @spec staff?(User.t()) :: boolean()
  def staff?(user), do: rank(user) > 0

  defp rank(%User{role: :member}), do: 0
  defp rank(%User{role: :moderator}), do: 1
  defp rank(%User{role: :admin}), do: 2
end
```

It's a pure function, like the code in the first lessons. It needs no database and no
process, so it's easy to read and quick to test. You might expect a method on each kind
of user here, with `Moderator` overriding `Member`. One function with a clause for each
rule keeps the whole table in one place instead.

The last clause is the most important. A new action is forbidden until someone writes a
rule for it, so if you forget one, you hear complaints and not about an accident.

## Tables

Create `priv/repo/migrations/20260105000000_add_moderation.exs`:

```elixir file=priv/repo/migrations/20260105000000_add_moderation.exs
defmodule ElxrBB.Repo.Migrations.AddModeration do
  use Ecto.Migration

  def change do
    alter table(:users), do: add(:suspended_at, :utc_datetime_usec)
    alter table(:topics), do: add(:locked_at, :utc_datetime_usec)
    alter table(:posts), do: add(:deleted_by_id, references(:users))

    # Until now, only authors could delete a post.
    execute "UPDATE posts SET deleted_by_id = user_id WHERE deleted_at IS NOT NULL", ""

    create table(:audit_entries) do
      add :type, :text, null: false
      add :actor_id, references(:users)
      add :user_id, references(:users)
      add :forum_id, references(:forums)
      add :topic_id, references(:topics)
      add :post_id, references(:posts)
      add :role, :text
      add :reason, :text
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    # The database refuses to change or remove an entry, whoever asks.
    execute """
            CREATE FUNCTION refuse_change() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN RAISE EXCEPTION 'the audit log cannot be changed'; END $$
            """,
            "DROP FUNCTION refuse_change()"

    execute """
            CREATE TRIGGER audit_entries_are_final BEFORE UPDATE OR DELETE ON audit_entries
            FOR EACH ROW EXECUTE FUNCTION refuse_change()
            """,
            "DROP TRIGGER audit_entries_are_final ON audit_entries"
  end
end
```

`execute` runs SQL for things that Ecto has no words for. The second argument undoes
the first one, in case you go back.

A **trigger** is a function that PostgreSQL runs by itself. This one refuses every
attempt to change or delete a row in the log, so an application with a mistake in it, or
an admin with something to hide, gets an error. It isn't perfect protection, because
someone with full access to the database could remove the trigger, but nobody does that
by accident.

Edit `lib/elxrbb/board/user.ex`:

```diff file=lib/elxrbb/board/user.ex
@@ -17,6 +17,7 @@
     field :username, :string
     field :bio, :string
     field :role, Ecto.Enum, values: [:member, :moderator, :admin], default: :member
+    field :suspended_at, :utc_datetime_usec
     timestamps(type: :utc_datetime_usec, updated_at: false)
   end
 
@@ -38,4 +39,8 @@
     |> validate_length(:bio, max: 500)
     |> unique_constraint(:username)
   end
+
+  @doc "Checks a new role. `ElxrBB.Board.set_role/3` checks who is asking."
+  @spec role(t(), term()) :: Ecto.Changeset.t()
+  def role(user, role), do: user |> cast(%{role: role}, [:role]) |> validate_required([:role])
 end
```

Edit `lib/elxrbb/board/topic.ex`:

```diff file=lib/elxrbb/board/topic.ex
@@ -23,6 +23,7 @@
     field :last_post_id, :integer
     field :post_count, :integer, default: 0
     field :view_count, :integer, default: 0
+    field :locked_at, :utc_datetime_usec
     timestamps(type: :utc_datetime_usec, updated_at: false)
   end
 
```

And `lib/elxrbb/board/post.ex`:

```diff file=lib/elxrbb/board/post.ex
@@ -21,6 +21,7 @@
     field :body, :string
     field :edited_at, :utc_datetime_usec
     field :deleted_at, :utc_datetime_usec
+    belongs_to :deleted_by, ElxrBB.Board.User
     timestamps(type: :utc_datetime_usec, updated_at: false)
   end
 
@@ -39,9 +40,11 @@
     post |> put_body(attrs) |> put_change(:edited_at, DateTime.utc_now())
   end
 
-  @doc "Marks the post as deleted. The text is kept, for moderators."
-  @spec delete(t()) :: Ecto.Changeset.t()
-  def delete(post), do: change(post, deleted_at: DateTime.utc_now())
+  @doc "Marks the post as deleted by `user`. The text is kept, for moderators."
+  @spec delete(t(), ElxrBB.Board.User.t()) :: Ecto.Changeset.t()
+  def delete(post, user) do
+    change(post, deleted_at: DateTime.utc_now(), deleted_by_id: user.id)
+  end
 
   @doc "Returns the post as readers may see it: a deleted one has no text."
   @spec redact(t()) :: t()
```

`suspended_at` and `locked_at` are times and not true or false. They answer "is it?" and
"since when?" in one field.

## The audit log

Create `lib/elxrbb/audit/entry.ex`:

```elixir file=lib/elxrbb/audit/entry.ex
defmodule ElxrBB.Audit.Entry do
  @moduledoc "One thing that a moderator or an admin did."

  use Ecto.Schema

  import Ecto.Changeset
  import ElxrBB.Board.Validation

  alias ElxrBB.Board.{Forum, Post, Topic, User}

  @types [
    :forum_created,
    :post_deleted,
    :topic_locked,
    :topic_unlocked,
    :user_suspended,
    :user_restored,
    :role_changed
  ]

  @need_reason [:post_deleted, :user_suspended]

  @type t :: %__MODULE__{}

  schema "audit_entries" do
    field :type, Ecto.Enum, values: @types
    belongs_to :actor, User
    belongs_to :user, User
    belongs_to :forum, Forum
    belongs_to :topic, Topic
    belongs_to :post, Post
    field :role, Ecto.Enum, values: [:member, :moderator, :admin]
    field :reason, :string
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  def types, do: @types

  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(entry, attrs) do
    entry
    |> cast(attrs, [:reason])
    |> clean_text([:reason])
    |> validate_length(:reason, max: 500)
    |> then(&if entry.type in @need_reason, do: validate_required(&1, [:reason]), else: &1)
  end
end
```

And `lib/elxrbb/audit.ex`:

```elixir file=lib/elxrbb/audit.ex
defmodule ElxrBB.Audit do
  @moduledoc """
  The record of what moderators and admins did, and why.
  """

  import Ecto.Query

  alias ElxrBB.Audit.Entry
  alias ElxrBB.Board.{Event, Post, User}
  alias ElxrBB.Repo

  @doc """
  Writes an event down, if somebody used a power that members do not have.

  Call this inside the transaction that makes the change. If the entry cannot be
  saved, for example because the reason is missing, then nothing else is either.
  """
  @spec record(Event.t()) :: {:ok, Entry.t() | nil} | {:error, Ecto.Changeset.t()}
  def record(%Event{} = event) do
    if power_used?(event), do: insert(event), else: {:ok, nil}
  end

  defp power_used?(%Event{type: :post_deleted} = event),
    do: event.actor_id != event.record.user_id

  # Forums that come from the seeds or from `iex` have no actor.
  defp power_used?(%Event{type: :forum_created, actor: nil}), do: false
  defp power_used?(%Event{type: type}), do: type in Entry.types()

  defp insert(event) do
    %Entry{
      type: event.type,
      actor_id: event.actor_id,
      forum_id: event.forum_id,
      topic_id: event.topic_id
    }
    |> Map.merge(about(event.record))
    |> Entry.changeset(%{reason: event.reason})
    |> Repo.insert()
  end

  defp about(%User{} = user), do: %{user_id: user.id, role: user.role}
  defp about(%Post{} = post), do: %{user_id: post.user_id, post_id: post.id}
  defp about(_record), do: %{}

  @doc "Lists the latest entries, newest first."
  @spec list() :: [Entry.t()]
  def list do
    Repo.all(
      from e in Entry,
        order_by: [desc: e.id],
        limit: 100,
        preload: [:actor, :user, :forum, :topic]
    )
  end
end
```

`record` gets an event. By now an event knows everything that a log needs: what
happened, to what, where, and who did it. Only the reason is new.

You've reacted to events in two ways so far. This is the third, and it helps to see them
side by side:

| | Runs | If it fails | Used for |
| --- | --- | --- | --- |
| A process that listens | After the commit | Nobody notices | Open pages |
| A job | A little later | It's tried again | Email, chat, notifications |
| A call in the transaction | At the same time | The change is undone | The audit log |

The log needs the strictest one: if there's no entry, then the thing didn't happen, and
the other way around. It also turns "a reason is required" into a rule that can't be
avoided. The missing reason makes the entry invalid, and that undoes the deletion.

Don't use this way for everything. Whatever runs in the transaction makes the change
slower, and can make it fail.

Add the reason and the new types to `lib/elxrbb/board/event.ex`:

```diff file=lib/elxrbb/board/event.ex
@@ -4,13 +4,14 @@
 
   The type is a fact in the past tense. `:record` is what it happened to, as a
   reader may see it, and `:actor` is the user who did it. `:forum_id` and
-  `:topic_id` say where it happened, if it happened in one.
+  `:topic_id` say where it happened, if it happened in one. `:reason` is what a
+  moderator gave as the reason, and is not for everyone to see.
   """
 
   alias ElxrBB.Board
 
   @enforce_keys [:type, :record, :at]
-  defstruct [:type, :record, :at, :actor, :actor_id, :forum_id, :topic_id]
+  defstruct [:type, :record, :at, :actor, :actor_id, :forum_id, :topic_id, :reason]
 
   @type type ::
           :user_joined
@@ -19,6 +20,11 @@
           | :reply_posted
           | :post_edited
           | :post_deleted
+          | :topic_locked
+          | :topic_unlocked
+          | :user_suspended
+          | :user_restored
+          | :role_changed
 
   @type t :: %__MODULE__{
           type: type(),
@@ -27,6 +33,7 @@
           actor: Board.User.t() | nil,
           actor_id: Board.id() | nil,
           forum_id: Board.id() | nil,
-          topic_id: Board.id() | nil
+          topic_id: Board.id() | nil,
+          reason: String.t() | nil
         }
 end
```

Not all of this is news for everyone. The front page lists recent events, and it isn't a
place to tell the world who was suspended. Edit `lib/elxrbb/events.ex`:

```diff file=lib/elxrbb/events.ex
@@ -4,7 +4,7 @@
 
   A subscriber receives `{:event, event}`, where `event` is an
   `ElxrBB.Board.Event`. It can listen to a whole board (`:all`), to one forum
-  (`{:forum, id}`) or to one topic (`{:topic, id}`).
+  (`{:forum, id}`), to one topic (`{:topic, id}`) or to one user (`{:user, id}`).
 
   A process hears only what happens while it is subscribed, so subscribe first and
   read the board second.
@@ -21,7 +21,7 @@
     {ElxrBB.Notifications.ReplyWorker, [:reply_posted]}
   ]
 
-  @type channel :: :all | {:forum, pos_integer()} | {:topic, pos_integer()}
+  @type channel :: :all | {:forum | :topic | :user, pos_integer()}
 
   @doc false
   def child_spec(_arg) do
@@ -74,6 +74,11 @@
     |> Enum.each(&send(&1, {:event, event}))
   end
 
+  # What happens to a member is not news for the whole board.
+  defp channels(%Event{type: type, record: user})
+       when type in [:user_suspended, :user_restored, :role_changed],
+       do: [{:user, user.id}]
+
   defp channels(event) do
     [:all] ++
       if(event.forum_id, do: [{:forum, event.forum_id}], else: []) ++
```

## Ask before every change

This is the longest change in the lesson, but it does the same few things over and over.
Look for these as you read:

- `allow` asks the policy before each change, where the board used to compare ids.
- `change` takes a reason, and records the event in the audit log inside the
  transaction.
- The new functions at the end (`suspend_user`, `set_role` and the rest) share one
  helper, `change_user`.

Edit `lib/elxrbb/board.ex`:

```diff file=lib/elxrbb/board.ex
@@ -4,13 +4,15 @@
 
   A change runs in a database transaction, together with the jobs that it leads to.
   When it has been saved, `ElxrBB.Events` announces it.
+
+  `ElxrBB.Board.Policy` has the rules about who may do what.
   """
 
   import Ecto.Query
 
   alias Ecto.Changeset
-  alias ElxrBB.Board.{Event, Forum, Post, Topic, User}
-  alias ElxrBB.{Events, Repo}
+  alias ElxrBB.{Audit, Events, Repo}
+  alias ElxrBB.Board.{Event, Forum, Policy, Post, Topic, User}
 
   @type id :: pos_integer()
   @type kind :: :user | :forum | :topic | :post
@@ -38,7 +40,11 @@
     end)
   end
 
-  @doc "Adds a forum. Names that produce the same slug count as the same name."
+  @doc """
+  Adds a forum. Names that produce the same slug count as the same name.
+
+  This does not ask who you are. It is for seeds and `iex`. Pages use `open_forum/2`.
+  """
   @spec create_forum(map()) :: {:ok, Forum.t()} | invalid()
   def create_forum(attrs) do
     change(:forum_created, fn ->
@@ -48,16 +54,30 @@
     end)
   end
 
+  @doc "Adds a forum on behalf of a user, who has to be an admin."
+  @spec open_forum(id(), map()) :: {:ok, Forum.t()} | invalid() | not_found() | not_allowed()
+  def open_forum(user_id, attrs) do
+    change(:forum_created, fn ->
+      with {:ok, user} <- fetch_user(user_id),
+           :ok <- allow(user, :open_forum),
+           {:ok, forum} <- %Forum{} |> Forum.changeset(attrs) |> Repo.insert() do
+        {:ok, {user, forum}}
+      end
+    end)
+  end
+
   @doc """
   Starts a topic. `attrs` holds the `:title` and the `:body` of the opening post.
 
   A topic without a post never exists: both are saved, or neither is.
   """
-  @spec create_topic(id(), id(), map()) :: {:ok, Topic.t()} | invalid() | not_found()
+  @spec create_topic(id(), id(), map()) ::
+          {:ok, Topic.t()} | invalid() | not_found() | not_allowed()
   def create_topic(forum_id, user_id, attrs) do
     change(:topic_started, fn ->
-      with {:ok, _forum} <- fetch_forum(forum_id),
+      with {:ok, forum} <- fetch_forum(forum_id),
            {:ok, user} <- fetch_user(user_id),
+           :ok <- allow(user, :start_topic, forum),
            {:ok, topic} <- insert_topic(forum_id, user, attrs) do
         {:ok, {user, topic}}
       end
@@ -79,11 +99,13 @@
   To answer another post, pass its id as `:parent_id`. It has to be in the same
   topic and not deleted.
   """
-  @spec create_post(id(), id(), map()) :: {:ok, Post.t()} | invalid() | not_found()
+  @spec create_post(id(), id(), map()) ::
+          {:ok, Post.t()} | invalid() | not_found() | not_allowed()
   def create_post(topic_id, user_id, attrs) do
     change(:reply_posted, fn ->
       with {:ok, topic} <- fetch_topic(topic_id),
            {:ok, user} <- fetch_user(user_id),
+           :ok <- allow(user, :reply, topic),
            {:ok, post} <- insert_post(topic, user, attrs) do
         {:ok, {user, post}}
       end
@@ -91,29 +113,32 @@
   end
 
   # The post and the numbers on its topic change together, or not at all. Two replies
-  # may finish in either order, so the topic keeps the higher id.
+  # may finish in either order, so the topic keeps the higher id. If a moderator has
+  # locked the topic in the meantime, no row is updated, and the post is undone.
   defp insert_post(topic, user, attrs) do
     changeset =
       %Post{topic_id: topic.id, user_id: user.id}
       |> Post.changeset(attrs)
       |> validate_parent(topic.id)
 
-    with {:ok, post} <- Repo.insert(changeset) do
-      Repo.update_all(
-        from(t in Topic,
-          where: t.id == ^topic.id,
-          update: [
-            inc: [post_count: 1],
-            set: [last_post_id: fragment("GREATEST(?, ?)", t.last_post_id, ^post.id)]
-          ]
-        ),
-        []
-      )
-
+    with {:ok, post} <- Repo.insert(changeset),
+         {1, _} <- Repo.update_all(count_post(topic, user, post), []) do
       {:ok, %{post | topic: topic, user: user}}
+    else
+      {0, _} -> {:error, :not_allowed}
+      error -> error
     end
   end
 
+  defp count_post(topic, user, post) do
+    from t in Topic,
+      where: t.id == ^topic.id and (is_nil(t.locked_at) or ^Policy.staff?(user)),
+      update: [
+        inc: [post_count: 1],
+        set: [last_post_id: fragment("GREATEST(?, ?)", t.last_post_id, ^post.id)]
+      ]
+  end
+
   defp validate_parent(changeset, topic_id) do
     Changeset.validate_change(changeset, :parent_id, fn :parent_id, id ->
       live = from p in Post, where: p.topic_id == ^topic_id and is_nil(p.deleted_at)
@@ -127,37 +152,118 @@
           {:ok, Post.t()} | invalid() | not_found() | not_allowed()
   def edit_post(post_id, user_id, attrs) do
     change(:post_edited, fn ->
-      with {:ok, post} <- lock_own_post(post_id, user_id),
+      with {:ok, user} <- fetch_user(user_id),
+           {:ok, post} <- lock_post(post_id),
+           :ok <- allow(user, :edit, post),
            {:ok, post} <- post |> Post.edit(attrs) |> Repo.update() do
-        {:ok, {post.user, post}}
+        {:ok, {user, post}}
       end
     end)
   end
 
-  @doc "Deletes a post, leaving its place in the topic. Only its author may do this."
-  @spec delete_post(id(), id()) :: {:ok, Post.t()} | not_found() | not_allowed()
-  def delete_post(post_id, user_id) do
-    change(:post_deleted, fn ->
-      with {:ok, post} <- lock_own_post(post_id, user_id),
-           {:ok, post} <- post |> Post.delete() |> Repo.update() do
+  @doc """
+  Deletes a post, leaving its place in the topic.
+
+  Its author may do this, and so may moderators, who have to give a reason.
+  """
+  @spec delete_post(id(), id(), String.t() | nil) ::
+          {:ok, Post.t()} | invalid() | not_found() | not_allowed()
+  def delete_post(post_id, user_id, reason \\ nil) do
+    change(:post_deleted, reason, fn ->
+      with {:ok, user} <- fetch_user(user_id),
+           {:ok, post} <- lock_post(post_id),
+           :ok <- allow(user, :delete, post),
+           {:ok, post} <- post |> Post.delete(user) |> Repo.update() do
         Repo.update_all(from(t in Topic, where: t.id == ^post.topic_id), inc: [post_count: -1])
-        {:ok, {post.user, Post.redact(post)}}
+        {:ok, {user, Post.redact(post)}}
       end
     end)
   end
 
   # Nobody else can change the post until this transaction ends. Without the lock,
   # two requests to delete it could both succeed and count it twice.
-  defp lock_own_post(post_id, user_id) do
+  defp lock_post(post_id) do
     query = from p in Post, where: p.id == ^post_id and is_nil(p.deleted_at), lock: "FOR UPDATE"
 
     case Repo.one(query) do
-      %Post{user_id: ^user_id} = post -> {:ok, Repo.preload(post, [:user, :topic])}
-      %Post{} -> {:error, :not_allowed}
       nil -> {:error, {:not_found, :post}}
+      post -> {:ok, Repo.preload(post, [:user, :topic])}
     end
   end
 
+  ## Moderating
+
+  @doc "Locks a topic, so that only moderators can reply."
+  @spec lock_topic(id(), id()) :: {:ok, Topic.t()} | not_found() | not_allowed()
+  def lock_topic(topic_id, user_id) do
+    set_lock(:topic_locked, topic_id, user_id, DateTime.utc_now())
+  end
+
+  @spec unlock_topic(id(), id()) :: {:ok, Topic.t()} | not_found() | not_allowed()
+  def unlock_topic(topic_id, user_id), do: set_lock(:topic_unlocked, topic_id, user_id, nil)
+
+  defp set_lock(type, topic_id, user_id, at) do
+    change(type, fn ->
+      with {:ok, user} <- fetch_user(user_id),
+           {:ok, topic} <- fetch_topic(topic_id),
+           :ok <- allow(user, :lock, topic),
+           {:ok, topic} <- topic |> Changeset.change(locked_at: at) |> Repo.update() do
+        {:ok, {user, topic}}
+      end
+    end)
+  end
+
+  @doc "Stops a member from writing. A reason is needed."
+  @spec suspend_user(id(), id(), String.t() | nil) ::
+          {:ok, User.t()} | invalid() | not_found() | not_allowed()
+  def suspend_user(actor_id, user_id, reason) do
+    change_user(:user_suspended, actor_id, user_id, :suspend, reason, fn user ->
+      Changeset.change(user, suspended_at: DateTime.utc_now())
+    end)
+  end
+
+  @spec restore_user(id(), id()) :: {:ok, User.t()} | not_found() | not_allowed()
+  def restore_user(actor_id, user_id) do
+    change_user(:user_restored, actor_id, user_id, :suspend, nil, fn user ->
+      Changeset.change(user, suspended_at: nil)
+    end)
+  end
+
+  @doc """
+  Changes a member's role. Only an admin may do this.
+
+  The first admin cannot be made by another one, so from `iex` you can pass
+  `:system` as the actor.
+  """
+  @spec set_role(id() | :system, id(), atom() | String.t()) ::
+          {:ok, User.t()} | invalid() | not_found() | not_allowed()
+  def set_role(actor_id, user_id, role) do
+    change_user(:role_changed, actor_id, user_id, :set_role, nil, &User.role(&1, role))
+  end
+
+  defp change_user(type, actor_id, user_id, action, reason, changeset) do
+    change(type, reason, fn ->
+      with {:ok, actor} <- fetch_actor(actor_id),
+           {:ok, user} <- fetch_user(user_id),
+           :ok <- allow(actor, action, user),
+           {:ok, user} <- user |> changeset.() |> Repo.update() do
+        {:ok, {if(actor != :system, do: actor), user}}
+      end
+    end)
+  end
+
+  defp fetch_actor(:system), do: {:ok, :system}
+  defp fetch_actor(id), do: fetch_user(id)
+
+  # The user was read a moment ago, in this transaction. A page may have an old copy,
+  # from before a moderator lost their role.
+  defp allow(user, action, record \\ nil)
+  defp allow(:system, _action, _record), do: :ok
+
+  defp allow(user, action, record) do
+    if Policy.can?(user, action, record), do: :ok, else: {:error, :not_allowed}
+  end
+
   @doc """
   Adds views to topics. `counts` maps the id of each topic to a number.
 
@@ -230,13 +336,14 @@
   ## Saving and announcing
 
   # Every change goes through here. `fun` makes the change, and returns who did it
-  # and what it happened to. The jobs are saved with it. Open pages hear about it
-  # after the commit, because until then nobody else can see it.
-  defp change(type, fun) do
+  # and what it happened to. The audit entry and the jobs are saved with it. Open
+  # pages hear about it after the commit, because until then nobody else can see it.
+  defp change(type, reason \\ nil, fun) do
     result =
       Repo.transact(fn ->
-        with {:ok, {actor, record}} <- fun.() do
-          event = event(type, actor, record)
+        with {:ok, {actor, record}} <- fun.(),
+             event = event(type, actor, record, reason),
+             {:ok, _entry} <- Audit.record(event) do
           Events.enqueue(event)
           {:ok, event}
         end
@@ -248,7 +355,7 @@
     end
   end
 
-  defp event(type, actor, record) do
+  defp event(type, actor, record, reason) do
     {forum_id, topic_id} = location(record)
 
     %Event{
@@ -258,7 +365,8 @@
       actor_id: actor && actor.id,
       actor: actor,
       forum_id: forum_id,
-      topic_id: topic_id
+      topic_id: topic_id,
+      reason: reason
     }
   end
 
```

`lock_own_post` had two jobs, to lock the post and to check its owner. Now it only
locks, and `allow` asks the policy. Two details deserve a closer look.

**The user is read again for every change.** The page got its copy of the user when it
was opened, perhaps an hour ago. If an admin has taken away someone's role since then,
the old copy still says `:moderator`. So the board uses only the id, and reads the rest
from the database.

**A lock can arrive in the middle.** Suppose a member sends a reply. The board reads the
topic, which is open. Then a moderator locks it, and then the reply is saved. To prevent
that, `count_post` repeats the condition in the update that every reply needs anyway. If
the topic was locked in the meantime, no row matches, and the transaction undoes the
post. It's lesson 10's rule again: let the database decide at the moment of writing.

## Pages

Moderators get a page for the log, and nobody else should even learn that it exists.
Edit `lib/elxrbb_web/auth.ex`:

```diff file=lib/elxrbb_web/auth.ex
@@ -13,6 +13,7 @@
   import Plug.Conn
 
   alias ElxrBB.Accounts
+  alias ElxrBB.Board.Policy
 
   def on_mount(:default, _params, browser, socket) do
     {:cont, assign_session(socket, browser["token"])}
@@ -29,6 +30,17 @@
     end
   end
 
+  # For pages that only moderators may see. Others learn nothing, not even that the
+  # page exists.
+  def on_mount(:staff, _params, browser, socket) do
+    socket = assign_session(socket, browser["token"])
+    account = socket.assigns.current_account
+
+    if Policy.can?(account && account.user, :read_audit_log),
+      do: {:cont, socket},
+      else: raise(ElxrBBWeb.NotFoundError)
+  end
+
   defp assign_session(socket, token) do
     case Accounts.fetch_session(token) do
       {:ok, session} -> assign(socket, current_session: session, current_account: session.account)
```

Edit `lib/elxrbb_web/router.ex`:

```diff file=lib/elxrbb_web/router.ex
@@ -21,6 +21,7 @@
       live "/", ForumsLive
       live "/forums/:id", ForumLive
       live "/topics/:id", TopicLive
+      live "/users/:id", UserLive
       live "/sign-in", SignInLive
       live "/sign-in/:token", LinkLive
     end
@@ -31,6 +32,11 @@
       live "/notifications", NotificationsLive
     end
 
+    live_session :staff,
+      on_mount: [{ElxrBBWeb.Auth, :staff}, ElxrBBWeb.Online, ElxrBBWeb.Unread] do
+      live "/audit", AuditLive
+    end
+
     post "/session", SessionController, :create
     post "/sign-out", SessionController, :delete
   end
```

Edit `lib/elxrbb_web/components/layouts.ex`:

```diff file=lib/elxrbb_web/components/layouts.ex
@@ -3,6 +3,8 @@
 
   use ElxrBBWeb, :html
 
+  alias ElxrBB.Board.Policy
+
   @doc "The HTML document around a page. It is sent once and never updated."
   def root(assigns) do
     ~H"""
@@ -50,6 +52,9 @@
             Replies<span :if={@unread > 0}> ({@unread} new)</span>
           </.link>
         </span>
+        <.link :if={@account && Policy.can?(@account.user, :read_audit_log)} href={~p"/audit"}>
+          Audit log
+        </.link>
         <.link :if={@account} href={~p"/settings"}>{@account.user.username}</.link>
         <.form :if={@account} for={%{}} id="sign-out" action={~p"/sign-out"}>
           <button>Sign out</button>
```

Posts get their moderation buttons in the shared component. Edit
`lib/elxrbb_web/components/components.ex`:

```diff file=lib/elxrbb_web/components/components.ex
@@ -3,7 +3,7 @@
 
   use ElxrBBWeb, :html
 
-  alias ElxrBB.Board.Event
+  alias ElxrBB.Board.{Event, Policy}
 
   @doc "Shows a time, in a form that both people and programs can read."
   attr :at, DateTime, required: true
@@ -59,47 +59,60 @@
   @doc """
   Shows threads as nested lists. Each thread shows its replies with this same function.
 
-  A member gets buttons to reply, and to change their own posts.
+  A member gets buttons for what they may do.
   """
   attr :threads, :list, required: true
-  attr :user_id, :integer, default: nil, doc: "The member who is looking, if any"
+  attr :user, :any, default: nil, doc: "The member who is looking, if any"
+  attr :topic, :any, required: true
 
   def threads(assigns) do
     ~H"""
     <ol :if={@threads != []} class="threads">
       <li :for={%{post: post, replies: replies} <- @threads}>
         <article id={"post-#{post.id}"}>
-          <p :if={post.deleted_at} class="deleted">This post was deleted.</p>
+          <p :if={post.deleted_at} class="deleted">
+            {if post.deleted_by_id == post.user_id,
+              do: "This post was deleted.",
+              else: "A moderator removed this post."}
+          </p>
           <div :if={!post.deleted_at}>
             <p class="meta">
-              <strong>{post.user.username}</strong>
+              <.link navigate={~p"/users/#{post.user}"}>{post.user.username}</.link>
               <.time at={post.inserted_at} />
               <span :if={post.edited_at}>(edited)</span>
             </p>
             <p class="body">{post.body}</p>
-            <p :if={@user_id} class="actions">
+            <p :if={@user} class="actions">
               <button
+                :if={Policy.can?(@user, :reply, @topic)}
                 phx-click="reply"
                 phx-value-id={post.id}
                 aria-label={"Reply to #{post.user.username}"}
               >
                 Reply
               </button>
-              <button :if={post.user_id == @user_id} phx-click="edit" phx-value-id={post.id}>
+              <button :if={Policy.can?(@user, :edit, post)} phx-click="edit" phx-value-id={post.id}>
                 Edit
               </button>
               <button
-                :if={post.user_id == @user_id}
+                :if={post.user_id == @user.id and Policy.can?(@user, :delete, post)}
                 phx-click="delete"
                 phx-value-id={post.id}
                 data-confirm="Delete this post?"
               >
                 Delete
               </button>
+              <button
+                :if={post.user_id != @user.id and Policy.can?(@user, :delete, post)}
+                phx-click="remove"
+                phx-value-id={post.id}
+              >
+                Remove
+              </button>
             </p>
           </div>
         </article>
-        <.threads threads={replies} user_id={@user_id} />
+        <.threads threads={replies} user={@user} topic={@topic} />
       </li>
     </ol>
     """
@@ -111,12 +124,32 @@
     who = event.actor && event.actor.username
 
     case event.type do
-      :user_joined -> "#{who} joined"
-      :forum_created -> "The forum “#{event.record.name}” opened"
-      :topic_started -> "#{who} started “#{event.record.title}”"
-      :reply_posted -> "#{who} replied in “#{event.record.topic.title}”"
-      :post_edited -> "#{who} edited a post in “#{event.record.topic.title}”"
-      :post_deleted -> "#{who} deleted a post in “#{event.record.topic.title}”"
+      :user_joined ->
+        "#{who} joined"
+
+      :forum_created ->
+        "The forum “#{event.record.name}” opened"
+
+      :topic_started ->
+        "#{who} started “#{event.record.title}”"
+
+      :reply_posted ->
+        "#{who} replied in “#{event.record.topic.title}”"
+
+      :post_edited ->
+        "#{who} edited a post in “#{event.record.topic.title}”"
+
+      :post_deleted when event.actor_id == event.record.user_id ->
+        "#{who} deleted a post in “#{event.record.topic.title}”"
+
+      :post_deleted ->
+        "A moderator removed a post in “#{event.record.topic.title}”"
+
+      :topic_locked ->
+        "“#{event.record.title}” was locked"
+
+      :topic_unlocked ->
+        "“#{event.record.title}” was unlocked"
     end
   end
 
```

The buttons ask the same policy as the board. If a rule changes, both follow, and you
won't have a button that never works.

The topic page learns to lock a topic and to ask for a reason. Edit
`lib/elxrbb_web/live/topic_live.ex`:

```diff file=lib/elxrbb_web/live/topic_live.ex
@@ -4,7 +4,7 @@
   use ElxrBBWeb, :live_view
 
   alias ElxrBB.{Board, Events, Notifications}
-  alias ElxrBB.Board.{Thread, Views}
+  alias ElxrBB.Board.{Policy, Thread, Views}
   alias ElxrBBWeb.{Limits, NotFoundError, Online, Param}
   alias Phoenix.LiveView.JS
 
@@ -23,7 +23,7 @@
         socket =
           socket
           |> Online.enter({:topic, id})
-          |> assign(topic: topic, page_title: topic.title, news: nil)
+          |> assign(topic: topic, page_title: topic.title, news: nil, me: me(socket))
           |> write(:topic)
           |> assign(focus: false)
           |> load()
@@ -37,20 +37,25 @@
 
   @impl true
   def handle_info({:event, event}, socket) do
-    {:noreply, socket |> assign(news: describe(event)) |> load()}
+    {:ok, topic} = Board.fetch_topic(socket.assigns.topic.id)
+    {:noreply, socket |> assign(topic: topic, news: describe(event)) |> load()}
   end
 
+  defp me(%{assigns: %{current_account: nil}}), do: nil
+  defp me(%{assigns: %{current_account: account}}), do: account.user
+
   defp mark_read(nil, _topic_id), do: :ok
   defp mark_read(account, id), do: Notifications.mark_read(account.user_id, topic_id: id)
 
   # A page without a form can still send events. This is the check that counts.
   @impl true
-  def handle_event(_event, _params, %{assigns: %{current_account: nil}} = socket) do
+  def handle_event(_event, _params, %{assigns: %{me: nil}} = socket) do
     {:noreply, socket}
   end
 
   def handle_event("reply", %{"id" => id}, socket), do: {:noreply, open(socket, :reply, id)}
   def handle_event("edit", %{"id" => id}, socket), do: {:noreply, open(socket, :edit, id)}
+  def handle_event("remove", %{"id" => id}, socket), do: {:noreply, open(socket, :remove, id)}
   def handle_event("cancel", _params, socket), do: {:noreply, write(socket, :topic)}
 
   # Keeps what was typed, so that nothing is lost if the connection drops.
@@ -59,7 +64,7 @@
   end
 
   def handle_event("save", %{"post" => params}, socket) do
-    with :ok <- Limits.write(socket.assigns.current_account.user),
+    with :ok <- Limits.write(socket.assigns.me),
          {:ok, _post} <- save(socket.assigns, params["body"]) do
       {:noreply, write(socket, :topic)}
     else
@@ -67,27 +72,37 @@
         {:noreply, socket |> fill(params) |> put_flash(:error, "Not so fast. Wait a minute.")}
 
       {:error, %Ecto.Changeset{errors: errors}} ->
-        errors = Keyword.put_new(errors, :body, errors[:parent_id])
+        errors = [body: errors[:body] || errors[:parent_id] || errors[:reason]]
         {:noreply, fill(socket, params, errors)}
 
       {:error, _reason} ->
-        {:noreply, put_flash(socket, :error, "You cannot change that post.")}
+        {:noreply, put_flash(socket, :error, "You cannot do that.")}
     end
   end
 
   def handle_event("delete", %{"id" => id}, socket) do
-    case Board.delete_post(Param.id!(id), socket.assigns.current_account.user_id) do
-      {:ok, _post} -> {:noreply, socket}
-      {:error, _reason} -> {:noreply, put_flash(socket, :error, "You cannot delete that post.")}
-    end
+    {:noreply, report(socket, Board.delete_post(Param.id!(id), socket.assigns.me.id))}
+  end
+
+  def handle_event("lock", _params, %{assigns: %{me: me, topic: topic}} = socket) do
+    result =
+      if topic.locked_at,
+        do: Board.unlock_topic(topic.id, me.id),
+        else: Board.lock_topic(topic.id, me.id)
+
+    {:noreply, report(socket, result)}
   end
 
+  defp report(socket, {:ok, _record}), do: socket
+  defp report(socket, {:error, _reason}), do: put_flash(socket, :error, "You cannot do that.")
+
   # Who is writing always comes from the session, and never from the browser.
-  defp save(%{writing: writing, topic: topic, current_account: %{user_id: me}}, body) do
+  defp save(%{writing: writing, topic: topic, me: %{id: me}}, body) do
     case writing do
       :topic -> Board.create_post(topic.id, me, %{body: body})
       {:reply, post} -> Board.create_post(topic.id, me, %{body: body, parent_id: post.id})
       {:edit, post} -> Board.edit_post(post.id, me, %{body: body})
+      {:remove, post} -> Board.delete_post(post.id, me, body)
     end
   end
 
@@ -118,6 +133,7 @@
   defp label(:topic), do: "Reply to the topic"
   defp label({:reply, post}), do: "Reply to #{post.user.username}"
   defp label({:edit, _post}), do: "Edit your post"
+  defp label({:remove, post}), do: "Why do you remove the post by #{post.user.username}?"
 
   defp load(socket) do
     posts = Board.list_posts(socket.assigns.topic.id)
@@ -130,11 +146,22 @@
     <Layouts.app flash={@flash} online={@online} account={@current_account} unread={@unread}>
       <h1>{@topic.title}</h1>
       <p class="meta" id="readers">{@readers} reading this now</p>
-      <.threads threads={@threads} user_id={@current_account && @current_account.user_id} />
+      <.threads threads={@threads} user={@me} topic={@topic} />
       <p class="news" role="status">{@news}</p>
 
-      <p :if={!@current_account}><.link navigate={~p"/sign-in"}>Sign in</.link> to reply.</p>
-      <.form :if={@current_account} for={@form} id="write" phx-change="typing" phx-submit="save">
+      <button :if={Policy.can?(@me, :lock, @topic)} phx-click="lock">
+        {if @topic.locked_at, do: "Unlock this topic", else: "Lock this topic"}
+      </button>
+      <p :if={@topic.locked_at} id="locked">This topic is locked.</p>
+      <p :if={@me && @me.suspended_at}>You are suspended and cannot write.</p>
+      <p :if={!@me}><.link navigate={~p"/sign-in"}>Sign in</.link> to reply.</p>
+      <.form
+        :if={Policy.can?(@me, :reply, @topic)}
+        for={@form}
+        id="write"
+        phx-change="typing"
+        phx-submit="save"
+      >
         <.input
           field={@form[:body]}
           type="textarea"
@@ -143,7 +170,9 @@
           required
           phx-mounted={@focus && JS.focus()}
         />
-        <button phx-disable-with="Saving…">Save</button>
+        <button phx-disable-with="Saving…">
+          {if match?({:remove, _post}, @writing), do: "Remove", else: "Save"}
+        </button>
         <button :if={@writing != :topic} type="button" phx-click="cancel">Cancel</button>
       </.form>
     </Layouts.app>
```

A moderator who removes a post uses the form that's already on the page. It only asks a
different question.

Admins can now open forums in the browser. Edit `lib/elxrbb_web/live/forums_live.ex`:

```diff file=lib/elxrbb_web/live/forums_live.ex
@@ -4,16 +4,34 @@
   use ElxrBBWeb, :live_view
 
   alias ElxrBB.{Board, Events}
-  alias ElxrBB.Board.Recent
+  alias ElxrBB.Board.{Policy, Recent}
 
   @impl true
   def mount(_params, _session, socket) do
     if connected?(socket), do: Events.subscribe(:board)
 
+    account = socket.assigns.current_account
+    socket = assign(socket, me: account && account.user, form: to_form(%{}, as: "forum"))
     {:ok, assign(socket, forums: Board.list_forums(), recent: Recent.list())}
   end
 
   @impl true
+  def handle_event("open", %{"forum" => params}, %{assigns: %{me: %{id: id}}} = socket) do
+    case Board.open_forum(id, params) do
+      {:ok, forum} ->
+        {:noreply, push_navigate(socket, to: ~p"/forums/#{forum}")}
+
+      {:error, %Ecto.Changeset{} = changeset} ->
+        {:noreply, assign(socket, form: to_form(changeset, as: "forum"))}
+
+      {:error, _reason} ->
+        {:noreply, put_flash(socket, :error, "You cannot do that.")}
+    end
+  end
+
+  def handle_event("open", _params, socket), do: {:noreply, socket}
+
+  @impl true
   def handle_info({:event, event}, socket) do
     recent = Enum.take(Enum.uniq([event | socket.assigns.recent]), 20)
     {:noreply, assign(socket, forums: Board.list_forums(), recent: recent)}
@@ -32,6 +50,15 @@
         </li>
       </ul>
 
+      <section :if={Policy.can?(@me, :open_forum)} aria-labelledby="new-forum">
+        <h2 id="new-forum">Open a forum</h2>
+        <.form for={@form} id="forum-form" phx-submit="open">
+          <.input field={@form[:name]} label="Name" maxlength="120" required />
+          <.input field={@form[:description]} label="Description" maxlength="1000" />
+          <button>Open</button>
+        </.form>
+      </section>
+
       <section aria-labelledby="recent">
         <h2 id="recent">Recent activity</h2>
         <p :if={@recent == []}>Nothing has happened yet.</p>
```

Members may write ten posts a minute since lesson 13. A moderator who removes the work
of a spammer needs more than that. Edit `lib/elxrbb_web/limits.ex`:

```diff file=lib/elxrbb_web/limits.ex
@@ -7,7 +7,7 @@
   """
 
   alias ElxrBB.Accounts.Account
-  alias ElxrBB.Board.User
+  alias ElxrBB.Board.{Policy, User}
   alias ElxrBB.RateLimit
 
   @quarter 15 * 60
@@ -20,9 +20,11 @@
   @spec password(term(), term()) :: :ok | :error
   def password(ip, email), do: both({:password, ip}, 30, {:password, name(email)}, 5)
 
-  @doc "Before a member writes something."
+  @doc "Before a member writes something. Moderators may have a lot to clean up."
   @spec write(User.t()) :: :ok | :error
-  def write(user), do: RateLimit.hit({:write, user.id}, 10, 60)
+  def write(user) do
+    if Policy.staff?(user), do: :ok, else: RateLimit.hit({:write, user.id}, 10, 60)
+  end
 
   defp both(key1, limit1, key2, limit2) do
     with :ok <- RateLimit.hit(key1, limit1, @quarter), do: RateLimit.hit(key2, limit2, @quarter)
```

Starting a topic can now be refused, so edit `lib/elxrbb_web/live/forum_live.ex`:

```diff file=lib/elxrbb_web/live/forum_live.ex
@@ -48,6 +48,9 @@
 
       {:error, %Ecto.Changeset{errors: errors}} ->
         {:noreply, assign(socket, form: to_form(params, as: "topic", errors: errors))}
+
+      {:error, _reason} ->
+        {:noreply, put_flash(socket, :error, "You cannot do that.")}
     end
   end
 
```

Every member gets a page. Create `lib/elxrbb_web/live/user_live.ex`:

```elixir file=lib/elxrbb_web/live/user_live.ex
defmodule ElxrBBWeb.UserLive do
  @moduledoc "One member, as everyone can see them. Moderators can act on them here."

  use ElxrBBWeb, :live_view

  alias ElxrBB.{Board, Events}
  alias ElxrBB.Board.Policy
  alias ElxrBBWeb.{NotFoundError, Param}

  @impl true
  def mount(%{"id" => param}, _session, socket) do
    id = Param.id!(param)
    if connected?(socket), do: Events.subscribe(:board, {:user, id})

    case Board.fetch_user(id) do
      {:ok, user} ->
        account = socket.assigns.current_account
        socket = assign(socket, user: user, page_title: user.username, form: empty_form())
        {:ok, assign(socket, me: account && account.user)}

      {:error, _reason} ->
        raise NotFoundError
    end
  end

  @impl true
  def handle_info({:event, event}, socket), do: {:noreply, assign(socket, user: event.record)}

  @impl true
  def handle_event(_event, _params, %{assigns: %{me: nil}} = socket), do: {:noreply, socket}

  def handle_event("suspend", %{"suspend" => %{"reason" => reason} = params}, socket) do
    case Board.suspend_user(socket.assigns.me.id, socket.assigns.user.id, reason) do
      {:error, %Ecto.Changeset{errors: errors}} ->
        {:noreply, assign(socket, form: to_form(params, as: "suspend", errors: errors))}

      result ->
        {:noreply, socket |> assign(form: empty_form()) |> report(result)}
    end
  end

  def handle_event("restore", _params, socket) do
    {:noreply, report(socket, Board.restore_user(socket.assigns.me.id, socket.assigns.user.id))}
  end

  def handle_event("set_role", %{"role" => role}, socket) do
    result = Board.set_role(socket.assigns.me.id, socket.assigns.user.id, role)
    {:noreply, report(socket, result)}
  end

  defp report(socket, {:ok, _user}), do: put_flash(socket, :info, "Done.")
  defp report(socket, {:error, _reason}), do: put_flash(socket, :error, "You cannot do that.")

  defp empty_form, do: to_form(%{}, as: "suspend")

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} online={@online} account={@current_account} unread={@unread}>
      <h1>{@user.username}</h1>
      <p id="role">{String.capitalize("#{@user.role}")} since <.time at={@user.inserted_at} /></p>
      <p :if={@user.suspended_at} id="suspended">This member is suspended and cannot write.</p>

      <section :if={Policy.can?(@me, :suspend, @user)} aria-labelledby="suspend">
        <h2 id="suspend">Suspension</h2>
        <button :if={@user.suspended_at} phx-click="restore">Let them write again</button>
        <.form :if={!@user.suspended_at} for={@form} id="suspend-form" phx-submit="suspend">
          <.input field={@form[:reason]} label="Reason, for the audit log" maxlength="500" required />
          <button>Suspend</button>
        </.form>
      </section>

      <section :if={Policy.can?(@me, :set_role, @user)} aria-labelledby="set-role">
        <h2 id="set-role">Role</h2>
        <form id="role-form" phx-submit="set_role">
          <label for="new-role">New role</label>
          <select id="new-role" name="role">
            <option
              :for={role <- ~w(member moderator admin)}
              value={role}
              selected={role == "#{@user.role}"}
            >
              {role}
            </option>
          </select>
          <button>Change role</button>
        </form>
      </section>
    </Layouts.app>
    """
  end
end
```

And the log. Create `lib/elxrbb_web/live/audit_live.ex`:

```elixir file=lib/elxrbb_web/live/audit_live.ex
defmodule ElxrBBWeb.AuditLive do
  @moduledoc "What moderators and admins did. Only they can read it."

  use ElxrBBWeb, :live_view

  alias ElxrBB.Audit
  alias ElxrBB.Audit.Entry

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, page_title: "Audit log", entries: Audit.list())}
  end

  defp say(%Entry{type: type} = entry) do
    case type do
      :forum_created -> "opened the forum “#{entry.forum.name}”"
      :post_deleted -> "removed a post by #{entry.user.username} in “#{entry.topic.title}”"
      :topic_locked -> "locked “#{entry.topic.title}”"
      :topic_unlocked -> "unlocked “#{entry.topic.title}”"
      :user_suspended -> "suspended #{entry.user.username}"
      :user_restored -> "restored #{entry.user.username}"
      :role_changed -> "changed the role of #{entry.user.username} to #{entry.role}"
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} online={@online} account={@current_account} unread={@unread}>
      <h1>Audit log</h1>
      <p :if={@entries == []}>Nobody has done anything yet.</p>
      <ul class="cards">
        <li :for={entry <- @entries} id={"entry-#{entry.id}"}>
          <strong>{if entry.actor, do: entry.actor.username, else: "The system"}</strong>
          {say(entry)} <.time at={entry.inserted_at} />
          <p :if={entry.reason}>Reason: {entry.reason}</p>
        </li>
      </ul>
    </Layouts.app>
    """
  end
end
```

Edit `priv/static/app.css`:

```diff file=priv/static/app.css
@@ -46,7 +46,7 @@
 form { margin: 1rem 0; }
 nav form { margin: 0; }
 label { display: block; margin-top: 0.75rem; }
-input, textarea, button { font: inherit; padding: 0.4rem 0.6rem; }
+input, textarea, select, button { font: inherit; padding: 0.4rem 0.6rem; }
 input, textarea { box-sizing: border-box; width: 100%; }
 main form > button { margin-top: 0.75rem; }
 .actions { display: flex; gap: 0.5rem; margin: 0.25rem 0 0; }
```

## Try it

```console run
$ mix ecto.migrate
```

```console
$ iex -S mix phx.server
```

Only an admin can make another admin, so someone has to be the first. Sign in, and then
use the name that you chose:

```elixir example
user = ElxrBB.Repo.get_by!(ElxrBB.Board.User, username: "you")
ElxrBB.Board.set_role(:system, user.id, :admin)
```

Load the page again, and open a forum. Then sign in as someone else in a private
window, post something rude, and deal with it as the admin. The other window follows
along. At the end, read the audit log.

Try to tidy it up, too:

```elixir example
ElxrBB.Repo.delete_all(ElxrBB.Audit.Entry)
```

## Test it

The policy comes first, because it can be tested without anything else. Create
`test/elxrbb/board/policy_test.exs`:

```elixir file=test/elxrbb/board/policy_test.exs
defmodule ElxrBB.Board.PolicyTest do
  use ExUnit.Case, async: true

  alias ElxrBB.Board.{Policy, Post, Topic, User}

  @visitor nil
  @member %User{id: 1, role: :member}
  @moderator %User{id: 2, role: :moderator}
  @admin %User{id: 3, role: :admin}
  @everyone [@visitor, @member, @moderator, @admin]

  @other_member %User{id: 4, role: :member}
  @other_moderator %User{id: 5, role: :moderator}
  @other_admin %User{id: 6, role: :admin}

  # Each line: who may do it, the action and the record.
  test "who may do what" do
    for {allowed, action, record} <- [
          {[@member, @moderator, @admin], :start_topic, nil},
          {[@member, @moderator, @admin], :reply, %Topic{}},
          {[@moderator, @admin], :reply, %Topic{locked_at: ~U[2026-01-01 00:00:00Z]}},
          {[], :edit, %Post{user_id: 4}},
          {[@member], :edit, %Post{user_id: 1}},
          {[@moderator, @admin], :delete, %Post{user_id: 4}},
          {[@member, @moderator, @admin], :delete, %Post{user_id: 1}},
          {[@moderator, @admin], :lock, %Topic{}},
          {[@moderator, @admin], :read_audit_log, nil},
          {[@admin], :open_forum, nil},
          {[@moderator, @admin], :suspend, @other_member},
          {[@admin], :suspend, @other_moderator},
          {[], :suspend, @other_admin},
          {[], :suspend, @admin},
          {[@admin], :set_role, @other_admin},
          {[], :set_role, @admin},
          {[], :something_new, nil}
        ] do
      may = Enum.filter(@everyone, &Policy.can?(&1, action, record))
      # With the action and the record in it, a failure shows which line is wrong.
      assert {action, record, may} == {action, record, allowed}
    end
  end

  test "someone who is suspended may do nothing, whatever their role" do
    suspended = %{@admin | suspended_at: DateTime.utc_now()}
    refute Policy.can?(suspended, :reply, %Topic{})
    refute Policy.can?(suspended, :edit, %Post{user_id: suspended.id})
    refute Policy.can?(suspended, :read_audit_log)
  end
end
```

This is the table from the start of the lesson, written as data. For each line the test
asks for everyone, not only for those who may, so a rule that's too generous fails here
just like one that's too strict.

The next file checks the board and the log together. If you only read one test in it,
make it the one where a missing reason undoes the deletion. Create
`test/elxrbb/moderation_test.exs`:

```elixir file=test/elxrbb/moderation_test.exs
defmodule ElxrBB.ModerationTest do
  use ElxrBB.DataCase, async: true

  alias ElxrBB.{Audit, Board, Events, Repo}
  alias ElxrBB.Audit.Entry

  setup do
    [ada, mod, admin] =
      for name <- ~w(ada mod admin) do
        {:ok, user} = Board.create_user(%{username: name})
        user
      end

    {:ok, mod} = Board.set_role(:system, mod.id, :moderator)
    {:ok, admin} = Board.set_role(:system, admin.id, :admin)
    {:ok, forum} = Board.create_forum(%{name: "Elixir"})
    {:ok, topic} = Board.create_topic(forum.id, ada.id, %{title: "Hello", body: "First"})
    [post] = Board.list_posts(topic.id)

    %{ada: ada, mod: mod, admin: admin, forum: forum, topic: topic, post: post}
  end

  describe "removing posts" do
    test "a moderator can remove any post, with a reason", context do
      %{ada: ada, mod: mod, topic: topic, post: post} = context
      assert {:ok, %{body: nil}} = Board.delete_post(post.id, mod.id, " Spam ")

      assert [%{deleted_by_id: by}] = Board.list_posts(topic.id)
      assert by == mod.id
      assert [entry | _] = Audit.list()
      assert {entry.type, entry.reason} == {:post_deleted, "Spam"}
      assert {entry.actor.username, entry.user.username} == {"mod", ada.username}
      assert {entry.post_id, entry.topic.title} == {post.id, "Hello"}
    end

    test "without a reason nothing happens at all", %{mod: mod, topic: topic, post: post} do
      before = Audit.list()

      for reason <- [nil, "", "  "] do
        assert errors_on(Board.delete_post(post.id, mod.id, reason)) ==
                 %{reason: ["can't be blank"]}
      end

      assert {:ok, %{body: "First", deleted_at: nil}} = Board.fetch_post(post.id)
      assert {:ok, %{post_count: 1}} = Board.fetch_topic(topic.id)
      assert Audit.list() == before
    end

    test "authors who delete their own posts are not in the log", %{ada: ada, post: post} do
      before = Audit.list()
      assert {:ok, _post} = Board.delete_post(post.id, ada.id)
      assert Audit.list() == before
    end
  end

  test "only moderators can write in a locked topic, until it is unlocked", context do
    %{ada: ada, mod: mod, topic: topic} = context
    assert Board.lock_topic(topic.id, ada.id) == {:error, :not_allowed}
    assert {:ok, _topic} = Board.lock_topic(topic.id, mod.id)

    assert Board.create_post(topic.id, ada.id, %{body: "But"}) == {:error, :not_allowed}
    assert {:ok, _post} = Board.create_post(topic.id, mod.id, %{body: "Enough."})

    assert {:ok, _topic} = Board.unlock_topic(topic.id, mod.id)
    assert {:ok, _post} = Board.create_post(topic.id, ada.id, %{body: "Thanks"})
  end

  test "a suspended member cannot write, until they are restored", context do
    %{ada: ada, mod: mod, forum: forum, topic: topic, post: post} = context
    assert %{reason: [_]} = errors_on(Board.suspend_user(mod.id, ada.id, ""))
    assert {:ok, _user} = Board.suspend_user(mod.id, ada.id, "Spam")

    attrs = %{title: "More", body: "Spam"}
    assert Board.create_topic(forum.id, ada.id, attrs) == {:error, :not_allowed}
    assert Board.create_post(topic.id, ada.id, attrs) == {:error, :not_allowed}
    assert Board.edit_post(post.id, ada.id, attrs) == {:error, :not_allowed}

    assert {:ok, _user} = Board.restore_user(mod.id, ada.id)
    assert {:ok, _post} = Board.create_post(topic.id, ada.id, attrs)
  end

  test "someone who loses their role loses its power at once", context do
    %{mod: mod, admin: admin, topic: topic} = context
    assert {:ok, _user} = Board.set_role(admin.id, mod.id, "member")
    # `mod` is an old copy that still says :moderator, but only its id counts.
    assert Board.lock_topic(topic.id, mod.id) == {:error, :not_allowed}
  end

  test "roles are given by admins, and only real ones", %{ada: ada, mod: mod, admin: admin} do
    assert Board.set_role(mod.id, ada.id, :admin) == {:error, :not_allowed}
    assert Board.set_role(admin.id, admin.id, :member) == {:error, :not_allowed}
    assert %{role: ["is invalid"]} = errors_on(Board.set_role(admin.id, ada.id, "emperor"))
    assert {:ok, %{role: :moderator}} = Board.set_role(admin.id, ada.id, "moderator")
    assert [%{type: :role_changed, role: :moderator} | _] = Audit.list()
  end

  test "only an admin can open a forum", %{mod: mod, admin: admin} do
    assert Board.open_forum(mod.id, %{name: "Mine"}) == {:error, :not_allowed}
    assert {:ok, _forum} = Board.open_forum(admin.id, %{name: "News"})
    assert [%{type: :forum_created, forum: %{name: "News"}} | _] = Audit.list()
  end

  test "what happens to a member is announced only to those who watch them", context do
    %{ada: ada, mod: mod} = context
    me = self()

    all =
      spawn_link(fn ->
        Events.subscribe(:board)
        send(me, :ready)
        receive do: ({:event, %{record: %{id: id}}} when id == ada.id -> send(me, :leaked))
      end)

    assert_receive :ready
    Events.subscribe(:board, {:user, ada.id})
    {:ok, _user} = Board.suspend_user(mod.id, ada.id, "Spam")

    assert_receive {:event, %{type: :user_suspended}}
    refute_receive :leaked, 50
    assert Process.alive?(all)
  end

  test "an entry cannot be changed or removed" do
    for change <- [&Repo.delete_all/1, &Repo.update_all(&1, set: [reason: "Nothing"])] do
      assert_raise Postgrex.Error, ~r/the audit log cannot be changed/, fn ->
        # A savepoint keeps the test's own transaction usable after the error.
        Repo.transaction(fn -> change.(Entry) end, mode: :savepoint)
      end
    end
  end
end
```

And `test/elxrbb_web/moderation_test.exs`:

```elixir file=test/elxrbb_web/moderation_test.exs
defmodule ElxrBBWeb.ModerationTest do
  use ElxrBBWeb.ConnCase, async: true

  alias ElxrBB.Board

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    {member, ada} = sign_in(conn, "ada#{n}")
    {moderator, mod} = sign_in(conn, "mod#{n}")
    {admin, boss} = sign_in(conn, "boss#{n}")
    {:ok, _user} = Board.set_role(:system, mod.id, :moderator)
    {:ok, _user} = Board.set_role(:system, boss.id, :admin)
    {:ok, forum} = Board.create_forum(%{name: "Forum #{n}"})
    {:ok, topic} = Board.create_topic(forum.id, ada.id, %{title: "Topic #{n}", body: "By ada"})
    [post] = Board.list_posts(topic.id)

    %{member: member, moderator: moderator, admin: admin, ada: ada, topic: topic, post: post}
  end

  test "a moderator removes a post and says why", context do
    %{conn: conn, moderator: moderator, ada: ada, topic: topic, post: post} = context
    visitor = open(conn, "/topics/#{topic.id}")
    page = open(moderator, "/topics/#{topic.id}")
    refute has_element?(page, "#post-#{post.id} button", "Edit")

    page |> element("#post-#{post.id} button", "Remove") |> render_click()
    assert has_element?(page, "#write label", "Why do you remove the post by #{ada.username}?")
    assert page |> form("#write", post: %{body: " "}) |> render_submit() =~ "can&#39;t be blank"
    page |> form("#write", post: %{body: "Rude"}) |> render_submit()

    assert has_element?(visitor, "#post-#{post.id}", "A moderator removed this post.")
    refute render(visitor) =~ "Rude"

    log = open(moderator, "/audit")
    assert has_element?(log, "li", "removed a post by #{ada.username} in “#{topic.title}”")
    assert has_element?(log, "li", "Reason: Rude")
  end

  test "a moderator who cleans up is not stopped by the limit", context do
    %{moderator: moderator, topic: topic} = context
    page = open(moderator, "/topics/#{topic.id}")
    for n <- 1..21, do: page |> form("#write", post: %{body: "Post #{n}"}) |> render_submit()

    refute has_element?(page, "[role=alert]")
    assert has_element?(page, "article", "Post 21")
  end

  test "locking a topic takes the form away from members", context do
    %{member: member, moderator: moderator, topic: topic} = context
    [reader, page] = for conn <- [member, moderator], do: open(conn, "/topics/#{topic.id}")
    assert has_element?(reader, "#write")
    refute has_element?(reader, "button", "Lock this topic")

    page |> element("button", "Lock this topic") |> render_click()
    assert has_element?(reader, "#locked", "This topic is locked.")
    refute has_element?(reader, "#write")
    assert has_element?(page, "#write")

    page |> element("button", "Unlock this topic") |> render_click()
    assert has_element?(reader, "#write")
  end

  test "a moderator suspends a member on their page", context do
    %{member: member, moderator: moderator, ada: ada, topic: topic} = context
    writing = open(member, "/topics/#{topic.id}")
    page = open(moderator, "/users/#{ada.id}")
    refute has_element?(page, "#role-form")

    page |> form("#suspend-form", suspend: %{reason: "Spam"}) |> render_submit()
    assert has_element?(page, "#suspended")

    # The member's page was open before, and still has the form.
    html = writing |> form("#write", post: %{body: "More spam"}) |> render_submit()
    assert html =~ "You cannot do that."
    assert member |> open("/topics/#{topic.id}") |> render() =~ "You are suspended"

    page |> element("button", "Let them write again") |> render_click()
    refute has_element?(page, "#suspended")
  end

  test "an admin gives out roles and opens forums", %{admin: admin, ada: ada} do
    page = open(admin, "/users/#{ada.id}")
    page |> form("#role-form", role: "moderator") |> render_submit()
    assert has_element?(page, "#role", "Moderator")

    front = open(admin, "/")
    name = "News #{System.unique_integer([:positive])}"
    form = form(front, "#forum-form", forum: %{name: name})
    assert {:ok, _page, html} = form |> render_submit() |> follow_redirect(admin)
    assert html =~ name
  end

  test "members have none of this, even if they send the events", context do
    %{conn: conn, member: member, ada: ada, topic: topic} = context
    {:ok, bob} = Board.create_user(%{username: "bob#{System.unique_integer([:positive])}"})

    for visitor <- [conn, member], do: assert_error_sent(404, fn -> get(visitor, "/audit") end)

    page = open(member, "/users/#{bob.id}")
    refute has_element?(page, "main button")
    render_click(page, "suspend", %{"suspend" => %{"reason" => "x"}})
    render_click(page, "set_role", %{"role" => "admin"})
    page |> render_click("restore", %{}) |> Kernel.=~("You cannot do that.") |> assert()

    member |> open("/topics/#{topic.id}") |> render_click("lock", %{})
    member |> open("/") |> render_click("open", %{"forum" => %{"name" => "Mine"}})

    assert Board.fetch_user(bob.id) == {:ok, bob}
    assert {:ok, %{locked_at: nil}} = Board.fetch_topic(topic.id)
    refute Enum.any?(Board.list_forums(), &(&1.name == "Mine"))
    assert {:ok, %{role: :member}} = Board.fetch_user(ada.id)
  end

  defp open(conn, path) do
    {:ok, page, _html} = live(conn, path)
    page
  end
end
```

The message for a change that isn't allowed has new words. Edit
`test/elxrbb_web/writing_test.exs`:

```diff file=test/elxrbb_web/writing_test.exs
@@ -84,9 +84,11 @@
     refute has_element?(page, "#post-#{post.id} button", "Delete")
 
     # The buttons are missing, but anyone can send the messages behind them.
-    assert render_click(page, "delete", %{"id" => "#{post.id}"}) =~ "You cannot delete that post."
+    assert render_click(page, "delete", %{"id" => "#{post.id}"}) =~ "You cannot do that."
     render_click(page, "edit", %{"id" => "#{post.id}"})
-    assert render_submit(page, "save", %{"post" => %{"body" => "Hacked"}}) =~ "You cannot change"
+
+    assert render_submit(page, "save", %{"post" => %{"body" => "Hacked"}}) =~
+             "You cannot do that."
 
     assert {:ok, %{body: "By bob"}} = Board.fetch_post(post.id)
   end
```

```console run
$ mix check
Result: 134 passed (3 doctests, 131 tests)
```

## What is missing

The forum works, but it has only seen a few posts. Every page still loads everything: a
topic with 10,000 replies would load all of them, for each visitor, after each new
reply. And nobody can find an old discussion. Lesson 16 is about a forum that has grown.

## What to take away

- Put the rules in one pure function, and let the board and the pages ask it.
- Forbid whatever no rule allows.
- Read the user again when it counts. A page holds an old copy.
- If two things must be true together, save them in one transaction. The audit log is
  one of them.
- Test who may **not** do something as carefully as who may.

## Exercises

1. Let moderators bring back a post that was removed. What has to change on the topic,
   and what should the log say?
2. Suspend someone for a week instead of forever. Do you need a job that ends it, or can
   the policy answer by itself?
3. A suspended member keeps the form on a page that is already open, and only finds out
   when they send it. Use the `{:user, id}` channel to tell them at once.

---

Next: [Lesson 16, "Pagination and search"](16-pagination-and-search.md).
