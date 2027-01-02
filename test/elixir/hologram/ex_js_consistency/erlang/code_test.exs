defmodule Hologram.ExJsConsistency.Erlang.CodeTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/code_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.BytecodeRunner, only: [compile_erlang: 1]

  @moduletag :consistency

  defp format_debug_info_error(args) do
    frame = {:code, :get_debug_info, args, [error_info: %{module: :erl_kernel_errors}]}

    :erl_kernel_errors.format_error(:badarg, [frame])
  end

  describe "all_available/0" do
    test "gives the loaded modules, sorted by name" do
      modules = :code.all_available()
      names = Enum.map(modules, &elem(&1, 0))

      assert {~c"erlang", :preloaded, true} in modules
      assert {~c"lists", [_char | _rest], true} = List.keyfind(modules, ~c"lists", 0)
      assert names == Enum.sort(names)
    end
  end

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

  test "get_coverage_mode/0" do
    assert :code.get_coverage_mode() == :none
  end

  describe "get_debug_info/1" do
    test "loaded module" do
      assert :code.get_debug_info(:lists) == :none
    end

    test "raises ArgumentError if the module is not loaded" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "the atom does not refer to a loaded module"),
                   {:code, :get_debug_info, [MyModule]}
    end

    test "raises ArgumentError if the argument is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an atom"),
                   {:code, :get_debug_info, [1]}
    end

    test "the error's text for a stacktrace built by hand, loaded module" do
      assert format_debug_info_error([:lists]) == %{
               1 => "this runtime system does not support the native debug API"
             }
    end

    test "the error's text for a stacktrace built by hand, improper list of args" do
      assert format_debug_info_error([:lists | :x]) == %{}
    end
  end

  describe "which/1" do
    @tag server_only: "the client has no files, so it gives an empty path"
    test "loaded module, the path of its file" do
      assert [_char | _rest] = :code.which(String.Chars)
    end

    test "preloaded module" do
      assert :code.which(:erlang) == :preloaded
    end

    test "not loaded, non-existing module" do
      assert :code.which(MyModule) == :non_existing
    end

    test "module loaded with a file" do
      file = ~c"/my_dir/code_test_module.beam"
      module = :code_test_module

      on_exit(fn ->
        :code.delete(module)
        :code.purge(module)
      end)

      binary = compile_erlang("-module(#{module}).\n-export([value/0]).\nvalue() -> 1.\n")
      {:module, ^module} = :code.load_binary(module, file, binary)

      assert :code.which(module) == file
    end

    test "raises FunctionClauseError if the argument is not an atom" do
      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":code.which/1", [1]),
                   {:code, :which, [1]}
    end
  end
end
