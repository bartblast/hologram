defmodule Hologram.Conformance.Elixir.SuitesTest do
  use Hologram.Test.BasicCase, async: false

  alias Hologram.Test.StdlibSources

  @moduletag :stdlib
  # Covers the download of the Elixir sources.
  @moduletag timeout: 600_000

  # The test files that can't tell anything about the client, by the reason.
  @left_out [
    {"has no tests, since Elixir's changelog has no examples", ["changelog_test"]},
    {"runs Dialyzer on BEAM files on the disk, which the client doesn't have",
     ["kernel/dialyzer_test"]}
  ]

  # The test files that later issues add or leave out, by the issue.
  @to_add [
    {"#3287, define modules, which the client can't do yet",
     [
       "kernel/deprecated_test",
       "kernel/docs_test",
       "kernel/impl_test",
       "module/types/infer_test"
     ]},
    {"#3287, compiles code, which the client can't do yet, and past that needs the registry that " <>
       "its setup_all starts, which the test page ends before the tests",
     ["kernel/tracers_test"]},
    {"#3340, files and the system",
     [
       "application_test",
       "config/provider_test",
       "config/reader_test",
       "config_test",
       "file/stream_test",
       "file_test",
       "io/ansi/docs_test",
       "io_test",
       "string_io_test",
       "system_test"
     ]},
    {"#3340, write temporary files, which the test page can't do yet, and past that compile " <>
       "code, which the client can't do yet (#3287)",
     ["kernel/parallel_compiler_test", "module/types/integration_test"]}
  ]

  test "every Elixir test file has a test file here or is on one of the lists" do
    elixir_test_dir =
      :elixir
      |> StdlibSources.fetch!()
      |> Path.join("lib/elixir/test/elixir")

    suites =
      elixir_test_dir
      |> Path.join("**/*_test.exs")
      |> Path.wildcard()
      |> Enum.map(fn path ->
        path
        |> Path.relative_to(elixir_test_dir)
        |> Path.rootname()
      end)

    refute suites == []

    listed = names(@left_out) ++ names(@to_add)
    tested = Enum.filter(suites, &test_file?/1)
    accounted_for = listed ++ tested

    problems = [
      in_no_list_and_not_tested: suites -- accounted_for,
      listed_but_not_in_elixir: Enum.uniq(listed) -- suites,
      listed_twice_or_also_tested: Enum.uniq(accounted_for -- Enum.uniq(accounted_for))
    ]

    assert Enum.reject(problems, fn {_problem, names} -> names == [] end) == []
  end

  defp names(groups), do: Enum.flat_map(groups, fn {_group, names} -> names end)

  # The test of kernel/raise_test is in kernel/raise_test.exs.
  defp test_file?(suite) do
    __DIR__
    |> Path.join(suite <> ".exs")
    |> File.exists?()
  end
end
