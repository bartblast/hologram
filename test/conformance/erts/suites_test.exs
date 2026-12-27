defmodule Hologram.Conformance.ERTS.SuitesTest do
  use Hologram.Test.BasicCase, async: false

  alias Hologram.Test.StdlibSources

  @moduletag :stdlib
  # Covers the download of the OTP sources.
  @moduletag timeout: 600_000

  # The suites that can't tell anything about the client, by the reason.
  @left_out [
    {"checks the BEAM before and after a run of all the suites", ["a_SUITE", "z_SUITE"]},
    {"checks the BEAM's native code and its startup flags", ["jit_SUITE", "smoke_test_SUITE"]},
    {"debugs the BEAM's loaded code, with breakpoints and registers", ["erl_debugger_SUITE"]},
    {"measures the BEAM's speed, and checks no results", ["estone_SUITE"]},
    {"tests connections between nodes", ["distribution_SUITE"]},
    {"tests how the BEAM opens and reads the operating system's files", ["efile_SUITE"]},
    {"tests NIFs, or C code that only a NIF reaches",
     ["dirty_nif_SUITE", "mtx_SUITE", "nif_SUITE"]},
    {"tests ports and linked-in drivers",
     [
       "async_ports_SUITE",
       "busy_port_SUITE",
       "ddll_SUITE",
       "driver_SUITE",
       "erl_drv_thread_SUITE",
       "port_SUITE",
       "port_bif_SUITE",
       "send_term_SUITE"
     ]},
    {"tests the BEAM's crash dumps", ["dump_SUITE"]},
    {"tests the BEAM's heap fragments in calls to a process's own error handler",
     ["nofrag_SUITE"]},
    {"tests the BEAM's lock counting", ["lcnt_SUITE"]},
    {"tests the BEAM's LTTng events", ["lttng_SUITE"]},
    {"tests the BEAM's memory allocators", ["alloc_SUITE"]},
    {"tests the BEAM's schedulers", ["dirty_bif_SUITE", "scheduler_SUITE"]},
    {"tests the operating system's signals", ["os_signal_SUITE"]}
  ]

  # The suites that later issues add, by the issue.
  @to_add [
    {"#2318, code loading",
     ["code_SUITE", "code_parallel_load_SUITE", "hello_SUITE", "multi_load_SUITE"]},
    {"#2329, tracing",
     [
       "call_trace_SUITE",
       "port_trace_SUITE",
       "save_calls_SUITE",
       "sensitive_SUITE",
       "system_profile_SUITE",
       "trace_SUITE",
       "trace_bif_SUITE",
       "trace_call_count_SUITE",
       "trace_call_memory_SUITE",
       "trace_call_time_SUITE",
       "trace_local_SUITE",
       "trace_meta_SUITE",
       "trace_nif_SUITE",
       "trace_port_SUITE",
       "trace_session_SUITE",
       "tracer_SUITE"
     ]},
    {"#2819, time and timers", ["after_SUITE", "time_SUITE", "timer_bif_SUITE"]},
    {"#2820, processes and messages",
     [
       "erl_link_SUITE",
       "gc_SUITE",
       "hibernate_SUITE",
       "message_queue_data_SUITE",
       "monitor_SUITE",
       "node_container_SUITE",
       "prim_eval_SUITE",
       "process_SUITE",
       "process_max_heap_size_SUITE",
       "receive_SUITE",
       "register_SUITE",
       "signal_SUITE",
       "statistics_SUITE",
       "system_info_SUITE"
     ]},
    {"#2842, property tests", ["hash_property_test_SUITE"]},
    {"#2985, packets", ["decode_packet_SUITE"]},
    {"#2986, checksums, persistent terms, match specs and unique integers",
     [
       "crypto_SUITE",
       "match_spec_SUITE",
       "persistent_term_SUITE",
       "unique_SUITE"
     ]},
    {"#2990, counters", ["counters_SUITE"]}
  ]

  test "every emulator suite has a test file or is on one of the lists" do
    suites =
      :otp
      |> StdlibSources.fetch!()
      |> Path.join("erts/emulator/test/*_SUITE.erl")
      |> Path.wildcard()
      |> Enum.map(&Path.basename(&1, ".erl"))

    refute suites == []

    listed = names(@left_out) ++ names(@to_add)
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

  # The test of op_SUITE is in op_suite_test.exs.
  defp test_file?(suite) do
    __DIR__
    |> Path.join(String.downcase(suite) <> "_test.exs")
    |> File.exists?()
  end
end
