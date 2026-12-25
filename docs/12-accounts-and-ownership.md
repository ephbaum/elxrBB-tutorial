# Lesson 12: Accounts and ownership

Until now, only someone with `iex` could post, and they could post as anybody. In this
lesson people sign in, and write for themselves.

Since lesson 5, the board has refused to let one user change another's post. But it
has always believed what it was told about who was asking. Now you find out who that
really is.

Start in the project from [lesson 11](11-reliable-events-with-oban.md).

## The plan

A person types their email address, and you send them a link. Whoever opens the link
can read mail at that address, so they are signed in. If they are new, they choose a
username first.

This has some advantages over passwords. There is nothing to remember, to forget or to
leak. Signing up and signing in are the same step. And everyone's address is known to
work. The price is a short wait for an email, so members who prefer a password can add
one.

Phoenix has a generator for accounts, `mix phx.gen.auth`. It writes about 1,500 lines,
and as many again for the tests. You will write a smaller version with the same ideas,
so that you know what the generated code is for when you meet it. The end of the
lesson compares the two.

## Install what you need

Edit `mix.exs`:

```diff file=mix.exs
@@ -54,6 +54,9 @@
       {:postgrex, "~> 0.20"},
       {:oban, "~> 2.24"},
       {:req, "~> 0.7"},
+      {:swoosh, "~> 1.19"},
+      {:pbkdf2_elixir, "~> 2.3"},
+      {:phoenix_ecto, "~> 4.6"},
       {:lazy_html, "~> 0.1", only: :test}
     ]
   end
```

- `swoosh` writes and sends emails.
- `pbkdf2_elixir` turns passwords into something safe to store.
- `phoenix_ecto` lets a form on a page show the errors of a changeset.

```console run
$ mix deps.get
```

If the compiler warns about code inside `pbkdf2_elixir`, you can ignore that. It is
the library's business and not yours.

Edit `config/config.exs`:

```diff file=config/config.exs
@@ -6,10 +6,19 @@
 # whose server disappeared while it ran is started again.
 config :elxrbb, Oban,
   repo: ElxrBB.Repo,
-  queues: [chat: 1],
+  queues: [chat: 1, email: 5, cleanup: 1],
+  cron: [crontab: [{"@daily", ElxrBB.Accounts.Cleanup}]],
   pruner: [max_age: {7, :days}],
   lifeline: [rescue_after: {5, :minutes}]
 
+# Emails are kept in memory, to read at /dev/mailbox.
+config :elxrbb, ElxrBB.Mailer, adapter: Swoosh.Adapters.Local
+config :elxrbb, ElxrBB.Accounts.SignInEmail, from: {"elxrBB", "forum@localhost"}
+config :swoosh, :api_client, Swoosh.ApiClient.Req
+
+# How slow it is to hash a password. This is what OWASP recommends for SHA-512.
+config :pbkdf2_elixir, rounds: 220_000
+
 config :elxrbb, ElxrBBWeb.Endpoint,
   adapter: Bandit.PhoenixAdapter,
   url: [host: "localhost"],
@@ -20,4 +29,7 @@
 # Elixir can read and write JSON by itself.
 config :phoenix, :json_library, JSON
 
+# These never appear in the log.
+config :phoenix, :filter_parameters, ["password", "token"]
+
 import_config "#{config_env()}.exs"
```

The local adapter sends no email anywhere. It keeps each one in memory, and gives you
a page to read them. A real mail service comes in lesson 16. `cron` starts a job at
fixed times, and you will write that job below. `rounds` makes the library slower than
it is by default, for a reason that you will see soon.

Create `lib/elxrbb/mailer.ex`:

```elixir file=lib/elxrbb/mailer.ex
defmodule ElxrBB.Mailer do
  use Swoosh.Mailer, otp_app: :elxrbb
end
```

## Two sides of one person

Create `priv/repo/migrations/20260103000000_create_accounts.exs`:

```elixir file=priv/repo/migrations/20260103000000_create_accounts.exs
defmodule ElxrBB.Repo.Migrations.CreateAccounts do
  use Ecto.Migration

  def change do
    create table(:accounts) do
      add :user_id, references(:users), null: false
      add :email, :text, null: false
      add :password_hash, :text
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:accounts, [:user_id])
    create unique_index(:accounts, [:email])

    create table(:links) do
      add :email, :text, null: false
      add :token_hash, :binary, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:links, [:token_hash])

    create table(:sessions) do
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :token_hash, :binary, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:sessions, [:token_hash])
    create index(:sessions, [:account_id])
  end
end
```

Why not add an email address to the table `users`? A user is public. Pages load users
to show names, and events carry them to every node. If the address were a field there,
sooner or later it would end up somewhere that it should not be. The **account** is a
separate record, and only the code for signing in ever loads it.

Create `lib/elxrbb/accounts/account.ex`:

```elixir file=lib/elxrbb/accounts/account.ex
defmodule ElxrBB.Accounts.Account do
  @moduledoc """
  The private side of a member: how they sign in.

  The public side is the `ElxrBB.Board.User` that belongs to it. Nothing in here is
  ever shown to anyone else.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "accounts" do
    belongs_to :user, ElxrBB.Board.User
    field :email, :string
    field :password, :string, virtual: true, redact: true
    field :password_hash, :string, redact: true
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  @doc """
  Checks an email address.

  Only an email that arrives can prove that an address is right, so this looks for
  obvious mistakes and nothing more.
  """
  @spec email(t(), map()) :: Ecto.Changeset.t()
  def email(account, attrs) do
    account
    |> cast(attrs, [:email])
    |> update_change(:email, &normalize/1)
    |> validate_required([:email])
    |> validate_length(:email, max: 160)
    |> validate_format(:email, ~r/\A[!-?A-~]+@[!-?A-~]+\z/, message: "must be an email address")
    |> unique_constraint(:email)
  end

  @doc "Checks a new password, and replaces it with its hash."
  @spec password(t(), map()) :: Ecto.Changeset.t()
  def password(account, attrs) do
    account
    |> cast(attrs, [:password])
    |> validate_required([:password])
    |> validate_length(:password, min: 12, max: 200)
    |> hash_password()
  end

  @doc "Returns an address in the form that the database keeps."
  @spec normalize(String.t() | nil) :: String.t() | nil
  def normalize(nil), do: nil
  def normalize(email), do: email |> String.trim() |> String.downcase()

  defp hash_password(%{valid?: true, changes: %{password: password}} = changeset) do
    changeset
    |> put_change(:password_hash, Pbkdf2.hash_pwd_salt(password))
    |> delete_change(:password)
  end

  defp hash_password(changeset), do: changeset
end
```

`virtual: true` marks a field that exists in the struct but not in the table. The
password is there only for as long as it takes to check it. `redact: true` hides a
field when a struct is printed, for example in a log.

### Passwords

Never store a password. Store its **hash**, which is the result of a function that is
easy to run forwards and practically impossible to run backwards. To check a password,
hash what the person typed and compare.

An attacker who steals the hashes can still guess, by hashing millions of likely
passwords. Two things work against that. Each hash includes some random data, the
**salt**, so that the same password looks different for every member. And the function
is slow on purpose. Half a second does not bother someone who signs in, but it
ruins the day of someone who wants to try a billion. How slow it should be changes as
computers get faster, so look it up. The 220,000 rounds in the configuration are the
advice of OWASP, a group that collects good practice for safe websites, at the end of
2026.

That is also why the only rule here is a minimum length. Rules such as "one digit and
one symbol" mostly produce `Password1!`.

## Tokens

A **token** is a long random value that proves something about whoever has it. You need
two kinds. A sign-in link has one in its address, and every browser that is signed in
has one in its cookie. Create `lib/elxrbb/accounts/token.ex`:

```elixir file=lib/elxrbb/accounts/token.ex
defmodule ElxrBB.Accounts.Token do
  @moduledoc """
  Secrets that prove who someone is, without a password.

  The person gets the token. The database keeps only its hash, so a stolen copy of
  the database signs nobody in.
  """

  @doc "Makes a token that nobody can guess, and returns it with its hash."
  @spec generate() :: {String.t(), binary()}
  def generate do
    token = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    {token, hash(token)}
  end

  @spec hash(String.t()) :: binary()
  def hash(token), do: :crypto.hash(:sha256, token)
end
```

If someone could read the database, tokens stored there would let them sign in as
anyone. So here too, the database gets only the hash. A fast function is fine this
time. Nobody can guess 32 random bytes, however quickly they try.

Create `lib/elxrbb/accounts/link.ex`:

```elixir file=lib/elxrbb/accounts/link.ex
defmodule ElxrBB.Accounts.Link do
  @moduledoc "A sign-in link that was sent to an email address, and not used yet."

  use Ecto.Schema

  @type t :: %__MODULE__{}

  schema "links" do
    field :email, :string
    field :token_hash, :binary, redact: true
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
```

