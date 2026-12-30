defmodule Hologram.Conformance.OTP.SuitesTest do
  use Hologram.Test.BasicCase, async: false

  alias Hologram.Test.StdlibSources

  @moduletag :stdlib
  # Covers the download of the OTP sources.
  @moduletag timeout: 600_000

  # The suites that can't tell anything about the client, by the reason.
  @left_out [
    {"compiles an example parse transform and runs it on the BEAM files on the disk, and tests " <>
       "no module of stdlib", ["id_transform_SUITE"]},
    {"writes files in its only case, which the client can't do yet (#1532)", ["ets_tough_SUITE"]},
    {"makes a directory in the setup of every case, which the client can't do yet (#1532). " <>
       "fixbag and other_process_deletes use only ETS, but are lost to that setup too",
     ["fixtable_SUITE"]}
  ]

  # The suites that later issues add or leave out, by the issue.
  @to_add [
    {"#2807, ETS, digraph and QLC",
     [
       "digraph_SUITE",
       "ets_SUITE"
     ]},
    {"#2808, processes",
     [
       "dict_SUITE",
       "gen_event_SUITE",
       "gen_fsm_SUITE",
       "gen_server_SUITE",
       "gen_statem_SUITE",
       "peer_SUITE",
       "pool_SUITE",
       "proc_lib_SUITE",
       "slave_SUITE",
       "supervisor_SUITE",
       "supervisor_bridge_SUITE",
       "sys_SUITE",
       "timer_SUITE",
       "timer_simple_SUITE"
     ]},
    {"#2809, files, input and output",
     [
       "beam_lib_SUITE",
       "c_SUITE",
       "dets_SUITE",
       "edlin_context_SUITE",
       "edlin_expand_SUITE",
       "epp_SUITE",
       "erl_expand_records_SUITE",
       "erl_lint_SUITE",
       "error_logger_h_SUITE",
       "escript_SUITE",
       "file_sorter_SUITE",
       "filelib_SUITE",
       "io_SUITE",
       "io_proto_SUITE",
       "log_mf_h_SUITE",
       "shell_SUITE",
       "shell_docs_SUITE",
       "stdlib_SUITE",
       "stdlib_bench_SUITE",
       "tar_SUITE",
       "win32reg_SUITE",
       "zip_SUITE",
       "zstd_SUITE",
       "zzz_SUITE"
     ]},
    {"#2842, property tests",
     [
       "base64_property_test_SUITE",
       "binary_property_test_SUITE",
       "calendar_prop_SUITE",
       "ets_property_test_SUITE",
       "gb_sets_property_test_SUITE",
       "lists_property_test_SUITE",
       "queue_property_test_SUITE",
       "sets_property_test_SUITE",
       "uri_string_property_test_SUITE"
     ]}
  ]

  # The suites of @to_add that OTP has since release 29.
  @to_add_from_otp_29 [{"#2809, files, input and output", ["io_ansi_SUITE", "records_SUITE"]}]

  test "every stdlib suite has a test file or is on one of the lists" do
    suites =
      :otp
      |> StdlibSources.fetch!()
      |> Path.join("lib/stdlib/test/*_SUITE.erl")
      |> Path.wildcard()
      |> Enum.map(&Path.basename(&1, ".erl"))

    refute suites == []

    listed = names(@left_out) ++ names(to_add())
    tested = Enum.filter(suites, &test_file?/1)
    accounted_for = listed ++ tested

    problems = [
      in_no_list_and_not_tested: suites -- accounted_for,
      listed_but_not_in_otp: Enum.uniq(listed) -- suites,
      listed_twice_or_also_tested: Enum.uniq(accounted_for -- Enum.uniq(accounted_for))
    ]

    assert Enum.reject(problems, fn {_problem, names} -> names == [] end) == []
  end

  defp names(groups), do: Enum.flat_map(groups, fn {_group, names} -> names end)

  # The test of lists_SUITE is in lists_suite_test.exs.
  defp test_file?(suite) do
    __DIR__
    |> Path.join(String.downcase(suite) <> "_test.exs")
    |> File.exists?()
  end

  defp to_add do
    if String.to_integer(System.otp_release()) >= 29 do
      @to_add ++ @to_add_from_otp_29
    else
      @to_add
    end
  end
end
