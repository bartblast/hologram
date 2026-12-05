defmodule Hologram.Sync.Catchup.LimitsTest do
  # async: false - the limits are one value for the whole node, so a test that sets them cannot run
  # beside the ones that lean on the fixed values.
  use Hologram.Test.FixtureDatabaseCase, async: false

  import Hologram.Sync.Catchup

  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.Oplog
  alias Hologram.Entity.Model
  alias Hologram.Sync.Cursor

  @entity_id "02y1zRviSAYGVwSyzxs4q7"
  @policy_digest "0123456789abcdef0123456789abcdef"
  @types_digest "00112233445566778899aabbccddeeff"

  defp cursor(place) do
    Cursor.encode(place, Oplog.sync_tokens_digest(), @policy_digest, @types_digest, 0)
  end

  defp seed(tx) do
    statement = """
    INSERT INTO "hologram_system"."oplog" ("op", "type", "entity_id", "tx", "data_model_digest", "authority")
    VALUES ('delete', 'Hologram.Test.Fixtures.Entity.Module2', $1, $2, $3, 'framework')
    RETURNING "seq", "tx", "inserted_at"
    """

    params = [Codec.encode(@entity_id, :id), tx, Model.digest()]

    {:ok, %Postgrex.Result{rows: [[seq, tx, inserted_at]]}} = Connection.query(statement, params)

    Oplog.place(%{inserted_at: inserted_at, seq: seq, tx: tx})
  end

  # A place with the given number of effects written after it.
  defp seed_gap(size) do
    place = seed(200)

    Enum.each(1..size, &seed(200 + &1))

    place
  end

  describe "check/3" do
    test "lets a client resume whose gap is at the limit set" do
      put_sync_limits(gap_limit: 1)

      place = seed_gap(1)

      assert check(cursor(place), @policy_digest, @types_digest, 0) == :ok
    end

    test "sends everything again when the gap is over the limit set" do
      put_sync_limits(gap_limit: 1)

      place = seed_gap(2)

      assert check(cursor(place), @policy_digest, @types_digest, 0) ==
               {:full_resync, :gap_too_large}
    end
  end

  describe "gap/4" do
    test "returns the effects of a gap at the limit set" do
      put_sync_limits(gap_limit: 1)

      place = seed_gap(1)

      assert {:ok, [effect]} = gap(cursor(place), nil, @policy_digest, @types_digest, 0)
      assert effect.tx == 201
    end

    test "sends everything again when the gap is over the limit set" do
      put_sync_limits(gap_limit: 1)

      place = seed_gap(2)

      assert gap(cursor(place), nil, @policy_digest, @types_digest, 0) ==
               {:full_resync, :gap_too_large}
    end
  end

  describe "gap_limit/0" do
    test "is fixed" do
      assert gap_limit() == 5_000
    end

    test "isn't read from the application environment" do
      put_app_env(:sync, gap_limit: 1)

      assert gap_limit() == 5_000
    end
  end

  describe "put_limits/1" do
    test "sets the gap limit alone" do
      put_sync_limits(gap_limit: 1)

      assert gap_limit() == 1
      assert rows_per_frame() == 500
    end

    test "sets the rows per frame alone" do
      put_sync_limits(rows_per_frame: 1)

      assert gap_limit() == 5_000
      assert rows_per_frame() == 1
    end

    test "sets both limits" do
      put_sync_limits(gap_limit: 1, rows_per_frame: 2)

      assert gap_limit() == 1
      assert rows_per_frame() == 2
    end

    test "replaces the limits set before" do
      put_sync_limits(gap_limit: 1)

      assert put_limits(rows_per_frame: 2) == :ok

      assert gap_limit() == 5_000
      assert rows_per_frame() == 2
    end

    test "goes back to the fixed limits given none" do
      put_sync_limits(gap_limit: 1, rows_per_frame: 2)

      assert put_limits([]) == :ok

      assert gap_limit() == 5_000
      assert rows_per_frame() == 500
    end

    test "raises on an unknown limit and keeps the ones set" do
      put_sync_limits(gap_limit: 1)

      assert_raise ArgumentError, fn -> put_limits(gap_limits: 2) end

      assert gap_limit() == 1
    end
  end

  describe "rows_per_frame/0" do
    test "is fixed" do
      assert rows_per_frame() == 500
    end

    test "isn't read from the application environment" do
      put_app_env(:sync, rows_per_frame: 1)

      assert rows_per_frame() == 500
    end
  end
end
