defmodule Hologram.Mutation.Record do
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
  # rolled back with everything else the transaction did - and it keeps the batch as it arrived,
  # each NUL spelled as U+FFFD, beside the answer, since its rows reached no log and exist nowhere
  # else on the server. So is a batch holding a value the server couldn't read, which never had a
  # transaction to roll back.
  #
  # A landed batch's envelope is not kept: the rows it wrote are in the oplog under
  # mutation_ref, keyed by the same pair, so keeping it here would keep every write twice.
  #
  # The id of a batch recorded with no actor is the only proof that a resend of it is its sender's,
  # so nothing else Hologram writes names it: not mutation_ref, a log line or an error.

  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper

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
    INSERT INTO "#{Mapper.system_schema()}"."mutation"
      ("replica_id", "seq", "batch_id", "actor_id", "data_model_digest")
    VALUES ($1, $2, $3, $4, $5)
    ON CONFLICT DO NOTHING
    """

    params = [
      replica_id,
      seq,
      Codec.encode(batch_id, :id),
      Codec.encode(actor_id, :id),
      data_model_digest
    ]

    case Connection.query!(statement, params) do
      %Postgrex.Result{num_rows: 1} -> :ok
      %Postgrex.Result{num_rows: 0} -> Connection.rollback(:duplicate)
    end
  end

  @doc """
  Records the answer the given batch got, with each NUL spelled as U+FFFD, in the caller's
  transaction, and returns :ok.
  """
  @spec complete!(String.t(), non_neg_integer, map) :: :ok
  def complete!(replica_id, seq, result) do
    statement = """
    UPDATE "#{Mapper.system_schema()}"."mutation" SET "result" = $3
    WHERE "replica_id" = $1 AND "seq" = $2
    """

    # Answering a batch that was never claimed is a broken invariant rather than something a
    # caller can be told - the claim and the answer are two halves of one transaction.
    {:ok, %Postgrex.Result{num_rows: 1}} =
      Connection.query(statement, [replica_id, seq, without_nul(result)])

    :ok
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
  replayed to the user who earned it.
  """
  @spec find(String.t(), non_neg_integer, String.t()) ::
          %{
            actor_id: String.t() | nil,
            matched_by: :batch_id | :pair,
            replica_id: String.t(),
            result: map | nil
          }
          | nil
  def find(replica_id, seq, batch_id) do
    # One statement, so both keys are looked up in one snapshot.
    statement = """
    SELECT "actor_id", "replica_id", "result", "batch_id" = $3 AS "same_batch"
    FROM "#{Mapper.system_schema()}"."mutation"
    WHERE "batch_id" = $3 OR ("replica_id" = $1 AND "seq" = $2)
    ORDER BY "same_batch" DESC
    LIMIT 1
    """

    {:ok, %Postgrex.Result{rows: rows}} =
      Connection.query(statement, [replica_id, seq, Codec.encode(batch_id, :id)])

    case rows do
      [[actor_id, recorded_replica_id, result, same_batch?]] ->
        %{
          actor_id: Codec.decode(actor_id, :id),
          matched_by: if(same_batch?, do: :batch_id, else: :pair),
          replica_id: recorded_replica_id,
          result: result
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
    SELECT max("seq") FROM "#{Mapper.system_schema()}"."mutation"
    WHERE "replica_id" = $1 AND "result"->>'status' = 'confirmed'
    """

    %Postgrex.Result{rows: [[seq]]} = Connection.query!(statement, [replica_id])

    seq
  end

  @doc """
  Records the given batch as refused - the batch as it arrived, with each NUL spelled as U+FFFD,
  and the answer it got, bound to the user who sent it - and returns :ok.

  A record already under either key is left as it is and nothing is recorded, so two arrivals of one
  refused batch do not collide, nor do two batches under one number.
  """
  @spec refuse!(String.t(), non_neg_integer, String.t(), String.t(), String.t(), map, map) :: :ok
  def refuse!(replica_id, seq, batch_id, actor_id, data_model_digest, envelope, answer) do
    # Outside any transaction by intent: the refusal already took the batch's transaction back, if
    # it got as far as having one, and this is the one statement that outlives it.
    statement = """
    INSERT INTO "#{Mapper.system_schema()}"."mutation"
      ("replica_id", "seq", "batch_id", "actor_id", "data_model_digest", "envelope", "result")
    VALUES ($1, $2, $3, $4, $5, $6, $7)
    ON CONFLICT DO NOTHING
    """

    params = [
      replica_id,
      seq,
      Codec.encode(batch_id, :id),
      Codec.encode(actor_id, :id),
      data_model_digest,
      without_nul(envelope),
      answer
    ]

    {:ok, _result} = Connection.query(statement, params)

    :ok
  end

  # A jsonb column can't hold a NUL in any string, and a batch carrying one is among those refused,
  # so the kept copy spells each NUL as U+FFFD. So does an answer, which can name a value an older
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
