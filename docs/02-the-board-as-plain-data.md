# Lesson 2: The board as plain data

By the end of this lesson you'll have a working forum with users, forums, topics
and replies, but no database, server or pages. The whole board is one value that
you can hold in a variable in `iex`.

That's a good way to learn Elixir's data, and it's a useful way to design a
system too, because you settle the rules while they're still easy to test.

Start in the project from [lesson 1](01-a-project-a-module-a-test.md).

## Data has no methods

In object-oriented code, a `User` class would hold a user's data, check it in a
constructor, and offer methods to change it. Elixir keeps the data and the
functions apart. A **struct** is a map with a fixed set of keys, and it does
nothing by itself. Functions in a module create structs and work on them.

When something can go wrong in an ordinary way, a function returns a value that
says so, instead of throwing:

```elixir example
{:ok, user}
{:error, [username: "is required"]}
```

These are **tagged tuples**: the first element is an atom that says what kind of
result it is. You'll see `:ok` and `:error` used this way everywhere in Elixir.
Raising an error is for bugs, and a mistyped username isn't a bug.

This lesson uses four ways to group values:

| Name | Looks like | Used for |
| --- | --- | --- |
| **Tuple** | `{:ok, 1}` | A few values whose positions have a meaning |
| **List** | `[1, 2, 3]` | Any number of values, in order |
| **Keyword list** | `[username: "is required"]` | A list of pairs; short for `[{:username, "is required"}]` |
| **Map** | `%{username: "ada"}` | Looking values up by key |

## The checks

Every record needs its input checked, so the checks come before the first
struct. This is the densest file in the lesson. Skim it for the shape, which is
one small function per check, and come back once you've seen `User` call it.
Create `lib/elxrbb/board/validation.ex`:

```elixir file=lib/elxrbb/board/validation.ex
defmodule ElxrBB.Board.Validation do
  @moduledoc """
  The checks that the board's records share.

  Each check returns a list of `{field, message}` pairs, and an empty list means
  the value passed. Lists join with `++`, so a record collects every problem at
  once instead of stopping at the first.
  """

  @type errors :: [{atom(), String.t()}]

  @doc """
  Keeps only `fields` from `attrs`, trimming any text.

  Keys may be atoms or strings, because a web form sends strings. Anything not
  listed in `fields` is dropped.

      iex> ElxrBB.Board.Validation.take(%{"name" => " Elixir ", "id" => 7}, [:name])
      %{name: "Elixir"}
  """
  @spec take(map(), [atom()]) :: map()
  def take(attrs, fields) do
    for field <- fields, {:ok, value} <- [fetch(attrs, field)], into: %{} do
      {field, trim(value)}
    end
  end

  @doc "Checks that `field` has a value."
  @spec required(map(), atom()) :: errors()
  def required(attrs, field) do
    if blank?(attrs[field]), do: [{field, "is required"}], else: []
  end

  @doc "Checks that `field` is text whose length falls in `range`. Skips blanks."
  @spec length(map(), atom(), Range.t()) :: errors()
  def length(attrs, field, min..max//1) do
    value = attrs[field]

    cond do
      blank?(value) -> []
      not is_binary(value) -> [{field, "must be text"}]
      String.length(value) < min -> [{field, "must be at least #{min} characters"}]
      String.length(value) > max -> [{field, "must be at most #{max} characters"}]
      true -> []
    end
  end

  @doc "Checks that text in `field` matches `regex`. Skips blanks."
  @spec format(map(), atom(), Regex.t(), String.t()) :: errors()
  def format(attrs, field, regex, message) do
    value = attrs[field]

    if is_binary(value) and value != "" and not Regex.match?(regex, value) do
      [{field, message}]
    else
      []
    end
  end

  @doc "Turns a list of errors into a result: `attrs` if the list is empty."
  @spec check(errors(), map()) :: {:ok, map()} | {:error, errors()}
  def check([], attrs), do: {:ok, attrs}
  def check(errors, _attrs), do: {:error, errors}

  defp fetch(attrs, field) do
    with :error <- Map.fetch(attrs, field) do
      Map.fetch(attrs, Atom.to_string(field))
    end
  end

  defp trim(value) when is_binary(value), do: String.trim(value)
  defp trim(value), do: value

  defp blank?(value), do: value in [nil, ""]
end
```

Some of this module is worth a second look.

