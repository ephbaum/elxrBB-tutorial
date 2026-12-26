# Lesson 9: Phoenix in front

The board has everything except a page to look at. In this lesson you put **Phoenix**,
Elixir's web framework, in front of it, so that you can browse the forum and watch a
reply appear in the browser when you post it from `iex`.

It's a long lesson, but most of it connects parts that you've already built. A page in
Phoenix can be a process: it will subscribe to events, enter a place, read from the
store, and handle messages. You'll write quite a few files before there's a page to
open, and "Try it" near the end is where it all comes to life.

Visitors can only read for now. Before they can write you need a way to know who they
are, and that comes with accounts in lesson 12.

Start in the project from [lesson 8](08-counters.md).

## The first dependencies

Until now the project has used nothing but Elixir itself. Edit `mix.exs`:

```diff file=mix.exs
@@ -6,7 +6,9 @@
       app: :elxrbb,
       version: "0.1.0",
       elixir: "~> 1.20",
+      elixirc_paths: elixirc_paths(Mix.env()),
       start_permanent: Mix.env() == :prod,
+      listeners: [Phoenix.CodeReloader],
       aliases: aliases(),
       deps: deps()
     ]
@@ -26,6 +28,10 @@
     ]
   end
 
+  # Code that only the tests need.
+  defp elixirc_paths(:test), do: ["lib", "test/support"]
+  defp elixirc_paths(_env), do: ["lib"]
+
   defp aliases do
     [
       check: [
@@ -39,8 +45,10 @@
   # Run "mix help deps" to learn about dependencies.
   defp deps do
     [
-      # {:dep_from_hexpm, "~> 0.3.0"},
-      # {:dep_from_git, git: "https://github.com/elixir-lang/my_dep.git", tag: "0.1.0"}
+      {:phoenix, "~> 1.8"},
+      {:phoenix_live_view, "~> 1.2"},
+      {:bandit, "~> 1.5"},
+      {:lazy_html, "~> 0.1", only: :test}
     ]
   end
 end
```

