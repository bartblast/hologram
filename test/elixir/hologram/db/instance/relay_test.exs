defmodule Hologram.DB.Instance.RelayTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.DB.Instance.Relay

  # A process that does nothing until it's stopped.
  defp start_lifetime! do
    start_supervised!({Agent, fn -> nil end}, id: :lifetime)
  end

  describe "start/2" do
    test "passes what is printed on to the group leader, which answers the printing process" do
      {:ok, group_leader} = StringIO.open("typed\n")
      relay = start(group_leader, start_lifetime!())

      assert IO.write(relay, "printed") == :ok
      assert IO.gets(relay, "") == "typed\n"
      assert StringIO.contents(group_leader) == {"", "printed"}
    end

    test "serves as the group leader of a process" do
      {:ok, group_leader} = StringIO.open("")
      relay = start(group_leader, start_lifetime!())

      task =
        Task.async(fn ->
          Process.group_leader(self(), relay)

          IO.write("printed")
        end)

      assert Task.await(task) == :ok
      assert StringIO.flush(group_leader) == "printed"
    end

    test "passes on any other message unchanged" do
      relay = start(self(), start_lifetime!())

      send(relay, {:any, :message})

      assert_receive {:any, :message}
    end

    test "isn't linked to the caller" do
      relay = start(self(), start_lifetime!())

      {:links, links} = Process.info(self(), :links)

      refute relay in links
    end

    test "ends when the given process ends" do
      relay = start(self(), start_lifetime!())
      ref = Process.monitor(relay)

      stop_supervised!(:lifetime)

      assert_receive {:DOWN, ^ref, :process, ^relay, :normal}
    end

    # A process printing would otherwise wait for a reply nobody sends.
    test "ends when the group leader ends" do
      {:ok, group_leader} = StringIO.open("")
      relay = start(group_leader, start_lifetime!())
      ref = Process.monitor(relay)

      StringIO.close(group_leader)

      assert_receive {:DOWN, ^ref, :process, ^relay, :normal}
      assert_raise ErlangError, fn -> IO.write(relay, "printed") end
    end
  end
end
