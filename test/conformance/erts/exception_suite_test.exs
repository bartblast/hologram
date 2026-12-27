defmodule Hologram.Conformance.ERTS.ExceptionSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "exception_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "exception_SUITE"}, tmp_dir,
      failing: [
        {"asks for its current function with process_info/2, which the client can't do yet " <>
           "(#2312)", [:stacktrace]},
        {"compiles code at runtime, and the client doesn't have the compiler",
         [:no_line_numbers]},
        {"expects the suite's file name without its folder in a stack trace, and past that " <>
           "asks for its current location with process_info/2, which the client can't do yet " <>
           "(#2312)", [:line_numbers]},
        {"sets the depth of the BEAM's stack traces with system_flag/2, which the client " <>
           "doesn't have", [:backtrace_depth, :raise]},
        {"spawns a process, which the client can't do yet (#2304)",
         [:error_info, :exception_with_heap_frag, :pending_errors]}
      ]
    )
  end
end