And `lib/elxrbb/accounts/session.ex`:

```elixir file=lib/elxrbb/accounts/session.ex
defmodule ElxrBB.Accounts.Session do
  @moduledoc "One browser in which someone is signed in."

  use Ecto.Schema

  @type t :: %__MODULE__{}

  schema "sessions" do
    belongs_to :account, ElxrBB.Accounts.Account
    field :token_hash, :binary, redact: true
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
```

A **session** is one browser in which someone is signed in. Because it is a row in a
table, you can end it by deleting the row. If the cookie simply said "this is ada",
you could never take that back.

## Accounts

Create `lib/elxrbb/accounts.ex`:

```elixir file=lib/elxrbb/accounts.ex
defmodule ElxrBB.Accounts do
  @moduledoc """
  Who someone is, and how they prove it.

  Everyone can sign in with a link that is sent to their email address. Following the
  first one also creates the account. A password is an extra that members can add.
  """

  import Ecto.Query

  alias ElxrBB.Accounts.{Account, Link, Session, SignInEmail, Token}
  alias ElxrBB.{Board, Repo}

  @link_minutes 15
  @session_days 14
  @recent_minutes 20

  def link_minutes, do: @link_minutes

  ## Links

  @doc """
  Sends a sign-in link to `attrs["email"]`.

  The answer is the same whether or not the address has an account, so nobody can use
  this to find out who is a member.
  """
  @spec request_link(map()) :: {:ok, String.t()} | {:error, Ecto.Changeset.t()}
  def request_link(attrs) do
    changeset = Account.email(%Account{}, attrs)

    with {:ok, %{email: email}} <- Ecto.Changeset.apply_action(changeset, :insert),
         {:ok, _job} <- Oban.insert(SignInEmail.new(%{email: email})) do
      {:ok, email}
    end
  end

  @doc "Saves a new link for `email` and returns its token."
  @spec create_link(String.t()) :: String.t()
  def create_link(email) do
    {token, hash} = Token.generate()
    Repo.insert!(%Link{email: email, token_hash: hash})
    token
  end

  @doc """
  Says whom a link is for, without using it up.

  Returns `{:member, email}`, or `{:new, email}` if the address has no account yet.
  """
  @spec check_link(String.t()) :: {:member | :new, String.t()} | :error
  def check_link(token) do
    case Repo.one(valid_link(token)) do
      nil -> :error
      %{email: email} -> {if(account_exists?(email), do: :member, else: :new), email}
    end
  end

  @doc """
  Creates the account for a link, together with the board user. `attrs` holds the
  `"username"`. The link stays valid, so that
  `sign_in_with_link/1` can use it next.
  """
  @spec register(String.t(), map()) ::
          {:ok, Board.User.t()} | {:error, Ecto.Changeset.t() | :invalid_link}
  def register(token, attrs) do
    case Repo.one(valid_link(token)) do
      nil ->
        {:error, :invalid_link}

      %{email: email} ->
        Board.create_user(attrs, fn user ->
          %Account{user_id: user.id} |> Account.email(%{email: email}) |> Repo.insert()
        end)
    end
  end

  @doc "Uses up a link and starts a session. Returns the token for the browser to keep."
  @spec sign_in_with_link(String.t()) :: {:ok, String.t()} | :error
  def sign_in_with_link(token) do
    # Deleting and reading in one step means that a link can only ever work once.
    with {1, [email]} <- Repo.delete_all(from l in valid_link(token), select: l.email),
         %Account{} = account <- Repo.get_by(Account, email: email) do
      {:ok, create_session(account)}
    else
      _ -> :error
    end
  end

  defp valid_link(token) do
    from l in Link,
      where: l.token_hash == ^Token.hash(token),
      where: l.inserted_at > ago(@link_minutes, "minute")
  end

  defp account_exists?(email), do: Repo.exists?(from a in Account, where: a.email == ^email)

  ## Passwords

  @doc "Starts a session for the owner of `email`, if `password` is right."
  @spec sign_in_with_password(String.t(), String.t()) :: {:ok, String.t()} | :error
  def sign_in_with_password(email, password) do
    account =
      if String.printable?(email), do: Repo.get_by(Account, email: Account.normalize(email))

    if account && account.password_hash do
      if Pbkdf2.verify_pass(password, account.password_hash),
        do: {:ok, create_session(account)},
        else: :error
    else
      # Take as long as with a real account, so that the time gives nothing away.
      Pbkdf2.no_user_verify()
      :error
    end
  end

  @doc """
  Sets a password, and signs the member out everywhere except in `session`.

  Links that were sent before stop working. Returns the sessions that ended. The member has to have signed in recently, so that
  nobody can do this at a computer that was left alone.
  """
  @spec set_password(Session.t(), map()) ::
          {:ok, [Session.t()]} | {:error, Ecto.Changeset.t() | :sign_in_again}
  def set_password(session, attrs) do
    if recent?(session) do
      Repo.transact(fn ->
        with {:ok, account} <- session.account |> Account.password(attrs) |> Repo.update() do
          others = from s in Session, where: s.account_id == ^account.id and s.id != ^session.id
          {_count, ended} = Repo.delete_all(from s in others, select: s)
          Repo.delete_all(from l in Link, where: l.email == ^account.email)
          {:ok, ended}
        end
      end)
    else
      {:error, :sign_in_again}
    end
  end

  @doc "Says whether the member signed in a short time ago."
  @spec recent?(Session.t()) :: boolean()
  def recent?(session) do
    DateTime.diff(DateTime.utc_now(), session.inserted_at, :minute) < @recent_minutes
  end

  ## Sessions

  defp create_session(account) do
    {token, hash} = Token.generate()
    Repo.insert!(%Session{account_id: account.id, token_hash: hash})
    token
  end

  @doc "Finds the session of a browser, with its account and board user."
  @spec fetch_session(String.t() | nil) :: {:ok, Session.t()} | :error
  def fetch_session(nil), do: :error

  def fetch_session(token) do
    query =
      from s in Session,
        where: s.token_hash == ^Token.hash(token),
        where: s.inserted_at > ago(@session_days, "day"),
        preload: [account: :user]

    case Repo.one(query) do
      nil -> :error
      session -> {:ok, session}
    end
  end

  @doc "Ends a session, and returns it if it existed."
  @spec sign_out(String.t()) :: Session.t() | nil
  def sign_out(token) do
    query = from s in Session, where: s.token_hash == ^Token.hash(token), select: s
    {_count, sessions} = Repo.delete_all(query)
    List.first(sessions)
  end

  @doc "Deletes links and sessions that are too old to use."
  @spec delete_expired() :: :ok
  def delete_expired do
    Repo.delete_all(from l in Link, where: l.inserted_at <= ago(@link_minutes, "minute"))
    Repo.delete_all(from s in Session, where: s.inserted_at <= ago(@session_days, "day"))
    :ok
  end
end
```

Some of this looks strange until you think about who might misuse it:

- **`request_link` always gives the same answer.** If it said "no such member", anyone
  could check which of their colleagues use the forum.
- **`check_link` does not use up the link, and `sign_in_with_link` does.** Some mail
  programs open every link in a message to look for danger. The person would then
  arrive at a link that had already been used.
- **`sign_in_with_link` deletes the link and reads it in one step.** Reading first and
  deleting second would let two clicks at the same moment both succeed. You know that
  mistake by now.
- **`sign_in_with_password` does the slow work even if there is no account.** Otherwise
  a quick "no" would mean that the address is unknown.
- **`set_password` needs a recent sign-in.** Someone who finds an open laptop should
  not be able to take over the account. It also ends all other sessions and cancels the
  links that are still open, in case the member is setting a password because somebody
  else got in.

`register` saves an account and a board user. Both have to exist or neither, and the
board announces new users after its transaction. So the board has to save the account
too, without knowing what it is. Edit `lib/elxrbb/board.ex`:

```diff file=lib/elxrbb/board.ex
@@ -21,11 +21,18 @@
 
   ## Changing
 
-  @doc "Adds a user. Usernames that differ only by case count as the same name."
-  @spec create_user(map()) :: {:ok, User.t()} | invalid()
-  def create_user(attrs) do
+  @doc """
+  Adds a user. Usernames that differ only by case count as the same name.
+
+  Pass a function as `also` to save something else with the user. It runs in the
+  same transaction, and the user is not saved if it returns an error.
+  """
+  @spec create_user(map(), (User.t() -> {:ok, term()} | invalid())) ::
+          {:ok, User.t()} | invalid()
+  def create_user(attrs, also \\ fn _user -> {:ok, nil} end) do
     change(:user_joined, fn ->
-      with {:ok, user} <- %User{} |> User.changeset(attrs) |> Repo.insert() do
+      with {:ok, user} <- %User{} |> User.changeset(attrs) |> Repo.insert(),
+           {:ok, _result} <- also.(user) do
         {:ok, {user, user}}
       end
     end)
```

