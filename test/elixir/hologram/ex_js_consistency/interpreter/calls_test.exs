defmodule Hologram.ExJsConsistency.Interpreter.CallsTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/ex_js_consistency/interpreter/calls_test.mjs
  Always update both together.
  """
  use Hologram.Test.BasicCase, async: true
  alias Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module1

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
    # The client leaves out the list of similar functions, so the JavaScript twin expects the message without it.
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

    # The client leaves out the list of similar functions, so the JavaScript twin expects the message without it.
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
  end
end
