defmodule Hologram.Conformance.Elixir.KernelTest do
  use Hologram.Test.StdlibCase, async: false

  @failing [
    {"needs a port, and the client has none", [:"doctest Kernel.is_port/1 (54)"]},
    {"define a module, which the client can't do yet (#3287)",
     [
       :"test @ matching attribute",
       :"test @ setting attribute with do-block",
       :"test @ setting attribute with uppercase",
       :"test dbg/2 is not allowed in guards",
       :"test defdelegate raises when :to targeting the delegating module is given without the :as option",
       :"test in/2 in module body",
       :"test in/2 inside and/2",
       :"test in/2 too large list in guards"
     ]},
    {"evaluate code that defines a module, which the client can't do yet (#3287)",
     [
       :"test defdelegate raises with non-variable arguments",
       :"test in/2 with a compile-time non-list in tail in guards",
       :"test in/2 with a non-compile-time list cons in guards",
       :"test in/2 with a non-compile-time range in guards",
       :"test in/2 with a non-literal non-escaped compile-time range in guards"
     ]},
    {"capture IO, which reads the group leader with process_info/2, and the client can't do " <>
       "that yet (#2312)",
     [
       :"test dbg/2 doesn't print any colors if :syntax_colors is []",
       :"test dbg/2 prints binding() if no arguments are given",
       :"test dbg/2 prints the given expression and returns its value",
       :"test dbg/2 prints the given expression with complex options",
       :"test tap/1",
       :"test use/2 multi-call",
       :"test use/2 multi-call with options"
     ]},
    {"captures IO, which reads the group leader with process_info/2, and the client can't do " <>
       "that yet (#2312), and past that evaluates code that defines a module (#3287), " <>
       "which it can't do yet either", [:"test use/2 multi-call with unquote"]}
  ]

  test "kernel_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel_test"}, tmp_dir,
      # - Calendar.ISO: "sigil_U/2" evaluates a sigil, which calls the calendar's functions on a
      #   module held in a variable, and a page doesn't bundle those on its own yet (#1305).
      # - Kernel: tests that expand code, like "in/2 is optimized", call the macros by a name known only
      #   at run time.
      # - KernelTest: "function_exported?/3" looks up a function of the test module that nothing calls.
      called: [Calendar.ISO, Kernel, KernelTest],
      failing: @failing
    )
  end
end
