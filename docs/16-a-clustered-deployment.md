# Lesson 16: A clustered deployment

The forum works on your machine. In this last lesson it moves to a server: two nodes
behind HTTPS, and a way to replace them with a new version while people are writing.

You need [Docker](https://docs.docker.com/get-started/get-docker/) with Compose, which
you have already used for PostgreSQL. On Windows, run the commands of this lesson in
WSL2.

Start in the project from [lesson 15](15-pagination-and-search.md).

## The plan

```text
             HTTPS            HTTP
visitors ───────────▶ proxy ───────▶ node_a ◀──┐
                        │                      │ Erlang distribution
                        └──────────▶ node_b ◀──┘
                                       │
                         both ───▶ PostgreSQL
```

- A **reverse proxy** takes all requests. It speaks HTTPS and passes each request to a
  node that is well.
- Two nodes run the same code. They are connected like the two in your cluster tests, so
  an event on one reaches the pages on the other.
- PostgreSQL holds everything that has to last.

All of this runs on one server here. That already lets you deploy without a pause, and
one node can crash. It does not help if the server itself dies. For that you would put
the nodes on different machines and let someone else run the database. The application
would stay the same, because it only knows names and addresses from its settings.

## Settings that are not in the code

Two libraries are new. Edit `mix.exs`:

```diff file=mix.exs
@@ -55,6 +55,8 @@
       {:oban, "~> 2.24"},
       {:req, "~> 0.7"},
       {:swoosh, "~> 1.19"},
+      {:gen_smtp, "~> 1.3"},
+      {:dns_cluster, "~> 0.2"},
       {:pbkdf2_elixir, "~> 2.3"},
       {:phoenix_ecto, "~> 4.6"},
       {:lazy_html, "~> 0.1", only: :test}
```

- `dns_cluster` connects the nodes.
- `gen_smtp` sends emails with SMTP, which every mail service understands.

```console run
$ mix deps.get
```

Create `config/prod.exs`, for what is the same on every server:

```elixir file=config/prod.exs
import Config

# The proxy speaks HTTPS with the visitors, and plain HTTP with us. It says in a header
# which one the visitor used. Phoenix sends those who used HTTP to HTTPS, and tells
# browsers to remember that.
config :elxrbb, ElxrBBWeb.Endpoint,
  force_ssl: [
    rewrite_on: [:x_forwarded_proto],
    exclude: [paths: ["/health"]]
  ]

config :elxrbb, ElxrBB.Mailer, adapter: Swoosh.Adapters.SMTP
config :swoosh, local: false

config :logger, level: :info
```

With `force_ssl`, Phoenix also sends the header `strict-transport-security`. A browser
that has seen it will not use plain HTTP for your forum again, not even if somebody asks
it to.

What differs between servers, and everything secret, comes from the environment. Edit
`config/runtime.exs`:

```diff file=config/runtime.exs
@@ -7,3 +7,41 @@
 if config_env() != :test do
   config :elxrbb, ElxrBB.ChatRoom, url: System.get_env("CHAT_URL")
 end
+
+if config_env() == :prod do
+  host = System.fetch_env!("HOST")
+  smtp_host = System.fetch_env!("SMTP_HOST")
+
+  config :elxrbb, ElxrBB.Repo,
+    url: System.fetch_env!("DATABASE_URL"),
+    ssl: System.get_env("DATABASE_SSL") == "true",
+    pool_size: String.to_integer(System.get_env("POOL_SIZE", "10"))
+
+  config :elxrbb, ElxrBBWeb.Endpoint,
+    server: true,
+    url: [scheme: "https", host: host, port: 443],
+    http: [ip: {0, 0, 0, 0}, port: 4000],
+    secret_key_base: System.fetch_env!("SECRET_KEY_BASE")
+
+  # Without TLS, anyone on the way could read the sign-in links.
+  config :elxrbb, ElxrBB.Mailer,
+    from: {"elxrBB", System.fetch_env!("MAIL_FROM")},
+    relay: smtp_host,
+    port: String.to_integer(System.get_env("SMTP_PORT", "587")),
+    username: System.get_env("SMTP_USERNAME", ""),
+    password: System.get_env("SMTP_PASSWORD", ""),
+    auth: if(System.get_env("SMTP_USERNAME", "") == "", do: :never, else: :always),
+    tls: if(System.get_env("SMTP_TLS") == "never", do: :never, else: :always),
+    tls_options: [
+      verify: :verify_peer,
+      cacerts: :public_key.cacerts_get(),
+      server_name_indication: String.to_charlist(smtp_host),
+      customize_hostname_check: [
+        match_fun: :public_key.pkix_verify_hostname_match_fun(:https)
+      ],
+      depth: 5
+    ]
+
+  # The name that leads to all nodes.
+  config :elxrbb, :cluster, System.get_env("CLUSTER_NAME")
+end
```

`fetch_env!` stops the start if something is missing. That is what you want: a node that
does not start is noticed at once, and one that cannot send emails is noticed a week
later.

## Find the other node

Edit `lib/elxrbb/application.ex`:

```diff file=lib/elxrbb/application.ex
@@ -12,6 +12,7 @@
       {ElxrBB.Board.Supervisor, :board},
       {Oban, Application.fetch_env!(:elxrbb, Oban)},
       {Phoenix.PubSub, name: ElxrBB.PubSub},
+      {DNSCluster, query: Application.get_env(:elxrbb, :cluster) || :ignore},
       ElxrBB.RateLimit,
       ElxrBBWeb.Endpoint
     ]
```

`DNSCluster` asks for the addresses behind a name every few seconds, and connects to
each one that it does not know yet. On your own machine there is no such name, and
`:ignore` starts nothing.

For that to work, every node has to be named after its address. Create
`rel/env.sh.eex`, which runs before the node starts:

```bash file=rel/env.sh.eex
#!/bin/sh
# Names this node after its address, which is what the others find when they look up
# CLUSTER_NAME.
export RELEASE_DISTRIBUTION=name
export RELEASE_NODE="elxrbb@$(hostname -i | cut -d' ' -f1)"
```

Nodes only talk to others that know the same secret, the **cookie**. It has nothing to
do with cookies in a browser. Whoever has it can run any code on your nodes, and what
they say to each other is not encrypted. So the nodes belong in a private network, and
the ports for this must never be open to the internet.

## Who is there, and is all well?

Your limits from lesson 12 count by address. But now each request comes from the proxy,
so all visitors would share one. Create `lib/elxrbb_web/client_ip.ex`:

```elixir file=lib/elxrbb_web/client_ip.ex
defmodule ElxrBBWeb.ClientIP do
  @moduledoc """
  Finds out which address a visitor comes from.

  In production, every connection comes from the proxy, which writes the address of
  the visitor into the `x-forwarded-for` header. Anybody can send that header, so this
  can only be trusted because the proxy replaces it, and because nobody can reach the
  application without going through the proxy.
  """

  import Phoenix.LiveView, only: [get_connect_info: 2]

  @type t :: :inet.ip_address() | {:net, tuple()} | nil

  @spec get(Plug.Conn.t() | Phoenix.LiveView.Socket.t()) :: t()
  def get(%Plug.Conn{} = conn), do: find(conn.req_headers, conn.remote_ip)

  # Only `mount` can call this.
  def get(%Phoenix.LiveView.Socket{} = socket) do
    peer = get_connect_info(socket, :peer_data)
    find(get_connect_info(socket, :x_headers) || [], peer && peer.address)
  end

  defp find(headers, peer) do
    with {_name, value} <- List.keyfind(headers, "x-forwarded-for", 0),
         last = value |> String.split(",") |> List.last() |> String.trim(),
         {:ok, ip} <- :inet.parse_strict_address(String.to_charlist(last)) do
      network(ip)
    else
      _ -> peer && network(peer)
    end
  end

  # One IPv6 customer gets at least 2^64 addresses. They count as one.
  defp network({a, b, c, d, _, _, _, _}), do: {:net, {a, b, c, d}}
  defp network(ip), do: ip
end
```

Use it where the address was read before. Edit `lib/elxrbb_web/session_controller.ex`:

```diff file=lib/elxrbb_web/session_controller.ex
@@ -9,7 +9,7 @@
   use ElxrBBWeb, :controller
 
   alias ElxrBB.Accounts
-  alias ElxrBBWeb.{Auth, Limits}
+  alias ElxrBBWeb.{Auth, ClientIP, Limits}
 
   def create(conn, %{"token" => token}) when is_binary(token) do
     case Accounts.sign_in_with_link(token) do
@@ -20,7 +20,7 @@
 
   def create(conn, %{"email" => email, "password" => password})
       when is_binary(email) and is_binary(password) do
-    with {:limit, :ok} <- {:limit, Limits.password(conn.remote_ip, email)},
+    with {:limit, :ok} <- {:limit, Limits.password(ClientIP.get(conn), email)},
          {:ok, token} <- Accounts.sign_in_with_password(email, password) do
       welcome(conn, token)
     else
```

Edit `lib/elxrbb_web/live/sign_in_live.ex`:

```diff file=lib/elxrbb_web/live/sign_in_live.ex
@@ -4,11 +4,11 @@
   use ElxrBBWeb, :live_view
 
   alias ElxrBB.Accounts
-  alias ElxrBBWeb.Limits
+  alias ElxrBBWeb.{ClientIP, Limits}
 
   @impl true
   def mount(_params, _session, socket) do
-    %{address: ip} = get_connect_info(socket, :peer_data)
+    ip = ClientIP.get(socket)
     form = to_form(%{}, as: "link")
     {:ok, assign(socket, page_title: "Sign in", sent_to: nil, form: form, ip: ip)}
   end
```

And `lib/elxrbb_web/live/search_live.ex`:

```diff file=lib/elxrbb_web/live/search_live.ex
@@ -9,12 +9,11 @@
   use ElxrBBWeb, :live_view
 
   alias ElxrBB.Search
-  alias ElxrBBWeb.{Limits, Param}
+  alias ElxrBBWeb.{ClientIP, Limits, Param}
 
   @impl true
   def mount(_params, _session, socket) do
-    %{address: ip} = get_connect_info(socket, :peer_data)
-    {:ok, assign(socket, page_title: "Search", ip: ip)}
+    {:ok, assign(socket, page_title: "Search", ip: ClientIP.get(socket))}
   end
 
   @impl true
```

The proxy also has to know which nodes can work. Create `lib/elxrbb_web/health.ex`:

```elixir file=lib/elxrbb_web/health.ex
defmodule ElxrBBWeb.Health do
  @moduledoc """
  Answers `/health`, so that the proxy knows whether this node can serve visitors.
  """

  @behaviour Plug

  import Plug.Conn

  @impl true
  def init(opts), do: opts

  @impl true
  def call(%{path_info: ["health"]} = conn, _opts) do
    case ElxrBB.Repo.query("SELECT 1", [], timeout: 1_000, log: false) do
      {:ok, _result} -> conn |> send_resp(200, "ok") |> halt()
      {:error, _reason} -> conn |> send_resp(503, "no database") |> halt()
    end
  end

  def call(conn, _opts), do: conn
end
```

A **plug** is the small part that Phoenix applications are made of: a function that
takes a `conn` and returns one. `halt` says that no other plug has to look at it. Edit
`lib/elxrbb_web/endpoint.ex`:

```diff file=lib/elxrbb_web/endpoint.ex
@@ -13,7 +13,9 @@
   ]
 
   socket "/live", Phoenix.LiveView.Socket,
-    websocket: [connect_info: [:peer_data, session: @session_options]]
+    websocket: [connect_info: [:peer_data, :x_headers, session: @session_options]]
+
+  plug ElxrBBWeb.Health
 
   # Our own files, and the scripts that come with Phoenix.
   plug Plug.Static, at: "/", from: :elxrbb, only: ~w(app.css app.js)
```

## A release

On the server there is no Mix and no source code. `mix release` puts your compiled
application, its libraries and Erlang itself into one folder, a **release**. You start
it with `bin/elxrbb start`.

Without Mix there is no `mix ecto.migrate` either. Create `lib/elxrbb/release.ex`:

```elixir file=lib/elxrbb/release.ex
defmodule ElxrBB.Release do
  @moduledoc """
  Tasks for a server, where there is no Mix.

      bin/elxrbb eval "ElxrBB.Release.migrate()"
  """

  @app :elxrbb

  @doc "Brings the database up to date. Only one node at a time can do this."
  @spec migrate() :: :ok
  def migrate, do: with_repos(&Ecto.Migrator.run(&1, :up, all: true))

  @doc "Undoes the migrations that are newer than `version`."
  @spec rollback(pos_integer()) :: :ok
  def rollback(version), do: with_repos(&Ecto.Migrator.run(&1, :down, to_exclusive: version))

  # Starts only the database connection, and not the forum.
  defp with_repos(fun) do
    {:ok, _apps} = Application.ensure_all_started(:ssl)
    :ok = Application.ensure_loaded(@app)

    for repo <- Application.fetch_env!(@app, :ecto_repos) do
      {:ok, _result, _apps} = Ecto.Migrator.with_repo(repo, fun)
    end

    :ok
  end
end
```

Files in `rel/overlays` are copied into the release. Create `rel/overlays/bin/health`:

```bash file=rel/overlays/bin/health
#!/bin/bash
# Asks this node whether it can serve visitors.
exec 3<>/dev/tcp/127.0.0.1/4000 || exit 1
printf 'GET /health HTTP/1.0\r\n\r\n' >&3
read -r _ status _ <&3
[ "$status" = 200 ]
```

Create `Dockerfile`:

```dockerfile file=Dockerfile
# Builds a release, then copies it into a smaller image without the source code.
FROM elixir:1.20.5-otp-29 AS build
WORKDIR /app
ENV MIX_ENV=prod
RUN mix local.hex --force && mix local.rebar --force

# Docker keeps the result of each step. As long as these files stay the same, the
# dependencies are not built again.
COPY mix.exs mix.lock ./
COPY config/config.exs config/prod.exs config/
RUN mix deps.get --only prod --check-locked && mix deps.compile

COPY config/runtime.exs config/
COPY lib lib
COPY priv priv
COPY rel rel
RUN mix release

FROM elixir:1.20.5-otp-29-slim
# The certificates that prove who a mail server or a website is.
COPY --from=build /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/
WORKDIR /app
USER nobody
ENV RELEASE_TMP=/tmp
COPY --from=build --chown=nobody /app/_build/prod/rel/elxrbb ./
HEALTHCHECK --interval=5s --start-period=30s --start-interval=1s CMD ["bash", "bin/health"]
CMD ["bin/elxrbb", "start"]
```

The first part builds, and the second part keeps only the result. Your source code and
the tools are not in the final image, and the forum does not run as `root`. Both parts
start from the same version of Debian, because Erlang uses libraries of the system.

Create `.dockerignore`. It keeps everything else away from Docker, above all `.env`:

```text file=.dockerignore
*
!config
!lib
!priv
!rel
!mix.exs
!mix.lock
```

## The whole setup

Create `compose.yml`:

```yaml file=compose.yml
# The whole forum on one server: a database, two nodes, and a proxy in front of them.
# The settings come from the file .env, which is never committed.
name: elxrbb

x-node: &node
  build: .
  image: elxrbb
  restart: unless-stopped
  # Time to finish requests and jobs before Docker ends the process.
  stop_grace_period: 40s
  environment:
    HOST:
    SECRET_KEY_BASE:
    RELEASE_COOKIE:
    DATABASE_URL: ecto://postgres:${DATABASE_PASSWORD}@db/elxrbb
    CLUSTER_NAME: node
    MAIL_FROM:
    SMTP_HOST:
    SMTP_PORT:
    SMTP_USERNAME:
    SMTP_PASSWORD:
    SMTP_TLS:
    CHAT_URL:
  # Both nodes answer to this name, and that is how they find each other.
  networks:
    default:
      aliases: [node]

services:
  db:
    image: postgres:18
    restart: unless-stopped
    environment:
      POSTGRES_DB: elxrbb
      POSTGRES_PASSWORD: ${DATABASE_PASSWORD}
    volumes: ["db:/var/lib/postgresql"]
    healthcheck:
      test: ["CMD", "pg_isready", "-U", "postgres", "-d", "elxrbb"]
      interval: 2s
      retries: 30

  node_a: *node
  node_b: *node

  proxy:
    image: caddy:2
    restart: unless-stopped
    environment:
      HOST:
    ports: ["80:80", "443:443"]
    volumes:
      - ./Caddyfile:/etc/caddy/Caddyfile:ro
      - certificates:/data

volumes:
  db:
  certificates:
```

- `&node` gives a part of the file a name, and `*node` repeats it. So both nodes have
  the same settings.
- Only the proxy has `ports`. Nobody outside can reach the database or a node, and that
  is why `ClientIP` may believe the header.
- `stop_grace_period` is for a node that is told to stop. It takes no new requests,
  finishes the ones it has, saves the views it has counted, and waits for its jobs. You
  got all of that from supervisors, which stop their children in order.

Create `Caddyfile`:

```text file=Caddyfile
# Caddy gets a certificate for the domain by itself, and renews it.
{$HOST} {
	encode

	reverse_proxy node_a:4000 node_b:4000 {
		health_uri /health
		health_interval 2s
		# If a node cannot be reached, try the other one.
		lb_try_duration 5s
	}
}
```

[Caddy](https://caddyserver.com) is a small proxy that gets certificates from Let's
Encrypt by itself. It replaces the `x-forwarded-for` header that a visitor may have
sent. If you use another proxy, check that it does the same.

Create `.env.example`, which shows what has to be set:

```text file=.env.example
# Copy this to .env and fill it in. "openssl rand -hex 32" makes a good secret.
HOST=forum.example.com
SECRET_KEY_BASE=
RELEASE_COOKIE=
DATABASE_PASSWORD=
MAIL_FROM=forum@example.com
SMTP_HOST=
SMTP_USERNAME=
SMTP_PASSWORD=
```

And edit `.gitignore`, so that the real one is never committed:

```diff file=.gitignore
@@ -22,3 +22,6 @@
 # Ignore package tarball (built via "mix hex.build").
 elxrbb-*.tar
 
+
+# The secrets of the server.
+/.env
```

## Replace a node while people are writing

Create `bin/deploy`:

```bash file=bin/deploy
#!/bin/sh
# Builds the forum and replaces the running nodes, one after the other. Visitors stay
# connected to the other one in the meantime. If a step fails, the rest does not happen.
set -eu
cd "$(dirname "$0")/.."

docker compose build node_a
docker compose up --detach --wait db
docker compose run --rm --no-deps node_a bin/elxrbb eval "ElxrBB.Release.migrate()"

for node in node_a node_b; do
  docker compose up --detach --no-deps --wait "$node"
done

docker compose up --detach proxy
```

```console run
$ chmod +x bin/deploy
```

This is a **rolling deployment**. While `node_a` restarts, everyone is on `node_b`, and
the other way around. `--wait` waits for the health check. If the new version does not
start, the script stops there, and the old `node_b` goes on.

A page that was open on the old node loses its connection and connects to the other one.
The new process gets the address of the page, and the text that somebody was typing. You
prepared for that in lesson 12, with `phx-change`.

For a short time, both versions run against one database that has already changed. So
the old code has to be able to live with the new tables:

- **Adding is safe.** The old code does not know about a new column with a default.
- **Removing takes two deployments.** The first one brings code that does not use the
  column any more. The second one removes it.
- **Renaming is adding and removing.**

Nodes with different versions also send each other events. The same rule applies: a new
kind of event should not crash an old page.

## Test it

Create `test/elxrbb_web/proxy_test.exs`:

```elixir file=test/elxrbb_web/proxy_test.exs
defmodule ElxrBBWeb.ProxyTest do
  use ElxrBBWeb.ConnCase, async: true

  import Plug.Conn, only: [put_req_header: 3]

  alias ElxrBBWeb.ClientIP

  defp ip(conn, header), do: conn |> put_req_header("x-forwarded-for", header) |> ClientIP.get()

  test "the visitor's address is the one that the proxy added last", %{conn: conn} do
    assert ip(conn, "203.0.113.7") == {203, 0, 113, 7}
    assert ip(conn, "1.2.3.4, 203.0.113.7") == {203, 0, 113, 7}
  end

  test "without a proxy, it is the address of the connection", %{conn: conn} do
    assert ClientIP.get(conn) == conn.remote_ip
    assert ip(conn, "nonsense") == conn.remote_ip
  end

  test "all addresses of one IPv6 network count as one", %{conn: conn} do
    assert ip(conn, "2001:db8:1:2::1") == ip(conn, "2001:db8:1:2:ffff::9")
    assert ip(conn, "2001:db8:1:2::1") != ip(conn, "2001:db8:1:3::1")
  end

  test "pages see it too", %{conn: conn} do
    from = &put_req_header(conn, "x-forwarded-for", &1)
    search = fn conn -> conn |> live("/search?q=nowhere") |> elem(2) end

    for _ <- 1..121, do: search.(from.("203.0.113.8"))
    assert search.(from.("203.0.113.9")) =~ "Nothing was found"
  end

  test "the health check answers without a page", %{conn: conn} do
    assert conn |> get("/health") |> response(200) == "ok"
  end
end
```

```console run
$ mix check
Result: 157 passed (3 doctests, 154 tests)
```

A test cannot tell you whether the setup works. For that, you start it. Create
`compose.local.yml`, which adds a mailbox:

```yaml file=compose.local.yml
# For trying the setup on your own computer. Emails stay in a mailbox that you can read
# at http://localhost:8025.
services:
  mail:
    image: axllent/mailpit
    ports: ["127.0.0.1:8025:8025"]
```

And `.env.local.example`:

```text file=.env.local.example
# For trying the setup on your own computer: "cp .env.local.example .env". Everybody can
# read these secrets, so never use them on a server.
COMPOSE_PATH_SEPARATOR=:
COMPOSE_FILE=compose.yml:compose.local.yml
HOST=localhost
SECRET_KEY_BASE=not-a-secret-not-a-secret-not-a-secret-not-a-secret-not-a-secret-
RELEASE_COOKIE=not-a-secret
DATABASE_PASSWORD=not-a-secret
MAIL_FROM=forum@localhost
SMTP_HOST=mail
SMTP_PORT=1025
SMTP_TLS=never
```

CI can do the same after every change. Edit `.github/workflows/ci.yml`:

```diff file=.github/workflows/ci.yml
@@ -29,3 +29,15 @@
           version-type: strict
       - run: mix deps.get --check-locked
       - run: mix check
+
+  # Starts the whole setup, as on a server.
+  deploy:
+    runs-on: ubuntu-24.04
+    steps:
+      - uses: actions/checkout@v5
+      - run: cp .env.local.example .env
+      - run: docker compose up --detach mail
+      - run: bin/deploy
+      - run: curl --fail --insecure --silent --show-error --retry 5 --retry-all-errors https://localhost/
+      - if: failure()
+        run: docker compose logs
```

## Try it

Stop the server on your machine if it is still running, and then:

```console
$ cp .env.local.example .env
$ docker compose up --detach mail
$ bin/deploy
```

Open <https://localhost>. Your browser warns you, because for this name Caddy had to make
a certificate by itself. Sign in, with the email that arrives at
<http://localhost:8025>. Then ask a node whom it knows:

```console
$ docker compose exec node_a bin/elxrbb rpc "IO.inspect(Node.list())"
[:"elxrbb@172.18.0.5"]
```

`remote` gives you an `iex` inside a running node. Use it to make yourself an admin, as
in lesson 14:

```console
$ docker compose exec node_a bin/elxrbb remote
```

Now for the best part. Open a topic in two windows and start to write a reply. Change
something that you can see, for example a heading, and run `bin/deploy` again. The text is
still there when it has finished. On the machine where this was written, a script asked
for a page 222 times during a deployment, and got an answer every time.

Then try the opposite, and end a node without a warning:

```console
$ docker compose kill node_a
```

The forum goes on. `docker compose up --detach node_a` brings the node back.

When you are done, `docker compose down --volumes` removes everything, **including the
database**.

## On a real server

1. Rent a server with Docker on it, and point a domain at its address.
2. Open only the ports 80 and 443, and the one for SSH.
3. Copy the project there, for example with `git clone`.
4. Copy `.env.example` to `.env` and fill it in. A mail service gives you the values for
   SMTP. Make each secret with `openssl rand -hex 32`, and keep a copy in a safe place.
5. Run `bin/deploy`, and make yourself an admin.

Before you invite anyone, set up backups. This writes the whole database into one file:

```console
$ docker compose exec -T db pg_dump --username postgres --format custom elxrbb > forum.dump
```

Run it every night, keep the files on another machine, and restore one now and then. A
backup that nobody has ever restored is only a hope.

## What is missing

You can run this, and people can use it. These are the next things that a forum with
real members needs:

- **Deleting an account.** People have a right to that in many countries. Think about
  what happens to their posts, and to answers that quote them.
- **Watching it.** Phoenix, Ecto and Oban report what they do through `:telemetry`, and
  tools such as Prometheus can collect that. Start with a service that opens `/health`
  every minute and tells you when it fails.
- **Updates.** Run `mix hex.audit` and `mix hex.outdated` regularly, and build the image
  again to get a newer Debian.

## What to take away

- A release contains everything that it needs to run.
- Secrets and addresses come from the environment, and a missing one stops the start.
- Trust a header only if you know who wrote it.
- Replace nodes one by one, and change tables so that the old code still works.
- Keep the ports between nodes private.

## Exercises

1. Show the version that is running at `/health`. Where can the release get the git
   commit from?
2. The limits count per node, so two nodes allow twice as much. Move the counters into
   PostgreSQL. What does that cost, and for which limits is it worth it?
3. Let members delete their account. Which tables know about a person? Look at jobs and
   at the audit log, too.

---

That was the last lesson. You began with a function that turned a title into a slug, and
now you have a forum: processes that watch each other, events that cross machines, jobs
that survive a crash, and pages that stay open while you replace the code behind them.

You know what is underneath, too. When you join a team with a large Elixir system, you
will recognize the pieces. Now build something of your own.
