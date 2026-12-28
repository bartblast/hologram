defmodule Hologram.Compiler.Bytecode.FileErrorsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  # The OTP modules the calls reach, compiled from their BEAM files.
  @otp_modules [:erl_posix_msg, :erlang, :file]

  @source """
  -module(file_errors_test_calls).
  -export([format_error/1, text/1]).
  text(Reason) -> file:format_error(Reason).
  format_error(waits) -> receive never -> ok after 5 -> "waited" end.
  """

  @moduletag :tmp_dir

  setup_all do
    [binary: compile_erlang(@source), opts: otp_module_opts(@otp_modules)]
  end

  defp opts_without_port(opts) do
    Keyword.update!(opts, :ported, &List.delete(&1, {:file, :format_error, 1}))
  end

  # A compiled copy of the function would call io_lib:format/2, which the run doesn't have.
  test "the runs use the port of file:format_error/1", %{
    binary: binary,
    opts: opts,
    tmp_dir: tmp_dir
  } do
    calls = [{:text, [{1, :file, {:a, []}}]}]

    assert run_js(binary, calls, tmp_dir, opts) == run_beam(binary, calls)

    assert [{:missing, {:io_lib, :format, 2}}] =
             run_js(binary, calls, tmp_dir, opts_without_port(opts))
  end

  test "file:format_error/1 of a reason without a line", %{
    binary: binary,
    opts: opts,
    tmp_dir: tmp_dir
  } do
    reasons = [:enoent, :eacces, :foo, :"zażółć😀", ~c"enoent", 1, {1, 2}]
    calls = Enum.map(reasons, &{:text, [&1]})

    expected = run_beam(binary, calls)

    assert [
             {:ok, ~c"no such file or directory"},
             {:ok, ~c"permission denied"},
             {:ok, ~c"unknown POSIX error: foo"},
             {:ok, _text},
             {:error, :error, :badarg},
             {:error, :error, :badarg},
             {:error, :error, :badarg}
           ] = expected

    for pausable <- [nil, :all] do
      assert run_js(binary, calls, tmp_dir, [{:pausable, pausable} | opts]) == expected
    end
  end

  # The BEAM waits, but a function that a port calls can't.
  # TODO: in #2304, expect the result of the BEAM.
  test "file:format_error/1 with a module whose format_error/1 waits for a message", %{
    binary: binary,
    opts: opts,
    tmp_dir: tmp_dir
  } do
    calls = [{:text, [{1, :file_errors_test_calls, :waits}]}]

    assert run_beam(binary, calls) == [{:ok, [~c"1", ?:, ?\s, ~c"waited"]}]

    assert run_js(binary, calls, tmp_dir, [{:pausable, :all} | opts]) == [
             {:crash,
              "HologramInterpreterError: a function JS code calls can't wait for a message"}
           ]
  end
end
