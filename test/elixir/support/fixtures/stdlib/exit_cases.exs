# Not named *_test.exs, so that mix test doesn't run it.

defmodule Hologram.Test.Fixtures.Stdlib.ExitCases do
  use ExUnit.Case, async: true

  import ExUnit.CaptureIO

  # The persistent terms are the only state here that outlives a test, so a callback leaves what it did
  # in one, for the next test to read.
  @log_key {__MODULE__, :log}

  setup_all do
    on_exit(fn -> log(:setup_all) end)
    start_supervised!({Agent, fn -> :my_state end})

    :ok
  end

  setup context do
    if context[:failing_setup?] do
      on_exit(fn -> log(:failed_setup) end)
      raise ArgumentError, "my message"
    end

    on_exit(fn -> log(:setup) end)
  end

  test "registers callbacks" do
    test_pid = self()

    on_exit(fn -> log({:first, Process.alive?(test_pid)}) end)
    on_exit(fn -> log({:second, Process.alive?(test_pid)}) end)
    on_exit(:my_name, fn -> log(:replaced) end)
    on_exit(:my_name, fn -> log(:named) end)

    assert take_log() == []
  end

  test "ran them once the test had ended, latest first" do
    assert take_log() == [:named, {:second, false}, {:first, false}, :setup]
  end

  test "fails with a callback" do
    take_log()
    on_exit(fn -> log(:failed_test) end)

    flunk("my message")
  end

  test "ran the callback of the failed test" do
    assert take_log() == [:failed_test, :setup]
  end

  @tag :failing_setup?
  test "has a setup that fails" do
    flunk("the test ran")
  end

  test "ran the callback of the failed setup" do
    # The setup of the test before it ran its callback first.
    assert take_log() == [:setup, :failed_setup]
  end

  test "has a callback that raises" do
    take_log()
    on_exit(fn -> log(:after_raise) end)
    on_exit(fn -> raise ArgumentError, "my message" end)
  end

  test "ran the other callbacks after the one that raised" do
    assert take_log() == [:after_raise, :setup]
  end

  test "has a callback whose process is killed" do
    on_exit(fn -> Process.exit(self(), :kill) end)
  end

  test "fails and has a callback that raises" do
    on_exit(fn -> raise ArgumentError, "callback message" end)

    raise ArgumentError, "test message"
  end

  test "exits with a callback" do
    take_log()
    test_pid = self()
    on_exit(fn -> log({:exited, Process.alive?(test_pid)}) end)

    Process.exit(self(), :kill)
  end

  test "ran the callback of the test that exited" do
    assert take_log() == [{:exited, false}, :setup]
  end

  test "starts a supervised process" do
    take_log()
    pid = start_supervised!({Agent, fn -> :my_state end})
    on_exit(fn -> log({:supervised, Process.alive?(pid)}) end)

    assert Agent.get(pid, & &1) == :my_state
  end

  test "stopped it before the callbacks ran" do
    assert take_log() == [{:supervised, false}, :setup]
  end

  test "captures what is printed to stderr" do
    assert capture_io(:stderr, fn -> IO.write(:stderr, "my text") end) == "my text"
  end

  defp log(item), do: :persistent_term.put(@log_key, [item | :persistent_term.get(@log_key, [])])

  defp take_log do
    log = :persistent_term.get(@log_key, [])
    :persistent_term.put(@log_key, [])

    Enum.reverse(log)
  end
end
