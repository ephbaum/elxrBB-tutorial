# Lesson 13: Writing posts

Members can sign in, and then all they can do is read. In this lesson they start topics,
reply, and edit or delete what they wrote.

It's shorter than the last one, because most of it is ready. The board has had rules
about who may change a post since lesson 5, and lesson 12 tells you who is asking.
What's missing is a form on two pages.

Start in the project from [lesson 12](12-accounts-and-signing-in.md).

## Not too fast

A signed-in member can still be a program. Give writing a limit of its own, counted per
member and not per IP address. Edit `lib/elxrbb_web/limits.ex`:

```diff file=lib/elxrbb_web/limits.ex
@@ -7,6 +7,7 @@
   """
 
   alias ElxrBB.Accounts.Account
+  alias ElxrBB.Board.User
   alias ElxrBB.RateLimit
 
   @quarter 15 * 60
@@ -19,6 +20,10 @@
   @spec password(term(), term()) :: :ok | :error
   def password(ip, email), do: both({:password, ip}, 30, {:password, name(email)}, 5)
 
+  @doc "Before a member writes something."
+  @spec write(User.t()) :: :ok | :error
+  def write(user), do: RateLimit.hit({:write, user.id}, 10, 60)
+
   defp both(key1, limit1, key2, limit2) do
     with :ok <- RateLimit.hit(key1, limit1, @quarter), do: RateLimit.hit(key2, limit2, @quarter)
   end
```

## Start a topic

Edit `lib/elxrbb_web/live/forum_live.ex`:

```diff file=lib/elxrbb_web/live/forum_live.ex
@@ -4,7 +4,7 @@
   use ElxrBBWeb, :live_view
 
   alias ElxrBB.{Board, Events}
-  alias ElxrBBWeb.{NotFoundError, Param}
+  alias ElxrBBWeb.{Limits, NotFoundError, Param}
 
   @impl true
   def mount(%{"id" => param}, _session, socket) do
@@ -12,14 +12,47 @@
     if connected?(socket), do: Events.subscribe(:board, {:forum, id})
 
     case Board.fetch_forum(id) do
-      {:ok, forum} -> {:ok, socket |> assign(forum: forum, page_title: forum.name) |> load()}
-      {:error, _reason} -> raise NotFoundError
+      {:ok, forum} ->
+        {:ok, socket |> assign(forum: forum, page_title: forum.name) |> start_form() |> load()}
+
+      {:error, _reason} ->
+        raise NotFoundError
     end
   end
 
   @impl true
   def handle_info({:event, _event}, socket), do: {:noreply, load(socket)}
 
+  # A page without a form can still send events. This is the check that counts.
+  @impl true
+  def handle_event(_event, _params, %{assigns: %{current_account: nil}} = socket) do
+    {:noreply, socket}
+  end
+
+  # Keeps what was typed, so that nothing is lost if the connection drops.
+  def handle_event("typing", %{"topic" => params}, socket) do
+    {:noreply, assign(socket, form: to_form(params, as: "topic"))}
+  end
+
+  def handle_event("create", %{"topic" => params}, socket) do
+    %{forum: forum, current_account: account} = socket.assigns
+
+    socket = assign(socket, form: to_form(params, as: "topic"))
+
+    with :ok <- Limits.write(account.user),
+         {:ok, topic} <- Board.create_topic(forum.id, account.user_id, params) do
+      {:noreply, push_navigate(socket, to: ~p"/topics/#{topic}")}
+    else
+      :error ->
+        {:noreply, put_flash(socket, :error, "Not so fast. Wait a minute.")}
+
+      {:error, %Ecto.Changeset{errors: errors}} ->
+        {:noreply, assign(socket, form: to_form(params, as: "topic", errors: errors))}
+    end
+  end
+
+  defp start_form(socket), do: assign(socket, form: to_form(%{}, as: "topic"))
+
   defp load(socket) do
     assign(socket, topics: Board.list_topics(socket.assigns.forum.id))
   end
@@ -42,6 +75,22 @@
           </p>
         </li>
       </ul>
+
+      <section aria-labelledby="new-topic">
+        <h2 id="new-topic">Start a topic</h2>
+        <p :if={!@current_account}><.link navigate={~p"/sign-in"}>Sign in</.link> to write.</p>
+        <.form
+          :if={@current_account}
+          for={@form}
+          id="write"
+          phx-change="typing"
+          phx-submit="create"
+        >
+          <.input field={@form[:title]} label="Title" maxlength="200" required />
+          <.input field={@form[:body]} type="textarea" label="First post" rows="5" required />
+          <button phx-disable-with="Posting…">Post</button>
+        </.form>
+      </section>
     </Layouts.app>
     """
   end
```

