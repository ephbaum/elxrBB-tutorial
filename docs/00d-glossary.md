# Glossary

The terms that the lessons use, with the lesson that explains each one.

| Term | Meaning | Lesson |
| --- | --- | --- |
| Account | The private record of how someone signs in | [12](12-accounts-and-signing-in.md) |
| Agent | A small ready-made process that only holds a value | [7](07-presence.md) |
| Alias | A line that lets you use a module's last name alone: `Slug` for `ElxrBB.Board.Slug` | [1](01-a-project-a-module-a-test.md) |
| Anonymous function | A function without a name, written `fn n -> n + 1 end` or `&(&1 + 1)`, and called with a dot: `add.(1)` | [1](01-a-project-a-module-a-test.md) |
| Application | A set of modules that OTP can start and stop as a unit. Your project is one | [4](04-supervision-and-ets.md) |
| Arity | The number of arguments a function takes. `slugify/1` takes one | [1](01-a-project-a-module-a-test.md) |
| Assigns | The values that a page or component can show, written `@name` | [9](09-phoenix-in-front.md) |
| At least once | A promise that work is never lost, although it may be done twice | [11](11-reliable-events-with-oban.md) |
| Atom | A name that stands for itself, such as `:ok` | [1](01-a-project-a-module-a-test.md) |
| Atomic | Done as a single step, so that nothing can happen halfway through | [8](08-counters.md) |
| Audit log | A record of who used which power, when and why | [15](15-roles-and-moderation.md) |
| Backoff | Waiting longer after each failure before trying again | [11](11-reliable-events-with-oban.md) |
| BEAM | The virtual machine that runs Erlang and Elixir | [1](01-a-project-a-module-a-test.md) |
| Behaviour | A set of callbacks that a module agrees to provide, like an interface | [3](03-processes-hold-state.md) |
| Binary | A sequence of bytes. Every Elixir string is one | [1](01-a-project-a-module-a-test.md) |
| Callback | A function that you write and a library calls, such as `init` or `handle_call` | [3](03-processes-hold-state.md) |
| Changeset | A requested change to a record, together with everything that is wrong with it | [10](10-postgresql-behind.md) |
| Child | A process that a supervisor starts and looks after | [4](04-supervision-and-ets.md) |
| Clause | One of several definitions of the same function. The first that fits runs | [1](01-a-project-a-module-a-test.md) |
| Component | A function that returns HTML and is used as a tag, such as `<.time />` | [9](09-phoenix-in-front.md) |
| Comprehension | `for`, which builds a new collection from an existing one | [2](02-the-board-as-plain-data.md) |
| Connection | The struct that holds a web request and its response, usually called `conn` | [9](09-phoenix-in-front.md) |
| Constraint | A rule that the database enforces, whatever the application does | [10](10-postgresql-behind.md) |
| Controller | Functions that answer ordinary web requests | [12](12-accounts-and-signing-in.md) |
| Cookie | The secret that nodes must share before they can connect | [6](06-events.md) |
| Cross-site request forgery (CSRF) | An attack in which another site sends a request in the name of your visitor | [12](12-accounts-and-signing-in.md) |
| Cross-site scripting (XSS) | An attack that gets a script of the attacker's into your page | [9](09-phoenix-in-front.md) |
| Dependency | A library that a project uses, usually from Hex | [9](09-phoenix-in-front.md) |
| Digest | One message about several things that happened | [14](14-notifications.md) |
| Doctest | An `iex>` example in documentation that also runs as a test | [1](01-a-project-a-module-a-test.md) |
| Ecto | Elixir's library for working with databases | [10](10-postgresql-behind.md) |
| Endpoint | Where every web request enters a Phoenix application | [9](09-phoenix-in-front.md) |
| ETS | In-memory tables, built into the BEAM, that many processes can read at once | [4](04-supervision-and-ets.md) |
| Event | A record of something that has happened, such as `:reply_posted` | [6](06-events.md) |
| Exit | How a process stops because of a problem | [3](03-processes-hold-state.md) |
| Exit signal | What a process receives when a linked process crashes, or when it is told to stop | [8](08-counters.md) |
| Flash | A message that is shown once, on the next page | [12](12-accounts-and-signing-in.md) |
| Foreign key | A column that must point to an existing row in another table | [10](10-postgresql-behind.md) |
| Full-text search | Search that compares words, in any of their forms, and not letters | [16](16-pagination-and-search.md) |
| Generated column | A column that the database works out from other columns, and keeps right | [16](16-pagination-and-search.md) |
| GenServer | OTP's ready-made process for holding state and answering requests | [3](03-processes-hold-state.md) |
| Guard | A condition after `when` that a clause must also meet | [1](01-a-project-a-module-a-test.md) |
| Hash | The result of a function that is easy to run forwards and practically impossible to run backwards | [12](12-accounts-and-signing-in.md) |
| Head and tail | The first element of a list, and the list of all the others: `[head \| tail]` | [5](05-threads-edits-and-soft-deletion.md) |
| Heartbeat | A small message sent at regular times, to show that the sender is still there | [7](07-presence.md) |
| HEEx | HTML with Elixir in it, written with `~H` | [9](09-phoenix-in-front.md) |
| HSTS | A header that tells browsers to use only HTTPS for your site | [18](18-a-clustered-deployment.md) |
| Idempotent | Safe to do twice, with the same result as doing it once | [11](11-reliable-events-with-oban.md) |
| Immutable | Unable to change. Every Elixir value is; "changing" one makes a new value | [2](02-the-board-as-plain-data.md) |
| Index | A structure that lets the database find rows without reading them all | [10](10-postgresql-behind.md) |
| Interpolation | Putting a value inside a string: `"Hello #{name}"` | [2](02-the-board-as-plain-data.md) |
| Job | A piece of work saved in the database, to be done soon and tried again if it fails | [11](11-reliable-events-with-oban.md) |
| Keyset pagination | Asking for the rows after the last one that you saw, and not for page 7 | [16](16-pagination-and-search.md) |
| Keyword list | A list of pairs with atoms as keys: `[username: "is required"]` | [2](02-the-board-as-plain-data.md) |
| Link | A tie between two processes: if one crashes, so does the other | [3](03-processes-hold-state.md) |
| List | Any number of values, in order: `[1, 2, 3]` | [2](02-the-board-as-plain-data.md) |
| LiveView | A page that is a process, and updates in the browser when its state changes | [9](09-phoenix-in-front.md) |
| Lock | A claim on a row that makes other changes to it wait | [10](10-postgresql-behind.md) |
| Macro | A function that receives code rather than its result, such as `assert` | [1](01-a-project-a-module-a-test.md) |
| Mailbox | Where a process's messages wait until it reads them | [3](03-processes-hold-state.md) |
| Map | Values looked up by key: `%{username: "ada"}` | [2](02-the-board-as-plain-data.md) |
| Match | What `=` does: fit the value on the right to the pattern on the left | [2](02-the-board-as-plain-data.md) |
| Message | Any value that one process sends to another | [3](03-processes-hold-state.md) |
| Migration | A change to the shape of the database, kept as a file | [10](10-postgresql-behind.md) |
| Mix | The build tool: creates projects, compiles, fetches libraries, runs tests | [1](01-a-project-a-module-a-test.md) |
| Module | A named group of functions | [1](01-a-project-a-module-a-test.md) |
| Module attribute | A value attached to a module with `@`, such as `@max_length` or `@doc` | [1](01-a-project-a-module-a-test.md) |
| Monitor | A request to be told when another process ends | [3](03-processes-hold-state.md) |
| N+1 problem | Fetching a list, and then one more query for each item in it | [10](10-postgresql-behind.md) |
| `nil` | No value | [1](01-a-project-a-module-a-test.md) |
| Node | A running BEAM. Nodes can connect and send each other messages | [6](06-events.md) |
| Oban | A library that keeps jobs in the database and runs them | [11](11-reliable-events-with-oban.md) |
| OTP | The libraries that come with Erlang, used to build systems that keep running | [1](01-a-project-a-module-a-test.md) |
| Pattern matching | Choosing code, or pulling out values, by the shape of the data | [1](01-a-project-a-module-a-test.md) |
| `:pg` | Erlang's process groups: named groups that processes join, shared between nodes | [6](06-events.md) |
| Phoenix | Elixir's framework for web applications | [9](09-phoenix-in-front.md) |
| Pid | The identifier of a process, used to send it messages | [3](03-processes-hold-state.md) |
| Pin | `^`, which makes a pattern compare with a variable instead of filling it in | [2](02-the-board-as-plain-data.md) |
| Pipe | `\|>`, which passes a value on as the first argument of the next call | [1](01-a-project-a-module-a-test.md) |
| Plug | A step that takes a web request, does something with it and passes it on | [9](09-phoenix-in-front.md) |
| Policy | The rules about who may do what, in one place | [15](15-roles-and-moderation.md) |
| Pool | A set of open connections that are borrowed and given back | [10](10-postgresql-behind.md) |
| Presence | Knowing who is online now, from the processes that are alive | [7](07-presence.md) |
| Process | A piece of running code with its own memory, managed by the BEAM | [3](03-processes-hold-state.md) |
| Protocol | A function whose code depends on the type of the value, open to new types | [9](09-phoenix-in-front.md) |
| Publish and subscribe | Sending a message to whoever has asked for it, without knowing who they are | [6](06-events.md) |
| Query plan | The steps that the database takes to answer a query | [16](16-pagination-and-search.md) |
| Queue | A named line of jobs, with a limit on how many run at once | [11](11-reliable-events-with-oban.md) |
| Race condition | A mistake that depends on which of two things happens first | [2](02-the-board-as-plain-data.md) |
| Raise | To throw an exception | [1](01-a-project-a-module-a-test.md) |
| Range | All whole numbers between two others: `1..10` | [2](02-the-board-as-plain-data.md) |
| Rate limit | A rule about how often someone may do something | [12](12-accounts-and-signing-in.md) |
| Recursion | A function that handles one piece of the data and calls itself for the rest | [5](05-threads-edits-and-soft-deletion.md) |
| Reference | A unique value, used to match a reply to its request | [3](03-processes-hold-state.md) |
| Release | Your application, its libraries and Erlang in one folder that runs without Mix | [18](18-a-clustered-deployment.md) |
| Repo | The module that all database queries go through | [10](10-postgresql-behind.md) |
| Rescue | To catch an exception and carry on | [8](08-counters.md) |
| Reverse proxy | A program that takes the requests of visitors and passes them on to your nodes | [18](18-a-clustered-deployment.md) |
| Role | What kind of member someone is, which decides what they may do | [15](15-roles-and-moderation.md) |
| Rolling deployment | Replacing the nodes one at a time, so that some are always there | [18](18-a-clustered-deployment.md) |
| Router | The part of Phoenix that picks a page by its address | [9](09-phoenix-in-front.md) |
| Salt | Random data in a password's hash, so that equal passwords look different | [12](12-accounts-and-signing-in.md) |
| Sandbox | A transaction around each test, which is undone at the end | [10](10-postgresql-behind.md) |
| Schema | A struct that knows which table it belongs to | [10](10-postgresql-behind.md) |
| Session | One browser in which someone is signed in | [12](12-accounts-and-signing-in.md) |
| Sigil | Shorthand that starts with `~`, such as `~r/…/` for a regular expression | [1](01-a-project-a-module-a-test.md) |
| Soft deletion | Marking a record as deleted instead of removing it | [5](05-threads-edits-and-soft-deletion.md) |
| SQL injection | An attack that gets input run as part of a query | [10](10-postgresql-behind.md) |
| State | What a process carries from one message to the next | [3](03-processes-hold-state.md) |
| Struct | A map with a name and a fixed set of keys | [2](02-the-board-as-plain-data.md) |
| Supervision tree | Supervisors and their children, some of which may be supervisors too | [4](04-supervision-and-ets.md) |
| Supervisor | A process that starts others and restarts them if they stop | [4](04-supervision-and-ets.md) |
| Tagged tuple | A tuple whose first element says what it is: `{:ok, user}` | [2](02-the-board-as-plain-data.md) |
| Tail call | A call that is the last thing a function does, so it takes no extra memory | [3](03-processes-hold-state.md) |
| Task | A process that does one job and sends back the result | [3](03-processes-hold-state.md) |
| Token | A long random value that proves something about whoever has it | [12](12-accounts-and-signing-in.md) |
| Transaction | A group of changes that all happen, or none do | [10](10-postgresql-behind.md) |
| Trigger | A function that the database runs by itself when a row changes | [15](15-roles-and-moderation.md) |
| Tuple | A few values in fixed positions: `{:ok, 1}` | [2](02-the-board-as-plain-data.md) |
| Upsert | An insert that says what to do if the row already exists | [14](14-notifications.md) |
| UTF-8 | The usual way to write text as bytes. A letter can take more than one | [3](03-processes-hold-state.md) |
| Webhook | An address that a program sends a request to when something happens | [11](11-reliable-events-with-oban.md) |
| WebSocket | A connection between a browser and a server that stays open in both directions | [7](07-presence.md) |
| `with` | Runs steps in order, and stops at the first one that does not match | [2](02-the-board-as-plain-data.md) |
| Worker | A module that knows how to do one kind of job | [11](11-reliable-events-with-oban.md) |
