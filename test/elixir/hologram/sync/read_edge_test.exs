defmodule Hologram.Sync.ReadEdgeTest do
  # Grouped with Hologram.Sync.DispatcherTest, which starts a read edge of its own. Both start it
  # under the module's own registered name, which is one name for the whole node - overlapping,
  # the second gets {:error, {:already_started, _pid}}. A group keeps them off each other while
  # both stay async.
  use Hologram.Test.BasicCase, async: true, group: :sync_read_edge

  import Hologram.Sync.ReadEdge

  alias Hologram.Sync.ReadEdge

  @sync_tokens_digest "00112233445566778899aabbccddeeff"

  @run "00112233445566778899aabbccddeeff/1700000000000000"

  defp start_read_edge! do
    start_supervised!(ReadEdge)
  end

  describe "final/1" do
    test "remembers no place published as final before the first one" do
      assert final(start_read_edge!()) == nil
    end
  end

  describe "put_final/2" do
    test "records the place published as final, with the run it was found in" do
      read_edge = start_read_edge!()

      :ok = put_final(read_edge, {{4_216, 801, 1_700_000_000_000_000}, @run})

      assert final(read_edge) == {{4_216, 801, 1_700_000_000_000_000}, @run}
    end

    test "keeps only the place put last" do
      read_edge = start_read_edge!()

      :ok = put_final(read_edge, {{4_216, 801, 1_700_000_000_000_000}, @run})
      :ok = put_final(read_edge, {{4_217, 802, 1_700_000_000_000_001}, nil})

      assert final(read_edge) == {{4_217, 802, 1_700_000_000_000_001}, nil}
    end

    test "leaves the edge as it is" do
      read_edge = start_read_edge!()

      :ok = put(read_edge, {{4_216, 801, 1_700_000_000_000_000}, @sync_tokens_digest})
      :ok = put_final(read_edge, {{4_217, 802, 1_700_000_000_000_001}, @run})

      assert get(read_edge) == {{4_216, 801, 1_700_000_000_000_000}, @sync_tokens_digest}
    end
  end

  describe "get/1" do
    test "remembers nothing before the first round" do
      assert get(start_read_edge!()) == nil
    end
  end

  describe "put/2" do
    test "records the place the log has been read up to, with its digest of the sync tokens" do
      read_edge = start_read_edge!()

      :ok = put(read_edge, {{4_216, 801, 1_700_000_000_000_000}, @sync_tokens_digest})

      assert get(read_edge) == {{4_216, 801, 1_700_000_000_000_000}, @sync_tokens_digest}
    end

    test "keeps only where reading got to last" do
      read_edge = start_read_edge!()

      :ok = put(read_edge, {{4_216, 801, 1_700_000_000_000_000}, @sync_tokens_digest})
      :ok = put(read_edge, {{4_217, 802, 1_700_000_000_000_001}, @sync_tokens_digest})

      assert get(read_edge) == {{4_217, 802, 1_700_000_000_000_001}, @sync_tokens_digest}
    end

    test "forgets the place once what was read is found lost" do
      read_edge = start_read_edge!()

      :ok = put(read_edge, {{4_216, 801, 1_700_000_000_000_000}, @sync_tokens_digest})
      :ok = put(read_edge, nil)

      assert get(read_edge) == nil
    end

    test "leaves the place published as final as it is" do
      read_edge = start_read_edge!()

      :ok = put_final(read_edge, {{4_217, 802, 1_700_000_000_000_001}, @run})
      :ok = put(read_edge, {{4_216, 801, 1_700_000_000_000_000}, @sync_tokens_digest})
      :ok = put(read_edge, nil)

      assert final(read_edge) == {{4_217, 802, 1_700_000_000_000_001}, @run}
    end
  end

  describe "lose/2" do
    test "forgets the place and notes the recovery with the digest the loss was found under" do
      read_edge = start_read_edge!()

      :ok = put(read_edge, {{4_216, 801, 1_700_000_000_000_000}, @sync_tokens_digest})
      :ok = lose(read_edge, @sync_tokens_digest)

      assert get(read_edge) == nil
      assert recovery(read_edge) == {:recovering, @sync_tokens_digest}
    end

    test "forgets the place published as final" do
      read_edge = start_read_edge!()

      :ok = put_final(read_edge, {{4_216, 801, 1_700_000_000_000_000}, @run})
      :ok = lose(read_edge, @sync_tokens_digest)

      assert final(read_edge) == nil
    end

    test "notes a recovery with no digest to change when it had changed already" do
      read_edge = start_read_edge!()

      :ok = lose(read_edge, nil)

      assert recovery(read_edge) == {:recovering, nil}
    end
  end

  describe "recovered/1" do
    test "takes the recovery away and keeps the place put since" do
      read_edge = start_read_edge!()

      :ok = lose(read_edge, @sync_tokens_digest)
      :ok = put(read_edge, {{4_217, 802, 1_700_000_000_000_001}, @sync_tokens_digest})
      :ok = recovered(read_edge)

      assert recovery(read_edge) == nil
      assert get(read_edge) == {{4_217, 802, 1_700_000_000_000_001}, @sync_tokens_digest}
    end

    test "keeps the place published as final put since" do
      read_edge = start_read_edge!()

      :ok = lose(read_edge, @sync_tokens_digest)
      :ok = put_final(read_edge, {{4_217, 802, 1_700_000_000_000_001}, @run})
      :ok = recovered(read_edge)

      assert final(read_edge) == {{4_217, 802, 1_700_000_000_000_001}, @run}
    end
  end

  describe "recovery/1" do
    test "has no recovery under way before the first loss" do
      assert recovery(start_read_edge!()) == nil
    end
  end

  # The name a dispatcher is handed to resume from is the module's own, so registering under it is
  # what makes the holder findable rather than a convenience.
  describe "start_link/1" do
    test "answers to the module's own name" do
      read_edge = start_read_edge!()

      assert Process.whereis(ReadEdge) == read_edge
    end
  end
end
