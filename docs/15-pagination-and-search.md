# Lesson 15: Pagination and search

So far the forum has a handful of posts, and everything is fast when there is not much
of it. In this lesson you give it 220,000 posts and see what breaks. Then you show long
lists one page at a time, and add a search.

Start in the project from [lesson 14](14-roles-and-moderation.md).

## Make it slow first

You cannot fix a slow page that you have never seen. Create `priv/repo/many_posts.exs`:

```elixir file=priv/repo/many_posts.exs
# Fills the development database, to see how the forum behaves when it is large:
# 10,000 topics with 20 posts each, and one topic with 20,000 posts.
#
#     mix run priv/repo/many_posts.exs
#
import Ecto.Query

alias ElxrBB.{Board, Repo}

now = System.os_time(:second)
{:ok, user} = Board.create_user(%{username: "robot#{now}"})
{:ok, forum} = Board.create_forum(%{name: "Large #{now}"})

Repo.transact(
  fn ->
    Repo.query!(
      """
      INSERT INTO topics (forum_id, user_id, title, slug, inserted_at)
      SELECT $1, $2, 'Generated topic ' || n, 'generated-topic-' || n, now()
      FROM generate_series(0, 10000) n
      """,
      [forum.id, user.id]
    )

    Repo.query!(
      """
      INSERT INTO posts (topic_id, user_id, body, inserted_at)
      SELECT t.id, $2, 'Post ' || n || ' about ' ||
             (ARRAY['processes', 'supervisors', 'messages', 'timers'])[1 + n % 4] ||
             ' and the number ' || md5(t.id || '-' || n), now()
      FROM topics t,
           generate_series(1, CASE WHEN t.slug = 'generated-topic-0' THEN 20000 ELSE 20 END) n
      WHERE t.forum_id = $1
      """,
      [forum.id, user.id]
    )

    Repo.query!(
      """
      UPDATE topics t SET last_post_id = p.last, post_count = p.count
      FROM (SELECT topic_id, max(id) AS last, count(*) AS count FROM posts GROUP BY topic_id) p
      WHERE p.topic_id = t.id AND t.forum_id = $1
      """,
      [forum.id]
    )

    {:ok, forum}
  end,
  timeout: :infinity
)

Repo.query!("ANALYZE", [], timeout: :infinity)

id = Repo.one!(from t in Board.Topic, where: t.forum_id == ^forum.id, select: min(t.id))
IO.puts("The large topic is at http://localhost:4000/topics/#{id}")
```

This is SQL and not a loop over `Board.create_post`, because PostgreSQL can make all
these rows in a few seconds by itself. It skips the checks and the events, so it is
only for a database that you can throw away.

```console
$ mix run priv/repo/many_posts.exs
$ iex -S mix phx.server
```

Open the large topic. On the machine where this was written, that page was 8.8 MB of
HTML and took 0.8 seconds. That is for one visitor. The process behind the page also
keeps all 20,000 posts in memory, and does all of the work again whenever somebody
replies.

## Which page?

The usual way to cut a list into pages is to number them. In SQL, page 7 is "skip 180
rows, then give me 30". That has two problems:

- **It gets slower as you go.** PostgreSQL has to find the 180 rows before it can skip
  them. On page 300 that is almost all of the work.
- **The list moves.** If a topic goes to the top while you read page 1, everything
  else moves down by one. The last topic of page 1 is now also the first of page 2.

**Keyset pagination** does not count. It says "give me 30 topics that come after this
one". An index can jump straight to that place, and it does not matter what happened
further up. The price is that there is no link to page 7, only to the next page. In a
forum few people will miss it.

For topics that is easy. They are sorted by `last_post_id`, so the next page is
whatever has a smaller one.

## The order of a conversation

Posts are harder. They are shown as threads, and a reply that was written today may
belong below the second post. So "the next 50 by id" would give you 50 replies whose
parents are somewhere else.

You need the order in which people read them, and it has to be something that an index
can sort. The trick is to give each post its **path**: the ids of all posts above it,
followed by its own.

```text
1        [1]
├── 2    [1, 2]
│   └── 4   [1, 2, 4]
└── 5    [1, 5]
3        [3]
```

PostgreSQL compares arrays like a dictionary compares words: first item by first item,
and a shorter one comes before a longer one that starts the same way. Sort by path, and
you get 1, 2, 4, 5, 3. That is exactly what a reader sees from top to bottom.

Create `priv/repo/migrations/20260106000000_add_paths_and_search.exs`:

```elixir file=priv/repo/migrations/20260106000000_add_paths_and_search.exs
defmodule ElxrBB.Repo.Migrations.AddPathsAndSearch do
  use Ecto.Migration

  def up do
    alter table(:posts) do
      add :ancestors, {:array, :bigint}, null: false, default: []
    end

    # Existing replies get their place from the post that they answer.
    execute """
    WITH RECURSIVE placed AS (
      SELECT id, ancestors FROM posts WHERE parent_id IS NULL
      UNION ALL
      SELECT reply.id,
             CASE WHEN cardinality(parent.ancestors) < 8
                  THEN parent.ancestors || parent.id
                  ELSE parent.ancestors
             END
      FROM posts reply JOIN placed parent ON reply.parent_id = parent.id
    )
    UPDATE posts SET ancestors = placed.ancestors FROM placed WHERE posts.id = placed.id
    """

    # PostgreSQL works these columns out by itself, and keeps them right.
    execute """
    ALTER TABLE posts
      ADD path bigint[] NOT NULL GENERATED ALWAYS AS (ancestors || id) STORED,
      ADD search tsvector NOT NULL
        GENERATED ALWAYS AS (to_tsvector('english', body)) STORED
    """

    execute """
    ALTER TABLE topics
      ADD search tsvector NOT NULL
        GENERATED ALWAYS AS (to_tsvector('english', title)) STORED
    """

    # With more statistics, PostgreSQL knows which words are rare.
    execute "ALTER TABLE posts ALTER search SET STATISTICS 1000"

    create index(:posts, [:topic_id, :path])
    create index(:posts, [:search], using: :gin, where: "deleted_at IS NULL")
    create index(:topics, [:search], using: :gin)
    execute "ANALYZE posts"
  end

  def down do
    alter table(:topics), do: remove(:search)

    alter table(:posts) do
      remove :search
      remove :path
      remove :ancestors
    end
  end
end
```

- A **generated column** is worked out by the database from other columns. You cannot
  write to it, so it cannot be wrong.
- `WITH RECURSIVE` starts with the posts that answer nobody, then finds the replies to
  those, then the replies to the replies, until there are none left.
- Paths stop growing after 8 levels. A phone has no room for more, and an index does
  not accept values of any length. A deeper reply goes next to the post that it
  answers.
