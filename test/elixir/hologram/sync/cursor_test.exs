defmodule Hologram.Sync.CursorTest do
  use Hologram.Test.FixtureDatabaseCase, async: true

  import Hologram.Sync.Cursor

  alias Hologram.DB.Oplog
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Entity.Module3

  @policy_digest "0123456789abcdef0123456789abcdef"
  @types_digest "fedcba9876543210fedcba9876543210"
  @sync_tokens_digest "00112233445566778899aabbccddeeff"
  @other_sync_tokens_digest "ffeeddccbbaa99887766554433221100"

  # What follows a place in a cursor.
  @rest "#{@sync_tokens_digest}.#{@policy_digest}.#{@types_digest}"

  describe "encode/5" do
    test "names a place under the given sync tokens, rules and types, and no rebuild when there was none" do
      assert encode({1_234, 56, 789}, @sync_tokens_digest, @policy_digest, @types_digest, 0) ==
               "1234.56.789.#{@sync_tokens_digest}.#{@policy_digest}.#{@types_digest}"
    end

    test "names different places differently" do
      cursor = encode({1_234, 56, 789}, @sync_tokens_digest, @policy_digest, @types_digest, 0)

      refute cursor ==
               encode({1_235, 56, 789}, @sync_tokens_digest, @policy_digest, @types_digest, 0)

      refute cursor ==
               encode({1_234, 57, 789}, @sync_tokens_digest, @policy_digest, @types_digest, 0)

      refute cursor ==
               encode({1_234, 56, 790}, @sync_tokens_digest, @policy_digest, @types_digest, 0)
    end

    test "names one place under other sync tokens differently" do
      refute encode({1_234, 56, 789}, @sync_tokens_digest, @policy_digest, @types_digest, 0) ==
               encode(
                 {1_234, 56, 789},
                 @other_sync_tokens_digest,
                 @policy_digest,
                 @types_digest,
                 0
               )
    end

    test "names one place under different rules differently" do
      refute encode({1_234, 56, 789}, @sync_tokens_digest, @policy_digest, @types_digest, 0) ==
               encode({1_234, 56, 789}, @sync_tokens_digest, "fedcba9876543210", @types_digest, 0)
    end

    test "names one place with different types differently" do
      refute encode({1_234, 56, 789}, @sync_tokens_digest, @policy_digest, @types_digest, 0) ==
               encode(
                 {1_234, 56, 789},
                 @sync_tokens_digest,
                 @policy_digest,
                 "0123456789abcdef",
                 0
               )
    end

    test "names the rebuild last, when there was one" do
      assert encode({1_234, 56, 789}, @sync_tokens_digest, @policy_digest, @types_digest, 12) ==
               "1234.56.789.#{@rest}.12"
    end
  end

  describe "held_place/1" do
    test "returns the place of an entry the log holds, under its own sync tokens" do
      place = Oplog.place(insert_oplog_row())
      own = Oplog.sync_tokens_digest()

      assert held_place(encode(place, own, "0", "0", 0)) == place
      assert held_place(encode(place, @sync_tokens_digest, "0", "0", 0)) == nil

      {seq, transaction_id, at} = place
      assert held_place(encode({seq, transaction_id, at + 1}, own, "0", "0", 0)) == nil
    end

    test "returns nil for what isn't a cursor" do
      assert held_place(nil) == nil
      assert held_place("unreadable") == nil
    end
  end

  describe "decode/1" do
    test "returns the place a cursor names, its sync tokens, the rules it was judged under and its types" do
      assert decode(
               encode({1_234, 56, 789}, @sync_tokens_digest, @policy_digest, @types_digest, 0)
             ) ==
               {:ok, {1_234, 56, 789}, @sync_tokens_digest, @policy_digest, @types_digest, 0}
    end

    test "returns the place before the first entry" do
      assert decode(encode({0, 0, 0}, @sync_tokens_digest, @policy_digest, @types_digest, 0)) ==
               {:ok, {0, 0, 0}, @sync_tokens_digest, @policy_digest, @types_digest, 0}
    end

    test "returns the place a transaction id far beyond 32 bits names" do
      transaction_id = 9_000_000_000

      assert decode(
               encode(
                 {1, transaction_id, 789},
                 @sync_tokens_digest,
                 @policy_digest,
                 @types_digest,
                 0
               )
             ) ==
               {:ok, {1, transaction_id, 789}, @sync_tokens_digest, @policy_digest, @types_digest,
                0}
    end

    test "refuses a cursor that is not a place at all" do
      assert decode("not a cursor") == :error
    end

    test "refuses a cursor holding something other than a place" do
      assert decode("nonsense") == :error
    end

    test "refuses a cursor holding parts that are not numbers" do
      assert decode("seq.transaction_id.at.#{@rest}") == :error
    end

    test "refuses a cursor holding a negative place" do
      assert decode("-1.0.0.#{@rest}") == :error
      assert decode("0.-1.0.#{@rest}") == :error
      assert decode("0.0.-1.#{@rest}") == :error
    end

    # The log's columns have ceilings and an Elixir integer does not, so a place above them is one
    # no row could carry - and left unrefused it reaches the driver as a value it cannot encode,
    # raising on a connection that has already answered 200 instead of resyncing it.
    test "refuses a place beyond what the log's columns hold" do
      assert decode("9223372036854775808.0.0.#{@rest}") == :error
      assert decode("0.18446744073709551616.0.#{@rest}") == :error
      assert decode("0.0.9223372036854775808.#{@rest}") == :error
    end

    test "reads a place at the very top of what they hold" do
      topmost = "9223372036854775807.18446744073709551615.9223372036854775807.#{@rest}"

      assert decode(topmost) ==
               {:ok,
                {9_223_372_036_854_775_807, 18_446_744_073_709_551_615,
                 9_223_372_036_854_775_807}, @sync_tokens_digest, @policy_digest, @types_digest,
                0}
    end

    test "refuses a cursor holding a number with something after it" do
      assert decode("1x.2.3.#{@rest}") == :error
      assert decode("1.2x.3.#{@rest}") == :error
      assert decode("1.2.3x.#{@rest}") == :error
    end

    # What a cursor written before cursors named the sync tokens looks like.
    test "refuses a cursor naming a place by transaction" do
      assert decode("1.2.#{@policy_digest}.#{@types_digest}") == :error
    end

    test "refuses a cursor naming no sync tokens, or a digest of them that isn't 32 lowercase hex digits" do
      assert decode("1.2.3..#{@policy_digest}.#{@types_digest}") == :error
      assert decode("1.2.3.abc.#{@policy_digest}.#{@types_digest}") == :error

      assert decode(
               "1.2.3.#{String.upcase(@sync_tokens_digest)}.#{@policy_digest}.#{@types_digest}"
             ) ==
               :error
    end

    test "refuses a cursor naming no rules or no types" do
      assert decode("1.2.3.#{@sync_tokens_digest}") == :error
      assert decode("1.2.3.#{@sync_tokens_digest}.#{@policy_digest}") == :error
    end

    test "refuses a cursor naming empty rules or types" do
      assert decode("1.2.3.#{@sync_tokens_digest}..#{@types_digest}") == :error
      assert decode("1.2.3.#{@sync_tokens_digest}.#{@policy_digest}.") == :error
    end

    test "refuses a cursor naming rules or types that are not a digest" do
      assert decode("1.2.3.#{@sync_tokens_digest}.XYZ.#{@types_digest}") == :error
      assert decode("1.2.3.#{@sync_tokens_digest}.#{@policy_digest}.XYZ") == :error
    end

    test "refuses a cursor naming rules or types in uppercase" do
      assert decode("1.2.3.#{@sync_tokens_digest}.ABCDEF.#{@types_digest}") == :error
      assert decode("1.2.3.#{@sync_tokens_digest}.#{@policy_digest}.ABCDEF") == :error
    end

    test "returns the rebuild a cursor names" do
      assert decode(
               encode({1_234, 56, 789}, @sync_tokens_digest, @policy_digest, @types_digest, 12)
             ) ==
               {:ok, {1_234, 56, 789}, @sync_tokens_digest, @policy_digest, @types_digest, 12}
    end

    test "returns rebuild 0 for a cursor naming none" do
      assert decode("1.2.3.#{@rest}") ==
               {:ok, {1, 2, 3}, @sync_tokens_digest, @policy_digest, @types_digest, 0}
    end

    test "reads a rebuild at the very top of what a bigint holds" do
      assert decode("1.2.3.#{@rest}.9223372036854775807") ==
               {:ok, {1, 2, 3}, @sync_tokens_digest, @policy_digest, @types_digest,
                9_223_372_036_854_775_807}
    end

    test "refuses a rebuild beyond what a bigint holds" do
      assert decode("1.2.3.#{@rest}.9223372036854775808") == :error
    end

    test "refuses a rebuild that is not digits" do
      assert decode("1.2.3.#{@rest}.") == :error
      assert decode("1.2.3.#{@rest}.abc") == :error
      assert decode("1.2.3.#{@rest}.4x") == :error
      assert decode("1.2.3.#{@rest}.+4") == :error
      assert decode("1.2.3.#{@rest}.4\n") == :error
    end

    test "refuses a negative rebuild" do
      assert decode("1.2.3.#{@rest}.-1") == :error
    end

    test "refuses a cursor holding more parts than it names" do
      assert decode("1.2.3.#{@rest}.4.5") == :error
    end

    test "refuses what is not a string at all" do
      assert decode(nil) == :error
    end
  end

  describe "types_digest/4" do
    test "digests the types as lowercase hex" do
      assert types_digest([Module2], [], false, "m0") =~ ~r/\A[0-9a-f]+\z/
    end

    test "digests different types differently" do
      refute types_digest([Module2], [], false, "m0") ==
               types_digest([Module2, Module3], [], false, "m0")
    end

    test "digests the same types the same whatever their order" do
      assert types_digest([Module2, Module3], [], false, "m0") ==
               types_digest([Module3, Module2], [], false, "m0")
    end

    test "digests the same types differently under another model" do
      refute types_digest([Module2], [], false, "m0") == types_digest([Module2], [], false, "m1")
    end

    test "digests the same types differently when the browser checks permissions" do
      refute types_digest([Module2], [], true, "m0") == types_digest([Module2], [], false, "m0")
    end

    # A deploy changing a type's sync mode moves no row, so a place filled under the other mode
    # sends the client everything again.
    test "digests the same types differently when one of them syncs lazily" do
      refute types_digest([Module2, Module3], [Module3], false, "m0") ==
               types_digest([Module2, Module3], [], false, "m0")
    end

    test "digests the same types differently when another of them syncs lazily" do
      refute types_digest([Module2, Module3], [Module3], false, "m0") ==
               types_digest([Module2, Module3], [Module2], false, "m0")
    end

    test "digests the same lazy types the same whatever their order" do
      assert types_digest([Module2, Module3], [Module2, Module3], false, "m0") ==
               types_digest([Module2, Module3], [Module3, Module2], false, "m0")
    end
  end
end
