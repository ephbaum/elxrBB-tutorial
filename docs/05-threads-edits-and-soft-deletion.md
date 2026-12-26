# Lesson 5: Threads, edits and soft deletion

A forum is a conversation, and conversations are untidy. People answer each other
rather than the topic, notice a typing mistake after posting, and take things back.

In this lesson you add all three. You'll also use **recursion** to turn a flat
list of posts into a tree, and match on data to decide who may change what.

Start in the project from [lesson 4](04-supervision-and-ets.md).

## What should deleting do?

Suppose Ada writes a post, Bob answers it, and Ada deletes hers. You could do
one of three things:

1. Remove Ada's post and Bob's answer with it. Bob did nothing wrong, and his
   words are gone.
2. Remove only Ada's post. Bob's answer now points at something that doesn't
   exist, so the page has nowhere to put it.
3. Keep Ada's post but mark it as deleted. The page shows "this post was
   deleted", with Bob's answer below it.

This tutorial takes the third way, which is called **soft deletion**. The text
stays in the store, because a moderator may need to see what was said, but it
must never reach a reader.

Replace `lib/elxrbb/board/post.ex`:

```elixir file=lib/elxrbb/board/post.ex
defmodule ElxrBB.Board.Post do
  @moduledoc """
  One message in a topic.

  `:parent_id` is the post that this one answers, or `nil` if it answers the topic.
  A deleted post stays on the board with `:deleted_at` set, so that the replies to
  it still have a place.
  """

  alias ElxrBB.Board.Validation

  @enforce_keys [:body]
  defstruct [
    :id,
    :topic_id,
    :user_id,
    :parent_id,
    :body,
    :inserted_at,
    :edited_at,
    :deleted_at
  ]

  @type t :: %__MODULE__{
          id: pos_integer() | nil,
          topic_id: pos_integer() | nil,
          user_id: pos_integer() | nil,
          parent_id: pos_integer() | nil,
          body: String.t() | nil,
          inserted_at: DateTime.t() | nil,
          edited_at: DateTime.t() | nil,
          deleted_at: DateTime.t() | nil
        }

  @doc "Validates `attrs` and builds a post."
  @spec new(map()) :: {:ok, t()} | {:error, Validation.errors()}
  def new(attrs) do
    with {:ok, attrs} <- validate(attrs, [:body, :parent_id]) do
      {:ok, struct!(__MODULE__, attrs)}
    end
  end

  @doc "Validates `attrs` and changes the body. Nothing else can be edited."
  @spec edit(t(), map()) :: {:ok, t()} | {:error, Validation.errors()}
  def edit(post, attrs) do
    with {:ok, attrs} <- validate(attrs, [:body]) do
      {:ok, %{post | body: attrs.body, edited_at: DateTime.utc_now()}}
    end
  end

  @doc "Marks the post as deleted. The text is kept, for moderators."
  @spec delete(t()) :: t()
  def delete(post), do: %{post | deleted_at: DateTime.utc_now()}

  @doc "Returns the post as readers may see it: a deleted one has no text."
  @spec redact(t()) :: t()
  def redact(%__MODULE__{deleted_at: nil} = post), do: post
  def redact(post), do: %{post | body: nil}

  defp validate(attrs, fields) do
    attrs = Validation.take(attrs, fields)

    errors =
      Validation.required(attrs, :body) ++
        Validation.length(attrs, :body, 1..20_000)

    Validation.check(errors, attrs)
  end
end
```

Three things here are new.

**Each action accepts its own fields.** `new` takes a body and a parent. `edit`
takes only a body, so nobody can use the edit form to move their post under a
different one.

**`redact` hides the text of a deleted post.** Its first clause is a pattern
with two parts. `%__MODULE__{deleted_at: nil} = post` checks that the value is a
post that hasn't been deleted, and also names the whole of it `post`. A `=` in a
function's arguments lets you look inside a value and keep all of it.

**Times rather than flags.** `deleted_at` could have been `deleted: true`. A
time tells you the same thing, and when it happened too.

## The rules

Now edit `lib/elxrbb/board.ex`:

