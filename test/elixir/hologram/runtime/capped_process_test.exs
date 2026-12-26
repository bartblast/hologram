defmodule Hologram.Runtime.CappedProcessTest do
  use Hologram.Test.BasicCase, async: true

  import ExUnit.CaptureLog
  import Hologram.Runtime.CappedProcess

  @max_bytes 8_000_000

  test "max_decode_memory/0" do
    assert max_decode_memory() == 128_000_000
  end

  describe "run/2" do
    test "returns the function's result" do
      assert run(fn -> %{a: [1, "ż"]} end, @max_bytes) == {:ok, %{a: [1, "ż"]}}
    end

    test "runs the function in another process" do
      assert {:ok, pid} = run(fn -> self() end, @max_bytes)
      assert pid != self()
    end

    test "leaves no message behind" do
      run(fn -> :ok end, @max_bytes)
      run(fn -> Enum.to_list(1..1_000_000) end, @max_bytes)

      refute_received _message
    end

    test "returns an error when the function needs more memory than the limit" do
      # A list takes 16 bytes for each integer.
      assert run(fn -> Enum.to_list(1..1_000_000) end, @max_bytes) == {:error, :memory_limit}
    end

    test "takes the limit in bytes" do
      fun = fn -> length(Enum.to_list(1..1_000_000)) end

      assert run(fun, 128_000_000) == {:ok, 1_000_000}
    end

    test "counts what the function closes over" do
      list = Enum.to_list(1..1_000_000)

      # The runtime checks the heap's size only when it collects garbage.
      fun = fn ->
        :erlang.garbage_collect()
        length(list)
      end

      assert run(fun, @max_bytes) == {:error, :memory_limit}
    end

    test "logs nothing when the function needs more memory than the limit" do
      fun = fn -> Enum.to_list(1..1_000_000) end
      log = capture_log(fn -> assert run(fun, @max_bytes) == {:error, :memory_limit} end)

      refute log =~ "heap"
    end

    test "raises what the function raises, with its stacktrace" do
      run(fn -> raise ArgumentError, "my message" end, @max_bytes)
      flunk("expected an error")
    rescue
      error in ArgumentError ->
        assert error.message == "my message"
        assert [{__MODULE__, _fun, _arity, _location} | _rest] = __STACKTRACE__
    end

    test "throws what the function throws, with its stacktrace" do
      run(fn -> throw(:my_value) end, @max_bytes)
      flunk("expected a throw")
    catch
      :throw, value ->
        assert value == :my_value
        assert [{__MODULE__, _fun, _arity, _location} | _rest] = __STACKTRACE__
    end

    test "exits with what the function exits with, with its stacktrace" do
      run(fn -> exit(:my_reason) end, @max_bytes)
      flunk("expected an exit")
    catch
      :exit, reason ->
        assert reason == :my_reason
        assert [{__MODULE__, _fun, _arity, _location} | _rest] = __STACKTRACE__
    end

    test "doesn't take the function's own :killed exit for the memory limit" do
      assert catch_exit(run(fn -> exit(:killed) end, @max_bytes)) == :killed
    end
  end
end
