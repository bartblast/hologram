defmodule Hologram.Compiler.BytecodeElixirTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.BytecodeElixir

  alias Hologram.Commons.PLT
  alias Hologram.Compiler
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.IR
  alias Hologram.Reflection
  alias Hologram.Test.Fixtures.Compiler.BytecodeElixir.Module1
  alias Hologram.Test.Fixtures.Compiler.BytecodeElixir.Module2

  @dot_call {:elixir_erl_pass, :no_parens_remote, 2}
  @lambda {Module1, :"-with_lambda/1-fun-0-", 1}

  # The graph the given module is built into from its IR, with a bytecode Elixir PLT unless the opts
  # say otherwise.
  defp build_graph(module, opts \\ [bytecode_elixir_plt: PLT.start()]) do
    opts
    |> CallGraph.start()
    |> CallGraph.build(IR.for_module(module))
  end

  defp put_calls(plt, module, calls) do
    PLT.put(plt, {:calls, module}, calls)
  end

  describe "call graph edges" do
    test "a function has an edge to the target the Elixir compiler inlined a call to" do
      call_graph = build_graph(Module1)

      assert CallGraph.has_edge?(
               call_graph,
               {Module1, :inlined, 1},
               {:erlang, :binary_to_atom, 1}
             )
    end

    test "a function has an edge to what only its compiled code calls" do
      call_graph = build_graph(Module1)

      assert CallGraph.has_edge?(call_graph, {Module1, :dot, 1}, @dot_call)
    end

    test "the edges the IR gives are kept" do
      call_graph = build_graph(Module1)

      assert CallGraph.has_edge?(call_graph, {Module1, :module_name, 0}, Module2)
    end

    test "a call in a lambda has an edge from the lambda's function" do
      call_graph = build_graph(Module1)

      assert CallGraph.has_edge?(call_graph, {Module1, :with_lambda, 1}, @lambda)
      assert CallGraph.has_edge?(call_graph, @lambda, {Module2, :fun, 1})
    end

    test "without a bytecode Elixir PLT only the IR gives edges" do
      call_graph = build_graph(Module1, [])

      refute CallGraph.has_edge?(call_graph, {Module1, :dot, 1}, @dot_call)
      refute CallGraph.has_vertex?(call_graph, @lambda)
    end

    test "a protocol gets no edges from its BEAM file" do
      plt = PLT.start()
      ir_edges = Collectable |> build_graph([]) |> CallGraph.edges()
      edges = Collectable |> build_graph(bytecode_elixir_plt: plt) |> CallGraph.edges()

      assert Enum.sort(edges) == Enum.sort(ir_edges)
      assert PLT.size(plt) == 0
    end

    test "an unsupported function gets no edges" do
      plt = put_calls(PLT.start(), Module2, %{{:fun, 1} => :unsupported})

      build_graph(Module2, bytecode_elixir_plt: plt)

      assert list_added_edges(Module2, plt) == []
    end
  end

  describe "ir_reason/2" do
    test "returns nil for a module with a BEAM file" do
      assert ir_reason(Module1, nil) == nil
    end

    test "returns :protocol for a protocol" do
      assert ir_reason(Collectable, nil) == :protocol
    end

    test "returns :no_beam for a module with no BEAM file" do
      assert ir_reason(Hologram.Test.NoSuchModule, nil) == :no_beam
    end

    test "takes what a protocol is from the module info PLT" do
      module_info_plt = PLT.put(PLT.start(), Module1, %{protocol?: true})

      assert ir_reason(Module1, module_info_plt) == :protocol
    end
  end

  describe "list_added_edges/2" do
    test "lists the edges the IR didn't give" do
      plt = PLT.start()
      build_graph(Module1, bytecode_elixir_plt: plt)

      result = list_added_edges(Module1, plt)

      assert {{Module1, :dot, 1}, @dot_call} in result
      assert {@lambda, {Module2, :fun, 1}} in result
    end

    test "leaves out the edges the IR gave too" do
      plt = PLT.start()
      build_graph(Module1, bytecode_elixir_plt: plt)

      refute {{Module1, :local, 1}, {Module1, :inlined, 1}} in list_added_edges(Module1, plt)
    end

    test "returns an empty list for a module not built into the graph" do
      assert list_added_edges(Module1, PLT.start()) == []
    end
  end

  describe "list_calls/2" do
    test "lists what each function calls, lambdas included" do
      {_module, lambda, lambda_arity} = @lambda

      result = list_calls(Module1, PLT.start())

      assert {:erlang, :binary_to_atom, 1} in result[{:inlined, 1}]
      assert {:local, {:inlined, 1}} in result[{:local, 1}]
      assert {Module2, :fun, 1} in result[{lambda, lambda_arity}]
    end

    test "leaves out the manually ported functions" do
      result = list_calls(Code, PLT.start())

      refute Map.has_key?(result, {:ensure_loaded, 1})
      assert Map.has_key?(result, {:ensure_loaded!, 1})
    end

    test "works the calls out once per PLT" do
      plt = put_calls(PLT.start(), Module1, %{{:kept, 0} => MapSet.new()})

      assert list_calls(Module1, plt) == %{{:kept, 0} => MapSet.new()}
    end

    test "keeps the calls in the PLT" do
      plt = PLT.start()
      result = list_calls(Module1, plt)

      assert PLT.get(plt, {:calls, Module1}) == {:ok, result}
    end
  end

  test "list_manually_ported_functions/1" do
    assert Enum.sort(list_manually_ported_functions(Code)) == [
             ensure_compiled: 1,
             ensure_loaded: 1
           ]
  end

  describe "page JS" do
    setup do
      [
        opts: [
          bytecode_elixir_modules: MapSet.new([Code, Module1]),
          js_dir: Path.join([Reflection.root_dir(), "assets", "js"])
        ]
      ]
    end

    defp page_js(mfas, opts) do
      ir_plt = PLT.start()
      for {module, _f, _a} <- mfas, do: PLT.put(ir_plt, module, IR.for_module(module))
      async_sets = %{copy_mfas: MapSet.new(), mfas: MapSet.new()}

      Compiler.build_page_js(mfas, ir_plt, PLT.start(), async_sets, opts)
    end

    test "holds the functions of a given module compiled from its BEAM file", %{opts: opts} do
      js = page_js([{Module1, :with_lambda, 1}, {Module2, :fun, 1}], opts)

      assert js =~ ~r/defineErlangFunction\("Elixir\.#{inspect(Module1)}", "with_lambda", 1/
      assert js =~ ~r/defineCompiledLambda\(/
      refute js =~ ~s/defineElixirFunction("#{inspect(Module1)}"/
      refute js =~ ~s/"dot"/

      assert js =~ ~s/defineElixirFunction("#{inspect(Module2)}", "fun", 1/
    end

    test "leaves out a manually ported function", %{opts: opts} do
      js = page_js([{Code, :ensure_loaded, 1}, {Code, :ensure_loaded!, 1}], opts)

      assert js =~ ~s/"Elixir.Code", "ensure_loaded!", 1/
      refute js =~ ~s/"Elixir.Code", "ensure_loaded", 1/
    end
  end

  test "report/4" do
    plt = PLT.start()
    build_graph(Module1, bytecode_elixir_plt: plt)

    mfas = [
      {Module1, :dot, 1},
      {Module1, :undefined, 5},
      {Collectable, :into, 1},
      {:lists, :map, 2}
    ]

    result = report(mfas, MapSet.new([Module1]), plt, nil)

    assert result =~ "From bytecode: 1 modules, 1 functions\nFrom IR: 1 modules, 1 functions\n"
    assert result =~ "\nCollectable (protocol): into/1\n"
    assert result =~ "\n#{inspect(Module1)}: dot/1\n"
    assert result =~ "#{inspect({Module1, :dot, 1})} -> #{inspect(@dot_call)}\n"
  end

  describe "validate_async_sets!/1" do
    test "returns :ok when no function awaits" do
      assert validate_async_sets!(%{copy_mfas: MapSet.new(), mfas: MapSet.new()}) == :ok
    end

    test "raises when a function awaits" do
      async_sets = %{copy_mfas: MapSet.new(), mfas: MapSet.new([{Module1, :local, 1}])}

      assert_raise Hologram.CompileError, ~r/Module1\.local\/1/, fn ->
        validate_async_sets!(async_sets)
      end
    end

    test "raises when a function has a waiting copy" do
      async_sets = %{copy_mfas: MapSet.new([{Module2, :fun, 1}]), mfas: MapSet.new()}

      assert_raise Hologram.CompileError, ~r/Module2\.fun\/1/, fn ->
        validate_async_sets!(async_sets)
      end
    end
  end

  describe "validate_supported!/3" do
    setup do
      calls = %{{:fun, 1} => :unsupported, {:other, 0} => MapSet.new()}
      [plt: put_calls(PLT.start(), Module2, calls)]
    end

    test "raises for a shipped function that can't be compiled, naming it", %{plt: plt} do
      assert_raise Hologram.CompileError, ~r/compile yet: .*Module2\.fun\/1$/, fn ->
        validate_supported!(
          [{Module2, :other, 0}, {Module2, :fun, 1}, {Module2, :fun, 1}],
          MapSet.new([Module2]),
          plt
        )
      end
    end

    test "passes when the function isn't shipped", %{plt: plt} do
      assert validate_supported!([{Module2, :other, 0}], MapSet.new([Module2]), plt) == :ok
    end

    test "passes when the module is compiled from its IR", %{plt: plt} do
      assert validate_supported!([{Module2, :fun, 1}], MapSet.new(), plt) == :ok
    end
  end
end