- `search` is for the second half of this lesson.

These changes rewrite the whole table, and nobody can post in the meantime. With 220,000
posts that is a matter of seconds. With 200 million you would add the columns in small
steps.

Edit `lib/elxrbb/board/post.ex`:

```diff file=lib/elxrbb/board/post.ex
@@ -5,6 +5,10 @@
   `:parent_id` is the post that this one answers, or `nil` if it answers the topic.
   A deleted post stays on the board with `:deleted_at` set, so that the replies to
   it still have a place.
+
+  `:ancestors` holds the ids of the posts above this one, from the top. With its own
+  id at the end it is the `path`, and posts that are sorted by path are in the order
+  in which people read them. Replies stop moving to the right after 8 levels.
   """
 
   use Ecto.Schema
@@ -19,6 +23,10 @@
     belongs_to :user, ElxrBB.Board.User
     belongs_to :parent, __MODULE__
     field :body, :string
+    field :ancestors, {:array, :integer}, default: []
+    # PostgreSQL fills these in. They are for queries, and are not loaded.
+    field :path, {:array, :integer}, load_in_query: false, writable: :never
+    field :search, :string, load_in_query: false, writable: :never
     field :edited_at, :utc_datetime_usec
     field :deleted_at, :utc_datetime_usec
     belongs_to :deleted_by, ElxrBB.Board.User
@@ -34,6 +42,22 @@
     |> foreign_key_constraint(:parent_id, message: "is not a post in this topic")
   end
 
+  @max_depth 8
+
+  @doc "Puts a new post below the one that it answers."
+  @spec put_under(Ecto.Changeset.t(), t()) :: Ecto.Changeset.t()
+  def put_under(changeset, parent) do
+    ancestors =
+      if length(parent.ancestors) < @max_depth,
+        do: path(parent),
+        else: parent.ancestors
+
+    put_change(changeset, :ancestors, ancestors)
+  end
+
+  @spec path(t()) :: [pos_integer()]
+  def path(post), do: post.ancestors ++ [post.id]
+
   @doc "Checks `attrs` for a change to the body. Nothing else can be edited."
   @spec edit(t(), map()) :: Ecto.Changeset.t()
   def edit(post, attrs) do
```

Edit `lib/elxrbb/board/topic.ex`:

```diff file=lib/elxrbb/board/topic.ex
@@ -24,6 +24,7 @@
     field :post_count, :integer, default: 0
     field :view_count, :integer, default: 0
     field :locked_at, :utc_datetime_usec
+    field :search, :string, load_in_query: false, writable: :never
     timestamps(type: :utc_datetime_usec, updated_at: false)
   end
 
```

`load_in_query: false` keeps the two columns out of ordinary results. Elixir has no use
for them, and `:string` is only a stand-in for a type that Ecto does not know.

Edit `lib/elxrbb/board.ex`:

```diff file=lib/elxrbb/board.ex
@@ -119,7 +119,7 @@
     changeset =
       %Post{topic_id: topic.id, user_id: user.id}
       |> Post.changeset(attrs)
-      |> validate_parent(topic.id)
+      |> put_parent(topic.id)
 
     with {:ok, post} <- Repo.insert(changeset),
          {1, _} <- Repo.update_all(count_post(topic, user, post), []) do
@@ -139,12 +139,16 @@
       ]
   end
 
-  defp validate_parent(changeset, topic_id) do
-    Changeset.validate_change(changeset, :parent_id, fn :parent_id, id ->
-      live = from p in Post, where: p.topic_id == ^topic_id and is_nil(p.deleted_at)
+  defp put_parent(changeset, topic_id) do
+    live = from p in Post, where: p.topic_id == ^topic_id and is_nil(p.deleted_at)
 
-      if Repo.get(live, id), do: [], else: [parent_id: "is not a post in this topic"]
-    end)
+    with id when id != nil <- Changeset.get_change(changeset, :parent_id),
+         nil <- Repo.get(live, id) do
+      Changeset.add_error(changeset, :parent_id, "is not a post in this topic")
+    else
+      nil -> changeset
+      parent -> Post.put_under(changeset, parent)
+    end
   end
 
   @doc "Changes the text of a post. Only its author may do this."
@@ -314,25 +318,94 @@
   @spec list_forums() :: [Forum.t()]
   def list_forums, do: Repo.all(from f in Forum, order_by: f.id)
 
-  @doc "Lists a forum's topics with their authors, the most recently posted in first."
-  @spec list_topics(id()) :: [Topic.t()]
-  def list_topics(forum_id) do
-    Repo.all(
-      from t in Topic,
-        where: t.forum_id == ^forum_id,
-        order_by: [desc: t.last_post_id],
-        preload: :user
-    )
+  @topics_per_page 30
+  @posts_per_page 50
+
+  @doc """
+  Lists a page of a forum's topics with their authors, the most recently posted in first.
+
+  The first page needs nothing else. For the next one, pass the `:last_post_id` of the
+  last topic as `:before`.
+  """
+  @spec list_topics(id(), before: id() | nil) :: [Topic.t()]
+  def list_topics(forum_id, opts \\ []) do
+    forum_id
+    |> topics_before(opts[:before])
+    |> order_by(desc: :last_post_id)
+    |> limit(@topics_per_page)
+    |> preload(:user)
+    |> Repo.all()
+  end
+
+  @doc "Says where the page after `topics` starts, or returns `nil` if there is none."
+  @spec next_topics(id(), [Topic.t()]) :: id() | nil
+  def next_topics(_forum_id, []), do: nil
+
+  def next_topics(forum_id, topics) do
+    last = List.last(topics).last_post_id
+    if forum_id |> topics_before(last) |> Repo.exists?(), do: last
   end
 
-  @doc "Lists a topic's posts with their authors, oldest first. Deleted ones have no text."
-  @spec list_posts(id()) :: [Post.t()]
-  def list_posts(topic_id) do
-    from(p in Post, where: p.topic_id == ^topic_id, order_by: p.id, preload: :user)
+  defp topics_before(forum_id, nil), do: from(t in Topic, where: t.forum_id == ^forum_id)
+
+  defp topics_before(forum_id, last_post_id) do
+    from t in topics_before(forum_id, nil), where: t.last_post_id < ^last_post_id
+  end
+
+  @doc """
+  Lists a page of a topic's posts with their authors, in reading order.
+
+  Every post is followed by its replies. The page starts at the post `:from`, or at the
+  first one. Deleted posts have no text.
+  """
+  @spec list_posts(id(), from: id() | nil) :: [Post.t()]
+  def list_posts(topic_id, opts \\ []) do
+    topic_id
+    |> posts_from(path_of(topic_id, opts[:from]))
+    |> order_by(:path)
+    |> limit(@posts_per_page)
+    |> preload(:user)
     |> Repo.all()
     |> Enum.map(&Post.redact/1)
   end
 
+  @doc """
+  Finds the pages next to a page of posts.
+
+  Returns the id of the post that each one starts at, or `nil` if there is none.
+  """
+  @spec neighbours(id(), [Post.t()]) :: {previous :: id() | nil, next :: id() | nil}
+  def neighbours(_topic_id, []), do: {nil, nil}
+
+  def neighbours(topic_id, posts) do
+    first = posts |> hd() |> Post.path()
+    last = posts |> List.last() |> Post.path()
+    in_topic = from p in Post, where: p.topic_id == ^topic_id, select: p.id
+
+    previous =
+      Repo.all(
+        from p in in_topic,
+          where: p.path < ^first,
+          order_by: [desc: p.path],
+          limit: @posts_per_page
+      )
+
+    next = Repo.one(from p in in_topic, where: p.path > ^last, order_by: p.path, limit: 1)
+    {List.last(previous), next}
+  end
+
+  defp path_of(_topic_id, nil), do: nil
+
+  # A post from another topic has no place in this one, so the page starts at the top.
+  defp path_of(topic_id, id) do
+    Repo.one(from p in Post, where: p.topic_id == ^topic_id and p.id == ^id, select: p.path)
+  end
+
+  defp posts_from(topic_id, nil), do: from(p in Post, where: p.topic_id == ^topic_id)
+
+  defp posts_from(topic_id, path),
+    do: from(p in posts_from(topic_id, nil), where: p.path >= ^path)
+
   ## Saving and announcing
 
   # Every change goes through here. `fun` makes the change, and returns who did it
```

