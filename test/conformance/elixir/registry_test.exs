defmodule Hologram.Conformance.Elixir.RegistryTest do
  use Hologram.Test.StdlibCase, async: false

  test "registry_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "registry_test"}, tmp_dir,
      failing: [
        {"await a task made in Elixir, which the client can't do yet (#3154)",
         [
           :"doctest Registry.lookup/2 (2)",
           :"doctest Registry.values/3 (8)",
           :"test does not lock when using different keys",
           :"test locks when the one holding the lock raises",
           :"test locks when the one holding the lock terminates",
           :"test locks when the one waiting for the lock terminates",
           :"test locks when using the same key"
         ]}
      ]
    )
  end
end