```diff file=lib/elxrbb/board.ex
@@ -15,7 +15,7 @@
   defstruct next_id: 1, users: %{}, forums: %{}, topics: %{}, posts: %{}, changes: %{}
 
   @type id :: pos_integer()
-  @type kind :: :user | :forum | :topic
+  @type kind :: :user | :forum | :topic | :post
   @type t :: %__MODULE__{
           next_id: id(),
           users: %{id() => User.t()},
@@ -26,6 +26,7 @@
         }
   @type board_record :: User.t() | Forum.t() | Topic.t() | Post.t()
   @type not_found :: {:error, {:not_found, kind()}}
+  @type not_allowed :: {:error, :not_allowed}
   @type invalid :: {:error, Validation.errors()}
 
   @doc "Returns an empty board."
@@ -82,17 +83,44 @@
     end
   end
 
-  @doc "Replies to a topic."
+  @doc """
+  Replies to a topic.
+
+  To answer another post, pass its id as `:parent_id`. It has to be in the same
+  topic and not deleted.
+  """
   @spec create_post(t(), id(), id(), map()) :: {:ok, Post.t(), t()} | invalid() | not_found()
   def create_post(board, topic_id, user_id, attrs) do
     with {:ok, topic} <- fetch_topic(board, topic_id),
          {:ok, _user} <- fetch_user(board, user_id),
-         {:ok, post} <- Post.new(attrs) do
+         {:ok, post} <- Post.new(attrs),
+         :ok <- ensure_parent(board, topic_id, post.parent_id) do
       {post, board} = add_post(board, topic, user_id, post)
       {:ok, post, board}
     end
   end
 
+  @doc "Changes the text of a post. Only its author may do this."
+  @spec edit_post(t(), id(), id(), map()) ::
+          {:ok, Post.t(), t()} | invalid() | not_found() | not_allowed()
+  def edit_post(board, post_id, user_id, attrs) do
+    with {:ok, post} <- fetch_live_post(board, post_id),
+         :ok <- ensure_author(post, user_id),
+         {:ok, post} <- Post.edit(post, attrs) do
+      {:ok, post, put(board, post)}
+    end
+  end
+
+  @doc "Deletes a post, leaving its place in the topic. Only its author may do this."
+  @spec delete_post(t(), id(), id()) :: {:ok, Post.t(), t()} | not_found() | not_allowed()
+  def delete_post(board, post_id, user_id) do
+    with {:ok, post} <- fetch_live_post(board, post_id),
+         :ok <- ensure_author(post, user_id) do
+      post = Post.delete(post)
+      {:ok, Post.redact(post), put(board, post)}
+    end
+  end
+
   @spec fetch_user(t(), id()) :: {:ok, User.t()} | not_found()
   def fetch_user(board, id), do: fetch(board.users, :user, id)
 
@@ -102,6 +130,12 @@
   @spec fetch_topic(t(), id()) :: {:ok, Topic.t()} | not_found()
   def fetch_topic(board, id), do: fetch(board.topics, :topic, id)
 
+  @doc "Finds a post. A deleted one is found, but has no text."
+  @spec fetch_post(t(), id()) :: {:ok, Post.t()} | not_found()
+  def fetch_post(board, id) do
+    with {:ok, post} <- fetch(board.posts, :post, id), do: {:ok, Post.redact(post)}
+  end
+
   @doc "Lists forums, oldest first."
   @spec list_forums(t()) :: [Forum.t()]
   def list_forums(board) do
@@ -121,15 +155,19 @@
   @spec sort_topics([Topic.t()]) :: [Topic.t()]
   def sort_topics(topics), do: Enum.sort_by(topics, & &1.last_post_id, :desc)
 
-  @doc "Lists a topic's posts, oldest first."
+  @doc "Lists a topic's posts, oldest first. Deleted ones have no text."
   @spec list_posts(t(), id()) :: [Post.t()]
   def list_posts(board, topic_id) do
     board.posts
     |> Map.values()
     |> Enum.filter(&(&1.topic_id == topic_id))
-    |> Enum.sort_by(& &1.id)
+    |> present_posts()
   end
 
+  @doc "Puts the oldest post first, and hides the text of deleted ones."
+  @spec present_posts([Post.t()]) :: [Post.t()]
+  def present_posts(posts), do: posts |> Enum.sort_by(& &1.id) |> Enum.map(&Post.redact/1)
+
   defp fetch(records, kind, id) do
     case records do
       %{^id => record} -> {:ok, record}
@@ -159,6 +197,25 @@
     {post, put(board, %{topic | last_post_id: post.id})}
   end
 
+  defp fetch_live_post(board, id) do
+    case fetch(board.posts, :post, id) do
+      {:ok, %Post{deleted_at: nil} = post} -> {:ok, post}
+      _ -> {:error, {:not_found, :post}}
+    end
+  end
+
+  defp ensure_author(%Post{user_id: id}, id), do: :ok
+  defp ensure_author(_post, _user_id), do: {:error, :not_allowed}
+
+  defp ensure_parent(_board, _topic_id, nil), do: :ok
+
+  defp ensure_parent(board, topic_id, parent_id) do
+    case fetch_live_post(board, parent_id) do
+      {:ok, %Post{topic_id: ^topic_id}} -> :ok
+      _ -> {:error, [parent_id: "is not a post in this topic"]}
+    end
+  end
+
   defp ensure_username_free(board, username) do
     wanted = String.downcase(username)
 
```

