# Introduction

elxrBB is a bulletin board: forums, topics, replies, and a list of who is online.
In this series you build all of it, and finish by deploying it.

## Why a bulletin board

A forum looks like four database tables, and in many languages that is how you
would build it. The interesting parts are the ones that tables handle badly:

- Who is reading this page right now?
- Someone replied while you were reading. How does your page find out?
- A thousand people open the same topic. Does each visit have to write to the
  database to count it?
- A reply should send five emails. What if the server stops after the second?

Elixir runs on a virtual machine that was built for problems like these. A forum
gives you a reason to meet each part of it.

## The order

1. **Elixir and OTP, lessons 1 to 8.** Plain data first, then processes,
   supervision, events, presence and counters. There's nothing to install except
   Elixir.
2. **The usual stack, lessons 9 to 13.** Phoenix shows the board in a browser,
   PostgreSQL stores it, Oban runs background jobs, and people sign in and write.
3. **A board you could run, lessons 14 to 18.** Notifications, moderation,
   search, members who leave, and a deployment on two nodes.

Events get their own lesson early, before there's a database. A system that says
what happened, rather than only storing the result, is easy to extend later. A
system that doesn't is hard to change. Lesson 14 is where that pays off.

## What you need

You should be comfortable with programming, a terminal and Git. You don't need
any Elixir, or any other functional language.

macOS, Linux and Windows all work. If you use Windows, start with
[Elixir on Windows](00c-elixir-on-windows.md).

Some lessons compare functional code with object-oriented code, because that is
the style most people learn first. Those comparisons explain the idea in general
terms and don't assume a particular language or framework.

## How to read a lesson

Type the code, or copy it. Nothing is left out: new files appear in full, and
changes appear as diffs, where a line starting with `+` is added and one starting
with `-` is removed. A line starting with `$` is a command for your terminal.

New terms are in **bold** where they are explained. The
[glossary](00d-glossary.md) has them all in one place.

Each lesson ends with exercises that have no answers here. The next lesson never
depends on them, so do them on a branch.

Start with [lesson 1](01-a-project-a-module-a-test.md).
