defmodule Hologram.Test.ConsistencyTests do
  @moduledoc false

  # Checks that each Elixir consistency test has a JavaScript twin with the same name and the other way
  # round, or a mark with the reason why it has none.

  @elixir_dir "test/elixir/hologram/ex_js_consistency/"

  @js_dir "test/javascript/"

  # The JavaScript files in the folders of the consistency tests, without the end of their names.
  @js_glob "test/javascript/{elixir,erlang,ex_js_consistency}/**/*"

  # The JavaScript tests of everything but the Erlang and Elixir modules.
  @js_internals_dir "test/javascript/ex_js_consistency/"

  # Paths are relative to the repo root.
  @type elixir_test :: %{
          describe: String.t() | nil,
          file: String.t(),
          line: pos_integer,
          name: String.t(),
          tags: map
        }

  # The describes are the lines of the top-level ones. A file that doesn't parse has none of them, no
  # marks and no tests.
  @type js_file :: %{
          describes: [pos_integer],
          marks: [js_mark],
          parse_error: %{line: pos_integer, message: String.t()} | nil,
          path: String.t(),
          tests: [js_test]
        }

  # The statement is the lines of the one directly below the mark's comment, nil when there is none.
  @type js_mark :: %{line: pos_integer, reason: String.t() | nil, statement: Range.t() | nil}

  # The lines are the ones of the test's file on the stack when the test was declared, the innermost
  # first. The titles are the ones of its describes, the outermost first, and its own.
  @type js_test :: %{lines: [pos_integer, ...], titles: [String.t(), ...]}

  # What both test files of a pair are named after, like "erlang/zlib".
  @type pair :: String.t()

  @type problem :: %{
          file: String.t(),
          line: pos_integer,
          message: String.t(),
          name: String.t() | nil
        }

  @doc """
  Returns the problems of the test files of the given pairs in the given root dir, or of all of them
  when no pair is given, the JavaScript files with a wrong name included. Returns an error when the tests
  can't be compared.
  """
  @spec check([pair], Path.t()) :: {:ok, [problem]} | {:error, String.t()}
  def check(pairs, root_dir) do
    tool_versions =
      root_dir
      |> Path.join(".tool-versions")
      |> File.read!()

    with :ok <- check_versions(tool_versions, System.version(), System.otp_release()),
         {:ok, {elixir_paths, js_paths}} <- find_files(pairs, root_dir),
         {:ok, {elixir_tests, js_files}} <- read_files(elixir_paths, js_paths, root_dir) do
      # A misnamed file belongs to no pair, so only the check of all of them finds it.
      misnamed_files = if pairs == [], do: find_misnamed_js_files(root_dir), else: []
      name_problems = Enum.map(misnamed_files, &file_name_problem/1)

      {:ok, sort_problems(name_problems ++ problems(elixir_tests, js_files))}
    end
  end

  @doc """
  Returns an error when the given Elixir or OTP version is older than the one in the given content of
  .tool-versions, since some tests are defined only on newer versions.
  """
  @spec check_versions(String.t(), String.t(), String.t()) :: :ok | {:error, String.t()}
  def check_versions(tool_versions, elixir_version, otp_release) do
    [required_elixir] = Regex.run(~r/^elixir (\d+\.\d+)/m, tool_versions, capture: :all_but_first)
    [required_otp] = Regex.run(~r/^erlang (\d+)/m, tool_versions, capture: :all_but_first)

    %{major: major, minor: minor} = Version.parse!(elixir_version)
    required_minor_version = Version.parse!(required_elixir <> ".0")

    if {major, minor} < {required_minor_version.major, required_minor_version.minor} or
         String.to_integer(otp_release) < String.to_integer(required_otp) do
      {:error,
       "the check needs at least Elixir #{required_elixir} and OTP #{required_otp}, the versions in .tool-versions, but runs on Elixir #{elixir_version} and OTP #{otp_release}"}
    else
      :ok
    end
  end

  @doc """
  Returns the path of the Elixir test file of the given pair.
  """
  @spec elixir_path(pair) :: String.t()
  def elixir_path(pair), do: @elixir_dir <> pair <> "_test.exs"

  @doc """
  Returns the paths of the Elixir and JavaScript test files of the given pairs, relative to the given
  root dir, or of all of them when no pair is given. Returns an error when a pair has no file on either
  side, or when there are no files at all.
  """
  @spec find_files([pair], Path.t()) ::
          {:ok, {[String.t()], [String.t()]}} | {:error, String.t()}
  def find_files(pairs, root_dir) do
    elixir_paths = list_files(@elixir_dir <> "**/*_test.exs", root_dir)
    js_paths = list_files(@js_glob <> "_test.mjs", root_dir)

    known_pairs = Enum.map(elixir_paths ++ js_paths, &pair/1)
    unknown_pairs = Enum.reject(pairs, &(&1 in known_pairs))

    cond do
      known_pairs == [] ->
        {:error, "no consistency tests found in #{root_dir}"}

      pairs == [] ->
        {:ok, {elixir_paths, js_paths}}

      unknown_pairs == [] ->
        selected? = &(pair(&1) in pairs)
        {:ok, {Enum.filter(elixir_paths, selected?), Enum.filter(js_paths, selected?)}}

      true ->
        {:error,
         "no consistency tests found for #{Enum.join(unknown_pairs, ", ")}, a pair is named like erlang/zlib or interpreter/inspect"}
    end
  end

  @doc """
  Returns the paths of the JavaScript files in the folders of the consistency tests whose names don't end
  in _test.mjs, relative to the given root dir. Neither the check nor the test script reads them, so
  their tests would be missed.
  """
  @spec find_misnamed_js_files(Path.t()) :: [String.t()]
  def find_misnamed_js_files(root_dir) do
    (@js_glob <> ".mjs")
    |> list_files(root_dir)
    |> Enum.reject(&String.ends_with?(&1, "_test.mjs"))
  end

  @doc """
  Returns the path of the JavaScript test file of the given pair.
  """
  @spec js_path(pair) :: String.t()
  def js_path(pair) do
    dir = if module_pair?(pair), do: @js_dir, else: @js_internals_dir

    dir <> pair <> "_test.mjs"
  end

  @doc """
  Returns the pair the given test file belongs to, or nil for a JavaScript file in a folder that can't
  have consistency tests, since its Elixir file would be the one of another JavaScript file.
  """
  @spec pair(String.t()) :: pair | nil
  def pair(path)

  def pair(@elixir_dir <> rest), do: String.replace_suffix(rest, "_test.exs", "")

  def pair(@js_internals_dir <> rest) do
    pair = String.replace_suffix(rest, "_test.mjs", "")

    if module_pair?(pair), do: nil, else: pair
  end

  def pair(@js_dir <> rest) do
    pair = String.replace_suffix(rest, "_test.mjs", "")
    true = module_pair?(pair)

    pair
  end

  @doc """
  Returns the problems of the given tests and marks, sorted by file and line.
  """
  @spec problems([elixir_test], [js_file]) :: [problem]
  def problems(elixir_tests, js_files) do
    {paired_files, refused_files} = Enum.split_with(js_files, &pair(&1.path))
    {unparsed_files, parsed_files} = Enum.split_with(paired_files, & &1.parse_error)

    elixir_tests = Enum.map(elixir_tests, &normalize_elixir_test/1)
    js_tests = Enum.flat_map(parsed_files, &normalize_js_tests/1)

    # Whether the tests of a file that doesn't parse have twins isn't known.
    unparsed_pairs = Enum.map(unparsed_files, &pair(&1.path))
    comparable_elixir_tests = Enum.reject(elixir_tests, &(&1.pair in unparsed_pairs))

    problems =
      Enum.concat([
        Enum.map(refused_files, &refused_file_problem/1),
        Enum.map(unparsed_files, &parse_problem/1),
        Enum.flat_map(parsed_files, &describe_problems/1),
        Enum.flat_map(parsed_files, &js_mark_problems/1),
        duplicate_problems(elixir_tests ++ js_tests),
        Enum.flat_map(elixir_tests, &elixir_mark_problems/1),
        twin_problems(comparable_elixir_tests, js_tests, &js_path/1),
        twin_problems(js_tests, elixir_tests, &elixir_path/1)
      ])

    sort_problems(problems)
  end

  @doc """
  Returns the tests of the given Elixir test files, whose paths are relative to the given root dir. The
  bodies of the tests aren't compiled, and the test modules don't join the running suite.
  """
  @spec read_elixir_tests([String.t()], Path.t()) :: [elixir_test]
  def read_elixir_tests(paths, root_dir) do
    paths
    |> Task.async_stream(&compile_elixir_file(&1, root_dir), timeout: :infinity)
    |> Enum.zip(paths)
    |> Enum.flat_map(fn
      {{:ok, {:ok, tests}}, _path} -> tests
      {{:ok, {:error, message}}, path} -> raise "#{path} doesn't compile:\n#{message}"
    end)
  end

  @doc """
  Returns the tests and marks of the given JavaScript test files, whose paths are relative to the given
  root dir. The files are loaded, but their tests don't run.
  """
  @spec read_js_files([String.t()], Path.t()) :: [js_file]
  def read_js_files(paths, root_dir)

  # Without files mocha would look for some itself.
  def read_js_files([], _root_dir), do: []

  def read_js_files(paths, root_dir) do
    node_path = System.find_executable("node") || raise "node isn't on the PATH"

    unique_id = "#{System.pid()}_#{System.unique_integer([:positive])}"
    report_path = Path.join(System.tmp_dir!(), "hologram_consistency_#{unique_id}.json")

    args =
      [
        "node_modules/mocha/bin/mocha.js",
        "--dry-run",
        # A loaded file can leave a timer behind, which would keep node running.
        "--exit",
        "--require",
        "jsdom-global/register",
        "--require",
        "../test/javascript/support/root_hooks.mjs",
        "--reporter",
        "../test/javascript/support/consistency_reporter.cjs"
      ] ++ Enum.map(paths, &Path.expand(&1, root_dir))

    try do
      {output, status} =
        System.cmd(node_path, args,
          cd: "assets",
          env: [{"HOLOGRAM_CONSISTENCY_REPORT", report_path}],
          stderr_to_stdout: true
        )

      if status != 0 or not File.exists?(report_path) do
        raise "mocha exited with status #{status} instead of loading the JavaScript tests:\n#{output}"
      end

      report_path
      |> File.read!()
      |> Jason.decode!(keys: :atoms!)
      |> Enum.map(&build_js_file(&1, root_dir))
    after
      File.rm(report_path)
    end
  end

  defp blank?(reason), do: !is_binary(reason) or String.trim(reason) == ""

  defp build_elixir_test(test, path) do
    describe = test.tags.describe
    prefix = if describe, do: "test #{describe} ", else: "test "

    name =
      test
      |> full_test_name()
      |> String.replace_prefix(prefix, "")

    %{describe: describe, file: path, line: test.tags.line, name: name, tags: test.tags}
  end

  defp build_js_file(report, root_dir) do
    marks =
      Enum.map(report.marks, fn
        %{statement: [first, last]} = mark -> %{mark | statement: first..last}
        mark -> mark
      end)

    %{report | marks: marks, path: Path.relative_to(report.path, Path.expand(root_dir))}
  end

  # Returns the error instead of raising, since this runs in a task, whose crash the caller can't rescue.
  defp compile_elixir_file(path, root_dir) do
    absolute_path = Path.expand(path, root_dir)

    {result, diagnostics} =
      Code.with_diagnostics(fn ->
        try do
          modules =
            absolute_path
            |> File.read!()
            |> Code.string_to_quoted!(file: absolute_path)
            |> strip_elixir_file()
            |> Code.compile_quoted(absolute_path)

          {:ok, Enum.map(modules, &elem(&1, 0))}
        catch
          kind, reason -> {:error, Exception.format_banner(kind, reason, __STACKTRACE__)}
        end
      end)

    case result do
      {:ok, modules} ->
        tests = Enum.flat_map(modules, &module_tests(&1, path))
        Enum.each(modules, &purge/1)
        {:ok, tests}

      {:error, message} ->
        errors = for %{message: error, severity: :error} <- diagnostics, do: error
        {:error, Enum.join([message | errors], "\n")}
    end
  end

  defp covers?(%{statement: nil}, _test), do: false

  defp covers?(%{statement: statement}, test), do: Enum.any?(test.lines, &(&1 in statement))

  defp describe_problems(%{describes: describes, path: path, tests: tests}) do
    count_problems =
      case describes do
        [] ->
          [problem(path, 1, nil, "the file has no top-level describe")]

        [_first | rest] ->
          Enum.map(rest, &problem(path, &1, nil, "the file has more than one top-level describe"))
      end

    outside_problems =
      for %{lines: [line | _rest], titles: [title]} <- tests do
        problem(path, line, title, "the test is outside the top-level describe")
      end

    count_problems ++ outside_problems
  end

  # ExUnit refuses most of them itself, but not a describe "a, b" with a test "c" next to a describe "a"
  # with a test "b, c".
  defp duplicate_problems(tests) do
    tests
    |> Enum.sort_by(& &1.line)
    |> Enum.group_by(&{&1.file, &1.name})
    |> Enum.flat_map(fn {{file, name}, [first | rest]} ->
      message = "the name is already used on line #{first.line}"
      Enum.map(rest, &problem(file, &1.line, name, message))
    end)
  end

  defp elixir_mark_problems(%{mark: {:ok, reason}} = test) do
    if blank?(reason) do
      [problem(test.file, test.line, test.name, "the server_only tag has no reason")]
    else
      []
    end
  end

  defp elixir_mark_problems(_test), do: []

  defp file_name_problem(path) do
    problem(
      path,
      1,
      nil,
      "the file's name doesn't end in _test.mjs, so its tests don't run, and a file without tests goes to test/javascript/support"
    )
  end

  # ExUnit cuts long names. The description is the whole one, but there's none before Elixir 1.20, which
  # refuses long names instead.
  defp full_test_name(test), do: Map.get(test, :description) || to_string(test.name)

  defp js_mark_problems(%{marks: marks, path: path, tests: tests}) do
    Enum.flat_map(marks, fn mark ->
      reason_problems =
        if blank?(mark.reason) do
          [problem(path, mark.line, nil, "the Client-only mark has no reason")]
        else
          []
        end

      reason_problems ++ js_mark_statement_problems(mark, path, tests)
    end)
  end

  defp js_mark_statement_problems(%{statement: nil} = mark, path, _tests) do
    [problem(path, mark.line, nil, "the Client-only mark isn't directly above a statement")]
  end

  defp js_mark_statement_problems(mark, path, tests) do
    if Enum.any?(tests, &covers?(mark, &1)) do
      []
    else
      [problem(path, mark.line, nil, "the Client-only mark covers no test")]
    end
  end

  # A test outside the top-level describe.
  defp js_name([title]), do: title

  defp js_name([_top_level_title | titles]), do: Enum.join(titles, ", ")

  defp list_files(glob, root_dir) do
    root_dir
    |> Path.join(glob)
    |> Path.wildcard()
    |> Enum.map(&Path.relative_to(&1, root_dir))
  end

  # Whether the pair is of an Erlang or Elixir module, not of the client's internals.
  defp module_pair?("erlang/" <> _rest), do: true

  defp module_pair?("elixir/" <> _rest), do: true

  defp module_pair?(_pair), do: false

  defp module_tests(module, path) do
    if function_exported?(module, :__ex_unit__, 0) do
      Enum.map(module.__ex_unit__().tests, &build_elixir_test(&1, path))
    else
      []
    end
  end

  defp normalize_elixir_test(test) do
    name = if test.describe, do: test.describe <> ", " <> test.name, else: test.name

    %{
      file: test.file,
      line: test.line,
      mark: Map.fetch(test.tags, :server_only),
      name: name,
      pair: pair(test.file)
    }
  end

  defp normalize_js_tests(%{marks: marks, path: path, tests: tests}) do
    pair = pair(path)

    Enum.map(tests, fn test ->
      mark = Enum.find(marks, &covers?(&1, test))

      %{
        file: path,
        line: hd(test.lines),
        mark: if(mark, do: {:ok, mark.reason}, else: :error),
        name: js_name(test.titles),
        pair: pair
      }
    end)
  end

  defp parse_problem(%{parse_error: error, path: path}) do
    problem(path, error.line, nil, "the file doesn't parse: #{error.message}")
  end

  defp problem(file, line, name, message) do
    %{file: file, line: line, message: message, name: name}
  end

  defp purge(module) do
    :code.purge(module)
    :code.delete(module)
  end

  # Reads both sides at the same time, since each takes a few seconds on all the files.
  defp read_files(elixir_paths, js_paths, root_dir) do
    results =
      [
        fn -> read_elixir_tests(elixir_paths, root_dir) end,
        fn -> read_js_files(js_paths, root_dir) end
      ]
      |> Enum.map(&Task.async(fn -> rescue_read_error(&1) end))
      |> Task.await_many(:infinity)

    case results do
      [{:ok, elixir_tests}, {:ok, js_files}] -> {:ok, {elixir_tests, js_files}}
      _failed -> {:error, Enum.join(for({:error, message} <- results, do: message), "\n\n")}
    end
  end

  defp refused_file_problem(%{path: path}) do
    problem(
      path,
      1,
      nil,
      "the tests of Erlang and Elixir modules go to test/javascript/erlang and test/javascript/elixir"
    )
  end

  # The caller of a task can't rescue what the task raises.
  defp rescue_read_error(read_fun) do
    {:ok, read_fun.()}
  rescue
    error in RuntimeError -> {:error, error.message}
  end

  defp sort_problems(problems), do: Enum.sort_by(problems, &{&1.file, &1.line})

  # Leaves only what declares the tests.
  defp strip_elixir_file(ast) do
    Macro.prewalk(ast, fn
      {:test, meta, [_name, _body] = args} -> {:test, meta, strip_test_body(args)}
      {:test, meta, [_name, _context, _body] = args} -> {:test, meta, strip_test_body(args)}
      {name, _meta, [_arg]} when name in [:setup, :setup_all] -> :ok
      {name, _meta, [_context, _body]} when name in [:setup, :setup_all] -> :ok
      {:use, meta, [module | opts]} -> {:use, meta, [module | unregister_case(module, opts)]}
      node -> node
    end)
  end

  defp strip_test_body(args), do: List.replace_at(args, -1, do: :ok)

  defp twin_problems(tests, other_tests, other_path_fun) do
    other_keys = MapSet.new(other_tests, &{&1.pair, &1.name})

    Enum.flat_map(tests, fn test ->
      other_path = other_path_fun.(test.pair)

      case {test.mark, MapSet.member?(other_keys, {test.pair, test.name})} do
        {:error, false} ->
          message = "the test has no twin in #{other_path} and no mark"
          [problem(test.file, test.line, test.name, message)]

        {{:ok, _reason}, true} ->
          message = "the test is marked, but has a twin in #{other_path}"
          [problem(test.file, test.line, test.name, message)]

        _paired_or_marked ->
          []
      end
    end)
  end

  # A registered module would join the running suite, or raise when the suite already started.
  defp unregister_case({:__aliases__, _meta, aliases}, opts) do
    last_alias =
      aliases
      |> List.last()
      |> Atom.to_string()

    if String.ends_with?(last_alias, "Case") do
      case_opts = List.first(opts, [])
      [Keyword.put(case_opts, :register, false)]
    else
      opts
    end
  end

  defp unregister_case(_module, opts), do: opts
end
