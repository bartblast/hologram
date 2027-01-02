defmodule Hologram.Conformance.Elixir.CodeTest do
  use Hologram.Test.StdlibCase, async: false

  @failing [
    {"read a module's docs from its BEAM file, which the browser doesn't have",
     [:"doctest Code.fetch_docs/1 (18)", :"test fetch_docs/1 is case sensitive"]},
    {"compares the path of its source file with the one in a module's compile info, which the " <>
       "client leaves out on purpose", [:"test compile source"]},
    {"reads a fixture, which the test page doesn't have yet (#3340)", [:"test eval_file/1"]},
    {"read a fixture, which the test page doesn't have yet (#3340), and past that compile code, " <>
       "which the client can't do yet (#3287)",
     [
       :"test compile_file/1 compiles the given path",
       :"test compile_file/1 return value",
       :"test require_file/1",
       :"test require_file/1 return value"
     ]},
    {"add a folder to the code path, which the client doesn't have (#3340)",
     [
       :"test append_path",
       :"test append_paths",
       :"test prepend_path",
       :"test prepend_paths"
     ]},
    {"compile code, which the client can't do yet (#3287)",
     [
       :"test compile_string/1 disables tail call optimization at the root",
       :"test compile_string/1 works across lexical scopes",
       :"test purges compiler modules"
     ]},
    {"defines a module, which the client can't do yet (#3287)",
     [:"test eval_quoted/1 with %Macro.Env{} at compile time"]},
    {"evaluate or compile code that defines a module, which the client can't do yet (#3287)",
     [
       :"test compile_string/1 compiles the given string",
       :"test eval_quoted_with_env/3 with tracing and pruning",
       :"test with_diagnostics/2 captures unknown local calls",
       :"test with_diagnostics/2 includes column information on unknown remote function calls",
       :"test with_diagnostics/2 includes column information on unused aliases",
       :"test with_diagnostics/2 includes column information on unused imports"
     ]}
  ]

  @failing_from_1_20 [
    {"define a module, which the client can't do yet (#3287)",
     [
       :"test eval_string/1,2,3 prunes internal modules from macro expansion stacktraces",
       :"test evaluates module definitions",
       :"test evaluates module definitions with stacktraces"
     ]},
    {"writes a temporary file, which the test page can't do yet (#3340), and past that compiles " <>
       "code, which the client can't do yet (#3287)",
     [:"test require_file/1 releases the file when compilation fails"]}
  ]

  test "code_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "code_test"}, tmp_dir,
      # - Atom: the "ensure_loaded" and "ensure_all_loaded" doctests check that it is loaded.
      # - CodeTest: tests like "with :dbg_callback" evaluate code that calls its macros and
      #   callbacks, by a name known only at run time.
      # - Enum: "keeps bindings on optimized evals" evaluates code that imports it, which reads the
      #   list of its functions.
      # - Integer: tests like "with defguard" evaluate code that calls its macros.
      called: [Atom, CodeTest, Enum, Integer],
      failing: @failing ++ from_elixir("1.20.0", @failing_from_1_20)
    )
  end
end
