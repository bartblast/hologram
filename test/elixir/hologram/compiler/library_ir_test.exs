defmodule Hologram.Compiler.LibraryIRTest do
  # Not async: the edges depend on the global :client_stacktraces setting.
  use Hologram.Test.BasicCase, async: false

  import Hologram.Compiler.LibraryIR

  alias Hologram.Commons.TaskUtils
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Compiler.IR
  alias Hologram.Reflection
  alias Hologram.Test.Fixtures.Compiler.LibraryIR.Module1
  alias Hologram.Test.Fixtures.Compiler.LibraryIR.Module3
  alias Hologram.Test.Fixtures.Compiler.LibraryIR.Module4

  @erlang_js_dir Path.join([Reflection.root_dir(), "assets", "js", "erlang"])

  # The clause heads of the functions in the given definition IR, in its order.
  defp clause_heads(module_def) do
    for %IR.FunctionDefinition{clause: clause} = function_def <- module_def.body.expressions do
      {function_def.name, function_def.arity, function_def.visibility, clause.params,
       clause.guards, clause.line, clause.blame}
    end
  end

  # The fixtures, and the modules library IR can be built for: the ones in Elixir's and Hologram's lib dirs,
  # without Hologram's test fixtures (see library_module_checker/2 in Hologram.Compiler). Consolidated
  # protocols are among them, though the compiler builds full IR for those.
  defp compared_modules do
    [Module1, Module3, Module4 | library_modules()]
  end

  # Compares what the given function returns for each module, a list from its library IR and one from its
  # full IR, and returns a line for each module they differ for.
  defp differences(modules, lists_fun) do
    modules
    |> TaskUtils.map_concurrently(fn module ->
      for {label, library_ir_list, full_ir_list} <- lists_fun.(module),
          library_ir_list != full_ir_list do
        "#{inspect(module)}#{label}: " <>
          "missing #{shorten(full_ir_list -- library_ir_list)}, " <>
          "extra #{shorten(library_ir_list -- full_ir_list)}"
      end
    end)
    |> List.flatten()
  end

  defp dropped_name?(function) do
    function
    |> Atom.to_string()
    |> String.starts_with?("dropped_")
  end

  # The differences between the call graph edges the two IRs give, with pausable execution off and on.
  # The setting is global, so it's set once, before the modules are compared concurrently.
  defp edge_differences(client_stacktraces?) do
    Application.put_env(:hologram, :client_stacktraces, client_stacktraces?)

    differences(compared_modules(), fn module ->
      info = CompiledErlang.info(module, @erlang_js_dir)
      library_ir = library_ir(module, client_stacktraces?)
      full_ir = IR.for_module(module)

      for pausable_execution? <- [false, true] do
        {" (pausable execution: #{pausable_execution?})",
         edges(module, info, library_ir, pausable_execution?),
         edges(module, info, full_ir, pausable_execution?)}
      end
    end)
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

  defp library_modules do
    elixir_lib_dir =
      :elixir
      |> :code.lib_dir()
      |> to_string()
      |> Path.dirname()

    hologram_lib_dir =
      :hologram
      |> :code.lib_dir()
      |> to_string()

    lib_dirs = [elixir_lib_dir <> "/", hologram_lib_dir <> "/"]

    # A module that isn't loaded from a file has an atom in place of the path.
    for {name, path, _loaded?} <- :code.all_available(),
        is_list(path),
        name = to_string(name),
        String.starts_with?(name, "Elixir."),
        not String.contains?(name, ".Hologram.Test."),
        path
        |> to_string()
        |> String.starts_with?(lib_dirs) do
      # The names are the ones of the BEAM files in two dirs, so this makes no more atoms than they have.
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      String.to_atom(name)
    end
  end

  # The size of the list and its first items, cut to a length that keeps a failure readable.
  defp shorten(list) do
    items =
      list
      |> Enum.take(3)
      |> inspect()
      |> String.slice(0, 500)

    "#{length(list)} #{items}"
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

    test "covers Elixir's and Hologram's modules" do
      modules = compared_modules()

      assert [Enum, Hologram.Reflection, Kernel, Mix, Module1] -- modules == []
      refute Hologram.Test.BasicCase in modules
    end

    @tag timeout: 600_000
    test "gives the same call graph edges with client stacktraces off" do
      assert edge_differences(false) == []
    end

    # The clause heads give edges too.
    @tag timeout: 600_000
    test "gives the same call graph edges with client stacktraces on" do
      assert edge_differences(true) == []
    end

    @tag timeout: 600_000
    test "gives the same clause heads" do
      differences =
        differences(compared_modules(), fn module ->
          library_ir_heads =
            module
            |> library_ir(true)
            |> clause_heads()

          full_ir_heads =
            module
            |> IR.for_module()
            |> clause_heads()

          [{"", library_ir_heads, full_ir_heads}]
        end)

      assert differences == []
    end
  end
end