`create` asks `Limits` first, then hands the form to the board. When the board says no,
`to_form` gets its errors, and `input` from lesson 12 shows each one beside its field.
When it says yes, the author goes straight to the new topic. Everyone else who has this
forum open sees the topic appear, because the board still announces every change as it
did before there was a form.

## Reply, edit and delete

Every post gets buttons, if there's a member to press them. Edit
`lib/elxrbb_web/components/components.ex`:

```diff file=lib/elxrbb_web/components/components.ex
@@ -56,8 +56,13 @@
     end)
   end
 
-  @doc "Shows threads as nested lists. Each thread shows its replies with this same function."
+  @doc """
+  Shows threads as nested lists. Each thread shows its replies with this same function.
+
+  A member gets buttons to reply, and to change their own posts.
+  """
   attr :threads, :list, required: true
+  attr :user_id, :integer, default: nil, doc: "The member who is looking, if any"
 
   def threads(assigns) do
     ~H"""
@@ -72,9 +77,29 @@
               <span :if={post.edited_at}>(edited)</span>
             </p>
             <p class="body">{post.body}</p>
+            <p :if={@user_id} class="actions">
+              <button
+                phx-click="reply"
+                phx-value-id={post.id}
+                aria-label={"Reply to #{post.user.username}"}
+              >
+                Reply
+              </button>
+              <button :if={post.user_id == @user_id} phx-click="edit" phx-value-id={post.id}>
+                Edit
+              </button>
+              <button
+                :if={post.user_id == @user_id}
+                phx-click="delete"
+                phx-value-id={post.id}
+                data-confirm="Delete this post?"
+              >
+                Delete
+              </button>
+            </p>
           </div>
         </article>
-        <.threads threads={replies} />
+        <.threads threads={replies} user_id={@user_id} />
       </li>
     </ol>
     """
```

`phx-click` sends an event to the page's process, and `phx-value-id` says which post
it's about. "Reply" alone means little to someone who hears twenty of them from a screen
reader, so its `aria-label` says to whom.

The topic page has one form for three jobs, and `writing` says which one it's doing: a
reply to the topic, a reply to a post, or an edit. Edit
`lib/elxrbb_web/live/topic_live.ex`:

