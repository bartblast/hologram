defmodule Hologram.Conformance.Elixir.Module.Types.PatternTest do
  use Hologram.Test.StdlibCase, async: false

  test "module/types/pattern_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "module/types/pattern_test"}, tmp_dir,
      # - Kernel: the message about a bad call looks up whether the called module is a protocol.
      # - Module.Types.Apply, Module.Types.Of, Module.Types.Pattern: the type checker calls the
      #   format_diagnostic/1 of these on a module held in a variable, and a page doesn't bundle those
      #   on its own yet (#1305).
      # - Point: the type checker looks up the struct's fields through the name in the checked code.
      # - Process, RuntimeError, URI: the type checker reads the list of functions of the modules that
      #   the checked code calls or takes structs from.
      called: [
        Kernel,
        Module.Types.Apply,
        Module.Types.Of,
        Module.Types.Pattern,
        Point,
        Process,
        RuntimeError,
        URI
      ]
    )
  end
end