`\\` gives an argument a default value. Everything that called `create_user` with one
argument still works.

## Send the link

Create `lib/elxrbb/accounts/sign_in_email.ex`:

```elixir file=lib/elxrbb/accounts/sign_in_email.ex
defmodule ElxrBB.Accounts.SignInEmail do
  @moduledoc """
  Sends someone a link to sign in.

  The job holds only the address. It makes the link when it runs, so the token is
  never stored, and the link is fresh even if the email was delayed.
  """

  # An address gets one email a minute, however often somebody asks. After a few
  # minutes without success the person has given up, and so does the job.
  use Oban.Worker, queue: :email, max_attempts: 5, unique: [period: 60, keys: [:email]]
  use ElxrBBWeb, :verified_routes

  import Swoosh.Email

  alias ElxrBB.{Accounts, Mailer}

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"email" => email}}) do
    token = Accounts.create_link(email)

    new()
    |> to(email)
    |> from(Application.fetch_env!(:elxrbb, __MODULE__)[:from])
    |> subject("Sign in to elxrBB")
    |> text_body("""
    Open this page to sign in:

    #{url(~p"/sign-in/#{token}")}

    It works once, for #{Accounts.link_minutes()} minutes. If you did not ask for it, you can ignore this email.
    """)
    |> Mailer.deliver()
  end

  @impl Oban.Worker
  def timeout(_job), do: :timer.seconds(30)
end
```

This is a second worker for Oban, with other needs than the first:

- **The job makes the token.** If you made it earlier and put it in the job, it would
  sit in the jobs table as plain text, and all that care with hashes would be for
  nothing.
- **It gives up early.** A chat message is still useful after nine hours, but a
  sign-in link is not.
- **It is unique.** Oban does not save a second job for the same address within a
  minute. Without that, anyone could use your form to fill a stranger's mailbox.

It is not in the `@workers` list from lesson 11, because nothing has happened on the
board. `request_link` saves the job itself.

Create `lib/elxrbb/accounts/cleanup.ex`, which runs once a day:

```elixir file=lib/elxrbb/accounts/cleanup.ex
defmodule ElxrBB.Accounts.Cleanup do
  @moduledoc "Deletes links and sessions that are too old to use."

  use Oban.Worker, queue: :cleanup, max_attempts: 3

  @impl Oban.Worker
  def perform(_job), do: ElxrBB.Accounts.delete_expired()
end
```

With two servers, Oban makes sure that only one of them starts it.

## Not too often

A program can try thousands of passwords while a person tries three. The slow hash
helps, but it is better to count, and to stop answering. That is a **rate limit**. Create
`lib/elxrbb/rate_limit.ex`:

```elixir file=lib/elxrbb/rate_limit.ex
defmodule ElxrBB.RateLimit do
  @moduledoc """
  Counts how often something happens, and says when it is too often.

  Time is cut into windows. Each key has one counter in an ETS table for each window.
  Every node counts for itself, and a restart forgets everything. That is good enough
  to slow someone down, which is all that this is for.
  """

  use GenServer

  @cleanup :timer.minutes(1)

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Counts one more use of `key`. At most `limit` are allowed in each window of `seconds`."
  @spec hit(term(), pos_integer(), pos_integer()) :: :ok | :error
  def hit(key, limit, seconds, now \\ System.system_time(:second)) do
    window = div(now, seconds)
    row = {key, seconds, window}
    count = :ets.update_counter(__MODULE__, row, 1, {row, 0, (window + 1) * seconds})
    if count <= limit, do: :ok, else: :error
  rescue
    # The table is missing while this process restarts. Do not lock everyone out.
    ArgumentError -> :ok
  end

  @doc "Forgets the windows that have ended."
  @spec cleanup(integer()) :: non_neg_integer()
  def cleanup(now \\ System.system_time(:second)) do
    :ets.select_delete(__MODULE__, [{{:_, :_, :"$1"}, [{:"=<", :"$1", now}], [true]}])
  end

  @impl true
  def init(nil) do
    :ets.new(__MODULE__, [:named_table, :public, write_concurrency: true])
    schedule()
    {:ok, nil}
  end

  @impl true
  def handle_info(:cleanup, state) do
    cleanup()
    schedule()
    {:noreply, state}
  end

  defp schedule, do: Process.send_after(self(), :cleanup, @cleanup)
end
```

This is the ETS counter from lesson 8, with the time as part of the key. Two servers
would each count for themselves, so together they allow twice as much. That still stops
a program that guesses.

Edit `lib/elxrbb/application.ex`:

```diff file=lib/elxrbb/application.ex
@@ -12,6 +12,7 @@
       {ElxrBB.Board.Supervisor, :board},
       {Oban, Application.fetch_env!(:elxrbb, Oban)},
       {Phoenix.PubSub, name: ElxrBB.PubSub},
+      ElxrBB.RateLimit,
       ElxrBBWeb.Endpoint
     ]
 
```

And create `lib/elxrbb_web/limits.ex`, with all limits in one place:

```elixir file=lib/elxrbb_web/limits.ex
defmodule ElxrBBWeb.Limits do
  @moduledoc """
  How often visitors may do the things that can be abused.

  The limits for an address on the internet are higher, because a whole school or
  office can share one.
  """

  alias ElxrBB.Accounts.Account
  alias ElxrBB.Board.User
  alias ElxrBB.RateLimit

  @quarter 15 * 60

  @doc "Before a sign-in link is sent."
  @spec link(term(), term()) :: :ok | :error
  def link(ip, email), do: both({:link, ip}, 30, {:link, name(email)}, 3)

  @doc "Before a password is checked."
  @spec password(term(), term()) :: :ok | :error
  def password(ip, email), do: both({:password, ip}, 30, {:password, name(email)}, 5)

  @doc "Before a member writes something."
  @spec write(User.t()) :: :ok | :error
  def write(user), do: RateLimit.hit({:write, user.id}, 10, 60)

  defp both(key1, limit1, key2, limit2) do
    with :ok <- RateLimit.hit(key1, limit1, @quarter), do: RateLimit.hit(key2, limit2, @quarter)
  end

  # Different spellings of an address count as one. The hash is short, however long the
  # text was, so nobody can fill the memory with it.
  defp name(email) when is_binary(email),
    do: :crypto.hash(:sha256, Account.normalize(email))

  defp name(_email), do: nil
end
```

Attempts are counted twice, because there are two ways to guess: many passwords for one
account, or one common password for many accounts. The first is stopped by the email
address, and the second by the address on the internet.

A limit can also be turned against people. If five wrong passwords closed an account,
anyone could lock you out. Here they only close the way in through a password, and the
link still works.

## From cookie to person

Create `lib/elxrbb_web/auth.ex`:

```elixir file=lib/elxrbb_web/auth.ex
defmodule ElxrBBWeb.Auth do
  @moduledoc """
  Connects a browser to a session.

  The router runs `on_mount/4` before every page. It sets `@current_session` and
  `@current_account`, which are `nil` for a visitor who is not signed in.
  """

  use ElxrBBWeb, :verified_routes

  import Phoenix.Component, only: [assign: 2]
  import Phoenix.LiveView, only: [put_flash: 3, redirect: 2]
  import Plug.Conn

  alias ElxrBB.Accounts

  def on_mount(:default, _params, browser, socket) do
    {:cont, assign_session(socket, browser["token"])}
  end

  # For pages that only members may see.
  def on_mount(:required, _params, browser, socket) do
    socket = assign_session(socket, browser["token"])

    if socket.assigns.current_account do
      {:cont, socket}
    else
      {:halt, socket |> put_flash(:error, "Sign in first.") |> redirect(to: ~p"/sign-in")}
    end
  end

  defp assign_session(socket, token) do
    case Accounts.fetch_session(token) do
      {:ok, session} -> assign(socket, current_session: session, current_account: session.account)
      :error -> assign(socket, current_session: nil, current_account: nil)
    end
  end

  @doc """
  Remembers a session in the browser's cookie.

  Everything that was in the cookie goes. Otherwise someone could prepare a cookie on
  a shared computer, and still know it after another person has signed in.
  """
  def sign_in(conn, token) do
    {:ok, session} = Accounts.fetch_session(token)

    conn
    |> end_session()
    |> put_session(:token, token)
    |> put_session(:live_socket_id, socket_id(session))
  end

  @doc "Ends the session of this browser, and closes the pages it has open."
  def sign_out(conn), do: end_session(conn)

  defp end_session(conn) do
    if token = get_session(conn, :token), do: disconnect(List.wrap(Accounts.sign_out(token)))
    Plug.CSRFProtection.delete_csrf_token()
    conn |> configure_session(renew: true) |> clear_session()
  end

  @doc "Closes the open pages of `sessions`. The browser connects again, as a visitor."
  def disconnect(sessions) do
    Enum.each(sessions, &ElxrBBWeb.Endpoint.broadcast(socket_id(&1), "disconnect", %{}))
  end

  # LiveView listens for "disconnect" on the topic that :live_socket_id names.
  defp socket_id(session), do: "session:#{session.id}"
end
```