```diff file=lib/elxrbb_web/live/topic_live.ex
@@ -5,7 +5,8 @@
 
   alias ElxrBB.{Board, Events}
   alias ElxrBB.Board.{Thread, Views}
-  alias ElxrBBWeb.{NotFoundError, Online, Param}
+  alias ElxrBBWeb.{Limits, NotFoundError, Online, Param}
+  alias Phoenix.LiveView.JS
 
   @impl true
   def mount(%{"id" => param}, _session, socket) do
@@ -20,6 +21,8 @@
           socket
           |> Online.enter({:topic, id})
           |> assign(topic: topic, page_title: topic.title, news: nil)
+          |> write(:topic)
+          |> assign(focus: false)
           |> load()
 
         {:ok, socket}
@@ -34,9 +37,85 @@
     {:noreply, socket |> assign(news: describe(event)) |> load()}
   end
 
+  # A page without a form can still send events. This is the check that counts.
+  @impl true
+  def handle_event(_event, _params, %{assigns: %{current_account: nil}} = socket) do
+    {:noreply, socket}
+  end
+
+  def handle_event("reply", %{"id" => id}, socket), do: {:noreply, open(socket, :reply, id)}
+  def handle_event("edit", %{"id" => id}, socket), do: {:noreply, open(socket, :edit, id)}
+  def handle_event("cancel", _params, socket), do: {:noreply, write(socket, :topic)}
+
+  # Keeps what was typed, so that nothing is lost if the connection drops.
+  def handle_event("typing", %{"post" => params}, socket) do
+    {:noreply, fill(socket, params)}
+  end
+
+  def handle_event("save", %{"post" => params}, socket) do
+    with :ok <- Limits.write(socket.assigns.current_account.user),
+         {:ok, _post} <- save(socket.assigns, params["body"]) do
+      {:noreply, write(socket, :topic)}
+    else
+      :error ->
+        {:noreply, socket |> fill(params) |> put_flash(:error, "Not so fast. Wait a minute.")}
+
+      {:error, %Ecto.Changeset{errors: errors}} ->
+        errors = Keyword.put_new(errors, :body, errors[:parent_id])
+        {:noreply, fill(socket, params, errors)}
+
+      {:error, _reason} ->
+        {:noreply, put_flash(socket, :error, "You cannot change that post.")}
+    end
+  end
+
+  def handle_event("delete", %{"id" => id}, socket) do
+    case Board.delete_post(Param.id!(id), socket.assigns.current_account.user_id) do
+      {:ok, _post} -> {:noreply, socket}
+      {:error, _reason} -> {:noreply, put_flash(socket, :error, "You cannot delete that post.")}
+    end
+  end
+
+  # Who is writing always comes from the session, and never from the browser.
+  defp save(%{writing: writing, topic: topic, current_account: %{user_id: me}}, body) do
+    case writing do
+      :topic -> Board.create_post(topic.id, me, %{body: body})
+      {:reply, post} -> Board.create_post(topic.id, me, %{body: body, parent_id: post.id})
+      {:edit, post} -> Board.edit_post(post.id, me, %{body: body})
+    end
+  end
+
+  defp open(socket, action, id) do
+    case Enum.find(socket.assigns.posts, &(to_string(&1.id) == id and &1.deleted_at == nil)) do
+      nil -> socket
+      post -> write(socket, {action, post})
+    end
+  end
+
+  # `writing` says what the form is for. With a new id, the browser sees a new field,
+  # and `focus` moves the cursor into it.
+  defp write(socket, writing) do
+    body = with {:edit, post} <- writing, do: post.body, else: (_ -> "")
+
+    form =
+      to_form(%{"body" => body}, as: "post", id: "post-#{System.unique_integer([:positive])}")
+
+    assign(socket, writing: writing, form: form, focus: true)
+  end
+
+  # The same form with other contents. It keeps its id, so the cursor stays in place.
+  defp fill(socket, params, errors \\ []) do
+    form = to_form(params, as: "post", id: socket.assigns.form.id, errors: errors)
+    assign(socket, form: form)
+  end
+
+  defp label(:topic), do: "Reply to the topic"
+  defp label({:reply, post}), do: "Reply to #{post.user.username}"
+  defp label({:edit, _post}), do: "Edit your post"
+
   defp load(socket) do
     posts = Board.list_posts(socket.assigns.topic.id)
-    assign(socket, threads: Thread.build(posts))
+    assign(socket, posts: posts, threads: Thread.build(posts))
   end
 
   @impl true
@@ -45,8 +124,22 @@
     <Layouts.app flash={@flash} online={@online} account={@current_account}>
       <h1>{@topic.title}</h1>
       <p class="meta" id="readers">{@readers} reading this now</p>
-      <.threads threads={@threads} />
+      <.threads threads={@threads} user_id={@current_account && @current_account.user_id} />
       <p class="news" role="status">{@news}</p>
+
+      <p :if={!@current_account}><.link navigate={~p"/sign-in"}>Sign in</.link> to reply.</p>
+      <.form :if={@current_account} for={@form} id="write" phx-change="typing" phx-submit="save">
+        <.input
+          field={@form[:body]}
+          type="textarea"
+          label={label(@writing)}
+          rows="5"
+          required
+          phx-mounted={@focus && JS.focus()}
+        />
+        <button phx-disable-with="Saving…">Save</button>
+        <button :if={@writing != :topic} type="button" phx-click="cancel">Cancel</button>
+      </.form>
     </Layouts.app>
     """
   end
```

