defmodule Hologram.Conformance.Elixir.AccessTest do
  use Hologram.Test.StdlibCase, async: false

  @failing [
    {"defines a module, which starts a process, and the client can't do that yet (#2304), and " <>
       "past that loads the module's code, which it can't do yet either (#2318)",
     [:"test for struct"]}
  ]

  # The same doctest has another number on Elixir 1.19.
  @failing_before_1_20 [
    {"its message has a range with a negative step, which the client shows without the step (#2381)",
     [:"doctest Access.slice/1 (45)"]}
  ]
  @failing_since_1_20 [
    {"its message has a range with a negative step, which the client shows without the step (#2381)",
     [:"doctest Access.slice/1 (44)"]}
  ]

  test "access_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "access_test"}, tmp_dir,
      failing:
        @failing ++
          before_elixir("1.20.0", @failing_before_1_20) ++
          from_elixir("1.20.0", @failing_since_1_20)
    )
  end
end