The most important rule here is one line long:

```elixir excerpt=lib/elxrbb/board.ex
defp ensure_author(%Post{user_id: id}, id), do: :ok
defp ensure_author(_post, _user_id), do: {:error, :not_allowed}
```

`id` appears twice in the first clause. When a name is used more than once in a
pattern, every use has to be the same value, so this clause fits only when the
post's author **is** the user who is asking. Everyone else gets the second
clause. Where you might reach for an `if`, or for a subclass with an overridden
method, Elixir picks a clause by matching on the data.

The shape is worth copying in your own code. The rule says who **is** allowed,
and refuses anything that it didn't expect.

`ensure_parent` holds a second rule, and it's quieter. It checks that the parent
is in the same topic:

```elixir excerpt=lib/elxrbb/board.ex
{:ok, %Post{topic_id: ^topic_id}} -> :ok
```

The parent's id comes from a form, and whoever sends a form can change it.
Without this check, a reply could belong to one topic and point into another,
and it would never appear on either page. The pin makes the pattern compare with
the `topic_id` that was passed in.

`present_posts` is the single place where posts are made ready for readers. The
board and the server both use it, so neither can forget to hide a deleted text.
In `Enum.map(&Post.redact/1)`, the `&` refers to an existing function by its
name and arity, so that you can pass it along like any other value.

Next, the server. Edit `lib/elxrbb/board/server.ex`:

```diff file=lib/elxrbb/board/server.ex
@@ -46,6 +46,18 @@
     GenServer.call(name, {:create_post, topic_id, user_id, attrs})
   end
 
+  @spec edit_post(name(), Board.id(), Board.id(), map()) ::
+          {:ok, Post.t()} | Board.invalid() | Board.not_found() | Board.not_allowed()
+  def edit_post(name, post_id, user_id, attrs) when is_map(attrs) do
+    GenServer.call(name, {:edit_post, post_id, user_id, attrs})
+  end
+
+  @spec delete_post(name(), Board.id(), Board.id()) ::
+          {:ok, Post.t()} | Board.not_found() | Board.not_allowed()
+  def delete_post(name, post_id, user_id) do
+    GenServer.call(name, {:delete_post, post_id, user_id})
+  end
+
   ## Reading: these also run in the process that asks, and skip the server.
 
   @spec fetch_user(name(), Board.id()) :: {:ok, User.t()} | Board.not_found()
@@ -57,6 +69,12 @@
   @spec fetch_topic(name(), Board.id()) :: {:ok, Topic.t()} | Board.not_found()
   def fetch_topic(name, id), do: fetch(name, Topic, :topic, id)
 
+  @doc "Finds a post. A deleted one is found, but has no text."
+  @spec fetch_post(name(), Board.id()) :: {:ok, Post.t()} | Board.not_found()
+  def fetch_post(name, id) do
+    with {:ok, post} <- fetch(name, Post, :post, id), do: {:ok, Post.redact(post)}
+  end
+
   @doc "Lists forums, oldest first."
   @spec list_forums(name()) :: [Forum.t()]
   def list_forums(name) do
@@ -69,10 +87,10 @@
     name |> Store.list(Topic, %{forum_id: forum_id}) |> Board.sort_topics()
   end
 
-  @doc "Lists a topic's posts, oldest first."
+  @doc "Lists a topic's posts, oldest first. Deleted ones have no text."
   @spec list_posts(name(), Board.id()) :: [Post.t()]
   def list_posts(name, topic_id) do
-    name |> Store.list(Post, %{topic_id: topic_id}) |> Enum.sort_by(& &1.id)
+    name |> Store.list(Post, %{topic_id: topic_id}) |> Board.present_posts()
   end
 
   defp fetch(name, module, kind, id) do
@@ -105,6 +123,14 @@
     state.board |> Board.create_post(topic_id, user_id, attrs) |> keep(state)
   end
 
+  def handle_call({:edit_post, post_id, user_id, attrs}, _from, state) do
+    state.board |> Board.edit_post(post_id, user_id, attrs) |> keep(state)
+  end
+
+  def handle_call({:delete_post, post_id, user_id}, _from, state) do
+    state.board |> Board.delete_post(post_id, user_id) |> keep(state)
+  end
+
   # A change that worked is saved before the caller hears about it, so the caller
   # can read it straight away. One that failed leaves everything alone.
   defp keep({:ok, record, board}, state) do
```

