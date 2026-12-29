defmodule Hologram.Conformance.Elixir.KernelTest do
  use Hologram.Test.StdlibCase, async: false

  @failing [
    {"starts an agent, which is a process, and the client can't start one yet (#2304)",
     [:"doctest Kernel.is_pid/1 (51)"]},
    {"needs a port, and the client has none", [:"doctest Kernel.is_port/1 (54)"]},
    {"sends a message to itself, which needs pausable execution (#2304)",
     [:"doctest Kernel.send/2 (74)"]},
    {"spawn a process and receive its message, which needs pausable execution (#2304)",
     [
       :"doctest Kernel.spawn/1 (75)",
       :"doctest Kernel.spawn_link/1 (76)",
       :"doctest Kernel.spawn_monitor/1 (77)"
     ]},
    {"define a module, which starts a process, and the client can't do that yet (#2304), and " <>
       "past that load the module's code, which it can't do yet either (#2318)",
     [
       :"test @ matching attribute",
       :"test @ setting attribute with do-block",
       :"test @ setting attribute with uppercase",
       :"test defdelegate raises when :to targeting the delegating module is given without the :as option",
       :"test in/2 in module body",
       :"test in/2 inside and/2",
       :"test in/2 too large list in guards"
     ]},
    {"evaluate code, which the client can't do yet (#2330), and the code defines a module, " <>
       "which starts a process (#2304) and loads the module's code (#2318), and it can't do " <>
       "either yet",
     [
       :"test defdelegate raises with non-variable arguments",
       :"test in/2 with a compile-time non-list in tail in guards",
       :"test in/2 with a non-compile-time list cons in guards",
       :"test in/2 with a non-compile-time range in guards",
       :"test in/2 with a non-literal non-escaped compile-time range in guards"
     ]},
    {"evaluates code, which the client can't do yet (#2330)",
     [:"test access with dynamic paths"]},
    {"capture IO, which starts a process, and the client can't do that yet (#2304)",
     [
       :"test dbg/2 doesn't print any colors if :syntax_colors is []",
       :"test dbg/2 prints binding() if no arguments are given",
       :"test dbg/2 prints the given expression and returns its value",
       :"test dbg/2 prints the given expression with complex options",
       :"test tap/1"
     ]},
    {"capture IO, which starts a process, and the client can't do that yet (#2304), and past " <>
       "that evaluate code, which it can't do yet either (#2330)",
     [:"test use/2 multi-call", :"test use/2 multi-call with options"]},
    {"captures IO, which starts a process, and the client can't do that yet (#2304), and past " <>
       "that evaluates code (#2330) that defines a module (#2318), which it can't do yet either",
     [:"test use/2 multi-call with unquote"]},
    {"evaluates code that uses dbg/2, which reads a setting only the compiler needs, so the " <>
       "client leaves it out until it can evaluate code (#2330)",
     [:"test dbg/2 is not allowed in pattern matches"]},
    {"defines a module, which starts a process, and the client can't do that yet (#2304), and " <>
       "past that the module uses dbg/2, which reads a setting only the compiler needs, so the " <>
       "client leaves it out until it can evaluate code (#2330)",
     [:"test dbg/2 is not allowed in guards"]}
  ]

  # The test file of Elixir 1.20 has this test under another name.
  @failing_before_1_20 [
    {"sends messages to itself, which needs pausable execution (#2304)",
     [:"test in/2 performs all side-effects"]}
  ]

  # In the test file of Elixir 1.19 the first test doesn't send messages, and the second one has
  # another name.
  @failing_since_1_20 [
    {"send messages to themselves, which needs pausable execution (#2304)",
     [
       :"test in/2 with literals on right side",
       :"test in/2 performs all side-effects in order"
     ]}
  ]

  test "kernel_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel_test"}, tmp_dir,
      # - Calendar.ISO: "sigil_U/2" evaluates a sigil, which calls the calendar's functions on a
      #   module held in a variable, and a page doesn't bundle those on its own yet (#1305).
      # - Kernel: tests that evaluate code, like "if/2 with invalid keys", or expand it, like "in/2 is
      #   optimized", call the macros by a name known only at run time.
      # - KernelTest: "function_exported?/3" looks up a function of the test module that nothing calls.
      called: [Calendar.ISO, Kernel, KernelTest],
      failing:
        @failing ++
          before_elixir("1.20.0", @failing_before_1_20) ++
          from_elixir("1.20.0", @failing_since_1_20)
    )
  end
end