You used `on_mount` in lesson 9 to count who is online. Here it answers the question
that comes before all others: who is this? Every page gets `@current_account`, and
`nil` means a visitor.

The last two functions deal with pages that are already open. When you sign out, your
other tabs still have a process on the server that believes you are signed in.
LiveView closes them for you if the cookie has a `live_socket_id` and you broadcast
"disconnect" to it. The browser connects again, and this time it is a visitor.

A LiveView cannot set a cookie, because its connection is a WebSocket. Only the answer
to an ordinary request can. For that there are **controllers**, the older and simpler
way to handle a request in Phoenix: a function that takes a `conn` and returns one.
Create `lib/elxrbb_web/session_controller.ex`:

```elixir file=lib/elxrbb_web/session_controller.ex
defmodule ElxrBBWeb.SessionController do
  @moduledoc """
  Signs people in and out.

  Only the answer to an ordinary request can set a cookie, and a live page is not
  one. So these are the two requests that do not go to a LiveView.
  """

  use ElxrBBWeb, :controller

  alias ElxrBB.Accounts
  alias ElxrBBWeb.{Auth, Limits}

  def create(conn, %{"token" => token}) when is_binary(token) do
    case Accounts.sign_in_with_link(token) do
      {:ok, token} -> welcome(conn, token)
      :error -> refuse(conn, "That link has been used, or is too old. Ask for a new one.")
    end
  end

  def create(conn, %{"email" => email, "password" => password})
      when is_binary(email) and is_binary(password) do
    with {:limit, :ok} <- {:limit, Limits.password(conn.remote_ip, email)},
         {:ok, token} <- Accounts.sign_in_with_password(email, password) do
      welcome(conn, token)
    else
      {:limit, :error} -> refuse(conn, "Too many attempts. Wait 15 minutes, or use a link.")
      :error -> refuse(conn, "The email address or the password is wrong.")
    end
  end

  def create(conn, _params), do: refuse(conn, "Something was missing. Try again.")

  def delete(conn, _params) do
    conn |> Auth.sign_out() |> put_flash(:info, "You are signed out.") |> redirect(to: ~p"/")
  end

  defp welcome(conn, token) do
    conn |> Auth.sign_in(token) |> put_flash(:info, "You are signed in.") |> redirect(to: ~p"/")
  end

  defp refuse(conn, message) do
    conn |> put_flash(:error, message) |> redirect(to: ~p"/sign-in")
  end
end
```

`put_flash` sets a **flash**, a message that shows once on the next page. The clauses
of `create` check the type of what they receive. Someone can send `email[]=x`, which
arrives as a list, and that should not be a crash.

Edit `lib/elxrbb_web.ex`:

```diff file=lib/elxrbb_web.ex
@@ -3,7 +3,7 @@
   The setup that the web modules share.
 
   `use ElxrBBWeb, :live_view` is short for the lines in `live_view/0` below, and in
-  the same way for `:router`, `:html` and `:verified_routes`.
+  the same way for `:router`, `:controller`, `:html` and `:verified_routes`.
   """
 
   def router do
@@ -16,6 +16,14 @@
     end
   end
 
+  def controller do
+    quote do
+      use Phoenix.Controller, formats: []
+
+      unquote(verified_routes())
+    end
+  end
+
   def live_view do
     quote do
       use Phoenix.LiveView
```

Edit `lib/elxrbb_web/router.ex`:

```diff file=lib/elxrbb_web/router.ex
@@ -4,6 +4,7 @@
   pipeline :browser do
     plug :accepts, ["html"]
     plug :fetch_session
+    plug :fetch_live_flash
     plug :put_root_layout, html: {ElxrBBWeb.Layouts, :root}
     plug :protect_from_forgery
 
@@ -16,10 +17,23 @@
   scope "/", ElxrBBWeb do
     pipe_through :browser
 
-    live_session :public, on_mount: ElxrBBWeb.Online do
+    live_session :public, on_mount: [ElxrBBWeb.Auth, ElxrBBWeb.Online] do
       live "/", ForumsLive
       live "/forums/:id", ForumLive
       live "/topics/:id", TopicLive
+      live "/sign-in", SignInLive
+      live "/sign-in/:token", LinkLive
     end
+
+    live_session :members, on_mount: [{ElxrBBWeb.Auth, :required}, ElxrBBWeb.Online] do
+      live "/settings", SettingsLive
+    end
+
+    post "/session", SessionController, :create
+    post "/sign-out", SessionController, :delete
+  end
+
+  if Mix.env() == :dev do
+    forward "/dev/mailbox", Plug.Swoosh.MailboxPreview
   end
 end
```

The order in `on_mount` matters, because `Online` wants to know who came in. Pages
that need a member are in a `live_session` of their own. `Mix.env()` is checked when
the code is compiled, so the mailbox does not exist on a real server.

`protect_from_forgery` has been in the pipeline since lesson 9, and now it earns its
place. Without it, another website could contain a hidden form that posts to yours,
and the visitor's browser would send your cookie along. Phoenix puts a secret value
into each of its own forms, and refuses a request without it.

Edit `lib/elxrbb_web/endpoint.ex`:

```diff file=lib/elxrbb_web/endpoint.ex
@@ -6,12 +6,16 @@
     store: :cookie,
     key: "_elxrbb_key",
     signing_salt: "board session",
-    same_site: "Lax"
+    same_site: "Lax",
+    # On a real server, the browser sends the cookie only over HTTPS.
+    secure: Mix.env() == :prod,
+    max_age: 14 * 24 * 60 * 60
   ]
 
-  socket "/live", Phoenix.LiveView.Socket, websocket: [connect_info: [session: @session_options]]
+  socket "/live", Phoenix.LiveView.Socket,
+    websocket: [connect_info: [:peer_data, session: @session_options]]
 
-  # Our own files, and the two scripts that come with Phoenix.
+  # Our own files, and the scripts that come with Phoenix.
   plug Plug.Static, at: "/", from: :elxrbb, only: ~w(app.css app.js)
   plug Plug.Static, at: "/vendor", from: {:phoenix, "priv/static"}, only: ~w(phoenix.min.js)
 
@@ -20,11 +24,18 @@
     from: {:phoenix_live_view, "priv/static"},
     only: ~w(phoenix_live_view.min.js)
 
+  plug Plug.Static, at: "/vendor", from: {:phoenix_html, "priv/static"}, only: ~w(phoenix_html.js)
+
   if code_reloading?, do: plug(Phoenix.CodeReloader)
 
   plug Plug.RequestId
-  plug Plug.Telemetry, event_prefix: [:phoenix, :endpoint]
+  plug Plug.Telemetry, event_prefix: [:phoenix, :endpoint], log: {__MODULE__, :log_level, []}
+  plug Plug.Parsers, parsers: [:urlencoded], length: 100_000
   plug Plug.Head
   plug Plug.Session, @session_options
   plug ElxrBBWeb.Router
+
+  @doc "Keeps sign-in links out of the log, because a link is as good as a password."
+  def log_level(%{path_info: ["sign-in", _token]}), do: false
+  def log_level(_conn), do: :info
 end
```

- `secure` tells the browser to send the cookie only over HTTPS, so that nobody on the
  same network can read it. Your own computer has no HTTPS, so it is only for the real
  server.
- `:peer_data` tells a page where its visitor comes from, for the limits.
- `max_age` keeps the cookie when the browser closes. It is as long as a session lasts.
- `Plug.Parsers` reads the contents of a form that is sent in the ordinary way.
- `log_level` keeps sign-in links out of the log, where they would be readable for
  everyone who looks after the server.

And `lib/elxrbb_web/online.ex`, so that members count as themselves:

```diff file=lib/elxrbb_web/online.ex
@@ -2,7 +2,8 @@
   @moduledoc """
   Makes every page count as present, and keeps `@online` and `@readers` up to date.
 
-  The router runs `on_mount/4` before each page's own `mount/3`.
+  The router runs `on_mount/4` before each page's own `mount/3`, and after
+  `ElxrBBWeb.Auth`, which says who the visitor is.
   """
 
   import Phoenix.Component, only: [assign: 2]
@@ -13,7 +14,7 @@
   def on_mount(:default, _params, _session, socket) do
     if connected?(socket) do
       Presence.watch()
-      Presence.enter(:board, nil)
+      Presence.enter(:board, user_id(socket))
     end
 
     socket =
@@ -27,10 +28,13 @@
 
   @doc "Also marks the page as being in `place`. `@readers` then counts the people there."
   def enter(socket, place) do
-    if connected?(socket), do: Presence.enter(:board, nil, place)
+    if connected?(socket), do: Presence.enter(:board, user_id(socket), place)
     socket |> assign(place: place) |> count_people()
   end
 
+  defp user_id(%{assigns: %{current_account: nil}}), do: nil
+  defp user_id(%{assigns: %{current_account: account}}), do: account.user_id
+
   # Someone came or went. The page itself does not need to see this message.
   defp handle_info({_ref, change, {_board, _place, _user_id}, _pids}, socket)
        when change in [:join, :leave] do
```