Two rules in this code matter more than the rest.

**Hiding a button protects nothing.** The buttons to edit and delete are only shown on
your own posts, but that's a courtesy. Anyone can open the browser's tools and send
"delete" with any id. So the first `handle_event` turns away visitors, and the board
checks who owns the post, inside the transaction and with the row locked. That was
lesson 5's rule, and it has been waiting for this moment.

**The browser never says who you are.** No form has a field for the author. The user id
comes from the session, which the server looked up by itself.

`phx-change` sends what you type to the server as you go. That seems wasteful, but it
means that the page's process knows it. If the connection drops, or you deploy a new
version, the browser connects to a new process and fills in the form again.

Last, add some style to `priv/static/app.css`:

```diff file=priv/static/app.css
@@ -49,5 +49,7 @@
 input, textarea, button { font: inherit; padding: 0.4rem 0.6rem; }
 input, textarea { box-sizing: border-box; width: 100%; }
 main form > button { margin-top: 0.75rem; }
+.actions { display: flex; gap: 0.5rem; margin: 0.25rem 0 0; }
+.actions button { font-size: 0.875rem; padding: 0.1rem 0.5rem; }
 .error { color: light-dark(#a3182a, #ff9aa5); margin: 0.25rem 0 0; }
 .flash { border: 1px solid var(--line); padding: 0.5rem 0.75rem; }
```

## Try it

```console
$ iex -S mix phx.server
```

1. Sign in, start a topic, reply to it, and edit your reply.
2. Sign in with another address in a private window. Reply to yourself there, and watch
   the first window.
3. Look for the "Edit" button on the other person's post. There isn't one, and the tests
   below show what happens to someone who sends the event anyway.
4. Start to type a reply, then stop the server and start it again. The text is still
   there when the page reconnects.

## Test it

Create `test/elxrbb_web/writing_test.exs`:

