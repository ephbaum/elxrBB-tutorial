# Builds the application by following the lessons, exactly as a reader would.
#
#     elixir bin/replay.exs [--app PATH] [--out DIR]
#
# Each lesson's code blocks run from top to bottom in one working directory.
# The word after the language says what a block is for:
#
#     ```console run            commands after "$ " must succeed
#     ```console fails          commands after "$ " must fail
#     ```elixir file=PATH       the complete contents of a file
#     ```diff file=PATH         a change to a file that already exists
#     ```elixir iex             a session whose results are checked as doctests
#     ```elixir excerpt=PATH    lines quoted from a file that already exists
#     ```elixir example         an illustration, which nothing checks
#
# Any other elixir or diff block is an error, so no code goes unchecked by
# accident. In a console block, a "Result:" line is compared with the output.
#
# With --app, the files left after each lesson must also match the commit that
# lessons.exs names for it in that checkout of the application. "mix deps.get" then
# installs the versions in that commit's mix.lock, so a new release of a library
# cannot change the result. Without --app it installs the latest that mix.exs allows.

defmodule Replay do
  @root Path.expand("..", __DIR__)

  # Files that the application repository writes for its own readers.
  @app_only ["README.md", "CHANGELOG.md", "LICENSE"]

  @actions ~w(run fails iex example)

  def main(argv) do
    {opts, []} = OptionParser.parse!(argv, strict: [app: :string, out: :string])

    out = Path.expand(opts[:out] || Path.join(System.tmp_dir!(), "elxrbb-replay"))
    app = opts[:app] && Path.expand(opts[:app])

    if File.exists?(out), do: abort("#{out} already exists; remove it or pass --out")
    File.mkdir_p!(out)

    {lessons, _bindings} = Code.eval_file(Path.join(@root, "lessons.exs"))

    Enum.reduce(lessons, out, fn {lesson, ref}, dir ->
      IO.puts("== #{lesson}")

      if app, do: lock(dir, app, ref)
      dir = @root |> Path.join(lesson) |> parse() |> Enum.reduce(dir, &step(&1, &2, lesson))
      if app, do: compare(dir, app, ref, lesson)
      dir
    end)

    IO.puts("\n#{length(lessons)} lessons replayed in #{out}")
  end

  ## Reading a lesson

  defp parse(path) do
    path
    |> File.stream!()
    |> Stream.with_index(1)
    |> Enum.reduce({[], nil}, fn
      {"```" <> info, line}, {blocks, nil} ->
        {blocks, %{info: String.split(info), line: line, body: []}}

      {"```" <> _, _line}, {blocks, open} ->
        {[finish(open) | blocks], nil}

      {_text, _line}, {blocks, nil} ->
        {blocks, nil}

      {text, _line}, {blocks, open} ->
        {blocks, %{open | body: [text | open.body]}}
    end)
    |> case do
      {blocks, nil} -> Enum.reverse(blocks)
      {_blocks, open} -> abort("#{path}:#{open.line}: code block is never closed")
    end
  end

  defp finish(block) do
    body = block.body |> Enum.reverse() |> Enum.join()
    {lang, marker} = lang_and_marker(block.info)
    %{lang: lang, action: action(marker), line: block.line, body: body}
  end

  defp lang_and_marker([]), do: {nil, nil}
  defp lang_and_marker([lang]), do: {lang, nil}
  defp lang_and_marker([lang, marker | _]), do: {lang, marker}

  defp action("file=" <> path), do: {:file, path}
  defp action("excerpt=" <> path), do: {:excerpt, path}
  defp action(marker) when marker in @actions, do: String.to_atom(marker)
  defp action(nil), do: nil
  defp action(other), do: {:unknown, other}

  ## Following it. Each step returns the directory the next one starts in.

  defp step(%{lang: "console", action: action} = block, dir, lesson)
       when action in [:run, :fails] do
    commands = for "$ " <> command <- String.split(block.body, "\n"), do: command
    expected = for "Result:" <> _ = line <- String.split(block.body, "\n"), do: line

    {dir, output} =
      Enum.reduce(commands, {dir, ""}, fn command, {dir, output} ->
        {dir, new_output} = run(command, dir, action, block, lesson)
        {dir, output <> new_output}
      end)

    for line <- expected, not String.contains?(output, line) do
      fail(block, lesson, "the output does not contain #{inspect(line)}:\n#{output}")
    end

    dir
  end

  defp step(%{lang: "diff", action: {:file, path}} = block, dir, lesson) do
    patch = Path.join(System.tmp_dir!(), "replay-#{System.unique_integer([:positive])}.diff")
    wait_for_next_second()
    File.write!(patch, "--- a/#{path}\n+++ b/#{path}\n" <> block.body)
    {output, status} = shell("patch --fuzz=0 --posix -p1 < '#{patch}'", dir)
    File.rm!(patch)

    if status != 0, do: fail(block, lesson, "the change does not apply to #{path}:\n#{output}")
    report(block, "changed #{path}")
    dir
  end

  defp step(%{action: {:file, path}} = block, dir, _lesson) do
    target = Path.join(dir, path)
    File.mkdir_p!(Path.dirname(target))
    wait_for_next_second()
    File.write!(target, block.body)
    report(block, "wrote #{path}")
    dir
  end

  defp step(%{action: {:excerpt, path}} = block, dir, lesson) do
    with {:ok, contents} <- File.read(Path.join(dir, path)),
         true <- String.contains?(squash(contents), squash(block.body)) do
      report(block, "quoted #{path}")
      dir
    else
      _ -> fail(block, lesson, "these lines are not in #{path}")
    end
  end

  # ExUnit can already check "iex>" examples, so the session becomes a doctest
  # inside the project. Joining its lines keeps variables alive between them.
  defp step(%{lang: "elixir", action: :iex} = block, dir, lesson) do
    session = Path.join(dir, "replay_session.md")
    test = Path.join(dir, "test/replay_session_test.exs")

    File.write!(session, String.replace(block.body, ~r/\n\s*\n/, "\n"))

    File.write!(test, """
    defmodule ReplaySessionTest do
      use ExUnit.Case
      doctest_file #{inspect(session)}
    end
    """)

    {output, status} = shell("mix test test/replay_session_test.exs", dir)
    File.rm!(session)
    File.rm!(test)

    if status != 0, do: fail(block, lesson, "the session gives other results:\n#{output}")
    report(block, "checked an iex session")
    dir
  end

  defp step(%{action: {:unknown, marker}} = block, _dir, lesson) do
    fail(block, lesson, "#{inspect(marker)} is not a kind of block")
  end

  defp step(%{lang: lang, action: nil} = block, _dir, lesson) when lang in ["elixir", "diff"] do
    fail(block, lesson, "this block needs a marker, such as file=PATH or example")
  end

  defp step(_block, dir, _lesson), do: dir

  defp run("cd " <> path = command, dir, _action, block, lesson) do
    dir = Path.expand(path, dir)
    if not File.dir?(dir), do: fail(block, lesson, "#{command}: no such directory")
    {dir, ""}
  end

  defp run(command, dir, action, block, lesson) do
    {output, status} = shell(command, dir)

    case {action, status} do
      {:run, 0} -> :ok
      {:fails, status} when status != 0 -> :ok
      {:run, _} -> fail(block, lesson, "#{command} failed:\n#{output}")
      {:fails, 0} -> fail(block, lesson, "#{command} was meant to fail:\n#{output}")
    end

    report(block, "#{command}#{if action == :fails, do: " (failed, as the lesson says)"}")
    {dir, output}
  end

  defp shell(command, dir) do
    result = System.cmd("sh", ["-c", command], cd: dir, stderr_to_stdout: true)
    Process.put(:last_command, System.os_time(:second))
    result
  end

  # Mix finds changed files by their modification time, in whole seconds. A file
  # written in the same second as a compile can look unchanged, so wait for the
  # next one. A reader is never that quick.
  defp wait_for_next_second do
    if System.os_time(:second) == Process.get(:last_command) do
      Process.sleep(1_000 - rem(System.os_time(:millisecond), 1_000))
      wait_for_next_second()
    end
  end

  defp squash(text), do: String.replace(text, ~r/\s+/, " ") |> String.trim()

  ## Comparing the result with the application

  defp lock(dir, app, ref) do
    fetch(app, ref)

    with {contents, 0} <- git(app, ["show", "#{ref}:mix.lock"]) do
      File.write!(Path.join(dir, "mix.lock"), contents)
    end
  end

  # A squash merge leaves the lesson's commit out of the clone, but GitHub still
  # serves it to anyone who asks for it by name.
  defp fetch(app, ref) do
    if elem(git(app, ["cat-file", "-e", "#{ref}^{commit}"]), 1) != 0 do
      git(app, ["fetch", "--quiet", "origin", ref])
    end
  end

  defp compare(dir, app, ref, lesson) do
    {listing, status} = git(app, ["ls-tree", "-r", "--name-only", ref])
    if status != 0, do: abort("#{lesson}: #{app} has no commit #{ref}:\n#{listing}")

    theirs = MapSet.new(String.split(listing, "\n", trim: true)) |> without_app_files()
    ours = dir |> project_files() |> without_app_files()

    problems =
      for(path <- MapSet.difference(theirs, ours), do: "only in the application: #{path}") ++
        for(path <- MapSet.difference(ours, theirs), do: "only in the lessons: #{path}") ++
        for path <- MapSet.intersection(ours, theirs),
            {contents, 0} = git(app, ["show", "#{ref}:#{path}"]),
            contents != File.read!(Path.join(dir, path)),
            do: "different: #{path}"

    if problems != [] do
      abort("#{lesson} does not build #{ref}:\n  " <> Enum.join(problems, "\n  "))
    end

    IO.puts("  matches the application at #{ref}")
  end

  defp project_files(dir) do
    for path <- Path.wildcard(Path.join(dir, "**"), match_dot: true),
        File.regular?(path),
        relative = Path.relative_to(path, dir),
        hd(Path.split(relative)) not in ["_build", "deps", ".git"],
        into: MapSet.new(),
        do: relative
  end

  defp without_app_files(paths), do: MapSet.difference(paths, MapSet.new(@app_only))

  defp git(repo, args), do: System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)

  ## Output

  defp report(block, message), do: IO.puts("  line #{block.line}: #{message}")

  defp fail(block, lesson, message), do: abort("#{lesson}:#{block.line}: #{message}")

  defp abort(message) do
    IO.puts(:stderr, "\n" <> message)
    System.halt(1)
  end
end

Replay.main(System.argv())
