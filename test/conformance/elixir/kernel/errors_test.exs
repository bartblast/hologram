defmodule Hologram.Conformance.Elixir.Kernel.ErrorsTest do
  use Hologram.Test.StdlibCase, async: false

  @failing [
    {"define a module, which the client can't do yet (#3287)",
     [
       :"test @on_load attribute format",
       :"test duplicated @on_load attribute",
       :"test invalid attribute",
       :"test invalid struct field value",
       :"test struct errors bad errors",
       :"test struct errors enforce @enforce_keys",
       :"test struct errors good struct",
       :"test struct errors invalid struct",
       :"test struct errors missing struct key"
     ]},
    {"evaluate code that defines a module, which the client can't do yet (#3287)",
     [
       :"test @on_load attribute with undefined function",
       :"test def defmacro clause change",
       :"test def defp clause change from another file",
       :"test def fails when rescue, else or catch don't have clauses",
       :"test ensure valid import :except option",
       :"test ensure valid import :only option",
       :"test function definition with alias",
       :"test function import conflict",
       :"test function local conflict",
       :"test function without definition",
       :"test guard without definition",
       :"test in definition module",
       :"test internal function overridden",
       :"test invalid @compile inline",
       :"test invalid @dialyzer options",
       :"test invalid @nifs attribute",
       :"test invalid __CALLER__",
       :"test invalid __STACKTRACE__",
       :"test invalid definition",
       :"test invalid macro",
       :"test invalid unquote splicing in one-liners",
       :"test macro captured before its definition",
       :"test macro invoked before its definition",
       :"test macro local conflict",
       :"test macro with undefined local",
       :"test macros compiled callback",
       :"test macros error stacktrace",
       :"test macros function clause stacktrace",
       :"test macros interpreted function clause stacktrace",
       :"test module imported from the context it was defined in",
       :"test module imported from the same module",
       :"test private macro",
       :"test struct access on body",
       :"test struct errors bad struct on module conflict",
       :"test struct fields on defstruct",
       :"test typespec attributes set via Module.put_attribute/4",
       :"test undefined function",
       :"test undefined function within unused function",
       :"test undefined variables",
       :"test wrong kind for @on_load attribute",
       :"test | outside of cons"
     ]}
  ]

  @failing_before_1_20 [
    {"evaluate code that defines a module, which the client can't do yet (#3287)",
     [
       :"test function head with guard",
       :"test invalid args for function head",
       :"test recursive variables on definition"
     ]}
  ]

  @failing_from_1_20 [
    {"evaluate code that defines a module, which the client can't do yet (#3287)",
     [
       :"test cascading from undefined variables",
       :"test cyclic variables on definition",
       :"test invalid function head",
       :"test invalid unquote when quote/1 is in a pattern"
     ]}
  ]

  test "kernel/errors_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/errors_test"}, tmp_dir,
      failing:
        @failing ++
          before_elixir("1.20.0", @failing_before_1_20) ++
          from_elixir("1.20.0", @failing_from_1_20)
    )
  end
end
