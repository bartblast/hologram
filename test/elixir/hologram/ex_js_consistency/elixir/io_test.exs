defmodule Hologram.ExJsConsistency.Elixir.IOTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/elixir/io_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true
  import ExUnit.CaptureIO

  @moduletag :consistency

  describe "inspect/1" do
    # The client-only test has no counterpart here:
    # "goes to :io.put_chars/2 once :erlang.group_leader/2 has set another group leader"

    test "delegates to inspect/2" do
      output =
        capture_io(fn ->
          # credo:disable-for-next-line Credo.Check.Warning.IoInspect
          assert IO.inspect(true) == true
        end)

      assert output == "true\n"
    end
  end

  describe "inspect/2" do
    test "delegates to inspect/3" do
      output =
        capture_io(fn ->
          # credo:disable-for-next-line Credo.Check.Warning.IoInspect
          assert IO.inspect(%{b: 2, a: 1}, custom_options: [sort_maps: true]) == %{
                   a: 1,
                   b: 2
                 }
        end)

      assert output == "%{a: 1, b: 2}\n"
    end
  end

  # Also see interpreter "inspect" consistency tests
  describe "inspect/3" do
    # The client-only tests have no counterpart here:
    # "passes the name of a device that another process took over to :io.put_chars/2"
    # "outputs to the group leader of the current process"
    # "passes :standard_io to :io.put_chars/2 when the group leader isn't the browser's own device"

    test "outputs inspected term to the :stdio device" do
      output =
        capture_io(fn ->
          # credo:disable-for-next-line Credo.Check.Warning.IoInspect
          assert IO.inspect(:stdio, %{b: 2, a: 1}, custom_options: [sort_maps: true]) == %{
                   a: 1,
                   b: 2
                 }
        end)

      assert output == "%{a: 1, b: 2}\n"
    end

    test "outputs inspected term to the :stderr device" do
      output =
        capture_io(:stderr, fn ->
          # credo:disable-for-next-line Credo.Check.Warning.IoInspect
          assert IO.inspect(:stderr, 123, []) == 123
        end)

      assert output == "123\n"
    end

    for {name, label, expected} <- [
          {"string", "abc", "abc: 1\n"},
          {"charlist", ~c"żó", "żó: 1\n"},
          {"atom", :abc, "abc: 1\n"},
          {"false", false, "1\n"}
        ] do
      test "label: #{name}" do
        # credo:disable-for-next-line Credo.Check.Warning.IoInspect
        output = capture_io(fn -> IO.inspect(:stdio, 1, label: unquote(label)) end)
        assert output == unquote(expected)
      end
    end

    test "label: invalid chardata" do
      # The capturing device of ExUnit answers with another error than the real one.
      assert_error ArgumentError, "argument error", fn ->
        # credo:disable-for-next-line Credo.Check.Warning.IoInspect
        IO.inspect(:user, 1, label: [:x])
      end
    end

    test "raises ArgumentError for a name no device has" do
      expected_msg = build_argument_error_msg(1, "the device does not exist")

      assert_error ArgumentError, expected_msg, fn ->
        # credo:disable-for-next-line Credo.Check.Warning.IoInspect
        IO.inspect(:my_device, 1, [])
      end
    end

    # The attempted function clauses come from the clause heads the runtime script
    # registers at bundle load, which unit tests don't run, so the JavaScript twin
    # asserts the message without them.
    test "raises FunctionClauseError if the first arg is not an atom or a pid" do
      expected_msg =
        build_function_clause_error_msg("IO.inspect/3", [123, :abc, []], [
          "def inspect(device, item, opts) when (-is_atom(device)- or -is_pid(device)-) and is_list(opts)"
        ])

      assert_error FunctionClauseError, expected_msg, fn ->
        123
        |> wrap_term()
        # credo:disable-for-next-line Credo.Check.Warning.IoInspect
        |> IO.inspect(:abc, [])
      end
    end

    test "error frame carries args" do
      device = wrap_term(123)

      top_frame =
        try do
          # credo:disable-for-next-line Credo.Check.Warning.IoInspect
          IO.inspect(device, :abc, [])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Elixir code inside io.ex, so its frame
      # location also carries the corresponding file and line, which the
      # client doesn't mirror.
      assert {IO, :inspect, [123, :abc, []], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end
  end

  describe "warn/1" do
    # The client-only test has no counterpart here, but standard_devices_test.exs in
    # test/elixir/hologram/compiler/bytecode/ checks what such a process gets on the BEAM:
    # "goes to :io.put_chars/2 once another process has the name standard_error"

    test "handles string message" do
      output =
        ExUnit.CaptureIO.capture_io(:stderr, fn ->
          assert IO.warn("my warning") == :ok
        end)

      assert output =~ "my warning"
    end

    test "handles iodata message" do
      output =
        ExUnit.CaptureIO.capture_io(:stderr, fn ->
          assert IO.warn(["hello", " ", "world"]) == :ok
        end)

      assert output =~ "hello world"
    end
  end

  describe "warn/2" do
    # The client-only tests of the name standard_error have no counterpart here, but
    # standard_devices_test.exs in test/elixir/hologram/compiler/bytecode/ checks on the BEAM what a
    # process that took the name gets, and what happens when nobody has it.

    test "handles string message" do
      output =
        ExUnit.CaptureIO.capture_io(:stderr, fn ->
          assert IO.warn("my warning", []) == :ok
        end)

      assert output =~ "my warning"
    end

    test "handles iodata message" do
      output =
        ExUnit.CaptureIO.capture_io(:stderr, fn ->
          assert IO.warn(["hello", " ", "world"], []) == :ok
        end)

      assert output =~ "hello world"
    end

    test "handles a message with code points over 255" do
      assert capture_io(:stderr, fn -> IO.warn(~c"żó", []) end) =~ "żó"
    end

    test "raises ArgumentError for invalid UTF-8" do
      expected_msg = build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn -> IO.warn(<<255>>, []) end
    end
  end

  describe "warn_once/3" do
    # The client-only test has no counterpart here, but standard_devices_test.exs in
    # test/elixir/hologram/compiler/bytecode/ checks what such a process gets on the BEAM:
    # "goes to :io.put_chars/2 once another process has the name standard_error"

    test "evaluates message function and warns" do
      output =
        ExUnit.CaptureIO.capture_io(:stderr, fn ->
          assert IO.warn_once(:my_key, fn -> "my warning" end, 0) == :ok
        end)

      assert output =~ "my warning"
    end
  end
end