A page is named by the post that it starts with. That also solves a problem that you
would have had otherwise: a link to a reply does not need to know on which page the
reply is. It just asks for the page that starts there.

`previous` reads backwards from the first post of the page, and takes the last one that
it finds.

Edit `lib/elxrbb/board/thread.ex`:

```diff file=lib/elxrbb/board/thread.ex
@@ -2,20 +2,29 @@
   @moduledoc """
   Arranges a topic's posts by who answered whom.
 
-  The posts are stored as a flat list, each with the id of its parent. A thread is a
-  post together with the threads that answer it.
+  The posts are stored as a flat list, each with the ids of the posts above it. A thread
+  is a post together with the threads that answer it.
   """
 
   alias ElxrBB.Board.Post
 
   @type t :: %{post: Post.t(), replies: [t()]}
 
-  @doc "Turns a list of posts into threads, oldest first at every level."
+  @doc """
+  Turns a list of posts, in reading order, into threads.
+
+  The list can be one page of a long topic. A post whose parent is on an earlier page
+  starts a thread of its own.
+  """
   @spec build([Post.t()]) :: [t()]
   def build(posts) do
+    here = MapSet.new(posts, & &1.id)
+
     posts
-    |> Enum.sort_by(& &1.id)
-    |> Enum.group_by(& &1.parent_id)
+    |> Enum.group_by(fn post ->
+      parent = List.last(post.ancestors)
+      if parent in here, do: parent
+    end)
     |> replies_to(nil)
   end
 
```

The database has sorted the posts, so `build` only has to nest them. A page may begin in
the middle of a thread, and then the parent is not there. Such a post moves to the top
level, and the page will say what it answers.

## Pages of posts

Edit `lib/elxrbb_web/param.ex`:

```diff file=lib/elxrbb_web/param.ex
@@ -12,16 +12,23 @@
     def to_param(record), do: "#{record.id}-#{record.slug}"
   end
 
+  @doc "Reads an optional id from the query, such as `?from=12`."
+  @spec id(map(), String.t()) :: pos_integer() | nil
+  def id(params, key), do: if(params[key], do: id!(params[key]))
+
   # The largest id that PostgreSQL can store.
   @max_id 9_223_372_036_854_775_807
 
   @doc "Reads the id from a URL, or raises an error that visitors see as a 404 page."
   @spec id!(String.t()) :: pos_integer()
-  def id!(param) do
+  def id!(param) when is_binary(param) do
     case Integer.parse(param) do
       {id, ""} when id in 1..@max_id -> id
       {id, "-" <> _slug} when id in 1..@max_id -> id
       _ -> raise ElxrBBWeb.NotFoundError
     end
   end
+
+  # Visitors can also send `?from[]=12`, which arrives as a list.
+  def id!(_param), do: raise(ElxrBBWeb.NotFoundError)
 end
```

Edit `lib/elxrbb_web/components/components.ex`:

```diff file=lib/elxrbb_web/components/components.ex
@@ -4,6 +4,7 @@
   use ElxrBBWeb, :html
 
   alias ElxrBB.Board.{Event, Policy}
+  alias Phoenix.LiveView.JS
 
   @doc "Shows a time, in a form that both people and programs can read."
   attr :at, DateTime, required: true
@@ -64,6 +65,7 @@
   attr :threads, :list, required: true
   attr :user, :any, default: nil, doc: "The member who is looking, if any"
   attr :topic, :any, required: true
+  attr :under, :any, default: nil, doc: "The id of the post above these, if any"
 
   def threads(assigns) do
     ~H"""
@@ -80,6 +82,12 @@
               <.link navigate={~p"/users/#{post.user}"}>{post.user.username}</.link>
               <.time at={post.inserted_at} />
               <span :if={post.edited_at}>(edited)</span>
+              <.link
+                :if={post.parent_id != @under}
+                patch={~p"/topics/#{@topic}?#{[from: post.parent_id]}" <> "#post-#{post.parent_id}"}
+              >
+                answers an earlier post
+              </.link>
             </p>
             <p class="body">{post.body}</p>
             <p :if={@user} class="actions">
@@ -112,12 +120,29 @@
             </p>
           </div>
         </article>
-        <.threads threads={replies} user={@user} topic={@topic} />
+        <.threads threads={replies} user={@user} topic={@topic} under={post.id} />
       </li>
     </ol>
     """
   end
 
+  @doc """
+  A link to another part of a long list.
+
+  The page stays open and only the list changes, so this also moves the focus to the
+  start of the content. Otherwise it would stay on the link, far below.
+  """
+  attr :to, :string, required: true
+  slot :inner_block, required: true
+
+  def page_link(assigns) do
+    ~H"""
+    <p>
+      <.link patch={@to} phx-click={JS.focus(to: "#content")}>{render_slot(@inner_block)}</.link>
+    </p>
+    """
+  end
+
   @doc "Says in words what happened."
   @spec describe(Event.t()) :: String.t()
   def describe(%Event{} = event) do
```

