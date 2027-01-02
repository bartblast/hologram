defmodule Hologram.Conformance.Elixir.Kernel.LexicalTrackerTest do
  use Hologram.Test.StdlibCase, async: false

  @failing [
    {"evaluate code that defines a module, which the client can't do yet (#3287)",
     [
       :"test references @compile adds a runtime dependency",
       :"test references Macro.struct_info! adds an export dependency",
       :"test references aliases in patterns and guards inside functions do not add runtime dependency",
       :"test references aliases in patterns and guards outside functions do add compile dependency",
       :"test references attributes adds dependency based on expansion",
       :"test references compile_env! does not add a compile dependency",
       :"test references dbg adds a compile dependency",
       :"test references defdelegate with literal adds runtime dependency",
       :"test references defmacro adds a compile-time dependency for local calls",
       :"test references defmodule does not add a compile dependency",
       :"test references imported functions from quote adds dependencies",
       :"test references imported macro from quote adds dependencies",
       :"test references imports adds an export dependency",
       :"test references module callbacks add a compile dependency",
       :"test references typespecs do not tag aliases nor types",
       :"test references typespecs track structs as exports"
     ]}
  ]

  @failing_before_1_20 [
    {"evaluate code that defines a module, which the client can't do yet (#3287)",
     [
       :"test references defimpl does not add dependencies on for only on impl",
       :"test references structs are exports or compile time"
     ]}
  ]

  @failing_from_1_20 [
    {"evaluate code that defines a module, which the client can't do yet (#3287)",
     [
       :"test references defimpl does not add dependencies on for, only on impl",
       :"test references defprotocol does not add dependencies on implementations",
       :"test references structs are runtime/exports/compile time"
     ]}
  ]

  test "kernel/lexical_tracker_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/lexical_tracker_test"}, tmp_dir,
      failing:
        @failing ++
          before_elixir("1.20.0", @failing_before_1_20) ++
          from_elixir("1.20.0", @failing_from_1_20)
    )
  end
end
