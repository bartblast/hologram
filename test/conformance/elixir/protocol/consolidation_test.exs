defmodule Hologram.Conformance.Elixir.Protocol.ConsolidationTest do
  use Hologram.Test.StdlibCase, async: false

  test "protocol/consolidation_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "protocol/consolidation_test"}, tmp_dir,
      # "consolidated implementations with fallback to any" only checks which implementation a value
      # gets. Nothing calls these two, so the page leaves them out, and their clauses of impl_for/1 and
      # struct_impl_for/1 with them.
      called: [Protocol.ConsolidationTest.WithAny.Any, Protocol.ConsolidationTest.WithAny.Map],
      failing: [
        {"look for the folder of a library to read the files in it, which the browser doesn't have",
         [
           :"test extraction implementations with binary path",
           :"test extraction implementations with charlist path",
           :"test extraction implementations with expanded path",
           :"test extraction protocols",
           :"test extraction protocols with expanded path"
         ]},
        {"needs a port, and the client has none",
         [:"test consolidated implementations without fallback to any"]},
        {"reads the path of its source file from a module's compile info, which the client leaves " <>
           "out on purpose", [:"test consolidation keeps source"]},
        {"define a module, which the client can't do yet (#3287)",
         [
           :"test consolidation errors on missing BEAM files",
           :"test consolidation warns on new implementations",
           :"test consolidation warns on new implementations unless disabled"
         ]}
      ]
    )
  end
end