You have used `navigate` for links until now. It leaves the page and starts another one.
`patch` stays: the same process gets the new address and changes only what is
different. So if you have started to write a reply, it is still there after you have
looked at the next page.

The browser does not notice any of that, and this is a problem for people who use a
keyboard or a screen reader. Their focus would stay on a link at the bottom, while the
new posts are at the top. `JS.focus` moves it.

Edit `lib/elxrbb_web/live/topic_live.ex`:

```diff file=lib/elxrbb_web/live/topic_live.ex
@@ -26,7 +26,6 @@
           |> assign(topic: topic, page_title: topic.title, news: nil, me: me(socket))
           |> write(:topic)
           |> assign(focus: false)
-          |> load()
 
         {:ok, socket}
 
@@ -35,6 +34,12 @@
     end
   end
 
+  # Runs after `mount`, and again when a link leads to another page of the same topic.
+  @impl true
+  def handle_params(params, _uri, socket) do
+    {:noreply, socket |> assign(from: Param.id(params, "from")) |> load()}
+  end
+
   @impl true
   def handle_info({:event, event}, socket) do
     {:ok, topic} = Board.fetch_topic(socket.assigns.topic.id)
@@ -65,8 +70,8 @@
 
   def handle_event("save", %{"post" => params}, socket) do
     with :ok <- Limits.write(socket.assigns.me),
-         {:ok, _post} <- save(socket.assigns, params["body"]) do
-      {:noreply, write(socket, :topic)}
+         {:ok, post} <- save(socket.assigns, params["body"]) do
+      {:noreply, socket |> write(:topic) |> load() |> show(post)}
     else
       :error ->
         {:noreply, socket |> fill(params) |> put_flash(:error, "Not so fast. Wait a minute.")}
@@ -96,6 +101,15 @@
   defp report(socket, {:ok, _record}), do: socket
   defp report(socket, {:error, _reason}), do: put_flash(socket, :error, "You cannot do that.")
 
+  # A new post can belong on another page. Go there, so that its author sees it.
+  defp show(socket, post) do
+    if Enum.any?(socket.assigns.posts, &(&1.id == post.id)),
+      do: socket,
+      else: push_patch(socket, to: page_path(socket.assigns.topic, post.id))
+  end
+
+  defp page_path(topic, from), do: ~p"/topics/#{topic}?#{[from: from]}" <> "#post-#{from}"
+
   # Who is writing always comes from the session, and never from the browser.
   defp save(%{writing: writing, topic: topic, me: %{id: me}}, body) do
     case writing do
@@ -136,8 +150,10 @@
   defp label({:remove, post}), do: "Why do you remove the post by #{post.user.username}?"
 
   defp load(socket) do
-    posts = Board.list_posts(socket.assigns.topic.id)
-    assign(socket, posts: posts, threads: Thread.build(posts))
+    %{topic: topic, from: from} = socket.assigns
+    posts = Board.list_posts(topic.id, from: from)
+    {previous, next} = Board.neighbours(topic.id, posts)
+    assign(socket, posts: posts, threads: Thread.build(posts), previous: previous, next: next)
   end
 
   @impl true
@@ -146,7 +162,9 @@
     <Layouts.app flash={@flash} online={@online} account={@current_account} unread={@unread}>
       <h1>{@topic.title}</h1>
       <p class="meta" id="readers">{@readers} reading this now</p>
+      <.page_link :if={@previous} to={page_path(@topic, @previous)}>Earlier posts</.page_link>
       <.threads threads={@threads} user={@me} topic={@topic} />
+      <.page_link :if={@next} to={page_path(@topic, @next)}>Later posts</.page_link>
       <p class="news" role="status">{@news}</p>
 
       <button :if={Policy.can?(@me, :lock, @topic)} phx-click="lock">
```

LiveView calls `handle_params` after `mount`, and again for each `patch`. So `mount` has
what stays the same, such as the topic and the subscription, and `handle_params` has
what depends on the address.

A new reply to a long topic belongs on its last page, which is probably not where you
are. `show` takes you there. Without it, your own post would seem to vanish.

Edit `lib/elxrbb_web/live/forum_live.ex`:

```diff file=lib/elxrbb_web/live/forum_live.ex
@@ -13,7 +13,7 @@
 
     case Board.fetch_forum(id) do
       {:ok, forum} ->
-        {:ok, socket |> assign(forum: forum, page_title: forum.name) |> start_form() |> load()}
+        {:ok, socket |> assign(forum: forum, page_title: forum.name) |> start_form()}
 
       {:error, _reason} ->
         raise NotFoundError
@@ -21,6 +21,11 @@
   end
 
   @impl true
+  def handle_params(params, _uri, socket) do
+    {:noreply, socket |> assign(before: Param.id(params, "before")) |> load()}
+  end
+
+  @impl true
   def handle_info({:event, _event}, socket), do: {:noreply, load(socket)}
 
   # A page without a form can still send events. This is the check that counts.
@@ -57,7 +62,9 @@
   defp start_form(socket), do: assign(socket, form: to_form(%{}, as: "topic"))
 
   defp load(socket) do
-    assign(socket, topics: Board.list_topics(socket.assigns.forum.id))
+    %{forum: forum, before: before} = socket.assigns
+    topics = Board.list_topics(forum.id, before: before)
+    assign(socket, topics: topics, next: Board.next_topics(forum.id, topics))
   end
 
   @impl true
@@ -66,6 +73,7 @@
     <Layouts.app flash={@flash} online={@online} account={@current_account} unread={@unread}>
       <h1>{@forum.name}</h1>
       <p :if={@forum.description}>{@forum.description}</p>
+      <.page_link :if={@before} to={~p"/forums/#{@forum}"}>Newest topics</.page_link>
       <p :if={@topics == []}>There are no topics yet.</p>
       <ul class="cards">
         <li :for={topic <- @topics} id={"topic-#{topic.id}"}>
@@ -78,6 +86,9 @@
           </p>
         </li>
       </ul>
+      <.page_link :if={@next} to={~p"/forums/#{@forum}?#{[before: @next]}"}>
+        Older topics
+      </.page_link>
 
       <section aria-labelledby="new-topic">
         <h2 id="new-topic">Start a topic</h2>
```

Links to a reply have to name the page now. Edit
`lib/elxrbb_web/live/notifications_live.ex`:

