defmodule Hologram.Compiler.Bytecode.ErrorHandlersTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode.ErrorHandlers
  import Hologram.Test.BytecodeRunner, only: [compile_erlang: 1]

  alias Hologram.Compiler.Bytecode.BeamFile

  # The error handlers set by f/2 with the given Erlang code as its body, which can use its params A
  # and B.
  defp handlers(code) do
    source = """
    -module(error_handlers_test).
    -export([f/2]).
    f(A, B) -> #{code}.
    """

    source
    |> compile_erlang()
    |> handlers_of(:f)
  end

  defp handlers_of(binary, function) do
    BeamFile.read(binary).functions
    |> Enum.find(&(&1.name == function))
    |> Map.fetch!(:body)
    |> list()
  end

  describe "list/1" do
    test "call that something comes after, and a tail call" do
      expected = [{:error_handler, :my_handler}]

      assert handlers("process_flag(error_handler, my_handler), A") == expected
      assert handlers("{process_flag(error_handler, my_handler), B}") == expected
      assert handlers("process_flag(error_handler, my_handler)") == expected
      assert handlers("B ! A, process_flag(error_handler, my_handler)") == expected
    end

    test "Elixir module" do
      assert handlers("process_flag(error_handler, 'Elixir.MyHandler')") ==
               [{:error_handler, MyHandler}]
    end

    test "Process.flag/2" do
      [{_module, binary}] =
        Code.compile_string("""
        defmodule Hologram.Compiler.Bytecode.ErrorHandlersTest.Flag do
          def run, do: Process.flag(:error_handler, MyHandler)
        end
        """)

      assert handlers_of(binary, :run) == [{:error_handler, MyHandler}]
    end

    test "several calls" do
      code =
        "process_flag(error_handler, handler_1), A:f(), process_flag(error_handler, handler_2)"

      assert handlers(code) == [{:error_handler, :handler_1}, {:error_handler, :handler_2}]
    end

    test "module in a register whose value is known" do
      code = "case A of my_handler -> process_flag(error_handler, A); _ -> B end"
      assert handlers(code) == [{:error_handler, :my_handler}]
    end

    test "default error handler" do
      assert handlers("process_flag(error_handler, error_handler)") == []
    end

    test "module from a variable" do
      assert handlers("process_flag(error_handler, A)") == []
      assert handlers("Old = process_flag(A, B), process_flag(error_handler, Old)") == []
    end

    test "module that a branch picks" do
      code = "process_flag(error_handler, case A of 1 -> handler_1; _ -> handler_2 end)"
      assert handlers(code) == []
    end

    test "another flag, or one from a variable" do
      assert handlers("process_flag(priority, high)") == []
      assert handlers("process_flag(A, my_handler)") == []
    end

    test "another function" do
      assert handlers("process_flag(A, error_handler, my_handler)") == []
      assert handlers("my_module:process_flag(error_handler, my_handler)") == []
      assert handlers("{error_handler, my_handler}") == []
    end
  end

  test "setter/0" do
    assert setter() == {:erlang, :process_flag, 2}
  end
end
