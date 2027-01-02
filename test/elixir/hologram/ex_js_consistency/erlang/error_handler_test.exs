defmodule Hologram.ExJsConsistency.Erlang.ErrorHandlerTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/error_handler_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  defmodule OwnHandler do
    @spec undefined_function(module, atom, list) :: atom
    def undefined_function(_module, _name, _args), do: :asked
  end

  defmodule WithHandler do
    # credo:disable-for-next-line Credo.Check.Readability.Specs
    def unquote(:"$handle_undefined_function")(name, args), do: {:handled, name, args}

    @spec my_fun(any) :: tuple
    def my_fun(term), do: {:called, term}
  end

  defmodule WithoutHandler do
    @spec my_fun(any) :: tuple
    def my_fun(term), do: {:called, term}
  end

  # Asserts that the fun raises undef with the entry on top of the stacktrace.
  defp assert_undef(fun, expected_entry) do
    {:undef, [entry | _rest]} =
      try do
        fun.()
      catch
        :error, reason -> {reason, __STACKTRACE__}
      end

    assert entry == Tuple.insert_at(expected_entry, tuple_size(expected_entry), [])
  end

  describe "raise_undef_exception/3" do
    test "raises undef with the given call on top of the stacktrace" do
      assert_undef(
        fn -> :error_handler.raise_undef_exception(WithoutHandler, :my_fun, [1]) end,
        {WithoutHandler, :my_fun, [1]}
      )
    end

    test "raises undef with args that aren't a list" do
      assert_undef(
        fn -> :error_handler.raise_undef_exception(WithoutHandler, :my_fun, wrap_term(:a)) end,
        {WithoutHandler, :my_fun, :a}
      )
    end

    test "returns badarg if the module isn't an atom" do
      module = wrap_term(1)

      assert :error_handler.raise_undef_exception(module, :my_fun, [1]) == :badarg
    end

    test "returns badarg if the function name isn't an atom" do
      assert :error_handler.raise_undef_exception(WithoutHandler, wrap_term(1), [1]) == :badarg
    end
  end

  describe "undefined_function/3" do
    test "calls an exported function" do
      assert :error_handler.undefined_function(WithHandler, :my_fun, [1]) == {:called, 1}
    end

    test "calls the module's handler for a function the module doesn't have" do
      assert :error_handler.undefined_function(WithHandler, :missing, [1]) ==
               {:handled, :missing, [1]}
    end

    test "calls the module's handler for another arity" do
      assert :error_handler.undefined_function(WithHandler, :my_fun, []) ==
               {:handled, :my_fun, []}
    end

    test "raises undef if the module has no handler" do
      assert_undef(
        fn -> :error_handler.undefined_function(WithoutHandler, :missing, [1]) end,
        {WithoutHandler, :missing, [1]}
      )

      assert_error UndefinedFunctionError,
                   build_undefined_function_error_msg({WithoutHandler, :missing, 1}),
                   fn -> :error_handler.undefined_function(WithoutHandler, :missing, [1]) end
    end

    test "raises undef if the module doesn't exist" do
      assert_undef(
        fn -> :error_handler.undefined_function(:aaa_missing, :my_fun, [1]) end,
        {:aaa_missing, :my_fun, [1]}
      )
    end

    test "raises undef if the module doesn't exist and the args aren't a list" do
      assert_undef(
        fn -> :error_handler.undefined_function(:aaa_missing, :my_fun, wrap_term(:a)) end,
        {:aaa_missing, :my_fun, :a}
      )
    end

    test "raises FunctionClauseError if the module isn't an atom" do
      module = wrap_term(1)

      assert_error FunctionClauseError,
                   ~r/^no function clause matching in :code\.ensure_loaded\/1/,
                   fn -> :error_handler.undefined_function(module, :my_fun, [1]) end
    end

    test "raises ArgumentError if the function name isn't an atom" do
      assert_error ArgumentError, ~r/2nd argument: not an atom/, fn ->
        :error_handler.undefined_function(WithoutHandler, wrap_term(1), [1])
      end
    end

    test "raises ArgumentError if the args aren't a proper list" do
      assert_error ArgumentError, ~r/1st argument: not a list/, fn ->
        :error_handler.undefined_function(WithoutHandler, :my_fun, wrap_term([1 | 1]))
      end
    end

    test "doesn't ask the process's own error handler" do
      result =
        fn ->
          Process.flag(:error_handler, OwnHandler)

          # The process's own handler is the one that the VM calls.
          # credo:disable-for-next-line Credo.Check.Refactor.Apply
          assert apply(WithoutHandler, :missing, [1]) == :asked

          try do
            :error_handler.undefined_function(WithoutHandler, :missing, [1])
          catch
            kind, reason ->
              [frame | _rest] = __STACKTRACE__
              {kind, reason, frame}
          end
        end
        |> Task.async()
        |> Task.await()

      assert result == {:error, :undef, {WithoutHandler, :missing, [1], []}}
    end
  end

  describe "undefined_lambda/3" do
    test "calls the fun" do
      assert :error_handler.undefined_lambda(WithoutHandler, &{:fun, &1}, [1]) == {:fun, 1}
    end

    test "calls a captured function" do
      assert :error_handler.undefined_lambda(WithoutHandler, &WithoutHandler.my_fun/1, [1]) ==
               {:called, 1}
    end

    test "raises undef if the module doesn't exist" do
      fun = &wrap_term/1

      assert_undef(
        fn -> :error_handler.undefined_lambda(:aaa_missing, fun, [1]) end,
        {fun, [1]}
      )
    end

    test "returns badarg if the module doesn't exist and the term isn't a fun" do
      assert :error_handler.undefined_lambda(:aaa_missing, wrap_term(1), [1]) == :badarg
    end

    test "raises BadArityError if the number of args is wrong" do
      assert_raise BadArityError, fn ->
        :error_handler.undefined_lambda(WithoutHandler, &wrap_term/1, [])
      end
    end

    test "raises BadFunctionError if the term isn't a fun" do
      assert_error BadFunctionError, "expected a function, got: 1", fn ->
        :error_handler.undefined_lambda(WithoutHandler, wrap_term(1), [1])
      end
    end

    test "raises ArgumentError if the args aren't a proper list" do
      assert_error ArgumentError, "argument error", fn ->
        :error_handler.undefined_lambda(WithoutHandler, &wrap_term/1, wrap_term([1 | 1]))
      end
    end

    test "raises FunctionClauseError if the module isn't an atom" do
      module = wrap_term(1)

      assert_error FunctionClauseError,
                   ~r/^no function clause matching in :code\.ensure_loaded\/1/,
                   fn -> :error_handler.undefined_lambda(module, &wrap_term/1, [1]) end
    end
  end
end