```diff file=lib/elxrbb_web/live/notifications_live.ex
@@ -37,7 +37,9 @@
         >
           <strong :if={!notification.read_at}>New:</strong>
           {post.user.username} in
-          <.link href={~p"/topics/#{post.topic}" <> "#post-#{post.id}"}>{post.topic.title}</.link>
+          <.link href={~p"/topics/#{post.topic}?#{[from: post.id]}" <> "#post-#{post.id}"}>
+            {post.topic.title}
+          </.link>
           <.time at={post.inserted_at} />
         </li>
       </ul>
```

And `lib/elxrbb/notifications/email_worker.ex`:

```diff file=lib/elxrbb/notifications/email_worker.ex
@@ -56,7 +56,7 @@
   defp line(%{post: post}) do
     """
     #{post.user.username} in “#{post.topic.title}”:
-    #{url(~p"/topics/#{post.topic}")}#post-#{post.id}
+    #{url(~p"/topics/#{post.topic}?#{[from: post.id]}")}#post-#{post.id}
     """
   end
 end
```

## Search

The simplest search is `body ILIKE '%process%'`. It has to read every post, because an
index is sorted by how a text begins. It also finds "processor", and it does not find
"processes" if you search for "process crashed".

**Full-text search** works with words. PostgreSQL turns a text into a list of words,
without their endings and without words such as "the". That list is a `tsvector`, and
the migration has stored one for each post. The search terms become the same kind of
words, and the `gin` index knows for each word which posts contain it. A separate
search server can do more, but it is one more thing to run and to keep up to date. For
a forum, this goes a long way.

Create `lib/elxrbb/search.ex`:

```elixir file=lib/elxrbb/search.ex
defmodule ElxrBB.Search do
  @moduledoc """
  Finds topics by their title, and posts by their text.

  PostgreSQL does the work. It compares words and not letters, so "process" also finds
  "processes". People can put a phrase in quotes, and leave out a word with a minus.
  """

  import Ecto.Query

  alias ElxrBB.Board.{Post, Topic}
  alias ElxrBB.Repo

  @posts_per_page 20
  @max_topics 5
  @max_length 200

  # These stand around the words that were found. People do not type them.
  @start "\x02"
  @stop "\x03"
  @headline "StartSel=#{@start}, StopSel=#{@stop}, MaxWords=30, MinWords=10"

  @type excerpt :: [{:match | :text, String.t()}]

  @doc "Makes what a visitor typed safe to search for."
  @spec clean(term()) :: String.t()
  def clean(query) when is_binary(query) do
    if String.valid?(query),
      do: query |> String.replace(<<0>>, "") |> String.trim() |> String.slice(0, @max_length),
      else: ""
  end

  def clean(_query), do: ""

  @doc "Finds the topics whose titles fit best."
  @spec topics(String.t()) :: [Topic.t()]
  def topics(query) do
    query = clean(query)

    Repo.all(
      from t in Topic,
        where: fragment("? @@ websearch_to_tsquery('english', ?)", t.search, ^query),
        order_by: [desc: t.last_post_id],
        limit: @max_topics
    )
  end

  @doc """
  Finds a page of posts, newest first, each with the part of the text that matches.

  For the next page, pass the id of the last post as `:before`.
  """
  @spec posts(String.t(), before: pos_integer() | nil) :: [{Post.t(), excerpt()}]
  def posts(query, opts \\ []) do
    query = clean(query)

    from(p in Post,
      where: is_nil(p.deleted_at),
      where: fragment("? @@ websearch_to_tsquery('english', ?)", p.search, ^query),
      order_by: [desc: p.id],
      limit: @posts_per_page,
      preload: [:user, :topic],
      select:
        {p,
         fragment(
           "ts_headline('english', ?, websearch_to_tsquery('english', ?), ?)",
           p.body,
           ^query,
           ^@headline
         )}
    )
    |> before(opts[:before])
    |> Repo.all()
    |> Enum.map(fn {post, headline} -> {post, excerpt(headline)} end)
  end

  defp before(query, nil), do: query
  defp before(query, id), do: where(query, [p], p.id < ^id)

  @doc "Says whether a page is full, so that there may be another one."
  @spec full?([{Post.t(), excerpt()}]) :: boolean()
  def full?(posts), do: length(posts) == @posts_per_page

  # The text comes from members, so it must not become HTML. This takes the marks out,
  # and the page decides what a match looks like.
  defp excerpt(headline) do
    [text | matches] = String.split(headline, @start)

    [{:text, text} | Enum.flat_map(matches, &split_match/1)]
    |> Enum.reject(fn {_kind, text} -> text == "" end)
  end

  defp split_match(part) do
    case String.split(part, @stop, parts: 2) do
      [match, text] -> [{:match, match}, {:text, text}]
      [text] -> [{:text, text}]
    end
  end
end
```

`websearch_to_tsquery` is made for text that people type. It understands quotes, `or`
and a minus, and it never fails, whatever you give it.

`ts_headline` cuts out the part of the text around the match, and marks it. By default
it marks with `<b>`, and you would have to put its result into the page as HTML. But the
text was written by a member, and could contain a `<script>`. So here the marks are two
characters that mean nothing, and Elixir takes them out again. The page gets plain
pieces of text, and escapes them as always.

The forum's language is fixed to English. Words in other languages are found too, but
only in the form in which they were written. PostgreSQL also reads anything that looks
like an HTML tag as a tag, so words inside `<` and `>` are not found.

A search costs more than other pages, so it gets a limit too. Edit
`lib/elxrbb_web/limits.ex`:

```diff file=lib/elxrbb_web/limits.ex
@@ -26,6 +26,10 @@
     if Policy.staff?(user), do: :ok, else: RateLimit.hit({:write, user.id}, 10, 60)
   end
 
+  @doc "Before a search. It is more work for the database than any other page."
+  @spec search(term()) :: :ok | :error
+  def search(ip), do: RateLimit.hit({:search, ip}, 60, 60)
+
   defp both(key1, limit1, key2, limit2) do
     with :ok <- RateLimit.hit(key1, limit1, @quarter), do: RateLimit.hit(key2, limit2, @quarter)
   end
```

Create `lib/elxrbb_web/live/search_live.ex`:

