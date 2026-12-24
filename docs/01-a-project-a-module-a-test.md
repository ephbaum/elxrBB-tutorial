# Lesson 1: A project, a module, a test

You will create the elxrBB project and write its first real module: the one that
turns a topic title such as "What's new in Elixir?" into `whats-new-in-elixir`
for its URL. It is a small job, and it needs most of the Elixir you will use
every day.

There is no Phoenix yet, and no database. Many introductions to Elixir begin with
them. This series begins with the language, and adds them once you can see what
they are built on.

You should already know how to program, in any language. If yours is
object-oriented, look out for the places where this lesson compares the two
styles. New Elixir terms are in **bold** where they are explained, and the
[glossary](00d-glossary.md) collects them.

## Install Elixir

The series uses Elixir 1.20.5 on Erlang/OTP 29.2.1.

**On Windows**, read [Elixir on Windows](00c-elixir-on-windows.md) first. It
helps you choose between WSL2 and a native install, and brings you back here.

**On macOS or Ubuntu**, including Ubuntu in WSL2, the
[official install script](https://elixir-lang.org/install/) fetches both:

```console
$ curl -fsSO https://elixir-lang.org/install.sh
$ sh install.sh elixir@1.20.5 otp@29.2.1
```

It finishes by printing two `export PATH=…` lines. Add them to your shell profile,
such as `~/.bashrc` or `~/.zshrc`, and open a new terminal.

**On another Linux distribution**, the script stops with a message that it is not
supported. Use a version manager such as [mise](https://mise.jdx.dev) or
[asdf](https://asdf-vm.com), which also work on macOS and Ubuntu. Check the
version before you use your system's package manager, because it is often years
old.

Two names, because there are two things. **Erlang/OTP** is the virtual machine,
called the BEAM, plus the libraries that come with it. **Elixir** is a language
that compiles to run on that machine.

```console run
$ elixir --version
```

## Create the project

```console run
$ mix new elxrbb --module ElxrBB
$ cd elxrbb
```

`mix` is Elixir's build tool, and it comes with the language. It creates
projects, fetches the libraries they depend on, compiles them and runs their
tests. The application's name has to be lowercase, so `--module` tells Mix how to
capitalise the code: `ElxrBB`, not `Elxrbb`.

These are the parts that matter now:

| Path | What it is |
| --- | --- |
| `mix.exs` | The project's name, version, dependencies and settings, written in Elixir |
| `lib/` | Code that is compiled |
| `test/` | Tests, in `.exs` files that run without being compiled to disk |
| `.formatter.exs` | Settings for `mix format`, which ends arguments about layout |

Mix also wrote a sample module and a test for it. Run the test, then delete
both.

```console run
$ mix test
$ rm lib/elxr_bb.ex test/elxr_bb_test.exs
```

## Write a function

Create `lib/elxrbb/board/slug.ex`:

```elixir file=lib/elxrbb/board/slug.ex
defmodule ElxrBB.Board.Slug do
  @moduledoc """
  Turns titles into the readable part of a URL.
  """

  def slugify(title) do
    title
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "-")
  end
end
```

A **module** is a named group of functions. The last expression in a function is
its return value, so there is no `return` keyword.

This is the first difference from object-oriented code. There, an object keeps
data and the methods that work on it together, and a method can change the object
it belongs to. You might write `title.slugify()`. Here, a module holds only
functions. It has no instances and remembers nothing between calls. You pass the
title in, and a new value comes out: `Slug.slugify(title)`. Given the same title,
this function always gives the same answer, so there is nothing to set up before
you test it.

`|>` is the **pipe**. It passes the value on its left as the first argument of
the call on its right, so these two lines mean the same thing:

```elixir example
String.replace(String.downcase(title), ~r/[^a-z0-9]+/, "-")
title |> String.downcase() |> String.replace(~r/[^a-z0-9]+/, "-")
```

The second reads in the order that things happen. `~r/…/` is a regular
expression. The `~` marks a **sigil**, Elixir's shorthand for writing certain
kinds of value.

Now try it. `iex` is Elixir's interactive shell, and `-S mix` starts it with
your project loaded:

```console
$ iex -S mix
```

In PowerShell on Windows, type `iex.bat -S mix` instead.

```elixir iex
iex> alias ElxrBB.Board.Slug
iex> Slug.slugify("Hello World")
"hello-world"
iex> Slug.slugify("What's new?")
"what-s-new-"
```

An **alias** lets you write `Slug` for the full name. The second result is not good
enough: the apostrophe left a hole, and the question mark left a tail.

Keep this shell open as you work through the series. After you edit a file,
`recompile()` loads the new version.

## Write down what you wanted

Before you fix it, say what "fixed" means. Create
`test/elxrbb/board/slug_test.exs`:

```elixir file=test/elxrbb/board/slug_test.exs
defmodule ElxrBB.Board.SlugTest do
  use ExUnit.Case, async: true

  alias ElxrBB.Board.Slug

  test "lowercases and hyphenates" do
    assert Slug.slugify("Hello World") == "hello-world"
  end

  test "leaves no hyphens at the ends" do
    assert Slug.slugify("  Hello, World!  ") == "hello-world"
  end

  test "keeps a contraction in one piece" do
    assert Slug.slugify("What's new?") == "whats-new"
  end
end
```

```console fails
$ mix test
Result: 1/3 passed
```

`assert` is worth a closer look. Many test libraries have a separate function for
each kind of check, so that a failure can explain itself. Here you write an
ordinary comparison, and the failure still shows both sides:

```text
code:  assert Slug.slugify("What's new?") == "whats-new"
left:  "what-s-new-"
right: "whats-new"
```

`assert` is a **macro**: it receives the code you wrote rather than its result,
so it can take the comparison apart. `use ExUnit.Case` brings it in.
`async: true` lets this file run at the same time as others, which is safe
because nothing here is shared.

## Fix it

Replace `slug.ex` with this:

```elixir file=lib/elxrbb/board/slug.ex
defmodule ElxrBB.Board.Slug do
  @moduledoc """
  Turns titles into the readable part of a URL.

  A slug is decoration. The URL also carries the record's id, so two topics may
  share a slug without either becoming unreachable.
  """

  @max_length 72

  @doc """
  Builds a slug from `title`.

      iex> ElxrBB.Board.Slug.slugify("What's new in Elixir?")
      "whats-new-in-elixir"

  Accents are dropped rather than turned into gaps:

      iex> ElxrBB.Board.Slug.slugify("Café résumé")
      "cafe-resume"

  A title with nothing usable in it still gets a slug:

      iex> ElxrBB.Board.Slug.slugify("🎉🎉🎉")
      "untitled"
  """
  @spec slugify(String.t()) :: String.t()
  def slugify(title) when is_binary(title) do
    title
    |> String.normalize(:nfd)
    |> String.replace(~r/[\p{Mn}'’]/u, "")
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "-")
    |> String.trim("-")
    |> truncate()
    |> or_untitled()
  end

  defp truncate(slug) when byte_size(slug) <= @max_length, do: slug

  defp truncate(slug) do
    slug
    |> binary_part(0, @max_length)
    |> String.replace(~r/-[^-]*$/, "")
  end

  defp or_untitled(""), do: "untitled"
  defp or_untitled(slug), do: slug
end
```

The pipeline now reads as a list of decisions. This version also uses several
parts of Elixir for the first time, so take them one at a time.

### Accents

`String.normalize(:nfd)` splits "é" into "e" and a separate accent mark. The next
line removes the marks (`\p{Mn}`) together with apostrophes, so "résumé" becomes
"resume" and "What's" becomes "Whats".

`:nfd` is an **atom**: a name that stands for itself. Elixir uses atoms where
other languages use constants or enums. This one names a Unicode format.

### Clauses

`or_untitled` is defined twice. Each definition is a **clause** of the same
function. Elixir tries them from top to bottom and runs the first one whose
arguments match. The first clause matches only an empty string. The second matches
anything, and names it `slug`.

This is **pattern matching**: you describe the shape of the data, and Elixir picks
the code that fits. It often does the work of an `if` statement.

### Guards

A pattern can say "an empty string", but it cannot say "a string of 72 bytes or
fewer". For that you add a **guard**, which is a condition after the word `when`:

```elixir excerpt=lib/elxrbb/board/slug.ex
defp truncate(slug) when byte_size(slug) <= @max_length, do: slug
```

This clause runs only if the argument matches the pattern **and** the guard is
true. Otherwise Elixir moves on to the next clause. The next clause of `truncate`
has no guard, so it handles every slug that is too long: it cuts the slug, then
drops the partial word at the end.

You can try guards in `iex`. `fn … end` makes a function without a name, and it
can have clauses too. You call it with a dot before the brackets:

```elixir iex
iex> describe = fn
...>   "" -> "empty"
...>   text when byte_size(text) <= 5 -> "short"
...>   text when is_binary(text) -> "long"
...>   _ -> "not text"
...> end
iex> describe.("")
"empty"
iex> describe.("hello")
"short"
iex> describe.("hello world")
"long"
iex> describe.(42)
"not text"
```

`is_binary` asks whether a value is a string. Elixir stores a string as a
**binary**, which is a sequence of bytes, and that is where the name comes from.
`_` matches anything and ignores it.

Look at what happened to `42`. `byte_size(42)` is an error, because a number has
no bytes to count. In a guard, an error only means "this clause does not fit", so
Elixir carried on to the next one.

Guards run while Elixir is still choosing a clause, so they have to be quick and
cannot change anything. Only a
[fixed set of checks](https://hexdocs.pm/elixir/patterns-and-guards.html) is
allowed: comparisons, arithmetic, `and`, `or`, `not`, and functions such as
`is_binary` and `byte_size`. You cannot call `slugify` in a guard.

### When no clause fits

`slugify` has a guard too, `when is_binary(title)`, and no second clause to fall
back on. So what happens if you pass it something that is not a string? Try `nil`,
which is Elixir's word for "no value", like `null` in many other languages:

```elixir iex
iex> ElxrBB.Board.Slug.slugify(nil)
** (FunctionClauseError) no function clause matching in ElxrBB.Board.Slug.slugify/1
```

Elixir **raises** an error, which is its term for throwing an exception. The code
that was running stops there unless something handles the error. This one,
`FunctionClauseError`, means that Elixir tried every clause and none of them
fitted. You will meet it often.

The `/1` is the function's **arity**: the number of arguments it takes. Elixir
names functions this way, so `slugify/1` is "the `slugify` that takes one
argument".

The guard is there to make the mistake obvious. A topic with no title is a bug in
whatever called `slugify`, and the error points at this function. Without the
guard you would still get an error, but from somewhere inside `String.normalize`,
which is harder to trace back.

### The other new words

- `@max_length` is a **module attribute**, used here as a constant. `@doc` and
  `@moduledoc` are attributes too, and hold the documentation.
- `defp` defines a private function, which only its own module can call. `def`
  defines a public one.
- `@spec` states the types that a function takes and returns. It is for readers
  and tools; the compiler does its own checking whether or not you write one.

## Examples that cannot go stale

The `iex>` lines inside `@doc` are more than documentation. Tell the test file
to run them, and cover the edges while you are there:

```diff file=test/elxrbb/board/slug_test.exs
@@ -1,6 +1,8 @@
 defmodule ElxrBB.Board.SlugTest do
   use ExUnit.Case, async: true
 
+  doctest ElxrBB.Board.Slug
+
   alias ElxrBB.Board.Slug
 
   test "lowercases and hyphenates" do
@@ -14,4 +16,20 @@
   test "keeps a contraction in one piece" do
     assert Slug.slugify("What's new?") == "whats-new"
   end
+
+  test "cuts a long title between words" do
+    slug = Slug.slugify(String.duplicate("elixir ", 40))
+
+    assert byte_size(slug) <= 72
+    assert String.ends_with?(slug, "elixir")
+  end
+
+  test "cuts one very long word rather than losing it" do
+    assert Slug.slugify(String.duplicate("a", 100)) == String.duplicate("a", 72)
+  end
+
+  test "falls back when the title is blank" do
+    assert Slug.slugify("") == "untitled"
+    assert Slug.slugify("   ") == "untitled"
+  end
 end
```

```console run
$ mix test
Result: 9 passed (3 doctests, 6 tests)
```

`doctest` turned the three examples into three tests. An example that runs as a
test is called a **doctest**. If someone changes the
function and forgets the documentation, the build fails.

## One command before every commit

Edit `mix.exs` to add an alias called `check`:

```diff file=mix.exs
@@ -7,10 +7,17 @@
       version: "0.1.0",
       elixir: "~> 1.20",
       start_permanent: Mix.env() == :prod,
+      aliases: aliases(),
       deps: deps()
     ]
   end
 
+  # "mix check" ends by running tests, so the whole alias runs in the test
+  # environment.
+  def cli do
+    [preferred_envs: [check: :test]]
+  end
+
   # Run "mix help compile.app" to learn about applications.
   def application do
     [
@@ -18,6 +25,12 @@
     ]
   end
 
+  defp aliases do
+    [
+      check: ["format --check-formatted", "compile --warnings-as-errors", "test"]
+    ]
+  end
+
   # Run "mix help deps" to learn about dependencies.
   defp deps do
     [
```

```console run
$ mix check
Result: 9 passed (3 doctests, 6 tests)
```

It checks the formatting, compiles, and runs the tests. `--warnings-as-errors`
matters because the compiler's warnings are about real mistakes: a call to a
function that does not exist, or a comparison that can never be true.

Then pin the versions in a `.tool-versions` file, which mise, asdf and the next
step all read:

```text file=.tool-versions
erlang 29.2.1
elixir 1.20.5-otp-29
```

Finally, have GitHub run the same command on every pull request. Create
`.github/workflows/ci.yml`:

```yaml file=.github/workflows/ci.yml
name: CI

on:
  push:
    branches: [main]
  pull_request:

permissions:
  contents: read

jobs:
  check:
    runs-on: ubuntu-24.04
    steps:
      - uses: actions/checkout@v5
      - uses: erlef/setup-beam@v1
        with:
          version-file: .tool-versions
          version-type: strict
      - run: mix check
```

## What to take away

- Functions live in modules, apart from the data they work on. A module holds no
  hidden state.
- `|>` turns nested calls into a sequence.
- A function can have several clauses, and the first one that fits runs. The
  pattern describes the shape of the data, and a guard adds a condition to it.
- If no clause fits, Elixir raises a `FunctionClauseError`.
- Examples in documentation can be tests.

## Exercises

1. `Slug.slugify("C++ & C#")` returns `"c-c"`. Decide what it should return,
   write the test first, then add a step to the pipeline.
2. A title in Cyrillic becomes `"untitled"`. That works, because the URL also
   carries an id, but is it good enough? Find out what `String.replace` does with
   `~r/[^\p{L}\p{N}]+/u`, and what the result would mean for your URLs.
3. In `iex`, run `h String.replace` and then `h ElxrBB.Board.Slug.slugify`. Your
   documentation is available in the same place as the standard library's.

---

Next: [Lesson 2: The board as plain data](02-the-board-as-plain-data.md)