Lesson 7 prepared for this. A member with three tabs open is one person online, and
not three.

## Forms

Edit `lib/elxrbb_web/components/layouts.ex`. Every page now shows who you are, and the
flash:

```diff file=lib/elxrbb_web/components/layouts.ex
@@ -18,6 +18,8 @@
         </script>
         <script defer src={~p"/vendor/phoenix_live_view.min.js"}>
         </script>
+        <script defer src={~p"/vendor/phoenix_html.js"}>
+        </script>
         <script defer src={~p"/app.js"}>
         </script>
       </head>
@@ -29,7 +31,9 @@
   end
 
   @doc "The header and the main area. Each page puts its content inside."
+  attr :flash, :map, required: true
   attr :online, :integer, required: true
+  attr :account, :any, required: true, doc: "The account of the visitor, or nil"
   slot :inner_block, required: true
 
   def app(assigns) do
@@ -38,8 +42,17 @@
     <header>
       <.link navigate={~p"/"}>elxrBB</.link>
       <span id="online">{@online} online</span>
+      <nav aria-label="Account">
+        <.link :if={!@account} navigate={~p"/sign-in"}>Sign in</.link>
+        <.link :if={@account} href={~p"/settings"}>{@account.user.username}</.link>
+        <.form :if={@account} for={%{}} id="sign-out" action={~p"/sign-out"}>
+          <button>Sign out</button>
+        </.form>
+      </nav>
     </header>
     <main id="content" tabindex="-1">
+      <p :if={text = Phoenix.Flash.get(@flash, :info)} class="flash" role="status">{text}</p>
+      <p :if={text = Phoenix.Flash.get(@flash, :error)} class="flash" role="alert">{text}</p>
       {render_slot(@inner_block)}
     </main>
     """
```

Signing out is a form with a button and not a link. A link must be safe to open, and
browsers sometimes open one in advance. `phoenix_html.js` asks "Are you sure?" for
buttons that have `data-confirm`.

Edit `lib/elxrbb_web/components/components.ex`:

```diff file=lib/elxrbb_web/components/components.ex
@@ -14,8 +14,55 @@
     """
   end
 
-  @doc "Shows threads as nested lists. Each thread shows its replies with this same function."
+  @doc "A text field with its label, and with what is wrong with it."
+  attr :field, Phoenix.HTML.FormField, required: true
+  attr :label, :string, required: true
+  attr :type, :string, default: "text"
+  attr :rest, :global, include: ~w(autocomplete maxlength minlength required rows)
+
+  def input(assigns) do
+    assigns = assign(assigns, errors: Enum.map(assigns.field.errors, &error_text/1))
+
+    ~H"""
+    <label for={@field.id}>{@label}</label>
+    <textarea
+      :if={@type == "textarea"}
+      id={@field.id}
+      name={@field.name}
+      aria-invalid={@errors != [] && "true"}
+      aria-describedby={@errors != [] && "#{@field.id}-errors"}
+      {@rest}
+    >{Phoenix.HTML.Form.normalize_value("textarea", @field.value)}</textarea>
+    <input
+      :if={@type != "textarea"}
+      type={@type}
+      id={@field.id}
+      name={@field.name}
+      value={if @type != "password", do: @field.value}
+      aria-invalid={@errors != [] && "true"}
+      aria-describedby={@errors != [] && "#{@field.id}-errors"}
+      {@rest}
+    />
+    <p :if={@errors != []} id={"#{@field.id}-errors"} class="error" role="alert">
+      {Enum.join(@errors, ", ")}
+    </p>
+    """
+  end
+
+  # Ecto keeps the numbers apart: {"should be at least %{count}", count: 3}.
+  defp error_text({message, opts}) do
+    Regex.replace(~r/%{(\w+)}/, message, fn _, key ->
+      to_string(opts[String.to_existing_atom(key)])
+    end)
+  end
+
+  @doc """
+  Shows threads as nested lists. Each thread shows its replies with this same function.
+
+  A member gets buttons to reply, and to change their own posts.
+  """
   attr :threads, :list, required: true
+  attr :user_id, :integer, default: nil, doc: "The member who is looking, if any"
 
   def threads(assigns) do
     ~H"""
@@ -30,9 +77,29 @@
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

`input` belongs to everyone who cannot see that a field has turned red. The `label` is
tied to the field, `aria-invalid` says that something is wrong with it, and
`aria-describedby` points to the words that say what. "Reply" alone means little to
someone who hears twenty of them, so its `aria-label` says to whom.

Create `lib/elxrbb_web/live/sign_in_live.ex`:

```elixir file=lib/elxrbb_web/live/sign_in_live.ex
defmodule ElxrBBWeb.SignInLive do
  @moduledoc "Asks for an email address, and sends a link to it."

  use ElxrBBWeb, :live_view

  alias ElxrBB.Accounts
  alias ElxrBBWeb.Limits

  @impl true
  def mount(_params, _session, socket) do
    %{address: ip} = get_connect_info(socket, :peer_data)
    form = to_form(%{}, as: "link")
    {:ok, assign(socket, page_title: "Sign in", sent_to: nil, form: form, ip: ip)}
  end

  @impl true
  def handle_event("send_link", %{"link" => params}, socket) do
    with :ok <- Limits.link(socket.assigns.ip, params["email"]),
         {:ok, email} <- Accounts.request_link(params) do
      {:noreply, assign(socket, sent_to: email)}
    else
      :error ->
        {:noreply, put_flash(socket, :error, "Too many links. Try again in 15 minutes.")}

      {:error, changeset} ->
        {:noreply, assign(socket, form: to_form(changeset, as: "link"))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} online={@online} account={@current_account}>
      <h1>Sign in</h1>
      <p :if={@sent_to} id="sent" role="status">
        We sent a link to {@sent_to}. It works for {Accounts.link_minutes()} minutes.
      </p>

      <.form :if={!@sent_to} for={@form} id="link-form" phx-submit="send_link">
        <p>We send you a link. If you are new here, it also makes your account.</p>
        <.input field={@form[:email]} type="email" label="Email" autocomplete="email" required />
        <button>Send me a link</button>
      </.form>

      <details>
        <summary>I have a password</summary>
        <.form for={%{}} id="password-form" action={~p"/session"}>
          <label for="email">Email</label>
          <input type="email" id="email" name="email" autocomplete="username" required />
          <label for="password">Password</label>
          <input
            type="password"
            id="password"
            name="password"
            autocomplete="current-password"
            required
          />
          <button>Sign in</button>
        </.form>
      </details>
    </Layouts.app>
    """
  end
end
```

`to_form` turns a map or a changeset into something that `<.form>` can show.
`phx-submit` sends the form to the page's process as an event, which arrives in
`handle_event`. The password form has an `action` instead. It goes to the controller,
because it ends with a cookie.

Create `lib/elxrbb_web/live/link_live.ex`, for the page behind the link:

```elixir file=lib/elxrbb_web/live/link_live.ex
defmodule ElxrBBWeb.LinkLive do
  @moduledoc """
  The page behind a sign-in link.

  Opening it does not use up the link. Some mail programs open every link to check
  it, and the person would then find a link that no longer works.
  """

  use ElxrBBWeb, :live_view

  alias ElxrBB.Accounts

  @impl true
  def mount(%{"token" => token}, _session, socket) do
    case Accounts.check_link(token) do
      {kind, email} ->
        form = to_form(%{}, as: "user")

        {:ok,
         assign(socket,
           page_title: "Sign in",
           kind: kind,
           email: email,
           token: token,
           form: form,
           ready: false
         )}

      :error ->
        message = "That link has been used, or is too old. Ask for a new one."
        {:ok, socket |> put_flash(:error, message) |> push_navigate(to: ~p"/sign-in")}
    end
  end

  @impl true
  def handle_event("register", %{"user" => params}, socket) do
    case Accounts.register(socket.assigns.token, params) do
      # Now the browser can send the other form, which signs the person in.
      {:ok, _user} ->
        {:noreply, assign(socket, ready: true)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: to_form(changeset, as: "user"))}

      {:error, :invalid_link} ->
        {:noreply, push_navigate(socket, to: ~p"/sign-in")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} online={@online} account={@current_account}>
      <h1>{if @kind == :new, do: "Welcome", else: "Welcome back"}</h1>
      <p>You are signing in as {@email}.</p>

      <.form :if={@kind == :new} for={@form} id="register-form" phx-submit="register">
        <p>Choose the name that others will see beside your posts.</p>
        <.input field={@form[:username]} label="Username" autocomplete="nickname" required />
        <button>Create my account</button>
      </.form>

      <.form
        for={%{}}
        id="sign-in-form"
        action={~p"/session"}
        phx-trigger-action={@ready}
        hidden={@kind == :new}
      >
        <input type="hidden" name="token" value={@token} />
        <button>Sign in</button>
      </.form>
    </Layouts.app>
    """
  end