```elixir file=lib/elxrbb_web/live/search_live.ex
defmodule ElxrBBWeb.SearchLive do
  @moduledoc """
  Searches topics and posts.

  The form is an ordinary one that leads to `/search?q=…`. A search is a page with an
  address, so people can go back to it, or send it to someone.
  """

  use ElxrBBWeb, :live_view

  alias ElxrBB.Search
  alias ElxrBBWeb.{Limits, Param}

  @impl true
  def mount(_params, _session, socket) do
    %{address: ip} = get_connect_info(socket, :peer_data)
    {:ok, assign(socket, page_title: "Search", ip: ip)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    query = Search.clean(params["q"])
    before = Param.id(params, "before")

    limit = if query == "", do: :ok, else: Limits.search(socket.assigns.ip)
    search? = query != "" and limit == :ok

    posts = if search?, do: Search.posts(query, before: before), else: []
    topics = if search? and !before, do: Search.topics(query), else: []

    {:noreply,
     assign(socket, query: query, before: before, limit: limit, topics: topics, posts: posts)}
  end

  defp next(posts) do
    {post, _excerpt} = List.last(posts)
    post.id
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} online={@online} account={@current_account} unread={@unread}>
      <h1>Search</h1>
      <form action={~p"/search"} role="search">
        <label for="q">Words to look for</label>
        <input type="search" id="q" name="q" value={@query} maxlength="200" required />
        <button>Search</button>
      </form>

      <p :if={@limit == :error} role="alert">Too many searches. Wait a minute.</p>
      <p :if={@limit == :ok and @query != "" and @topics == [] and @posts == []} role="status">
        Nothing {if @before, do: "more "}was found for “{@query}”.
      </p>

      <section :if={@topics != []} aria-labelledby="topics">
        <h2 id="topics">Topics</h2>
        <ul class="cards">
          <li :for={topic <- @topics} id={"topic-#{topic.id}"}>
            <.link navigate={~p"/topics/#{topic}"}>{topic.title}</.link>
          </li>
        </ul>
      </section>

      <section :if={@posts != []} aria-labelledby="posts">
        <h2 id="posts">Posts, newest first</h2>
        <ul class="cards">
          <li :for={{post, excerpt} <- @posts} id={"found-#{post.id}"}>
            <p class="meta">
              {post.user.username} in
              <.link navigate={~p"/topics/#{post.topic}?#{[from: post.id]}" <> "#post-#{post.id}"}>
                {post.topic.title}
              </.link>
              <.time at={post.inserted_at} />
            </p>
            <p>
              <%= for {kind, text} <- excerpt do %>
                <mark :if={kind == :match}>{text}</mark><span :if={kind == :text}>{text}</span>
              <% end %>
            </p>
          </li>
        </ul>
        <.page_link :if={Search.full?(@posts)} to={~p"/search?#{[q: @query, before: next(@posts)]}"}>
          Older posts
        </.page_link>
      </section>
    </Layouts.app>
    """
  end
end
```

The form has no `phx-submit`. A form that leads to an address has worked in every
browser for thirty years, and it is the right tool here.

Edit `lib/elxrbb_web/router.ex`:

```diff file=lib/elxrbb_web/router.ex
@@ -22,6 +22,7 @@
       live "/forums/:id", ForumLive
       live "/topics/:id", TopicLive
       live "/users/:id", UserLive
+      live "/search", SearchLive
       live "/sign-in", SignInLive
       live "/sign-in/:token", LinkLive
     end
```

Edit `lib/elxrbb_web/components/layouts.ex`:

```diff file=lib/elxrbb_web/components/layouts.ex
@@ -46,6 +46,7 @@
       <.link navigate={~p"/"}>elxrBB</.link>
       <span id="online">{@online} online</span>
       <nav aria-label="Account">
+        <.link href={~p"/search"}>Search</.link>
         <.link :if={!@account} navigate={~p"/sign-in"}>Sign in</.link>
         <span :if={@account} id="unread" role="status">
           <.link href={~p"/notifications"}>
```

Edit `priv/static/app.css`:

```diff file=priv/static/app.css
@@ -52,5 +52,6 @@
 .actions { display: flex; gap: 0.5rem; margin: 0.25rem 0 0; }
 .actions button { font-size: 0.875rem; padding: 0.1rem 0.5rem; }
 .error { color: light-dark(#a3182a, #ff9aa5); margin: 0.25rem 0 0; }
+mark { background: light-dark(#ffe9a8, #6b5200); color: inherit; }
 .flash { border: 1px solid var(--line); padding: 0.5rem 0.75rem; }
 .check input { width: auto; }
```

## Test it

Edit `test/elxrbb/board/thread_test.exs`:

```diff file=test/elxrbb/board/thread_test.exs
@@ -11,11 +11,11 @@
   setup do
     %{
       posts: [
-        %Post{id: 5, parent_id: 1, body: "five"},
-        %Post{id: 4, parent_id: 2, body: "four"},
-        %Post{id: 3, body: "three"},
-        %Post{id: 2, parent_id: 1, body: nil, deleted_at: ~U[2026-01-01 00:00:00Z]},
-        %Post{id: 1, body: "one"}
+        %Post{id: 1, body: "one"},
+        %Post{id: 2, ancestors: [1], body: nil, deleted_at: ~U[2026-01-01 00:00:00Z]},
+        %Post{id: 4, ancestors: [1, 2], body: "four"},
+        %Post{id: 5, ancestors: [1], body: "five"},
+        %Post{id: 3, body: "three"}
       ]
     }
   end
@@ -34,6 +34,14 @@
     assert order == [{1, 0}, {2, 1}, {4, 2}, {5, 1}, {3, 0}]
   end
 
+  test "keeps the order when a page starts in the middle of a thread", %{posts: posts} do
+    order =
+      for {post, depth} <- posts |> Enum.drop(2) |> Thread.build() |> Thread.flatten(),
+          do: {post.id, depth}
+
+    assert order == [{4, 0}, {5, 0}, {3, 0}]
+  end
+
   test "counts the posts that are not deleted", %{posts: posts} do
     assert posts |> Thread.build() |> Thread.count() == 4
     assert Thread.count([]) == 0
```

Edit `test/elxrbb/notifications_test.exs`:

```diff file=test/elxrbb/notifications_test.exs
@@ -109,7 +109,7 @@
       assert_email_sent(fn email ->
         assert email.to == [{"", "ada@example.com"}]
         assert email.subject == "2 replies to you"
-        assert email.text_body =~ "/topics/#{topic.id}-hello#post-#{reply.id}"
+        assert email.text_body =~ "/topics/#{topic.id}-hello?from=#{reply.id}#post-#{reply.id}"
       end)
 
       # The next one is only about what is new.
```

Create `test/elxrbb/pagination_test.exs`:

