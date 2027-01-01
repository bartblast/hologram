defmodule Hologram.ExJsConsistency.InterpreterTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related unit JavaScript or Elixir feature test.
  Always update both together.
  """
  use Hologram.Test.BasicCase, async: true

  alias Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module1
  alias Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module2

  @moduletag :consistency

  @env %Macro.Env{
    aliases: [{:"Elixir.Module1", Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module1}]
  }

  # IMPORTANT!
  # Keep consistent with feature tests in test/features/test/function_calls/anonymous_function_test.exs
  # TODO: reimplement to be consistent with feature tests in test/features/test/function_calls/anonymous_function_test.exs
  describe "call anonymous function" do
    test "arity is invalid, called with no args" do
      fun =
        wrap_term(fn
          1 -> :expr_1
          2 -> :expr_2
        end)

      expected_msg = build_bad_arity_error_msg(fun, [])

      assert_error BadArityError, expected_msg, fn -> fun.() end
    end

    test "arity is invalid, called with a single arg" do
      fun =
        wrap_term(fn
          1, 2 -> :expr_1
          3, 4 -> :expr_2
        end)

      expected_msg = build_bad_arity_error_msg(fun, [9])

      assert_error BadArityError, expected_msg, fn -> fun.(9) end
    end

    test "arity is invalid, called with multiple args" do
      fun =
        wrap_term(fn
          1 -> :expr_1
          2 -> :expr_2
        end)

      expected_msg = build_bad_arity_error_msg(fun, [9, 8])

      assert_error BadArityError, expected_msg, fn -> fun.(9, 8) end
    end

    # credo:disable-for-lines:15 Credo.Check.Readability.MaxLineLength
    # TODO: fix the failing test (except the error message inconsistency):
    # TODO: client error message for this case is inconsistent with server error message
    # test "no matching clause" do
    #   fun = fn
    #     1 -> :expr_1
    #     2 -> :expr_2
    #   end

    #   assert_error FunctionClauseError,
    #                build_function_clause_error_msg(
    #                  ~s(anonymous fn/1 in Hologram.ExJsConsistency.InterpreterTest."test call anonymous function arity is valid, but args don't match the pattern in any of the clauses"/1),
    #                  [9]
    #                ),
    #                fn -> fun.(9) end
    # end
  end

  # IMPORTANT!
  # Keep consistent with feature tests in test/features/test/function_calls/function_capture_test.exs
  # TODO: implement
  # describe "call function capture"

  # IMPORTANT!
  # Keep consistent with feature tests in:
  # * test/features/test/function_calls/local_function_test.exs
  # * test/features/test/function_calls/remote_function_test.exs
  # TODO: split into "call local function" and "call remote function"
  # TODO: reimplement to be consistent with aforementioned feature tests
  describe "call named function" do
    test "remote private function call" do
      expected_msg =
        build_undefined_function_error_msg({Module1, :my_private_fun, 2}, [
          {:my_public_fun, 1},
          {:my_public_fun, 2}
        ])

      assert_error UndefinedFunctionError,
                   expected_msg,
                   fn ->
                     # Code.eval_string/3 used here, because this code wouldn't compile.
                     Code.eval_string("Module1.my_private_fun(1, 2)", [], @env)
                   end
    end

    test "module is available, but function is undefined" do
      expected_msg = build_undefined_function_error_msg({Module1, :undefined_function, 2})

      assert_error UndefinedFunctionError,
                   expected_msg,
                   fn ->
                     # Code.eval_string/3 used here, because this code wouldn't compile.
                     Code.eval_string("Module1.undefined_function(1, 2)", [], @env)
                   end
    end

    test "module is not available" do
      expected_msg = build_undefined_function_error_msg({MyModule, :my_fun, 2}, [], false)

      assert_error UndefinedFunctionError,
                   expected_msg,
                   fn ->
                     # Code.eval_string/3 used here, because this code wouldn't compile.
                     Code.eval_string("MyModule.my_fun(1, 2)", [], @env)
                   end
    end

    test "function with the same name and different arity is defined" do
      expected_msg =
        build_undefined_function_error_msg({Module1, :my_public_fun, 3}, [
          {:my_public_fun, 1},
          {:my_public_fun, 2}
        ])

      assert_error UndefinedFunctionError,
                   expected_msg,
                   fn ->
                     # Code.eval_string/3 used here, because this code wouldn't compile.
                     Code.eval_string("Module1.my_public_fun(1, 2, 3)", [], @env)
                   end
    end

    test "function arity is correct, but args don't match the pattern" do
      expected_msg =
        build_function_clause_error_msg(
          "Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module1.my_public_fun/2",
          [1, 3],
          ["def my_public_fun(x, -2-)"]
        )

      assert_error FunctionClauseError, expected_msg, fn ->
        Code.eval_string("Module1.my_public_fun(1, 3)", [], @env)
      end
    end
  end

  describe "case" do
    test "bitstring pattern with a repeated variable that gets different values" do
      value = wrap_term(<<1, 2>>)

      result =
        case value do
          <<y, y>> -> {:matched, y}
          _fallback -> :no_match
        end

      assert result == :no_match
    end

    test "bitstring pattern with a repeated variable that gets the same value" do
      value = wrap_term(<<1, 1>>)

      result =
        case value do
          <<y, y>> -> {:matched, y}
          _fallback -> :no_match
        end

      assert result == {:matched, 1}
    end

    test "bitstring pattern with a repeated float variable that gets different values" do
      value = wrap_term(<<1.0::float-size(32), 2.0::float-size(32)>>)

      result =
        case value do
          <<y::float-size(32), y::float-size(32)>> -> {:matched, y}
          _fallback -> :no_match
        end

      assert result == :no_match
    end
  end

  describe "guards" do
    test "raises FunctionClauseError if a guard raises and no other clause matches" do
      expected_msg =
        build_function_clause_error_msg(
          "Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module2.raising_guard_without_next_clause/1",
          [[]],
          ["def raising_guard_without_next_clause(x) when -hd(x) === 1-"]
        )

      arg = wrap_term([])

      assert_error FunctionClauseError, expected_msg, fn ->
        Module2.raising_guard_without_next_clause(arg)
      end
    end
  end
end
