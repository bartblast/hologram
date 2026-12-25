defmodule Hologram.Test.StdlibCase do
  @moduledoc false

  # The case template of the tests that run a test suite of OTP or Elixir on the client runtime.

  use ExUnit.CaseTemplate

  alias Hologram.Test.StdlibPage
  alias Hologram.Test.StdlibRunner
  alias Hologram.Test.StdlibSources
  alias Hologram.Test.StdlibSuite

  # Names of cases, grouped by the reason they're listed for. A name covers the case in all the
  # groups it's in.
  @type case_list :: [{String.t(), [atom]}]

  # Where a suite comes from: Elixir's own tests, the tests of OTP's emulator (ERTS) or the ones of
  # its stdlib.
  @type suite_kind :: :elixir | :erts | :otp

  using do
    quote do
      import Hologram.Test.StdlibCase, only: [assert_suite_passes: 3, before_otp: 2, from_otp: 2]

      @moduletag :stdlib
      # Covers the download, Chrome's slow first start on a fresh machine and the cases.
      @moduletag timeout: 600_000
      @moduletag :tmp_dir
    end
  end

  @doc """
  Runs the suite, like `{:otp, "proplists_SUITE"}`, `{:erts, "tuple_SUITE"}` or
  `{:elixir, "tuple_test"}`, in headless Chrome and flunks with every problem `problems/3` finds.
  Prints how many cases passed, failed, were skipped and weren't run, the reason of each skipped
  one, how many callbacks of the suite and its groups failed, and which end callbacks were never
  called because of a new browser.

  ## Options

    * `:called` - the modules the suite calls by a name known only at run time, whose exported
      functions all go on the page (default: none)
    * `:case_timeout` - how long a case, or a callback of the suite or of a group, may run, in ms
      (default: the one of `StdlibRunner.run/4`, whose limits apply)
    * `:failing` - the cases that fail on the client. They run all the same, so that the list
      shrinks once they pass. One that times out belongs in `:not_run` instead (default: none)
    * `:not_run` - the cases that never start, for the ones that run too long, and the ones of a
      group whose init callback can't run on the client (default: none)
  """
  @spec assert_suite_passes({suite_kind, String.t()}, Path.t(), keyword) :: :ok
  def assert_suite_passes({kind, name}, tmp_dir, opts) do
    opts = Keyword.validate!(opts, [:case_timeout, called: [], failing: [], not_run: []])

    compiled = compile!(kind, name, Path.join(tmp_dir, "beams"))
    suite = %{compiled | called: opts[:called]}
    on_exit(fn -> StdlibSuite.unload(suite) end)

    static_dir = Path.join(tmp_dir, "static")
    page = StdlibPage.build!(suite, static_dir)

    runner_opts = [not_run: names(opts[:not_run])] ++ Keyword.take(opts, [:case_timeout])
    results = StdlibRunner.run(suite, page, static_dir, runner_opts)

    # credo:disable-for-next-line Credo.Check.Refactor.IoPuts
    IO.puts("\n#{name}: #{summary(suite.cases, results)}")

    case problems(suite.cases, results, opts) do
      [] -> :ok
      problems -> flunk("#{name}:\n\n#{Enum.join(problems, "\n\n")}")
    end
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
  Returns the case list when the running OTP is the given release or a later one, and an empty list
  otherwise, for the cases an earlier release doesn't have, or that behave differently on it. The
  release is a major one, like `29`, or a full version, like `"28.5.0.9"`, for a change that came in
  a patch release.
  """
  @spec from_otp(pos_integer | String.t(), case_list) :: case_list
  def from_otp(release, case_list) when is_integer(release) do
    if String.to_integer(System.otp_release()) >= release, do: case_list, else: []
  end

  def from_otp(version, case_list) do
    running_version = StdlibSources.version(:otp)
    if version_parts(running_version) >= version_parts(version), do: case_list, else: []
  end

  @doc """
  Returns a message for each case that failed without being listed, case listed as failing that timed
  out, name listed as failing that has a result but didn't fail in any of its groups, listed name no
  case has, and name listed more than once, and one for a suite without cases. A failed callback of
  the suite or of a group always gets a message, since the lists hold only cases. Takes the suite's
  cases, the results of the run, and the lists as in `assert_suite_passes/3`.
  """
  @spec problems([StdlibSuite.suite_case()], [StdlibRunner.result()],
          failing: case_list,
          not_run: case_list
        ) ::
          [String.t()]
  def problems(cases, results, opts) do
    failing = names(opts[:failing])
    listed = failing ++ names(opts[:not_run])
    unique = Enum.uniq(listed)
    case_names = Enum.map(cases, & &1.name)

    failed =
      for %{status: {:failed, failure}} = result <- results,
          result.callback? or result.name not in failing,
          do: "#{label(result, cases)} failed: #{StdlibRunner.failure_text(failure)}"

    case_results = Enum.reject(results, & &1.callback?)

    # A timeout says nothing about the reason the case is listed for, and takes long.
    timed_out =
      for %{status: {:failed, {:timeout, _timeout_ms} = failure}} = result <- case_results,
          result.name in failing,
          do:
            "#{label(result, cases)} is listed as failing, but it timed out, so list it as not run: " <>
              StdlibRunner.failure_text(failure)

    result_names =
      case_results
      |> Enum.map(& &1.name)
      |> Enum.uniq()

    failed_names = for %{name: name, status: {:failed, _failure}} <- case_results, do: name

    not_failed =
      for name <- result_names,
          name in failing,
          name not in failed_names,
          do: "#{inspect(name)} is listed as failing, but it didn't fail"

    unknown = for name <- unique -- case_names, do: "#{inspect(name)} is listed, but isn't a case"

    repeated =
      for name <- Enum.uniq(listed -- unique), do: "#{inspect(name)} is listed more than once"

    no_cases = if cases == [], do: ["the suite has no cases"], else: []

    no_cases ++ failed ++ timed_out ++ not_failed ++ unknown ++ repeated
  end

  @doc """
  Returns how many cases passed, failed, were skipped and weren't run, how many callbacks of the suite
  and its groups failed when some did, a line with the reason for each skipped case, and a line for
  each end callback that was never called because of a new browser. Takes the suite's cases and the
  results of the run.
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

  defp compile!(:elixir, name, beam_dir) do
    :elixir
    |> StdlibSources.fetch!()
    |> Path.join("lib/elixir/test/elixir/#{name}.exs")
    |> StdlibSuite.compile_elixir!(beam_dir)
  end

  defp compile!(:erts, name, beam_dir) do
    :otp
    |> StdlibSources.fetch!()
    |> Path.join("erts/emulator/test/#{name}.erl")
    |> StdlibSuite.compile_otp!(beam_dir)
  end

  defp compile!(:otp, name, beam_dir) do
    :otp
    |> StdlibSources.fetch!()
    |> Path.join("lib/stdlib/test/#{name}.erl")
    |> StdlibSuite.compile_otp!(beam_dir)
  end

  # Names a case's groups only when they tell apart its places, for a case that is in several.
  defp label(%{name: name, groups: groups} = result, cases) do
    if result.callback? or Enum.count(cases, &(&1.name == name)) > 1,
      do: StdlibRunner.label(name, groups),
      else: StdlibRunner.label(name, [])
  end

  defp names(case_list), do: Enum.flat_map(case_list, fn {_reason, names} -> names end)

  # Lists compare part by part, so "28.5.0.11" comes after "28.5.0.9", and "29.0" after both.
  defp version_parts(version) do
    version
    |> String.split(".")
    |> Enum.map(&String.to_integer/1)
  end
end