```elixir file=test/elxrbb/pagination_test.exs
defmodule ElxrBB.PaginationTest do
  use ElxrBB.DataCase, async: true

  alias ElxrBB.Board

  setup do
    {:ok, ada} = Board.create_user(%{username: "ada"})
    {:ok, forum} = Board.create_forum(%{name: "Pages"})
    {:ok, topic} = Board.create_topic(forum.id, ada.id, %{title: "Long", body: "0"})
    %{ada: ada, forum: forum, topic: topic}
  end

  defp reply(topic, user, parent_id \\ nil) do
    {:ok, post} = Board.create_post(topic.id, user.id, %{body: "Text", parent_id: parent_id})
    post
  end

  defp ids(records), do: Enum.map(records, & &1.id)

  # Follows the links from the first page to the last.
  defp pages(topic, from \\ nil) do
    posts = Board.list_posts(topic.id, from: from)

    case Board.neighbours(topic.id, posts) do
      {_previous, nil} -> [posts]
      {_previous, next} -> [posts | pages(topic, next)]
    end
  end

  test "every post is on one page, below the post that it answers", context do
    %{ada: ada, topic: topic} = context
    tops = for _ <- 1..60, do: reply(topic, ada).id
    # The newest posts answer the oldest one, so they belong on the first page.
    answers = for _ <- 1..60, do: reply(topic, ada, hd(tops)).id

    pages = pages(topic)
    expected = [topic.last_post_id, hd(tops)] ++ answers ++ tl(tops)
    assert Enum.flat_map(pages, &ids/1) == expected
    assert Enum.map(pages, &length/1) == [50, 50, 21]

    # The way back leads through the same pages.
    [first, second, third] = Enum.map(pages, &hd(&1).id)
    assert {^second, nil} = Board.neighbours(topic.id, List.last(pages))
    assert {^first, ^third} = Board.neighbours(topic.id, Enum.at(pages, 1))
    assert {nil, ^second} = Board.neighbours(topic.id, hd(pages))
  end

  test "a page can start at any post, but not at one from another topic", context do
    %{ada: ada, forum: forum, topic: topic} = context
    [_, two] = for _ <- 1..2, do: reply(topic, ada).id
    {:ok, other} = Board.create_topic(forum.id, ada.id, %{title: "Other", body: "Text"})

    assert ids(Board.list_posts(topic.id, from: two)) == [two]
    assert ids(Board.list_posts(other.id, from: two)) == [other.last_post_id]
  end

  test "replies stop moving to the right after 8 levels", %{ada: ada, topic: topic} do
    posts = Enum.scan(1..12, reply(topic, ada), fn _, parent -> reply(topic, ada, parent.id) end)

    assert Enum.map(posts, &length(&1.ancestors)) == [1, 2, 3, 4, 5, 6, 7, 8, 8, 8, 8, 8]
    assert topic.id |> Board.list_posts() |> Enum.take(-12) |> ids() == ids(posts)
  end

  test "topics that move up do not hide others from the next page", context do
    %{ada: ada, forum: forum, topic: oldest} = context

    topics =
      for n <- 1..34 do
        {:ok, topic} = Board.create_topic(forum.id, ada.id, %{title: "Topic #{n}", body: "Text"})
        topic
      end

    first = Board.list_topics(forum.id)
    assert ids(first) == topics |> Enum.reverse() |> Enum.take(30) |> ids()
    next = Board.next_topics(forum.id, first)

    # While someone reads the first page, somebody answers in the oldest topic.
    reply(oldest, ada)

    second = Board.list_topics(forum.id, before: next)
    assert ids(second) == topics |> Enum.take(4) |> Enum.reverse() |> ids()
    assert Board.next_topics(forum.id, second) == nil
    assert hd(Board.list_topics(forum.id)).id == oldest.id
  end
end
```

The first test follows the links from page to page, and then checks that every post
came exactly once and in the right order. That catches the typical mistake with pages,
which is to lose or repeat a row at the edge.

Create `test/elxrbb/search_test.exs`:

```elixir file=test/elxrbb/search_test.exs
defmodule ElxrBB.SearchTest do
  use ElxrBB.DataCase, async: true

  alias ElxrBB.{Board, Search}

  setup do
    {:ok, ada} = Board.create_user(%{username: "ada"})
    {:ok, forum} = Board.create_forum(%{name: "Search"})

    {:ok, topic} =
      Board.create_topic(forum.id, ada.id, %{
        title: "Supervising a process",
        body: "A supervisor restarts what has crashed."
      })

    {:ok, reply} =
      Board.create_post(topic.id, ada.id, %{body: "Use links & monitors, not timers."})

    %{ada: ada, topic: topic, reply: reply}
  end

  defp found(query, opts \\ []), do: for({post, _} <- Search.posts(query, opts), do: post.id)

  test "finds other forms of a word", %{topic: topic, reply: reply} do
    assert found("restarting crashes") == [topic.last_post_id]
    assert found("LINK") == [reply.id]
    assert [%{id: id}] = Search.topics("processes")
    assert id == topic.id
  end

  test "understands quotes and a minus", %{topic: topic, reply: reply} do
    assert found(~s("supervisor restarts")) == [topic.last_post_id]
    assert found(~s("restarts supervisor")) == []
    assert found("links or crashed") == [reply.id, topic.last_post_id]
    assert found("links -timers") == []
  end

  test "marks the words, and leaves the text around them alone" do
    [{_post, excerpt}] = Search.posts("monitor")

    assert excerpt == [
             text: "Use links & ",
             match: "monitors",
             text: ", not timers."
           ]
  end

  test "does not find posts that are deleted, or words that were edited away", context do
    %{ada: ada, topic: topic, reply: reply} = context
    {:ok, _post} = Board.edit_post(reply.id, ada.id, %{body: "Use messages."})
    assert found("monitors") == []
    assert found("messages") == [reply.id]

    {:ok, _post} = Board.delete_post(topic.last_post_id, ada.id)
    assert found("supervisor") == []
  end

  test "goes on where the last page stopped", %{ada: ada, topic: topic} do
    ids =
      for n <- 1..25 do
        {:ok, post} = Board.create_post(topic.id, ada.id, %{body: "Number #{n} of many"})
        post.id
      end

    first = Search.posts("many")
    assert Search.full?(first)

    {last, _} = List.last(first)
    rest = Search.posts("many", before: last.id)
    refute Search.full?(rest)
    assert for({post, _} <- first ++ rest, do: post.id) == Enum.reverse(ids)
  end

  test "accepts anything that a visitor can type" do
    for query <- ["", "'", "\"", "a & | !", "the", "-", "\0", <<255>>, ["x"], nil] do
      assert Search.posts(query) == []
      assert Search.topics(query) == []
    end
  end
end
```

And `test/elxrbb_web/paging_test.exs`:

