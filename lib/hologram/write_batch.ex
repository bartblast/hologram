defmodule Hologram.WriteBatch do
  @moduledoc false

  # Applies a batch of client writes: refuses one built against a model this app's history can't
  # place, answers one already answered from its record, and runs the rest in ONE transaction under
  # the session's own user.
  #
  # Every write goes through the same executor a server-side verb goes through, so a value, a
  # reference and a merge are judged exactly as they are for a write made on the server - there is
  # no second set of rules for a write that arrived over the wire. Its authority is the one
  # difference: a batch carries no claim, and every write in it is judged by the verb's own rules -
  # an update by the fields it changes - under the anonymous semantics when nobody is signed in,
  # as a server-side verb in the same request is. One update/1 call reaches here as
  # a write for its values and amounts, if it has any, and one for each of its edges, the later ones
  # marked as the same call, and they are applied through ONE executor call, as the server verb
  # applies them: every field the call changes is judged against the row the call started from. One
  # create/1 call reaches here the same way, as the create and one write for each of its links, and
  # its create rule alone judges them all. A refusal at any step rolls the whole batch back and names
  # the write it refused, a call's by the write it starts at - and a refusal the EVALUATOR made is
  # then kept, the batch's writes as they arrived beside its answer, for the user who sent it. So is a
  # batch holding a date or datetime this server can't read, which is refused before any transaction.
  # A batch refused because its number is another batch's isn't kept: the record under that number is
  # the other batch's.
  #
  # A batch built against an older model of this app's migration history is rewritten into the
  # batch a current client would have sent (see `Hologram.WriteBatch.Translation`) and then runs as
  # any other does, judged by the same rules. Its answer goes back in the batch's own terms: the
  # positions of its writes as it sent them, and its fields under the names it spelled them by.

  require Logger

  alias Hologram.Auth
  alias Hologram.Auth.Context
  alias Hologram.Auth.RoleGrant
  alias Hologram.DB
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.EntityOperations
  alias Hologram.DB.Merge
  alias Hologram.DB.Oplog
  alias Hologram.DB.Writer
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Entity.Validator
  alias Hologram.Job
  alias Hologram.Migration.History
  alias Hologram.Reflection
  alias Hologram.Runtime.Serializer
  alias Hologram.Server
  alias Hologram.Sync.Cursor
  alias Hologram.Sync.FinalSeq
  alias Hologram.Sync.Lens
  alias Hologram.Sync.Lens.StandIn
  alias Hologram.Sync.WireData
  alias Hologram.WriteBatch.Envelope
  alias Hologram.WriteBatch.Record
  alias Hologram.WriteBatch.Ref
  alias Hologram.WriteBatch.Translation
  alias Hologram.WriteBatch.Translation.Past
  alias Hologram.WriteBatch.Write

  # How far ahead of this node's wall clock a writer's stamp may run. A stamp is stored as given -
  # rewriting it would break the chain its writer's next write is based on - so a clock set far
  # into the future is refused rather than corrected, and one within the allowance can win an
  # unfair tiebreak for at most this long. The number is policy: its floor is real (a synchronized
  # device is within milliseconds, an unsynchronized one drifts seconds to minutes, so under a
  # minute would refuse honest clients), its ceiling is judgement, and five minutes is where
  # Kerberos put its skew tolerance for the same reason.
  @clock_allowance_ms 300_000

  # How many times an older build's batch is rewritten while other saves keep changing the references it
  # makes rows for or the fields it settles. A second time is enough unless a reference is set and cleared
  # again in between.
  @max_translations 5

  # How many times a write of an older build's batch, refused as the batch is applied, goes without more of what
  # the oplog says, before the whole batch does (see `next_attempt/3`). Each time is a transaction rolled back,
  # and one is enough for a single value that clashes.
  @max_moves 5

  @type rejection ::
          :actor_not_found
          | :backfill_failed
          | :deleted_entity_type
          | :deleted_role
          | :entity_not_found
          | :invalid_stamp
          | :seq_taken
          | :taken_by_another_actor
          | :unknown_data_model
          | :unstorable_value
          | {:referenced_by, %{entity_type: module, relationship: atom}}
          | {:untranslatable, String.t()}
          | %Hologram.AccessDeniedError{}
          | map

  @doc """
  Returns how many milliseconds a writer's stamp may run ahead of the clock of the node taking it.
  """
  @spec clock_allowance_ms() :: pos_integer
  def clock_allowance_ms, do: @clock_allowance_ms

  @doc """
  Applies the given batch, as the request decoded it, on behalf of the given session.

  Returns `{:ok, answer}` - what to send back, spelled as the wire carries it, for a batch that
  landed or one that was refused - or `{:invalid, message}` for a batch that could not be parsed
  at all.

  A batch already answered is answered from its record rather than evaluated a second time, and
  only for the user who sent it. It is the same batch whichever replica sends it again, and an
  answer recorded for another replica says so.

  The answer to a batch that landed names, as `"sync_tokens_digest"`, the digest of the sync tokens
  the numbers of its rows were taken under, unless none is known (see
  `Hologram.Sync.FinalSeq.sync_tokens_digest/0`). It's the one known as the answer is sent, so a
  replay names the one its rows are read under, and the record holds none.

  Only tests give the `:clock_allowance_ms` option, to reach the clock allowance with a stamp close
  to the server's clock.
  """
  @spec run(map, Server.t(), keyword) :: {:ok, map} | {:invalid, String.t()}
  def run(raw, server_struct, opts \\ []) do
    valid_opts = Keyword.validate!(opts, clock_allowance_ms: @clock_allowance_ms)
    clock_allowance_ms = valid_opts[:clock_allowance_ms]

    # Checked before anything is parsed: a client built against another model has its batch
    # rewritten into this model's names first, rather than tripping over a field name its model
    # no longer has.
    case Envelope.data_model_digest(raw) do
      {:ok, data_model_digest} ->
        result =
          if data_model_digest == History.client_digest() do
            parse_and_apply(raw, server_struct, nil, clock_allowance_ms)
          else
            translate_and_apply(raw, server_struct, clock_allowance_ms)
          end

        put_sync_tokens_digest(result)

      {:error, message} ->
        {:invalid, message}
    end
  end

  # The claim lost to an arrival that has COMMITTED by now: a conflict with a row still uncommitted
  # blocks until that transaction ends, and one that ends by aborting leaves both keys free - so the
  # only way to lose either is to lose it to a batch that finished, answer and all. That arrival may
  # have come under another replica, so it is looked up by both keys, like any other.
  defp answer_from_race(envelope, raw, actor_id) do
    case recorded_answer(envelope, raw, actor_id) do
      nil ->
        raise "batch #{envelope.replica_id}/#{envelope.seq} lost its claim to an arrival that left no answer"

      answer ->
        answer
    end
  end

  # The actor outside, the batch reference inside it, the transaction innermost - the same wrap a
  # command runs under, with the reference added so the oplog knows whose effects these are.
  #
  # The record names a batch's sender as the data layer stores a user, so a user id no user
  # entity can have - an app's own serial id - is recorded as nobody, a visitor's batch. The writes
  # still run under the user id itself, which is acting and so judged rather than trusted.
  #
  # A batch rewritten a write at a time can hold a write that has nothing left once it's rewritten as a whole, and
  # any of them a write that has nothing left once it goes without more of what the oplog says. So a stamp no write
  # may have doesn't refuse it before that was tried. The last attempt has nothing left to try.
  defp apply_batch(envelope, raw, server_struct, translation, clock_allowance_ms) do
    record_actor_id = Auth.canonical_id(server_struct.user_id)

    with nil <- recorded_answer(envelope, raw, record_actor_id),
         :ok <- check_clocks(envelope.writes, clock_allowance_ms) do
      apply_new_batch(envelope, raw, server_struct, record_actor_id, translation)
    else
      {:rejected, _index, _reason}
      when translation != nil and translation.fallback != nil ->
        :translate_fallback

      {:rejected, index, reason} ->
        {:ok, refusal(index, reason, translation)}

      answer ->
        answer
    end
  end

  defp apply_changes(%Write{attribute_ops: attribute_ops}, changes, edges, _index)
       when changes == %{} and attribute_ops == %{} and edges == %{},
       do: :ok

  defp apply_changes(write, changes, edges, index) do
    result =
      %{write | new_data: changes}
      |> Write.to_entity()
      |> put_edges(edges)
      |> Writer.update()

    case result do
      :ok -> :ok
      {:error, violations} -> Connection.rollback({:rejected, index, violations})
    end
  end

  # A job's framework fields don't count when its delete is weighed: no app code can write them, so
  # there's no edit to keep, and a job kept for one of them could run again after a retry.
  #
  # A fill can leave a row with a revision newer than any edit of it, so a delete from before the fill goes
  # by the oplog when it loses to the revisions. One refused then for the rows pointing at its row loses
  # after all, as refusing it would take the batch's other writes with it.
  defp apply_delete(write, row, index, batch) do
    case Merge.resolve_delete(write.base_revisions, write.stamp, weighed_revisions(row)) do
      :delete ->
        run_delete(write, index, batch)

      :drop ->
        if only_filled_since?(write, batch) and delete_row(write) == :ok,
          do: {%{}, nil},
          else: {lost_values(write, stored_columns(row)), :row}
    end
  end

  defp apply_edges(write, followers, index, batch) do
    edges =
      [Write.edge_op(write)]
      |> Map.new()
      |> Map.merge(edge_ops(followers))

    write.entity_type
    |> edge_targets(write.entity_id, edges)
    |> restore_targets(batch)

    result =
      write
      |> Write.to_entity()
      |> put_edges(edges)
      |> Writer.update(edge_stamp: write.stamp)

    case result do
      :ok -> {%{}, nil}
      {:error, violations} -> Connection.rollback({:rejected, index, violations})
    end
  end

  defp apply_revocation(write, row) do
    case Merge.resolve_delete(write.base_revisions, write.stamp, row.__meta__.revisions) do
      :delete ->
        Auth.apply_revocation_write(row, Context.actor_entity_id(), write.stamp)

        {%{}, nil}

      :drop ->
        {lost_values(write, stored_columns(row)), :row}
    end
  end

  # ON CONFLICT DO NOTHING holds no lock on the row it conflicted with, and the batch runs at read
  # committed - so a present row is read back LOCKED, which keeps it until the batch commits. A
  # row already gone by then is a revocation committed in between: the grant the write asked for
  # does not exist after all, so the write runs ONCE more and inserts. A second miss cannot be that
  # race twice over; it is a row that conflicts on the fact but does not carry the fact's derived
  # id, which no writer of the store produces - an invariant broken, raised as one rather than
  # retried forever.
  defp apply_grant(write, index, created_rows, retries_left) do
    grant = Write.to_entity(write)

    case Auth.apply_grant_write(grant, Context.actor_entity_id(), created_rows) do
      :created ->
        {%{}, nil}

      {:error, violations} ->
        Connection.rollback({:rejected, index, violations})

      :present ->
        case EntityOperations.get(RoleGrant, write.entity_id, lock: :update) do
          nil when retries_left > 0 ->
            apply_grant(write, index, created_rows, retries_left - 1)

          nil ->
            raise ArgumentError,
                  "a role grant for this user, entity and role exists under an id that is not " <>
                    "its derivation - every grant row's id is derived from the grant it states"

          _row ->
            {lost_values(write, Map.keys(write.new_data)), :row}
        end
    end
  end

  # A batch PostgreSQL aborts as a deadlock victim - its revocation and another session's taking
  # each other's authority away, or its row writes crossing another batch's - is applied again
  # from its claim. A write whose authority is gone by then is refused, the answer it would have
  # got a moment later, and the client hears a refusal rather than a failed request.
  defp apply_in_transaction(envelope, record_actor_id, translation) do
    Connection.retry_on_deadlock(fn ->
      Record.claim!(
        envelope.replica_id,
        envelope.seq,
        envelope.batch_id,
        record_actor_id,
        envelope.data_model_digest
      )

      references = widened_references(envelope.writes, translation)
      last_serial = if references != [], do: Oplog.last_serial()

      {answer, dropped} = apply_writes(envelope)

      result =
        answer
        |> put_unmoved(references, last_serial)
        |> put_untranslated_values(translation)

      Record.complete!(
        envelope.replica_id,
        envelope.seq,
        result,
        recorded_translation(translation),
        MapSet.to_list(dropped)
      )

      run_before_commit(envelope)

      result
    end)
  end

  defp apply_new_batch(envelope, raw, server_struct, record_actor_id, translation) do
    ref = %{replica_id: envelope.replica_id, seq: envelope.seq}

    result =
      Context.with_actor(server_struct.user_id, fn ->
        Ref.with_ref(ref, fn -> apply_in_transaction(envelope, record_actor_id, translation) end)
      end)

    # A refusal reaches here as the transaction's rollback reason, which is what took the batch's
    # writes, its effects and its claim on the record back with it.
    case result do
      {:ok, answer} ->
        {:ok, old_answer(answer, translation)}

      {:error, :duplicate} ->
        answer_from_race(envelope, raw, record_actor_id)

      {:error, :retranslate} ->
        :retranslate

      {:error, {:rejected, index, reason}}
      when translation != nil and translation.fallback != nil ->
        blamed = blamed_index(index, reason, envelope.writes, translation)

        {:translate_fallback, position_key(translation.info.positions, blamed)}

      {:error, {:rejected, index, reason}} ->
        keep_refused(envelope, raw, record_actor_id, refusal(index, reason, translation))
    end
  end

  # An attempt that settles nothing but still reads other rows' deleted fields from the oplog comes after one
  # that did both was refused. When the batch can't be rewritten so, it's settled again without those fields
  # before anything else is tried.
  defp apply_rewriting(
         {:ok, _translated, %{logs_elsewhere?: false}},
         raw,
         server_struct,
         clock_allowance_ms,
         %{logs_elsewhere?: true, settles?: false} = attempt
       ) do
    translate_new(raw, server_struct, clock_allowance_ms, without_other_rows(attempt))
  end

  defp apply_rewriting(
         {:rejected, _position, _reason},
         raw,
         server_struct,
         clock_allowance_ms,
         %{logs_elsewhere?: true, settles?: false} = attempt
       ) do
    translate_new(raw, server_struct, clock_allowance_ms, without_other_rows(attempt))
  end

  # The writes refused so far can't go without what they were told to on their own.
  defp apply_rewriting(
         {:ok, _translated, %{ways: nil}},
         raw,
         server_struct,
         clock_allowance_ms,
         %{ways: ways} = attempt
       )
       when ways != %{} do
    translate_new(raw, server_struct, clock_allowance_ms, as_whole(attempt))
  end

  defp apply_rewriting(
         {:rejected, _position, _reason},
         raw,
         server_struct,
         clock_allowance_ms,
         %{ways: ways} = attempt
       )
       when ways != %{} do
    translate_new(raw, server_struct, clock_allowance_ms, as_whole(attempt))
  end

  # A rewriting equal to one refused before would only be refused again, so it isn't applied, unless it's the
  # last one, whose refusal is the answer. The move that led to it cost no transaction, so it isn't counted.
  defp apply_rewriting({:ok, translated, info}, raw, server_struct, clock_allowance_ms, attempt) do
    translation =
      raw
      |> new_translation(put_settling(info, attempt.settles?), translated)
      |> Map.put(:fallback, fallback(attempt, info))

    case List.keyfind(attempt.refused, applied_parts(translation), 0) do
      {_parts, blamed} when attempt.isolates? ->
        attempt = move(%{attempt | moves_left: attempt.moves_left + 1}, info, blamed)

        translate_new(raw, server_struct, clock_allowance_ms, attempt)

      {_parts, _blamed} when translation.fallback != nil ->
        translate_new(raw, server_struct, clock_allowance_ms, translation.fallback)

      _not_refused_or_last ->
        apply_translated(translation, server_struct, clock_allowance_ms, attempt)
    end
  end

  defp apply_rewriting(
         {:rejected, position, reason},
         raw,
         server_struct,
         _clock_allowance_ms,
         _attempt
       ) do
    refuse_untranslated(raw, server_struct, rejection(position, reason))
  end

  # A batch refused for what the rewriting gave it is rewritten the next way (see `next_attempt/3`), and the last
  # refusal stands. One refused before its transaction is rewritten as a whole right away.
  defp apply_translated(translation, server_struct, clock_allowance_ms, attempt) do
    %{info: info, raw: raw, translated: translated} = translation

    case parse_and_apply(translated, server_struct, translation, clock_allowance_ms) do
      :retranslate ->
        attempt = %{attempt | left: attempt.left - 1, refused: [], unchanged: info.unchanged}

        translate_new(raw, server_struct, clock_allowance_ms, attempt)

      :translate_fallback ->
        translate_new(raw, server_struct, clock_allowance_ms, translation.fallback)

      {:translate_fallback, blamed} ->
        attempt = next_attempt(attempt, translation, blamed)

        translate_new(raw, server_struct, clock_allowance_ms, attempt)

      answer ->
        warn_untranslated_values(translation)

        answer
    end
  end

  # What can have a rewritten batch refused as it's applied. A settled value doesn't go through the merge, so the
  # same writes can land otherwise with other fields settled.
  defp applied_parts(%{info: info, translated: translated}),
    do: {translated["writes"], info.settled, info.made_for}

  # The settled values won before the batch got here, so they don't go through the merge.
  defp apply_update(write, row, followers, index, batch) do
    check_settled(row, write, batch)

    edges = edge_ops(followers)
    {settled, merged} = Map.split(write.new_data, Map.keys(write.settled))

    {winners, lost} =
      Merge.resolve(merged, write.base_revisions, write.stamp, row.__meta__.revisions)

    changes = Map.merge(winners, settled)

    restore_targets(
      to_one_targets(write.entity_type, write.entity_id, changes) ++
        edge_targets(write.entity_type, write.entity_id, edges),
      batch
    )

    amounts = Map.new(write.attribute_ops, fn {name, {:increment, amount}} -> {name, amount} end)

    unjudged = Writer.check_update!(row, write.new_data, amounts, edges, write.stamp)
    check_values(write, index)

    apply_changes(write, changes, edges, index)

    # A column whose stated value no rule could judge doesn't come back: what stands in it was
    # never shown to be this user's to read.
    {lost_values(write, lost), replacement_columns(lost -- unjudged)}
  end

  # Each clause answers what the write LOST - nothing, or the values a newer edit kept it from
  # setting - and what of the row to answer in their place: nothing, the columns it lost, the ones a
  # cancel is about, or the whole row. The answer itself is read off the row once the batch is done,
  # for a user who may read it (readable_replacement_values/2). A refusal never returns from here:
  # it rolls the whole batch back.
  #
  # A grant is not the writer's to evaluate: it goes to the grant verb's own rules, under the
  # session's actor, and a denial there is the same rejection any denied write answers with. A
  # grant the store already holds is not an error - the verb is idempotent - so the write is
  # confirmed with every column dropped and the stored row as what was kept, found by the SAME id:
  # the id is derived from the grant, which is what makes the row found the row the write named.
  # Before the generic clause, which would otherwise match.
  #
  # The followers are the writes the rest of the write's call sent, which only a create, an update or
  # an edge has - the envelope admits a same_call write nowhere else. A grant has none either, since
  # its type has no to-many relationship.
  defp apply_write(
         %Write{op: :create, entity_type: RoleGrant} = write,
         _followers,
         index,
         batch
       ) do
    apply_grant(write, index, batch.created, 1)
  end

  # The links of a create go to the writer with the row, so its create rule judges them together.
  defp apply_write(%Write{op: :create} = write, followers, index, batch) do
    edges = edge_ops(followers)
    revisions = made_revisions(write)

    restore_targets(
      to_one_targets(write.entity_type, write.entity_id, write.new_data) ++
        edge_targets(write.entity_type, write.entity_id, edges),
      batch
    )

    result =
      write
      |> Write.to_entity()
      |> put_edges(edges)
      |> Writer.create(revisions)

    case result do
      {:ok, _entity} ->
        {%{}, nil}

      {:error, violations} ->
        Connection.rollback({:rejected, index, create_refusal(write, violations)})
    end
  end

  # Only the VALUES go through the merge. An increment is not a claim about what the column should
  # hold, so there is nothing to compare it against and nothing for it to lose: it is applied
  # whatever the row's revision is, which is what makes two writers' +1s land as +2.
  # The write is judged before the merge, by every field its call names - its own and its
  # followers' edges: whether it is refused must not turn on which of its values lose to another
  # writer's, and a write whose every value loses still answers with the columns it lost to, and
  # still applies its call's edges. The merge is worked out first only to know which targets the
  # write leaves its row pointing at: one deleted after the writer's copy comes back before anything
  # reads it.
  defp apply_write(%Write{op: :update} = write, followers, index, batch) do
    case lock_row(write, index, batch) do
      :dropped -> {dropped_values(write), :dropped}
      row -> apply_update(write, row, followers, index, batch)
    end
  end

  # A revocation is judged against the grant as the store holds it, locked for the batch: the
  # verb's own two gates, under the session's actor. It goes through the delete merge first, like
  # any delete - a grant can be deleted and re-made under one id, so a revocation based on an
  # earlier grant's revisions loses to a newer one and answers the way any stale delete does. A row
  # already gone is what the verb itself answers: nothing.
  defp apply_write(
         %Write{op: :delete, entity_type: RoleGrant} = write,
         _followers,
         _index,
         _batch
       ) do
    # The gate runs before the lookup, asked about the grant the write states rather than about
    # the row: a grant's id is derived from its grant, so a delete of any grant is something every
    # client can send, and whether the row is there is an answer for whoever may revoke it. Asked
    # this way, an actor who may not gets the same refusal either way, and a stale revocation's
    # answer - the row it was stale against - stays behind the same gate and the read rules.
    grant = Write.to_entity(write)
    Auth.authorize_revocation_write!(grant, Context.actor_entity_id())

    case EntityOperations.get(RoleGrant, write.entity_id, lock: :update) do
      nil -> {%{}, nil}
      row -> apply_revocation(write, row)
    end
  end

  # Judged before the merge, like an update: a delete the merge drops answers with the whole row it
  # lost to, which is an answer for whoever may delete it and read the row, not for whoever knows
  # the id. A user is refused before the lookup, so the answer is the same whether or not the row is
  # there.
  defp apply_write(%Write{op: :delete} = write, _followers, index, batch) do
    if Reflection.user_entity?(write.entity_type) do
      raise Hologram.AccessDeniedError, message: Validator.user_delete_message(write.entity_type)
    end

    case EntityOperations.get(write.entity_type, write.entity_id, lock: :update) do
      # Deleting a row that is not there is what the verb itself does: nothing, and no complaint.
      nil ->
        {%{}, nil}

      row ->
        Writer.check_delete!(row)

        apply_delete(write, row, index, batch)
    end
  end

  # A cancel sets nothing of its sender's, so there is nothing to merge. The writer locks the row,
  # judges the cancel by the rules, and leaves a job that has ended as it is. Either way the answer is
  # the status and when the job ended, as the browser knows neither.
  defp apply_write(%Write{op: :cancel} = write, _followers, _index, _batch) do
    :ok =
      write
      |> Write.to_entity()
      |> Writer.cancel()

    {%{}, {:columns, [:ended_at, :status]}}
  end

  # An edge leading its call carries the call's other edges with it, so they are judged together
  # against the row before any of them lands. The browser stamps a call once, so the leading edge's
  # stamp is the others' too.
  defp apply_write(%Write{op: op} = write, followers, index, batch)
       when op in [:add_relationship, :delete_relationship] do
    case lock_row(write, index, batch) do
      :dropped -> {dropped_values(write), :dropped}
      _row -> apply_edges(write, followers, index, batch)
    end
  end

  # Beside what each write lost and what its answer says, the batch keeps the place in this log its
  # writer's copy stood at, read once for every write (see copy_place/1), and what its writes did so
  # far that a later write is judged by: the rows it created and the rows whose delete it dropped.
  # Those rows come back beside the answer, for the batch's record to keep: a later batch of the same
  # replica judges a delete by them too. It also keeps up to which of its replica's batches the
  # writer had the answers, when the batch says, and what the oplog is asked with about a batch
  # with a delete built against an older model.
  defp apply_writes(%{writes: writes} = envelope) do
    verdicts =
      writes
      |> calls()
      |> Enum.reduce(
        %{
          answered_through: envelope.answered_through,
          copy_place: Cursor.held_place(envelope.copy),
          created: MapSet.new(),
          dropped: MapSet.new(),
          dropped_writes: MapSet.new(),
          overridden_values: %{},
          past_log: past_log(envelope),
          settled: settled_revisions(writes),
          specs: %{}
        },
        &collect_verdicts/2
      )

    answer = %{
      "status" => "confirmed",
      "overridden_values" => verdicts.overridden_values,
      "replacement_values" =>
        readable_replacement_values(verdicts.specs, writes, verdicts.dropped_writes)
    }

    {answer, verdicts.dropped}
  end

  # The attempt that rewrites the batch as a whole from the first way, after the given one that rewrote each of
  # its writes by its own way.
  defp as_whole(attempt), do: %{attempt | isolates?: false, ways: %{}}

  # The index of the rewritten write to go without more of what the oplog says after the one with the given index
  # was refused. A value taken in a unique field can be one an earlier write of the batch has from the oplog, while
  # the refused one has it from what was sent, and going without the oplog wouldn't change it there. An earlier
  # write is found only when both set every field of the key themselves.
  #
  # When no earlier write is known to have such a value from the oplog, what the fills gave decides. The refused
  # write goes without unless it was sent the value, and then an earlier one a fill gave the same does. What's
  # known of fills says nothing of a row made for a write, so it's the one to go without. So is a row a value moved
  # to, unless it was moved as sent.
  # Positions are looked up by index once a write, so they're made a tuple.
  defp blamed_index(index, reason, writes, %{info: info} = translation) do
    translation = put_in(translation.info.positions, List.to_tuple(info.positions))
    rewritten = List.to_tuple(writes)
    keys = taken_keys(reason)

    filled_keys = fn index ->
      Enum.filter(keys, &filled_any?(translation, elem(rewritten, index), index, &1))
    end

    logged_keys = fn index -> Enum.filter(keys, &logged_any?(info, index, &1)) end

    refused = elem(rewritten, index)
    made? = is_map_key(info.made, index) and not moved_as_sent?(translation, refused, index, keys)

    logged_index =
      if logged_keys.(index) == [], do: earlier_clashing(rewritten, index, logged_keys)

    cond do
      logged_index != nil -> logged_index
      made? or filled_keys.(index) != [] -> index
      true -> earlier_clashing(rewritten, index, filled_keys) || index
    end
  end

  # Each call as its leading write, that write's position and the same_call writes after it. The
  # envelope admits a same_call write only after a write of its call, so there is always a call for
  # it to join.
  defp calls(writes) do
    writes
    |> Enum.with_index()
    |> Enum.reduce([], fn
      {%Write{same_call: true} = write, _index}, [{lead, index, followers} | calls] ->
        [{lead, index, [write | followers]} | calls]

      {write, index}, calls ->
        [{write, index, []} | calls]
    end)
    |> Enum.reverse()
    |> Enum.map(fn {lead, index, followers} -> {lead, index, Enum.reverse(followers)} end)
  end

  # What an update settles was worked out from the row as it was when the batch was rewritten, so the batch
  # is rewritten again when another save changed a settled field since. Asked at the batch's first update of
  # the row, for every write of it, as the batch's own writes change the revisions after that. The row stays
  # locked from then on.
  defp check_settled(row, write, batch) do
    changed? =
      batch.settled
      |> Map.get({write.entity_type, write.entity_id}, [])
      |> Enum.any?(fn {name, revision} -> row.__meta__.revisions[name] != revision end)

    if changed?, do: Connection.rollback(:retranslate)
  end

  # Every value of an update is judged, the ones about to lose the merge too. The writer only sees
  # the values that win, and a losing one goes into the answer, stored as jsonb, which can't hold
  # some of what a write can carry.
  defp check_values(write, index) do
    case Entity.validate(write.entity_type, write.new_data) do
      :ok -> :ok
      {:error, violations} -> Connection.rollback({:rejected, index, violations})
    end
  end

  # Checked before anything is claimed or written, against the writes as a whole - a stamp the server
  # cannot vouch for refuses the batch and names the write that carried it. The batch's record is
  # asked first: a resend can meet a server whose clock is behind that of the one that applied it,
  # and refusing it there would tell the browser that a change already saved was lost.
  # Not covered: a resend that comes while the first send still runs on another server finds no
  # record yet, so it can be refused for its clock though the first send lands.
  defp check_clocks(writes, clock_allowance_ms) do
    writes
    |> Enum.with_index()
    |> Enum.find_value(:ok, fn {write, index} ->
      if clock_off?(write, clock_allowance_ms), do: {:rejected, index, :invalid_stamp}
    end)
  end

  # Two ways a stamp is one this node cannot vouch for. It runs further ahead of this node's clock
  # than the allowance, which is a device with the wrong time. Or it is not above a revision the
  # same write says it was based on - a writer's stamp is above everything it has seen, so this is a
  # clock that went backwards, and the executor would raise the stamp to the stored revision plus
  # one on the way in, which is the one rewrite the design forbids.
  defp clock_off?(%Write{stamp: nil}, _clock_allowance_ms), do: false

  defp clock_off?(%Write{stamp: stamp, base_revisions: base_revisions}, clock_allowance_ms) do
    stamp > System.os_time(:microsecond) + clock_allowance_ms * 1000 or
      Enum.any?(base_revisions, fn {_name, revision} -> stamp <= revision end)
  end

  defp delete_row(write) do
    write
    |> Write.to_entity()
    |> Writer.delete()
  end

  # What each write LOST and what its answer is to say stands in its place
  # (readable_replacement_values/2), both keyed by the write's position. A call answers under its
  # leading write's: the writes that follow it are edges, which have no merge and so lose nothing,
  # and a refusal of the call names the write it starts at.
  #
  # The index is a string because the answer is stored as jsonb and sent as JSON, where an object's
  # keys are strings whatever they started as.
  defp collect_verdicts({write, index, followers}, verdicts) do
    {lost, spec} = apply_write(write, followers, index, verdicts)
    key = Integer.to_string(index)

    verdicts
    |> put_created(write)
    |> put_dropped(write, spec)
    |> put_checked(write, spec)
    |> put_verdict(:overridden_values, key, lost)
    |> put_dropped_followers(followers, index, spec)
    |> put_verdict(:specs, key, if(spec == :dropped, do: nil, else: spec))
    |> put_dropped_write(index, spec)
  rescue
    # A denial is the one refusal the executor RAISES rather than returns, because on the server it
    # is a programming error to write what the acting user may not. Here it is an ordinary answer:
    # a client asking for something it may not have is the system working. Anything else raised
    # propagates - the transaction rolls back and re-raises it, which is what a bug should do -
    # except what the database says about this write itself, which a retry would only hear again.
    error in Hologram.AccessDeniedError ->
      Connection.rollback({:rejected, index, error})

    error in Postgrex.Error ->
      case write_refusal(error, write) do
        nil -> refuse_unstorable(error, write, index, __STACKTRACE__)
        reason -> Connection.rollback({:rejected, index, reason})
      end
  end

  # A job records the signed-in user, whose own row may be gone. That reference is the framework's to
  # set, so the browser is told its user is gone rather than of a field it never sent.
  defp create_refusal(%Write{entity_type: entity_type}, %{actor_id: [:not_found]} = violations) do
    if Reflection.job?(entity_type), do: :actor_not_found, else: violations
  end

  defp create_refusal(_write, violations), do: violations

  # A record answers as the batch first landed, and a grant row that answer carries may have been
  # revoked or hidden from its user since. A browser files such a row with no frame ever coming to
  # correct it, so a replay reads the grant again: it answers the row as it stands when its user may
  # read it, and otherwise says it's withheld, which has the browser leave the write's row alone.
  # Any other row or columns come back as recorded, even from a row hidden from its user since: a
  # patch names no type or id to read it again by and a row no type, the writes a resend carries
  # are whatever its sender chose, and its user could read the row when the batch landed.
  defp current_answer(
         %{"status" => "confirmed", "replacement_values" => replacement_values} = result,
         writes,
         actor_id
       ) do
    rejudged =
      Map.new(replacement_values, fn {key, entry} ->
        {key, current_replacement_entry(entry, actor_id)}
      end)

    remade = remade_grants(writes, replacement_values, actor_id)

    %{result | "replacement_values" => Map.merge(remade, rejudged)}
  end

  defp current_answer(result, _writes, _actor_id), do: result

  # A grant row is told by its own columns, whose derivation is its id. The record keeps no writes
  # of a confirmed batch, and the ones a resend carries are whatever its sender chose. Any entity
  # can have columns named like a grant's, and the derivation raises on ids that aren't entity
  # ids, so those are checked first, the way the envelope checks a grant write's.
  defp current_replacement_entry(
         %{
           "id" => id,
           "entity_id" => entity_id,
           "entity_type" => entity_type,
           "role" => role,
           "user_id" => user_id
         } = entry,
         actor_id
       )
       when is_binary(entity_id) and is_binary(entity_type) and is_binary(role) and
              is_binary(user_id) do
    if Validator.attribute_value_valid?(user_id, :id) and
         Validator.attribute_value_valid?(entity_id, :id) and
         RoleGrant.derive_id_from_labels(user_id, entity_type, entity_id, role) == id do
      readable_grant(id, actor_id) || %{"$withheld" => true}
    else
      entry
    end
  end

  defp current_replacement_entry(entry, _actor_id), do: entry

  # Two writes of a call naming one edge, its lead included, collapse to the later one, which is
  # where applying them in order would leave the edge too. Only a hand-made batch sends that: the
  # browser records a call's edges in a map keyed by the edge.
  defp edge_ops(followers), do: Map.new(followers, &Write.edge_op/1)

  defp existing_atom(name) do
    String.to_existing_atom(name)
  rescue
    ArgumentError -> nil
  end

  # How a batch rewritten the given way is rewritten as a whole when it's refused, nil when nothing the rewriting
  # read from the oplog can be behind that or nothing is left to try. One rewritten write by write goes that way
  # only when it's refused before its transaction (see `next_attempt/3`). A settled value can be one no rule lets
  # the sender set, or too long, and one of another row's deleted field can name a row gone for good, be taken in
  # a unique field or be one an access rule denies. A row it names that was deleted after the writer's copy comes
  # back instead (see `restore_targets/2`). The ways come in the order `Translation.translate/7` tries them in. A
  # batch some write of which was rewritten another way than the others starts over, rewritten as a whole. The
  # last attempt has every write go without the oplog, each given that way by name, so that a resend follows it.
  # Only a batch rewritten as a whole has those names as the next ways, so one rewritten write by write goes as a
  # whole first.
  defp fallback(attempt, info) do
    attempt = %{as_whole(attempt) | refused: [], unchanged: info.unchanged}

    cond do
      attempt.last? ->
        nil

      info.ways not in [nil, %{}] ->
        attempt

      attempt.settles? and info.settled != %{} ->
        %{attempt | logs_elsewhere?: info.logs_elsewhere?, settles?: false}

      info.logs_elsewhere? ->
        without_other_rows(attempt)

      info.next_ways == %{} ->
        nil

      info.ways == %{} ->
        attempt

      true ->
        %{attempt | isolates?: true, last?: true, ways: info.next_ways}
    end
  end

  # The index of the nearest write before the one with the given index that is of another row of its type and has the
  # same values in one of the keys the given function gives for it. A row can't clash with itself, nor by a value a
  # newer edit keeps out of it.
  defp earlier_clashing(rewritten, index, keys_of) do
    refused = elem(rewritten, index)

    Enum.find((index - 1)..0//-1, fn earlier_index ->
      earlier = elem(rewritten, earlier_index)

      earlier.entity_type == refused.entity_type and earlier.entity_id != refused.entity_id and
        Enum.any?(
          keys_of.(earlier_index),
          &(same_values?(earlier, refused, &1) and wins_merge?(earlier, &1))
        )
    end)
  end

  # Asked only about fields an envelope already admitted, so unlike the parser's own map this one
  # needs no server-only filter - it answers what type a field holds, for every field there is.
  defp field_types(entity_type) do
    attributes = Map.new(entity_type.__attributes__(), fn {name, type, _opts} -> {name, type} end)

    references =
      entity_type.__relationships__()
      |> Enum.reject(fn {_name, type, _opts} -> is_list(type) end)
      |> Map.new(fn {name, _type, _opts} -> {String.to_existing_atom("#{name}_id"), :id} end)

    Map.merge(attributes, references)
  end

  # Whether a fill gave the given rewritten write, which has the given index, any of the given fields. A browser
  # sends each empty field of a new row as nil, and info.filled leaves out what was sent, so a field sent as nil
  # that has a value now counts too. What's known of fills is about the writes that arrived, so it says nothing of
  # a row made for one or of one a value moved to.
  defp filled_any?(%{info: %{made: made}}, _write, index, _fields) when is_map_key(made, index),
    do: false

  defp filled_any?(%{info: info, sent: sent}, write, index, fields) do
    position = position_key(info.positions, index)
    filled = Map.get(info.filled, position, [])
    names = Map.get(info.names, position, %{})
    sent_data = sent_write(sent, position)["new_data"] || %{}

    Enum.any?(fields, fn field ->
      name = Atom.to_string(field)

      name in filled or
        (write.new_data[field] != nil and
           Map.fetch(sent_data, Map.get(names, name, name)) == {:ok, nil})
    end)
  end

  # A creator's grant names the session's own user as both granter and grantee, so either key
  # failing means that user's row isn't there, and the database may report either. The row may never
  # have existed, as put_user_id/2 checks no row, or was deleted around the framework, which deletes
  # no user. A browser-sent grant's missing grantee never gets here: the grant verb answers it first.
  # The reason is no field of the write, which may have a user of its own. A model with no user
  # entity type has no grant store to ask.
  defp granter_refusal(mapping, constraint) do
    with %{columns: columns} <- Map.get(mapping, RoleGrant),
         %{name: name} when name in ["granted_by_id", "user_id"] <-
           Enum.find(columns, &(&1.fk_constraint == constraint)) do
      :actor_not_found
    else
      _no_match -> nil
    end
  end

  # A row a later write of the batch took away, or one a cancel didn't find. A delete of it answers
  # as one that won, which is what the batch leaves, and so does an update: the browser applies the
  # delete after it. A cancel has no columns to answer with. A repeated grant is withheld: answered
  # with nothing, the browser would file the grant, and only a write of its own taking the row away
  # would remove it again, which a row gone another way never gets.
  defp gone_entry(%Write{op: :create}, :row), do: %{"$withheld" => true}

  defp gone_entry(_write, _spec), do: nil

  # A parse refusing a rewritten batch's write refuses what the rewriting made of it, which a resend
  # would make again: answered as a bad request, it would hold the browser's queue for good. So it
  # is a refusal of that write, named by its place in the batch as sent, and kept like any other.
  # Anything wrong outside the writes was wrong as the batch arrived.
  defp invalid(message, _raw, _server_struct, nil), do: {:invalid, message}

  defp invalid(message, raw, server_struct, translation) do
    with [_message, index, detail] <- Regex.run(~r/\Awrite (\d+): (.*)\z/s, message),
         {:ok, identity} <- Envelope.identity(raw) do
      position = sent_position(translation.info, String.to_integer(index))
      reason = {:untranslatable, "write #{position}: #{detail}"}

      keep_refused(
        identity,
        raw,
        Auth.canonical_id(server_struct.user_id),
        rejection(position, reason)
      )
    else
      _not_a_write -> {:invalid, message}
    end
  end

  # A refusal took the batch back - its writes, its effects and its claim on the record - so what
  # is kept of it is written after the rollback, on its own statement: its writes as they arrived and
  # the answer it got, so that a change a browser made and then lost is somewhere, with the reason.
  #
  # A refusal the EVALUATOR made reaches here, and so does a value this server couldn't read, and a
  # refusal rewriting an older model's batch made: for a deleted type or role, a value a fill
  # couldn't give or no cast took, or a rewritten write the parse refused (`:untranslatable`). Any
  # other batch refused before its transaction was refused for its build or its clock rather than
  # for what it writes, and the server read nothing of it worth keeping - a stale one it could not
  # parse at all.
  #
  # Nothing is kept for an anonymous session either, nor for a user id no user entity can have: the
  # record holds every such session as nobody, so a kept refusal would be nobody's to recover. Such
  # a batch sent again is judged afresh.
  #
  # The answer comes from the record, because another arrival of this batch may have landed it after
  # this one was refused, and the record is what every arrival has to agree with. Another batch may
  # have taken the number meanwhile too, and then this refusal isn't kept. Keeping a refusal
  # waits for an arrival still running. A visitor's refusal keeps nothing, so it has nothing to wait
  # on and sees only an arrival that has already finished.
  #
  # The batch is named by its identity - an envelope, or what an unparsed batch says of itself - and
  # the writes kept are the ones that arrived, before any rewriting into the current model's names.
  defp keep_refused(batch, raw, actor_id, answer) do
    if actor_id do
      Record.refuse!(
        batch.replica_id,
        batch.seq,
        batch.batch_id,
        actor_id,
        batch.data_model_digest,
        raw["writes"],
        answer
      )
    end

    recorded_answer(batch, raw, actor_id) || {:ok, answer}
  end

  # The row an update or an edge write acts on, locked for the batch. One deleted after the writer's
  # copy, by someone else, comes back like a row a write points at (see restore_targets/2) when the
  # write is newer than the delete, and the write applies to it. When the delete is the newer, the
  # write loses to it the way it loses to a newer edit: :dropped, and the batch goes on. A row that
  # can't come back - and one this writer's own replica deleted, which it knew was gone - refuses
  # the write as before.
  #
  # A row another write brought back since is weighed against the same delete, so a write the delete
  # beats is dropped whether it came before the row's return or after. The restored row's revisions,
  # all the delete's, would hold back only its values: not its moves or edges, nor the checks that
  # can refuse the batch.
  defp lock_row(write, index, batch) do
    case EntityOperations.get(write.entity_type, write.entity_id, lock: :update) do
      nil -> restore_written(write, index, batch)
      row -> weigh_standing(row, write, batch)
    end
  end

  defp weigh_standing(row, write, batch),
    do: if(older_than_delete?(write, batch), do: :dropped, else: row)

  # Whether a delete after the writer's copy, of the kind that brings a row back, is at least as new
  # as the write.
  defp older_than_delete?(%Write{entity_id: id, entity_type: entity_type, stamp: stamp}, batch) do
    %{replica_id: replica_id} = Ref.get()

    with true <- stamp != nil,
         copy_seq when copy_seq != nil <- copy_seq(batch.copy_place),
         %{written_at: deleted_at} <-
           Oplog.last_delete_after(entity_type, id, copy_seq, Model.digest(), replica_id) do
      stamp <= DateTime.to_unix(deleted_at, :microsecond)
    else
      _no_newer_delete -> false
    end
  end

  # Weighed only once the row would come back, so a write the delete beats is dropped quietly only
  # where a newer one would have restored it, and anything else answers as a row that isn't there.
  # The row is read once more before that answer: a concurrent batch can have brought it back since
  # the first read, which found nothing to lock and so held nothing back. A row found then is weighed
  # like one found at first.
  defp restore_written(%Write{entity_id: id, entity_type: entity_type} = write, index, batch) do
    with copy_seq when copy_seq != nil <- copy_seq(batch.copy_place),
         {:ok, _row} <- restore_deleted({entity_type, id}, copy_seq, [], write.stamp) do
      EntityOperations.get(entity_type, id, lock: :update)
    else
      {:error, :older_than_delete} ->
        :dropped

      _not_restored ->
        case EntityOperations.get(entity_type, id, lock: :update) do
          nil -> Connection.rollback({:rejected, index, :entity_not_found})
          row -> weigh_standing(row, write, batch)
        end
    end
  end

  # Everything a write the delete of its row beat had set, so that a browser that has the row again
  # by the time the answer comes, from a frame of whoever brought it back, applies none of it: an
  # edge under its relationship, an update's values under their names and its moves under
  # "$attribute_ops", the way a browser reads an answer.
  defp dropped_values(%Write{op: op} = write)
       when op in [:add_relationship, :delete_relationship],
       do: %{Atom.to_string(write.relationship) => write.target_id}

  defp dropped_values(%Write{attribute_ops: attribute_ops} = write) do
    values = lost_values(write, Map.keys(write.new_data))

    if attribute_ops == %{} do
      values
    else
      Map.put(
        values,
        "$attribute_ops",
        Map.new(attribute_ops, fn {name, {:increment, amount}} ->
          {Atom.to_string(name), %{"increment" => Codec.encode_wire(amount, :integer)}}
        end)
      )
    end
  end

  # Whether the rewritten write with the given index has a value from the oplog in any of the given fields.
  defp logged_any?(info, index, fields) do
    logged = Map.get(info.logged, Integer.to_string(index), [])

    Enum.any?(fields, &(Atom.to_string(&1) in logged))
  end

  # What the write tried to set and did not, spelled as the client sent it. This is the only place
  # a losing value survives: it never reached the row, so it is in no log, and a batch that was
  # CONFIRMED keeps no writes. A dropped revocation answers the grant it stated. Any other dropped
  # delete carries no values, so its columns answer nothing.
  defp lost_values(_write, []), do: %{}

  defp lost_values(write, names) do
    types = field_types(write.entity_type)
    values = if write.op == :delete, do: write.old_data, else: write.new_data

    Map.new(names, fn name ->
      {Atom.to_string(name), Codec.encode_wire(Map.get(values, name), types[name])}
    end)
  end

  # A rewritten batch's confirmation in the batch's own terms. Each write's entries go under the
  # place it had in the batch as sent, merged when one write became several. A dropped value takes
  # the field name and value the write gave it, and one a fill gave that the write didn't send is
  # answered by what it was made from (see `old_overridden_values/4`). What no current write could
  # carry is dropped too, and so is what wrote nothing, was sent back unchanged or was replaced by a
  # newer edit before its field was deleted, as the browser files as saved whatever isn't. A kept row
  # goes through the lens the batch's model is served by, the way a frame would reach its tab - left
  # out when there is none, or when the rewritten writes to say what type each row is are gone, as on a
  # replay after a deploy since: answered with nothing in its place, the browser keeps what it holds. A
  # withheld row names no field, so it is answered withheld either way, which keeps the browser off the
  # write's row.
  defp old_answer(answer, nil), do: answer

  defp old_answer(%{"status" => "confirmed"} = answer, translation) do
    positions = List.to_tuple(translation.info.positions)
    position = fn {key, _of_write} -> position_key(positions, String.to_integer(key)) end
    moved = for {key, fields} <- translation.info.moved, field <- fields, do: {key, field}
    moved_fields = Enum.group_by(moved, position, &elem(&1, 1))

    lost =
      answer["overridden_values"]
      |> Enum.group_by(position)
      |> Map.new(fn {position, lost} ->
        {position,
         old_overridden_values(lost, position, Map.get(moved_fields, position, []), translation)}
      end)
      |> Map.reject(fn {_position, values} -> values == %{} end)

    # Read off the answer, which a replay has from the record. Nothing of a create's is named: the
    # row's own frame replaces all of it.
    untranslated_values =
      answer
      |> Map.get("untranslated_values", %{})
      |> Map.reject(fn {position, _values} ->
        match?(%{"op" => "create"}, sent_write(translation.sent, position))
      end)

    overridden_values =
      Enum.reduce(
        [
          untranslated_values,
          translation.info.unwritten,
          sent_values(translation, translation.info.superseded || %{}),
          sent_values(translation, translation.info.unchanged)
        ],
        lost,
        fn unsaved, acc ->
          Map.merge(acc, unsaved, fn _position, named, more -> merge_answered(named, more) end)
        end
      )

    %{
      answer
      | "overridden_values" => overridden_values,
        "replacement_values" => old_replacement_values(answer["replacement_values"], translation)
    }
  end

  defp old_answer(answer, _translation), do: answer

  # The moves go under "$attribute_ops" by their names in the old model, like the values.
  defp old_value("$attribute_ops", ops, names, _sent),
    do: {"$attribute_ops", Map.new(ops, fn {name, op} -> {Map.get(names, name, name), op} end)}

  defp old_value(name, value, names, sent) do
    old_name = Map.get(names, name, name)

    {old_name, Map.get(sent, old_name, value)}
  end

  # Two answers for one write, with the moves of both kept.
  defp merge_answered(values, more) do
    Map.merge(values, more, fn
      "$attribute_ops", ops, more_ops -> Map.merge(ops, more_ops)
      _name, _value, more_value -> more_value
    end)
  end

  # What the writes sent of the given fields, which nothing was written of. The browser keeps the value it
  # held, with its revision.
  defp sent_values(%{sent: sent}, fields) do
    for {position, names} <- fields,
        %{"new_data" => %{} = new_data} <- [sent_write(sent, position)],
        into: %{},
        do: {position, Map.take(new_data, names)}
  end

  # A value a fill gave is none the sender wrote, and can be of a row they may not read, so it never
  # goes back, and neither does one another row lost, which has a name of its own there. In its place go
  # the values the write sent that it was made from, unless something holding them landed: the field they
  # were sent under, or another made from them, in this row or another. The moved fields are what the other
  # rows the write's values moved to hold of it, where the links a reference became are lost or stand
  # together.
  defp old_overridden_values(lost, position, moved_fields, %{info: info, sent: sent_writes}) do
    names = Map.get(info.names, position, %{})
    filled = Map.get(info.filled, position, [])
    {moved, own} = Enum.split_with(lost, fn {key, _values} -> is_map_key(info.moved, key) end)
    own_values = Enum.reduce(own, %{}, fn {_key, values}, acc -> merge_answered(acc, values) end)

    sent =
      case sent_write(sent_writes, position) do
        %{"op" => "delete", "old_data" => %{} = old_data} -> old_data
        %{"new_data" => %{} = new_data} -> new_data
        _no_values -> %{}
      end

    lost_moved =
      for {key, values} <- moved,
          {name, _value} = field <- info.moved[key],
          is_map_key(values, name),
          do: field

    info.holds
    |> Map.get(position, %{})
    |> Enum.split_with(fn {name, _held} -> is_map_key(own_values, name) end)
    |> lost_holds(lost_moved, moved_fields)
    |> then(&Map.take(sent, &1))
    |> Map.merge(
      for {name, value} <- own_values, name not in filled, into: %{} do
        old_value(name, value, names, sent)
      end
    )
  end

  # The fields a write sent that only its lost fields hold.
  defp lost_holds({lost, standing}, lost_moved, moved) do
    standing_moved = Enum.reject(moved, &(&1 in lost_moved))
    still_held = Enum.flat_map(standing ++ standing_moved, &elem(&1, 1))

    (lost ++ lost_moved)
    |> Enum.flat_map(&elem(&1, 1))
    |> Enum.reject(&(&1 in still_held))
  end

  defp old_replacement_values(replacement_values, _translation) when replacement_values == %{},
    do: %{}

  defp old_replacement_values(replacement_values, %{translated: %{}} = translation) do
    case Lens.for_digest(translation.raw["data_model_digest"]) do
      {:ok, lens} ->
        positions = List.to_tuple(translation.info.positions)
        rewritten = List.to_tuple(translation.translated["writes"])

        Enum.reduce(
          replacement_values,
          %{},
          &put_old_replacement_entry(&1, &2, lens, translation, {positions, rewritten})
        )

      :error ->
        old_withheld(replacement_values, translation.info.positions)
    end
  end

  defp old_replacement_values(replacement_values, translation),
    do: old_withheld(replacement_values, translation.info.positions)

  defp old_withheld(replacement_values, positions) do
    positions = List.to_tuple(positions)

    for {key, %{"$withheld" => true} = entry} <- replacement_values,
        into: %{},
        do: {position_key(positions, String.to_integer(key)), entry}
  end

  defp put_old_replacement_entry(
         {key, entry},
         acc,
         lens,
         %{info: info, sent: sent},
         {positions, rewritten}
       ) do
    index = String.to_integer(key)
    position = position_key(positions, index)

    old_entry =
      case info.moved do
        %{^key => fields} ->
          moved_replacement_entry(lens, sent_write(sent, position), fields, entry)

        _own ->
          old_replacement_entry(lens, elem(rewritten, index)["entity_type"], entry)
      end

    if old_entry == nil,
      do: acc,
      else: Map.update(acc, position, old_entry, &merge_replacement_entries(&1, old_entry))
  end

  defp merge_replacement_entries(entry, other) do
    Map.merge(entry, other, fn
      "$revisions", revisions, others -> Map.merge(revisions, others)
      _name, _value, value -> value
    end)
  end

  # What the row a write's value moved to holds in its place, as the tab is given it for the write's own
  # row: the path its value is read by leads to that row. Only the value kept is put at the path's end, so
  # one the tab is given from more than that is left out, and the browser keeps what it holds.
  defp moved_replacement_entry(lens, %{"entity_type" => label}, fields, entry) do
    with entity_type when entity_type != nil <- Lens.current_type(lens, label) do
      computed = Lens.computed_fields(lens, entity_type)
      revisions = Map.get(entry, "$revisions", %{})

      given =
        for {field, [name]} <- fields,
            is_map_key(entry, field),
            %{^name => {stand_in, type}} <- [computed],
            {:ok, row} <- [
              replacement_row(StandIn.reads(stand_in), entity_type, {field, entry[field]})
            ],
            {:ok, value} <- [StandIn.value(stand_in, row)],
            do: {field, name, Codec.encode_wire(value, type)}

      given_entry(given, revisions)
    end
  end

  defp moved_replacement_entry(_lens, _malformed, _fields, _entry), do: nil

  defp given_entry([], _revisions), do: nil

  defp given_entry(given, revisions) do
    given_revisions =
      for {field, name, _value} <- given,
          revision = revisions[field],
          into: %{},
          do: {name, revision}

    given
    |> Map.new(fn {_field, name, value} -> {name, value} end)
    |> Map.put("$revisions", given_revisions)
  end

  # A row holding the value of the field at the end of the only path read from it.
  defp replacement_row(reads, entity_type, {field, wire_value} = replacement) do
    case Map.to_list(reads) do
      [] ->
        with name when name != nil <- existing_atom(field),
             {:ok, type} <-
               entity_type
               |> field_types()
               |> Map.fetch(name),
             {:ok, value} <- Codec.decode_wire(wire_value, type) do
          {:ok, %{name => value}}
        else
          _unknown -> :error
        end

      [{link, further}] when is_atom(link) ->
        with {:ok, row} <-
               replacement_row(further, Entity.related_type(entity_type, link), replacement),
             do: {:ok, %{link => row}}

      _several ->
        :error
    end
  end

  defp old_replacement_entry(_lens, _label, %{"$withheld" => true} = entry), do: entry

  defp old_replacement_entry(lens, label, entry) do
    delta = %{data: wire_atoms(entry), id: nil, op: :patch_entity, type: label}

    case Lens.message(lens, {:sync_deltas, nil, [delta], nil, nil}) do
      {:sync_deltas, nil, [%{data: data}], nil, nil} -> stringify(data)
      _dropped -> nil
    end
  end

  defp parse(raw) do
    case Envelope.parse(raw) do
      {:ok, envelope} -> {:ok, envelope}
      {:refused, envelope, index, violations} -> {:refused, envelope, index, violations}
      {:error, message} -> {:invalid, message}
    end
  end

  # A batch rewritten from an older model is parsed as rewritten, and its writes are kept as they
  # arrived. One rewritten a write at a time can hold a value from the oplog that breaks a rule on each way the
  # write went, or one the rewriting didn't judge, so it's rewritten as a whole when the parse refuses it. One
  # rewritten as a whole goes without more of what the oplog says then, unless it was the last attempt.
  defp parse_and_apply(raw, server_struct, translation, clock_allowance_ms) do
    arrived = if translation, do: translation.raw, else: raw

    case parse(raw) do
      {:ok, envelope} ->
        envelope
        |> Map.update!(:writes, &put_made_for(&1, translation, clock_allowance_ms))
        |> Map.update!(:writes, &put_settled(&1, translation))
        |> apply_batch(arrived, server_struct, translation, clock_allowance_ms)

      _refused_or_invalid
      when translation != nil and translation.fallback != nil ->
        :translate_fallback

      {:invalid, message} ->
        invalid(message, arrived, server_struct, translation)

      {:refused, envelope, index, violations} ->
        refuse_unread(envelope, arrived, server_struct, refusal(index, violations, translation))
    end
  end

  # Whether each value of a whole key the given rewritten write sets, which has the given index, equals one that
  # the write it came of sent in a field it was moved from. One made of more than that, like of a sent value and
  # one from the oplog, doesn't.
  defp moved_as_sent?(%{info: info, sent: sent}, write, index, keys) do
    moved = Map.get(info.moved, Integer.to_string(index), %{})
    sent_data = sent_write(sent, position_key(info.positions, index))["new_data"] || %{}
    types = field_types(write.entity_type)

    Enum.any?(keys, fn fields ->
      Enum.all?(fields, fn field ->
        moved
        |> Map.get(Atom.to_string(field), [])
        |> Enum.any?(&sent_as?(sent_data, &1, types[field], Map.fetch(write.new_data, field)))
      end)
    end)
  end

  # The key an answer names a rewritten write's place in the batch as sent by.
  defp position_key(positions, index) when is_tuple(positions) do
    positions
    |> elem(index)
    |> Integer.to_string()
  end

  defp position_key(positions, index) do
    positions
    |> Enum.at(index)
    |> Integer.to_string()
  end

  defp put_edges(entity, edges) do
    update_in(entity.__meta__.relationship_ops, &Map.merge(&1, edges))
  end

  # The settled revisions left to check are those of rows no update of the batch has landed on yet.
  defp put_checked(verdicts, %Write{op: :update} = write, spec) when spec != :dropped do
    Map.update!(verdicts, :settled, &Map.delete(&1, {write.entity_type, write.entity_id}))
  end

  defp put_checked(verdicts, _write, _spec), do: verdicts

  # The rows this batch has made, which is what tells a creator's own grant from any other: a
  # creator grant names a row an earlier write of the same batch created, and nothing else can.
  # Recorded after the write lands, so a grant can only name a row already made when it arrives.
  defp put_created(verdicts, %Write{entity_id: entity_id, entity_type: entity_type, op: :create}) do
    Map.update!(verdicts, :created, &MapSet.put(&1, {entity_type, entity_id}))
  end

  defp put_created(verdicts, _write), do: verdicts

  # A delete answered with the whole row is one that lost, and leaves the row standing.
  defp put_dropped(
         verdicts,
         %Write{entity_id: entity_id, entity_type: entity_type, op: :delete},
         :row
       ) do
    Map.update!(verdicts, :dropped, &MapSet.put(&1, {entity_type, entity_id}))
  end

  defp put_dropped(verdicts, _write, _spec), do: verdicts

  # A write the delete of its row beat moved nothing, so no answer takes its moves off the row.
  defp put_dropped_write(verdicts, index, :dropped),
    do: Map.update!(verdicts, :dropped_writes, &MapSet.put(&1, index))

  defp put_dropped_write(verdicts, _index, _spec), do: verdicts

  # A call's edges land or go together, so the edges following a dropped write are dropped with it,
  # each answered under its own place, which is where the browser looks for it.
  defp put_dropped_followers(verdicts, followers, index, :dropped) do
    followers
    |> Enum.with_index(index + 1)
    |> Enum.reduce(verdicts, fn {follower, follower_index}, verdicts ->
      put_verdict(
        verdicts,
        :overridden_values,
        Integer.to_string(follower_index),
        dropped_values(follower)
      )
    end)
  end

  defp put_dropped_followers(verdicts, _followers, _index, _spec), do: verdicts

  # Only an answer that can carry a row names the digest of the sync tokens. A row it carries is
  # numbered by the log: one the batch reads as it runs, or a grant a replay reads again (see
  # current_answer/3). The columns of an update or a cancel carry no numbers, and the browser takes
  # none from the row a delete is answered with.
  defp put_sync_tokens_digest({:ok, %{"status" => "confirmed"} = answer} = result) do
    case FinalSeq.sync_tokens_digest() do
      nil -> result
      sync_tokens_digest -> {:ok, Map.put(answer, "sync_tokens_digest", sync_tokens_digest)}
    end
  end

  defp put_sync_tokens_digest(result), do: result

  # The batch is recorded under another replica, so no frame of this one's stream will ever name it,
  # and the browser has to leave its rows to the stream. Said of this arrival only, so it is added to
  # the answer and never stored with it.
  defp put_other_replica(answer, %{replica_id: replica_id}, %{replica_id: replica_id}) do
    answer
  end

  defp put_other_replica(answer, _record, _batch), do: Map.put(answer, "other_replica", true)

  defp put_made_for(writes, %{info: %{made_for: made_for}, sent: sent_writes}, clock_allowance_ms)
       when made_for != %{} do
    rewritten = List.to_tuple(writes)

    writes
    |> Enum.with_index()
    |> Enum.map(fn {write, index} ->
      case made_for do
        %{^index => %{field: field, place: place, sent: sent}} ->
          %{entity_id: entity_id, entity_type: entity_type} = elem(rewritten, place)
          sent = sent_stamps(write, sent, sent_writes, clock_allowance_ms)
          field = String.to_existing_atom(field)

          %{
            write
            | made_for: %{
                entity_id: entity_id,
                entity_type: entity_type,
                field: field,
                sent: sent
              }
          }

        _not_made ->
          write
      end
    end)
  end

  defp put_made_for(writes, _translation, _clock_allowance_ms), do: writes

  defp put_settled(writes, %{info: %{settled: settled}}) when settled not in [nil, %{}] do
    writes
    |> Enum.with_index()
    |> Enum.map(fn {write, index} ->
      fields = Map.get(settled, Integer.to_string(index), %{})

      %{
        write
        | settled:
            Map.new(fields, fn {name, revision} -> {String.to_existing_atom(name), revision} end)
      }
    end)
  end

  defp put_settled(writes, _translation), do: writes

  # A reference that became links but changed none is answered as dropped. No frame follows it, and
  # the old tab can have been showing another of the links than the one it picked or cleared, so it
  # goes back to showing what every other old tab does. One of the row's links changing anywhere in
  # the batch is enough for a frame to bring the tab what stands.
  #
  # Told by what the batch logged, since another save can change the same links meanwhile. That
  # save's frame can have reached the tab already, so only the batch's own effects count.
  defp put_unmoved(result, [], _last_serial), do: result

  defp put_unmoved(result, references, last_serial) do
    moved =
      references
      |> Enum.uniq_by(&{&1.entity_type, &1.relationship})
      |> Enum.flat_map(&moved_links(&1, last_serial))
      |> MapSet.new()

    unmoved =
      references
      |> Enum.group_by(&{&1.position, &1.entity_type, &1.relationship, &1.entity_id})
      |> Map.values()
      |> Enum.reject(fn edges ->
        Enum.any?(edges, &MapSet.member?(moved, {&1.entity_type, &1.relationship, &1.entity_id}))
      end)

    overridden_values =
      for [edge | _rest] <- unmoved, reduce: result["overridden_values"] do
        overridden_values ->
          values = %{Atom.to_string(edge.relationship) => edge.sent}

          Map.update(
            overridden_values,
            Integer.to_string(edge.index),
            values,
            &Map.merge(&1, values)
          )
      end

    %{result | "overridden_values" => overridden_values}
  end

  # What a rewritten batch carried that no current write can goes with its answer, so nothing it
  # carried is lost. A refusal needs none: the writes it refused are kept as they arrived.
  defp put_untranslated_values(result, %{info: %{untranslated_values: untranslated_values}})
       when untranslated_values != %{} do
    Map.put(result, "untranslated_values", untranslated_values)
  end

  defp put_untranslated_values(result, _translation), do: result

  # A write that lost nothing and a row that kept nothing are both spoken of by saying nothing -
  # an entry per write would make every answer carry a key for each of them.
  defp put_verdict(verdicts, _kind, _key, nil), do: verdicts

  defp put_verdict(verdicts, _kind, _key, values) when values == %{}, do: verdicts

  defp put_verdict(verdicts, kind, key, values) do
    Map.update!(verdicts, kind, &Map.put(&1, key, values))
  end

  # A revocation that won keeps nothing, and its grant may have been made again since, under the
  # same derived id and with revisions below the revocation's stamp. Answered with nothing, the
  # browser would take that live row away with no frame to bring it back, so a replay answers the
  # row. Read off the resend's writes, which its sender chose, so only a row they may read comes
  # back.
  defp remade_grants(writes, replacement_values, actor_id) do
    for {%Write{op: :delete, entity_type: RoleGrant, entity_id: id}, index} <-
          Enum.with_index(writes),
        key = Integer.to_string(index),
        not Map.has_key?(replacement_values, key),
        row = readable_grant(id, actor_id),
        into: %{} do
      {key, row}
    end
  end

  defp readable_grant(id, actor_id) do
    row = EntityOperations.get(RoleGrant, id)

    if row != nil and Auth.can?(actor_id, :read, row), do: stringify(WireData.row(row))
  end

  # A write's answer says what its row holds only to a user who may read the row as the batch
  # leaves it, which the batch's own writes can change: a winning column of the same write, a later
  # write of the batch or a later delete of the row. Read off the row then, so a value that stood
  # only while the row was hidden never comes back either. Read where each row is still locked by
  # its write, so what the answer says is what the batch commits. Only a cancel that found no row
  # holds no lock: a job created under that id in between is answered as it stands.
  defp readable_replacement_values(specs, writes, dropped_writes) do
    actor_id = Context.actor_user_id()

    specs
    |> Enum.map(fn {key, spec} ->
      position = String.to_integer(key)
      [write | later_writes] = Enum.drop(writes, position)

      applied_later_writes = applied_writes(later_writes, position + 1, dropped_writes)

      {key, readable_entry(write, spec, applied_later_writes, actor_id)}
    end)
    |> Enum.reject(fn {_key, entry} -> entry == nil end)
    |> Map.new()
  end

  # The given writes, the first at the given place in the batch, without the ones the batch dropped.
  # Most batches drop none, and then the writes are taken as they are, with no pass over them.
  defp applied_writes(writes, first_index, dropped_writes) do
    if MapSet.size(dropped_writes) == 0 do
      writes
    else
      for {write, index} <- Enum.with_index(writes, first_index),
          not MapSet.member?(dropped_writes, index),
          do: write
    end
  end

  defp readable_entry(
         %Write{entity_id: entity_id, entity_type: entity_type} = write,
         spec,
         later_writes,
         actor_id
       ) do
    case EntityOperations.get(entity_type, entity_id) do
      nil ->
        gone_entry(write, spec)

      row ->
        readable? = Auth.can?(actor_id, :read, row)
        replacement_entry(spec, without_later_moves(row, write, later_writes), readable?)
    end
  end

  # An answer is replayed only to the user who earned it. A stored answer is revealing - a denial
  # names a row, a violation map shows what was written - so a record of another actor is refused
  # rather than read back. A visitor's record has no actor, and neither has one of a user id no user
  # entity can have. Those match any other actorless session, so there the batch id, which only the
  # batch's own browser holds, is the proof that the resend is the sender's.
  #
  # A record found by the pair alone is another batch of this replica, so this one can't be saved
  # under that number, and reading the other batch's answer back would report it saved.
  #
  # Asked of an envelope, or of the identity of a batch that has none: a batch no parse got through
  # has no writes to read a grant by again, and is a refusal in any case. The batch as it arrived
  # says whether the answer is a rewritten batch's: one built against an older model, or one whose
  # record says it was rewritten, which a node on a newer model does during a deploy. That answer
  # is given in the batch's own terms, the way a resend of it is (see `replay/3`), whichever path
  # found the record.
  defp recorded_answer(batch, raw, actor_id) do
    case Record.find(batch.replica_id, batch.seq, batch.batch_id) do
      nil ->
        nil

      %{actor_id: ^actor_id, matched_by: :pair} ->
        {:ok, rejection(nil, :seq_taken)}

      %{actor_id: ^actor_id, result: nil} ->
        nil

      %{actor_id: ^actor_id} = record ->
        answer =
          record
          |> replayed_answer(batch, raw, actor_id)
          |> put_other_replica(record, batch)

        {:ok, answer}

      _another_actors ->
        {:ok, rejection(nil, :taken_by_another_actor)}
    end
  end

  defp replayed_answer(record, batch, raw, actor_id) do
    if record.translation || raw["data_model_digest"] != History.client_digest() do
      replay(record, raw, actor_id)
    else
      current_answer(record.result, Map.get(batch, :writes, []), actor_id)
    end
  end

  # A rewritten batch's confirmation is recorded with the model, places, names and fills it was
  # rewritten under, since it is recorded as the rewritten writes answered: a replay rereads a
  # grant by the writes the resend rewrites to before the answer goes back in the batch's own
  # terms.
  defp recorded_translation(nil), do: nil

  defp recorded_translation(%{info: info}) do
    %{
      "data_model_digest" => History.client_digest(),
      "filled" => info.filled,
      "holds" => info.holds,
      "late_edits" => info.late_edits,
      "logs_elsewhere" => info.logs_elsewhere?,
      "moved" => info.moved,
      "names" => info.names,
      "positions" => info.positions,
      "settled" => info.settled,
      "superseded" => info.superseded,
      "unchanged" => info.unchanged,
      "unwritten" => info.unwritten,
      "ways" => info.ways
    }
  end

  # Whether the oplog has a fill of the row and no change of it that the delete would lose to (see
  # `Hologram.WriteBatch.Translation.Past.only_filled_since?/2`). Asked with the row locked, so none can land
  # in between.
  defp only_filled_since?(_write, %{past_log: nil}), do: false

  defp only_filled_since?(write, %{past_log: log}) do
    log
    |> Past.read(write.entity_type, length(log.steps), write.entity_id)
    |> Past.only_filled_since?(write.stamp)
  end

  defp past_log(%{data_model_digest: data_model_digest, writes: writes}) do
    with true <- Enum.any?(writes, &(&1.op == :delete)),
         {:ok, points} <- History.points_since(data_model_digest),
         {:ok, steps} <- History.steps_since(data_model_digest) do
      Past.log(points, steps, Ref.get())
    else
      _none_or_current_or_unknown -> nil
    end
  end

  # What a refusal of a rewritten write answers: the write's place in the batch as sent - for a call
  # whose leading write was dropped, the place the call started at - and the fields of its
  # violations under the names the write spelled them by, a field new since under its own. A row made
  # for a write answers under that write's place, its fields under the ones they were made from. Built
  # before the reason is serialized, which nothing reads back.
  defp refusal(index, reason, nil), do: rejection(index, reason)

  defp refusal(nil, reason, _translation), do: rejection(nil, reason)

  defp refusal(index, reason, translation) do
    %{made: made, names: names, positions: positions} = translation.info

    position = sent_position(translation.info, index)

    write_names =
      Map.get_lazy(made, index, fn ->
        Map.get(names, position_key(positions, index), %{})
      end)

    rejection(position, spelled_reason(reason, write_names))
  end

  # A write leading a call in place of the one that did answers under the place the call started at.
  defp sent_position(%{leads: leads, positions: positions}, index),
    do: Map.get_lazy(leads, index, fn -> Enum.at(positions, index) end)

  # The safety net behind the validators. A data exception (SQLSTATE class 22) almost always means
  # a value the database can't store, and answering 500 would have the browser retry the batch
  # forever, with every later write from that device waiting behind it. Refused, it rolls back and
  # the queue moves on, and a signed-in user's writes are kept. A trigger or a delete can raise one
  # too, and that write is refused the same way.
  #
  # 22P02 is left out: on a write it means an enum label the Postgres type doesn't have, so the
  # database is out of step with the app, and a deploy can fix that while the write waits.
  #
  # The log names the type and the code and not the error's message, which can quote the value.
  @spec refuse_unstorable(Postgrex.Error.t(), Write.t(), non_neg_integer, Exception.stacktrace()) ::
          no_return
  defp refuse_unstorable(
         %Postgrex.Error{postgres: %{pg_code: "22" <> _rest = code}},
         write,
         index,
         _stacktrace
       )
       when code != "22P02" do
    Logger.error(
      "Hologram refused a browser write to #{inspect(write.entity_type)}: the database answered with a data error (SQLSTATE #{code})"
    )

    Connection.rollback({:rejected, index, :unstorable_value})
  end

  defp refuse_unstorable(error, _write, _index, stacktrace), do: reraise(error, stacktrace)

  # A batch holding a value this server can't read never reaches a transaction, and is kept like any
  # other refused batch, so a signed-in user's write can still be recovered. Its record is asked
  # first, which answers a repeat from it, refuses a pair or batch id taken by another user and
  # refuses a number another batch of this user's has.
  defp refuse_unread(envelope, raw, server_struct, answer) do
    record_actor_id = Auth.canonical_id(server_struct.user_id)

    case recorded_answer(envelope, raw, record_actor_id) do
      nil -> keep_refused(envelope, raw, record_actor_id, answer)
      answer -> answer
    end
  end

  # The answer a refusal travels as: the position of the write it names - nil for a refusal of the
  # whole batch - and the reason as a serialized term, since a reason is an arbitrary term (a
  # field-keyed map holding a regex or a range, an exception struct) that plain JSON cannot spell
  # and the client's term reader already reads. Built here and nowhere else, so that what the
  # record stores is byte for byte what the wire carried.
  @spec rejection(non_neg_integer | nil, rejection) :: map
  defp rejection(index, reason) do
    %{
      "rejection_reason" => Serializer.serialize!(reason),
      "rejection_write_index" => index,
      "status" => "rejected"
    }
  end

  # The columns of an update's answer, or nothing when none are to come back.
  defp replacement_columns([]), do: nil

  defp replacement_columns(names), do: {:columns, names}

  # What a row its user may read is answered with, and what one they may not is. Columns they may
  # not read are left out, which has the browser keep what it holds in them. A whole row is said
  # to be withheld instead, which has the browser leave the write's row as it holds it, for the sync
  # to settle: answered with nothing, it would apply the write - take away a row the sync never
  # said went, or file its own version of a grant no frame corrects.
  defp replacement_entry({:columns, names}, row, true), do: replacement_patch(row, names)

  defp replacement_entry({:columns, _names}, _row, false), do: nil

  defp replacement_entry(:row, row, true), do: stringify(WireData.row(row))

  defp replacement_entry(:row, _row, false), do: %{"$withheld" => true}

  # What the row KEPT where this write lost, spelled the way a frame spells a patch - the values
  # that stand once the batch is done and the revisions they carry.
  #
  # Sent because the answer can reach the client BEFORE the frame carrying those values does, and
  # a client that knows only which of its own values lost has nothing to put in their place but
  # the value the row held before either writer touched it. Naming the winner is what lets it move
  # straight from what it wrote to what stands, with nothing in between.
  #
  # A cancel is answered the same way, with what it set or with what the job had ended as.
  #
  # Server-only columns cannot appear here: a client cannot write one, so none can lose, and neither
  # column a cancel answers is one - and WireData would drop it in any case.
  defp replacement_patch(%entity_type{} = row, names) do
    values =
      row
      |> Map.from_struct()
      |> Map.take(names)

    revisions = Map.take(row.__meta__.revisions, names)

    entity_type
    |> WireData.patch(values)
    |> Map.put(:"$revisions", revisions)
    |> stringify()
  end

  # A rewritten batch's recorded answer, given again to the user who earned it. The resend is
  # rewritten again first, so the grants the answer names are read again by the writes it rewrites
  # to. That holds only while the model is the one the answer was recorded under: after a deploy
  # since, the recorded rows are spelled in names the lens no longer starts from, and the resend
  # may rewrite to other writes, so the answer is given as recorded, its rows left out.
  defp replay(%{result: answer, translation: nil}, raw, actor_id) do
    native_answer(answer, raw, actor_id)
  end

  defp replay(%{result: answer, translation: recorded} = record, raw, actor_id) do
    info = %{
      filled: recorded["filled"],
      holds: recorded["holds"],
      late_edits: [],
      leads: %{},
      logged: %{},
      logs_elsewhere?: recorded["logs_elsewhere"] == true,
      made: %{},
      made_for: %{},
      moved: recorded["moved"],
      names: recorded["names"],
      next_ways: %{},
      positions: recorded["positions"],
      settled: recorded["settled"],
      superseded: recorded["superseded"],
      unchanged: recorded["unchanged"],
      untranslated_values: %{},
      unwritten: recorded["unwritten"],
      ways: recorded["ways"]
    }

    case recorded["data_model_digest"] == History.client_digest() &&
           retranslate(recorded_as(raw, record), info, ways_opts(recorded), actor_id) do
      {translated, writes} ->
        answer
        |> current_answer(writes, actor_id)
        |> old_answer(new_translation(raw, info, translated))

      _not_rewritten ->
        old_answer(answer, new_translation(raw, info, nil))
    end
  end

  # The batch under the replica and the number it landed under, which the oplog has its entries by, as a
  # resend can come under others.
  defp recorded_as(raw, %{replica_id: replica_id, seq: seq}),
    do: Map.merge(raw, %{"replica_id" => replica_id, "seq" => seq})

  # The revisions the row made for an older build's update is stored with in place of its stamp. The batch
  # was rewritten before its transaction, so the reference is read again here, with its row locked until the
  # commit, and the batch is rewritten again when another save set it meanwhile, as two rows can't share it.
  # The row is the one the update changes right after, so no lock is taken that the batch wouldn't take.
  #
  # A field the batch sent has the update's stamp, or that of a later write that sent it. The fields it didn't
  # send are as old as the empty reference: an older edit of one, still on its way, is no older than anything
  # typed there.
  defp made_revisions(%Write{made_for: nil}), do: %{}

  defp made_revisions(%Write{made_for: %{field: field} = made_for} = write) do
    with %{^field => nil} = row <-
           EntityOperations.get(made_for.entity_type, made_for.entity_id, lock: :update),
         revision = Map.get(row.__meta__.revisions, field, 0),
         true <- revision < write.stamp do
      write.entity_type
      |> field_types()
      |> Map.new(fn {name, _type} -> {name, Map.get(made_for.sent, name, revision)} end)
    else
      _changed -> Connection.rollback(:retranslate)
    end
  end

  # The attempt after a refusal of the given write, with that write alone going the next way and the others as
  # they went, or with the batch rewritten as a whole when the write has no next way or too many moved already.
  defp move(attempt, info, blamed) do
    attempt = %{attempt | unchanged: info.unchanged}

    case info.next_ways do
      %{^blamed => way} when attempt.moves_left > 0 ->
        %{attempt | moves_left: attempt.moves_left - 1, ways: Map.put(info.ways, blamed, way)}

      _no_next_way ->
        as_whole(attempt)
    end
  end

  # The rows whose links the batch changed, of the relationship the given reference became.
  defp moved_links(%{entity_type: entity_type, relationship: relationship}, last_serial) do
    %{replica_id: replica_id, seq: seq} = Ref.get()
    effects = Oplog.read_type_after(entity_type, last_serial, %{"relationship" => relationship})

    for %{entity_id: id, op: op, replica_id: ^replica_id, write_batch_seq: ^seq} <- effects,
        op in [:add_relationship, :delete_relationship],
        do: {entity_type, relationship, id}
  end

  # Recorded by a node whose model the batch was built against, so in the batch's own terms, each
  # write at its own place. Its grant rows are read again by their own columns, as a current
  # batch's are: one whose labels were renamed since reads no row under its old id, and is answered
  # withheld. A grant a revocation of it took out and someone made again since is read by the
  # writes the resend rewrites to, which say what the revocation is called now, and goes back through
  # the batch's lens, under the place the revocation came from, like any rewritten batch's row.
  # Nothing unchanged was taken from a batch its own model answered.
  defp native_answer(%{"status" => "confirmed"} = answer, raw, actor_id) do
    rejudged = current_answer(answer, [], actor_id)

    opts = [isolates?: false, logs_elsewhere?: false]

    case retranslate_taking(raw, %{}, actor_id, fn -> :unknown end, opts) do
      {translated, writes, positions} ->
        info = %{
          filled: %{},
          holds: %{},
          late_edits: [],
          leads: %{},
          logged: %{},
          logs_elsewhere?: false,
          made: %{},
          made_for: %{},
          moved: %{},
          names: %{},
          next_ways: %{},
          positions: positions,
          settled: %{},
          superseded: %{},
          unchanged: %{},
          untranslated_values: %{},
          unwritten: %{},
          ways: nil
        }

        remade =
          writes
          |> remade_grants(%{}, actor_id)
          |> old_replacement_values(new_translation(raw, info, translated))

        %{rejudged | "replacement_values" => Map.merge(remade, rejudged["replacement_values"])}

      nil ->
        rejudged
    end
  end

  defp native_answer(answer, _raw, actor_id), do: current_answer(answer, [], actor_id)

  # The batch as sent has whatever its sender chose for writes. They're looked up by place once a write, so
  # they're kept as a tuple.
  defp new_translation(raw, info, translated) do
    sent = if is_list(raw["writes"]), do: List.to_tuple(raw["writes"]), else: {}

    %{info: info, raw: raw, sent: sent, translated: translated}
  end

  # The attempt after one refused as it was applied, for the write with the given place in the batch as sent. A
  # value from the oplog can be behind that, and only the refused write goes without it while that helps, so the
  # others keep theirs. A batch rewritten as a whole goes on as one.
  defp next_attempt(_attempt, %{info: %{ways: nil}, fallback: fallback}, _blamed), do: fallback

  defp next_attempt(attempt, %{info: info} = translation, blamed) do
    move(
      %{attempt | refused: [{applied_parts(translation), blamed} | attempt.refused]},
      info,
      blamed
    )
  end

  # What an acting user may read decides what a rewriting fills, so a resend can rewrite otherwise
  # once that changed. The recorded verdict stands all the same. What the resend leaves unchanged is
  # what the recorded rewriting found so, as the rows may have changed since. A record with nothing on what
  # was superseded is of a rewriting that didn't ask the oplog, so the resend doesn't either. What was as the
  # migration filled it was so before the batch landed, and can have been edited since. A record with nothing
  # on what was settled is of a rewriting that settled nothing for good. One that doesn't say whether the
  # oplog was read for other rows' deleted fields is of a version that read them only to settle a field. The
  # options say how the batch can have been rewritten (see `ways_opts/1`), and the first that comes to the
  # recorded writes is taken.
  defp retranslate(
         raw,
         %{positions: positions, unchanged: unchanged} = info,
         tried_opts,
         actor_id
       ) do
    points = if info.superseded, do: points(raw), else: fn -> :unknown end

    opts = [as_filled: settled_fields(info), logs_elsewhere?: info.logs_elsewhere?]

    Enum.find_value(tried_opts, fn ways_opts ->
      case retranslate_taking(raw, unchanged, actor_id, points, ways_opts ++ opts) do
        {translated, writes, ^positions} -> {translated, writes}
        _rewritten_otherwise -> nil
      end
    end)
  end

  defp retranslate_taking(raw, unchanged, actor_id, points, opts) do
    with {:ok, steps} <- History.steps_since(raw["data_model_digest"]),
         {:ok, translated, %{positions: positions}} <-
           Translation.translate(
             raw,
             steps,
             actor_id,
             unchanged,
             earlier_steps(raw),
             points,
             opts
           ),
         {:ok, envelope} <- Envelope.parse(translated) do
      {translated, envelope.writes, positions}
    else
      _rewritten_otherwise -> nil
    end
  end

  # A seam for tests only, never set in an app: a test that keeps its own history of commits sets
  # it to a function that takes the same lock and reads the same state its own writers do, so a
  # batch's commit joins that history in the order PostgreSQL commits it. It runs as the
  # transaction's last step, after every row lock the batch takes, and only for a batch that lands:
  # a refusal rolls back before it and a batch answered from its record never gets here.
  defp run_before_commit(envelope) do
    case Application.get_env(:hologram, :__write_batch_before_commit__) do
      nil -> :ok
      before_commit -> before_commit.(envelope)
    end
  end

  # A delete refused only by rows pointed at its row after the writer's copy - by someone else, or by
  # a delete of its writer's that lost - loses to them the way it loses to an edit made since: the
  # row stays, answered whole, and the batch goes on. A writer who saw what refuses it is refused, as
  # is one whose copy this server can't place. The delete's own statement was undone with it, and
  # the row stays locked by its read, so nothing can point at it meanwhile.
  defp run_delete(write, index, batch) do
    case delete_row(write) do
      :ok ->
        {%{}, nil}

      {:error, {:referenced_by, _referrer} = reason} ->
        if blocked_only_by_unseen?(write, batch),
          do: {%{}, :row},
          else: Connection.rollback({:rejected, index, reason})
    end
  end

  # The row itself is among what points at it when it points at itself, and that never refuses its
  # delete: its edges go first, and its own reference goes with it. A row whose own delete by the
  # same writer lost, in this batch or in an earlier one whose answer the writer didn't have when the
  # action opened this batch, was unseen too: the writer took it for gone. Once the answer is there,
  # the row is back on the writer's screen, so they saw it. A batch that doesn't say which answers
  # its writer had counts every drop of its replica as unseen: its writer may not have had any of
  # them, and losing the delete keeps the batch's other writes, where refusing it would lose them.
  # A drop recorded under the replica the writer had before a pair switch is never found, since only
  # the current replica's batches are read, so it refuses the delete.
  defp blocked_only_by_unseen?(%Write{entity_id: id, entity_type: entity_type}, batch) do
    case batch.copy_place do
      nil ->
        false

      {copy_seq, _transaction_id, _copy_at} ->
        %{replica_id: replica_id} = Ref.get()

        referrers =
          entity_type
          |> EntityOperations.referrers(id)
          |> Enum.reject(&match?({_kind, ^entity_type, _relationship, ^id}, &1))

        writers = Oplog.reference_writers_after(referrers, id, copy_seq, replica_id)

        rest =
          referrers
          |> Enum.reject(&set_by_other?(&1, writers, replica_id))
          |> Enum.map(fn {_kind, type, _relationship, referrer_id} -> {type, referrer_id} end)
          |> Enum.uniq()
          |> Enum.reject(&MapSet.member?(batch.dropped, &1))

        referrers != [] and
          (rest == [] or Record.dropped_since(rest, replica_id, batch.answered_through) == rest)
    end
  end

  # A row pointing at the deleted one was unseen by its writer when the reference was last set after
  # the copy, by a write of no batch of the writer's replica - one of those is the writer's own even
  # when its copy hasn't caught up with it. What else changed on the row, and who changed it, doesn't
  # count.
  defp set_by_other?(referrer, writers, replica_id) do
    Map.has_key?(writers, referrer) and writers[referrer] != replica_id
  end

  defp copy_seq({seq, _transaction_id, _at}), do: seq

  defp copy_seq(nil), do: nil

  # A write pointing at a row deleted after its writer's copy brings the row back, as the delete
  # left it, before anything reads it: the writer still held it, so the write is no mistake, and
  # refusing it would lose the write. Each comes back in a savepoint of its own with the rows it
  # points at that were deleted after the copy too, and only when the acting user may read it once
  # it's back. A row that can't come back - deleted at or before the copy, under another model or
  # by a batch of the writer's own replica, which knew it was gone, a unique value taken since, a
  # target that can't come back, a row the user may not read - leaves nothing behind, and the write
  # is refused as before, for a target that isn't there. Neither does a job, whose framework fields
  # would come back and could have it run again, nor a user, whose deleted account would be one to
  # sign in to again. A row's to-many edges don't come back: their targets may be gone. Nothing is
  # asked of a batch whose copy has no place in this log, no copy included.
  defp restore_targets([], _batch), do: :ok

  defp restore_targets(_targets, %{copy_place: nil}), do: :ok

  defp restore_targets(targets, batch) do
    copy_seq = copy_seq(batch.copy_place)

    targets
    |> Enum.filter(&absent?/1)
    |> Enum.each(&restore_deleted(&1, copy_seq, []))
  end

  # Read like the writer reads a target, so a row found stays until the batch ends.
  defp absent?({entity_type, id}),
    do: EntityOperations.get(entity_type, id, lock: :key_share) == nil

  # The given ones are the rows whose restore led here, so a chain that leads back to one of them
  # ends rather than going round. Given the stamp of a write of the row itself, the row stays only
  # when the write is newer than its delete: an older one is answered as such, with nothing restored.
  # A row deleted again while it came back is read once more, from the newer delete. One another
  # writer brought back meanwhile isn't restored, and what its chain restored is rolled back: the
  # caller reads it as the row that stands.
  defp restore_deleted(target, copy_seq, restoring, stamp \\ nil) do
    case restore_deleted_once(target, copy_seq, restoring, stamp) do
      {:error, :deleted_again} -> restore_deleted(target, copy_seq, restoring, stamp)
      result -> result
    end
  end

  defp restore_deleted_once({entity_type, id} = target, copy_seq, restoring, stamp) do
    Connection.transaction(fn ->
      %{replica_id: replica_id} = Ref.get()

      with false <-
             Reflection.job?(entity_type) or Reflection.user_entity?(entity_type) or
               target in restoring,
           {entity, _delete_seq} = deleted <-
             EntityOperations.deleted_since(entity_type, id, copy_seq, replica_id),
           :ok <- restore_chain(entity, copy_seq, [target | restoring]),
           {:ok, row} <- EntityOperations.restore(deleted),
           true <- Auth.can?(Context.actor_user_id(), :read, row),
           :newer <- weigh_against_delete(stamp, entity) do
        row
      else
        :older_than_delete -> Connection.rollback(:older_than_delete)
        {:error, :deleted_again} -> Connection.rollback(:deleted_again)
        _not_restored -> Connection.rollback(:not_restored)
      end
    end)
  end

  defp weigh_against_delete(nil, _entity), do: :newer

  defp weigh_against_delete(stamp, entity),
    do: if(stamp > entity.__meta__.stamp, do: :newer, else: :older_than_delete)

  # Each target is checked for absence only when its turn comes: one the row points at twice, or
  # that an earlier target's chain brought back, is there by then. One whose restore fails is read
  # once more, as a concurrent batch can have brought it back since.
  defp restore_chain(%entity_type{id: id} = entity, copy_seq, restoring) do
    entity_type
    |> to_one_targets(id, Map.from_struct(entity))
    |> Enum.reduce_while(:ok, fn target, :ok ->
      with true <- absent?(target),
           {:error, _reason} <- restore_deleted(target, copy_seq, restoring),
           true <- absent?(target) do
        {:halt, :error}
      else
        _present_or_restored -> {:cont, :ok}
      end
    end)
  end

  # The rows the given values point at through to-one references, one of the row's own type with
  # its id aside: the row isn't there yet when it's being created. An id that isn't one is left to
  # the writer, which refuses it.
  defp to_one_targets(entity_type, own_id, values) do
    for {name, target_type, _opts} <- entity_type.__relationships__(),
        not is_list(target_type),
        target_id = Map.get(values, String.to_existing_atom("#{name}_id")),
        target_id != nil,
        not (target_type == entity_type and target_id == own_id),
        Validator.attribute_value_valid?(target_id, :id),
        do: {target_type, target_id}
  end

  # The rows the given edges add links to, the row itself aside, as in to_one_targets/3: bringing it
  # back would take the id its create is about to use.
  defp edge_targets(entity_type, own_id, edges) do
    for {{relationship, target_id}, :add} <- edges,
        target_type = Entity.related_type(entity_type, relationship),
        not (target_type == entity_type and target_id == own_id),
        Validator.attribute_value_valid?(target_id, :id),
        do: {target_type, target_id}
  end

  # Every column the row holds a revision of, which is every column a delete would have taken.
  defp stored_columns(row) do
    row.__meta__.revisions
    |> Map.keys()
    |> Enum.sort()
  end

  # The settled fields of each write, by its place in the batch as sent.
  defp settled_fields(%{settled: nil}), do: nil

  defp settled_fields(%{positions: positions, settled: settled}) do
    Map.new(settled, fn {place, fields} ->
      {position_key(positions, String.to_integer(place)), Map.keys(fields)}
    end)
  end

  # The revisions the settled fields of each row had when the batch was rewritten. Two writes of a row can
  # have read different ones.
  defp settled_revisions(writes) do
    writes
    |> Enum.filter(&(&1.settled != %{}))
    |> Enum.group_by(&{&1.entity_type, &1.entity_id}, & &1.settled)
    |> Map.new(fn {row, settled} -> {row, Enum.flat_map(settled, &Map.to_list/1)} end)
  end

  # The stamp of each field the row made has of the batch, given the place of the write that sent it last.
  # Read off the batch as it arrived, as a write whose values all went to the row is gone, and checked here,
  # as only the rewritten writes are checked otherwise. One that doesn't pass leaves the row's own stamp, and
  # so does one before it, as no field of the row may be older than the reference was when it was empty.
  defp sent_stamps(write, sent, arrived, clock_allowance_ms) do
    Map.new(sent, fn {name, position} ->
      sent_write = elem(arrived, position)
      stamp = sent_write["stamp"]

      valid? =
        is_integer(stamp) and stamp > write.stamp and
          not clock_off?(
            %Write{base_revisions: seen_revisions(sent_write), stamp: stamp},
            clock_allowance_ms
          )

      {String.to_existing_atom(name), if(valid?, do: stamp, else: write.stamp)}
    end)
  end

  # The revisions the write says it saw, as it arrived, so what isn't one is passed over.
  defp seen_revisions(%{"base_revisions" => %{} = base_revisions}),
    do: Map.filter(base_revisions, fn {_name, revision} -> is_integer(revision) end)

  defp seen_revisions(_write), do: %{}

  defp same_values?(write, other, fields) do
    Enum.all?(fields, fn field ->
      is_map_key(write.new_data, field) and is_map_key(other.new_data, field) and
        write.new_data[field] == other.new_data[field]
    end)
  end

  # Whether the given sent data has the given fetched value under the given name. It's read as the type first,
  # as some values, like a date, are sent as text.
  defp sent_as?(sent_data, name, type, fetched) do
    with {:ok, sent} <- Map.fetch(sent_data, name),
         {:ok, _value} = decoded <- Codec.decode_wire(sent, type) do
      decoded == fetched
    else
      :error -> false
    end
  end

  # The batch as a resend has it is whatever its sender chose, so the write may not be there.
  defp sent_write(sent_writes, position) do
    index = String.to_integer(position)

    if index < tuple_size(sent_writes), do: elem(sent_writes, index)
  end

  # Violations name the fields they're about. An exception names none.
  defp spelled_reason(%_struct{} = reason, _names), do: reason

  # The old names come from the migration history, so they're bounded by the files.
  # sobelow_skip ["DOS.StringToAtom"]
  defp spelled_reason(violations, names) when is_map(violations) and names != %{} do
    Map.new(violations, fn
      {field, messages} when is_atom(field) ->
        case Map.fetch(names, Atom.to_string(field)) do
          # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
          {:ok, old_name} -> {String.to_atom(old_name), messages}
          :error -> {field, messages}
        end

      entry ->
        entry
    end)
  end

  defp spelled_reason(reason, _names), do: reason

  # The answer travels as JSON and is stored as jsonb, where every key is a string - so it is
  # spelled that way here, and the map a caller reads is the map a client reads whichever side it
  # was built on.
  defp stringify(data), do: Map.new(data, &stringify_entry/1)

  defp stringify_entry({:"$revisions", revisions}), do: {"$revisions", stringify(revisions)}

  defp stringify_entry({name, value}), do: {Atom.to_string(name), value}

  # The fields of each key of the row the given refusal says another row has the values of.
  defp taken_keys(reason) when is_map(reason) and not is_struct(reason) do
    reason
    |> Enum.flat_map(fn {field, messages} ->
      Enum.flat_map(messages, fn
        :unique -> [[field]]
        {:unique, fields} -> [fields]
        _other_message -> []
      end)
    end)
    |> Enum.uniq()
  end

  defp taken_keys(_reason), do: []

  # A batch built against an older model is first answered from its record, before anything is
  # rewritten: a resend after a further deploy answers what it answered the first time, even when
  # the model it was built against can no longer be placed. A model that can't be placed is a
  # build too old - or too new, or one whose digest stands for models that use a name differently -
  # to say what its writes mean, answered as before. Otherwise the batch is rewritten into the
  # current model's names and runs as any other, and its answer goes back in its own terms.
  defp translate_and_apply(raw, server_struct, clock_allowance_ms) do
    record_actor_id = Auth.canonical_id(server_struct.user_id)

    case recorded_translated_answer(raw, record_actor_id) do
      nil -> translate_new(raw, server_struct, clock_allowance_ms)
      answer -> answer
    end
  end

  defp recorded_translated_answer(raw, actor_id) do
    case Envelope.identity(raw) do
      {:ok, identity} -> recorded_answer(identity, raw, actor_id)
      :error -> nil
    end
  end

  # A batch whose rows were made for references set meanwhile, or that settles fields changed meanwhile, is
  # rewritten again, from what stands now. One that never gets through answers nothing, so nothing of it is
  # lost and its sender sends it again. What the first rewriting found unchanged stays so: compared with a row
  # changed meanwhile, a value sent back as the tab was given it would pass for an edit.
  defp translate_new(
         raw,
         server_struct,
         clock_allowance_ms,
         attempt \\ %{
           isolates?: true,
           last?: false,
           left: @max_translations,
           logs_elsewhere?: true,
           moves_left: @max_moves,
           refused: [],
           settles?: true,
           unchanged: nil,
           ways: %{}
         }
       )

  defp translate_new(raw, _server_struct, _clock_allowance_ms, %{left: 0}) do
    raise "batch #{raw["replica_id"]}/#{raw["seq"]} makes rows for references, or settles fields, other saves kept changing"
  end

  defp translate_new(raw, server_struct, clock_allowance_ms, attempt) do
    case History.steps_since(raw["data_model_digest"]) do
      {:ok, steps} ->
        actor_id = Auth.canonical_id(server_struct.user_id)

        raw
        |> Translation.translate(
          steps,
          actor_id,
          attempt.unchanged,
          earlier_steps(raw),
          points(raw),
          as_filled: if(attempt.settles?, do: %{}),
          isolates?: attempt.isolates?,
          logs_elsewhere?: attempt.logs_elsewhere?,
          ways: attempt.ways
        )
        |> apply_rewriting(raw, server_struct, clock_allowance_ms, attempt)

      _unknown ->
        {:ok, rejection(nil, :unknown_data_model)}
    end
  end

  defp earlier_steps(%{"data_model_digest" => data_model_digest}),
    do: fn -> History.steps_before(data_model_digest) end

  defp points(%{"data_model_digest" => data_model_digest}),
    do: fn -> History.points_since(data_model_digest) end

  # A record with nothing on what was settled has a resend settle nothing either.
  defp put_settling(info, true), do: info

  defp put_settling(info, false), do: %{info | settled: nil}

  # A write of something deleted since is refused before its writes are parsed, and they're kept as
  # they arrived like any refusal's. A batch whose own fields are wrong was wrong as it arrived, and is
  # answered as the parse answers it.
  defp refuse_untranslated(raw, server_struct, answer) do
    header =
      raw
      |> Map.put("writes", [])
      |> Envelope.parse()

    case header do
      {:ok, envelope} ->
        keep_refused(envelope, raw, Auth.canonical_id(server_struct.user_id), answer)

      {:error, message} ->
        {:invalid, message}
    end
  end

  # The row an answer is built from, less what the batch's later writes moved its counters by. The
  # browser applies those writes after this one's answer, adding each amount to whatever it holds,
  # so answering the counter as it stands would count them twice. What comes back isn't always a
  # value the row held, only the one the browser starts from; the revisions are the batch's last,
  # so a later write's set the server already applied isn't applied again on top. When a frame
  # carrying the row lands first, the browser applies none of the batch's writes to it and files
  # nothing of the answer, so the values never show.
  defp without_later_moves(
         row,
         %Write{entity_id: entity_id, entity_type: entity_type},
         later_writes
       ) do
    later_writes
    |> Enum.filter(
      &(&1.op == :update and &1.entity_type == entity_type and &1.entity_id == entity_id)
    )
    |> Enum.flat_map(& &1.attribute_ops)
    |> Enum.reduce(row, fn {name, {:increment, amount}}, row ->
      Map.update!(row, name, &(&1 - amount))
    end)
  end

  # The attempt after the given one that reads no other row's deleted field from the oplog, unless to settle
  # one.
  defp without_other_rows(attempt), do: %{attempt | logs_elsewhere?: false, settles?: true}

  # The values are the user's, so the log names only where they were headed.
  defp warn_untranslated_values(%{info: info, sent: sent}) do
    for {position, fields} <- info.untranslated_values do
      entity_type = sent_write(sent, position)["entity_type"]

      {attribute_ops, values} = Map.pop(fields, "$attribute_ops", %{})

      names =
        (Map.keys(values) ++ Map.keys(attribute_ops))
        |> Enum.uniq()
        |> Enum.sort()
        |> Enum.join(", ")

      Logger.warning(
        "Hologram left out #{names} of an older build's write to #{entity_type}: no current write can carry them"
      )
    end

    :ok
  end

  # The options that rewrite a resend the way its batch was. A record of an older version doesn't say whether the
  # batch was rewritten as a whole, so that's tried when its writes rewritten each by its own way come to others
  # than the recorded ones.
  defp ways_opts(recorded) do
    case Map.fetch(recorded, "ways") do
      {:ok, nil} -> [[isolates?: false]]
      {:ok, ways} -> [[ways: ways]]
      :error -> [[isolates?: true], [isolates?: false]]
    end
  end

  # The revisions a delete of the row is weighed against.
  defp weighed_revisions(%{__struct__: entity_type, __meta__: %{revisions: revisions}}) do
    if Reflection.job?(entity_type) do
      Map.drop(revisions, Job.framework_field_names())
    else
      revisions
    end
  end

  # The edges an old batch's updates of a to-one became, as it's a to-many now, each with its own
  # index, the place of its update in the batch as sent and the target the update set.
  defp widened_references(_writes, nil), do: []

  defp widened_references(writes, %{info: info, sent: sent}) do
    for {{%Write{op: op} = write, position}, index} <-
          writes
          |> Enum.zip(info.positions)
          |> Enum.with_index(),
        op in [:add_relationship, :delete_relationship],
        key = Integer.to_string(position),
        %{"op" => "update", "new_data" => %{} = new_data} <- [sent_write(sent, key)],
        field = widened_field(info, index, key, Atom.to_string(write.relationship)),
        is_map_key(new_data, field) do
      write
      |> Map.take([:entity_id, :entity_type, :relationship])
      |> Map.merge(%{index: index, position: position, sent: new_data[field]})
    end
  end

  # The reference field the write sent what the edge holds under, of the write's own row or of another one
  # its value moved to.
  defp widened_field(info, index, position, relationship) do
    key = Integer.to_string(index)

    case info.moved do
      %{^key => %{^relationship => names}} -> List.first(names)
      _own -> info.names[position][relationship]
    end
  end

  # An answer's row, keyed the way a frame keys one, for the lens to read. A key naming no field
  # this node knows names none the lens could translate either.
  defp wire_atoms(entry) do
    Enum.reduce(entry, %{}, fn
      {"$revisions", revisions}, acc ->
        Map.put(acc, :"$revisions", wire_atoms(revisions))

      {key, value}, acc ->
        case existing_atom(key) do
          nil -> acc
          atom -> Map.put(acc, atom, value)
        end
    end)
  end

  # Whether the given write's values of the given fields win over what its row holds. It's asked after the batch was
  # rolled back, so an edit saved since can only make another row the one to go without.
  defp wins_merge?(%Write{op: :update} = write, fields) do
    case EntityOperations.get(write.entity_type, write.entity_id) do
      nil ->
        true

      row ->
        {_winners, lost} =
          write.new_data
          |> Map.take(fields -- Map.keys(write.settled))
          |> Merge.resolve(write.base_revisions, write.stamp, row.__meta__.revisions)

        lost == []
    end
  end

  defp wins_merge?(_write, _fields), do: true

  # Three things a browser can't know before it sends, answered as refusals of the write because
  # raising would have it retry them forever. An edge's target may be gone: deleted while the device
  # was offline, or a create of this device's that was refused. A create's id may be taken: a form
  # that made its id once and was submitted twice, or a derived id made on a second device. And the
  # signed-in user's own row may be gone, which the grant a create hands its creator runs into.
  defp write_refusal(
         %Postgrex.Error{postgres: %{code: :foreign_key_violation, constraint: constraint}},
         %Write{entity_type: entity_type}
       ) do
    mapping = DB.mapping()
    %{join_tables: join_tables} = Map.fetch!(mapping, entity_type)

    case Enum.find(join_tables, &(&1.target_fk_constraint == constraint)) do
      %{relationship: relationship} -> %{relationship => [:not_found]}
      nil -> granter_refusal(mapping, constraint)
    end
  end

  defp write_refusal(
         %Postgrex.Error{postgres: %{code: :unique_violation, constraint: constraint}},
         %Write{op: :create, entity_type: entity_type}
       ) do
    if Map.fetch!(DB.mapping(), entity_type).pk_constraint == constraint do
      %{id: [:unique]}
    end
  end

  defp write_refusal(_error, _write), do: nil
end