**Dependencies** are libraries that your project uses. They come from
[Hex](https://hex.pm), the package registry for Elixir and Erlang.

- `phoenix` receives a request and finds the code that should answer it.
- `phoenix_live_view` is for pages that are processes.
- `bandit` is the web server. It reads HTTP from the network.
- `lazy_html` lets the tests look inside a page.

`"~> 1.8"` allows 1.8 and later versions up to, but not including, 2.0.

`elixirc_paths` says which folders to compile, so that code for the tests stays out
of the real application. `listeners` lets Phoenix notice when you compile from
another terminal.

Fetch them. If Mix asks to install Hex, say yes:

```console run
$ mix deps.get
```

This also writes `mix.lock`, which records the exact version of every library. Commit
that file, so that everyone who works on the project, and the server, use the same
versions.

Two small files need to know about the change. CI has to fetch the libraries as well,
in `.github/workflows/ci.yml`:

```diff file=.github/workflows/ci.yml
@@ -17,4 +17,5 @@
         with:
           version-file: .tool-versions
           version-type: strict
+      - run: mix deps.get --check-locked
       - run: mix check
```

`--check-locked` makes CI fail if `mix.lock` doesn't fit `mix.exs`.

And the formatter can learn to format HTML inside Elixir. Replace `.formatter.exs`:

```elixir file=.formatter.exs
# Used by "mix format"
[
  import_deps: [:phoenix],
  plugins: [Phoenix.LiveView.HTMLFormatter],
  inputs: ["{mix,.formatter}.exs", "{config,lib,test}/**/*.{ex,exs}"]
]
```

## Settings

Settings that differ between your computer, the tests and a real server go in the
`config` folder. Create `config/config.exs`, which is for all of them:

```elixir file=config/config.exs
import Config

config :elxrbb, ElxrBBWeb.Endpoint,
  adapter: Bandit.PhoenixAdapter,
  url: [host: "localhost"],
  render_errors: [formats: [html: ElxrBBWeb.ErrorHTML], layout: false],
  pubsub_server: ElxrBB.PubSub,
  live_view: [signing_salt: "a page is a process"]

# Elixir can read and write JSON by itself.
config :phoenix, :json_library, JSON

import_config "#{config_env()}.exs"
```

Create `config/dev.exs`, for working on your own computer:

```elixir file=config/dev.exs
import Config

# Only this computer can reach the server, so the secret does not need to be one.
config :elxrbb, ElxrBBWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: String.to_integer(System.get_env("PORT", "4000"))],
  code_reloader: true,
  secret_key_base: String.duplicate("not a secret ", 5)
```

And `config/test.exs`:

```elixir file=config/test.exs
import Config

# The tests call the endpoint directly, without opening a port.
config :elxrbb, ElxrBBWeb.Endpoint,
  server: false,
  secret_key_base: String.duplicate("not a secret ", 5)

config :logger, level: :warning
```

Phoenix uses `secret_key_base` to sign cookies, so that a visitor can't change one. On a
real server it must be a real secret, and never in the repository. Lesson 18 sets that
up, and until then there's no `config/prod.exs`.

## Two things that must not fall together

Phoenix brings its own processes, and they have to go somewhere in the supervision tree.
The obvious place is the end of the list, but think about what `:rest_for_one` would do
there. If the board server crashed, everything below it would restart, including the web
server. Every page that anyone had open would lose its connection, over a crash that the
board recovers from in an instant.

The board and the web are two separate parts of the system, so give each its own
place in the tree. Create `lib/elxrbb/board/supervisor.ex`:

```elixir file=lib/elxrbb/board/supervisor.ex
defmodule ElxrBB.Board.Supervisor do
  @moduledoc """
  Looks after the processes that make up one board.
  """

  use Supervisor

  @spec start_link(atom()) :: Supervisor.on_start()
  def start_link(board) do
    Supervisor.start_link(__MODULE__, board, name: __MODULE__)
  end

  @impl true
  def init(board) do
    # Each child needs the ones above it, and restarts if one of them does. The
    # store needs nothing, so no other crash can reach the data. Presence is above
    # the server, because open pages stay open when the server crashes.
    children = [
      {ElxrBB.Board.Store, board},
      ElxrBB.Events,
      ElxrBB.Presence,
      {ElxrBB.Board.Server, board},
      {ElxrBB.Board.Recent, board: board, name: ElxrBB.Board.Recent},
      {ElxrBB.Board.Views, board: board, name: ElxrBB.Board.Views}
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end
end
```

It's the same list as before, moved into a supervisor of its own. Now replace
`lib/elxrbb/application.ex`:

```elixir file=lib/elxrbb/application.ex
defmodule ElxrBB.Application do
  @moduledoc """
  Starts the processes that make up the application.
  """

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      {ElxrBB.Board.Supervisor, :board},
      {Phoenix.PubSub, name: ElxrBB.PubSub},
      ElxrBBWeb.Endpoint
    ]

    # The board and the web server restart separately. A crash of the board must not
    # close the pages that people have open.
    Supervisor.start_link(children, strategy: :one_for_one, name: ElxrBB.Supervisor)
  end
end
```

A supervisor can be the child of another. With `:one_for_one` at the top, a crash
inside the board stays inside the board:

```text
ElxrBB.Supervisor             one_for_one
├── ElxrBB.Board.Supervisor   rest_for_one
│   ├── Store, Events, Presence
│   └── Server, Recent, Views
├── ElxrBB.PubSub
└── ElxrBBWeb.Endpoint        one process for every open page is below here
```

`Phoenix.PubSub` does what your `ElxrBB.Events` does, and by default it also uses `:pg`.
Phoenix needs it for some work of its own. You could rewrite `ElxrBB.Events` on top of
it without anything else noticing, but there's no need to, so it stays as it is.

## How a request finds its page

Create `lib/elxrbb_web.ex`:

```elixir file=lib/elxrbb_web.ex
defmodule ElxrBBWeb do
  @moduledoc """
  The setup that the web modules share.

  `use ElxrBBWeb, :live_view` is short for the lines in `live_view/0` below, and in
  the same way for `:router` and `:html`.
  """

  def router do
    quote do
      use Phoenix.Router, helpers: false

      import Phoenix.LiveView.Router
      import Plug.Conn
      import Phoenix.Controller
    end
  end

  def live_view do
    quote do
      use Phoenix.LiveView

      import ElxrBBWeb.Components
      alias ElxrBBWeb.Layouts

      unquote(verified_routes())
    end
  end

  def html do
    quote do
      use Phoenix.Component

      unquote(verified_routes())
    end
  end

  defp verified_routes do
    quote do
      use Phoenix.VerifiedRoutes,
        endpoint: ElxrBBWeb.Endpoint,
        router: ElxrBBWeb.Router,
        statics: ~w(app.css app.js vendor)
    end
  end

  defmacro __using__(which) when is_atom(which), do: apply(__MODULE__, which, [])
end
```

You'll see `use ElxrBBWeb, :live_view` at the top of every page. It copies in the lines
from the function `live_view`, so that you don't repeat them in each file. `quote` and
`unquote` are how Elixir code writes other code, and that's all you need to know about
them here.

Every request goes through the **endpoint** first. Create
`lib/elxrbb_web/endpoint.ex`:

```elixir file=lib/elxrbb_web/endpoint.ex
defmodule ElxrBBWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :elxrbb

  # The session is a signed cookie: visitors can read it but not change it.
  @session_options [
    store: :cookie,
    key: "_elxrbb_key",
    signing_salt: "board session",
    same_site: "Lax"
  ]

  socket "/live", Phoenix.LiveView.Socket, websocket: [connect_info: [session: @session_options]]

  # Our own files, and the two scripts that come with Phoenix.
  plug Plug.Static, at: "/", from: :elxrbb, only: ~w(app.css app.js)
  plug Plug.Static, at: "/vendor", from: {:phoenix, "priv/static"}, only: ~w(phoenix.min.js)

  plug Plug.Static,
    at: "/vendor",
    from: {:phoenix_live_view, "priv/static"},
    only: ~w(phoenix_live_view.min.js)

  if code_reloading?, do: plug(Phoenix.CodeReloader)

  plug Plug.RequestId
  plug Plug.Telemetry, event_prefix: [:phoenix, :endpoint]
  plug Plug.Head
  plug Plug.Session, @session_options
  plug ElxrBBWeb.Router
end
```

A **plug** is a step that takes a request, does something with it and passes it on. The
request and the response so far are together in one struct, the **connection**, or
`conn`. So the endpoint is a pipeline of plain functions on plain data, like the one in
`slugify`. `Plug.Static` answers when someone asks for a file, and otherwise the request
goes on to the next step.

The last step is the **router**, which picks a page by the address. Create
`lib/elxrbb_web/router.ex`:

```elixir file=lib/elxrbb_web/router.ex
defmodule ElxrBBWeb.Router do
  use ElxrBBWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :put_root_layout, html: {ElxrBBWeb.Layouts, :root}
    plug :protect_from_forgery

    plug :put_secure_browser_headers, %{
      "content-security-policy" =>
        "default-src 'self'; base-uri 'self'; frame-ancestors 'self'; object-src 'none'"
    }
  end

  scope "/", ElxrBBWeb do
    pipe_through :browser

    live_session :public, on_mount: ElxrBBWeb.Online do
      live "/", ForumsLive
      live "/forums/:id", ForumLive
      live "/topics/:id", TopicLive
    end
  end
end
```

The `content-security-policy` header tells the browser to run scripts only from your own
site. It's a second line of defence against **cross-site scripting** (XSS): if someone
ever got a script into a post, the browser would refuse to run it.

### Addresses

Lesson 1 made slugs such as `why-processes`, and its documentation promised that the
address would also carry the id. Create `lib/elxrbb_web/param.ex`:

```elixir file=lib/elxrbb_web/param.ex
defmodule ElxrBBWeb.Param do
  @moduledoc """
  Turns records into the part of a URL that names them, such as `12-why-processes`.

  Only the number counts. The slug is there for people, so a link still works after
  a title changes.
  """

  alias ElxrBB.Board.{Forum, Topic}

  defimpl Phoenix.Param, for: [Forum, Topic] do
    def to_param(record), do: "#{record.id}-#{record.slug}"
  end

  @doc "Reads the id from a URL, or raises an error that visitors see as a 404 page."
  @spec id!(String.t()) :: pos_integer()
  def id!(param) do
    case Integer.parse(param) do
      {id, ""} when id > 0 -> id
      {id, "-" <> _slug} when id > 0 -> id
      _ -> raise ElxrBBWeb.NotFoundError
    end
  end
end
```

`~p"/topics/#{topic}"` is a sigil from Phoenix for writing addresses. The compiler
warns you if no route fits. To put a topic into an address, it needs to know what a
topic looks like there, and it asks the `Phoenix.Param` **protocol**.

A protocol is a function whose code depends on the type of the value. It's close to an
interface, except that you can implement it for a type that you don't own, without an
adapter class in between. Phoenix knows nothing about topics, and `ElxrBB.Board.Topic`
knows nothing about Phoenix. `defimpl` connects the two without changing either.

`id!` goes the other way. `Integer.parse("12-old-title")` gives `{12, "-old-title"}`.
The `!` at the end of a name is a custom in Elixir, and means that the function raises
an error rather than returning one.

Create the error, `lib/elxrbb_web/not_found_error.ex`:

```elixir file=lib/elxrbb_web/not_found_error.ex
defmodule ElxrBBWeb.NotFoundError do
  @moduledoc "Raised for a page that does not exist. Phoenix answers with status 404."

  defexception message: "there is nothing at this address", plug_status: 404
end
```

And the page that it leads to, `lib/elxrbb_web/error_html.ex`:

```elixir file=lib/elxrbb_web/error_html.ex
defmodule ElxrBBWeb.ErrorHTML do
  @moduledoc """
  The page for a request that went wrong. `template` is `"404.html"`, `"500.html"` or
  another status.
  """

  use ElxrBBWeb, :html

  def render(template, assigns) do
    assigns =
      assign(assigns, :message, Phoenix.Controller.status_message_from_template(template))

    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>{@message}</title>
        <link rel="stylesheet" href={~p"/app.css"} />
      </head>
      <body>
        <main>
          <h1>{@message}</h1>
          <p><a href={~p"/"}>Go to the list of forums</a></p>
        </main>
      </body>
    </html>
    """
  end
end
```

## HTML as a function

`~H` holds **HEEx**, which is HTML with Elixir in it. A function that takes a map
called `assigns` and returns HEEx is a **component**. You use it as a tag that starts
with a dot, such as `<.time at={…} />`.

- `{…}` puts in a value, and `@name` is short for `assigns.name`.
- `:if` and `:for` on a tag show it conditionally, or once for each item.
- `attr` above a component declares a value that it takes, and `slot` declares a place
  for content between its tags. The compiler warns you when a tag leaves out something
  required.
- Every value is **escaped**. If a post contains `<script>`, the page shows those
  characters as text and doesn't run them. This is the first line of defence against
  XSS, and you get it without asking.

Create `lib/elxrbb_web/components/layouts.ex`, with the parts that all pages share:

```elixir file=lib/elxrbb_web/components/layouts.ex
defmodule ElxrBBWeb.Layouts do
  @moduledoc "The parts that every page has in common."

  use ElxrBBWeb, :html

  @doc "The HTML document around a page. It is sent once and never updated."
  def root(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="csrf-token" content={Plug.CSRFProtection.get_csrf_token()} />
        <.live_title default="elxrBB" suffix=" · elxrBB">{assigns[:page_title]}</.live_title>
        <link rel="stylesheet" href={~p"/app.css"} />
        <script defer src={~p"/vendor/phoenix.min.js"}>
        </script>
        <script defer src={~p"/vendor/phoenix_live_view.min.js"}>
        </script>
        <script defer src={~p"/app.js"}>
        </script>
      </head>
      <body>
        {@inner_content}
      </body>
    </html>
    """
  end

  @doc "The header and the main area. Each page puts its content inside."
  attr :online, :integer, required: true
  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <a class="skip" href="#content">Skip to content</a>
    <header>
      <.link navigate={~p"/"}>elxrBB</.link>
      <span id="online">{@online} online</span>
    </header>
    <main id="content" tabindex="-1">
      {render_slot(@inner_block)}
    </main>
    """
  end
end
```

The "skip" link is for people who use a keyboard or a screen reader. It lets them
pass over the header on every page.

Create `lib/elxrbb_web/components/components.ex`:

```elixir file=lib/elxrbb_web/components/components.ex
defmodule ElxrBBWeb.Components do
  @moduledoc "The pieces that pages are built from."

  use ElxrBBWeb, :html

  alias ElxrBB.Board.{Event, Server}

  @doc "Shows a time, in a form that both people and programs can read."
  attr :at, DateTime, required: true

  def time(assigns) do
    ~H"""
    <time datetime={DateTime.to_iso8601(@at)}>{Calendar.strftime(@at, "%-d %b %Y, %H:%M")} UTC</time>
    """
  end

  @doc "Shows threads as nested lists. Each thread shows its replies with this same function."
  attr :threads, :list, required: true

  def threads(assigns) do
    ~H"""
    <ol :if={@threads != []} class="threads">
      <li :for={%{post: post, replies: replies} <- @threads}>
        <article id={"post-#{post.id}"}>
          <p :if={post.deleted_at} class="deleted">This post was deleted.</p>
          <div :if={!post.deleted_at}>
            <p class="meta">
              <strong>{username(post.user_id)}</strong>
              <.time at={post.inserted_at} />
              <span :if={post.edited_at}>(edited)</span>
            </p>
            <p class="body">{post.body}</p>
          </div>
        </article>
        <.threads threads={replies} />
      </li>
    </ol>
    """
  end

  @doc "Says in words what happened."
  @spec describe(Event.t()) :: String.t()
  def describe(%Event{} = event) do
    who = username(event.actor_id)

    case event.type do
      :user_joined -> "#{who} joined"
      :forum_created -> "The forum “#{event.record.name}” opened"
      :topic_started -> "#{who} started “#{event.record.title}”"
      :reply_posted -> "#{who} replied in “#{title(event.topic_id)}”"
      :post_edited -> "#{who} edited a post in “#{title(event.topic_id)}”"
      :post_deleted -> "#{who} deleted a post in “#{title(event.topic_id)}”"
    end
  end

  @doc "Writes a number with its noun: `1 post`, `2 posts`."
  @spec count(non_neg_integer(), String.t()) :: String.t()
  def count(1, noun), do: "1 #{noun}"
  def count(n, noun), do: "#{n} #{noun}s"

  @spec username(pos_integer() | nil) :: String.t()
  def username(id) do
    case Server.fetch_user(:board, id) do
      {:ok, user} -> user.username
      {:error, _reason} -> "someone"
    end
  end

  # An event may come from another node, whose records are not in our store.
  defp title(topic_id) do
    case Server.fetch_topic(:board, topic_id) do
      {:ok, topic} -> topic.title
      {:error, _reason} -> "another topic"
    end
  end
end
```

`threads` is lesson 5 again. A thread is a post and its replies, so the component shows
a post and then uses itself for the replies.

`describe` turns an event into a sentence. The event is all it needs, because lesson 6
gave every event a type, an actor and a place.

## The first live page

Create `lib/elxrbb_web/live/forums_live.ex`:

```elixir file=lib/elxrbb_web/live/forums_live.ex
defmodule ElxrBBWeb.ForumsLive do
  @moduledoc "The front page: every forum, and what happened lately."

  use ElxrBBWeb, :live_view

  alias ElxrBB.Board.{Recent, Server}
  alias ElxrBB.Events

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Events.subscribe(:board)

    {:ok, assign(socket, forums: Server.list_forums(:board), recent: Recent.list())}
  end

  @impl true
  def handle_info({:event, event}, socket) do
    recent = Enum.take(Enum.uniq([event | socket.assigns.recent]), 20)
    {:noreply, assign(socket, forums: Server.list_forums(:board), recent: recent)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app online={@online}>
      <h1>Forums</h1>
      <p :if={@forums == []}>There are no forums yet.</p>
      <ul class="cards">
        <li :for={forum <- @forums}>
          <h2><.link navigate={~p"/forums/#{forum}"}>{forum.name}</.link></h2>
          <p :if={forum.description}>{forum.description}</p>
        </li>
      </ul>

      <section aria-labelledby="recent">
        <h2 id="recent">Recent activity</h2>
        <p :if={@recent == []}>Nothing has happened yet.</p>
        <ul>
          <li :for={event <- @recent}>{describe(event)} <.time at={event.at} /></li>
        </ul>
      </section>
    </Layouts.app>
    """
  end
end
```

This is a **LiveView**: a process that holds the state of one page in one browser. Its
state lives in a struct called the **socket**, which each callback takes and returns.
Inside it's a GenServer, and you know its parts:

| GenServer | LiveView |
| --- | --- |
| `init` | `mount` |
| The state | `socket.assigns` |
| `handle_info` | `handle_info` |
| | `render`, which turns the state into HTML |

When `assigns` changes, `render` runs again. LiveView works out which parts of the page
are different and sends only those to the browser. You never write code to update the
page. You change the state, and the page follows.

**`mount` runs twice.** The first time, it answers an ordinary HTTP request with
complete HTML, so the page shows at once and search engines can read it. Then the
browser opens a WebSocket, a new process starts for this page, and `mount` runs
again there. `connected?(socket)` is only true the second time. Subscribing the first
time would be pointless, since that process ends as soon as the HTML is sent.

Notice the order in `mount`: subscribe first, then read, for the reason that lesson 6
gave. An event that arrives in between can be in `recent` twice, and `Enum.uniq` removes
it.

## Who is online, on every page

Every page should count as someone who is present. You could put that in each `mount`,
but there's a place for things that all pages do. Create `lib/elxrbb_web/online.ex`:

```elixir file=lib/elxrbb_web/online.ex
defmodule ElxrBBWeb.Online do
  @moduledoc """
  Makes every page count as present, and keeps `@online` and `@readers` up to date.

  The router runs `on_mount/4` before each page's own `mount/3`.
  """

  import Phoenix.Component, only: [assign: 2]
  import Phoenix.LiveView, only: [attach_hook: 4, connected?: 1]

  alias ElxrBB.Presence

  def on_mount(:default, _params, _session, socket) do
    if connected?(socket) do
      Presence.watch()
      Presence.enter(:board, nil)
    end

    socket =
      socket
      |> assign(place: :board)
      |> count_people()
      |> attach_hook(:online, :handle_info, &handle_info/2)

    {:cont, socket}
  end

  @doc "Also marks the page as being in `place`. `@readers` then counts the people there."
  def enter(socket, place) do
    if connected?(socket), do: Presence.enter(:board, nil, place)
    socket |> assign(place: place) |> count_people()
  end

  # Someone came or went. The page itself does not need to see this message.
  defp handle_info({_ref, change, {_board, _place, _user_id}, _pids}, socket)
       when change in [:join, :leave] do
    {:halt, count_people(socket)}
  end

  defp handle_info(_message, socket), do: {:cont, socket}

  defp count_people(socket) do
    assign(socket, online: people(:board), readers: people(socket.assigns.place))
  end

  defp people(place) do
    length(Presence.users(:board, place)) + Presence.guests(:board, place)
  end
end
```

The router names this module in `live_session`, so `on_mount` runs before the `mount`
of every page. `attach_hook` lets it look at each message first. `:halt` means "I have
dealt with this one", and `:cont` passes it on to the page.

There's no code for leaving. The page's process ends when the browser goes away, and
lesson 7 does the rest.

## Forums and topics

Create `lib/elxrbb_web/live/forum_live.ex`:

```elixir file=lib/elxrbb_web/live/forum_live.ex
defmodule ElxrBBWeb.ForumLive do
  @moduledoc "One forum and its topics."

  use ElxrBBWeb, :live_view

  alias ElxrBB.Board.Server
  alias ElxrBB.Events
  alias ElxrBBWeb.{NotFoundError, Param}

  @impl true
  def mount(%{"id" => param}, _session, socket) do
    id = Param.id!(param)
    if connected?(socket), do: Events.subscribe(:board, {:forum, id})

    case Server.fetch_forum(:board, id) do
      {:ok, forum} -> {:ok, socket |> assign(forum: forum, page_title: forum.name) |> load()}
      {:error, _reason} -> raise NotFoundError
    end
  end

  @impl true
  def handle_info({:event, _event}, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    assign(socket, topics: Server.list_topics(:board, socket.assigns.forum.id))
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app online={@online}>
      <h1>{@forum.name}</h1>
      <p :if={@forum.description}>{@forum.description}</p>
      <p :if={@topics == []}>There are no topics yet.</p>
      <ul class="cards">
        <li :for={topic <- @topics} id={"topic-#{topic.id}"}>
          <h2><.link navigate={~p"/topics/#{topic}"}>{topic.title}</.link></h2>
          <p class="meta">
            by {username(topic.user_id)}
          </p>
          <p class="meta">
            {count(topic.post_count, "post")} · {count(topic.view_count, "view")}
          </p>
        </li>
      </ul>
    </Layouts.app>
    """
  end
end
```

And `lib/elxrbb_web/live/topic_live.ex`:

```elixir file=lib/elxrbb_web/live/topic_live.ex
defmodule ElxrBBWeb.TopicLive do
  @moduledoc "One topic and its posts."

  use ElxrBBWeb, :live_view

  alias ElxrBB.Board.{Server, Thread, Views}
  alias ElxrBB.Events
  alias ElxrBBWeb.{NotFoundError, Online, Param}

  @impl true
  def mount(%{"id" => param}, _session, socket) do
    id = Param.id!(param)
    if connected?(socket), do: Events.subscribe(:board, {:topic, id})

    case Server.fetch_topic(:board, id) do
      {:ok, topic} ->
        if connected?(socket), do: Views.add(id)

        socket =
          socket
          |> Online.enter({:topic, id})
          |> assign(topic: topic, page_title: topic.title, news: nil)
          |> load()

        {:ok, socket}

      {:error, _reason} ->
        raise NotFoundError
    end
  end

  @impl true
  def handle_info({:event, event}, socket) do
    {:noreply, socket |> assign(news: describe(event)) |> load()}
  end

  defp load(socket) do
    posts = Server.list_posts(:board, socket.assigns.topic.id)
    assign(socket, threads: Thread.build(posts))
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app online={@online}>
      <h1>{@topic.title}</h1>
      <p class="meta" id="readers">{@readers} reading this now</p>
      <.threads threads={@threads} />
      <p class="news" role="status">{@news}</p>
    </Layouts.app>
    """
  end
end
```

When an event arrives, both pages read the list again instead of adding the one post
that they were told about. That's a little more work for the server, and much harder to
get wrong. The event says that something changed, and the store says what's true.

`role="status"` makes a screen reader say "bob replied" when the text changes. Someone
who can't see the new post appear should still find out about it.

## A script and some style

The browser needs a few lines to open the WebSocket. Create `priv/static/app.js`:

```js file=priv/static/app.js
// Connects the page to its process on the server.
const csrfToken = document.querySelector("meta[name='csrf-token']").content

const liveSocket = new LiveView.LiveSocket("/live", Phoenix.Socket, {
  params: { _csrf_token: csrfToken },
})

liveSocket.connect()
```

`Phoenix` and `LiveView` come from the two scripts in the layout, which are part of
the libraries that you installed.

Create `priv/static/app.css`:

```css file=priv/static/app.css
:root {
  color-scheme: light dark;
  --line: light-dark(#d5d5dc, #44444f);
  --quiet: light-dark(#5a5a66, #ababb8);
  --link: light-dark(#5b2a86, #cda5f3);
}

body {
  margin: 0 auto;
  max-width: 46rem;
  padding: 1rem;
  font: 1rem/1.6 system-ui, sans-serif;
  overflow-wrap: anywhere;
}

header {
  display: flex;
  justify-content: space-between;
  border-bottom: 1px solid var(--line);
  padding-bottom: 0.5rem;
}

header a { font-weight: bold; }
a { color: var(--link); }
main:focus { outline: none; }
h1 { line-height: 1.2; }
h2 { font-size: 1.1rem; margin: 0; }

.skip { position: absolute; left: -999rem; }
.skip:focus { position: static; }
.meta, time { color: var(--quiet); font-size: 0.875rem; margin: 0; }
.cards { list-style: none; padding: 0; }
.cards li { border-bottom: 1px solid var(--line); padding: 0.75rem 0; }
.cards p { margin: 0; }
section { margin-top: 2rem; }

.threads { list-style: none; padding: 0; }
.threads .threads { border-left: 2px solid var(--line); padding-left: 1rem; }
article { padding: 0.5rem 0; }
.body { margin: 0; white-space: pre-line; }
.deleted { color: var(--quiet); font-style: italic; margin: 0; }
.news:not(:empty) { border-top: 1px solid var(--line); padding-top: 0.5rem; }
```

## Try it

```console
$ iex -S mix phx.server
```

Open <http://localhost:4000>. There are no forums yet. Keep the browser where you can
see it, and type this in `iex`:

```elixir example
alias ElxrBB.Board.Server
{:ok, ada} = Server.create_user(:board, %{username: "ada"})
{:ok, forum} = Server.create_forum(:board, %{name: "Elixir & OTP"})
{:ok, topic} = Server.create_topic(:board, forum.id, ada.id, %{title: "Tabs or spaces?", body: "Well?"})
```

The forum appears in the browser as you press Enter. Go to the topic, and reply:

```elixir example
{:ok, reply} = Server.create_post(:board, topic.id, ada.id, %{body: "Nobody?"})
```

Open the same topic in a second window, and "1 reading this now" becomes 2.

Now keep the page open, and crash the board:

```elixir example
Process.exit(Process.whereis(:board), :kill)
Server.create_post(:board, topic.id, ada.id, %{body: "Still here."})
```

If the second line fails, you were faster than the supervisor, so run it again. The
terminal also shows an error from `Views`, which tried to save its last counts to a
server that was already gone. The browser doesn't notice any of it: the page's process
kept running, its subscription is in `Events`, the posts are in the store, and the new
reply appears.

## Test it

Create `test/support/conn_case.ex`, the setup that all page tests share:

```elixir file=test/support/conn_case.ex
defmodule ElxrBBWeb.ConnCase do
  @moduledoc """
  The setup for tests that ask for pages.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      import Phoenix.ConnTest
      import Phoenix.LiveViewTest

      @endpoint ElxrBBWeb.Endpoint
    end
  end

  setup do
    %{conn: Phoenix.ConnTest.build_conn()}
  end
end
```

And `test/elxrbb_web/pages_test.exs`:

```elixir file=test/elxrbb_web/pages_test.exs
defmodule ElxrBBWeb.PagesTest do
  use ElxrBBWeb.ConnCase, async: true

  alias ElxrBB.Board.{Server, Views}

  # The pages show the application's own board, which these tests share. Each test
  # makes its own forum, with names that no other test uses.
  setup do
    n = System.unique_integer([:positive])
    {:ok, ada} = Server.create_user(:board, %{username: "ada#{n}"})

    {:ok, forum} =
      Server.create_forum(:board, %{name: "Forum #{n}", description: "All about #{n}"})

    {:ok, topic} =
      Server.create_topic(:board, forum.id, ada.id, %{title: "Topic #{n}", body: "First post"})

    %{ada: ada, forum: forum, topic: topic}
  end

  test "a visitor can go from the front page to a topic", context do
    %{conn: conn, forum: forum, topic: topic} = context
    {:ok, front, _html} = live(conn, "/")

    {:ok, page, html} =
      front |> element("a", forum.name) |> render_click() |> follow_redirect(conn)

    assert html =~ forum.description

    {:ok, _page, html} =
      page |> element("a", topic.title) |> render_click() |> follow_redirect(conn)

    assert html =~ "First post"
  end

  test "a forum opens on the front page while you look at it", %{conn: conn} do
    {:ok, front, _html} = live(conn, "/")
    name = "Brand new #{System.unique_integer([:positive])}"
    {:ok, _forum} = Server.create_forum(:board, %{name: name})

    assert has_element?(front, "h2 a", name)
    assert has_element?(front, "li", "The forum “#{name}” opened")
  end

  test "a reply appears on the topic and forum pages without a reload", context do
    %{conn: conn, ada: ada, forum: forum, topic: topic} = context
    {:ok, topic_page, _html} = live(conn, "/topics/#{topic.id}")
    {:ok, forum_page, _html} = live(conn, "/forums/#{forum.id}")
    assert has_element?(forum_page, "#topic-#{topic.id}", "1 post ")

    [first] = Server.list_posts(:board, topic.id)
    attrs = %{body: "A reply", parent_id: first.id}
    {:ok, reply} = Server.create_post(:board, topic.id, ada.id, attrs)

    assert has_element?(topic_page, ".threads .threads #post-#{reply.id}", "A reply")
    assert has_element?(topic_page, "[role=status]", "#{ada.username} replied")
    assert has_element?(forum_page, "#topic-#{topic.id}", "2 posts")
  end

  test "a deleted post leaves a placeholder", %{conn: conn, ada: ada, topic: topic} do
    {:ok, page, _html} = live(conn, "/topics/#{topic.id}")
    [post] = Server.list_posts(:board, topic.id)
    {:ok, _post} = Server.delete_post(:board, post.id, ada.id)

    assert has_element?(page, "#post-#{post.id}", "This post was deleted.")
    refute render(page) =~ "First post"
  end

  test "what people write is shown as text, not run as HTML", context do
    %{conn: conn, ada: ada, topic: topic} = context
    {:ok, _} = Server.create_post(:board, topic.id, ada.id, %{body: "<script>alert(1)</script>"})

    html = conn |> get("/topics/#{topic.id}") |> html_response(200)
    assert html =~ "&lt;script&gt;alert(1)&lt;/script&gt;"
    refute html =~ "<script>alert"
  end

  test "readers are counted while their page is open", %{conn: conn, topic: topic} do
    {:ok, first, _html} = live(conn, "/topics/#{topic.id}")
    assert has_element?(first, "#readers", "1 reading")

    {:ok, second, _html} = live(conn, "/topics/#{topic.id}")
    assert has_element?(first, "#readers", "2 reading")

    watch = ElxrBB.Presence.watch()
    GenServer.stop(second.pid)
    place = {:topic, topic.id}
    assert_receive {^watch, :leave, {:board, ^place, nil}, _pids}
    assert has_element?(first, "#readers", "1 reading")
  end

  test "a visit is one view, although the page is rendered twice", context do
    %{conn: conn, topic: topic} = context
    {:ok, _page, _html} = live(conn, "/topics/#{topic.id}")
    Views.flush()

    assert {:ok, %{view_count: 1}} = Server.fetch_topic(:board, topic.id)
  end

  test "the address works with any slug, and links use the right one", context do
    %{conn: conn, forum: forum, topic: topic} = context
    assert conn |> get("/topics/#{topic.id}-old-title") |> html_response(200)

    html = conn |> get("/forums/#{forum.id}") |> html_response(200)
    assert html =~ ~s(href="/topics/#{topic.id}-#{topic.slug}")
  end

  test "an address that leads nowhere is a 404", %{conn: conn} do
    for path <- ["/topics/999999", "/topics/hello", "/forums/-1", "/forums/1x"] do
      {404, _headers, body} = assert_error_sent(404, fn -> get(conn, path) end)
      assert body =~ "Not Found"
    end

    assert conn |> get("/nothing") |> html_response(404) =~ "Not Found"
  end
end
```

These tests need no browser and no network. `live` starts the page's process,
`render_click` sends it what a browser would send, and `has_element?` looks at the
result.

The test with two nodes has to give the second node its settings, because that's a new
BEAM that has read no files. Edit `test/elxrbb/cluster_test.exs`:

```diff file=test/elxrbb/cluster_test.exs
@@ -19,6 +19,8 @@
       :peer.start_link(%{name: :second, host: ~c"127.0.0.1", args: [~c"-setcookie", cookie]})
 
     :ok = :erpc.call(node, :code, :add_paths, [:code.get_path()])
+    config = for app <- [:phoenix, :elxrbb], do: {app, Application.get_all_env(app)}
+    :ok = :erpc.call(node, Application, :put_all_env, [config])
     {:ok, _apps} = :erpc.call(node, Application, :ensure_all_started, [:elxrbb])
 
     %{peer: peer, node: node}
```

```console run
$ mix check
Result: 71 passed (4 doctests, 67 tests)
```

## How this differs from a new Phoenix project

Most people start with `mix phx.new`, which writes all of these files for you, and
several more. You wrote them by hand to see what each one does. A generated project also
has:

- tools that combine and shrink scripts and styles, and a set of ready-made
  components
- translations, a dashboard, and a library for sending email
- a page that reloads itself when you change its code

You'll add what the forum needs, when it needs it. If you open a generated project now,
you should recognize most of it.

## What is missing

Stop `iex` and start it again, and the forum is empty. It's time for a database. In
lesson 10, PostgreSQL takes the place of the store, and the pages from this lesson will
hardly have to change.

## What to take away

- A LiveView is a process. It has state, it receives messages, and it ends when the
  page is closed.
- Change the state, and the page follows.
- `mount` runs twice. Subscribe, enter and count only when the page is connected.
- Put parts that should fail separately under separate supervisors.
- Treat an event as a sign to look again, not as the truth.

## Exercises

1. Show the names of the topics on the front page, under each forum. Which events must
   the page react to now?
2. Every time someone arrives or leaves, every open page counts everyone again. With
   1,000 pages open, how much work is one arrival? How could one process do the counting
   for all of them?

---

Next: [Lesson 10, "PostgreSQL behind"](10-postgresql-behind.md).
