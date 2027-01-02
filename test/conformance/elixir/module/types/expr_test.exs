defmodule Hologram.Conformance.Elixir.Module.Types.ExprTest do
  use Hologram.Test.StdlibCase, async: false

  test "module/types/expr_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "module/types/expr_test"}, tmp_dir,
      # - Module.Types.Apply, Module.Types.Expr, Module.Types.Of, Module.Types.Pattern: the type
      #   checker calls the format_diagnostic/1 of these on a module held in a variable, and a page
      #   doesn't bundle those on its own yet (#1305).
      # - The rest: the type checker reads the list of functions of the modules that the checked
      #   code calls or takes structs from, and the message about a bad call looks up whether the
      #   called module is a protocol.
      called: [
        ArgumentError,
        Collectable,
        Date,
        Enum,
        Enumerable,
        ExUnit.Assertions,
        Float,
        Function,
        GenServer,
        IO,
        Integer,
        Kernel,
        List,
        Module.Types.Apply,
        Module.Types.Expr,
        Module.Types.ExprTest,
        Module.Types.Of,
        Module.Types.Pattern,
        Point,
        Process,
        RuntimeError,
        String,
        System,
        URI,
        :crypto,
        :rand,
        :string
      ],
      failing:
        before_elixir("1.20.0", [
          {"expects the type that Elixir inferred for Date.new!/3, which it reads from the " <>
             "module's BEAM file, and whether the client gets those types is still open (#3287)",
           [:"test maps/structs updating structs"]},
          {"expects the BEAM's order of a small map's atom keys, which Elixir doesn't " <>
             "promise, and the client orders them differently on purpose",
           [:"test remotes requires all combinations to be compatible (except refinements)"]}
        ]) ++
          from_elixir("1.20.0", [
            {"expect the types that Elixir inferred for functions of other modules, like " <>
               "System.get_env/1, which it reads from their BEAM files, and whether the client " <>
               "gets those types is still open (#3287)",
             [
               :"test case consider external variables as not precise",
               :"test case warns on redundant clauses",
               :"test conditionals refines expression type",
               :"test conditionals refines nested expression type",
               :"test conditionals || reports violations",
               :"test structs updating structs",
               :"test try catch: computes difference across clauses",
               :"test with computes non-matched types",
               :"test with warns on non-matching clauses in else",
               :"test with warns on non-matching generators"
             ]},
            {"expects the BEAM's order of a small map's atom keys, which Elixir doesn't " <>
               "promise, and the client orders them differently on purpose",
             [:"test remotes computes union of all combinations"]}
          ])
    )
  end
end
