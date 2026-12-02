defmodule Hologram.TestClaimProcessTest do
  # Hologram.Test.claim_process/1. The case templates' own tests cover it in their tests.
  #
  # async: false - the store is one for the whole VM.
  use Hologram.Test.BasicCase, async: false

  import Hologram.Test, only: [claim_process: 1]

  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.MisuseError

  @name __MODULE__.Agent

  setup do
    start_supervised!(Store)

    :ok
  end

  defp lease(_context) do
    instance = Instance.new("my_db")
    Store.put_owner(self(), instance)

    [instance: instance]
  end

  # Leases a new instance to a process other than the test's, which runs until the test ends.
  defp lease_to_other! do
    instance = Instance.new("other_db")
    owner = start_unowned!()
    Store.put_owner(owner, instance)

    {instance, owner}
  end

  defp own_message(agent) do
    "the process #{inspect(agent)} can't be claimed: it's one of Hologram's own or was started for a test that has ended"
  end

  defp put_current(agent, instance) do
    Agent.update(agent, fn _state -> Instance.put_current(instance) end)
  end

  # Starts an agent of no test: what started it has ended, and it prints through the node's own group
  # leader.
  defp start_unowned!(opts \\ []) do
    test_pid = self()

    {starter, ref} =
      spawn_monitor(fn ->
        Process.group_leader(self(), Process.whereis(:user))
        {:ok, agent} = Agent.start(fn -> nil end, opts)
        send(test_pid, {:agent, agent})
      end)

    assert_receive {:DOWN, ^ref, :process, ^starter, :normal}
    assert_receive {:agent, agent}
    on_exit(fn -> Process.exit(agent, :kill) end)

    agent
  end

  defp taken_message(agent) do
    "the process #{inspect(agent)} is claimed by another running test or belongs to it. Tests that claim one process can't run at the same time, so they need async: false."
  end

  describe "claim_process/1" do
    setup :lease

    test "has a process use the test's instance", %{instance: instance} do
      agent = start_unowned!()

      assert claim_process(agent) == :ok
      assert Agent.get(agent, fn _state -> Instance.current!() end) == instance
    end

    test "takes the name of a process", %{instance: instance} do
      start_unowned!(name: @name)

      assert claim_process(@name) == :ok
      assert Agent.get(@name, fn _state -> Instance.current!() end) == instance
    end

    test "can be called again" do
      agent = start_unowned!()

      assert claim_process(agent) == :ok
      assert claim_process(agent) == :ok
    end

    test "can be called in a process of the test", %{instance: instance} do
      agent = start_unowned!()
      task = Task.async(fn -> claim_process(agent) end)

      assert Task.await(task) == :ok
      assert Agent.get(agent, fn _state -> Instance.current!() end) == instance
    end

    test "returns :ok for a process of the test", %{instance: instance} do
      agent = start_supervised!({Agent, fn -> nil end})

      assert claim_process(agent) == :ok
      assert Agent.get(agent, fn _state -> Instance.current!() end) == instance
      assert claim_process(agent) == :ok
    end

    test "has a process use the test's instance once the test that had it has ended", %{
      instance: instance
    } do
      agent = start_unowned!()
      {other, _owner} = lease_to_other!()
      Store.claim(agent, other)
      Store.end_lease(other)

      assert claim_process(agent) == :ok
      assert Agent.get(agent, fn _state -> Instance.current!() end) == instance
    end

    test "raises when another running test has claimed the process" do
      agent = start_unowned!()
      {other, _owner} = lease_to_other!()
      Store.claim(agent, other)

      assert_error MisuseError, taken_message(agent), fn -> claim_process(agent) end
      assert Agent.get(agent, fn _state -> Instance.current!() end) == other
    end

    test "raises for the process of another running test" do
      {other, owner} = lease_to_other!()

      assert_error MisuseError, taken_message(owner), fn -> claim_process(owner) end
      assert Agent.get(owner, fn _state -> Instance.current!() end) == other
    end

    test "raises for a process another running test's instance is put in" do
      agent = start_unowned!()
      {other, _owner} = lease_to_other!()
      put_current(agent, other)

      assert_error MisuseError, taken_message(agent), fn -> claim_process(agent) end
    end

    test "raises for a process an ended test's instance is put in" do
      agent = start_unowned!()
      {other, _owner} = lease_to_other!()
      put_current(agent, other)
      Store.end_lease(other)

      assert_error MisuseError, own_message(agent), fn -> claim_process(agent) end
      assert Store.claimed(agent) == nil
    end

    test "raises for a process the default instance is put in" do
      agent = start_unowned!()
      put_current(agent, Instance.default())

      assert_error MisuseError, own_message(agent), fn -> claim_process(agent) end
      assert Store.claimed(agent) == nil
      assert Agent.get(agent, fn _state -> Instance.current!() end) == Instance.default()
    end

    test "raises when no process has the name" do
      expected_msg =
        "no process of this node runs by #{inspect(@name)}, so it can't be claimed"

      assert_error MisuseError, expected_msg, fn -> claim_process(@name) end
    end

    test "raises when the process has ended" do
      agent = start_unowned!()
      Agent.stop(agent)

      expected_msg =
        "no process of this node runs by #{inspect(agent)}, so it can't be claimed"

      assert_error MisuseError, expected_msg, fn -> claim_process(agent) end
    end

    test "raises once the test has ended", %{instance: instance} do
      agent = start_unowned!()
      Store.end_lease(instance)

      expected_msg =
        "the test this process was started for or worked for has ended, and its database with it. Wait for the process in the test, or start it with start_supervised!/1, so that it ends with the test."

      assert_error MisuseError, expected_msg, fn -> claim_process(agent) end
    end
  end

  describe "claim_process/1, outside a test that has an instance" do
    test "raises" do
      expected_msg =
        "claim_process/1 works only in a test that uses Hologram.Test.DatabaseCase or Hologram.Test.E2ECase."

      assert_error MisuseError, expected_msg, fn -> claim_process(self()) end
    end

    test "has a process use the shared instance" do
      instance = Instance.new("my_db")
      agent = start_unowned!()
      Store.put_shared(instance)

      assert claim_process(agent) == :ok
      assert Store.claimed(agent) == instance
    end
  end
end