There's nothing here about saving. The board started to note its own changes in
lesson 4, so edits and deletions reach the table without any new code.

## From a list to a tree

The posts are still a flat list, and each has a `parent_id`, but a page needs
them nested. A **thread** is a post together with its replies, and each reply is
a thread too. That definition mentions itself, and so will the code.

Create `lib/elxrbb/board/thread.ex`:

```elixir file=lib/elxrbb/board/thread.ex
defmodule ElxrBB.Board.Thread do
  @moduledoc """
  Arranges a topic's posts by who answered whom.

  The posts are stored as a flat list, each with the id of its parent. A thread is a
  post together with the threads that answer it.
  """

  alias ElxrBB.Board.Post

  @type t :: %{post: Post.t(), replies: [t()]}

  @doc "Turns a list of posts into threads, oldest first at every level."
  @spec build([Post.t()]) :: [t()]
  def build(posts) do
    posts
    |> Enum.sort_by(& &1.id)
    |> Enum.group_by(& &1.parent_id)
    |> replies_to(nil)
  end

  defp replies_to(by_parent, id) do
    for post <- Map.get(by_parent, id, []) do
      %{post: post, replies: replies_to(by_parent, post.id)}
    end
  end

  @doc "Turns threads into `{post, depth}` pairs, in the order a page shows them."
  @spec flatten([t()], non_neg_integer()) :: [{Post.t(), non_neg_integer()}]
  def flatten(threads, depth \\ 0) do
    Enum.flat_map(threads, fn thread ->
      [{thread.post, depth} | flatten(thread.replies, depth + 1)]
    end)
  end

  @doc "Counts the posts that have not been deleted."
  @spec count([t()]) :: non_neg_integer()
  def count([]), do: 0

  def count([%{post: %Post{deleted_at: nil}} = thread | rest]) do
    1 + count(thread.replies) + count(rest)
  end

  def count([thread | rest]), do: count(thread.replies) + count(rest)
end
```

### Recursion

Elixir has no `while` loop. That kind of loop works by changing a value until
some condition is met, and values here never change. Instead, a function handles
one piece and calls itself for the rest. This is **recursion**, and you already
used it in lesson 3, where `loop` called itself with a new board.

Most of the time a function in `Enum` does it for you, but it helps to see it
done by hand once. `count` is the place to look.

A list in Elixir is a chain: a first element, the **head**, and another list, the
**tail**. The pattern `[head | tail]` takes it apart:

```elixir iex
iex> [head | tail] = [1, 2, 3]
iex> head
1
iex> tail
[2, 3]
iex> [0 | tail]
[0, 2, 3]
```

`count` has one clause for each case that can occur:

- An empty list holds no posts. This is where the recursion stops.
- The first thread has a post that isn't deleted. Count 1, plus its replies,
  plus the rest of the list.
- The first thread has a deleted post. Count its replies and the rest.

The order matters. The third clause fits any thread, so it has to come after the
second.

### Building the tree

`build` first groups the posts by parent, which gives a map from each parent's id
to the posts that answer it. The posts that answer nobody are under `nil`. Then
`replies_to` starts at `nil`, and for every post it finds there, asks the same
question again: who answered this one?

It would be simpler to search the whole list for the replies to each post. With
1,000 posts, though, that means 1,000 searches through 1,000 posts, while
grouping reads the list once.

`flatten` goes back to a list, but now in reading order and with each post's
depth, so a page can print it from top to bottom and use the depth as an indent.

## Try it

Restart `iex -S mix`, because records that are already in the table don't have
the new fields.

