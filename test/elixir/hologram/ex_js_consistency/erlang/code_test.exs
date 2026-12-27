defmodule Hologram.ExJsConsistency.Erlang.CodeTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/code_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  describe "ensure_loaded/1" do
    test "loaded module" do
      assert :code.ensure_loaded(String.Chars) == {:module, String.Chars}
    end

    test "not loaded, non-existing module" do
      assert :code.ensure_loaded(MyModule) == {:error, :nofile}
    end

    test "raises FunctionClauseError if the argument is not an atom" do
      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":code.ensure_loaded/1", [1]),
                   fn -> :code.ensure_loaded(1) end
    end

    test "error frame carries args" do
      module = wrap_term(1)

      top_frame =
        try do
          :code.ensure_loaded(module)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside code.erl, so
      # its frame location also carries the OTP-internal file and line, which
      # the client doesn't mirror.
      assert {:code, :ensure_loaded, [1], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end
  end

  describe "ensure_modules_loaded/1" do
    defp assert_ensure_modules_loaded_error(arg) do
      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":code.ensure_modules_loaded/1", [arg]),
                   fn -> :code.ensure_modules_loaded(arg) end
    end

    test "empty list" do
      assert :code.ensure_modules_loaded([]) == :ok
    end

    test "loaded modules" do
      assert :code.ensure_modules_loaded([String.Chars, :lists]) == :ok
    end

    test "gives each non-existing module once" do
      modules = [MyModule2, :lists, MyModule1, MyModule3, MyModule1]

      assert {:error, errors} = :code.ensure_modules_loaded(modules)

      # OTP looks for each module in a process of its own and lists the missing ones as those finish,
      # so their order can change from run to run.
      assert Enum.sort(errors) == [
               {MyModule1, :nofile},
               {MyModule2, :nofile},
               {MyModule3, :nofile}
             ]
    end

    test "raises FunctionClauseError if the argument is not a list" do
      assert_ensure_modules_loaded_error(:lists)
    end

    test "raises FunctionClauseError if the argument is an improper list" do
      assert_ensure_modules_loaded_error([:lists | :maps])
    end

    test "raises FunctionClauseError if an item is not an atom" do
      assert_ensure_modules_loaded_error([MyModule1, 1])
    end
  end
end