**`take/2` lists what's allowed.** (The `/2` means that it takes two arguments.)
A form can send any field it likes, including `role=admin`, but only the fields
that a record asks for get through.

It also accepts string keys without turning them into atoms. Atoms are never
garbage collected, so code that calls `String.to_atom/1` on user input lets a
stranger fill your server's memory. Going from the known atom to a string avoids
that.

**`for` builds something.** It's a **comprehension**, not a loop: it makes a new
collection, here a map because of `into: %{}`. An element that doesn't match
`{:ok, value}` is skipped, which is how missing fields drop out.

**`check/2` chooses by shape.** One clause matches the empty list and the other
matches everything else.

A few smaller things:

- `cond` runs the first branch whose condition is true.
- `++` joins two lists.
- `#{…}` inside a string puts a value into it. This is **interpolation**.
- `min..max//1` matches a **range** such as `3..32` and names its two ends. The
  `//1` says that it counts up in steps of one.

You may be wondering about Ecto, the library that usually does this work. It
arrives with the database in lesson 10, and by then you'll know which parts of
it you need.

## The first record

Create `lib/elxrbb/board/user.ex`:

```elixir file=lib/elxrbb/board/user.ex
defmodule ElxrBB.Board.User do
  @moduledoc """
  A board member.

  This is the public identity: the name beside a post. Passwords and sessions
  belong to a different part of the system and never appear here.
  """

  alias ElxrBB.Board.Validation

  @enforce_keys [:username]
  defstruct [:id, :username, :bio, :inserted_at, role: :member]

  @type role :: :member | :moderator | :admin
  @type t :: %__MODULE__{
          id: pos_integer() | nil,
          username: String.t(),
          bio: String.t() | nil,
          inserted_at: DateTime.t() | nil,
          role: role()
        }

  @doc """
  Validates `attrs` and builds a user.

  `:role` is ignored if it is passed, so a sign-up form cannot create an admin.
  """
  @spec new(map()) :: {:ok, t()} | {:error, Validation.errors()}
  def new(attrs) do
    attrs = Validation.take(attrs, [:username, :bio])

    errors =
      Validation.required(attrs, :username) ++
        Validation.length(attrs, :username, 3..32) ++
        Validation.format(
          attrs,
          :username,
          ~r/\A[A-Za-z0-9_-]+\z/,
          "may only contain letters, digits, _ and -"
        ) ++
        Validation.length(attrs, :bio, 1..500)

    with {:ok, attrs} <- Validation.check(errors, attrs) do
      {:ok, struct!(__MODULE__, attrs)}
    end
  end
end
```

`defstruct` lists the fields. `role: :member` gives one a default, and the others
start as `nil`. `__MODULE__` is the current module's name, so `%__MODULE__{}` is
a `%ElxrBB.Board.User{}`. The `struct!` function builds one from a map, and
raises if a key in `@enforce_keys` is missing.

```elixir iex
iex> alias ElxrBB.Board.User
iex> {:ok, user} = User.new(%{"username" => " ada ", "role" => "admin"})
iex> user.username
"ada"
iex> user.role
:member
iex> User.new(%{username: "a!"})
{:error, [username: "must be at least 3 characters", username: "may only contain letters, digits, _ and -"]}
```

Look at `{:ok, user} = User.new(…)`. In Elixir `=` is a **match**, not an
assignment. The left side is a pattern: if the right side fits, its variables
are filled in, and if it doesn't, the line raises. So this line says "I expect
success, and I want to know at once if I was wrong". That suits `iex` and tests.
In code that has to handle both results, you'll use `with` or `case`.

The regular expression uses `\A` and `\z` rather than `^` and `$`. In Elixir,
`$` also matches just before a final newline, so it would let `"ada\n"` through
a check that didn't trim first.

## Forums

Create `lib/elxrbb/board/forum.ex`:

