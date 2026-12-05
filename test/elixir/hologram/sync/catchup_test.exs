defmodule Hologram.Sync.CatchupTest do
  use Hologram.Test.FixtureDatabaseCase, async: true

  import Hologram.Sync.Catchup

  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.ModelHistory
  alias Hologram.DB.Oplog
  alias Hologram.Entity.Model
  alias Hologram.Sync.Catchup
  alias Hologram.Sync.Cursor

  @entity_id "02y1zRviSAYGVwSyzxs4q7"
  # No recorded model has it.
  @other_model_id 0

  @policy_digest "0123456789abcdef0123456789abcdef"
  @types_digest "00112233445566778899aabbccddeeff"
  @other_sync_tokens_digest "ffeeddccbbaa99887766554433221100"

  defp cursor(
         place,
         policy_digest \\ @policy_digest,
         types_digest \\ @types_digest,
         rebuild_seq \\ 0
       ) do
    Cursor.encode(place, Oplog.sync_tokens_digest(), policy_digest, types_digest, rebuild_seq)
  end

  defp current_model_id, do: ModelHistory.model_id(Model.digest())

  defp delete_model_row do
    {:ok, %Postgrex.Result{num_rows: 1}} =
      Connection.query(~s|DELETE FROM "hologram_system"."data_model" WHERE "digest" = $1|, [
        ModelHistory.encode_digest(Model.digest())
      ])
  end

  # One statement rather than thousands of round trips: the oversized-gap case needs more effects
  # than the cap allows, and seeding those one at a time would dominate the suite.
  defp seed_many(count) do
    statement = """
    INSERT INTO "hologram_system"."oplog" ("op", "entity_type", "entity_id", "transaction_id", "data_model_id", "authority", "written_at", "server_written_at")
    SELECT 'delete', 'Hologram.Test.Fixtures.Entity.Module2', $1, (200 + i)::text::xid8, $2, 'framework', now(), now()
    FROM generate_series(1, $3) AS i
    RETURNING "seq", "transaction_id", "server_written_at"
    """

    params = [Codec.encode(@entity_id, :id), current_model_id(), count]

    {:ok, %Postgrex.Result{rows: rows}} = Connection.query(statement, params)

    rows
    |> Enum.map(fn [seq, transaction_id, server_written_at] ->
      Oplog.place(%{
        seq: seq,
        server_written_at: server_written_at,
        transaction_id: transaction_id
      })
    end)
    |> Enum.sort()
  end

  # What a crash or a promoted standby does to the sync token renewed on write loss. Either can lose
  # commits the client holds although its entry is still in the log.
  defp crash_server do
    {:ok, _result} =
      Connection.query(
        ~s|UPDATE "hologram_system"."sync_token_renewed_on_write_loss" SET "value" = gen_random_uuid()|
      )

    :ok
  end

  # What retention does to an entry the log has kept long enough.
  defp prune({seq, _transaction_id, _server_written_at}) do
    {:ok, _result} =
      Connection.query(~s|DELETE FROM "hologram_system"."oplog" WHERE "seq" = $1|, [seq])

    :ok
  end

  defp seed(transaction_id, data_model_id \\ current_model_id()) do
    %{
      data_model_id: data_model_id,
      entity_id: @entity_id,
      transaction_id: transaction_id
    }
    |> insert_oplog_row()
    |> Oplog.place()
  end

  describe "check/4" do
    test "lets a client that missed what fits in a replay resume" do
      place = seed(200)
      seed(201)

      assert check(cursor(place), @policy_digest, @types_digest, 0) == :ok
    end

    test "lets a client placed before the first entry resume" do
      seed(200)

      assert check(cursor({0, 0, 0}), @policy_digest, @types_digest, 0) == :ok
    end

    test "sends everything again to a client whose place cannot be read" do
      assert check("not a cursor", @policy_digest, @types_digest, 0) == {:full_resync, :cursor}
    end

    test "sends everything again to a client judged under other rules" do
      place = seed(200)

      cursor = cursor(place, "fedcba9876543210fedcba9876543210")

      assert check(cursor, @policy_digest, @types_digest, 0) == {:full_resync, :policy_digest}
    end

    test "sends everything again to a client filled with other types" do
      place = seed(200)

      cursor = cursor(place, @policy_digest, "ffeeddccbbaa99887766554433221100")

      assert check(cursor, @policy_digest, @types_digest, 0) == {:full_resync, :synced_types}
    end

    # A dropped database claimed again starts its serials over, so the same place names other
    # entries there.
    test "sends everything again to a client placed under another digest of the sync tokens" do
      place = seed(200)

      cursor = Cursor.encode(place, @other_sync_tokens_digest, @policy_digest, @types_digest, 0)

      assert check(cursor, @policy_digest, @types_digest, 0) == {:full_resync, :retention}
    end

    test "sends everything again to a client placed before the server crashed" do
      cursor = cursor(seed(200))
      :ok = crash_server()

      assert check(cursor, @policy_digest, @types_digest, 0) == {:full_resync, :retention}
    end

    test "sends everything again while the sync token renewed on write loss is missing" do
      cursor = cursor(seed(200))

      {:ok, _result} =
        Connection.query(~s|DELETE FROM "hologram_system"."sync_token_renewed_on_write_loss"|)

      assert check(cursor, @policy_digest, @types_digest, 0) == {:full_resync, :retention}
    end

    test "sends everything again when the log no longer holds the client's entry" do
      place = seed(200)
      seed(201)
      prune(place)

      assert check(cursor(place), @policy_digest, @types_digest, 0) == {:full_resync, :retention}
    end

    # What a server that lost the commit of the client's entry leaves at its seq.
    test "sends everything again when another entry is at the client's seq" do
      {seq, transaction_id, server_written_at} = seed(200)

      assert check(
               cursor({seq, transaction_id + 1, server_written_at}),
               @policy_digest,
               @types_digest,
               0
             ) ==
               {:full_resync, :retention}
    end

    test "sends everything again when the gap is too big to be worth replaying" do
      [place | _rest] = seed_many(Catchup.gap_limit() + 2)

      assert check(cursor(place), @policy_digest, @types_digest, 0) ==
               {:full_resync, :gap_too_large}
    end

    test "sends everything again when the gap spans a change of model" do
      place = seed(200)
      seed(201, @other_model_id)

      assert check(cursor(place), @policy_digest, @types_digest, 0) ==
               {:full_resync, :data_model_digest}
    end

    test "lets a client that missed nothing resume when the current model isn't recorded" do
      place = seed(200)
      delete_model_row()

      assert check(cursor(place), @policy_digest, @types_digest, 0) == :ok
    end

    test "sends everything again to a client behind the rebuild" do
      cursor = cursor(seed(200), @policy_digest, @types_digest, 2)

      assert check(cursor, @policy_digest, @types_digest, 3) == {:full_resync, :rebuild}
    end

    test "lets a client resume from a place of the same rebuild" do
      cursor = cursor(seed(200), @policy_digest, @types_digest, 3)

      assert check(cursor, @policy_digest, @types_digest, 3) == :ok
    end

    # A node that booted after this one can have started a rebuild this one doesn't know of.
    test "lets a client resume from a place of a later rebuild" do
      cursor = cursor(seed(200), @policy_digest, @types_digest, 4)

      assert check(cursor, @policy_digest, @types_digest, 3) == :ok
    end

    # The browser told of a rebuild lets go of all it would for the rules.
    test "asks about the rebuild before the rules" do
      cursor = cursor(seed(200), "fedcba9876543210fedcba9876543210", @types_digest, 2)

      assert check(cursor, @policy_digest, @types_digest, 3) == {:full_resync, :rebuild}
    end

    test "asks about the rebuild before whether the log still holds the place" do
      place = seed(200)
      cursor = cursor(place, @policy_digest, @types_digest, 2)
      prune(place)

      assert check(cursor, @policy_digest, @types_digest, 3) == {:full_resync, :rebuild}
    end

    test "answers a place that cannot be read ahead of the rebuild" do
      assert check("not a cursor", @policy_digest, @types_digest, 3) == {:full_resync, :cursor}
    end
  end

  describe "gap/5" do
    test "returns the effects written since the client was last told" do
      place = seed(200)
      seed(201)

      assert {:ok, [effect]} = gap(cursor(place), nil, @policy_digest, @types_digest, 0)
      assert effect.transaction_id == 201
    end

    test "returns nothing to replay for a client that missed nothing" do
      place = seed(200)

      assert gap(cursor(place), nil, @policy_digest, @types_digest, 0) == {:ok, []}
    end

    # Serials go out as saves write, so a later transaction's entry can sit below an earlier one's.
    test "returns the effects above the client's seq, whatever their transactions" do
      place = seed(201)
      seed(200)

      assert {:ok, [effect]} = gap(cursor(place), nil, @policy_digest, @types_digest, 0)
      assert effect.transaction_id == 200
    end

    test "returns every effect to a client placed before the first entry" do
      seed(200)
      seed(201)

      assert {:ok, [first, second]} =
               gap(cursor({0, 0, 0}), nil, @policy_digest, @types_digest, 0)

      assert {first.transaction_id, second.transaction_id} == {200, 201}
    end

    test "sends everything again to a client whose place cannot be read" do
      seed(200)

      assert gap("not a cursor", nil, @policy_digest, @types_digest, 0) == {:full_resync, :cursor}
    end

    test "sends everything again to a client that named no place at all" do
      seed(200)

      assert gap(nil, nil, @policy_digest, @types_digest, 0) == {:full_resync, :cursor}
    end

    # A place beyond what the log's columns hold used to reach the driver and raise there, on a
    # connection that had already answered 200 - so the client got an opened-then-dead stream and
    # came back with the same forged place.
    test "sends everything again to a client whose place no row could carry" do
      seed(200)

      forged =
        "99999999999999999999999.0.0.#{Oplog.sync_tokens_digest()}.#{@policy_digest}.#{@types_digest}"

      assert gap(forged, nil, @policy_digest, @types_digest, 0) == {:full_resync, :cursor}
    end

    # A deploy that changes who may read a row moves no row, so only the place's own record of the
    # rules says what the client holds was decided by others - even when nothing moved since.
    test "sends everything again to a client judged under other rules" do
      place = seed(200)

      cursor = cursor(place, "fedcba9876543210fedcba9876543210")

      assert gap(cursor, nil, @policy_digest, @types_digest, 0) == {:full_resync, :policy_digest}
    end

    # A deploy that starts syncing a type moves no row of it either, so only the place's own record
    # of the types says the client holds none of it.
    test "sends everything again to a client filled with other types" do
      place = seed(200)

      cursor = cursor(place, @policy_digest, "ffeeddccbbaa99887766554433221100")

      assert gap(cursor, nil, @policy_digest, @types_digest, 0) == {:full_resync, :synced_types}
    end

    # The rules are asked about first, so a client judged under other rules and filled with other
    # types is told the rules changed.
    test "sends everything again under other rules before asking about the types" do
      place = seed(200)

      cursor =
        cursor(place, "fedcba9876543210fedcba9876543210", "ffeeddccbbaa99887766554433221100")

      assert gap(cursor, nil, @policy_digest, @types_digest, 0) == {:full_resync, :policy_digest}
    end

    # Asked before the log is, so a client judged under other rules is not first told its place is
    # out of reach - both send everything again, but only one says why.
    test "sends everything again under other rules even when the log no longer holds the place" do
      {seq, transaction_id, server_written_at} = seed(200)

      cursor =
        cursor({seq + 1, transaction_id, server_written_at}, "fedcba9876543210fedcba9876543210")

      assert gap(cursor, nil, @policy_digest, @types_digest, 0) == {:full_resync, :policy_digest}
    end

    test "sends everything again to a client placed under another digest of the sync tokens" do
      place = seed(200)

      cursor = Cursor.encode(place, @other_sync_tokens_digest, @policy_digest, @types_digest, 0)

      assert gap(cursor, nil, @policy_digest, @types_digest, 0) == {:full_resync, :retention}
    end

    test "sends everything again to a client placed before the server crashed" do
      cursor = cursor(seed(200))
      :ok = crash_server()

      assert gap(cursor, nil, @policy_digest, @types_digest, 0) == {:full_resync, :retention}
    end

    test "sends everything again when the log no longer holds the client's entry" do
      place = seed(200)
      seed(201)
      prune(place)

      assert gap(cursor(place), nil, @policy_digest, @types_digest, 0) ==
               {:full_resync, :retention}
    end

    # What a server that lost the commit of the client's entry leaves at its seq: the serials above
    # what it kept went to other saves, so the client's place says nothing of what it holds.
    test "sends everything again when another entry is at the client's seq" do
      {seq, transaction_id, server_written_at} = seed(200)

      assert gap(
               cursor({seq, transaction_id, server_written_at + 1}),
               nil,
               @policy_digest,
               @types_digest,
               0
             ) ==
               {:full_resync, :retention}
    end

    # The door that keeps a returning client from killing its own connection: the gap is read on the
    # connection process, which is killed at a million words, and a typical effect measures 69 of
    # them. Without a cap a client back from a long absence would breach it, be disconnected, and
    # reconnect with the same cursor to do it again - a loop it never escapes. The cap is 5,000, and
    # this seeds past it rather than restating the number.
    test "sends everything again when the gap is too big to be worth replaying" do
      # One past the cap AFTER the cursor, which consumes the first row seeded.
      [place | _rest] = seed_many(Catchup.gap_limit() + 2)

      assert gap(cursor(place), nil, @policy_digest, @types_digest, 0) ==
               {:full_resync, :gap_too_large}
    end

    test "replays a gap that fits" do
      [place | _rest] = seed_many(3)

      assert {:ok, effects} = gap(cursor(place), nil, @policy_digest, @types_digest, 0)
      assert length(effects) == 2
    end

    test "sends everything again when the gap spans a change of model" do
      place = seed(200)
      seed(201)
      seed(202, @other_model_id)

      # The gap is refused WHOLE, not up to the deploy: a replay stopping short would leave the
      # client holding rows of one model and a place that says it holds rows of both.
      assert gap(cursor(place), nil, @policy_digest, @types_digest, 0) ==
               {:full_resync, :data_model_digest}
    end

    test "sends everything again when the current model isn't recorded" do
      place = seed(200)
      seed(201)
      delete_model_row()

      assert gap(cursor(place), nil, @policy_digest, @types_digest, 0) ==
               {:full_resync, :data_model_digest}
    end

    test "returns an empty gap when the current model isn't recorded" do
      place = seed(200)
      delete_model_row()

      assert gap(cursor(place), nil, @policy_digest, @types_digest, 0) == {:ok, []}
    end

    test "replays a gap whose effects were all written under the current model" do
      seed(199, @other_model_id)
      place = seed(200)
      seed(201)

      # The effect from before the client's place is of another model and is none of its business:
      # what it was away for is what comes after.
      assert {:ok, [effect]} = gap(cursor(place), nil, @policy_digest, @types_digest, 0)
      assert effect.transaction_id == 201
    end

    test "sends everything again to a client behind the rebuild" do
      cursor = cursor(seed(200), @policy_digest, @types_digest, 2)

      assert gap(cursor, nil, @policy_digest, @types_digest, 3) == {:full_resync, :rebuild}
    end

    test "returns the gap from a place of the same rebuild" do
      cursor = cursor(seed(200), @policy_digest, @types_digest, 3)

      assert gap(cursor, nil, @policy_digest, @types_digest, 3) == {:ok, []}
    end

    # A node that booted after this one can have started a rebuild this one doesn't know of.
    test "returns the gap from a place of a later rebuild" do
      cursor = cursor(seed(200), @policy_digest, @types_digest, 4)

      assert gap(cursor, nil, @policy_digest, @types_digest, 3) == {:ok, []}
    end

    # The browser told of a rebuild lets go of all it would for the rules.
    test "asks about the rebuild before the rules" do
      cursor = cursor(seed(200), "fedcba9876543210fedcba9876543210", @types_digest, 2)

      assert gap(cursor, nil, @policy_digest, @types_digest, 3) == {:full_resync, :rebuild}
    end

    test "asks about the rebuild before whether the log still holds the place" do
      place = seed(200)
      cursor = cursor(place, @policy_digest, @types_digest, 2)
      prune(place)

      assert gap(cursor, nil, @policy_digest, @types_digest, 3) == {:full_resync, :rebuild}
    end

    test "answers a place that cannot be read ahead of the rebuild" do
      assert gap("not a cursor", nil, @policy_digest, @types_digest, 3) == {:full_resync, :cursor}
    end
  end
end
