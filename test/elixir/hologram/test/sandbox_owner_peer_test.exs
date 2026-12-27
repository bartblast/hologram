defmodule Hologram.Test.SandboxOwnerPeerTest do
  # Not async: the test boots a VM of its own, which can time out while other tests load the machine.
  use Hologram.Test.BasicCase, async: false

  @moduletag :database

  describe "start!/1" do
    # In a VM of its own, since +T 9 (modified timing) applies to the whole VM. It schedules a process
    # out right after it spawns another, so the owner is dead before start!/1 goes on.
    #
    # The boot and the two calls can take up to 105 seconds, more than the default 60 a test has.
    @tag timeout: 120_000
    test "raises the owner's own exit reason when the owner dies at once" do
      # The default 15 seconds to boot can run out on a busy Windows CI runner.
      {:ok, peer, _node} =
        :peer.start_link(%{
          args: [~c"+T", ~c"9" | Enum.flat_map(:code.get_path(), &[~c"-pa", &1])],
          connection: :standard_io,
          wait_boot: 45_000
        })

      start_in_peer = fn ->
        :peer.call(
          peer,
          Hologram.Test.SandboxOwner,
          :start!,
          [:sandbox_owner_test_no_such_pool],
          :timer.seconds(30)
        )
      end

      # The first call loads modules, which can keep the owner alive long enough to be monitored.
      assert_raise RuntimeError, start_in_peer

      assert_raise RuntimeError,
                   ~r/^sandbox owner process crashed during checkout: .*sandbox_owner_test_no_such_pool/,
                   start_in_peer

      :peer.stop(peer)
    end
  end
end
