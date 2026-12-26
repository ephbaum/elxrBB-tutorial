# Outline

Each lesson was written after its code worked. They build on each other, so read them
in order.

## Elixir and OTP

| # | Lesson | What you learn | Status |
| --- | --- | --- | --- |
| 1 | [A project, a module, a test](01-a-project-a-module-a-test.md) | Pipes, clauses, guards and doctests | Written |
| 2 | [The board as plain data](02-the-board-as-plain-data.md) | Structs, `with`, matching and immutability | Written |
| 3 | [Processes hold state](03-processes-hold-state.md) | `spawn` and `receive`, then a GenServer | Written |
| 4 | [Supervision and ETS](04-supervision-and-ets.md) | What a crash loses, and what survives it | Written |
| 5 | [Threads, edits and soft deletion](05-threads-edits-and-soft-deletion.md) | Recursion, and rules that protect other people's posts | Written |
| 6 | [Events](06-events.md) | Naming what happened and publishing it to other nodes with `:pg` | Written |
| 7 | [Presence](07-presence.md) | Who is online, with no table and no clean-up job | Written |
| 8 | [Counters](08-counters.md) | Counting page views without a database write for each | Written |

## The usual stack

| # | Lesson | What you learn | Status |
| --- | --- | --- | --- |
| 9 | [Phoenix in front](09-phoenix-in-front.md) | LiveView as one more process that receives events | Written |
| 10 | [PostgreSQL behind](10-postgresql-behind.md) | Ecto, migrations, transactions, and when you do not need a process | Written |
| 11 | [Reliable events with Oban](11-reliable-events-with-oban.md) | Saving a change and its follow-up work together; safe retries | Written |
| 12 | [Accounts and signing in](12-accounts-and-signing-in.md) | Sign-in links, sessions, passwords, and limits on guessing | Written |
| 13 | [Writing posts](13-writing-posts.md) | Forms in LiveView, and taking the author from the session | Written |

## A board you could run

| # | Lesson | What you learn | Status |
| --- | --- | --- | --- |
| 14 | [Notifications](14-notifications.md) | Adding a feature by listening to events that already exist | Written |
| 15 | [Roles and moderation](15-roles-and-moderation.md) | Permissions, and an audit trail built from events | Written |
| 16 | [Pagination and search](16-pagination-and-search.md) | Queries that stay fast on a large forum | Written |
| 17 | [Deleting an account](17-deleting-an-account.md) | Finding every trace of a person, and what stays for the others | Written |
| 18 | [A clustered deployment](18-a-clustered-deployment.md) | Releases, migrations and TLS on two nodes | Written |

Possible extensions after that: voting, Markdown, avatars, private messages and
an admin dashboard.