```elixir file=lib/elxrbb/board/forum.ex
defmodule ElxrBB.Board.Forum do
  @moduledoc """
  A named place for topics.
  """

  alias ElxrBB.Board.{Slug, Validation}

  @enforce_keys [:name, :slug]
  defstruct [:id, :name, :slug, :description, :inserted_at]

  @type t :: %__MODULE__{
          id: pos_integer() | nil,
          name: String.t(),
          slug: String.t(),
          description: String.t() | nil,
          inserted_at: DateTime.t() | nil
        }

  @doc "Validates `attrs` and builds a forum, deriving the slug from the name."
  @spec new(map()) :: {:ok, t()} | {:error, Validation.errors()}
  def new(attrs) do
    attrs = Validation.take(attrs, [:name, :description])

    errors =
      Validation.required(attrs, :name) ++
        Validation.length(attrs, :name, 1..120) ++
        Validation.length(attrs, :description, 1..1_000)

    with {:ok, attrs} <- Validation.check(errors, attrs) do
      {:ok, struct!(__MODULE__, Map.put(attrs, :slug, Slug.slugify(attrs.name)))}
    end
  end
end
```

`with` runs a step and carries on only if the result matches the pattern on the
left of `<-`. If `check/2` returns `{:error, errors}`, `with` stops there and
returns that value unchanged. There's only one step here, but it becomes far
more useful when there are four.

## A board that holds them

Now create `lib/elxrbb/board.ex`. This is the module that the rest of the system
will talk to:

```elixir file=lib/elxrbb/board.ex
defmodule ElxrBB.Board do
  @moduledoc """
  A whole bulletin board, held in one value.

  Every function takes a board and returns a result. The ones that change
  something return `{:ok, record, board}`, where `board` is a new value; the
  board that was passed in is untouched.
  """

  alias ElxrBB.Board.{Forum, User, Validation}

  defstruct next_id: 1, users: %{}, forums: %{}

  @type id :: pos_integer()
  @type kind :: :user | :forum
  @type t :: %__MODULE__{
          next_id: id(),
          users: %{id() => User.t()},
          forums: %{id() => Forum.t()}
        }
  @type not_found :: {:error, {:not_found, kind()}}
  @type invalid :: {:error, Validation.errors()}

  @doc "Returns an empty board."
  @spec new() :: t()
  def new, do: %__MODULE__{}

  @doc "Adds a user. Usernames that differ only by case count as the same name."
  @spec create_user(t(), map()) :: {:ok, User.t(), t()} | invalid()
  def create_user(board, attrs) do
    with {:ok, user} <- User.new(attrs),
         :ok <- ensure_username_free(board, user.username) do
      {user, board} = insert(board, :users, user)
      {:ok, user, board}
    end
  end

  @doc "Adds a forum. Names that produce the same slug count as the same name."
  @spec create_forum(t(), map()) :: {:ok, Forum.t(), t()} | invalid()
  def create_forum(board, attrs) do
    with {:ok, forum} <- Forum.new(attrs),
         :ok <- ensure_slug_free(board, forum.slug) do
      {forum, board} = insert(board, :forums, forum)
      {:ok, forum, board}
    end
  end

  @spec fetch_user(t(), id()) :: {:ok, User.t()} | not_found()
  def fetch_user(board, id), do: fetch(board.users, :user, id)

  @spec fetch_forum(t(), id()) :: {:ok, Forum.t()} | not_found()
  def fetch_forum(board, id), do: fetch(board.forums, :forum, id)

  @doc "Lists forums, oldest first."
  @spec list_forums(t()) :: [Forum.t()]
  def list_forums(board) do
    board.forums |> Map.values() |> Enum.sort_by(& &1.id)
  end

  defp fetch(records, kind, id) do
    case records do
      %{^id => record} -> {:ok, record}
      %{} -> {:error, {:not_found, kind}}
    end
  end

  defp insert(board, key, record) do
    record = %{record | id: board.next_id, inserted_at: DateTime.utc_now()}

    board =
      board
      |> Map.update!(key, &Map.put(&1, record.id, record))
      |> Map.update!(:next_id, &(&1 + 1))

    {record, board}
  end

  defp ensure_username_free(board, username) do
    wanted = String.downcase(username)

    if Enum.any?(board.users, fn {_id, user} -> String.downcase(user.username) == wanted end) do
      {:error, [username: "has already been taken"]}
    else
      :ok
    end
  end

  defp ensure_slug_free(board, slug) do
    if Enum.any?(board.forums, fn {_id, forum} -> forum.slug == slug end) do
      {:error, [name: "has already been taken"]}
    else
      :ok
    end
  end
end
```

The board is a struct with one map for each kind of record, keyed by id. Every
function takes a board as its first argument.