end
```

A new member needs both ways. The first form goes to the page's process, which can
show at once that a name is taken. When that has worked, `phx-trigger-action` makes
the browser submit the second form in the ordinary way, and the controller sets the
cookie.

Create `lib/elxrbb_web/live/settings_live.ex`:

```elixir file=lib/elxrbb_web/live/settings_live.ex
defmodule ElxrBBWeb.SettingsLive do
  @moduledoc "Where members set a password, if they want one."

  use ElxrBBWeb, :live_view

  alias ElxrBB.Accounts
  alias ElxrBBWeb.Auth

  @impl true
  def mount(_params, _session, socket) do
    recent = Accounts.recent?(socket.assigns.current_session)
    {:ok, assign(socket, page_title: "Settings", recent: recent, form: empty_form())}
  end

  @impl true
  def handle_event("set_password", %{"account" => params}, socket) do
    case Accounts.set_password(socket.assigns.current_session, params) do
      {:ok, ended} ->
        Auth.disconnect(ended)
        message = "Your password is set. You are signed out everywhere else."
        {:noreply, socket |> put_flash(:info, message) |> assign(form: empty_form())}

      {:error, :sign_in_again} ->
        {:noreply, assign(socket, recent: false)}

      {:error, changeset} ->
        {:noreply, assign(socket, form: to_form(changeset, as: "account"))}
    end
  end

  defp empty_form, do: to_form(%{}, as: "account")

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} online={@online} account={@current_account}>
      <h1>Settings</h1>
      <p>You sign in with {@current_account.email}.</p>

      <h2>Password</h2>
      <p :if={!@recent}>
        To set a password, <.link href={~p"/sign-in"}>sign in again</.link>
        first. That proves it is still you.
      </p>
      <.form :if={@recent} for={@form} id="password-form" phx-submit="set_password">
        <p>You do not need one. It saves you the wait for an email.</p>
        <.input
          field={@form[:password]}
          type="password"
          label="New password, at least 12 characters"
          autocomplete="new-password"
          minlength="12"
          required
        />
        <button>Set password</button>
      </.form>
    </Layouts.app>
    """
  end
end
```

## Write

Edit `lib/elxrbb_web/live/forums_live.ex`:

```diff file=lib/elxrbb_web/live/forums_live.ex
@@ -22,7 +22,7 @@
   @impl true
   def render(assigns) do
     ~H"""
-    <Layouts.app online={@online}>
+    <Layouts.app flash={@flash} online={@online} account={@current_account}>
       <h1>Forums</h1>
       <p :if={@forums == []}>There are no forums yet.</p>
       <ul class="cards">
```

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
@@ -27,7 +60,7 @@
   @impl true
   def render(assigns) do
     ~H"""
-    <Layouts.app online={@online}>
+    <Layouts.app flash={@flash} online={@online} account={@current_account}>
       <h1>{@forum.name}</h1>
       <p :if={@forum.description}>{@forum.description}</p>
       <p :if={@topics == []}>There are no topics yet.</p>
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

And `lib/elxrbb_web/live/topic_live.ex`:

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
@@ -34,19 +37,109 @@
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
   def render(assigns) do
     ~H"""
-    <Layouts.app online={@online}>
+    <Layouts.app flash={@flash} online={@online} account={@current_account}>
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
your own posts, which is a courtesy. Anyone can open the browser's tools and send
"delete" with any id. So the first `handle_event` turns away visitors, and the board
checks who owns the post, inside the transaction and with the row locked. That was
lesson 5's rule, and it has been waiting for this moment.

**The browser never says who you are.** No form has a field for the author. The user id
comes from the session, which the server looked up by itself.

`phx-change` sends what you type to the server as you go. That seems wasteful, but the
page's process then knows it. If the connection drops, or you deploy a new version,
the browser connects to a new process and fills in the form again.

Last, add some style at the end of `priv/static/app.css`:

```diff file=priv/static/app.css
@@ -40,3 +40,16 @@
 .body { margin: 0; white-space: pre-line; }
 .deleted { color: var(--quiet); font-style: italic; margin: 0; }
 .news:not(:empty) { border-top: 1px solid var(--line); padding-top: 0.5rem; }
