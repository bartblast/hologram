defmodule Hologram.Sync.Cursor do
  @moduledoc false

  # Where a client got to in the oplog, under which digest of the sync tokens, under which rules,
  # with which entity types synced and after which rebuild of its local database, as a string it
  # stores and hands back, reading only the seq at its front, the rules and the rebuild it names.
  # The place is an entry's seq, with its transaction and the server's time of the change, which
  # tell it from another entry given the same seq after the server lost the first's commit. The
  # digest of the sync tokens tells the log the place is in from the one a dropped database was claimed again
  # with, whose serials start over. The rules ride along because a deploy can change them without
  # moving a row: what a client holds at a place is what those rules let it see, not what the
  # current ones do. The types ride along for the same reason - a deploy that starts syncing a
  # type moves no row of it, and a client filled before holds none. So does the number of the last
  # rebuild the client did (see `Hologram.Sync.Rebuild`): starting one moves no row either. It's
  # the last field, left out for a client that did none, so a database that never had a rebuild
  # hands out the cursors it did before there were any. Opaque by convention, not by secrecy: what
  # a place is made of can change without the protocol changing because the client interprets
  # nothing in one but its seq, its rules and its rebuild, not because it could not. Nothing here
  # hides the place or depends on its being hidden. The client reads the seq at the front to tell
  # whether the place it stored is past the point a page's render read at, the rules to tell
  # whether the page's rows were judged by the same ones, and the rebuild to tell whether the page
  # was rendered before it (see LocalDatabase.restore), so the seq stays the first field, the rules
  # the fifth and the rebuild the seventh.
  #
  # Decoding treats it as what it is - a string a client sends - so it is parsed rather than
  # trusted. A forged one costs nothing: replaying from the wrong place reads rows that are
  # checked against the asker anyway, and a place the log no longer reaches is answered by
  # sending everything again.
  #
  # Costing nothing depends on the place being one the LOG COULD HOLD, which is why the numbers are
  # bounded rather than merely non-negative. Elixir integers have no ceiling and the log's columns
  # do, so a place above theirs reaches the driver as a value it cannot encode - and the read that
  # would have answered "send everything again" raises instead, on a connection whose 200 has
  # already gone out.

  # What the log's own columns hold: `transaction_id` is an xid8, `seq` a bigint, `server_written_at`
  # a timestamptz read as microseconds, which fits a bigint. A place beyond any is one no row could
  # carry, so it is unreadable in the only sense that matters.
  alias Hologram.Commons.CryptographicUtils
  alias Hologram.DB.Codec
  alias Hologram.DB.Oplog

  @max_bigint 9_223_372_036_854_775_807
  @max_transaction_id 18_446_744_073_709_551_615

  @doc """
  Returns the cursor naming the given place (see `Hologram.DB.Oplog.place/1`), taken under the given
  digest of the sync tokens (see `Hologram.DB.Oplog.sync_tokens_digest/0`), under the rules with the
  given policy digest (see `Hologram.Policy.cursor_digest/0`) - the rules the rows a client holds
  there were judged by - and with the given types digest (see `types_digest/4`), naming the entity
  types sync sends and the model the rows were read under - and with the given number of the last
  rebuild the client did (see `Hologram.Sync.Rebuild.seq/0`), 0 for none. A place is only worth
  resuming from under the rules that decided what it holds, with the types it was filled with, under
  the model it was filled under.
  """
  @spec encode(Oplog.place(), String.t(), String.t(), String.t(), non_neg_integer) :: String.t()
  def encode(
        {seq, transaction_id, server_written_at},
        sync_tokens_digest,
        policy_digest,
        types_digest,
        rebuild_seq
      )
      when is_binary(sync_tokens_digest) do
    cursor =
      "#{seq}.#{transaction_id}.#{server_written_at}.#{sync_tokens_digest}.#{policy_digest}.#{types_digest}"

    if rebuild_seq == 0, do: cursor, else: "#{cursor}.#{rebuild_seq}"
  end

  @doc """
  Returns the place the given cursor names, the digest of the sync tokens it was taken under, the
  policy digest it was judged under, the types digest it was filled with and the number of the last
  rebuild its client did, 0 when it names none, or `:error` for one this build cannot read - which
  includes a place no row of the log could carry, since the columns it would be compared against
  have ceilings and an Elixir integer does not, and a cursor naming no digest of the sync tokens, no
  rules or no types, as one written before cursors named them does.
  """
  @spec decode(term) ::
          {:ok, Oplog.place(), String.t(), String.t(), String.t(), non_neg_integer} | :error
  def decode(cursor) when is_binary(cursor) do
    with [
           seq,
           transaction_id,
           server_written_at,
           sync_tokens_digest,
           policy_digest,
           types_digest | rest
         ] <-
           String.split(cursor, "."),
         {seq, ""} <- Integer.parse(seq),
         {transaction_id, ""} <- Integer.parse(transaction_id),
         {server_written_at, ""} <- Integer.parse(server_written_at),
         true <- in_range?(seq, @max_bigint) and in_range?(transaction_id, @max_transaction_id),
         true <- in_range?(server_written_at, @max_bigint),
         true <- String.match?(sync_tokens_digest, ~r/\A[0-9a-f]{32}\z/),
         true <- hex?(policy_digest) and hex?(types_digest),
         {:ok, rebuild_seq} <- decode_rebuild_seq(rest) do
      {:ok, {seq, transaction_id, server_written_at}, sync_tokens_digest, policy_digest,
       types_digest, rebuild_seq}
    else
      _unreadable -> :error
    end
  end

  def decode(_not_a_cursor), do: :error

  @doc """
  Returns the place the given cursor names, when it's one in this log: under the digest of the sync tokens
  it has now, at an entry it still holds. Anything else is nil, what isn't a cursor included.
  """
  @spec held_place(term) :: Oplog.place() | nil
  def held_place(cursor) do
    with {:ok, place, sync_tokens_digest, _policy_digest, _types_digest, _rebuild_seq} <-
           decode(cursor),
         true <- sync_tokens_digest == Oplog.sync_tokens_digest(),
         true <- Oplog.holds_place?(place) do
      place
    else
      _no_place -> nil
    end
  end

  @doc """
  Returns the digest a cursor names the given entity types by - the types sync sends (see
  `Hologram.DB.QueryCache.synced_types/0`) - those of them sync sends only the rows queries read
  (see `Hologram.DB.QueryCache.lazy_types/0`), whether the browser checks permissions (see
  `Hologram.DB.QueryCache.permission_checking?/0`), and the client digest of the build the rows
  were read under (see `Hologram.Migration.History.client_digest/0`), as the same short digest
  `Hologram.Policy.digest/1` is. The types' order moves nothing.

  The lazy types are in it because a client filled while a type synced whole holds rows of it no
  query of its asks for, and one filled while it synced lazily holds none of the rows the fill
  sends now - a deploy changing a type's sync mode moves no row. A place naming other lazy types
  sends the client everything again, like a place filled with other types. No lazy type adds
  nothing, so a place written before types could sync lazily keeps its digest.

  Whether the browser checks permissions is in it because the rows a client holds carry the server's
  verdicts only when it does (see `Hologram.Sync.Frame.row_verdicts/2`): a client filled without
  them holds rows with none, and nothing in the log says so - a deploy turning the checks on moves
  no row. A place naming the other answer sends the client everything again, like a place filled
  with other types.

  The model is in it because a tab built against an older model keeps across a deploy the rows it
  was filled with, and what the log tells it after the migration is told by the new model. The log
  holds the rows the migration filled, converted or dropped, but not a rename or another change that
  writes no row. It is the client digest rather than the model's, as a migration that ends at the
  same model can still change what its rows mean.
  A client of the current build never names a place from another: its store is one per client
  digest.
  """
  @spec types_digest(list(module), list(module), boolean, String.t()) :: String.t()
  def types_digest(entity_types, lazy_types, permission_checking?, data_model_digest) do
    lazy = if lazy_types == [], do: "", else: ";lazy:" <> labels(lazy_types)
    checks = if permission_checking?, do: ";checks", else: ""

    CryptographicUtils.short_digest(
      labels(entity_types) <> lazy <> checks <> ";" <> data_model_digest,
      16
    )
  end

  defp labels(entity_types) do
    entity_types
    |> Enum.map(&Codec.encode_enum_value/1)
    |> Enum.sort()
    |> Enum.join(",")
  end

  defp decode_rebuild_seq([]), do: {:ok, 0}

  defp decode_rebuild_seq([field]) do
    with true <- String.match?(field, ~r/\A[0-9]+\z/),
         rebuild_seq = String.to_integer(field),
         true <- in_range?(rebuild_seq, @max_bigint) do
      {:ok, rebuild_seq}
    else
      _unreadable -> :error
    end
  end

  defp decode_rebuild_seq(_more_fields), do: :error

  defp in_range?(value, ceiling), do: value >= 0 and value <= ceiling

  defp hex?(digest), do: String.match?(digest, ~r/\A[0-9a-f]+\z/)
end
