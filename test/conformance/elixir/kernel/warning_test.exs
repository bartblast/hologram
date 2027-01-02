defmodule Hologram.Conformance.Elixir.Kernel.WarningTest do
  use Hologram.Test.StdlibCase, async: false

  @failing [
    {"compile code, which the client can't do yet (#3287)",
     [
       :"test import matches special form",
       :"test try warns if only clause is else",
       :"test unknown import",
       :"test unused import of any of the functions in :only"
     ]},
    {"define a module, which the client can't do yet (#3287)",
     [
       :"test conditional alias",
       :"test conditional import",
       :"test unused import inside dynamic module"
     ]},
    {"evaluate or compile code that defines a module, which the client can't do yet (#3287)",
     [
       :"test @compile inline no warning for unreachable function",
       :"test attribute with no use",
       :"test catch comes before rescue in def",
       :"test clause not match",
       :"test clause with defaults should be first",
       :"test clauses with default should use header",
       :"test conflicting behaviour",
       :"test conflicting behaviour (but one optional callback)",
       :"test def warns if only clause is else",
       :"test defguard overriding defmacro",
       :"test defmacro overriding defguard",
       :"test defstruct warns with duplicate keys",
       :"test deprecate &module.fun/arity captures with complex expressions as modules",
       :"test deprecated GenServer super on callbacks",
       :"test doc with no function",
       :"test duplicate behaviour",
       :"test duplicate docs across clauses",
       :"test duplicate map keys",
       :"test duplicate pattern",
       :"test duplicated docs in the same clause",
       :"test duplicated function on import options",
       :"test empty behaviours",
       :"test generated clause not match",
       :"test late function heads",
       :"test length(list) == 0 in guard",
       :"test length(list) > 0 in guard",
       :"test no effect operator",
       :"test parens with module attribute",
       :"test parse transform",
       :"test registered attribute with no use",
       :"test reserved doc metadata keys",
       :"test shadowing",
       :"test super is allowed on GenServer.child_spec/1",
       :"test typedoc with no type",
       :"test typespecs discouraged types",
       :"test typespecs invalid fun",
       :"test typespecs invalid type annotations",
       :"test typespecs nested type annotations",
       :"test typespecs typedoc on typep",
       :"test typespecs underscored types variables",
       :"test typespecs underspecified opaque types",
       :"test typespecs unused types",
       :"test undefined behaviour",
       :"test undefined function for behaviour",
       :"test undefined function for protocol",
       :"test undefined macro for behaviour",
       :"test undefined module attribute",
       :"test undefined module attribute in function",
       :"test undefined module attribute with file",
       :"test ungrouped def name",
       :"test ungrouped def name and arity",
       :"test unknown remote call",
       :"test unused alias",
       :"test unused alias when also import",
       :"test unused compiler variable",
       :"test unused cyclic functions",
       :"test unused default args",
       :"test unused function",
       :"test unused import",
       :"test unused import in defguard",
       :"test unused import of one of the functions in :only",
       :"test unused macro",
       :"test unused private guard",
       :"test unused variable",
       :"test unused variable in defguard",
       :"test unused variable in redefined function in different file",
       :"test unused variable that could be pinned",
       :"test unused with local with overridable",
       :"test used import via alias",
       :"test useless attr",
       :"test variable is being expanded to function call (on_undefined_variable: warn)",
       :"test warning with overridden file",
       :"test wrong kind for behaviour"
     ]}
  ]

  @failing_before_1_20 [
    {"evaluate or compile code that defines a module, which the client can't do yet (#3287)",
     [
       :"test late function heads do not warn for meta programming",
       :"test ungrouped defs do not warn for meta programming"
     ]}
  ]

  @failing_from_1_20 [
    {"defines a module, which the client can't do yet (#3287)", [:"test conditional require"]},
    {"evaluate or compile code that defines a module, which the client can't do yet (#3287)",
     [
       :"test late function heads do not warn of meta programming",
       :"test ungrouped defs do not warn of meta programming",
       :"test unused require"
     ]}
  ]

  test "kernel/warning_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/warning_test"}, tmp_dir,
      # - ExUnit.Assertions: ":__struct__ is ignored when using structs" evaluates code that calls
      #   its assert/1.
      # - Kernel.WarningTest, System: "warnings from macro" and "deprecate nullary remote zero-arity
      #   capture with parens" evaluate code that imports these, which reads the lists of their
      #   functions.
      # - Kernel.WarningTest.User: ":__struct__ is ignored when using structs" evaluates code with
      #   its struct.
      # - :erlang: "pipe without explicit parentheses" evaluates code that calls its
      #   binary_to_integer/1.
      called: [ExUnit.Assertions, Kernel.WarningTest, Kernel.WarningTest.User, System, :erlang],
      failing:
        @failing ++
          before_elixir("1.20.0", @failing_before_1_20) ++
          from_elixir("1.20.0", @failing_from_1_20)
    )
  end
end
