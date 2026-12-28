defmodule Hologram.Compiler.LibraryIRTest do
  # Not async: the edges depend on the global :client_stacktraces setting.
  use Hologram.Test.BasicCase, async: false

  import Hologram.Compiler.LibraryIR

  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Compiler.IR
  alias Hologram.Reflection
  alias Hologram.Test.Fixtures.Compiler.LibraryIR.Module1
  alias Hologram.Test.Fixtures.Compiler.LibraryIR.Module3
  alias Hologram.Test.Fixtures.Compiler.LibraryIR.Module4

  @differential_modules [
    Code,
    Date,
    Enum,
    Enumerable.GenEvent.Stream,
    Hologram.Auth.Context,
    Hologram.Realtime.Tombstone,
    Hologram.Reflection,
    Kernel,
    Module1,
    Module3,
    Module4,
    Supervisor,
    Task.Supervisor,
    Time,
    URI
  ]

  @erlang_js_dir Path.join([Reflection.root_dir(), "assets", "js", "erlang"])

  defp dropped_name?(function) do
    function
    |> Atom.to_string()
    |> String.starts_with?("dropped_")
  end

  # The clause heads of the functions in the given definition IR, in its order.
  defp clause_heads(module_def) do
    for %IR.FunctionDefinition{clause: clause} = function_def <- module_def.body.expressions do
      {function_def.name, function_def.arity, function_def.visibility, clause.params,
       clause.guards, clause.line, clause.blame}
    end
  end

  # The edges of the call graph with only the given module, built with the given definition IR.
  defp edges(module, info, module_def, pausable_execution?) do
    call_graph = %{CallGraph.start() | pausable_execution?: pausable_execution?}
    CallGraph.build_beam_module(call_graph, module, info, module_def)

    edges =
      call_graph
      |> CallGraph.edges()
      |> Enum.sort()

    CallGraph.stop(call_graph)

    edges
  end

  defp function_defs(module) do
    module
    |> library_ir(false)
    |> Map.fetch!(:body)
    |> Map.fetch!(:expressions)
  end

  defp kept_functions(module) do
    module
    |> function_defs()
    |> Enum.map(&{&1.name, &1.arity})
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp library_ir(module, heads?) do
    {:ok, debug_info} =
      module
      |> :code.which()
      |> BeamFile.debug_info()

    build(module, debug_info, heads?)
  end

  describe "build/3" do
    # The names of the fixture's functions say which ones are kept.
    for {function, arity} <- Module1.__info__(:functions) do
      test "keeps or leaves out #{function}/#{arity}, as its name says" do
        kept? = {unquote(function), unquote(arity)} in kept_functions(Module1)

        assert kept? == not dropped_name?(unquote(function))
      end
    end

    test "leaves out macros" do
      assert Module1
             |> function_defs()
             |> Enum.all?(&is_struct(&1, IR.FunctionDefinition))
    end

    test "keeps the functions that call or capture a kept function, also through another one" do
      assert kept_functions(Module3) == [
               call_module: 2,
               call_through: 2,
               capture: 1,
               capture_by_name: 0,
               direct_caller: 2,
               indirect_caller: 2,
               overridable: 2,
               "overridable (overridable 1)": 2
             ]
    end

    test "gives the kept functions the same IR as the full IR, in the same order" do
      kept_functions = kept_functions(Module3)

      expected =
        Module3
        |> IR.for_module()
        |> Map.fetch!(:body)
        |> Map.fetch!(:expressions)
        |> Enum.filter(&({&1.name, &1.arity} in kept_functions))

      assert function_defs(Module3) == expected
    end

    test "gives a module definition with no expressions when no function is kept" do
      assert library_ir(Module4, false) == %IR.ModuleDefinition{
               module: %IR.AtomType{value: Module4},
               body: %IR.Block{expressions: []}
             }
    end

    test "with heads, keeps the bodies of the same functions, and gives the others a nil body" do
      nil_body = %IR.Block{expressions: [%IR.AtomType{value: nil}]}
      kept_functions = kept_functions(Module3)

      {kept, others} =
        Module3
        |> library_ir(true)
        |> Map.fetch!(:body)
        |> Map.fetch!(:expressions)
        |> Enum.split_with(&({&1.name, &1.arity} in kept_functions))

      assert kept == function_defs(Module3)

      assert others
             |> Enum.map(&{&1.name, &1.arity})
             |> Enum.sort() == [call_module: 1, other_arity: 1, other_function: 1]

      assert Enum.all?(others, &(&1.clause.body == nil_body))
    end

    test "with heads, leaves out macros" do
      assert Module1
             |> library_ir(true)
             |> Map.fetch!(:body)
             |> Map.fetch!(:expressions)
             |> Enum.all?(&is_struct(&1, IR.FunctionDefinition))
    end
  end

  describe "build/3, compared with the full IR" do
    setup do
      client_stacktraces = Application.fetch_env(:hologram, :client_stacktraces)

      on_exit(fn ->
        case client_stacktraces do
          {:ok, value} -> Application.put_env(:hologram, :client_stacktraces, value)
          :error -> Application.delete_env(:hologram, :client_stacktraces)
        end
      end)
    end

    for module <- @differential_modules do
      test "gives the same call graph edges for #{inspect(module)}" do
        module = unquote(module)
        info = CompiledErlang.info(module, @erlang_js_dir)
        full_ir = IR.for_module(module)

        # The setting decides whether the clause heads give edges too.
        for client_stacktraces? <- [false, true], pausable_execution? <- [false, true] do
          Application.put_env(:hologram, :client_stacktraces, client_stacktraces?)
          library_ir = library_ir(module, client_stacktraces?)

          assert edges(module, info, library_ir, pausable_execution?) ==
                   edges(module, info, full_ir, pausable_execution?)
        end
      end

      test "gives the same clause heads for #{inspect(module)}" do
        module = unquote(module)

        full_ir_heads =
          module
          |> IR.for_module()
          |> clause_heads()

        assert full_ir_heads != []

        assert module
               |> library_ir(true)
               |> clause_heads() == full_ir_heads
      end
    end
  end
end
