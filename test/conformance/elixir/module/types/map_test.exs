defmodule Hologram.Conformance.Elixir.Module.Types.MapTest do
  use Hologram.Test.StdlibCase, async: false

  # Elixir 1.19 has no tests of its own for the types of maps.
  if Version.compare(System.version(), "1.20.0") != :lt do
    test "module/types/map_test.exs", %{tmp_dir: tmp_dir} do
      assert_suite_passes({:elixir, "module/types/map_test"}, tmp_dir,
        # - Module.Types.Apply: the type checker calls its format_diagnostic/1 on a module held in a
        #   variable, and a page doesn't bundle those on its own yet (#1305).
        # - The rest: the type checker reads the list of functions of the modules that the checked
        #   code calls or takes structs from, and the message about a bad call looks up whether the
        #   called module is a protocol.
        called: [Kernel, Map, Module.Types.Apply, URI, :maps, :zlib],
        failing: [
          {"expect the types that Elixir inferred for functions of Map, which it reads from the " <>
             "module's BEAM file, and whether the client gets them is still open (#3287)",
           [:"test inferred Map.equal?/2", :"test inferred Map.new/0"]}
        ]
      )
    end
  end
end