```elixir file=test/elxrbb_web/paging_test.exs
defmodule ElxrBBWeb.PagingTest do
  use ElxrBBWeb.ConnCase, async: true

  alias ElxrBB.Board

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    {member, ada} = sign_in(conn, "ada#{n}")
    {:ok, forum} = Board.create_forum(%{name: "Long #{n}"})
    attrs = %{title: "Long topic", body: "The start"}
    {:ok, topic} = Board.create_topic(forum.id, ada.id, attrs)

    for n <- 1..50 do
      {:ok, _} = Board.create_post(topic.id, ada.id, %{body: "Reply #{n}"})
    end

    %{member: member, ada: ada, forum: forum, topic: topic}
  end

  test "links lead through a long topic and back", %{conn: conn, topic: topic} do
    {:ok, page, html} = live(conn, "/topics/#{topic.id}")
    assert html =~ "The start"
    refute html =~ "Reply 50"
    refute has_element?(page, "a", "Earlier posts")

    html = page |> element("a", "Later posts") |> render_click()
    assert html =~ "Reply 50"
    refute html =~ "The start"
    refute has_element?(page, "a", "Later posts")

    assert page |> element("a", "Earlier posts") |> render_click() =~ "The start"
  end

  test "you are taken to your own reply", %{member: member, topic: topic} do
    {:ok, page, _html} = live(member, "/topics/#{topic.id}")
    page |> form("#write", post: %{body: "At the end"}) |> render_submit()

    assert_patch(page)
    assert has_element?(page, "article", "At the end")
  end

  test "a page that starts inside a thread says what it answers", context do
    %{conn: conn, ada: ada, topic: topic} = context
    parent = topic.last_post_id
    attrs = %{body: "Late answer", parent_id: parent}
    {:ok, post} = Board.create_post(topic.id, ada.id, attrs)

    {:ok, page, _html} = live(conn, "/topics/#{topic.id}?from=#{post.id}")
    page |> element("#post-#{post.id} a", "answers an earlier post") |> render_click()
    assert has_element?(page, ".threads .threads #post-#{post.id}")
    refute has_element?(page, "#post-#{post.id} a", "answers an earlier post")
  end

  test "a forum has pages too", %{conn: conn, ada: ada, forum: forum} do
    for n <- 1..30 do
      attrs = %{title: "Topic #{n}", body: "Text"}
      {:ok, _} = Board.create_topic(forum.id, ada.id, attrs)
    end

    {:ok, page, html} = live(conn, "/forums/#{forum.id}")
    refute html =~ "Long topic"
    assert page |> element("a", "Older topics") |> render_click() =~ "Long topic"
    refute page |> element("a", "Newest topics") |> render_click() =~ "Long topic"
  end

  test "search shows what was found, and never as HTML", context do
    %{conn: conn, ada: ada, topic: topic} = context
    attrs = %{body: "1 < 2 &amp; gadgets"}
    {:ok, post} = Board.create_post(topic.id, ada.id, attrs)

    {:ok, page, html} = live(conn, "/search?q=gadget")
    assert has_element?(page, "#found-#{post.id} mark", "gadgets")
    assert html =~ "1 &lt; 2 &amp;amp; "

    assert conn |> get("/search?q=nowhere") |> html_response(200) =~ "Nothing was found"
    refute conn |> get("/search") |> html_response(200) =~ "Nothing"

    {:ok, page, _html} = live(conn, "/search?q=reply")
    assert has_element?(page, "li", "Reply 50")
    assert page |> element("a", "Older posts") |> render_click() =~ "30"
  end

  test "nobody can keep the database busy with searches", %{conn: conn} do
    # A new minute may begin on the way. Each one allows 60.
    pages = for _ <- 1..121, do: conn |> get("/search?q=nowhere") |> html_response(200)

    assert hd(pages) =~ "Nothing was found"
    refused = Enum.find(pages, &(&1 =~ "Too many searches"))
    assert refused
    refute refused =~ "Nothing"
    refute conn |> get("/search") |> html_response(200) =~ "Too many searches"
  end

  test "strange addresses get an answer", %{conn: conn, topic: topic} do
    assert conn |> get("/topics/#{topic.id}?from=999999") |> html_response(200) =~ "The start"
    assert conn |> get("/search?q[]=x") |> html_response(200)
    assert_error_sent 404, fn -> get(conn, "/topics/#{topic.id}?from=x") end
    assert_error_sent 404, fn -> get(conn, "/topics/#{topic.id}?from[]=1") end
  end
end
```

```console run
$ mix check
Result: 152 passed (3 doctests, 149 tests)
```

## Measure again

```console run
$ mix ecto.migrate
```

Start the server, and open the large topic and the forum again. These are the numbers
from the same machine as before:

| | Before | After |
| --- | --- | --- |
| Topic with 20,000 posts | 0.81 s, 8.8 MB | 0.013 s, 24 KB |
| Forum with 10,000 topics | 0.23 s, 2.9 MB | 0.016 s, 11 KB |

Yours will be different, but the difference should be about as large.

You can also ask PostgreSQL how it finds something. A **query plan** is the list of
steps that it takes, and `EXPLAIN ANALYZE` runs a query and shows them. Try this in
`iex`:

```elixir example
sql = """
EXPLAIN ANALYZE SELECT id FROM posts
WHERE deleted_at IS NULL AND search @@ websearch_to_tsquery('english', $1)
ORDER BY id DESC LIMIT 20
"""

for word <- ["supervisor", "brave"] do
  IO.puts(Enum.join(ElxrBB.Repo.query!(sql, [word]).rows, "\n"))
end
```

"supervisor" is in every fourth generated post. PostgreSQL does not use the search index
for it. It reads the newest posts one by one, and has 20 of them almost at once.
"brave" is in only one post, from the seeds, and there it uses the index.

To choose well, PostgreSQL has to know which words are rare. That is why the migration
raises the statistics for the column, and collects them at the end with `ANALYZE`.
Without the higher number it guessed wrong for "brave",
read all 220,000 posts, and took 49 milliseconds and not less than 1. So look at the plan, and
do not assume that an index is used because it exists.

## What is missing

The forum runs on your machine, started from `iex`. Lesson 16 puts it on servers: how to
build it, how to start it, and how to replace it with a new version while people are
using it.

## What to take away

- Try your pages with a lot of data before your visitors do.
- Ask for "what comes after this" and not for "page 7".
- Store the order that you need, so that an index can deliver it.
- Text from a visitor never becomes HTML, not even on the way through a search.
- Measure before and after. A query plan shows what the database really does.

## Exercises

1. The audit log shows the latest 100 entries, and older ones cannot be reached. Give it
   pages.
2. Add `in:` to the search, so that `in:12 supervisor` looks only in forum 12. Which
   module should understand that word?
3. A topic page still loads all of its 50 posts again when one post changes. Read about
   `stream` in the LiveView documentation. What would you gain, and what makes it hard
   with nested replies?

---

Next: Lesson 16, "A clustered deployment". It is
[planned](00a-outline.md) but not written yet.
