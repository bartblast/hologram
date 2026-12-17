defmodule Hologram.ExJsConsistency.Erlang.ErlKernelErrorsTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/erl_kernel_errors_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  @error_info [error_info: %{module: :erl_kernel_errors}]

  @badopt_error_info [error_info: %{module: :erl_kernel_errors, cause: :badopt}]

  defp format_os_error(function, args, error_info \\ @error_info) do
    :erl_kernel_errors.format_error(:badarg, [{:os, function, args, error_info}])
  end

  describe "format_error/2" do
    test "returns an empty map when the module has no formatter" do
      stacktrace = [{:some_module, :f, [1], @error_info}]

      assert :erl_kernel_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "returns an empty map for a function without a formatter clause" do
      stacktrace = [{:os, :type, [], @error_info}]

      assert :erl_kernel_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "returns an empty map when the module is not an atom" do
      stacktrace = [{{:os}, :system_time, [:bad], @error_info}]

      assert :erl_kernel_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "returns an empty map when the function is not an atom" do
      stacktrace = [{:os, 1, [:bad], @error_info}]

      assert :erl_kernel_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "returns an empty map when the frame carries an arity" do
      stacktrace = [{:os, :system_time, 1, @error_info}]

      assert :erl_kernel_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "os getenv: not a list" do
      assert format_os_error(:getenv, [:a]) == %{1 => "not a list"}
    end

    test "os getenv: not a proper list" do
      assert format_os_error(:getenv, [[65 | 66]]) == %{1 => "not a proper list"}
    end

    test "os getenv: not a list of characters" do
      assert format_os_error(:getenv, [[:a]]) == %{1 => "not a list of characters"}
    end

    test "os getenv: invalid characters" do
      assert format_os_error(:getenv, [[0xD800]]) == %{1 => "invalid characters"}
    end

    test "os getenv: zero in list" do
      assert format_os_error(:getenv, [[65, 0]]) == %{
               1 => ~s("\\0" characters is not allowed in environment variable names or values)
             }
    end

    test "os getenv: equals sign in name" do
      assert format_os_error(:getenv, [~c"A=B"]) == %{
               1 => ~s("=" characters is not allowed in environment variable names)
             }
    end

    test "os getenv: valid name" do
      assert format_os_error(:getenv, [~c"PATH"]) == %{}
    end

    test "os putenv: invalid name" do
      assert format_os_error(:putenv, [:a, ~c"b"]) == %{1 => "not a list"}
    end

    test "os putenv: invalid value" do
      assert format_os_error(:putenv, [~c"A", :b]) == %{2 => "not a list"}
    end

    test "os putenv: invalid name and value" do
      assert format_os_error(:putenv, [:a, [0]]) == %{
               1 => "not a list",
               2 => ~s("\\0" characters is not allowed in environment variable names or values)
             }
    end

    test "os set_signal: signal not an atom" do
      assert format_os_error(:set_signal, [1, :ignore]) == %{1 => "not an atom"}
    end

    test "os set_signal: invalid signal name" do
      assert format_os_error(:set_signal, [:bad, :ignore]) == %{1 => "invalid signal name"}
    end

    test "os set_signal: invalid option" do
      assert format_os_error(:set_signal, [:sigusr1, :bad], @badopt_error_info) == %{
               2 => "invalid signal handling option"
             }
    end

    test "os set_signal: signal not an atom and invalid option" do
      assert format_os_error(:set_signal, [1, 2], @badopt_error_info) == %{
               1 => "not an atom",
               2 => "invalid signal handling option"
             }
    end

    test "os system_time: invalid time unit" do
      stacktrace = [{:os, :system_time, [:bad], @error_info}]

      assert :erl_kernel_errors.format_error(:badarg, stacktrace) == %{
               1 => "invalid time unit"
             }
    end

    test "os unsetenv: invalid name" do
      assert format_os_error(:unsetenv, [:a]) == %{1 => "not a list"}
    end

    test "raises FunctionClauseError when the stacktrace is empty" do
      stacktrace = []

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_kernel_errors.format_error/2", [
                     :badarg,
                     stacktrace
                   ]),
                   {:erl_kernel_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises FunctionClauseError when the top frame is not a 4-tuple" do
      stacktrace = [{:os}]

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_kernel_errors.format_error/2", [
                     :badarg,
                     stacktrace
                   ]),
                   {:erl_kernel_errors, :format_error, [:badarg, stacktrace]}
    end

    test "error frame carries args" do
      stacktrace = wrap_term([])

      top_frame =
        try do
          :erl_kernel_errors.format_error(:badarg, stacktrace)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside erl_kernel_errors.erl,
      # so its frame location also carries the corresponding file and line,
      # which the client doesn't mirror.
      assert {module, function, args, location} = top_frame

      assert {module, function, args} == {:erl_kernel_errors, :format_error, [:badarg, []]}
      assert location[:error_info] == nil
    end
  end
end
