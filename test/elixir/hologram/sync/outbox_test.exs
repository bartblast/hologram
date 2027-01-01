defmodule Hologram.Sync.OutboxTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Sync.Outbox

  alias Hologram.Entity.Model
  alias Hologram.Sync.Frame
  alias Hologram.Sync.Lens
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Entity.Module30

  @cursor "g8uxAAAAZQ"
  @marker {:sync_synced, :all, nil, nil}
  @sync_tokens_digest "ffeeddccbbaa99887766554433221100"

  # The id is the one part of a chunk the outbox picks, so the chunk is compared with what the
  # frame encodes under the id it was given.
  defp event_id("event: " <> _rest = chunk) do
    [_event, "id: " <> id | _rest] = String.split(chunk, "\n")

    String.to_integer(id)
  end

  # Waits until the :DOWN of the given monitor is in this process's mailbox, without taking it.
  defp await_queued_down(ref) do
    {:messages, messages} = Process.info(self(), :messages)

    unless Enum.any?(messages, &match?({:DOWN, ^ref, :process, _pid, _reason}, &1)) do
      Process.sleep(1)
      await_queued_down(ref)
    end
  end

  # Runs the given function once the given process is blocked in a receive, so what it sends reaches
  # a wait rather than the mailbox before it. Taking answers already waiting never blocks, so only
  # the wait for room shows the process waiting. A process never seen waiting is sent nothing, and
  # the wait it never reached times out, failing the test rather than passing it the other way.
  defp when_waiting(pid, fun) do
    spawn(fn ->
      if await_waiting(pid, 1_000) == :ok, do: fun.()
    end)
  end

  defp await_waiting(_pid, 0), do: :timeout

  defp await_waiting(pid, tries) do
    if Process.info(pid, :status) == {:status, :waiting} do
      :ok
    else
      Process.sleep(1)
      await_waiting(pid, tries - 1)
    end
  end

  describe "note_log_seq/2" do
    test "notes the first seq" do
      outbox = new(self(), [])

      assert outbox.log_seq == nil
      assert note_log_seq(outbox, 0).log_seq == 0
    end

    test "notes a higher seq in place of a lower one" do
      outbox =
        self()
        |> new([])
        |> note_log_seq(7)
        |> note_log_seq(9)

      assert outbox.log_seq == 9
    end

    test "keeps a higher seq over a lower one" do
      outbox =
        self()
        |> new([])
        |> note_log_seq(9)
        |> note_log_seq(7)

      assert outbox.log_seq == 9
    end
  end

  describe "put/2" do
    test "sends a deltas message as the chunk the frame encodes, beside the session sending it" do
      deltas = [Frame.unsync_entity("abc", Module2)]

      {:ok, _outbox} =
        self()
        |> new([])
        |> put({:sync_deltas, @cursor, deltas, 7, 9})

      session = self()
      assert_receive {:sync_frame, ^session, chunk}

      id = event_id(chunk)
      assert chunk == Frame.encode_deltas_envelope(id, @cursor, deltas, 7, 9, nil, nil)
    end

    test "sends a query message as the chunk the frame encodes, beside the session sending it" do
      {:ok, _outbox} =
        self()
        |> new([])
        |> put({:sync_query, {:ready, "my_key", ["my_id"], %{}, 7}})

      session = self()
      assert_receive {:sync_frame, ^session, chunk}

      id = event_id(chunk)
      assert chunk == Frame.encode_query_envelope(id, {:ready, "my_key", ["my_id"], %{}, 7}, nil)
    end

    test "sends a session message as the chunk the frame encodes, beside the session sending it" do
      {:ok, _outbox} =
        self()
        |> new([])
        |> put({:sync_session, "my_token"})

      session = self()
      assert_receive {:sync_frame, ^session, chunk}

      id = event_id(chunk)
      assert chunk == Frame.encode_session_envelope(id, "my_token")
    end

    test "sends a synced message as the chunk the frame encodes, beside the session sending it" do
      {:ok, _outbox} =
        self()
        |> new([])
        |> put({:sync_synced, {:types, [Module2], 7}, nil, 9})

      session = self()
      assert_receive {:sync_frame, ^session, chunk}

      id = event_id(chunk)
      assert chunk == Frame.encode_synced_envelope(id, {:types, [Module2], 7}, nil, 9, nil)
    end

    test "names the digest of the sync tokens it holds in the chunks it sends" do
      outbox = %{new(self(), []) | sync_tokens_digest: @sync_tokens_digest}

      {:ok, once} = put(outbox, {:sync_deltas, @cursor, [], 7, 9})
      assert_receive {:sync_frame, _session, deltas_chunk}

      {:ok, _twice} = put(once, {:sync_synced, :all, @cursor, 9})
      assert_receive {:sync_frame, _session, synced_chunk}

      deltas_id = event_id(deltas_chunk)
      synced_id = event_id(synced_chunk)

      assert deltas_chunk ==
               Frame.encode_deltas_envelope(
                 deltas_id,
                 @cursor,
                 [],
                 7,
                 9,
                 @sync_tokens_digest,
                 nil
               )

      assert synced_chunk ==
               Frame.encode_synced_envelope(synced_id, :all, @cursor, 9, @sync_tokens_digest)
    end

    test "names how far the log went, as noted, in the deltas and held chunks it sends" do
      outbox =
        self()
        |> new([])
        |> note_log_seq(11)

      {:ok, once} = put(outbox, {:sync_deltas, @cursor, [], 7, 9})
      assert_receive {:sync_frame, _session, deltas_chunk}

      {:ok, _twice} = put(once, {:sync_query, {:held, %{}, []}})
      assert_receive {:sync_frame, _session, held_chunk}

      deltas_id = event_id(deltas_chunk)
      held_id = event_id(held_chunk)

      assert deltas_chunk == Frame.encode_deltas_envelope(deltas_id, @cursor, [], 7, 9, nil, 11)
      assert held_chunk == Frame.encode_query_envelope(held_id, {:held, %{}, []}, 11)
    end

    # What the chunks of a deltas and a held message each say the inverses reverse, both naming
    # Module30's `followers`, the inverse of its `follows`.
    defp told_inverses(opts) do
      edge = %{
        data: %{relationship: "followers", target_id: "id_2"},
        id: "id_1",
        op: :put_relationship,
        type: "Hologram.Test.Fixtures.Entity.Module30"
      }

      outbox = new(self(), opts)
      {:ok, once} = put(outbox, {:sync_deltas, @cursor, [edge], 7, 9})
      {:ok, _twice} = put(once, {:sync_query, {:held, %{}, [edge]}})

      for _message <- 1..2 do
        assert_receive {:sync_frame, _session, chunk}
        [_event, _id, "data: " <> json | _rest] = String.split(chunk, "\n")

        Jason.decode!(json)["inverses"]
      end
    end

    test "says what the inverse sets in the deltas and held chunks reverse" do
      inverses = %{
        "Hologram.Test.Fixtures.Entity.Module30" => %{
          "followers" => ["Hologram.Test.Fixtures.Entity.Module30", "follows"]
        }
      }

      assert told_inverses([]) == [inverses, inverses]
    end

    test "says what the inverse sets reverse in the names of the lens's tab" do
      {:ok, lens} =
        Lens.build(Model.empty(), [
          %{op: :rename_relationship, entity_type: Module30, from: :likes, to: :follows}
        ])

      inverses = %{
        "Hologram.Test.Fixtures.Entity.Module30" => %{
          "followers" => ["Hologram.Test.Fixtures.Entity.Module30", "likes"]
        }
      }

      assert told_inverses(lens: Lens.resolve(lens, [Module30])) == [inverses, inverses]
    end

    test "sends the message as the term it is when raw" do
      {:ok, _outbox} =
        self()
        |> new(raw: true)
        |> put({:sync_synced, :all, @cursor, nil})

      assert_receive {:sync_synced, :all, @cursor, nil}
    end

    test "sends as many as it may without an answer" do
      outbox = new(self(), max_unwritten: 2, stall_ms: 0)

      assert {:ok, once} = put(outbox, @marker)
      assert {:ok, twice} = put(once, @marker)

      assert twice.unwritten == 2
      assert_received {:sync_frame, _session, _first}
      assert_received {:sync_frame, _session, _second}
    end

    test "waits for an answer before sending past as many as it may" do
      session = self()
      {:ok, outbox} = put(new(session, max_unwritten: 1, stall_ms: 1_000), @marker)
      assert_received {:sync_frame, ^session, _first}

      when_waiting(session, fn -> send(session, :sync_written) end)

      assert {:ok, waited} = put(outbox, @marker)

      assert waited.unwritten == 1
      assert_received {:sync_frame, ^session, _second}
    end

    test "takes the answers already waiting before it counts" do
      {:ok, outbox} = put(new(self(), max_unwritten: 1, stall_ms: 0), @marker)

      send(self(), :sync_written)

      assert {:ok, answered} = put(outbox, @marker)
      assert answered.unwritten == 1
    end

    test "gives up on a client that answers nothing for as long as it may wait" do
      {:ok, outbox} = put(new(self(), max_unwritten: 1, stall_ms: 50), @marker)
      assert_received {:sync_frame, _session, _first}

      assert put(outbox, @marker) == :stalled
      refute_received {:sync_frame, _session, _second}
    end

    test "stops while it waits, when the stream asks the session to" do
      session = self()
      {:ok, outbox} = put(new(session, max_unwritten: 1, stall_ms: 1_000), @marker)
      assert_received {:sync_frame, ^session, _first}

      when_waiting(session, fn -> send(session, :sync_stop) end)

      assert put(outbox, @marker) == :stopped
      refute_received {:sync_frame, ^session, _second}
    end

    test "stops when the stream asked the session to before it was sent" do
      send(self(), :sync_stop)

      assert put(new(self(), []), @marker) == :stopped
      refute_received {:sync_frame, _session, _chunk}
    end

    test "stops while it waits, when the client goes" do
      session = self()
      client = spawn(fn -> receive(do: (:go -> :ok)) end)
      {:ok, outbox} = put(new(client, max_unwritten: 1, stall_ms: 1_000), @marker)

      when_waiting(session, fn -> send(client, :go) end)

      assert put(outbox, @marker) == :stopped
    end

    test "stops when the client went before it was sent" do
      client = spawn(fn -> receive(do: (:go -> :ok)) end)
      outbox = new(client, [])

      send(client, :go)
      await_queued_down(outbox.client_ref)

      assert put(outbox, @marker) == :stopped
    end

    test "never waits when raw" do
      outbox = new(self(), max_unwritten: 1, raw: true, stall_ms: 0)

      assert {:ok, once} = put(outbox, @marker)
      assert {:ok, _twice} = put(once, @marker)

      assert_received @marker
      assert_received @marker
    end
  end

  describe "written/1" do
    test "frees room for one more chunk" do
      {:ok, outbox} = put(new(self(), max_unwritten: 1, stall_ms: 0), @marker)

      assert {:ok, _sent} =
               outbox
               |> written()
               |> put(@marker)
    end
  end
end
