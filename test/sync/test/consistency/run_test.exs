defmodule HologramSyncTests.Consistency.RunTest do
  # async: false - the test writes to the shared tables and reads the log.
  use HologramSyncTests.TestCase, async: false

  import HologramSyncTests.Helpers

  alias Hologram.DB.Oplog
  alias Hologram.Entity
  alias Hologram.Sync.Catchup
  alias Hologram.Sync.Cursor
  alias HologramSyncTests.Consistency.Run
  alias HologramSyncTests.Entities.Board
  alias HologramSyncTests.Entities.Card
  alias HologramSyncTests.Entities.Tag

  @digest String.duplicate("0", 32)
  @schedule [:await_synced, :cut, :await_writers, :connect]

  setup do
    truncate_tables()
    :ok
  end

  # The client came back from far behind, then its stream ended and it reconnected on its own from
  # a fresh place: the return is what it was owed a start over for.
  test "judges a client's return by the first connect after its cut, not a later reconnect" do
    behind = last_cursor()

    for index <- 0..Catchup.gap_limit(), do: create!(Tag, name: "tag #{index}")

    caught_up = last_cursor()

    events = [
      %{cursor: nil, kind: :connect},
      %{cause: :cut, kind: :closed},
      %{cursor: behind, kind: :connect},
      %{cause: :stream_end, kind: :closed},
      %{cursor: caught_up, kind: :connect}
    ]

    assert Run.missed_resync?(%{events: events, schedule: @schedule})

    resync = %{frame: "sync_resync", kind: :frame, reason: "gap_too_large"}
    told = List.insert_at(events, 3, resync)

    refute Run.missed_resync?(%{events: told, schedule: @schedule})

    # The server checks the place's digest of the sync tokens before the gap, so a start over for
    # that answers it too.
    retention = %{resync | reason: "retention"}

    refute Run.missed_resync?(%{
             events: List.insert_at(events, 3, retention),
             schedule: @schedule
           })

    # A start over told before the cut was owed to an earlier connection, and one told on a later
    # place than the return's to a client the return had already caught up.
    assert Run.missed_resync?(%{events: [resync | events], schedule: @schedule})
    assert Run.missed_resync?(%{events: List.insert_at(events, -1, resync), schedule: @schedule})
  end

  # One tab's board takes another board's name, which the server refuses, then a card title is cut
  # off between its send and its answer and goes out again once the tab is back. Both tabs, once
  # they hold everything, write the same board at once - a third one, so the batches' order doesn't
  # change their answers. Every batch is answered and checked, and the hook is gone after.
  test "runs client write batches, checks them and removes the hook" do
    [user, space, member, board_a, board_b, board_c, card] =
      Enum.map(1..7, fn _index -> Entity.generate_id() end)

    plan = %{
      clients: [
        %{
          name: "tab of u",
          schedule: [
            :await_synced,
            {:write, [{Board, board_a, "board b"}]},
            {:write_cut, [{Card, card, "cut off"}]},
            {:wait, 100},
            :connect
          ],
          user_id: user
        },
        %{name: "second tab of u", schedule: [:await_synced], user_id: user}
      ],
      pairs: %{
        clients: ["tab of u", "second tab of u"],
        schedule: [:await_synced, {:write_pair, Board, board_c, "pair a", "pair b"}]
      },
      planned: %{},
      seed: 0,
      seed_ops: [
        {:create_user, user, "u"},
        {:create_space, space, "s"},
        {:add_member, member, space, user},
        {:create_board, board_a, space, "board a", false},
        {:create_board, board_b, space, "board b", false},
        {:create_board, board_c, space, "board c", false},
        {:create_card, card, board_a, "card"}
      ],
      writers: []
    }

    outcome = Run.run(plan, base_url())

    assert %{batches: [], differences: [], failures: [], landings: [], leaks: []} = outcome

    [first, second] = Enum.map(outcome.clients, & &1.batches.batches)

    answers =
      Map.new(first, fn %{answer: answer, writes: [write]} ->
        {write["entity_id"], answer.status}
      end)

    assert answers == %{board_a => :rejected, card => :confirmed, board_c => :confirmed}

    # The cut lost a send: the title's, or the name's still in flight.
    assert Enum.any?(first, &(&1.answer.attempts >= 2))
    assert [%{answer: %{status: :confirmed}, writes: [%{"entity_id" => ^board_c}]}] = second

    batch_entries = Enum.filter(outcome.history.entries, &Map.has_key?(&1, :batch))

    assert length(batch_entries) == 3
    assert Application.get_env(:hologram, :__write_batch_before_commit__) == nil
  end

  # The cursor naming the log's last entry.
  defp last_cursor do
    {entry, _run} = Oplog.last_entry_through(Oplog.last_serial())

    entry
    |> Oplog.place()
    |> Cursor.encode(Oplog.sync_tokens_digest(), @digest, @digest, 0)
  end
end
