defmodule Hologram.Sync.GateTest do
  use Hologram.Test.BasicCase, async: false

  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.MisuseError
  alias Hologram.Sync.Gate

  setup do
    wait_for_process_cleanup(Gate)
    start_supervised!({Gate, limit: 2})

    :ok
  end

  # A process asking the gate in, which reports to the test when it is let in and leaves or ends
  # when told.
  defp asker(name) do
    test_pid = self()

    pid =
      spawn(fn ->
        Gate.ask()
        send(test_pid, {:asked, name})

        receive do
          {:gate, :open} -> send(test_pid, {:open, name})
        end

        receive do
          :leave -> Gate.leave()
        end

        Process.sleep(:infinity)
      end)

    # Unlinked, so it would outlive the test.
    on_exit(fn -> Process.exit(pid, :kill) end)

    # The ask is a cast sent before the asker reports it, so once the gate has handled what reached
    # it, one asked after another reaches the gate after it.
    assert_receive {:asked, ^name}
    :sys.get_state(Gate)

    pid
  end

  describe "ask/1" do
    test "lets in as many at once as its limit" do
      asker(:first)
      asker(:second)
      asker(:third)

      assert_receive {:open, :first}
      assert_receive {:open, :second}
      refute_receive {:open, :third}, 100
    end

    test "lets in as many at once as catchups_at_once/0 answers when started with no limit" do
      stop_supervised!(Gate)
      start_supervised!(Gate)

      for name <- [:first, :second, :third, :fourth, :fifth], do: asker(name)

      for name <- [:first, :second, :third, :fourth], do: assert_receive({:open, ^name})
      refute_receive {:open, :fifth}, 100
    end

    test "lets the next one in, in the order they asked, when one leaves" do
      first = asker(:first)
      asker(:second)
      asker(:third)
      asker(:fourth)

      assert_receive {:open, :first}
      assert_receive {:open, :second}

      send(first, :leave)

      assert_receive {:open, :third}
      refute_receive {:open, :fourth}, 100
    end

    test "lets the next one in when one let in ends" do
      first = asker(:first)
      asker(:second)
      asker(:third)

      assert_receive {:open, :second}

      Process.exit(first, :kill)

      assert_receive {:open, :third}
    end

    test "passes over one that ended while it waited" do
      first = asker(:first)
      asker(:second)
      waiting = asker(:waiting)
      asker(:fourth)

      Process.exit(waiting, :kill)

      # The gate hears of the end from the runtime, so it is waited for rather than raced.
      wait_until(fn -> MapSet.size(:sys.get_state(Gate).waiting) == 1 end)

      send(first, :leave)

      assert_receive {:open, :fourth}
      refute waiting in Map.keys(:sys.get_state(Gate).holders)
    end

    test "tells the asker when the gate goes" do
      ref = Gate.ask()

      stop_supervised!(Gate)

      assert_receive {:DOWN, ^ref, :process, _gate, _reason}
    end

    test "tells the asker when no gate runs" do
      stop_supervised!(Gate)

      ref = Gate.ask()

      assert_receive {:DOWN, ^ref, :process, _gate, :noproc}
    end

    test "asks the gate of the asker's instance" do
      start_supervised!(Store)
      instance = Instance.new("my_db")
      gate = start_supervised!({Gate, name: instance.gate, limit: 1}, id: :instance_gate)
      Instance.put_current(instance)

      Gate.ask()

      assert_receive {:gate, :open}
      assert Map.keys(:sys.get_state(gate).holders) == [self()]
      assert :sys.get_state(Gate).holders == %{}
    end

    test "tells the asker when the gate of its instance goes" do
      start_supervised!(Store)
      instance = Instance.new("my_db")
      start_supervised!({Gate, name: instance.gate}, id: :instance_gate)
      Instance.put_current(instance)

      ref = Gate.ask()
      stop_supervised!(:instance_gate)

      assert_receive {:DOWN, ^ref, :process, _gate, :shutdown}
    end

    test "tells the asker when no gate of its instance runs" do
      start_supervised!(Store)
      instance = Instance.new("my_db")
      Instance.put_current(instance)

      ref = Gate.ask()

      assert_receive {:DOWN, ^ref, :process, _gate, :noproc}
    end

    test "raises in a process of no test while such processes are refused" do
      start_supervised!(Store)
      Store.refuse_unowned()

      assert_raise MisuseError, ~r/belongs to no test/, fn -> Gate.ask() end
    end
  end

  describe "catchups_at_once/0" do
    test "answers 4" do
      assert Gate.catchups_at_once() == 4
    end
  end

  describe "leave/1" do
    test "passes over one the gate never let in" do
      Gate.leave()

      assert :sys.get_state(Gate).holders == %{}
    end

    test "leaves the gate of the caller's instance" do
      start_supervised!(Store)
      instance = Instance.new("my_db")
      gate = start_supervised!({Gate, name: instance.gate, limit: 1}, id: :instance_gate)
      Instance.put_current(instance)

      Gate.ask()
      assert_receive {:gate, :open}

      assert Gate.leave() == :ok
      assert :sys.get_state(gate).holders == %{}
    end

    test "does nothing when no gate of the caller's instance runs" do
      start_supervised!(Store)
      instance = Instance.new("my_db")
      Instance.put_current(instance)

      assert Gate.leave() == :ok
    end

    test "raises in a process of no test while such processes are refused" do
      start_supervised!(Store)
      Store.refuse_unowned()

      assert_raise MisuseError, ~r/belongs to no test/, fn -> Gate.leave() end
    end
  end
end