```elixir iex
iex> alias ElxrBB.Board.{Server, Thread}
iex> {:ok, ada} = Server.create_user(:board, %{username: "ada"})
iex> {:ok, bob} = Server.create_user(:board, %{username: "bob"})
iex> {:ok, forum} = Server.create_forum(:board, %{name: "Elixir"})
iex> {:ok, topic} = Server.create_topic(:board, forum.id, ada.id, %{title: "Tabs?", body: "Tabs or spaces?"})
iex> {:ok, tabs} = Server.create_post(:board, topic.id, ada.id, %{body: "Tabs, obviously."})
iex> {:ok, _} = Server.create_post(:board, topic.id, bob.id, %{body: "mix format uses spaces.", parent_id: tabs.id})
iex> {:ok, _} = Server.create_post(:board, topic.id, bob.id, %{body: "Next question?"})
iex> Server.delete_post(:board, tabs.id, bob.id)
{:error, :not_allowed}
iex> {:ok, _} = Server.delete_post(:board, tabs.id, ada.id)
iex> threads = :board |> Server.list_posts(topic.id) |> Thread.build()
iex> for {post, depth} <- Thread.flatten(threads) do
...>   String.duplicate("  ", depth) <> (post.body || "(deleted)")
...> end
["Tabs or spaces?", "(deleted)", "  mix format uses spaces.", "Next question?"]
iex> Thread.count(threads)
3
```

Bob's answer is still where he put it.

`<>` joins two strings, and `||` gives the value on its right when the one on its left
is `nil` or `false`.

## Test it

Create `test/elxrbb/board/thread_test.exs`. The posts are in the wrong order on
purpose, because `build` promises to sort them:

```elixir file=test/elxrbb/board/thread_test.exs
defmodule ElxrBB.Board.ThreadTest do
  use ExUnit.Case, async: true

  alias ElxrBB.Board.{Post, Thread}

  # 1
  # ├── 2 (deleted)
  # │   └── 4
  # └── 5
  # 3
  setup do
    %{
      posts: [
        %Post{id: 5, parent_id: 1, body: "five"},
        %Post{id: 4, parent_id: 2, body: "four"},
        %Post{id: 3, body: "three"},
        %Post{id: 2, parent_id: 1, body: nil, deleted_at: ~U[2026-01-01 00:00:00Z]},
        %Post{id: 1, body: "one"}
      ]
    }
  end

  test "puts each reply under the post that it answers", %{posts: posts} do
    assert [%{post: %{id: 1}, replies: [two, five]}, %{post: %{id: 3}, replies: []}] =
             Thread.build(posts)

    assert %{post: %{id: 2}, replies: [%{post: %{id: 4}}]} = two
    assert %{post: %{id: 5}, replies: []} = five
  end

  test "lists threads in reading order, with their depth", %{posts: posts} do
    order = for {post, depth} <- posts |> Thread.build() |> Thread.flatten(), do: {post.id, depth}

    assert order == [{1, 0}, {2, 1}, {4, 2}, {5, 1}, {3, 0}]
  end

  test "counts the posts that are not deleted", %{posts: posts} do
    assert posts |> Thread.build() |> Thread.count() == 4
    assert Thread.count([]) == 0
  end
end
```

`Thread` works on plain structs, so this test needs no board, no server and no
table.

Edit `test/elxrbb/board_test.exs`:

