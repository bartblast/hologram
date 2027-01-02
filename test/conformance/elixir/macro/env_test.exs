defmodule Hologram.Conformance.Elixir.Macro.EnvTest do
  use Hologram.Test.StdlibCase, async: false

  test "macro/env_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "macro/env_test"}, tmp_dir,
      # - Integer, List: the "define_import/4" tests read the lists of their functions and macros.
      # - Macro.EnvTest: the tests with tracing set it as the tracer, whose trace/2 is called on a
      #   module held in a variable, and a page doesn't bundle those on its own yet (#1305).
      # - MacroEnvMacros: the "expand_require/6" and "expand_import/5" tests expand its macros, by a
      #   name known only at run time.
      called: [Integer, List, Macro.EnvTest, MacroEnvMacros],
      failing: [
        {"defines a module, which the client can't do yet (#3287)", [:"test context modules"]}
      ]
    )
  end
end