+
+header { align-items: center; gap: 1rem; }
+nav { display: flex; align-items: center; gap: 1rem; margin-left: auto; }
+form { margin: 1rem 0; }
+nav form { margin: 0; }
+label { display: block; margin-top: 0.75rem; }
+input, textarea, button { font: inherit; padding: 0.4rem 0.6rem; }
+input, textarea { box-sizing: border-box; width: 100%; }
+main form > button { margin-top: 0.75rem; }
+.actions { display: flex; gap: 0.5rem; margin: 0.25rem 0 0; }
+.actions button { font-size: 0.875rem; padding: 0.1rem 0.5rem; }
+.error { color: light-dark(#a3182a, #ff9aa5); margin: 0.25rem 0 0; }
+.flash { border: 1px solid var(--line); padding: 0.5rem 0.75rem; }
```

## Test it

Edit `config/test.exs`:

```diff file=config/test.exs
@@ -18,6 +18,10 @@
   url: "http://chat.test/secret",
   plug: {Req.Test, ElxrBB.ChatRoom}
 
+# Emails go to the test. Hashing a password is slow on purpose, but not here.
+config :elxrbb, ElxrBB.Mailer, adapter: Swoosh.Adapters.Test
+config :pbkdf2_elixir, rounds: 1
+
 # The tests call the endpoint directly, without opening a port.
 config :elxrbb, ElxrBBWeb.Endpoint,
   server: false,
```

Tests need a quick way to become a member. Edit `test/support/conn_case.ex`:

```diff file=test/support/conn_case.ex
@@ -5,10 +5,13 @@
 
   use ExUnit.CaseTemplate
 
+  alias ElxrBB.Accounts
+
   using do
     quote do
       import Phoenix.ConnTest
       import Phoenix.LiveViewTest
+      import ElxrBBWeb.ConnCase
 
       @endpoint ElxrBBWeb.Endpoint
     end
@@ -16,6 +19,22 @@
 
   setup tags do
     ElxrBB.DataCase.start_sandbox(tags)
-    %{conn: Phoenix.ConnTest.build_conn()}
+    %{conn: from_somewhere(Phoenix.ConnTest.build_conn())}
+  end
+
+  # Every test has a visitor with another address, so none uses up another's limits.
+  defp from_somewhere(conn) do
+    ip = {10, :rand.uniform(255), :rand.uniform(255), :rand.uniform(255)}
+    Plug.Test.put_peer_data(%{conn | remote_ip: ip}, %{address: ip, port: 0, ssl_cert: nil})
+  end
+
+  @doc "Makes a member with an account, and a browser in which they are signed in."
+  def sign_in(conn, username) do
+    email = "#{username}@example.com"
+    link = Accounts.create_link(email)
+    {:ok, user} = Accounts.register(link, %{username: username})
+    {:ok, token} = Accounts.sign_in_with_link(link)
+
+    {Phoenix.ConnTest.init_test_session(conn, token: token), user}
   end
 end
```

Create `test/elxrbb/accounts_test.exs`:

```elixir file=test/elxrbb/accounts_test.exs
defmodule ElxrBB.AccountsTest do
  use ElxrBB.DataCase, async: true

  import Swoosh.TestAssertions

  alias ElxrBB.{Accounts, Board, Repo}
  alias ElxrBB.Accounts.{Account, Cleanup, Link, Session, SignInEmail}

  @password "correct horse battery"

  describe "sign-in links" do
    test "the email has a link that works, and the job does not hold it" do
      assert Accounts.request_link(%{"email" => " Ada@Example.com "}) == {:ok, "ada@example.com"}
      assert [%{args: %{"email" => "ada@example.com"} = args}] = all_enqueued()
      assert map_size(args) == 1

      assert %{success: 1} = Oban.drain_queue(queue: :email)

      assert_email_sent(fn email ->
        assert email.to == [{"", "ada@example.com"}]
        [_, token] = Regex.run(~r"/sign-in/(\S+)", email.text_body)
        assert Accounts.check_link(token) == {:new, "ada@example.com"}
      end)
    end

    test "asking again at once does not send a second email" do
      for _ <- 1..3, do: Accounts.request_link(%{"email" => "ada@example.com"})
      Accounts.request_link(%{"email" => "bob@example.com"})
      assert length(all_enqueued(worker: SignInEmail)) == 2
    end

    test "an address that cannot be right is refused" do
      for email <- ["", "ada", "a@b@c", "a b@c", "a@b\nBcc: x@y", "a@b\0", <<255>>, nil] do
        assert %{email: [_ | _]} = errors_on(Accounts.request_link(%{"email" => email}))
      end
    end

    test "the first one makes an account and a user, and later ones find them" do
      link = Accounts.create_link("ada@example.com")
      assert Accounts.sign_in_with_link(link) == :error

      link = Accounts.create_link("ada@example.com")
      assert {:ok, user} = Accounts.register(link, %{"username" => "ada"})
      assert {:ok, token} = Accounts.sign_in_with_link(link)
      assert {:ok, session} = Accounts.fetch_session(token)
      assert session.account.user == user

      link = Accounts.create_link("ada@example.com")
      assert Accounts.check_link(link) == {:member, "ada@example.com"}
    end

    test "a link works once, and not for long" do
      join("ada")
      used = Accounts.create_link("ada@example.com")
      assert {:ok, _token} = Accounts.sign_in_with_link(used)
      assert Accounts.sign_in_with_link(used) == :error

      old = Accounts.create_link("ada@example.com")
      age(Link, 15 * 60)
      assert Accounts.check_link(old) == :error
      assert Accounts.sign_in_with_link(old) == :error
      assert Accounts.register(old, %{"username" => "eve"}) == {:error, :invalid_link}
    end

    test "if the account cannot be made, there is no user and no event either" do
      join("ada")
      ElxrBB.Events.subscribe(:board)
      link = Accounts.create_link("ada@example.com")

      assert %{email: [_message]} = errors_on(Accounts.register(link, %{"username" => "second"}))
      refute Repo.get_by(Board.User, username: "second")
      refute_received {:event, %{record: %{username: "second"}}}
    end
  end

  describe "sessions" do
    test "the database does not hold what the browser holds" do
      token = join("ada")
      refute Repo.get_by(Session, token_hash: token)
      assert {:ok, _session} = Accounts.fetch_session(token)
    end

    test "a session ends when you sign out, or after two weeks" do
      token = join("ada")
      assert %Session{} = Accounts.sign_out(token)
      assert Accounts.fetch_session(token) == :error
      assert Accounts.sign_out(token) == nil

      token = join("bob")
      age(Session, 14 * 24 * 60 * 60)
      assert Accounts.fetch_session(token) == :error
    end

    test "old links and sessions are deleted every day" do
      join("ada")
      Accounts.create_link("ada@example.com")
      age(Link, 15 * 60)
      age(Session, 14 * 24 * 60 * 60)
      join("bob")
      Accounts.create_link("bob@example.com")

      assert perform_job(Cleanup, %{}) == :ok
      assert {Repo.aggregate(Link, :count), Repo.aggregate(Session, :count)} == {1, 1}
    end
  end

  describe "passwords" do
    test "a password signs its owner in, and nobody else" do
      {:ok, session} = Accounts.fetch_session(join("ada"))
      assert Accounts.sign_in_with_password("ada@example.com", @password) == :error

      assert {:ok, []} = Accounts.set_password(session, %{"password" => @password})
      assert {:ok, _token} = Accounts.sign_in_with_password("ADA@example.com", @password)
      assert Accounts.sign_in_with_password("ada@example.com", "wrong") == :error
      assert Accounts.sign_in_with_password("bob@example.com", @password) == :error
      assert Accounts.sign_in_with_password("\0", @password) == :error
    end

    test "only its hash is stored" do
      {:ok, session} = Accounts.fetch_session(join("ada"))
      {:ok, []} = Accounts.set_password(session, %{"password" => @password})

      account = Repo.get_by!(Account, email: "ada@example.com")
      assert account.password_hash =~ "$pbkdf2-sha512$"
      refute inspect(account) =~ "pbkdf2"
    end

    test "it needs 12 characters" do
      {:ok, session} = Accounts.fetch_session(join("ada"))

      assert errors_on(Accounts.set_password(session, %{"password" => "short"})) ==
               %{password: ["should be at least 12 character(s)"]}
    end

    test "a new password ends the other sessions" do
      here = join("ada")
      {:ok, there} = Accounts.sign_in_with_link(Accounts.create_link("ada@example.com"))
      {:ok, session} = Accounts.fetch_session(here)

      assert {:ok, [_ended]} = Accounts.set_password(session, %{"password" => @password})
      assert {:ok, _session} = Accounts.fetch_session(here)
      assert Accounts.fetch_session(there) == :error
    end

    test "a new password cancels the links that were sent before" do
      {:ok, session} = Accounts.fetch_session(join("ada"))
      join("bob")
      [ada, bob] = for name <- ~w(ada bob), do: Accounts.create_link("#{name}@example.com")

      {:ok, _ended} = Accounts.set_password(session, %{"password" => @password})
      assert Accounts.sign_in_with_link(ada) == :error
      assert {:ok, _token} = Accounts.sign_in_with_link(bob)
    end

    test "it can only be set shortly after signing in" do
      token = join("ada")
      age(Session, 20 * 60)
      {:ok, session} = Accounts.fetch_session(token)

      assert Accounts.set_password(session, %{"password" => @password}) ==
               {:error, :sign_in_again}
    end
  end

  # Makes an account, signs in and returns the session's token.
  defp join(username) do
    link = Accounts.create_link("#{username}@example.com")
    {:ok, _user} = Accounts.register(link, %{"username" => username})
    {:ok, token} = Accounts.sign_in_with_link(link)
    token
  end

  # Moves everything in a table back in time.
  defp age(schema, seconds) do
    Repo.update_all(schema, set: [inserted_at: DateTime.add(DateTime.utc_now(), -seconds)])
  end
end
```

Create `test/elxrbb/rate_limit_test.exs`:

```elixir file=test/elxrbb/rate_limit_test.exs
defmodule ElxrBB.RateLimitTest do
  use ExUnit.Case, async: true

  alias ElxrBB.RateLimit

  # A time long ago, so that no other test counts in the same windows.
  @noon 43_200

  test "allows so many in each window, for each key" do
    [a, b] = [make_ref(), make_ref()]

    assert for(_ <- 1..4, do: RateLimit.hit(a, 3, 60, @noon + 59)) == [:ok, :ok, :ok, :error]
    assert RateLimit.hit(b, 3, 60, @noon + 59) == :ok
    assert RateLimit.hit(a, 3, 60, @noon + 60) == :ok
  end

  test "counts right when many ask at once" do
    key = make_ref()

    results =
      1..200
      |> Task.async_stream(fn _ -> RateLimit.hit(key, 50, 3600) end, max_concurrency: 50)
      |> Enum.map(fn {:ok, result} -> result end)

    # A new hour may begin in the middle, but that is the only way to get more.
    assert Enum.count(results, &(&1 == :ok)) in [50, 100]
  end

  test "forgets old windows" do
    RateLimit.hit(make_ref(), 1, 60, 60)
    assert RateLimit.cleanup(120) > 0
    assert RateLimit.cleanup(120) == 0
  end
end
```

Most of these tests are about what must **not** work. That is normal for this kind of
code. If signing in is broken, you will hear about it within the hour. If an old link
still works, nobody will tell you.

Create `test/elxrbb_web/sign_in_test.exs`:

```elixir file=test/elxrbb_web/sign_in_test.exs
defmodule ElxrBBWeb.SignInTest do
  use ElxrBBWeb.ConnCase, async: true

  import Swoosh.TestAssertions

  alias ElxrBB.{Accounts, Presence}

  test "a new person signs in from start to finish", %{conn: conn} do
    name = "new#{System.unique_integer([:positive])}"
    {:ok, page, _html} = live(conn, "/sign-in")
    page |> form("#link-form", link: %{email: "#{name}@example.com"}) |> render_submit()
    assert has_element?(page, "#sent[role=status]", "#{name}@example.com")

    Oban.drain_queue(queue: :email)

    assert_email_sent(fn email ->
      [link] = Regex.run(~r"/sign-in/\S+", email.text_body)
      send(self(), {:link, link})
    end)

    assert_received {:link, link}

    {:ok, page, _html} = live(conn, link)
    register = form(page, "#register-form", user: %{username: "a!"})
    assert render_submit(register) =~ "may only contain letters"
    page |> form("#register-form", user: %{username: name}) |> render_submit()

    conn = page |> form("#sign-in-form") |> follow_trigger_action(conn)
    assert redirected_to(conn) == "/"

    {:ok, page, _html} = live(conn, "/")
    assert has_element?(page, "nav", name)
    assert has_element?(page, ".flash[role=status]", "You are signed in.")
  end

  test "a used link leads back to the form", %{conn: conn} do
    {_conn, _user} = sign_in(conn, "ada")
    link = Accounts.create_link("ada@example.com")

    assert conn |> post("/session", %{"token" => link}) |> redirected_to() == "/"
    assert conn |> post("/session", %{"token" => link}) |> redirected_to() == "/sign-in"
    assert {:error, {:live_redirect, %{to: "/sign-in"}}} = live(conn, "/sign-in/#{link}")
  end

  test "a member can set a password and sign in with it", %{conn: conn} do
    name = "ada#{System.unique_integer([:positive])}"
    {member, _user} = sign_in(conn, name)
    {:ok, page, _html} = live(member, "/settings")
    password = "correct horse battery"
    html = page |> form("#password-form", account: %{password: password}) |> render_submit()
    assert html =~ "Your password is set."

    attrs = %{"email" => "#{name}@example.com", "password" => password}
    assert conn |> post("/session", attrs) |> redirected_to() == "/"
    assert conn |> post("/session", %{attrs | "password" => "x"}) |> redirected_to() == "/sign-in"
    assert conn |> post("/session", %{"email" => ["odd"]}) |> redirected_to() == "/sign-in"
  end

  test "after five passwords the answer is no, even to the right one", %{conn: conn} do
    name = "eve#{System.unique_integer([:positive])}"
    {member, _user} = sign_in(conn, name)
    password = "correct horse battery"
    {:ok, page, _html} = live(member, "/settings")
    page |> form("#password-form", account: %{password: password}) |> render_submit()

    try_password = fn email, password ->
      conn = post(conn, "/session", %{"email" => email, "password" => password})

      Phoenix.Flash.get(conn.assigns.flash, :info) ||
        Phoenix.Flash.get(conn.assigns.flash, :error)
    end

    for _ <- 1..5, do: assert(try_password.("#{name}@example.com", "guess") =~ "is wrong")
    assert try_password.(" #{String.upcase(name)}@example.com", password) =~ "Too many attempts"
    assert try_password.(name <> <<255>>, password) =~ "is wrong"

    # A link still works, so nobody can lock a member out by guessing.
    link = Accounts.create_link("#{name}@example.com")
    assert conn |> post("/session", %{"token" => link}) |> redirected_to() == "/"
  end

  test "a stranger's mailbox gets three links, and then no more", %{conn: conn} do
    email = "bob#{System.unique_integer([:positive])}@example.com"

    ask = fn ->
      {:ok, page, _html} = live(conn, "/sign-in")
      page |> form("#link-form", link: %{email: email}) |> render_submit()
    end

    for _ <- 1..3, do: assert(ask.() =~ "We sent a link")
    assert ask.() =~ "Too many links"
  end

  test "settings are for members", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/sign-in"}}} = live(conn, "/settings")
  end

  test "signing out closes the pages that are open", %{conn: conn} do
    {:ok, token} = open_session(conn)
    conn = post(conn, "/session", %{"token" => token})
    ElxrBBWeb.Endpoint.subscribe(Plug.Conn.get_session(conn, :live_socket_id))

    conn = post(conn, "/sign-out")
    assert_receive %{event: "disconnect"}
    assert Plug.Conn.get_session(conn, :token) == nil

    {:ok, page, _html} = live(conn, "/")
    assert has_element?(page, "nav a", "Sign in")
  end

  test "a member is present under their own name", %{conn: conn} do
    {conn, user} = sign_in(conn, "ada")
    {:ok, _page, _html} = live(conn, "/")
    assert user.id in Presence.users(:board)
  end

  defp open_session(conn) do
    sign_in(conn, "ada")
    {:ok, Accounts.create_link("ada@example.com")}
  end
end
```

And `test/elxrbb_web/writing_test.exs`:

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

Edit `test/elxrbb/board/concurrency_test.exs`, for many clicks on one link:

```diff file=test/elxrbb/board/concurrency_test.exs
@@ -4,7 +4,7 @@
   import Ecto.Query
 
   alias Ecto.Adapters.SQL.Sandbox
-  alias ElxrBB.Board
+  alias ElxrBB.{Accounts, Board}
   alias ElxrBB.Board.{Forum, Post, Topic, User}
   alias ElxrBB.Repo
 
@@ -13,7 +13,7 @@
   setup do
     on_exit(fn ->
       Sandbox.unboxed_run(Repo, fn ->
-        Enum.each([Oban.Job, Post, Topic, Forum, User], &Repo.delete_all/1)
+        Enum.each([Oban.Job, Post, Topic, Forum, Accounts.Account, User], &Repo.delete_all/1)
       end)
     end)
 
@@ -46,6 +46,18 @@
     assert reload(topic).post_count == 0
   end
 
+  test "a sign-in link works once, however fast you click" do
+    link =
+      Sandbox.unboxed_run(Repo, fn ->
+        link = Accounts.create_link("eve@example.com")
+        {:ok, _user} = Accounts.register(link, %{username: "eve"})
+        link
+      end)
+
+    results = at_once(20, fn _ -> Accounts.sign_in_with_link(link) end)
+    assert Enum.count(results, &match?({:ok, _token}, &1)) == 1
+  end
+
   defp at_once(times, fun) do
     1..times
     |> Enum.map(fn n -> Task.async(fn -> Sandbox.unboxed_run(Repo, fn -> fun.(n) end) end) end)
```

And `test/elxrbb/cluster_test.exs`. Swoosh has settings of its own, which the second
node needs too. `persistent` keeps them when the library starts and loads its defaults:

```diff file=test/elxrbb/cluster_test.exs
@@ -20,8 +20,8 @@
       :peer.start_link(%{name: :second, host: ~c"127.0.0.1", args: [~c"-setcookie", cookie]})
 
     :ok = :erpc.call(node, :code, :add_paths, [:code.get_path()])
-    config = for app <- [:phoenix, :elxrbb], do: {app, Application.get_all_env(app)}
-    :ok = :erpc.call(node, Application, :put_all_env, [config])
+    config = for app <- [:phoenix, :swoosh, :elxrbb], do: {app, Application.get_all_env(app)}
+    :ok = :erpc.call(node, Application, :put_all_env, [config, [persistent: true]])
 
     # The second node saves for real, as a server would, and not in the sandbox.
     repo = :elxrbb |> Application.fetch_env!(Repo) |> Keyword.delete(:pool)
```

```console run
$ mix check
Result: 102 passed (3 doctests, 99 tests)
```

## Try it

```console run
$ mix ecto.migrate
```

```console
$ iex -S mix phx.server
```

1. Open <http://localhost:4000/sign-in> and type any address, such as
   `you@example.com`.
2. Your email is at <http://localhost:4000/dev/mailbox>. Open the link in it, and
   choose a name.
3. Start a topic, reply to it, and edit your reply.
4. Open a private window, which has cookies of its own, and sign in with another
   address. Reply to yourself, and watch the other window.
5. Open the same topic in a second tab and sign out in the first. The second tab
   notices.

## How this differs from `phx.gen.auth`

The ideas are the same, so you should recognize most of what the generator writes:

| Here | Generated |
| --- | --- |
| `Account`, separate from the public `User` | One `User` with both |
| An account exists once the link was opened | Exists at once, and is confirmed later |
| `links` and `sessions` | One table, `users_tokens`, with a `context` |
| `@current_account` | `@current_scope`, a struct that you can extend |
| The email is a job | The email is sent at once |
| The cookie lasts two weeks | A box to tick, "keep me logged in" |
| | A page to change the email address |

For your next project, use the generator. Many people have looked for mistakes in it.
Now you can read it, and change it without fear.

## What is missing

- The forum only speaks HTTP. The cookie is ready for HTTPS, and lesson 16 adds it.
- Members cannot delete their account.
- You cannot change your email address yet. That is the first exercise.
- Only `iex` can open a forum, and nobody can remove a post that is not their own.
  Moderators arrive in lesson 14.

You also only find out that someone answered you if you go and look. In lesson 13 the
forum will tell you.

## What to take away

- Find out who is asking on the server, from the session. Never let the browser say it.
- Check permission where the change is made. A hidden button is not a check.
- Store hashes of passwords and tokens, never the values themselves.
- A session that is a row in a table can be ended.
- Limit what a program could do thousands of times.
- Give the same answer whether or not an account exists.
- Test what must not work.

## Exercises

1. Let members change their email address. To which address do you send the link, and
   what should the old address hear about it?
2. After signing in, everyone lands on the front page. Take them back to the topic they
   came from. What could go wrong if the address to return to is in the link?
3. Show members a list of their sessions, with a button to end each one. What would you
   need to store so that they can tell them apart?

---

Next: [Lesson 13, "Notifications"](13-notifications.md).