```diff file=test/elxrbb/board_test.exs
@@ -96,4 +96,74 @@
                {:error, {:not_found, :user}}
     end
   end
+
+  describe "threads, edits and deletion" do
+    setup %{board: board, ada: ada, forum: forum} do
+      {:ok, bob, board} = Board.create_user(board, %{username: "bob"})
+
+      {:ok, topic, board} =
+        Board.create_topic(board, forum.id, ada.id, %{title: "Hello", body: "First"})
+
+      {:ok, other, board} =
+        Board.create_topic(board, forum.id, ada.id, %{title: "Other", body: "Elsewhere"})
+
+      [post] = Board.list_posts(board, topic.id)
+      %{board: board, bob: bob, topic: topic, other: other, post: post}
+    end
+
+    test "a reply can answer a post in the same topic only", context do
+      %{board: board, bob: bob, topic: topic, other: other, post: post} = context
+      attrs = %{body: "I agree", parent_id: post.id}
+
+      assert {:ok, reply, _board} = Board.create_post(board, topic.id, bob.id, attrs)
+      assert reply.parent_id == post.id
+
+      assert Board.create_post(board, other.id, bob.id, attrs) ==
+               {:error, [parent_id: "is not a post in this topic"]}
+    end
+
+    test "an author can edit the text and nothing else", context do
+      %{board: board, ada: ada, topic: topic, post: post} = context
+      attrs = %{body: "First!", user_id: 999, topic_id: 999, parent_id: 999}
+
+      assert {:ok, edited, board} = Board.edit_post(board, post.id, ada.id, attrs)
+      assert edited == %{post | body: "First!", edited_at: edited.edited_at}
+      assert %DateTime{} = edited.edited_at
+      assert Board.list_posts(board, topic.id) == [edited]
+
+      assert Board.edit_post(board, post.id, ada.id, %{body: " "}) ==
+               {:error, [body: "is required"]}
+    end
+
+    test "nobody can edit or delete another person's post", context do
+      %{board: board, bob: bob, post: post} = context
+
+      assert Board.edit_post(board, post.id, bob.id, %{body: "Ha"}) == {:error, :not_allowed}
+      assert Board.delete_post(board, post.id, bob.id) == {:error, :not_allowed}
+    end
+
+    test "a deleted post keeps its place but not its text", context do
+      %{board: board, ada: ada, bob: bob, topic: topic, post: post} = context
+
+      {:ok, reply, board} =
+        Board.create_post(board, topic.id, bob.id, %{body: "Why?", parent_id: post.id})
+
+      assert {:ok, %{body: nil}, board} = Board.delete_post(board, post.id, ada.id)
+      assert [%{body: nil, deleted_at: %DateTime{}}, ^reply] = Board.list_posts(board, topic.id)
+      assert {:ok, %{body: nil}} = Board.fetch_post(board, post.id)
+    end
+
+    test "a deleted post cannot be edited, deleted again or answered", context do
+      %{board: board, ada: ada, topic: topic, post: post} = context
+      {:ok, _post, board} = Board.delete_post(board, post.id, ada.id)
+
+      assert Board.edit_post(board, post.id, ada.id, %{body: "x"}) ==
+               {:error, {:not_found, :post}}
+
+      assert Board.delete_post(board, post.id, ada.id) == {:error, {:not_found, :post}}
+
+      assert {:error, [parent_id: _]} =
+               Board.create_post(board, topic.id, ada.id, %{body: "x", parent_id: post.id})
+    end
+  end
 end
```

Most of these tests try to do something that isn't allowed. A rule that protects
people needs a test in which someone tries to break it.

Then add one test for the whole path in `test/elxrbb/board/server_test.exs`:

```diff file=test/elxrbb/board/server_test.exs
@@ -56,6 +56,19 @@
     :sys.resume(server)
   end
 
+  test "edits and deletions reach the readers", context do
+    %{server: server, ada: ada, topic: topic} = context
+    [post] = Server.list_posts(server, topic.id)
+
+    {:ok, edited} = Server.edit_post(server, post.id, ada.id, %{body: "Second thoughts"})
+    assert Server.fetch_post(server, post.id) == {:ok, edited}
+
+    {:ok, deleted} = Server.delete_post(server, post.id, ada.id)
+    assert deleted.body == nil
+    assert Server.fetch_post(server, post.id) == {:ok, deleted}
+    assert Server.list_posts(server, topic.id) == [deleted]
+  end
+
   test "replies sent at the same moment are all kept", context do
     %{server: server, ada: ada, topic: topic} = context
 
```

```console run
$ mix check
Result: 42 passed (4 doctests, 38 tests)
```

## What is missing

Anyone can now call `Server.delete_post(:board, post_id, user_id)` with somebody
else's `user_id`. The board has to trust the caller to say who is asking,
because it knows nothing about passwords. In lesson 12, accounts will make sure
that the id is really theirs.

There's a more pressing gap. When Bob replies, Ada's page doesn't know, and
she'd have to keep asking whether anything is new. In lesson 6 the board will
say what happened, and anyone who's interested can listen.

## What to take away

- Recursion needs a clause that stops and a clause that handles one piece and
  passes on the rest.
- `[head | tail]` takes a list apart.
- A name used twice in a pattern must have the same value both times.
- Write rules that say who is allowed, and refuse everyone else.
- Deleting a post shouldn't damage the posts of other people.

## Exercises

1. A deleted post that nobody answered leaves a "(deleted)" line that helps nobody.
   Write `Thread.prune/1` to drop those. What about a deleted post whose only reply
   is also deleted?
2. Write `Thread.depth/1`, which returns how deep the deepest reply is.
3. Let people edit a post for only 15 minutes after writing it. How will you test
   that without waiting for 15 minutes?

---

Next: [Lesson 6, "Events"](06-events.md).
