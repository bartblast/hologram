defmodule Hologram.Compiler.Bytecode.ProtocolDispatcherTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode.ProtocolDispatcher

  import Hologram.Test.BytecodeRunner,
    only: [compile_erlang: 1, run_js: 3, run_js_with_stacktrace: 3]

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.CallGraph
  alias Hologram.Reflection
  alias Hologram.Test.Fixtures.Compiler.Bytecode.Module1
  alias Hologram.Test.Fixtures.Compiler.Bytecode.Protocol1

  defp beam_binary(module) do
    module
    |> :code.which()
    |> File.read!()
  end

  defp built_in_impls(protocol) do
    MapSet.new(CallGraph.built_in_protocol_types(), fn type ->
      "#{protocol}.#{Reflection.module_name(type)}"
    end)
  end

  defp function_names(binary) do
    for %{name: name} <- BeamFile.read(binary).functions, do: Atom.to_string(name)
  end

  # The BEAM binary with the given compile options in its Elixir debug info.
  defp with_compile_opts(binary, compile_opts) do
    {:ok, _module, chunks} = :beam_lib.all_chunks(binary)

    new_chunks =
      Enum.map(chunks, fn
        {~c"Dbgi", debug_info} ->
          {:debug_info_v1, backend, {:elixir_v1, meta, specs}} =
            :erlang.binary_to_term(debug_info)

          new_meta = Map.put(meta, :compile_opts, compile_opts)
          new_debug_info = {:debug_info_v1, backend, {:elixir_v1, new_meta, specs}}

          {~c"Dbgi", :erlang.term_to_binary(new_debug_info)}

        chunk ->
          chunk
      end)

    {:ok, new_binary} = :beam_lib.build_module(new_chunks)
    new_binary
  end

  describe "prune/2" do
    @tag :tmp_dir
    test "drops the clauses that give a dropped implementation", %{tmp_dir: tmp_dir} do
      dropped =
        String.Chars
        |> built_in_impls()
        |> MapSet.delete("Elixir.String.Chars.Atom")

      binary =
        String.Chars
        |> beam_binary()
        |> prune(dropped)

      calls = [impl_for: [:a], impl_for: [1], impl_for: [[]], impl_for: [%URI{}]]

      assert run_js(binary, calls, tmp_dir) == [
               {:ok, String.Chars.Atom},
               {:ok, nil},
               {:ok, nil},
               {:ok, String.Chars.URI}
             ]
    end

    @tag :tmp_dir
    test "prunes a module it already pruned, from its Erlang debug info", %{tmp_dir: tmp_dir} do
      dropped =
        String.Chars
        |> built_in_impls()
        |> MapSet.delete("Elixir.String.Chars.Atom")

      pruned =
        String.Chars
        |> beam_binary()
        |> prune(dropped)

      assert {:ok, {String.Chars, [debug_info: {:debug_info_v1, :erl_abstract_code, _data}]}} =
               :beam_lib.chunks(pruned, [:debug_info])

      binary = prune(pruned, MapSet.new(["Elixir.String.Chars.Atom"]))

      calls = [impl_for: [:a], impl_for: [1], impl_for: [%URI{}]]

      assert run_js(binary, calls, tmp_dir) == [
               {:ok, nil},
               {:ok, nil},
               {:ok, String.Chars.URI}
             ]
    end

    @tag :tmp_dir
    test "a value no kept clause matches raises function_clause", %{tmp_dir: tmp_dir} do
      dropped = MapSet.new(["#{Protocol1}.Any"])

      binary =
        Protocol1
        |> beam_binary()
        |> prune(dropped)

      names = function_names(binary)

      refute "-inlined-impl_for/1-" in names
      refute "-inlined-struct_impl_for/1-" in names

      calls = [impl_for: [1], impl_for: [:a], impl_for: [%URI{}]]

      assert [
               {:ok, Protocol1.Integer},
               {:error, :error, :function_clause, [{Protocol1, :impl_for, [:a], _location_1}]},
               {:error, :error, :function_clause,
                [{Protocol1, :struct_impl_for, [URI], _location_2}]}
             ] = run_js_with_stacktrace(binary, calls, tmp_dir)
    end

    test "nothing dropped" do
      binary = beam_binary(String.Chars)

      assert prune(binary, MapSet.new()) === binary
    end

    test "no clause gives a dropped implementation" do
      binary = beam_binary(String.Chars)

      assert prune(binary, MapSet.new(["Elixir.String.Chars.Tuple"])) === binary
    end

    test "Erlang module" do
      binary =
        compile_erlang("""
        -module(protocol_dispatcher_test_erlang).
        -export([impl_for/1]).
        impl_for(_) -> 'Elixir.String.Chars.Atom'.
        """)

      assert prune(binary, built_in_impls(String.Chars)) === binary
    end

    test "Elixir module that isn't a protocol" do
      binary = beam_binary(Module1)

      assert prune(binary, built_in_impls(String.Chars)) === binary
    end

    test "raises for a protocol without debug info" do
      {:ok, {String.Chars, stripped}} =
        String.Chars
        |> beam_binary()
        |> :beam_lib.strip()

      assert_raise Hologram.CompileError, ~r/String\.Chars has no debug info/, fn ->
        prune(stripped, built_in_impls(String.Chars))
      end
    end

    test "raises when the pruned forms fail to compile" do
      broken =
        String.Chars
        |> beam_binary()
        |> with_compile_opts([{:parse_transform, :protocol_dispatcher_test_missing}])

      assert_raise Hologram.CompileError, ~r/can't compile String\.Chars/, fn ->
        prune(broken, built_in_impls(String.Chars))
      end
    end
  end
end