Now for the biggest difference from object-oriented code. There, you'd call a
method such as `board.addUser(user)`, and the board itself would change. Here
nothing changes the board, and nothing can, because every value in Elixir is
**immutable**: once made, it stays as it is. `Map.put` returns a new map, and
`insert` returns a new board:

```elixir iex
iex> alias ElxrBB.Board
iex> board = Board.new()
iex> {:ok, _ada, later} = Board.create_user(board, %{username: "ada"})
iex> map_size(board.users)
0
iex> map_size(later.users)
1
```

The underscore in `_ada` tells the compiler that you don't plan to use that value.

`board` is still empty, and it always will be. If you hold a value, no other
code can alter it behind your back. This isn't as wasteful as it sounds, because
the new map shares almost all of its memory with the old one. That's safe when
neither can change.

You can reuse a name, as `insert` does with `board = …`. That points the name at
a new value, and anything else that holds the old value still has it.

Some more patterns appear in this file:

- `%{^id => record}` in `fetch` uses `^`, the **pin**. Without it, a name in a
  pattern is filled in. With it, the pattern compares against the value that
  `id` already has.
- `%{map | key: value}` makes a copy of a map or struct with that key changed.
  The key has to exist already, so a typo raises instead of adding a field.
- `&Map.put(&1, record.id, record)` is a short **anonymous function**, and `&1`
  is its first argument. `&(&1 + 1)` means `fn n -> n + 1 end`.

## Topics and posts

A topic is a title, and a post is a message in it. Create
`lib/elxrbb/board/topic.ex`:

```elixir file=lib/elxrbb/board/topic.ex
defmodule ElxrBB.Board.Topic do
  @moduledoc """
  A thread of posts inside a forum.

  `:last_post_id` is kept on the topic so a forum page can put busy topics first
  without looking at every post. `ElxrBB.Board` updates it with each new post.
  """

  alias ElxrBB.Board.{Slug, Validation}

  @enforce_keys [:title, :slug]
  defstruct [:id, :forum_id, :user_id, :title, :slug, :last_post_id, :inserted_at]

  @type t :: %__MODULE__{
          id: pos_integer() | nil,
          forum_id: pos_integer() | nil,
          user_id: pos_integer() | nil,
          title: String.t(),
          slug: String.t(),
          last_post_id: pos_integer() | nil,
          inserted_at: DateTime.t() | nil
        }

  @doc "Validates `attrs` and builds a topic, deriving the slug from the title."
  @spec new(map()) :: {:ok, t()} | {:error, Validation.errors()}
  def new(attrs) do
    attrs = Validation.take(attrs, [:title])

    errors =
      Validation.required(attrs, :title) ++
        Validation.length(attrs, :title, 3..200)

    with {:ok, attrs} <- Validation.check(errors, attrs) do
      {:ok, struct!(__MODULE__, Map.put(attrs, :slug, Slug.slugify(attrs.title)))}
    end
  end
end
```

And `lib/elxrbb/board/post.ex`:

```elixir file=lib/elxrbb/board/post.ex
defmodule ElxrBB.Board.Post do
  @moduledoc """
  One message in a topic.
  """

  alias ElxrBB.Board.Validation

  @enforce_keys [:body]
  defstruct [:id, :topic_id, :user_id, :body, :inserted_at]

  @type t :: %__MODULE__{
          id: pos_integer() | nil,
          topic_id: pos_integer() | nil,
          user_id: pos_integer() | nil,
          body: String.t(),
          inserted_at: DateTime.t() | nil
        }

  @doc "Validates `attrs` and builds a post."
  @spec new(map()) :: {:ok, t()} | {:error, Validation.errors()}
  def new(attrs) do
    attrs = Validation.take(attrs, [:body])

    errors =
      Validation.required(attrs, :body) ++
        Validation.length(attrs, :body, 1..20_000)

    with {:ok, attrs} <- Validation.check(errors, attrs) do
      {:ok, struct!(__MODULE__, attrs)}
    end
  end
end
```

Neither one takes `:user_id` or `:forum_id` from `attrs`. The board fills those
in, so nobody can post in someone else's name by adding a field to a form.

Now teach the board about them. Edit `lib/elxrbb/board.ex`:

