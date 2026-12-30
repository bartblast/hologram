defmodule Hologram.Conformance.ERTS.ExceptionSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "exception_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "exception_SUITE"}, tmp_dir,
      failing: [
        {"compiles code at runtime, and the client doesn't have the compiler",
         [:no_line_numbers]},
        {"expects the suite's file name without its folder in a stack trace, and past that " <>
           "asks for its current location with process_info/2, which the client can't do yet " <>
           "(#2312)", [:line_numbers]},
        {"expects as many entries in a stack trace as the depth it sets, up to 8, but a case has " <>
           "fewer callers on the page", [:backtrace_depth]},
        {"asks for the BEAM's memory allocators, which the client doesn't have, and past that " <>
           "starts another node, which the client can't do", [:error_info]}
      ],
      own_process: true
    )
  end
end
