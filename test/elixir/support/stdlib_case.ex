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

  using do
    quote do
      import Hologram.Test.StdlibCase, only: [assert_suite_passes: 3]

      @moduletag :stdlib
      # Covers the download, Chrome's slow first start on a fresh machine and the cases.
      @moduletag timeout: 600_000
      @moduletag :tmp_dir
    end
  end

  @doc """
  Runs the suite, like `{:otp, "proplists_SUITE"}` or `{:elixir, "tuple_test"}`, in headless Chrome
  and flunks with every problem `problems/3` finds. Prints how many cases passed, failed, were
  skipped and weren't run, and the reason of each skipped one.

  ## Options

    * `:failing` - the cases that fail on the client. They run all the same, so that the list
      shrinks once they pass (default: none)
    * `:not_run` - the cases that never start, for the ones that run too long (default: none)
  """
  @spec assert_suite_passes({StdlibSources.kind(), String.t()}, Path.t(), keyword) :: :ok
  def assert_suite_passes({kind, name}, tmp_dir, opts) do
    opts = Keyword.validate!(opts, failing: [], not_run: [])

    suite = compile!(kind, name, Path.join(tmp_dir, "beams"))
    on_exit(fn -> StdlibSuite.unload(suite) end)

    static_dir = Path.join(tmp_dir, "static")
    page = StdlibPage.build!(suite, static_dir)
    results = StdlibRunner.run(suite, page, static_dir, not_run: names(opts[:not_run]))

    print_summary(name, suite, results)

    case problems(suite.cases, results, opts) do
      [] -> :ok
      problems -> flunk("#{name}:\n\n#{Enum.join(problems, "\n\n")}")
    end
  end

  @doc """
  Returns a message for each case that failed without being listed, name listed as failing that
  has a result but didn't fail in any of its groups, listed name no case has, and name listed more
  than once, and one for a suite without cases. Takes the suite's cases, the results of the ones
  that ran, and the lists as in `assert_suite_passes/3`.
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
      for %{name: name, status: {:failed, message}} = result <- results,
          name not in failing,
          do: "#{label(result, cases)} failed: #{message}"

    result_names =
      results
      |> Enum.map(& &1.name)
      |> Enum.uniq()

    failed_names = for %{name: name, status: {:failed, _message}} <- results, do: name

    not_failed =
      for name <- result_names,
          name in failing,
          name not in failed_names,
          do: "#{inspect(name)} is listed as failing, but it didn't fail"

    unknown = for name <- unique -- case_names, do: "#{inspect(name)} is listed, but isn't a case"

    repeated =
      for name <- Enum.uniq(listed -- unique), do: "#{inspect(name)} is listed more than once"

    no_cases = if cases == [], do: ["the suite has no cases"], else: []

    no_cases ++ failed ++ not_failed ++ unknown ++ repeated
  end

  defp compile!(:elixir, name, beam_dir) do
    :elixir
    |> StdlibSources.fetch!()
    |> Path.join("lib/elixir/test/elixir/#{name}.exs")
    |> StdlibSuite.compile_elixir!(beam_dir)
  end

  defp compile!(:otp, name, beam_dir) do
    :otp
    |> StdlibSources.fetch!()
    |> Path.join("lib/stdlib/test/#{name}.erl")
    |> StdlibSuite.compile_otp!(beam_dir)
  end

  # Names the groups only when they tell apart the places of a case that is in several.
  defp label(%{name: name, groups: groups}, cases) do
    if groups != [] and Enum.count(cases, &(&1.name == name)) > 1,
      do: "#{inspect(name)} in #{Enum.map_join(groups, " > ", &inspect/1)}",
      else: inspect(name)
  end

  defp names(case_list), do: Enum.flat_map(case_list, fn {_reason, names} -> names end)

  defp print_summary(name, suite, results) do
    passed = Enum.count(results, &(&1.status == :passed))
    failed = Enum.count(results, &match?({:failed, _message}, &1.status))

    skipped =
      for %{status: {:skipped, reason}} = result <- results,
          do: {label(result, suite.cases), reason}

    case_places = Enum.map(suite.cases, &{&1.module, &1.name, StdlibRunner.group_names(&1)})
    result_places = Enum.map(results, &{&1.module, &1.name, &1.groups})
    not_run = length(case_places -- result_places)

    counts =
      "#{passed} passed, #{failed} failed, #{length(skipped)} skipped, #{not_run} not run"

    skipped_lines =
      for {label, reason} <- skipped, do: "\n  skipped #{label}: #{inspect(reason)}"

    # credo:disable-for-next-line Credo.Check.Refactor.IoPuts
    IO.puts("\n#{name}: #{counts}#{skipped_lines}")
  end
end