```diff file=lib/elxrbb/board.ex
@@ -7,16 +7,18 @@
   board that was passed in is untouched.
   """
 
-  alias ElxrBB.Board.{Forum, User, Validation}
+  alias ElxrBB.Board.{Forum, Post, Topic, User, Validation}
 
-  defstruct next_id: 1, users: %{}, forums: %{}
+  defstruct next_id: 1, users: %{}, forums: %{}, topics: %{}, posts: %{}
 
   @type id :: pos_integer()
-  @type kind :: :user | :forum
+  @type kind :: :user | :forum | :topic
   @type t :: %__MODULE__{
           next_id: id(),
           users: %{id() => User.t()},
-          forums: %{id() => Forum.t()}
+          forums: %{id() => Forum.t()},
+          topics: %{id() => Topic.t()},
+          posts: %{id() => Post.t()}
         }
   @type not_found :: {:error, {:not_found, kind()}}
   @type invalid :: {:error, Validation.errors()}
@@ -45,18 +47,67 @@
     end
   end
 
+  @doc """
+  Starts a topic. `attrs` holds the `:title` and the `:body` of the opening post.
+
+  A topic without a post never exists: both are checked before either is stored.
+  """
+  @spec create_topic(t(), id(), id(), map()) :: {:ok, Topic.t(), t()} | invalid() | not_found()
+  def create_topic(board, forum_id, user_id, attrs) do
+    with {:ok, _forum} <- fetch_forum(board, forum_id),
+         {:ok, _user} <- fetch_user(board, user_id),
+         {:ok, topic} <- Topic.new(attrs),
+         {:ok, post} <- Post.new(attrs) do
+      {topic, board} = insert(board, :topics, %{topic | forum_id: forum_id, user_id: user_id})
+      {post, board} = add_post(board, topic, user_id, post)
+      {:ok, %{topic | last_post_id: post.id}, board}
+    end
+  end
+
+  @doc "Replies to a topic."
+  @spec create_post(t(), id(), id(), map()) :: {:ok, Post.t(), t()} | invalid() | not_found()
+  def create_post(board, topic_id, user_id, attrs) do
+    with {:ok, topic} <- fetch_topic(board, topic_id),
+         {:ok, _user} <- fetch_user(board, user_id),
+         {:ok, post} <- Post.new(attrs) do
+      {post, board} = add_post(board, topic, user_id, post)
+      {:ok, post, board}
+    end
+  end
+
   @spec fetch_user(t(), id()) :: {:ok, User.t()} | not_found()
   def fetch_user(board, id), do: fetch(board.users, :user, id)
 
   @spec fetch_forum(t(), id()) :: {:ok, Forum.t()} | not_found()
   def fetch_forum(board, id), do: fetch(board.forums, :forum, id)
 
+  @spec fetch_topic(t(), id()) :: {:ok, Topic.t()} | not_found()
+  def fetch_topic(board, id), do: fetch(board.topics, :topic, id)
+
   @doc "Lists forums, oldest first."
   @spec list_forums(t()) :: [Forum.t()]
   def list_forums(board) do
     board.forums |> Map.values() |> Enum.sort_by(& &1.id)
   end
 
+  @doc "Lists a forum's topics, the most recently posted in first."
+  @spec list_topics(t(), id()) :: [Topic.t()]
+  def list_topics(board, forum_id) do
+    board.topics
+    |> Map.values()
+    |> Enum.filter(&(&1.forum_id == forum_id))
+    |> Enum.sort_by(& &1.last_post_id, :desc)
+  end
+
+  @doc "Lists a topic's posts, oldest first."
+  @spec list_posts(t(), id()) :: [Post.t()]
+  def list_posts(board, topic_id) do
+    board.posts
+    |> Map.values()
+    |> Enum.filter(&(&1.topic_id == topic_id))
+    |> Enum.sort_by(& &1.id)
+  end
+
   defp fetch(records, kind, id) do
     case records do
       %{^id => record} -> {:ok, record}
@@ -75,6 +126,13 @@
     {record, board}
   end
 
+  defp add_post(board, topic, user_id, post) do
+    {post, board} = insert(board, :posts, %{post | topic_id: topic.id, user_id: user_id})
+    topic = %{topic | last_post_id: post.id}
+
+    {post, %{board | topics: Map.put(board.topics, topic.id, topic)}}
+  end
+
   defp ensure_username_free(board, username) do
     wanted = String.downcase(username)
 
```

This is `with` doing its real job. Read `create_topic` from top to bottom: the
forum exists, the author exists, the topic is valid, the post is valid, and only
then is anything stored. If a step fails, its error is what the caller gets.
Without `with`, you'd need four nested `case` expressions.

