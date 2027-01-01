# Not named *_test.exs, so that mix test doesn't run it.

defmodule Hologram.Test.Fixtures.Stdlib.WaitingCases do
  use ExUnit.Case, async: true

  setup_all do
    [from_setup_all: wait_for_answer(:setup_all)]
  end

  setup context do
    send(self(), {:from_setup, context.test})
    :ets.new(:my_table, [:named_table])

    if context[:exits_in_setup] do
      spawn_link(fn -> exit(:my_setup_reason) end)
      Process.sleep(:infinity)
    end

    [from_setup: wait_for_answer(:setup), setup_pid: self()]
  end

  test "waits for a message", context do
    assert context.from_setup_all == :setup_all
    assert context.from_setup == :setup
    assert wait_for_answer(:test) == :test
  end

  test "shares the process of its setup", context do
    assert context.setup_pid == self()
    assert context.test_pid == self()
    assert :ets.info(:my_table, :owner) == self()
    assert_received {:from_setup, :"test shares the process of its setup"}
    refute_received _message
  end

  test "gets an exit signal" do
    spawn_link(fn -> exit(:my_reason) end)
    wait_for_answer(:test)
    Process.sleep(:infinity)
  end

  @tag :exits_in_setup
  test "gets an exit signal in its setup" do
    flunk("the test ran")
  end

  defp wait_for_answer(request) do
    caller = self()
    pid = spawn(fn -> receive(do: ({^caller, request} -> send(caller, {self(), request}))) end)
    send(pid, {caller, request})

    receive do
      {^pid, answer} -> answer
    end
  end
end
