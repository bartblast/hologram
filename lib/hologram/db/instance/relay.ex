defmodule Hologram.DB.Instance.Relay do
  @moduledoc false

  # A group leader that tells which instance a process works under (see Hologram.DB.Instance). Every
  # process takes its group leader from the one that spawned it, a plain spawn included, and nothing
  # else is inherited that way. So a process whose starter has ended, which leaves no other trace of
  # it, is still known by the relay it prints through.
  #
  # What is sent to it goes on to the real group leader unchanged, and the real one replies to the
  # process that asked.

  @doc """
  Starts a relay that passes everything on to the given group leader until the given process ends.
  It isn't linked to the caller.

  It ends with the group leader too. A process printing watches its group leader, so one printing
  through a relay gets the error it would get from the real one, rather than waiting for a reply
  nobody sends.
  """
  @spec start(pid, pid) :: pid
  def start(group_leader, lifetime) do
    spawn(fn ->
      group_leader_ref = Process.monitor(group_leader)
      lifetime_ref = Process.monitor(lifetime)

      relay(group_leader, group_leader_ref, lifetime_ref)
    end)
  end

  defp relay(group_leader, group_leader_ref, lifetime_ref) do
    receive do
      {:DOWN, ref, :process, _pid, _reason} when ref in [group_leader_ref, lifetime_ref] ->
        :ok

      message ->
        send(group_leader, message)

        relay(group_leader, group_leader_ref, lifetime_ref)
    end
  end
end