The order also protects a rule. A topic without an opening post would be a page
with nothing on it, so both parts are checked before either is stored. If a step
fails there's no half-finished state to clean up, because the old board was
never touched and the caller still has it.

## Try it

```elixir iex
iex> alias ElxrBB.Board
iex> {:ok, ada, board} = Board.create_user(Board.new(), %{username: "ada"})
iex> {:ok, forum, board} = Board.create_forum(board, %{name: "Elixir & OTP"})
iex> {:ok, topic, board} = Board.create_topic(board, forum.id, ada.id, %{title: "Why processes?", body: "Because failure is local."})
iex> {:ok, _reply, board} = Board.create_post(board, topic.id, ada.id, %{body: "And cheap."})
iex> topic.slug
"why-processes"
iex> for post <- Board.list_posts(board, topic.id), do: post.body
["Because failure is local.", "And cheap."]
iex> Board.create_post(board, topic.id, 999, %{body: "Boo"})
{:error, {:not_found, :user}}
```

That's a forum.

## Test it

Create `test/elxrbb/board/validation_test.exs`:

```elixir file=test/elxrbb/board/validation_test.exs
defmodule ElxrBB.Board.ValidationTest do
  use ExUnit.Case, async: true

  doctest ElxrBB.Board.Validation

  alias ElxrBB.Board.{Forum, Post, Topic, User}

  test "a record is built from string keys, as a form sends them" do
    assert {:ok, %User{username: "ada"}} = User.new(%{"username" => " ada "})
  end

  test "every problem is reported, not only the first" do
    assert {:error, errors} = User.new(%{username: "a!"})

    assert errors == [
             username: "must be at least 3 characters",
             username: "may only contain letters, digits, _ and -"
           ]
  end

  test "blank text counts as missing" do
    assert User.new(%{username: "   "}) == {:error, [username: "is required"]}
    assert Forum.new(%{}) == {:error, [name: "is required"]}
    assert Topic.new(%{title: nil}) == {:error, [title: "is required"]}
    assert Post.new(%{body: ""}) == {:error, [body: "is required"]}
  end

  test "a value that is not text is an error, not a crash" do
    assert User.new(%{username: 42}) == {:error, [username: "must be text"]}
  end

  test "a username cannot smuggle in a second line" do
    assert {:error, [username: _]} = User.new(%{username: "ada\nadmin"})
  end

  test "a caller cannot choose their own role or id" do
    assert {:ok, user} = User.new(%{"role" => "admin", username: "mallory", id: 1, role: :admin})

    assert user.role == :member
    assert user.id == nil
  end
end
```

And `test/elxrbb/board_test.exs`:

