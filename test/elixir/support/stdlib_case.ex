defmodule Hologram.Test.StdlibCase do
  @moduledoc false

  # The case template of the tests that run a test suite of OTP or Elixir on the client runtime.
  #
  # CI deals the suites out by file name across several jobs. A suite that takes too long for that
  # goes to another job with the :ci_job option, which sets the value of the :stdlib tag that
  # the jobs in ci.yml select by:
  #
  #     use Hologram.Test.StdlibCase, async: false, ci_job: :slow_1
  #
  # - :slow_1, :slow_2 - the jobs that the slow suites share
  # - :bs_utf - the job that runs bs_utf_SUITE alone
  #
  # `mix test --only stdlib` selects the suites of all the jobs.

  use ExUnit.CaseTemplate

  alias Hologram.Test.StdlibPage
  alias Hologram.Test.StdlibRunner
  alias Hologram.Test.StdlibSources
  alias Hologram.Test.StdlibSuite

  # Entries for cases, grouped by the reason they're listed for. An entry covers the case in all the
  # groups it's in.
  @type case_list :: [{String.t(), [StdlibRunner.case_entry()]}]

  # Where a suite comes from: Elixir's own tests, the tests of OTP's emulator (ERTS) or the ones of
  # its stdlib.
  @type suite_kind :: :elixir | :erts | :otp

  # Each one needs a job in ci.yml that selects it.
  @ci_jobs [:bs_utf, :slow_1, :slow_2]

  using opts do
    stdlib_tag = stdlib_tag!(opts)

    quote do
      import Hologram.Test.StdlibCase,
        only: [
          assert_suite_passes: 3,
          before_elixir: 2,
          before_otp: 2,
          from_elixir: 2,
          from_otp: 2
        ]

      @moduletag stdlib: unquote(stdlib_tag)
      # Covers the download, Chrome's slow first start on a fresh machine and the cases.
      @moduletag timeout: 600_000
      @moduletag :tmp_dir
    end
  end

  @doc """
  Runs the suite, like `{:otp, "proplists_SUITE"}`, `{:erts, "tuple_SUITE"}` or
  `{:elixir, "tuple_test"}`, in headless Chrome and flunks with every problem `problems/3` finds.
  Prints how many cases passed, failed, were skipped and weren't run, the reason of each skipped
  one, how many callbacks of the suite, its groups and its ExUnit modules failed, and which end
  callbacks were never called because of a new browser.

  The lists of cases hold their names. A name that several modules of the suite have goes there with
  its module, like `{EnumTest.Range, :"test slice/2"}`.

  ## Options

    * `:called` - the modules the suite calls by a name known only at run time, whose exported
      functions all go on the page. For a Common Test suite the ones beside the suite, in its data
      dir or in the `property_test` dir beside it get compiled too, like the helpers it calls. A
      suite of property tests needs `:proper` here, since `ct_property_test` calls it that way
      (default: none)
    * `:case_timeout` - how long a case, or a callback of the suite, of a group or of an ExUnit
      module, may run, in ms (default: the one of `StdlibRunner.run/4`, whose limits apply)
    * `:failing` - the cases that fail on the client. They run all the same, so that the list
      shrinks once they pass. One that times out belongs in `:not_run` instead (default: none)
    * `:not_run` - the cases that never start, for the ones that run too long, and the ones of a
      group whose init callback can't run on the client (default: none)
    * `:own_process` - whether each case, its `init_per_testcase` and its `end_per_testcase` run in
      a process of their own each, so that they can wait for a message. They don't share the process
      dictionary, the mailbox or `self()`, and the ETS tables `init_per_testcase` creates are gone
      when the case starts. The callbacks of the suite and its groups stay in the root process. Only
      for Common Test suites, since an ExUnit test shares its process with its setup callbacks. To
      be removed once #2996 makes it the default (default: false)
  """
  @spec assert_suite_passes({suite_kind, String.t()}, Path.t(), keyword) :: :ok
  def assert_suite_passes({kind, name}, tmp_dir, opts) do
    opts =
      Keyword.validate!(opts, [
        :case_timeout,
        called: [],
        failing: [],
        not_run: [],
        own_process: false
      ])

    if opts[:own_process] and kind == :elixir do
      raise ArgumentError,
            ":own_process is only for Common Test suites, and #{name} is an ExUnit one"
    end

    suite = compile!(kind, name, Path.join(tmp_dir, "beams"), opts[:called])
    on_exit(fn -> StdlibSuite.unload(suite) end)

    static_dir = Path.join(tmp_dir, "static")
    page = StdlibPage.build!(suite, static_dir, Keyword.take(opts, [:own_process]))

    runner_opts = [not_run: entries(opts[:not_run])] ++ Keyword.take(opts, [:case_timeout])
    results = StdlibRunner.run(suite, page, static_dir, runner_opts)

    # credo:disable-for-next-line Credo.Check.Refactor.IoPuts
    IO.puts("\n#{name}: #{summary(suite.cases, results)}")

    case problems(suite.cases, results, opts) do
      [] -> :ok
      problems -> flunk("#{name}:\n\n#{Enum.join(problems, "\n\n")}")
    end
  end

  @doc """
  Returns the case list when the running Elixir is earlier than the given version, and an empty list
  otherwise, for the cases that behave differently on an earlier version. The version is a full one,
  like `"1.20.0"`.
  """
  @spec before_elixir(String.t(), case_list) :: case_list
  def before_elixir(version, case_list) do
    if Version.compare(System.version(), version) == :lt, do: case_list, else: []
  end

  @doc """
  Returns the case list when the running OTP is earlier than the given release, and an empty list
  otherwise, for the cases that behave differently on an earlier release.
  """
  @spec before_otp(pos_integer, case_list) :: case_list
  def before_otp(release, case_list) do
    if String.to_integer(System.otp_release()) < release, do: case_list, else: []
  end

  @doc """
  Returns the case list when the running Elixir is the given version or a later one, and an empty
  list otherwise, for the cases an earlier version doesn't have, or that behave differently on it.
  The version is a full one, like `"1.20.0"`.
  """
  @spec from_elixir(String.t(), case_list) :: case_list
  def from_elixir(version, case_list) do
    if Version.compare(System.version(), version) == :lt, do: [], else: case_list
  end

  @doc """
  Returns the list when the running OTP is the given release or a later one, and an empty list
  otherwise, for the cases an earlier release doesn't have, or that behave differently on it, and for
  the `:called` modules it doesn't have. The release is a major one, like `29`, or a full version,
  like `"28.5.0.9"`, for a change that came in a patch release.
  """
  @spec from_otp(pos_integer | String.t(), [item]) :: [item] when item: var
  def from_otp(release, list) when is_integer(release) do
    if String.to_integer(System.otp_release()) >= release, do: list, else: []
  end

  def from_otp(version, list) do
    running_version = StdlibSources.version(:otp)
    if version_parts(running_version) >= version_parts(version), do: list, else: []
  end

  @doc """
  Returns the value of the `:stdlib` tag for the options given to `use Hologram.Test.StdlibCase`:
  the `:ci_job` option, or `true` without it. Raises for a job CI doesn't have, since no job would
  run the suite then, and nothing would fail.
  """
  @spec stdlib_tag!(keyword) :: atom
  def stdlib_tag!(opts) do
    case Keyword.fetch(opts, :ci_job) do
      :error ->
        true

      {:ok, ci_job} when ci_job in @ci_jobs ->
        ci_job

      {:ok, ci_job} ->
        raise ArgumentError,
              "unknown :ci_job #{Macro.to_string(ci_job)}, expected one of: #{inspect(@ci_jobs)}"
    end
  end

  @doc """
  Returns a message for each case that failed without being listed, case listed as failing that timed
  out, case listed as failing that has a result but didn't fail in any of its groups, name listed
  without its module that several modules have, listed entry that isn't a case, and case listed more
  than once, and one for a suite without cases. A failed callback of the suite, of a group or
  of an ExUnit module always gets a message, since the lists hold only cases. Takes the suite's
  cases, the results of the run, and the lists as in `assert_suite_passes/3`.
  """
  @spec problems([StdlibSuite.suite_case()], [StdlibRunner.result()],
          failing: case_list,
          not_run: case_list
        ) ::
          [String.t()]
  def problems(cases, results, opts) do
    case_keys =
      cases
      |> Enum.map(&case_key/1)
      |> Enum.uniq()

    failing = covered_keys(opts[:failing], case_keys)
    listed = failing ++ covered_keys(opts[:not_run], case_keys)
    unique = Enum.uniq(listed)

    failed =
      for %{status: {:failed, failure}} = result <- results,
          result.callback? or case_key(result) not in failing,
          do: "#{label(result, cases)} failed: #{StdlibRunner.failure_text(failure)}"

    case_results = Enum.reject(results, & &1.callback?)

    # A timeout says nothing about the reason the case is listed for, and takes long.
    timed_out =
      for %{status: {:failed, {:timeout, _timeout_ms} = failure}} = result <- case_results,
          case_key(result) in failing,
          do:
            "#{label(result, cases)} is listed as failing, but it timed out, so list it as not run: " <>
              StdlibRunner.failure_text(failure)

    result_keys =
      case_results
      |> Enum.map(&case_key/1)
      |> Enum.uniq()

    failed_keys =
      for %{status: {:failed, _failure}} = result <- case_results, do: case_key(result)

    not_failed =
      for key <- result_keys,
          key in failing,
          key not in failed_keys,
          do: "#{key_label(key, case_keys)} is listed as failing, but it didn't fail"

    unknown =
      for key <- unique -- case_keys,
          do: "#{key_label(key, case_keys)} is listed, but isn't a case"

    repeated =
      for key <- Enum.uniq(listed -- unique),
          do: "#{key_label(key, case_keys)} is listed more than once"

    ambiguous = ambiguous_names(entries(opts[:failing]) ++ entries(opts[:not_run]), case_keys)
    no_cases = if cases == [], do: ["the suite has no cases"], else: []

    no_cases ++ failed ++ timed_out ++ not_failed ++ ambiguous ++ unknown ++ repeated
  end

  @doc """
  Returns how many cases passed, failed, were skipped and weren't run, how many callbacks of the suite,
  its groups and its ExUnit modules failed when some did, a line with the reason for each skipped
  case, and a line for each end callback that was never called because of a new browser. Takes the
  suite's cases and the results of the run.
  """
  @spec summary([StdlibSuite.suite_case()], [StdlibRunner.result()]) :: String.t()
  def summary(cases, results) do
    {callback_results, case_results} = Enum.split_with(results, & &1.callback?)

    passed = Enum.count(case_results, &(&1.status == :passed))
    failed = Enum.count(case_results, &match?({:failed, _failure}, &1.status))

    skipped =
      for %{status: {:skipped, reason}} = result <- case_results,
          do: {label(result, cases), reason}

    case_places = Enum.map(cases, &{&1.module, &1.name, StdlibRunner.group_names(&1)})
    result_places = Enum.map(case_results, &{&1.module, &1.name, &1.groups})
    not_run = length(case_places -- result_places)

    counts =
      "#{passed} passed, #{failed} failed, #{length(skipped)} skipped, #{not_run} not run"

    {not_called, failed_callbacks} =
      Enum.split_with(callback_results, &(&1.status == :not_called))

    callback_count =
      if failed_callbacks == [], do: "", else: ", #{length(failed_callbacks)} callbacks failed"

    skipped_lines =
      for {label, reason} <- skipped, do: "\n  skipped #{label}: #{inspect(reason)}"

    not_called_lines =
      for result <- not_called,
          do: "\n  never called because of a new browser: #{label(result, cases)}"

    "#{counts}#{callback_count}#{skipped_lines}#{not_called_lines}"
  end

  # A message for each name that several modules have, since it would also cover the cases of modules
  # nobody meant to list.
  defp ambiguous_names(entries, case_keys) do
    for name <- Enum.uniq(entries),
        [key, _other_key | _rest] <- [entry_keys(name, case_keys)],
        do:
          "#{inspect(name)} is in several modules, so list it with its module, like #{inspect(key)}"
  end

  defp compile!(:elixir, name, beam_dir, called) do
    suite =
      :elixir
      |> StdlibSources.fetch!()
      |> Path.join("lib/elixir/test/elixir/#{name}.exs")
      |> StdlibSuite.compile_elixir!(beam_dir)

    %{suite | called: called}
  end

  defp compile!(:erts, name, beam_dir, called) do
    :otp
    |> StdlibSources.fetch!()
    |> Path.join("erts/emulator/test/#{name}.erl")
    |> StdlibSuite.compile_otp!(beam_dir, called)
  end

  defp compile!(:otp, name, beam_dir, called) do
    :otp
    |> StdlibSources.fetch!()
    |> Path.join("lib/stdlib/test/#{name}.erl")
    |> StdlibSuite.compile_otp!(beam_dir, called)
  end

  # Names a case's module only when several modules have a case of that name, and its groups only when
  # they tell apart its places, for a case that is in several. A callback's module is named whenever the
  # suite has several.
  defp label(%{callback?: true, module: module, name: name, groups: groups}, cases) do
    modules = Enum.uniq_by(cases, & &1.module)
    module_part = if length(modules) > 1, do: [module], else: []

    StdlibRunner.label(name, module_part ++ groups)
  end

  defp label(%{module: module, name: name, groups: groups} = result, cases) do
    key = case_key(result)
    keys = Enum.map(cases, &case_key/1)

    module_part = if in_several_modules?(name, keys), do: [module], else: []
    groups_part = if Enum.count(keys, &(&1 == key)) > 1, do: groups, else: []

    StdlibRunner.label(name, module_part ++ groups_part)
  end

  defp case_key(%{module: module, name: name}), do: {module, name}

  # The keys of the cases the list covers, once per entry that covers them. An entry that isn't a case
  # stands for itself.
  defp covered_keys(case_list, case_keys) do
    case_list
    |> entries()
    |> Enum.flat_map(fn entry ->
      case entry_keys(entry, case_keys) do
        [] -> [entry]
        keys -> keys
      end
    end)
  end

  defp entries(case_list), do: Enum.flat_map(case_list, fn {_reason, entries} -> entries end)

  defp entry_keys(entry, case_keys),
    do: Enum.filter(case_keys, fn {_module, name} = key -> entry in [key, name] end)

  defp in_several_modules?(name, case_keys) do
    modules = for {module, ^name} <- case_keys, uniq: true, do: module
    length(modules) > 1
  end

  # An entry that isn't a case is shown as it's listed.
  defp key_label({module, name} = key, case_keys) do
    cond do
      key not in case_keys -> inspect(key)
      in_several_modules?(name, case_keys) -> StdlibRunner.label(name, [module])
      true -> StdlibRunner.label(name, [])
    end
  end

  defp key_label(name, _case_keys), do: inspect(name)

  # Lists compare part by part, so "28.5.0.11" comes after "28.5.0.9", and "29.0" after both.
  defp version_parts(version) do
    version
    |> String.split(".")
    |> Enum.map(&String.to_integer/1)
  end
end