```elixir file=test/elxrbb_web/writing_test.exs
defmodule ElxrBBWeb.WritingTest do
  use ElxrBBWeb.ConnCase, async: true

  alias ElxrBB.Board

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    {member, ada} = sign_in(conn, "ada#{n}")
    {:ok, bob} = Board.create_user(%{username: "bob#{n}"})
    {:ok, forum} = Board.create_forum(%{name: "Forum #{n}"})
    {:ok, topic} = Board.create_topic(forum.id, bob.id, %{title: "Topic #{n}", body: "By bob"})
    [post] = Board.list_posts(topic.id)

    %{member: member, ada: ada, bob: bob, forum: forum, topic: topic, post: post}
  end

  test "a member can start a topic", %{member: member, ada: ada, forum: forum} do
    {:ok, page, _html} = live(member, "/forums/#{forum.id}")

    html = page |> form("#write", topic: %{title: "Hi", body: "Hello"}) |> render_submit()
    assert html =~ "should be at least 3 character(s)"
    assert has_element?(page, "input[aria-invalid=true][aria-describedby=topic_title-errors]")
    assert has_element?(page, "textarea", "Hello")

    {:ok, _page, html} =
      page
      |> form("#write", topic: %{title: "Hi all", body: "Hello"})
      |> render_submit()
      |> follow_redirect(member)

    assert html =~ "Hi all"
    assert [%{user_id: author}, _topic] = Board.list_topics(forum.id)
    assert author == ada.id
  end

  test "a member can reply, edit and delete", context do
    %{member: member, ada: ada, bob: bob, topic: topic, post: post} = context
    {:ok, page, _html} = live(member, "/topics/#{topic.id}")

    page |> element("#post-#{post.id} button", "Reply") |> render_click()
    assert has_element?(page, "#write label", "Reply to #{bob.username}")
    page |> form("#write", post: %{body: "Hello bob"}) |> render_submit()

    [_, reply] = Board.list_posts(topic.id)
    assert {reply.parent_id, reply.user_id} == {post.id, ada.id}
    assert has_element?(page, ".threads .threads #post-#{reply.id}", "Hello bob")

    page |> element("#post-#{reply.id} button", "Edit") |> render_click()
    assert has_element?(page, "#write textarea", "Hello bob")
    page |> form("#write", post: %{body: "Hello, bob!"}) |> render_submit()
    assert has_element?(page, "#post-#{reply.id}", "Hello, bob!")
    assert has_element?(page, "#write label", "Reply to the topic")

    page |> element("#post-#{reply.id} button", "Delete") |> render_click()
    assert has_element?(page, "#post-#{reply.id}", "This post was deleted.")
  end

  test "what you typed stays while others post", context do
    %{member: member, bob: bob, topic: topic} = context
    {:ok, page, _html} = live(member, "/topics/#{topic.id}")
    [id] = field_id(page)
    page |> form("#write", post: %{body: "Half a sen"}) |> render_change()

    # A new id would be a new field, and the cursor would jump out of the old one.
    assert field_id(page) == [id]
    {:ok, _post} = Board.create_post(topic.id, bob.id, %{body: "Me first"})

    assert render(page) =~ "Me first"
    assert has_element?(page, "#write textarea", "Half a sen")
  end

  defp field_id(page) do
    page
    |> element("#write textarea")
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.attribute("id")
  end

  test "nobody can change another person's post", context do
    %{member: member, topic: topic, post: post} = context
    {:ok, page, _html} = live(member, "/topics/#{topic.id}")
    refute has_element?(page, "#post-#{post.id} button", "Edit")
    refute has_element?(page, "#post-#{post.id} button", "Delete")

    # The buttons are missing, but anyone can send the messages behind them.
    assert render_click(page, "delete", %{"id" => "#{post.id}"}) =~ "You cannot delete that post."
    render_click(page, "edit", %{"id" => "#{post.id}"})
    assert render_submit(page, "save", %{"post" => %{"body" => "Hacked"}}) =~ "You cannot change"

    assert {:ok, %{body: "By bob"}} = Board.fetch_post(post.id)
  end

  test "a visitor can read, and nothing else", context do
    %{conn: conn, forum: forum, topic: topic} = context

    for {path, event, params} <- [
          {"/topics/#{topic.id}", "save", %{"post" => %{"body" => "x"}}},
          {"/forums/#{forum.id}", "create", %{"topic" => %{"title" => "xxx", "body" => "x"}}}
        ] do
      {:ok, page, _html} = live(conn, path)
      refute has_element?(page, "#write")
      assert has_element?(page, "main a[href='/sign-in']", "Sign in")
      render_submit(page, event, params)
    end

    assert [%{post_count: 1}] = Board.list_topics(forum.id)
  end

  test "ten posts a minute are enough", %{member: member, topic: topic} do
    {:ok, page, _html} = live(member, "/topics/#{topic.id}")
    write = fn n -> page |> form("#write", post: %{body: "Post #{n}"}) |> render_submit() end

    # A new minute may begin on the way, and then 20 are allowed. 21 never are.
    for n <- 1..21, do: write.(n)
    assert has_element?(page, ".flash[role=alert]", "Not so fast")
    assert has_element?(page, "textarea", "Post 21")
  end
end
```

"Nobody can change another person's post" does what an attacker would do: it sends the
events without the buttons.

```console run
$ mix check
Result: 102 passed (3 doctests, 99 tests)
```

## What is missing

Members can write now, but they only find out that someone answered if they go and look.
In lesson 14 the forum will tell them.

Only `iex` can open a forum, and nobody can remove a post that isn't their own.
Moderators arrive in lesson 15.

## What to take away

- Check permission where the change is made. A hidden button isn't a check.
- Take the author from the session, never from the form.
- Let the board decide, and show its errors beside the fields.
- Keep what people type in the page's process, so that a lost connection doesn't lose
  their words.
- Test by sending what an attacker would send.

## Exercises

1. Show a preview of a post below the form while someone types. The text already reaches
   the server, so what's left to do? What does it cost when someone types fast?
2. Open the same post for editing in two tabs, and save both. The last one wins, and
   nobody hears about it. Read about `optimistic_lock` in the documentation for
   `Ecto.Changeset`, and warn the second one.
3. Editing counts against the limit for writing, and deleting doesn't count at all. Is
   that right? What could someone do with a script?

---

Next: [Lesson 14, "Notifications"](14-notifications.md).
