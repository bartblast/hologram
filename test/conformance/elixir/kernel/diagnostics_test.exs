defmodule Hologram.Conformance.Elixir.Kernel.DiagnosticsTest do
  use Hologram.Test.StdlibCase, async: false

  @failing [
    {"expect the line of the source in the message, which Elixir reads with :file.open/2, and " <>
       "the client can't open a file that way yet (#3351)",
     [
       :"test Code.print_diagnostic handles diagnostic with span",
       :"test Code.print_diagnostic prints single marker for multiline diagnostic",
       :"test compiler warnings IO.warn file+line",
       :"test compiler warnings IO.warn file+line+column"
     ]},
    {"evaluate code that defines a module, which the client can't do yet (#3287)",
     [
       :"test compiler warnings handles unicode",
       :"test compiler warnings simple warning (line + column + file)",
       :"test compiler warnings simple warning (line + file)",
       :"test compiler warnings simple warning (no file)",
       :"test compiler warnings simple warning with tabs (line + file)",
       :"test compiler warnings trims lines if too many whitespaces",
       :"test error diagnostics line + column",
       :"test error diagnostics line only",
       :"test error diagnostics no file",
       :"test error diagnostics shows span for undefined variables",
       :"test error diagnostics shows span for unknown local function calls",
       :"test error diagnostics shows span for unused variables",
       :"test warning diagnostics line + column",
       :"test warning diagnostics line only",
       :"test warning diagnostics no file",
       :"test warning groups file + line",
       :"test warning groups file + line + column",
       :"test warning groups no file"
     ]}
  ]

  test "kernel/diagnostics_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/diagnostics_test"}, tmp_dir, failing: @failing)
  end
end
