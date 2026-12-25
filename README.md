# The elxrBB tutorial

Build a bulletin board in Elixir, from the first module to a deployment on two
connected nodes.

This is for people who can already program, in any language, and who want to
understand Elixir from the bottom up. You will write a process by hand
before you use a GenServer, and use OTP before you use Phoenix. When the
framework arrives, you will know what it is doing for you.

**[Start with lesson 1](docs/01-a-project-a-module-a-test.md)**, or read the
[introduction](docs/00b-introduction.md) first.

## Where it stands

All 16 planned lessons are written. The [outline](docs/00a-outline.md) lists them, and
some ideas for more.

The finished code for each lesson is in
[ephbaum/elxrBB](https://github.com/ephbaum/elxrBB), one commit per lesson.

## How the lessons stay correct

Every line of code that you need is in the text. On each change, CI follows the
lessons as a reader would: it runs the commands, writes the files, applies the
edits and checks the `iex` sessions. The result has to pass its tests and match
the application exactly.

To do the same on your machine, you need Elixir, `patch`, a network connection and
the PostgreSQL from [lesson 10](docs/10-postgresql-behind.md):

```console
$ elixir bin/replay.exs --app ../elxrBB
```

The comment at the top of [bin/replay.exs](bin/replay.exs) explains how to mark
the code blocks in a lesson.

## Where this came from

The project began in 2023 as an experiment in writing a tutorial with ChatGPT.
The lessons read well, but the code did not work. A restart in 2025 cleaned up
the prose without building the application. Both are in the
[archive](docs/archive/README.md), along with the
[original README](docs/archive/original-readme.md), which predicted most of it.

This version is also written with AI. The difference is that the code runs before
the lesson is published, and a machine checks that the two agree.

## License

[GPL-3.0](LICENSE)