```elixir file=test/elxrbb/board_test.exs
defmodule ElxrBB.BoardTest do
  use ExUnit.Case, async: true

  alias ElxrBB.Board

  setup do
    {:ok, ada, board} = Board.create_user(Board.new(), %{username: "ada"})
    {:ok, forum, board} = Board.create_forum(board, %{name: "Elixir & OTP"})

    %{board: board, ada: ada, forum: forum}
  end

  test "changing a board leaves the original alone", %{board: before} do
    {:ok, _forum, later} = Board.create_forum(before, %{name: "Off topic"})

    assert length(Board.list_forums(before)) == 1
    assert length(Board.list_forums(later)) == 2
  end

  test "usernames are unique whatever their case", %{board: board} do
    assert Board.create_user(board, %{username: "ADA"}) ==
             {:error, [username: "has already been taken"]}
  end

  test "forum names are unique once they become slugs", %{board: board} do
    assert Board.create_forum(board, %{name: "elixir, otp!"}) ==
             {:error, [name: "has already been taken"]}
  end

  describe "create_topic/4" do
    test "stores the topic with its opening post", %{board: board, ada: ada, forum: forum} do
      attrs = %{title: "Why processes?", body: "Because failure is local."}
      assert {:ok, topic, board} = Board.create_topic(board, forum.id, ada.id, attrs)

      assert topic.slug == "why-processes"
      assert [post] = Board.list_posts(board, topic.id)
      assert post.body == "Because failure is local."
      assert post.user_id == ada.id
      assert topic.last_post_id == post.id
      assert Board.fetch_topic(board, topic.id) == {:ok, topic}
    end

    test "refuses a topic with no opening post", %{board: board, ada: ada, forum: forum} do
      assert Board.create_topic(board, forum.id, ada.id, %{title: "Empty"}) ==
               {:error, [body: "is required"]}
    end

    test "needs a real forum and a real author", %{board: board, ada: ada, forum: forum} do
      attrs = %{title: "Hello", body: "World"}

      assert Board.create_topic(board, 999, ada.id, attrs) == {:error, {:not_found, :forum}}
      assert Board.create_topic(board, forum.id, 999, attrs) == {:error, {:not_found, :user}}
    end
  end

  describe "create_post/4" do
    setup %{board: board, ada: ada, forum: forum} do
      {:ok, first, board} =
        Board.create_topic(board, forum.id, ada.id, %{title: "First", body: "1"})

      {:ok, second, board} =
        Board.create_topic(board, forum.id, ada.id, %{title: "Second", body: "2"})

      %{board: board, first: first, second: second}
    end

    test "lists posts oldest first", %{board: board, ada: ada, first: topic} do
      {:ok, _post, board} = Board.create_post(board, topic.id, ada.id, %{body: "reply"})

      assert board |> Board.list_posts(topic.id) |> Enum.map(& &1.body) == ["1", "reply"]
    end

    test "moves the topic to the top of its forum", context do
      %{board: board, ada: ada, forum: forum, first: first, second: second} = context
      assert board |> Board.list_topics(forum.id) |> Enum.map(& &1.id) == [second.id, first.id]

      {:ok, _post, board} = Board.create_post(board, first.id, ada.id, %{body: "bump"})
      assert board |> Board.list_topics(forum.id) |> Enum.map(& &1.id) == [first.id, second.id]
    end

    test "needs a real topic and a real author", %{board: board, ada: ada, first: topic} do
      assert Board.create_post(board, 999, ada.id, %{body: "x"}) == {:error, {:not_found, :topic}}

      assert Board.create_post(board, topic.id, 999, %{body: "x"}) ==
               {:error, {:not_found, :user}}
    end
  end
end
```

`setup` runs before each test and returns a map, and the test matches the parts
it needs in its first line. Each test gets its own board, so no test can upset
another and there's nothing to reset.

```console run
$ mix check
Result: 25 passed (4 doctests, 21 tests)
```

## What is missing

In `iex` you carried `board` from one line to the next yourself. A real forum
has many visitors at once. Suppose two of them reply at the same moment, each
starting from the same board:

```elixir iex
iex> alias ElxrBB.Board
iex> {:ok, ada, board} = Board.create_user(Board.new(), %{username: "ada"})
iex> {:ok, forum, board} = Board.create_forum(board, %{name: "Elixir"})
iex> {:ok, topic, board} = Board.create_topic(board, forum.id, ada.id, %{title: "Hello", body: "First"})
iex> {:ok, _post, one} = Board.create_post(board, topic.id, ada.id, %{body: "From one visitor"})
iex> {:ok, _post, two} = Board.create_post(board, topic.id, ada.id, %{body: "From another"})
iex> {length(Board.list_posts(one, topic.id)), length(Board.list_posts(two, topic.id))}
{2, 2}
```

Now there are two boards. Each has one of the replies, and neither has both.
This is a **race condition**: the result depends on who gets there first, and
someone's work is lost. Something has to own the current board and accept
changes one at a time.

In many web applications that something is the database. On the BEAM you have
another choice: a **process** that stays alive, holds the board and handles one
request at a time. In lesson 3 you'll write one by hand.

## What to take away

- A struct is data, and functions in a module work on it.
- Ordinary failures are returned as `{:error, reason}`. `with` chains the steps
  that can fail.
- `=` matches. `^` compares with a value you already have.
- Values never change. A function that "changes" a board returns a new one.

## Exercises

1. A failed `create_topic` reports a bad title or a missing body, but never
   both. Change it to report both. Which is simpler: changing `with`, or
   checking the two records before it?
2. Add `Board.rename_forum(board, forum_id, name)`. Take care that a forum can
   keep its own name without being told that it's taken.
3. `list_topics` reads every topic on the board to find those in one forum.
   Change the board so that it doesn't have to. What else must you now keep up
   to date?

---

Next: [Lesson 3, "Processes hold state"](03-processes-hold-state.md).
