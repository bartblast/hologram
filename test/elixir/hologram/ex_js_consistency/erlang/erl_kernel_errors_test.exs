defmodule Hologram.ExJsConsistency.Erlang.ErlKernelErrorsTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/erl_kernel_errors_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  @error_info [error_info: %{module: :erl_kernel_errors}]

  # OTP gives the general text as nested chardata, the client as a binary.
  defp format_cmd_error(args_or_arity, cause) do
    error_info = [error_info: %{module: :erl_kernel_errors, cause: cause}]

    :badarg
    |> :erl_kernel_errors.format_error([{:os, :cmd, args_or_arity, error_info}])
    |> Map.new(fn {key, text} -> {key, IO.chardata_to_string(text)} end)
  end

  defp format_os_error(function, args) do
    :erl_kernel_errors.format_error(:badarg, [{:os, function, args, @error_info}])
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

    test "os cmd: the shell is missing" do
      cause = {:open_port, :enoent}
      expected = %{general: "no such file or directory (enoent)"}

      assert format_cmd_error([~c"ls"], cause) == expected
      assert format_cmd_error([~c"ls", %{}], cause) == expected
      assert format_cmd_error(1, cause) == expected
    end

    test "os cmd: the shell fails to start for a reason that isn't a POSIX error" do
      assert format_cmd_error([~c"ls"], {:open_port, :badarg}) == %{
               general: "open_port failed with reason: badarg"
             }
    end

    test "os cmd: not a list of characters" do
      assert format_os_error(:cmd, [5]) == %{1 => "not a list of characters"}
      assert format_os_error(:cmd, [5, %{}]) == %{1 => "not a list of characters"}
    end

    test "os cmd: not a map" do
      assert format_cmd_error([~c"ls", []], :badopt) == %{2 => "not a map"}
    end

    test "os cmd: arity without a clause" do
      assert format_os_error(:cmd, []) == %{}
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

    test "os getenv: valid name" do
      assert format_os_error(:getenv, [~c"PATH"]) == %{}
    end

    test "os perf_counter: invalid time unit" do
      assert format_os_error(:perf_counter, [:bad]) == %{1 => "invalid time unit"}
    end

    test "os system_time: invalid time unit" do
      stacktrace = [{:os, :system_time, [:bad], @error_info}]

      assert :erl_kernel_errors.format_error(:badarg, stacktrace) == %{
               1 => "invalid time unit"
             }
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
