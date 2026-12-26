# Lesson 10: PostgreSQL behind

Stop the forum and it forgets everything. In this lesson you put a database behind
it, so that posts survive a restart, and two servers can run the same forum.

This lesson also removes something. The server from lesson 3 and the store from lesson 4
exist to keep the board safe while many people change it. PostgreSQL does that too, and
it writes to disk. Knowing when you do **not** need a process is part of knowing OTP.

You'll replace the server and the store in one go, so the forum won't run again until
you reach `mix setup`, under "Try it". Don't worry if things look broken along the way.

Start in the project from [lesson 9](09-phoenix-in-front.md).

## Get PostgreSQL

If PostgreSQL already runs on your computer, use that. Otherwise the shortest way is
[Docker](https://docs.docker.com/get-started/get-docker/):

```console
$ docker run --name elxrbb-db -d -p 127.0.0.1:5432:5432 -e POSTGRES_PASSWORD=postgres postgres:18
```

After you restart your computer, `docker start elxrbb-db` brings it back with its
data. Without Docker, the [download page](https://www.postgresql.org/download/) has
an installer for each system.

The settings below expect a user `postgres` with the password `postgres`. An existing
installation may differ. Homebrew, for example, makes a user with your own name and
no password. Change `username` and `password` in the settings to fit.

## Connect to it

**Ecto** is Elixir's library for working with databases. Edit `mix.exs`:

```diff file=mix.exs
@@ -34,6 +34,8 @@
 
   defp aliases do
     [
+      setup: ["deps.get", "ecto.create", "ecto.migrate", "run priv/repo/seeds.exs"],
+      test: ["ecto.create --quiet", "ecto.migrate --quiet", "test"],
       check: [
         "format --check-formatted",
         "compile --warnings-as-errors",
@@ -48,6 +50,8 @@
       {:phoenix, "~> 1.8"},
       {:phoenix_live_view, "~> 1.2"},
       {:bandit, "~> 1.5"},
+      {:ecto_sql, "~> 3.13"},
+      {:postgrex, "~> 0.20"},
       {:lazy_html, "~> 0.1", only: :test}
     ]
   end
```

`ecto_sql` is Ecto for SQL databases, and `postgrex` speaks PostgreSQL's own protocol.
`mix setup` will prepare everything for someone who has just cloned the project, and
`mix test` now creates and updates its database first.

```console run
$ mix deps.get
```

Create `lib/elxrbb/repo.ex`:

```elixir file=lib/elxrbb/repo.ex
defmodule ElxrBB.Repo do
  use Ecto.Repo, otp_app: :elxrbb, adapter: Ecto.Adapters.Postgres
end
```

The **repo**, short for repository, is the way to the database. It's a supervisor with a
**connection pool** below it: ten processes by default, each holding one open
connection. A query borrows a connection and gives it back.

Tell Ecto's Mix tasks about the repo, in `config/config.exs`:

```diff file=config/config.exs
@@ -1,5 +1,7 @@
 import Config
 
+config :elxrbb, ecto_repos: [ElxrBB.Repo]
+
 config :elxrbb, ElxrBBWeb.Endpoint,
   adapter: Bandit.PhoenixAdapter,
   url: [host: "localhost"],
```

Each environment has its own database. Edit `config/dev.exs`:

```diff file=config/dev.exs
@@ -1,5 +1,12 @@
 import Config
 
+# These match the PostgreSQL that lesson 10 starts. Change them if yours is different.
+config :elxrbb, ElxrBB.Repo,
+  hostname: "localhost",
+  username: "postgres",
+  password: "postgres",
+  database: "elxrbb_dev"
+
 # Only this computer can reach the server, so the secret does not need to be one.
 config :elxrbb, ElxrBBWeb.Endpoint,
   http: [ip: {127, 0, 0, 1}, port: String.to_integer(System.get_env("PORT", "4000"))],
```

And `config/test.exs`:

```diff file=config/test.exs
@@ -1,5 +1,16 @@
 import Config
 
+# The sandbox undoes everything that a test wrote.
+config :elxrbb, ElxrBB.Repo,
+  hostname: "localhost",
+  username: "postgres",
+  password: "postgres",
+  database: "elxrbb_test",
+  pool: Ecto.Adapters.SQL.Sandbox
+
+# The application's own counter must not save while no test lets it use the database.
+config :elxrbb, ElxrBB.Board.Views, interval: :timer.hours(1)
+
 # The tests call the endpoint directly, without opening a port.
 config :elxrbb, ElxrBBWeb.Endpoint,
   server: false,
```

The section on testing explains the sandbox. Last, `.formatter.exs` learns Ecto's
style, and formats the new `priv` folder too:

```diff file=.formatter.exs
@@ -1,6 +1,6 @@
 # Used by "mix format"
 [
-  import_deps: [:phoenix],
+  import_deps: [:ecto, :ecto_sql, :phoenix],
   plugins: [Phoenix.LiveView.HTMLFormatter],
-  inputs: ["{mix,.formatter}.exs", "{config,lib,test}/**/*.{ex,exs}"]
+  inputs: ["{mix,.formatter}.exs", "{config,lib,priv,test}/**/*.{ex,exs}"]
 ]
```

## Describe the tables

A **migration** is a change to the shape of the database, kept as a file. Everyone who
runs the project applies the same files in the same order, and the database remembers
which ones it has had. The number at the start of the name is a date and time, and it
sets that order.

Create `priv/repo/migrations/20260101000000_create_board.exs`:

```elixir file=priv/repo/migrations/20260101000000_create_board.exs
defmodule ElxrBB.Repo.Migrations.CreateBoard do
  use Ecto.Migration

  def change do
    create table(:users) do
      add :username, :text, null: false
      add :bio, :text
      add :role, :text, null: false, default: "member"
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    # Names that differ only by case are the same name.
    create unique_index(:users, ["lower(username)"], name: :users_username_index)

    create table(:forums) do
      add :name, :text, null: false
      add :slug, :text, null: false
      add :description, :text
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:forums, [:slug])

    create table(:topics) do
      add :forum_id, references(:forums), null: false
      add :user_id, references(:users), null: false
      add :title, :text, null: false
      add :slug, :text, null: false
      add :last_post_id, :bigint
      add :post_count, :integer, null: false, default: 0
      add :view_count, :bigint, null: false, default: 0
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    # A forum page asks for one forum's topics, the most recently posted in first.
    create index(:topics, [:forum_id, :last_post_id])

    create table(:posts) do
      add :topic_id, references(:topics), null: false
      add :user_id, references(:users), null: false
      add :parent_id, :bigint
      add :body, :text, null: false
      add :edited_at, :utc_datetime_usec
      add :deleted_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:posts, [:topic_id, :id])

    # The parent has to be a post in the same topic, so the key is the pair.
    alter table(:posts) do
      modify :parent_id, references(:posts, with: [topic_id: :topic_id])
    end
  end
end
```

Every table also gets an `id` that counts up, without asking.

The rules in here are **constraints**. PostgreSQL enforces them whatever the
application does:

- `null: false` means that the value must be there.
- `references(:forums)` is a **foreign key**: a topic's forum must exist.
- A `unique_index` allows each value once. The one on `lower(username)` makes "Ada" and
  "ada" the same name, as before.
- The last one covers two columns. A reply's parent must be a post that exists **and**
  is in the same topic.

An **index** also makes searches fast. PostgreSQL can find the topics of one forum in
order, without reading the topics of all the others.

Once other people have run a migration, don't edit it, because their database won't run
it again. Write a new one.

## Records that know their table

In lesson 2 you wrote structs and checked their values by hand. Ecto has a tool for each
half. A **schema** is a struct that knows which table it belongs to. A **changeset**
holds a change that somebody asked for, together with everything that's wrong with it.

Replace `lib/elxrbb/board/user.ex`:

```elixir file=lib/elxrbb/board/user.ex
defmodule ElxrBB.Board.User do
  @moduledoc """
  A board member.

  This is the public identity: the name beside a post. Passwords and sessions
  belong to a different part of the system and never appear here.
  """

  use Ecto.Schema

  import Ecto.Changeset
  import ElxrBB.Board.Validation

  @type t :: %__MODULE__{}

  schema "users" do
    field :username, :string
    field :bio, :string
    field :role, Ecto.Enum, values: [:member, :moderator, :admin], default: :member
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  @doc """
  Checks `attrs` for a new user.

  `:role` is ignored if it is passed, so a sign-up form cannot create an admin.
  """
  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(user, attrs) do
    user
    |> cast(attrs, [:username, :bio])
    |> clean_text([:username, :bio])
    |> validate_required([:username])
    |> validate_length(:username, min: 3, max: 32)
    |> validate_format(:username, ~r/\A[A-Za-z0-9_-]+\z/,
      message: "may only contain letters, digits, _ and -"
    )
    |> validate_length(:bio, max: 500)
    |> unique_constraint(:username)
  end
end
```

Read `changeset` as a pipeline of checks:

- `cast` picks the fields that a caller may set, and converts their values. `:role`
  isn't on the list, so passing it does nothing. The keys may be strings, which is how a
  form sends them.
- `clean_text` is yours, and comes next.
- The `validate_` functions each add an error, or don't. All of them run, so a person
  hears about every problem at once.
- `unique_constraint` checks nothing by itself. It says what to do if PostgreSQL refuses
  the name: turn that into an ordinary error for `:username`.

Replace `lib/elxrbb/board/validation.ex`, which has much less to do now:

```elixir file=lib/elxrbb/board/validation.ex
defmodule ElxrBB.Board.Validation do
  @moduledoc """
  The checks that the board's records share.
  """

  import Ecto.Changeset

  alias ElxrBB.Board.Slug

  @doc """
  Trims the text in `fields`, and checks that PostgreSQL can store it.

  A browser can send bytes that are not valid text, and the character with the
  number zero, which PostgreSQL does not accept.
  """
  @spec clean_text(Ecto.Changeset.t(), [atom()]) :: Ecto.Changeset.t()
  def clean_text(changeset, fields) do
    Enum.reduce(fields, changeset, fn field, changeset ->
      changeset
      |> validate_change(field, fn _field, value ->
        if String.valid?(value) and not String.contains?(value, <<0>>),
          do: [],
          else: [{field, "must be text"}]
      end)
      |> update_change(field, &trim/1)
    end)
  end

  @doc "Sets `:slug` from the text in `field`, if everything is valid so far."
  @spec put_slug(Ecto.Changeset.t(), atom()) :: Ecto.Changeset.t()
  def put_slug(%{valid?: true} = changeset, field) do
    put_change(changeset, :slug, changeset |> get_field(field) |> Slug.slugify())
  end

  def put_slug(changeset, _field), do: changeset

  defp trim(nil), do: nil
  defp trim(value), do: String.trim(value)
end
```

Forums and topics follow the same pattern. Replace `lib/elxrbb/board/forum.ex`:

```elixir file=lib/elxrbb/board/forum.ex
defmodule ElxrBB.Board.Forum do
  @moduledoc """
  A named place for topics.
  """

  use Ecto.Schema

  import Ecto.Changeset
  import ElxrBB.Board.Validation

  @type t :: %__MODULE__{}

  schema "forums" do
    field :name, :string
    field :slug, :string
    field :description, :string
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  @doc "Checks `attrs` for a new forum, and derives the slug from the name."
  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(forum, attrs) do
    forum
    |> cast(attrs, [:name, :description])
    |> clean_text([:name, :description])
    |> validate_required([:name])
    |> validate_length(:name, max: 120)
    |> validate_length(:description, max: 1_000)
    |> put_slug(:name)
    |> unique_constraint(:name, name: :forums_slug_index)
  end
end
```

Replace `lib/elxrbb/board/topic.ex`:

```elixir file=lib/elxrbb/board/topic.ex
defmodule ElxrBB.Board.Topic do
  @moduledoc """
  A thread of posts inside a forum.

  `:last_post_id` is kept on the topic so a forum page can put busy topics first
  without looking at every post. `:post_count` is the number of posts that are not
  deleted. `ElxrBB.Board` updates both together with the posts, so they are always
  right. `:view_count` arrives in batches and may be a few seconds behind.
  """

  use Ecto.Schema

  import Ecto.Changeset
  import ElxrBB.Board.Validation

  @type t :: %__MODULE__{}

  schema "topics" do
    belongs_to :forum, ElxrBB.Board.Forum
    belongs_to :user, ElxrBB.Board.User
    field :title, :string
    field :slug, :string
    field :last_post_id, :integer
    field :post_count, :integer, default: 0
    field :view_count, :integer, default: 0
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  @doc "Checks `attrs` for a new topic, and derives the slug from the title."
  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(topic, attrs) do
    topic
    |> cast(attrs, [:title])
    |> clean_text([:title])
    |> validate_required([:title])
    |> validate_length(:title, min: 3, max: 200)
    |> put_slug(:title)
  end
end
```

`belongs_to :user` adds the field `user_id`, and also a field `user` that can hold the
user's whole record. It's empty until you ask for it.

If you've used an object-relational mapper (ORM), two things are missing here on
purpose. A record has no `save()`, because it's only data and all changes go through the
repo. And reading `topic.user` never runs a query behind your back: either you loaded
the user, or it isn't there.

Replace `lib/elxrbb/board/post.ex`:

```elixir file=lib/elxrbb/board/post.ex
defmodule ElxrBB.Board.Post do
  @moduledoc """
  One message in a topic.

  `:parent_id` is the post that this one answers, or `nil` if it answers the topic.
  A deleted post stays on the board with `:deleted_at` set, so that the replies to
  it still have a place.
  """

  use Ecto.Schema

  import Ecto.Changeset
  import ElxrBB.Board.Validation

  @type t :: %__MODULE__{}

  schema "posts" do
    belongs_to :topic, ElxrBB.Board.Topic
    belongs_to :user, ElxrBB.Board.User
    belongs_to :parent, __MODULE__
    field :body, :string
    field :edited_at, :utc_datetime_usec
    field :deleted_at, :utc_datetime_usec
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  @doc "Checks `attrs` for a new post."
  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(post, attrs) do
    post
    |> cast(attrs, [:parent_id])
    |> put_body(attrs)
    |> foreign_key_constraint(:parent_id, message: "is not a post in this topic")
  end

  @doc "Checks `attrs` for a change to the body. Nothing else can be edited."
  @spec edit(t(), map()) :: Ecto.Changeset.t()
  def edit(post, attrs) do
    post |> put_body(attrs) |> put_change(:edited_at, DateTime.utc_now())
  end

  @doc "Marks the post as deleted. The text is kept, for moderators."
  @spec delete(t()) :: Ecto.Changeset.t()
  def delete(post), do: change(post, deleted_at: DateTime.utc_now())

  @doc "Returns the post as readers may see it: a deleted one has no text."
  @spec redact(t()) :: t()
  def redact(%__MODULE__{deleted_at: nil} = post), do: post
  def redact(post), do: %{post | body: nil}

  defp put_body(post, attrs) do
    post
    |> cast(attrs, [:body])
    |> clean_text([:body])
    |> validate_required([:body])
    |> validate_length(:body, max: 20_000)
  end
end
```

A post has a different changeset for each thing that can happen to it. An edit goes
through `edit`, which only knows about the body, so an edit can never move a post to
another topic.

## The board

`ElxrBB.Board` was a set of pure functions that took a board and returned a new one.
There's no board in memory to pass around any more. Replace `lib/elxrbb/board.ex`:

```elixir file=lib/elxrbb/board.ex
defmodule ElxrBB.Board do
  @moduledoc """
  The bulletin board: every change that can be made to it, and every way to read it.

  A change runs in a database transaction. When it has been saved, `ElxrBB.Events`
  announces it.
  """

  import Ecto.Query

  alias Ecto.Changeset
  alias ElxrBB.Board.{Event, Forum, Post, Topic, User}
  alias ElxrBB.{Events, Repo}

  @type id :: pos_integer()
  @type kind :: :user | :forum | :topic | :post
  @type board_record :: User.t() | Forum.t() | Topic.t() | Post.t()
  @type not_found :: {:error, {:not_found, kind()}}
  @type not_allowed :: {:error, :not_allowed}
  @type invalid :: {:error, Changeset.t()}

  ## Changing

  @doc "Adds a user. Usernames that differ only by case count as the same name."
  @spec create_user(map()) :: {:ok, User.t()} | invalid()
  def create_user(attrs) do
    with {:ok, user} <- %User{} |> User.changeset(attrs) |> Repo.insert() do
      announce(:user_joined, user, user)
    end
  end

  @doc "Adds a forum. Names that produce the same slug count as the same name."
  @spec create_forum(map()) :: {:ok, Forum.t()} | invalid()
  def create_forum(attrs) do
    with {:ok, forum} <- %Forum{} |> Forum.changeset(attrs) |> Repo.insert() do
      announce(:forum_created, nil, forum)
    end
  end

  @doc """
  Starts a topic. `attrs` holds the `:title` and the `:body` of the opening post.

  A topic without a post never exists: both are saved, or neither is.
  """
  @spec create_topic(id(), id(), map()) :: {:ok, Topic.t()} | invalid() | not_found()
  def create_topic(forum_id, user_id, attrs) do
    with {:ok, _forum} <- fetch_forum(forum_id),
         {:ok, user} <- fetch_user(user_id),
         {:ok, topic} <- Repo.transact(fn -> insert_topic(forum_id, user, attrs) end) do
      announce(:topic_started, user, topic)
    end
  end

  defp insert_topic(forum_id, user, attrs) do
    topic = %Topic{forum_id: forum_id, user_id: user.id}

    with {:ok, topic} <- topic |> Topic.changeset(attrs) |> Repo.insert(),
         {:ok, post} <- insert_post(topic, user, attrs) do
      {:ok, %{topic | user: user, last_post_id: post.id, post_count: 1}}
    end
  end

  @doc """
  Replies to a topic.

  To answer another post, pass its id as `:parent_id`. It has to be in the same
  topic and not deleted.
  """
  @spec create_post(id(), id(), map()) :: {:ok, Post.t()} | invalid() | not_found()
  def create_post(topic_id, user_id, attrs) do
    with {:ok, topic} <- fetch_topic(topic_id),
         {:ok, user} <- fetch_user(user_id),
         {:ok, post} <- Repo.transact(fn -> insert_post(topic, user, attrs) end) do
      announce(:reply_posted, user, post)
    end
  end

  # The post and the numbers on its topic change together, or not at all. Two replies
  # may finish in either order, so the topic keeps the higher id.
  defp insert_post(topic, user, attrs) do
    changeset =
      %Post{topic_id: topic.id, user_id: user.id}
      |> Post.changeset(attrs)
      |> validate_parent(topic.id)

    with {:ok, post} <- Repo.insert(changeset) do
      Repo.update_all(
        from(t in Topic,
          where: t.id == ^topic.id,
          update: [
            inc: [post_count: 1],
            set: [last_post_id: fragment("GREATEST(?, ?)", t.last_post_id, ^post.id)]
          ]
        ),
        []
      )

      {:ok, %{post | topic: topic, user: user}}
    end
  end

  defp validate_parent(changeset, topic_id) do
    Changeset.validate_change(changeset, :parent_id, fn :parent_id, id ->
      live = from p in Post, where: p.topic_id == ^topic_id and is_nil(p.deleted_at)

      if Repo.get(live, id), do: [], else: [parent_id: "is not a post in this topic"]
    end)
  end

  @doc "Changes the text of a post. Only its author may do this."
  @spec edit_post(id(), id(), map()) ::
          {:ok, Post.t()} | invalid() | not_found() | not_allowed()
  def edit_post(post_id, user_id, attrs) do
    result =
      Repo.transact(fn ->
        with {:ok, post} <- lock_own_post(post_id, user_id) do
          post |> Post.edit(attrs) |> Repo.update()
        end
      end)

    with {:ok, post} <- result, do: announce(:post_edited, post.user, post)
  end

  @doc "Deletes a post, leaving its place in the topic. Only its author may do this."
  @spec delete_post(id(), id()) :: {:ok, Post.t()} | not_found() | not_allowed()
  def delete_post(post_id, user_id) do
    result =
      Repo.transact(fn ->
        with {:ok, post} <- lock_own_post(post_id, user_id),
             {:ok, post} <- post |> Post.delete() |> Repo.update() do
          Repo.update_all(from(t in Topic, where: t.id == ^post.topic_id), inc: [post_count: -1])
          {:ok, Post.redact(post)}
        end
      end)

    with {:ok, post} <- result, do: announce(:post_deleted, post.user, post)
  end

  # Nobody else can change the post until this transaction ends. Without the lock,
  # two requests to delete it could both succeed and count it twice.
  defp lock_own_post(post_id, user_id) do
    query = from p in Post, where: p.id == ^post_id and is_nil(p.deleted_at), lock: "FOR UPDATE"

    case Repo.one(query) do
      %Post{user_id: ^user_id} = post -> {:ok, Repo.preload(post, [:user, :topic])}
      %Post{} -> {:error, :not_allowed}
      nil -> {:error, {:not_found, :post}}
    end
  end

  @doc """
  Adds views to topics. `counts` maps the id of each topic to a number.

  Topics that do not exist are skipped. This is not an event: nobody did anything
  that another part of the forum should react to.
  """
  @spec add_views(%{id() => pos_integer()}) :: :ok
  def add_views(counts) do
    rows = for {id, views} <- counts, do: %{id: id, views: views}

    Repo.update_all(
      from(t in Topic,
        join: v in values(rows, %{id: :integer, views: :integer}),
        on: v.id == t.id,
        update: [inc: [view_count: v.views]]
      ),
      []
    )

    :ok
  end

  ## Reading

  @spec fetch_user(id()) :: {:ok, User.t()} | not_found()
  def fetch_user(id), do: fetch(User, :user, id)

  @spec fetch_forum(id()) :: {:ok, Forum.t()} | not_found()
  def fetch_forum(id), do: fetch(Forum, :forum, id)

  @spec fetch_topic(id()) :: {:ok, Topic.t()} | not_found()
  def fetch_topic(id), do: fetch(Topic, :topic, id)

  @doc "Finds a post. A deleted one is found, but has no text."
  @spec fetch_post(id()) :: {:ok, Post.t()} | not_found()
  def fetch_post(id) do
    with {:ok, post} <- fetch(Post, :post, id), do: {:ok, Post.redact(post)}
  end

  defp fetch(schema, kind, id) do
    case Repo.get(schema, id) do
      nil -> {:error, {:not_found, kind}}
      record -> {:ok, record}
    end
  end

  @doc "Lists forums, oldest first."
  @spec list_forums() :: [Forum.t()]
  def list_forums, do: Repo.all(from f in Forum, order_by: f.id)

  @doc "Lists a forum's topics with their authors, the most recently posted in first."
  @spec list_topics(id()) :: [Topic.t()]
  def list_topics(forum_id) do
    Repo.all(
      from t in Topic,
        where: t.forum_id == ^forum_id,
        order_by: [desc: t.last_post_id],
        preload: :user
    )
  end

  @doc "Lists a topic's posts with their authors, oldest first. Deleted ones have no text."
  @spec list_posts(id()) :: [Post.t()]
  def list_posts(topic_id) do
    from(p in Post, where: p.topic_id == ^topic_id, order_by: p.id, preload: :user)
    |> Repo.all()
    |> Enum.map(&Post.redact/1)
  end

  ## Announcing

  # Call this after the transaction, never inside it. Until the change is committed,
  # nobody else can see it.
  defp announce(type, actor, record) do
    {forum_id, topic_id} = location(record)

    Events.publish(:board, %Event{
      type: type,
      record: record,
      at: DateTime.utc_now(),
      actor_id: actor && actor.id,
      actor: actor,
      forum_id: forum_id,
      topic_id: topic_id
    })

    {:ok, record}
  end

  defp location(%User{}), do: {nil, nil}
  defp location(%Forum{id: id}), do: {id, nil}
  defp location(%Topic{id: id, forum_id: forum_id}), do: {forum_id, id}
  defp location(%Post{topic: topic}), do: location(topic)
end
```

The functions have the names that you know from the server, without the first argument
that said which board. The ideas behind them are mostly new.

**A query is built in Elixir.** `from p in Post, where: p.topic_id == ^id` reads much
like SQL: `p` stands for each row in the table of `Post`. It only describes the query.
Nothing runs until you pass it to the repo, so you can build one up in steps.

**A transaction** is a group of changes that all happen, or none do. A new topic is a
row in `topics`, a row in `posts` and a change to the topic's numbers. If the body is
empty, `insert_topic` returns an error, `Repo.transact` undoes the topic that was
already inserted, and nobody ever sees a topic without a post.

**Let the database decide.** You might want to look first whether a username is taken,
and insert it if not. That's a race condition: two people can both look, both find it
free, and both insert. The unique index settles it, because PostgreSQL allows only one.
In lesson 3 the server prevented this by handling one request at a time, for the whole
forum. A database makes two requests wait for each other only if they touch the same
rows.

**A lock** is for when you must read first. `delete_post` has to know who wrote the
post. `lock: "FOR UPDATE"` makes any other request that wants to lock or change this
post wait until the transaction ends, and by then it can see that the post is already
deleted.

You don't need to read numbers at all. `inc: [post_count: 1]` tells PostgreSQL to add
one to whatever is there. Lesson 8 warned about reading a number, adding one and writing
it back, and that's just as wrong here.

**Ask once.** A forum page shows the author of every topic. If the page fetched each
author by itself, 50 topics would take 51 queries. This is common enough to have a name,
the **N+1 problem**. `preload: :user` fetches all the authors in one more query, so it's
two however long the list is.

**Values travel separately.** In a query, `^` puts in a value from outside. It's always
sent apart from the SQL, so nothing that a visitor types can become part of the command.
That's what rules out **SQL injection**.

## Say goodbye to two processes

Nothing calls the server and the store now. Delete them, and the test that belongs to
them:

```console run
$ rm lib/elxrbb/board/server.ex
$ rm lib/elxrbb/board/store.ex
$ rm test/elxrbb/board/server_test.exs
```

They weren't a mistake. Compare what each side gives you:

| | Server and ETS | PostgreSQL |
| --- | --- | --- |
| Changes that conflict | One change at a time for the whole board | Wait only for the same rows |
| After a crash of the server | Data is still in the store | Data is on disk |
| After a restart of the application | Everything is gone | Everything is there |
| A second node | Has its own, different board | Shares the same data |
| Reading | A few microseconds, from memory | Around a millisecond, over a connection |

A process is right for things that live and end with the system: who is online, who
wants to hear about an event, views that wait to be counted. Those stay as they are. A
forum's posts should outlive every process.

Replace `lib/elxrbb/board/supervisor.ex`, which has two children fewer:

```elixir file=lib/elxrbb/board/supervisor.ex
defmodule ElxrBB.Board.Supervisor do
  @moduledoc """
  Looks after the processes that listen, watch and count.
  """

  use Supervisor

  @spec start_link(atom()) :: Supervisor.on_start()
  def start_link(board) do
    Supervisor.start_link(__MODULE__, board, name: __MODULE__)
  end

  @impl true
  def init(board) do
    views = Application.get_env(:elxrbb, ElxrBB.Board.Views, [])

    # Recent subscribes to Events, so it restarts if Events does.
    children = [
      ElxrBB.Events,
      ElxrBB.Presence,
      {ElxrBB.Board.Recent, board: board, name: ElxrBB.Board.Recent},
      {ElxrBB.Board.Views, [name: ElxrBB.Board.Views] ++ views}
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end
end
```

The repo comes first in `lib/elxrbb/application.ex`, because the others use it. A
supervisor stops its children in the opposite order, so `Views` can still save its
last counts when the application stops:

```diff file=lib/elxrbb/application.ex
@@ -8,13 +8,14 @@
   @impl true
   def start(_type, _args) do
     children = [
+      ElxrBB.Repo,
       {ElxrBB.Board.Supervisor, :board},
       {Phoenix.PubSub, name: ElxrBB.PubSub},
       ElxrBBWeb.Endpoint
     ]
 
-    # The board and the web server restart separately. A crash of the board must not
-    # close the pages that people have open.
+    # Each part restarts separately. A crash in one of them must not close the pages
+    # that people have open.
     Supervisor.start_link(children, strategy: :one_for_one, name: ElxrBB.Supervisor)
   end
 end
```

`Views` now gives its totals to the new board. Edit `lib/elxrbb/board/views.ex`:

```diff file=lib/elxrbb/board/views.ex
@@ -8,15 +8,13 @@
 
   use GenServer
 
-  alias ElxrBB.Board.Server
+  alias ElxrBB.Board
 
   @interval 10_000
 
   @doc """
-  Starts counting for the board named by `:board`.
-
-  `:name` names both the process and its table. `:interval` is the time between
-  saves, in milliseconds.
+  Starts counting. `:name` names both the process and its table. `:interval` is the
+  time between saves, in milliseconds.
   """
   @spec start_link(keyword()) :: GenServer.on_start()
   def start_link(opts) do
@@ -51,7 +49,6 @@
 
     state = %{
       table: name,
-      board: Keyword.fetch!(opts, :board),
       interval: Keyword.get(opts, :interval, @interval)
     }
 
@@ -86,6 +83,6 @@
           into: %{},
           do: {topic_id, count}
 
-    if counts != %{}, do: Server.add_views(state.board, counts), else: :ok
+    if counts != %{}, do: Board.add_views(counts), else: :ok
   end
 end
```

Before this lesson, saving in batches kept the server from being busy. Now it saves
trips to the database: a thousand views of a topic are one row changed, once.

## Events carry what readers need

A page used to look up the name of whoever did something. That cost almost nothing from
ETS, but now each one would be a query. The board already has the user in its hands when
it announces an event, so let the event carry it. Edit `lib/elxrbb/board/event.ex`:

```diff file=lib/elxrbb/board/event.ex
@@ -3,14 +3,14 @@
   Something that happened on a board.
 
   The type is a fact in the past tense. `:record` is what it happened to, as a
-  reader may see it, and `:actor_id` is the user who did it. `:forum_id` and
+  reader may see it, and `:actor` is the user who did it. `:forum_id` and
   `:topic_id` say where it happened, if it happened in one.
   """
 
   alias ElxrBB.Board
 
   @enforce_keys [:type, :record, :at]
-  defstruct [:type, :record, :at, :actor_id, :forum_id, :topic_id]
+  defstruct [:type, :record, :at, :actor, :actor_id, :forum_id, :topic_id]
 
   @type type ::
           :user_joined
@@ -24,6 +24,7 @@
           type: type(),
           record: Board.board_record(),
           at: DateTime.t(),
+          actor: Board.User.t() | nil,
           actor_id: Board.id() | nil,
           forum_id: Board.id() | nil,
           topic_id: Board.id() | nil
```

The record comes with its topic too, so `describe` needs no queries. Edit
`lib/elxrbb_web/components/components.ex`:

```diff file=lib/elxrbb_web/components/components.ex
@@ -3,7 +3,7 @@
 
   use ElxrBBWeb, :html
 
-  alias ElxrBB.Board.{Event, Server}
+  alias ElxrBB.Board.Event
 
   @doc "Shows a time, in a form that both people and programs can read."
   attr :at, DateTime, required: true
@@ -25,7 +25,7 @@
           <p :if={post.deleted_at} class="deleted">This post was deleted.</p>
           <div :if={!post.deleted_at}>
             <p class="meta">
-              <strong>{username(post.user_id)}</strong>
+              <strong>{post.user.username}</strong>
               <.time at={post.inserted_at} />
               <span :if={post.edited_at}>(edited)</span>
             </p>
@@ -41,15 +41,15 @@
   @doc "Says in words what happened."
   @spec describe(Event.t()) :: String.t()
   def describe(%Event{} = event) do
-    who = username(event.actor_id)
+    who = event.actor && event.actor.username
 
     case event.type do
       :user_joined -> "#{who} joined"
       :forum_created -> "The forum “#{event.record.name}” opened"
       :topic_started -> "#{who} started “#{event.record.title}”"
-      :reply_posted -> "#{who} replied in “#{title(event.topic_id)}”"
-      :post_edited -> "#{who} edited a post in “#{title(event.topic_id)}”"
-      :post_deleted -> "#{who} deleted a post in “#{title(event.topic_id)}”"
+      :reply_posted -> "#{who} replied in “#{event.record.topic.title}”"
+      :post_edited -> "#{who} edited a post in “#{event.record.topic.title}”"
+      :post_deleted -> "#{who} deleted a post in “#{event.record.topic.title}”"
     end
   end
 
@@ -57,20 +57,4 @@
   @spec count(non_neg_integer(), String.t()) :: String.t()
   def count(1, noun), do: "1 #{noun}"
   def count(n, noun), do: "#{n} #{noun}s"
-
-  @spec username(pos_integer() | nil) :: String.t()
-  def username(id) do
-    case Server.fetch_user(:board, id) do
-      {:ok, user} -> user.username
-      {:error, _reason} -> "someone"
-    end
-  end
-
-  # An event may come from another node, whose records are not in our store.
-  defp title(topic_id) do
-    case Server.fetch_topic(:board, topic_id) do
-      {:ok, topic} -> topic.title
-      {:error, _reason} -> "another topic"
-    end
-  end
 end
```

Look again at where the board calls `announce`: always after the transaction. An event
sent from inside could reach a page before the change is committed. The page would read
the topic, find nothing new, and never look again. Save first, announce second.

## The pages

Lesson 9 put everything that pages know about the board into a few function calls, so
these three edits only change who they call. `lib/elxrbb_web/live/forums_live.ex`:

```diff file=lib/elxrbb_web/live/forums_live.ex
@@ -3,20 +3,20 @@
 
   use ElxrBBWeb, :live_view
 
-  alias ElxrBB.Board.{Recent, Server}
-  alias ElxrBB.Events
+  alias ElxrBB.{Board, Events}
+  alias ElxrBB.Board.Recent
 
   @impl true
   def mount(_params, _session, socket) do
     if connected?(socket), do: Events.subscribe(:board)
 
-    {:ok, assign(socket, forums: Server.list_forums(:board), recent: Recent.list())}
+    {:ok, assign(socket, forums: Board.list_forums(), recent: Recent.list())}
   end
 
   @impl true
   def handle_info({:event, event}, socket) do
     recent = Enum.take(Enum.uniq([event | socket.assigns.recent]), 20)
-    {:noreply, assign(socket, forums: Server.list_forums(:board), recent: recent)}
+    {:noreply, assign(socket, forums: Board.list_forums(), recent: recent)}
   end
 
   @impl true
```

`lib/elxrbb_web/live/forum_live.ex`:

```diff file=lib/elxrbb_web/live/forum_live.ex
@@ -3,8 +3,7 @@
 
   use ElxrBBWeb, :live_view
 
-  alias ElxrBB.Board.Server
-  alias ElxrBB.Events
+  alias ElxrBB.{Board, Events}
   alias ElxrBBWeb.{NotFoundError, Param}
 
   @impl true
@@ -12,7 +11,7 @@
     id = Param.id!(param)
     if connected?(socket), do: Events.subscribe(:board, {:forum, id})
 
-    case Server.fetch_forum(:board, id) do
+    case Board.fetch_forum(id) do
       {:ok, forum} -> {:ok, socket |> assign(forum: forum, page_title: forum.name) |> load()}
       {:error, _reason} -> raise NotFoundError
     end
@@ -22,7 +21,7 @@
   def handle_info({:event, _event}, socket), do: {:noreply, load(socket)}
 
   defp load(socket) do
-    assign(socket, topics: Server.list_topics(:board, socket.assigns.forum.id))
+    assign(socket, topics: Board.list_topics(socket.assigns.forum.id))
   end
 
   @impl true
@@ -36,7 +35,7 @@
         <li :for={topic <- @topics} id={"topic-#{topic.id}"}>
           <h2><.link navigate={~p"/topics/#{topic}"}>{topic.title}</.link></h2>
           <p class="meta">
-            by {username(topic.user_id)}
+            by {topic.user.username}
           </p>
           <p class="meta">
             {count(topic.post_count, "post")} · {count(topic.view_count, "view")}
```

And `lib/elxrbb_web/live/topic_live.ex`:

```diff file=lib/elxrbb_web/live/topic_live.ex
@@ -3,8 +3,8 @@
 
   use ElxrBBWeb, :live_view
 
-  alias ElxrBB.Board.{Server, Thread, Views}
-  alias ElxrBB.Events
+  alias ElxrBB.{Board, Events}
+  alias ElxrBB.Board.{Thread, Views}
   alias ElxrBBWeb.{NotFoundError, Online, Param}
 
   @impl true
@@ -12,7 +12,7 @@
     id = Param.id!(param)
     if connected?(socket), do: Events.subscribe(:board, {:topic, id})
 
-    case Server.fetch_topic(:board, id) do
+    case Board.fetch_topic(id) do
       {:ok, topic} ->
         if connected?(socket), do: Views.add(id)
 
@@ -35,7 +35,7 @@
   end
 
   defp load(socket) do
-    posts = Server.list_posts(:board, socket.assigns.topic.id)
+    posts = Board.list_posts(socket.assigns.topic.id)
     assign(socket, threads: Thread.build(posts))
   end
 
```

One more thing changes at the edge. Integers in Elixir have no upper limit, but an id in
PostgreSQL has 64 bits. Someone will try `/topics/99999999999999999999`, and they should
get the "not found" page and not a crash. Edit `lib/elxrbb_web/param.ex`:

```diff file=lib/elxrbb_web/param.ex
@@ -12,12 +12,15 @@
     def to_param(record), do: "#{record.id}-#{record.slug}"
   end
 
+  # The largest id that PostgreSQL can store.
+  @max_id 9_223_372_036_854_775_807
+
   @doc "Reads the id from a URL, or raises an error that visitors see as a 404 page."
   @spec id!(String.t()) :: pos_integer()
   def id!(param) do
     case Integer.parse(param) do
-      {id, ""} when id > 0 -> id
-      {id, "-" <> _slug} when id > 0 -> id
+      {id, ""} when id in 1..@max_id -> id
+      {id, "-" <> _slug} when id in 1..@max_id -> id
       _ -> raise ElxrBBWeb.NotFoundError
     end
   end
```

## Try it

Until now you typed in the first posts by hand after each start. Create
`priv/repo/seeds.exs`:

```elixir file=priv/repo/seeds.exs
# A few posts to look at. "mix setup" runs this after it creates the database.
alias ElxrBB.Board

if Board.list_forums() == [] do
  {:ok, ada} = Board.create_user(%{username: "ada"})
  {:ok, bob} = Board.create_user(%{username: "bob"})

  {:ok, forum} =
    Board.create_forum(%{
      name: "Elixir & OTP",
      description: "Processes, messages and supervisors."
    })

  {:ok, _forum} = Board.create_forum(%{name: "Off topic", description: "Everything else."})

  {:ok, topic} =
    Board.create_topic(forum.id, ada.id, %{title: "Tabs or spaces?", body: "What do you use?"})

  {:ok, post} = Board.create_post(topic.id, bob.id, %{body: "Tabs."})

  {:ok, _post} =
    Board.create_post(topic.id, ada.id, %{body: "That is brave.", parent_id: post.id})
end
```

Create the database, its tables and these posts:

```console run
$ mix setup
```

Then start the forum:

```console
$ iex -S mix phx.server
```

Open <http://localhost:4000>, go to the topic, and reply from `iex`:

```elixir example
alias ElxrBB.Board
Board.create_post(1, 1, %{body: "Will you remember this?"})
```

The page updates as it did before. The terminal shows each query that ran, which is a
good way to notice when one page causes too many. Now stop `iex`, start it again and
reload the page. The reply is still there.

### Two servers, one forum

Stop `iex` once more. Start the forum in two terminals, with a name for each and
another port for the second:

```console
$ iex --sname first -S mix phx.server
```

```console
$ PORT=4001 iex --sname second -S mix phx.server
```

In PowerShell, run `$env:PORT = 4001` first and then the rest of the line. Connect the
two from the second terminal, with the name that the first one shows in its prompt:

```elixir example
Node.connect(:"first@laptop")
```

Open a topic at <http://localhost:4000> and the same one at <http://localhost:4001>.
Both say "2 reading this now". Post a reply in either terminal, and it appears in both
windows. The data is in PostgreSQL, the events and presence come from lessons 6 and 7,
and no page knows that there are two servers.

## Test it

Tests that share a database can trip over each other's rows. Ecto's **sandbox** solves
this: each test runs in a transaction of its own, which the sandbox undoes at the end.
The tests can even run at the same time, because none of them sees what another hasn't
committed.

There's a lot of test code from here on, because so much moved. Most of it checks the
rules that you already know. The part to read closely is "Many people at once", and you
can paste the rest.

Create `test/support/data_case.ex`:

```elixir file=test/support/data_case.ex
defmodule ElxrBB.DataCase do
  @moduledoc """
  The setup for tests that use the database.

  Each test runs in a transaction that is never committed, so the database is empty
  again for the next one.
  """

  use ExUnit.CaseTemplate

  alias Ecto.Adapters.SQL.Sandbox

  using do
    quote do
      import ElxrBB.DataCase
    end
  end

  setup tags do
    start_sandbox(tags)
  end

  def start_sandbox(tags) do
    owner = Sandbox.start_owner!(ElxrBB.Repo, shared: not tags[:async])
    on_exit(fn -> Sandbox.stop_owner(owner) end)
  end

  @doc "Turns the errors of a changeset into a map from each field to its messages."
  def errors_on({:error, %Ecto.Changeset{} = changeset}) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Regex.replace(~r/%{(\w+)}/, message, fn _, key ->
        to_string(opts[String.to_existing_atom(key)])
      end)
    end)
  end
end
```

A connection belongs to one test process. When another process has to use the
database during a test, there are two ways. `Sandbox.allow` lets one process in. With
`shared`, every process uses the test's connection, and then no other test may run at
the same time.

Pages need the database as well. Edit `test/support/conn_case.ex`:

```diff file=test/support/conn_case.ex
@@ -14,7 +14,8 @@
     end
   end
 
-  setup do
+  setup tags do
+    ElxrBB.DataCase.start_sandbox(tags)
     %{conn: Phoenix.ConnTest.build_conn()}
   end
 end
```

And replace `test/test_helper.exs`:

```elixir file=test/test_helper.exs
ExUnit.start(exclude: [:cluster])
Ecto.Adapters.SQL.Sandbox.mode(ElxrBB.Repo, :manual)
```

Replace `test/elxrbb/board_test.exs`:

```elixir file=test/elxrbb/board_test.exs
defmodule ElxrBB.BoardTest do
  use ElxrBB.DataCase, async: true

  alias ElxrBB.Board

  setup do
    {:ok, ada} = Board.create_user(%{username: "ada"})
    {:ok, bob} = Board.create_user(%{username: "bob"})
    {:ok, forum} = Board.create_forum(%{name: "Elixir & OTP"})
    {:ok, topic} = Board.create_topic(forum.id, ada.id, %{title: "Hello", body: "First"})
    [post] = Board.list_posts(topic.id)

    %{ada: ada, bob: bob, forum: forum, topic: topic, post: post}
  end

  test "usernames are unique whatever their case" do
    assert errors_on(Board.create_user(%{username: "ADA"})) ==
             %{username: ["has already been taken"]}
  end

  test "forum names are unique once they become slugs" do
    assert errors_on(Board.create_forum(%{name: "elixir, otp!"})) ==
             %{name: ["has already been taken"]}
  end

  describe "create_topic/3" do
    test "saves the topic with its opening post", %{ada: ada, topic: topic, post: post} do
      assert {:ok, saved} = Board.fetch_topic(topic.id)

      assert {saved.slug, saved.user_id} == {"hello", ada.id}
      assert {saved.post_count, saved.last_post_id} == {1, post.id}
      assert {topic.post_count, topic.last_post_id} == {1, post.id}
      assert {post.body, post.user.username} == {"First", "ada"}
    end

    test "saves nothing without an opening post", %{ada: ada, forum: forum} do
      result = Board.create_topic(forum.id, ada.id, %{title: "Empty"})

      assert errors_on(result) == %{body: ["can't be blank"]}
      assert length(Board.list_topics(forum.id)) == 1
    end

    test "needs a real forum and a real author", %{ada: ada, forum: forum} do
      attrs = %{title: "Hello", body: "World"}

      assert Board.create_topic(0, ada.id, attrs) == {:error, {:not_found, :forum}}
      assert Board.create_topic(forum.id, 0, attrs) == {:error, {:not_found, :user}}
    end
  end

  describe "create_post/3" do
    test "lists posts oldest first", %{ada: ada, topic: topic} do
      {:ok, _post} = Board.create_post(topic.id, ada.id, %{body: "Second"})

      assert topic.id |> Board.list_posts() |> Enum.map(& &1.body) == ["First", "Second"]
    end

    test "moves the topic to the top of its forum", %{ada: ada, forum: forum, topic: first} do
      {:ok, second} = Board.create_topic(forum.id, ada.id, %{title: "Second", body: "2"})
      assert forum.id |> Board.list_topics() |> Enum.map(& &1.id) == [second.id, first.id]

      {:ok, _post} = Board.create_post(first.id, ada.id, %{body: "bump"})
      assert forum.id |> Board.list_topics() |> Enum.map(& &1.id) == [first.id, second.id]
    end

    test "needs a real topic and a real author", %{ada: ada, topic: topic} do
      assert Board.create_post(0, ada.id, %{body: "x"}) == {:error, {:not_found, :topic}}
      assert Board.create_post(topic.id, 0, %{body: "x"}) == {:error, {:not_found, :user}}
    end

    test "can answer a post in the same topic only", context do
      %{bob: bob, forum: forum, topic: topic, post: post} = context
      {:ok, other} = Board.create_topic(forum.id, bob.id, %{title: "Other", body: "Elsewhere"})
      attrs = %{body: "I agree", parent_id: post.id}

      assert {:ok, reply} = Board.create_post(topic.id, bob.id, attrs)
      assert reply.parent_id == post.id

      assert errors_on(Board.create_post(other.id, bob.id, attrs)) ==
               %{parent_id: ["is not a post in this topic"]}
    end
  end

  describe "edit_post/3 and delete_post/2" do
    test "an author can edit the text and nothing else", %{ada: ada, topic: topic, post: post} do
      attrs = %{body: "First!", user_id: 0, topic_id: 0, parent_id: post.id}
      assert {:ok, _post} = Board.edit_post(post.id, ada.id, attrs)

      assert [edited] = Board.list_posts(topic.id)
      assert %DateTime{} = edited.edited_at
      assert {edited.body, edited.user_id, edited.parent_id} == {"First!", ada.id, nil}

      assert errors_on(Board.edit_post(post.id, ada.id, %{body: " "})) ==
               %{body: ["can't be blank"]}
    end

    test "nobody can edit or delete another person's post", %{bob: bob, post: post} do
      assert Board.edit_post(post.id, bob.id, %{body: "Ha"}) == {:error, :not_allowed}
      assert Board.delete_post(post.id, bob.id) == {:error, :not_allowed}
    end

    test "a deleted post keeps its place but not its text", context do
      %{ada: ada, bob: bob, topic: topic, post: post} = context
      {:ok, _reply} = Board.create_post(topic.id, bob.id, %{body: "Why?", parent_id: post.id})

      assert {:ok, %{body: nil}} = Board.delete_post(post.id, ada.id)
      assert [%{body: nil, deleted_at: %DateTime{}}, %{body: "Why?"}] = Board.list_posts(topic.id)
      assert {:ok, %{body: nil}} = Board.fetch_post(post.id)
    end

    test "a deleted post cannot be edited, deleted again or answered", context do
      %{ada: ada, topic: topic, post: post} = context
      {:ok, _post} = Board.delete_post(post.id, ada.id)

      assert Board.edit_post(post.id, ada.id, %{body: "x"}) == {:error, {:not_found, :post}}
      assert Board.delete_post(post.id, ada.id) == {:error, {:not_found, :post}}

      assert %{parent_id: [_message]} =
               errors_on(Board.create_post(topic.id, ada.id, %{body: "x", parent_id: post.id}))
    end
  end

  test "the post count always equals the number of posts that are not deleted", context do
    %{ada: ada, topic: topic} = context

    # Post ten replies, and delete every third one.
    for n <- 1..10 do
      {:ok, post} = Board.create_post(topic.id, ada.id, %{body: "Reply #{n}"})
      if rem(n, 3) == 0, do: {:ok, _post} = Board.delete_post(post.id, ada.id)
    end

    {:ok, topic} = Board.fetch_topic(topic.id)
    assert topic.post_count == Enum.count(Board.list_posts(topic.id), &(&1.deleted_at == nil))
    assert topic.post_count == 8
  end
end
```

Replace `test/elxrbb/board/validation_test.exs`:

```elixir file=test/elxrbb/board/validation_test.exs
defmodule ElxrBB.Board.ValidationTest do
  use ElxrBB.DataCase, async: true

  alias ElxrBB.Board

  test "a record is built from string keys, as a form sends them" do
    assert {:ok, %{username: "ada"}} = Board.create_user(%{"username" => " ada "})
  end

  test "every problem is reported, not only the first" do
    assert errors_on(Board.create_user(%{username: "a!"})) == %{
             username: [
               "may only contain letters, digits, _ and -",
               "should be at least 3 character(s)"
             ]
           }
  end

  test "blank text counts as missing" do
    assert errors_on(Board.create_user(%{username: "   "})) == %{username: ["can't be blank"]}
    assert errors_on(Board.create_forum(%{})) == %{name: ["can't be blank"]}
  end

  test "text that PostgreSQL cannot store is an error, not a crash" do
    for name <- [42, <<255, 255, 255>>, "zero \0 byte"] do
      assert %{name: [_message]} = errors_on(Board.create_forum(%{name: name}))
    end
  end

  test "a username cannot smuggle in a second line" do
    assert %{username: [_message]} = errors_on(Board.create_user(%{username: "ada\nadmin"}))
  end

  test "a caller cannot choose their own role or id" do
    assert {:ok, user} = Board.create_user(%{username: "mallory", id: 1_000_000, role: :admin})

    assert user.role == :member
    assert user.id != 1_000_000
  end
end
```

### Many people at once

You removed the process that took one change at a time, so you should prove that the
board is still right without it. The sandbox is no help, since everything in a test goes
through one connection. Create `test/elxrbb/board/concurrency_test.exs`:

```elixir file=test/elxrbb/board/concurrency_test.exs
defmodule ElxrBB.Board.ConcurrencyTest do
  use ExUnit.Case

  import Ecto.Query

  alias Ecto.Adapters.SQL.Sandbox
  alias ElxrBB.Board
  alias ElxrBB.Board.{Forum, Post, Topic, User}
  alias ElxrBB.Repo

  # In the sandbox a test has one connection, so its requests can never meet. These
  # tests leave the sandbox, save for real, and tidy up after themselves.
  setup do
    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Enum.each([Post, Topic, Forum, User], &Repo.delete_all/1)
      end)
    end)

    Sandbox.unboxed_run(Repo, fn ->
      {:ok, ada} = Board.create_user(%{username: "ada"})
      {:ok, forum} = Board.create_forum(%{name: "Elixir"})
      {:ok, topic} = Board.create_topic(forum.id, ada.id, %{title: "Hello", body: "First"})
      %{ada: ada, topic: topic}
    end)
  end

  test "replies at the same moment are all saved and counted", %{ada: ada, topic: topic} do
    results = at_once(50, fn n -> Board.create_post(topic.id, ada.id, %{body: "Reply #{n}"}) end)
    assert Enum.all?(results, &match?({:ok, _post}, &1))

    topic = reload(topic)
    assert topic.post_count == 51
    assert topic.last_post_id == results |> Enum.map(fn {:ok, post} -> post.id end) |> Enum.max()
  end

  test "only one of many people can claim a username" do
    results = at_once(50, fn _ -> Board.create_user(%{username: "bob"}) end)
    assert Enum.count(results, &match?({:ok, _user}, &1)) == 1
  end

  test "a post that is deleted twice at once is counted once", %{ada: ada, topic: topic} do
    results = at_once(20, fn _ -> Board.delete_post(topic.last_post_id, ada.id) end)

    assert Enum.count(results, &match?({:ok, _post}, &1)) == 1
    assert reload(topic).post_count == 0
  end

  defp at_once(times, fun) do
    1..times
    |> Enum.map(fn n -> Task.async(fn -> Sandbox.unboxed_run(Repo, fn -> fun.(n) end) end) end)
    |> Task.await_many()
  end

  defp reload(topic) do
    Sandbox.unboxed_run(Repo, fn -> Repo.one(from t in Topic, where: t.id == ^topic.id) end)
  end
end
```

To see that these tests work, take `, lock: "FOR UPDATE"` out of `lock_own_post` and
run them. Several requests delete the same post, and each one counts it. Put the lock
back.

### The other tests

These follow the change from the server to the board. Replace
`test/elxrbb/events_test.exs`:

```elixir file=test/elxrbb/events_test.exs
defmodule ElxrBB.EventsTest do
  # Not async: some of these listen to the whole board, and would hear other tests.
  use ElxrBB.DataCase

  alias ElxrBB.Board
  alias ElxrBB.Board.{Event, Recent}
  alias ElxrBB.Events

  setup do
    {:ok, ada} = Board.create_user(%{username: "ada"})
    {:ok, forum} = Board.create_forum(%{name: "Elixir"})
    {:ok, topic} = Board.create_topic(forum.id, ada.id, %{title: "Hello", body: "First"})

    %{ada: ada, forum: forum, topic: topic}
  end

  test "a subscriber hears what happened, and can already read it", context do
    %{ada: ada, forum: forum, topic: topic} = context
    Events.subscribe(:board, {:topic, topic.id})
    {:ok, reply} = Board.create_post(topic.id, ada.id, %{body: "Hi"})

    assert_receive {:event, %Event{type: :reply_posted, record: ^reply} = event}
    assert {event.actor_id, event.actor.username} == {ada.id, "ada"}
    assert {event.forum_id, event.topic_id} == {forum.id, topic.id}
    assert {:ok, %{body: "Hi"}} = Board.fetch_post(event.record.id)
  end

  test "each kind of change has its own event", %{ada: ada, forum: forum} do
    Events.subscribe(:board)
    {:ok, _user} = Board.create_user(%{username: "bob"})
    {:ok, _forum} = Board.create_forum(%{name: "Off topic"})
    {:ok, topic} = Board.create_topic(forum.id, ada.id, %{title: "Again", body: "x"})
    {:ok, post} = Board.create_post(topic.id, ada.id, %{body: "Secret"})
    {:ok, _post} = Board.edit_post(post.id, ada.id, %{body: "Still secret"})
    {:ok, _post} = Board.delete_post(post.id, ada.id)

    for type <- [:user_joined, :forum_created, :topic_started, :reply_posted, :post_edited] do
      assert_receive {:event, %Event{type: ^type}}
    end

    assert_receive {:event, %Event{type: :post_deleted, record: %{body: nil}}}
  end

  test "a subscriber hears only its own channel", %{ada: ada, forum: forum, topic: topic} do
    Events.subscribe(:board, {:topic, topic.id})
    {:ok, _topic} = Board.create_topic(forum.id, ada.id, %{title: "Other", body: "x"})
    refute_receive {:event, _event}, 50
  end

  test "an event arrives once, however many of its channels you listen to", context do
    %{ada: ada, forum: forum, topic: topic} = context
    channels = [:all, {:forum, forum.id}, {:topic, topic.id}]
    Enum.each(channels, &Events.subscribe(:board, &1))

    {:ok, _reply} = Board.create_post(topic.id, ada.id, %{body: "Hi"})
    assert_receive {:event, _event}
    refute_receive {:event, _event}, 50
  end

  test "nothing is announced when a change fails", %{ada: ada, topic: topic} do
    Events.subscribe(:board)
    {:error, _reason} = Board.create_post(topic.id, ada.id, %{body: ""})
    refute_receive {:event, _event}, 50
  end

  test "you hear nothing more after you unsubscribe" do
    Events.subscribe(:board)
    Events.unsubscribe(:board)
    {:ok, _user} = Board.create_user(%{username: "bob"})
    refute_receive {:event, _event}, 50
  end

  test "recent activity lists the newest events first, up to a limit" do
    recent = start_supervised!({Recent, board: :board})
    for n <- 1..25, do: {:ok, _user} = Board.create_user(%{username: "user#{n}"})

    names = for event <- Recent.list(recent), do: event.record.username
    assert length(names) == 20
    assert hd(names) == "user25"
  end
end
```

Replace `test/elxrbb/board/views_test.exs`:

```elixir file=test/elxrbb/board/views_test.exs
defmodule ElxrBB.Board.ViewsTest do
  use ElxrBB.DataCase, async: true

  alias Ecto.Adapters.SQL.Sandbox
  alias ElxrBB.Board
  alias ElxrBB.Board.Views

  setup %{test: name} do
    {:ok, ada} = Board.create_user(%{username: "ada"})
    {:ok, forum} = Board.create_forum(%{name: "Elixir"})
    {:ok, topic} = Board.create_topic(forum.id, ada.id, %{title: "Hello", body: "First"})

    start_views(name: name)
    %{views: name, topic: topic}
  end

  test "views at the same moment are all counted", %{views: views, topic: topic} do
    1..1_000
    |> Enum.map(fn _ -> Task.async(fn -> Views.add(views, topic.id) end) end)
    |> Task.await_many()

    assert view_count(topic) == 0
    Views.flush(views)
    assert view_count(topic) == 1_000
  end

  test "views that arrive during a save are not lost", %{views: views, topic: topic} do
    adding = Task.async(fn -> for _ <- 1..20_000, do: Views.add(views, topic.id) end)

    for _ <- 1..50, do: Views.flush(views)
    Task.await(adding)
    Views.flush(views)

    assert view_count(topic) == 20_000
  end

  test "the count is saved without being asked", %{topic: topic} do
    start_views(name: :fast_views, interval: 10)
    Views.add(:fast_views, topic.id)
    Process.sleep(200)

    assert view_count(topic) == 1
  end

  test "stopping in good order saves what was counted", %{views: views, topic: topic} do
    Views.add(views, topic.id)
    :ok = stop_supervised!(views)

    assert view_count(topic) == 1
    assert Views.add(views, topic.id) == :ok
  end

  test "a topic that does not exist is ignored", %{views: views, topic: topic} do
    Views.add(views, topic.id)
    Views.add(views, 0)
    assert Views.flush(views) == :ok
    assert view_count(topic) == 1
  end

  # The process uses the database, so it needs a share in this test's connection.
  defp start_views(opts) do
    pid = start_supervised!({Views, opts}, id: opts[:name])
    Sandbox.allow(ElxrBB.Repo, self(), pid)
  end

  defp view_count(topic) do
    {:ok, topic} = Board.fetch_topic(topic.id)
    topic.view_count
  end
end
```

Edit `test/elxrbb_web/pages_test.exs`:

```diff file=test/elxrbb_web/pages_test.exs
@@ -1,19 +1,21 @@
 defmodule ElxrBBWeb.PagesTest do
   use ElxrBBWeb.ConnCase, async: true
 
-  alias ElxrBB.Board.{Server, Views}
+  alias Ecto.Adapters.SQL.Sandbox
+  alias ElxrBB.Board
+  alias ElxrBB.Board.Views
 
-  # The pages show the application's own board, which these tests share. Each test
-  # makes its own forum, with names that no other test uses.
+  # The database is empty for each test, but every test hears the same events. Names
+  # that no other test uses keep them apart.
   setup do
     n = System.unique_integer([:positive])
-    {:ok, ada} = Server.create_user(:board, %{username: "ada#{n}"})
+    {:ok, ada} = Board.create_user(%{username: "ada#{n}"})
 
     {:ok, forum} =
-      Server.create_forum(:board, %{name: "Forum #{n}", description: "All about #{n}"})
+      Board.create_forum(%{name: "Forum #{n}", description: "All about #{n}"})
 
     {:ok, topic} =
-      Server.create_topic(:board, forum.id, ada.id, %{title: "Topic #{n}", body: "First post"})
+      Board.create_topic(forum.id, ada.id, %{title: "Topic #{n}", body: "First post"})
 
     %{ada: ada, forum: forum, topic: topic}
   end
@@ -36,7 +38,7 @@
   test "a forum opens on the front page while you look at it", %{conn: conn} do
     {:ok, front, _html} = live(conn, "/")
     name = "Brand new #{System.unique_integer([:positive])}"
-    {:ok, _forum} = Server.create_forum(:board, %{name: name})
+    {:ok, _forum} = Board.create_forum(%{name: name})
 
     assert has_element?(front, "h2 a", name)
     assert has_element?(front, "li", "The forum “#{name}” opened")
@@ -48,9 +50,9 @@
     {:ok, forum_page, _html} = live(conn, "/forums/#{forum.id}")
     assert has_element?(forum_page, "#topic-#{topic.id}", "1 post ")
 
-    [first] = Server.list_posts(:board, topic.id)
+    [first] = Board.list_posts(topic.id)
     attrs = %{body: "A reply", parent_id: first.id}
-    {:ok, reply} = Server.create_post(:board, topic.id, ada.id, attrs)
+    {:ok, reply} = Board.create_post(topic.id, ada.id, attrs)
 
     assert has_element?(topic_page, ".threads .threads #post-#{reply.id}", "A reply")
     assert has_element?(topic_page, "[role=status]", "#{ada.username} replied")
@@ -59,8 +61,8 @@
 
   test "a deleted post leaves a placeholder", %{conn: conn, ada: ada, topic: topic} do
     {:ok, page, _html} = live(conn, "/topics/#{topic.id}")
-    [post] = Server.list_posts(:board, topic.id)
-    {:ok, _post} = Server.delete_post(:board, post.id, ada.id)
+    [post] = Board.list_posts(topic.id)
+    {:ok, _post} = Board.delete_post(post.id, ada.id)
 
     assert has_element?(page, "#post-#{post.id}", "This post was deleted.")
     refute render(page) =~ "First post"
@@ -68,7 +70,7 @@
 
   test "what people write is shown as text, not run as HTML", context do
     %{conn: conn, ada: ada, topic: topic} = context
-    {:ok, _} = Server.create_post(:board, topic.id, ada.id, %{body: "<script>alert(1)</script>"})
+    {:ok, _} = Board.create_post(topic.id, ada.id, %{body: "<script>alert(1)</script>"})
 
     html = conn |> get("/topics/#{topic.id}") |> html_response(200)
     assert html =~ "&lt;script&gt;alert(1)&lt;/script&gt;"
@@ -91,10 +93,11 @@
 
   test "a visit is one view, although the page is rendered twice", context do
     %{conn: conn, topic: topic} = context
+    Sandbox.allow(ElxrBB.Repo, self(), Process.whereis(Views))
     {:ok, _page, _html} = live(conn, "/topics/#{topic.id}")
     Views.flush()
 
-    assert {:ok, %{view_count: 1}} = Server.fetch_topic(:board, topic.id)
+    assert {:ok, %{view_count: 1}} = Board.fetch_topic(topic.id)
   end
 
   test "the address works with any slug, and links use the right one", context do
@@ -106,7 +109,13 @@
   end
 
   test "an address that leads nowhere is a 404", %{conn: conn} do
-    for path <- ["/topics/999999", "/topics/hello", "/forums/-1", "/forums/1x"] do
+    for path <- [
+          "/topics/999999",
+          "/topics/hello",
+          "/forums/-1",
+          "/forums/1x",
+          "/topics/#{2 ** 64}"
+        ] do
       {404, _headers, body} = assert_error_sent(404, fn -> get(conn, path) end)
       assert body =~ "Not Found"
     end
```

The test with two nodes used to show that a forum made on one node was missing on the
other. Now it shows the opposite. Edit `test/elxrbb/cluster_test.exs`:

```diff file=test/elxrbb/cluster_test.exs
@@ -1,8 +1,9 @@
 defmodule ElxrBB.ClusterTest do
   use ExUnit.Case
 
-  alias ElxrBB.Board.{Event, Server}
-  alias ElxrBB.{Events, Presence}
+  alias Ecto.Adapters.SQL.Sandbox
+  alias ElxrBB.{Board, Events, Presence, Repo}
+  alias ElxrBB.Board.Event
 
   @moduletag :cluster
 
@@ -21,19 +22,24 @@
     :ok = :erpc.call(node, :code, :add_paths, [:code.get_path()])
     config = for app <- [:phoenix, :elxrbb], do: {app, Application.get_all_env(app)}
     :ok = :erpc.call(node, Application, :put_all_env, [config])
+
+    # The second node saves for real, as a server would, and not in the sandbox.
+    repo = :elxrbb |> Application.fetch_env!(Repo) |> Keyword.delete(:pool)
+    :ok = :erpc.call(node, Application, :put_env, [:elxrbb, Repo, repo])
     {:ok, _apps} = :erpc.call(node, Application, :ensure_all_started, [:elxrbb])
 
     %{peer: peer, node: node}
   end
 
-  test "events cross to another node, but the board does not", %{node: node} do
+  test "a change on one node can be heard and read on another", %{node: node} do
     Events.subscribe(:board)
     wait_until(fn -> self() in :erpc.call(node, :pg, :get_members, [Events, {:board, :all}]) end)
 
-    {:ok, forum} = :erpc.call(node, Server, :create_forum, [:board, %{name: "Far away"}])
+    {:ok, forum} = :erpc.call(node, Board, :create_forum, [%{name: "Far away"}])
+    on_exit(fn -> Sandbox.unboxed_run(Repo, fn -> Repo.delete!(forum) end) end)
 
     assert_receive {:event, %Event{type: :forum_created, record: ^forum}}, 1_000
-    assert Server.fetch_forum(:board, forum.id) == {:error, {:not_found, :forum}}
+    assert Sandbox.unboxed_run(Repo, fn -> Board.fetch_forum(forum.id) end) == {:ok, forum}
   end
 
   test "people on a node that goes away are no longer online", %{peer: peer, node: node} do
```

```console run
$ mix check
Result: 63 passed (3 doctests, 60 tests)
```

There are fewer tests than before, although the forum does more. The ones that are gone
checked the server and the store.

CI needs a database too. Edit `.github/workflows/ci.yml`:

```diff file=.github/workflows/ci.yml
@@ -11,6 +11,16 @@
 jobs:
   check:
     runs-on: ubuntu-24.04
+    services:
+      postgres:
+        image: postgres:18
+        env:
+          POSTGRES_PASSWORD: postgres
+        ports: ["5432:5432"]
+        options: >-
+          --health-cmd pg_isready
+          --health-interval 2s
+          --health-retries 20
     steps:
       - uses: actions/checkout@v5
       - uses: erlef/setup-beam@v1
```

A **service** is a container that GitHub starts beside the job. The health check makes
the job wait until PostgreSQL accepts connections.

## What is missing

There's a small gap between "save" and "announce". If the server loses power right
there, the post is saved and nobody hears about it. For an open page that's no problem,
because it reads everything again on the next visit. For an email that says "someone
replied to you" it is, because that email would never be sent.

In lesson 11, **Oban** closes the gap by saving the work to be done in the same
transaction as the post.

## What to take away

- Use a process for what lives with the system. Use a database for what must outlive it.
- Changes that belong together go in one transaction.
- Don't check and then act. Let a constraint decide, and turn its refusal into an
  ordinary error.
- If you must read before you write, lock the row.
- Announce after the commit, never before.
- Fetch related records with the list, not one by one.

## Exercises

1. Write a migration that lets a forum be archived, and make `create_topic` refuse an
   archived one. Can someone archive the forum while a topic is being created? Does it
   matter?
2. `list_topics` returns every topic of a forum. Return 25 at a time, starting after a
   given `last_post_id`. Why is that better than skipping the first 25, 50 or 75 rows?
3. Stop PostgreSQL while a page is open, then start it again. What does the page do?
   Which processes restart, and what happens to the views that were waiting?

---

Next: [Lesson 11, "Reliable events with Oban"](11-reliable-events-with-oban.md).
