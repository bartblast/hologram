defmodule Hologram.Compiler.Bytecode.ErlangFormsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode.ErlangForms

  alias Hologram.Compiler.Bytecode.BeamFile

  @module :erlang_forms_test_module

  defp forms(body) do
    [
      {:attribute, 1, :module, @module},
      {:attribute, 2, :export, [run: 0]},
      {:function, 3, :run, 0, [{:clause, 3, [], [], [body]}]}
    ]
  end

  describe "compile!/4" do
    test "returns the BEAM binary of the forms" do
      binary = compile!(forms({:atom, 3, :ok}), @module, [], "rewritten")

      assert %BeamFile{module: @module} = BeamFile.read(binary)
    end

    test "compiles with the given options" do
      binary = compile!(forms({:atom, 3, :ok}), @module, [:debug_info], "rewritten")

      assert {:ok, {@module, [debug_info: {:debug_info_v1, :erl_abstract_code, {_forms, _opts}}]}} =
               :beam_lib.chunks(binary, [:debug_info])
    end

    test "raises with the rewrite and the errors when the forms don't compile" do
      expected_msg = ~r/can't compile :erlang_forms_test_module rewritten:\n.*'X' is unbound/

      assert_raise Hologram.CompileError, expected_msg, fn ->
        compile!(forms({:var, 3, :X}), @module, [], "rewritten")
      end
    end
  end
end
