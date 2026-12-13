defmodule Hologram.WriteBatch.Record do
  @moduledoc false

  # One row per batch of client writes the server ANSWERED, under two keys: the replica that sent
  # it with that replica's own sequence number, and the batch's own id. The two keys ARE the dedup -
  # the pair is one batch's alone, and the id finds the batch whichever replica sends it again.
  #
  # A batch that LANDS is claimed first, inside its own transaction and with no answer yet, so a
  # second arrival of the same batch blocks on its keys until the first commits and then fails its
  # own claim, and the answer is written just before the commit. A claim with no answer therefore
  # cannot be observed from outside: it exists only inside the transaction holding it, which
  # either commits with an answer or takes the claim with it.
  #
  # A batch the evaluator REFUSED is written afterwards instead, on its own statement - its claim
  # rolled back with everything else the transaction did - and it keeps the batch's writes as they
  # arrived, each NUL spelled as U+FFFD, beside the answer, since its rows reached no log and exist
  # nowhere else on the server. So is a batch holding a value the server couldn't read, which never
  # had a transaction to roll back.
  #
  # A landed batch's writes are not kept: the rows it wrote are in the oplog under the same
  # replica_id and number, which is write_batch_seq there, so keeping them here would keep every write
  # twice.
  #
  # The answer's values are in columns of the same names. An empty map or list is saved as NULL.
  #
  # The id of a batch recorded with no actor is the only proof that a resend of it is its sender's,
  # so nothing else Hologram writes names it: not the oplog, a log line or an error.

  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.DB.ModelHistory

  @doc """
  Claims the record for the given batch in the caller's transaction and returns :ok.

  Rolls the transaction back with :duplicate when either key is already recorded - by an earlier
  arrival, or by a concurrent one that committed while this transaction was running. Such a batch
  is answered from its record rather than applied again.
  """
  @spec claim!(String.t(), non_neg_integer, String.t(), String.t() | nil, String.t()) :: :ok
  def claim!(replica_id, seq, batch_id, actor_id, data_model_digest) do
    # A conflict inserts nothing rather than raising, because PostgreSQL logs a unique violation
    # with the key it met, which can be the batch id.
    statement = """
    INSERT INTO "#{Mapper.system_schema()}"."write_batch"
      ("id", "processed_at", "actor_id", "replica_id", "seq", "data_model_digest")
    VALUES ($1, $2, $3, $4, $5, $6)
    ON CONFLICT DO NOTHING
    """

    params = [
      Codec.encode(batch_id, :id),
      DateTime.utc_now(:microsecond),
      Codec.encode(actor_id, :id),
      Codec.encode(replica_id, :uuid),
      seq,
      ModelHistory.encode_digest(data_model_digest)
    ]

    case Connection.query!(statement, params) do
      %Postgrex.Result{num_rows: 1} -> :ok
      %Postgrex.Result{num_rows: 0} -> Connection.rollback(:duplicate)
    end
  end

  @doc """
  Records the confirmation the given batch got, with each NUL spelled as U+FFFD, in the caller's
  transaction, and returns :ok. A batch from an older data model comes with its translation, which
  is how it was rewritten for the current one. The deletes the batch dropped are recorded too, each
  as its entity type and id, for a later batch of the same replica to find (see dropped_since/3).
  """
  @spec complete!(String.t(), non_neg_integer, map, map | nil, list({module, String.t()})) :: :ok
  def complete!(
        replica_id,
        seq,
        %{"status" => "confirmed"} = answer,
        translation \\ nil,
        dropped_deletes \\ []
      ) do
    statement = """
    UPDATE "#{Mapper.system_schema()}"."write_batch"
    SET
      "processed_at" = $3,
      "status" = 'confirmed',
      "translation" = $4,
      "untranslated_values" = $5,
      "overridden_values" = $6,
      "replacement_values" = $7,
      "dropped_deletes" = $8
    WHERE "replica_id" = $1 AND "seq" = $2
    """

    params = [
      Codec.encode(replica_id, :uuid),
      seq,
      DateTime.utc_now(:microsecond),
      encode_json(translation),
      encode_json(answer["untranslated_values"]),
      encode_json(answer["overridden_values"]),
      encode_json(answer["replacement_values"]),
      encode_dropped_deletes(dropped_deletes)
    ]

    # Answering a batch that was never claimed is a broken invariant rather than something a
    # caller can be told - the claim and the answer are two halves of one transaction.
    {:ok, %Postgrex.Result{num_rows: 1}} = Connection.query(statement, params)

    :ok
  end

  @doc """
  Returns those of the given rows, each as its entity type and id, whose delete a batch of the given
  replica dropped, in the order given. `{:seq, n}` counts the replica's batches numbered above n,
  `{:time, time}` the ones processed after the given time.

  Read for a delete of the row they point at, which they refuse: a writer whose earlier batch lost
  their delete didn't see them stay. Through the replica's key, so it reads that replica's batches
  only.
  """
  @spec dropped_since(
          list({module, String.t()}),
          String.t(),
          {:seq, non_neg_integer} | {:time, DateTime.t()}
        ) :: list({module, String.t()})
  def dropped_since([], _replica_id, _since), do: []

  def dropped_since(rows, replica_id, since) do
    {condition, bound} =
      case since do
        {:seq, seq} -> {~s("seq" > $4), seq}
        {:time, time} -> {~s("processed_at" > $4), time}
      end

    statement = """
    SELECT "row"."index"
    FROM unnest($1::text[], $2::text[]) WITH ORDINALITY AS "row" ("entity_type", "id", "index")
    WHERE EXISTS (
      SELECT 1 FROM "#{Mapper.system_schema()}"."write_batch"
      WHERE "replica_id" = $3 AND #{condition}
        AND "dropped_deletes" @> jsonb_build_array(jsonb_build_array("row"."entity_type", "row"."id"))
    )
    ORDER BY "row"."index"
    """

    params = [
      Enum.map(rows, fn {entity_type, _id} -> Codec.encode_enum_value(entity_type) end),
      Enum.map(rows, fn {_entity_type, id} -> id end),
      Codec.encode(replica_id, :uuid),
      bound
    ]

    {:ok, %Postgrex.Result{rows: found}} = Connection.query(statement, params)

    by_index = List.to_tuple(rows)

    Enum.map(found, fn [index] -> elem(by_index, index - 1) end)
  end

  @doc """
  Returns what is recorded for the given batch - the user and the replica that sent it and the
  answer it was given, a confirmation or a refusal - or nil when nothing is recorded under either
  of its keys.

  The record of the batch with that id, whichever replica sent it, comes before the one under the
  replica id and sequence number, and matched_by says which key found it. One found by its pair
  alone is another batch's.

  The answer is nil only for a batch being applied at this moment, which cannot be seen from
  outside: the claim lives in the transaction applying it, and that transaction either commits with
  an answer or takes the claim back with it.

  The sender and the answer come back together because a caller needs both: an answer is only ever
  replayed to the user who earned it. The translation is nil for a batch that wasn't rewritten, and
  for a refused one.
  """
  @spec find(String.t(), non_neg_integer, String.t()) ::
          %{
            actor_id: String.t() | nil,
            matched_by: :batch_id | :pair,
            replica_id: String.t(),
            result: map | nil,
            translation: map | nil
          }
          | nil
  def find(replica_id, seq, batch_id) do
    # One statement, so both keys are looked up in one snapshot.
    statement = """
    SELECT
      "actor_id",
      "replica_id",
      "translation",
      "id" = $3 AS "same_batch",
      "status",
      "untranslated_values",
      "overridden_values",
      "replacement_values",
      "rejection_write_index",
      "rejection_reason"
    FROM "#{Mapper.system_schema()}"."write_batch"
    WHERE "id" = $3 OR ("replica_id" = $1 AND "seq" = $2)
    ORDER BY "same_batch" DESC
    LIMIT 1
    """

    params = [Codec.encode(replica_id, :uuid), seq, Codec.encode(batch_id, :id)]

    {:ok, %Postgrex.Result{rows: rows}} = Connection.query(statement, params)

    case rows do
      [[actor_id, recorded_replica_id, translation, same_batch? | answer_columns]] ->
        %{
          actor_id: Codec.decode(actor_id, :id),
          matched_by: if(same_batch?, do: :batch_id, else: :pair),
          replica_id: Codec.decode(recorded_replica_id, :uuid),
          result: decode_answer(answer_columns),
          translation: translation
        }

      [] ->
        nil
    end
  end

  @doc """
  Returns the highest sequence number at which the given replica has had a batch CONFIRMED, or nil
  when it has had none.

  Confirmed only, because that is what "this replica's writes are in the database" means: a refused
  batch changed nothing, and a claim with no answer yet belongs to a transaction still running.
  """
  @spec highest_confirmed_seq(String.t()) :: non_neg_integer | nil
  def highest_confirmed_seq(replica_id) do
    statement = """
    SELECT max("seq") FROM "#{Mapper.system_schema()}"."write_batch"
    WHERE "replica_id" = $1 AND "status" = 'confirmed'
    """

    %Postgrex.Result{rows: [[seq]]} =
      Connection.query!(statement, [Codec.encode(replica_id, :uuid)])

    seq
  end

  @doc """
  Records the given batch as refused - its writes as they arrived, with each NUL spelled as U+FFFD,
  and the answer it got, bound to the user who sent it - and returns :ok.

  A record already under either key is left as it is and nothing is recorded, so two arrivals of one
  refused batch do not collide, nor do two batches under one number.
  """
  @spec refuse!(String.t(), non_neg_integer, String.t(), String.t(), String.t(), list, map) :: :ok
  def refuse!(
        replica_id,
        seq,
        batch_id,
        actor_id,
        data_model_digest,
        writes,
        %{"status" => "rejected"} = answer
      ) do
    # Outside any transaction by intent: the refusal already took the batch's transaction back, if
    # it got as far as having one, and this is the one statement that outlives it.
    statement = """
    INSERT INTO "#{Mapper.system_schema()}"."write_batch" (
      "id",
      "processed_at",
      "actor_id",
      "replica_id",
      "seq",
      "data_model_digest",
      "status",
      "rejection_write_index",
      "rejection_reason",
      "rejected_writes"
    )
    VALUES ($1, $2, $3, $4, $5, $6, 'rejected', $7, $8, $9)
    ON CONFLICT DO NOTHING
    """

    # The reason needs no NUL taken out: it's JSON, which spells one as an escape.
    params = [
      Codec.encode(batch_id, :id),
      DateTime.utc_now(:microsecond),
      Codec.encode(actor_id, :id),
      Codec.encode(replica_id, :uuid),
      seq,
      ModelHistory.encode_digest(data_model_digest),
      answer["rejection_write_index"],
      answer["rejection_reason"],
      encode_json(writes)
    ]

    {:ok, _result} = Connection.query(statement, params)

    :ok
  end

  # The answer as the wire carries it, from its columns in the order find/3 selects them. Only a batch
  # from an older model can have values no current write can carry, so "untranslated_values" is there
  # only when there were some.
  defp decode_answer([nil | _columns]), do: nil

  defp decode_answer([
         "confirmed",
         untranslated_values,
         overridden_values,
         replacement_values,
         _rejection_write_index,
         _rejection_reason
       ]) do
    answer = %{
      "overridden_values" => overridden_values || %{},
      "replacement_values" => replacement_values || %{},
      "status" => "confirmed"
    }

    if untranslated_values,
      do: Map.put(answer, "untranslated_values", untranslated_values),
      else: answer
  end

  defp decode_answer([
         "rejected",
         _untranslated_values,
         _overridden_values,
         _replacement_values,
         rejection_write_index,
         rejection_reason
       ]) do
    %{
      "rejection_reason" => rejection_reason,
      "rejection_write_index" => rejection_write_index,
      "status" => "rejected"
    }
  end

  # Sorted, so the same deletes are always recorded alike.
  defp encode_dropped_deletes(dropped_deletes) do
    dropped_deletes
    |> Enum.map(fn {entity_type, id} -> [Codec.encode_enum_value(entity_type), id] end)
    |> Enum.sort()
    |> encode_json()
  end

  defp encode_json(value) when value in [%{}, []], do: nil

  defp encode_json(value), do: without_nul(value)

  # A jsonb column can't hold a NUL in any string, and a batch carrying one is among those refused,
  # so the kept writes spell each NUL as U+FFFD. So does a confirmation, which can name a value an older
  # build's write sent that no current write carries, so nothing checked it. Keys too: jsonb refuses
  # a NUL in a key the same way. Two keys differing only there would become one, and only keys the
  # parser ignores can.
  #
  # The host app picks the JSON decoder, and one can hand back a struct, like a Decimal for a float.
  # A struct is left for the driver's JSON encoder, which is what spells it.
  defp without_nul(%_struct{} = value), do: value

  defp without_nul(value) when is_binary(value) do
    :binary.replace(value, <<0>>, "�", [:global])
  end

  defp without_nul(value) when is_list(value), do: Enum.map(value, &without_nul/1)

  defp without_nul(value) when is_map(value) do
    Map.new(value, fn {key, item} -> {without_nul(key), without_nul(item)} end)
  end

  defp without_nul(value), do: value
end
