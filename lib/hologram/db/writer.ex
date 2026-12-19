defmodule Hologram.DB.Writer do
  @moduledoc false

  # The executors behind the DB verbs' struct forms: resolve a struct's claim, evaluate it
  # inside the transaction against the row as it stands, and apply the pending write through
  # EntityOperations. An update is judged by the fields it changes: each has to be covered by an
  # update rule that holds - a field-limited line covering it, or a line covering the whole row. The
  # evaluation holds the grant rows its answer rests on, and the related rows its delegations read,
  # until the transaction ends, so the authority a write was judged on is still there when it
  # commits.
  # A transaction the verb opens and PostgreSQL aborts as a deadlock victim is run again, so the
  # verb answers the way it would have a moment later. Inside a caller's transaction the error
  # propagates to it instead.
  # EntityOperations itself stays claim-blind, so the framework's own writes (a grant under an
  # acting user) reach it as they always have. What the executors resolve is set around its calls
  # alone, for the oplog to record, so a rule's own code never runs under it.
  #
  # A rule reading the row after the change (new()) is judged on that row: the stored one with what
  # the write states applied. A batch's write is judged twice, on what it states before the merge
  # and on what the merge lets through when it reaches update/2, since a client picks its stamp and
  # can make one value lose on purpose. A value that can't be on the row - it fails its declaration
  # or names a row that doesn't exist - reads as the stored one, and the executor answers it with
  # its violations.
  #
  # A rule reads a reference naming no row as nil, and another transaction can commit that row
  # before the write's foreign key check finds it: a write that then lands on it went through on a
  # row no rule judged, so it's refused and rolled back. An update learns which targets were absent
  # from its own judging; an evaluated create reads every reference it sets and every target it links
  # before its rule does.

  require Hologram.Query

  alias Hologram.Auth
  alias Hologram.Auth.Context
  alias Hologram.DB
  alias Hologram.DB.Authority
  alias Hologram.DB.Clock
  alias Hologram.DB.Connection
  alias Hologram.DB.EntityOperations
  alias Hologram.Entity
  alias Hologram.Entity.Metadata
  alias Hologram.Entity.Model
  alias Hologram.Entity.Validator
  alias Hologram.Job
  alias Hologram.Job.Runner
  alias Hologram.MisuseError
  alias Hologram.Policy
  alias Hologram.Query
  alias Hologram.Reflection

  # What a write no rule reading the row after the change covers is judged with.
  @not_judged %{absent: [], clock_stamp: nil, invalid: [], new_row: nil, unjudged: []}

  @doc false
  @spec cancel(struct) :: :ok
  def cancel(%job_type{id: id, __meta__: %Metadata{claim: claim}}) do
    cancel_row(job_type, id, claim)
  end

  # Naming the job by type and id carries no claim, so this is cancel/1 of a struct that carries none.
  @doc false
  @spec cancel(module, String.t()) :: :ok
  def cancel(job_type, id), do: cancel_row(job_type, id, nil)

  # The given revisions are stored in place of the write's stamp, see EntityOperations.create/2.
  #
  # The links recorded on the struct are written with the row, under the create's rule alone: it
  # covers everything the row is created with, so no update rule is asked about them.
  @doc false
  @spec create(struct, %{atom => non_neg_integer}) ::
          {:ok, struct} | {:error, %{atom => list(atom | {atom, any})}}
  def create(entity, revisions \\ %{}) do
    # Filled before anything reads the entity, so the rules and the validation judge the values the
    # write leaves.
    filled = Entity.fill_server_only(entity)

    refuse_server_only_placeholder!(entity.__struct__, filled)

    stamped = stamp_job(filled)

    {:ok, result} =
      Connection.retry_on_deadlock(fn ->
        authority = authority(stamped)

        if authority == :rules do
          # The row being inserted is the struct in hand, so the claim is evaluated against it -
          # inside the transaction the insert runs in, which is what holds the grants the answer
          # rests on, and the related rows its delegations read, until the row lands. The
          # targets of its references and links are read first: one found stays locked for the
          # rule, and one missing refuses the create if it lands. Read after the rule, a target
          # committed in between would be found while the rule judged it absent.
          absent = absent_targets(stamped)

          evaluate_operation!(:create, stamped)

          stamped
          |> insert_as(authority, revisions)
          |> refuse_absent_targets!(stamped, absent)
        else
          insert_as(stamped, authority, revisions)
        end
      end)

    result
  end

  @doc false
  @spec delete(struct) ::
          :ok | {:error, {:referenced_by, %{entity_type: module, relationship: atom}}}
  def delete(entity) do
    delete_row(entity, fn -> authority(entity) end)
  end

  # Naming the row by type and id carries no claim, so in a session this is delete/1 of a
  # struct that carries none - the verb's own operation, evaluated against the locked row.
  # With no session there is nothing to evaluate and the row is deleted raw, inside a transaction
  # of the verb's own, so a deadlock PostgreSQL resolves against it is rerun like any other.
  @doc false
  @spec delete(module, String.t()) ::
          :ok | {:error, {:referenced_by, %{entity_type: module, relationship: atom}}}
  def delete(entity_type, id) do
    authority = Authority.resolve(nil)

    if authority == :rules do
      entity = %{struct!(entity_type) | id: id}

      delete_row(entity, fn -> authority end)
    else
      {:ok, applied} =
        Connection.retry_on_deadlock(fn -> delete_as(entity_type, id, [], authority) end)

      applied
    end
  end

  # With `return: :entity` a successful update answers {:ok, entity} - see read_back/3 - and
  # without it :ok, so a caller that doesn't use the entity pays for no read.
  #
  # The edges are logged under the struct's stamp, as the fields are. The :edge_stamp option gives the
  # one of a call with edges alone, whose struct carries none.
  @doc false
  @spec update(struct, keyword) ::
          :ok
          | {:ok, Entity.t() | nil}
          | {:error, :entity_not_found | %{atom => list(atom | {atom, any})}}
  def update(entity, opts \\ []) do
    %Metadata{attribute_ops: attribute_ops, relationship_ops: relationship_ops, stamp: stamp} =
      entity.__meta__

    if attribute_ops == %{} and relationship_ops == %{} do
      raise MisuseError,
        message:
          "update takes recorded changes - put values with put_attribute, move counters with " <>
            "increment or decrement, and edges with add_relationship or delete_relationship. " <>
            "A field set directly on the struct is not recorded: writing the whole struct " <>
            "would overwrite concurrent changes to fields you didn't touch."
    end

    entity_type = entity.__struct__

    refuse_framework_fields!(entity_type, Map.keys(attribute_ops))

    {attribute_changes, attribute_deltas} = split_attribute_ops(attribute_ops)

    refuse_server_only_placeholder!(entity_type, attribute_changes)

    fields = changed_fields(entity_type, Map.keys(attribute_ops), Map.keys(relationship_ops))

    change = %{
      deltas: attribute_deltas,
      edges: relationship_ops,
      stamp: stamp,
      values: attribute_changes
    }

    {:ok, applied} =
      with_locked_row(entity_type, entity.id, fn row ->
        authority = authority(entity)
        judged = evaluate_update!(authority, row, fields, change)

        authority
        |> Authority.with_authority(fn ->
          apply_update(
            entity_type,
            entity.id,
            change,
            stamp_opts(stamp, judged.clock_stamp),
            stamp_opts(opts[:edge_stamp] || stamp, judged.clock_stamp)
          )
        end)
        |> refuse_unjudged_targets!(row, judged)
        |> answer(entity_type, entity.id, authority, opts)
      end)

    applied
  end

  # The type-indexed twin of update/2: no struct, so no recorded changes and no claim - the
  # changes are given outright and judged by the fields they name. With no session the row is
  # updated raw, inside a transaction of the verb's own, so a deadlock PostgreSQL resolves against
  # it is rerun like any other.
  @doc false
  @spec update(module, String.t(), map | keyword, keyword) ::
          :ok
          | {:ok, Entity.t() | nil}
          | {:error, :entity_not_found | %{atom => list(atom | {atom, any})}}
  def update(entity_type, id, changes, opts \\ []) do
    # Before the names are judged, which calls a job's framework field unknown when the model gives
    # it no column.
    refuse_framework_fields!(entity_type, change_names(changes))

    EntityOperations.validate_update!(entity_type, changes)

    names = change_names(changes)

    refuse_server_only_placeholder!(entity_type, Map.new(changes))

    authority = Authority.resolve(nil)

    if authority == :rules do
      fields = changed_fields(entity_type, names, [])
      change = %{deltas: %{}, edges: %{}, stamp: nil, values: Map.new(changes)}

      {:ok, applied} =
        with_locked_row(entity_type, id, fn row ->
          judged = check_fields!(row, fields, change)

          entity_type
          |> update_as(id, changes, clock_opts(judged.clock_stamp), authority)
          |> refuse_unjudged_targets!(row, judged)
          |> answer(entity_type, id, authority, opts)
        end)

      applied
    else
      {:ok, applied} =
        Connection.retry_on_deadlock(fn ->
          entity_type
          |> update_as(id, changes, [], authority)
          |> answer(entity_type, id, authority, opts)
        end)

      applied
    end
  end

  @doc false
  @spec check_delete!(struct) :: :ok
  # The delete verb's own check, for the batch applier to make before the merge: a delete the merge
  # drops still answers with the row it lost to, which is an answer for whoever may delete it. The
  # write is a client's, so it is judged whether or not anyone is signed in.
  def check_delete!(row), do: evaluate_operation!(:delete, row)

  @doc false
  @spec check_update!(
          struct,
          %{atom => any},
          %{atom => integer},
          %{{atom, String.t()} => :add | :delete},
          pos_integer | nil
        ) :: list(atom)
  # The update verb's own check of what a client's call states - its values, its amounts and its
  # to-many edges - for the batch applier to make before the merge: whether a write is refused
  # must not turn on which of its values lose to another writer's, and a write whose every value
  # loses still answers with the columns it lost to. Judged whether or not anyone is signed in, as
  # every client write is. Returns the columns a rule reading the row after the change couldn't
  # judge the stated value of: what stands in one of them isn't an answer this check gave.
  def check_update!(row, values, deltas, edges, stamp) do
    names = Map.keys(values) ++ Map.keys(deltas)
    fields = changed_fields(row.__struct__, names, Map.keys(edges))
    change = %{deltas: deltas, edges: edges, stamp: stamp, values: values}

    check_fields!(row, fields, change).unjudged
  end

  @doc false
  @spec stamp_job(struct) :: struct
  # A job records who enqueued it, and that is a fact of the write rather than of the struct: the
  # ambient actor as a user entity's id at the moment it is written, nobody on the trusted tier or
  # for an actor no user entity can be, which is any actor in an app with no user entity type, and
  # whether it runs as that user, a visitor or the server.
  # Stamped before the claim is evaluated, so a policy naming either field judges the value the row
  # will hold - and stamped over whatever the struct carries, the way the executor stamps the
  # timestamps.
  #
  # It is due from now, by this node's clock: a browser's own clock can be set as far back as it
  # likes, and the queue is ordered by this time, so a job it wrote must not be able to jump it.
  def stamp_job(entity) do
    if Reflection.job?(entity.__struct__) do
      actor_id = if Model.user_entity(), do: Context.actor_entity_id()

      %{
        entity
        | actor_id: actor_id,
          actor_kind: actor_kind(entity, actor_id),
          scheduled_at: DateTime.utc_now()
      }
    else
      entity
    end
  end

  # Who a job whose recorded user is the given id runs as.
  defp actor_kind(job, nil), do: if(run_as_server?(job), do: :server, else: :visitor)

  defp actor_kind(_job, _actor_id), do: :user

  # The links recorded on a row being created. A recorded delete changes nothing: a new row has no
  # links to remove.
  defp added_links(entity) do
    Map.filter(entity.__meta__.relationship_ops, fn {_key, op} -> op == :add end)
  end

  defp apply_relationship_op(:add, entity_type, id, relationship_name, target_id, opts) do
    EntityOperations.add_relationship(entity_type, id, relationship_name, target_id, opts)
  end

  defp apply_relationship_op(:delete, entity_type, id, relationship_name, target_id, opts) do
    EntityOperations.delete_relationship(entity_type, id, relationship_name, target_id, opts)
  end

  # Sorted by key, so a struct carrying several edge changes applies them in one order rather
  # than the map's.
  defp apply_relationship_ops(entity_type, id, relationship_ops, opts) do
    relationship_ops
    |> Enum.sort()
    |> Enum.each(fn {{relationship_name, target_id}, op} ->
      apply_relationship_op(op, entity_type, id, relationship_name, target_id, opts)
    end)
  end

  # The attribute changes go first and the edges follow, all inside one transaction: a refused
  # value leaves the edges unapplied, and an edge that raises takes the values with it.
  defp apply_update(entity_type, id, change, attribute_opts, edge_opts) do
    case update_attributes(entity_type, id, change.values, change.deltas, attribute_opts) do
      :ok -> apply_relationship_ops(entity_type, id, change.edges, edge_opts)
      {:error, violations} -> {:error, violations}
    end
  end

  defp cancel_as(row, authority) do
    Authority.with_authority(authority, fn -> Runner.cancel(row) end)
  end

  # The rules are judged whatever the job's status is, so cancelling a job that has ended tells
  # someone who may not cancel it nothing. No row is nothing to authorize against, as for a delete.
  #
  # Locked FOR NO KEY UPDATE, like the claim and the outcome write it competes with for the row: the
  # first to commit wins, and the other then reads the row as it was committed.
  defp cancel_row(job_type, id, claim) do
    {:ok, :ok} =
      Connection.retry_on_deadlock(fn ->
        case EntityOperations.get(job_type, id, lock: :no_key_update) do
          nil ->
            :ok

          row ->
            authority = Authority.resolve(claim)

            evaluate!(authority, :cancel, row)

            cancel_as(row, authority)
        end
      end)

    :ok
  end

  # The executor returns what the row IS - the metadata the struct carried toward the write is
  # consumed here, and the stamped entity a create answers with starts over. The stamp goes
  # through: it does not describe the write, it is the revision the write is to be stored under,
  # and the insert is the only thing that can apply it.
  defp clean(entity) do
    %{entity | __meta__: %Metadata{stamp: entity.__meta__.stamp}}
  end

  # Which authority the write is on: the rules are evaluated for :rules alone. A trust claim is the
  # server's own and evaluates nothing. A client claim is a write a browser sent, the verb's own
  # operation evaluated whether or not a session is set: a client is never the trusted tier. No
  # claim in a session is the verb's own operation on the session user's authority, with the
  # anonymous semantics for a signed-out visitor, which is what keeps every write a session makes
  # evaluated. No claim and no session is the trusted tier, and writes raw.
  defp authority(%{__meta__: %Metadata{claim: claim}}), do: Authority.resolve(claim)

  defp answer(:ok, entity_type, id, authority, opts) do
    if opts[:return] == :entity, do: {:ok, read_back(entity_type, id, authority)}, else: :ok
  end

  defp answer(result, _entity_type, _id, _authority, _opts), do: result

  defp delete_as(entity_type, id, opts, authority) do
    Authority.with_authority(authority, fn -> EntityOperations.delete(entity_type, id, opts) end)
  end

  # The authority is a function, called once the row is found and locked.
  defp delete_row(entity, authority_fun) do
    entity_type = entity.__struct__

    {:ok, applied} =
      Connection.retry_on_deadlock(fn ->
        # No row is nothing to authorize against, and deleting an id that names none is a no-op
        # through the type-indexed verb too.
        case EntityOperations.get(entity_type, entity.id, lock: :update) do
          nil ->
            :ok

          row ->
            authority = authority_fun.()

            evaluate!(authority, :delete, row)

            delete_as(entity_type, entity.id, stamp_opts(entity.__meta__.stamp, nil), authority)
        end
      end)

    applied
  end

  defp evaluate!(authority, operation, row) do
    if authority == :rules, do: evaluate_operation!(operation, row), else: :ok
  end

  # Asked with :held, so the grant rows the answer rests on, and the related rows its delegations
  # read, stay as read until the write's transaction ends - every caller of this runs inside one.
  defp evaluate_operation!(operation, row) do
    if Auth.can_from?(Context.actor_user_id(), operation, row, :held) do
      :ok
    else
      raise_denied!(operation, row)
    end
  end

  defp raise_denied!(operation, row) do
    raise Hologram.AccessDeniedError,
      message: "not allowed to #{operation} #{inspect(row.__struct__)} #{inspect(row.id)}"
  end

  # The reference fields a create sets to an id no row holds yet, and the to-many relationships it
  # links such an id by. Each target found is read FOR KEY SHARE, the lock the foreign key check of
  # the insert or of the link takes on it a moment later anyway, so the create waits on nothing it
  # wouldn't have waited on: the target can't be deleted or re-keyed until the commit, and the
  # rule's own read of it holds its values. An invalid id is left to the write, which answers a
  # reference with violations and raises for a link. So is the id of the row being inserted, which no
  # other transaction can commit and which this read would always find missing: the rule judges that
  # target on the row in hand. Only a target of the row's own type can be it: an id the row shares
  # with a row of another type is read like any other, since another transaction can commit that
  # row.
  defp absent_targets(%entity_type{} = entity) do
    references =
      for {name, target_type, _opts} <- entity_type.__relationships__(),
          not is_list(target_type),
          field = String.to_existing_atom("#{name}_id"),
          target_id = Map.fetch!(entity, field),
          target_absent?(entity, target_type, target_id) do
        field
      end

    links =
      for {{name, target_id}, :add} <- Enum.sort(entity.__meta__.relationship_ops),
          target_type = Entity.related_type(entity_type, name),
          target_absent?(entity, target_type, target_id) do
        name
      end

    references ++ links
  end

  # What DB.read answers for the row right after the update, read inside the update's own
  # transaction, so no other write lands in between. A write the rules judged reads through the
  # user's policies, so an update that takes away the user's read access answers nil. A trusted
  # write, or one outside a session, reads raw and always finds the row.
  defp read_back(entity_type, id, :rules), do: DB.read(entity_type, id)

  defp read_back(entity_type, id, _authority) do
    entity_type
    |> Query.filter(id: ^id)
    |> Query.one()
    |> Query.trust()
    |> DB.read()
  end

  # A create can land with a reference or a link whose target its rule read as absent. The rule
  # didn't judge that row, so the create is refused and rolled back with its oplog entries and its
  # creator's grants. Worded as the rule's own refusal, since whether a row exists isn't something a
  # refusal may say. A create a reference's foreign key refused answers with its violations, as it
  # would have anyway.
  defp refuse_absent_targets!({:ok, _created}, entity, [_name | _rest]) do
    raise_denied!(:create, entity)
  end

  defp refuse_absent_targets!(result, _entity, _absent), do: result

  # The fields an update changes, as allow lines name them: an attribute by its name, a to-one by
  # its relationship's rather than its reference field's, a to-many by its own.
  defp changed_fields(entity_type, attribute_names, relationship_op_keys) do
    attribute_fields = Policy.changed_field_names(entity_type, attribute_names)
    relationship_fields = Enum.map(relationship_op_keys, fn {name, _target_id} -> name end)

    Enum.uniq(attribute_fields ++ relationship_fields)
  end

  # The names the given changes set - the entries that aren't pairs are left for the checks that
  # refuse them.
  defp change_names(changes), do: for({name, _value} <- changes, do: name)

  # Asked with :held, as an operation is, so what the answer rests on stays as read until the write
  # commits. A refusal names every field no rule lets the acting user change.
  defp check_fields!(row, fields, change) do
    judged = judge_change(row, fields, change)

    case Auth.uncovered_fields(Context.actor_user_id(), row, fields, :held, judged.new_row) do
      [] ->
        judged

      uncovered ->
        raise_uncovered!(row, uncovered, judged.invalid)
    end
  end

  # A target the rules read as absent can be committed by another transaction before the write's
  # foreign key check, and no lock can hold a row that isn't there. A write that went through with
  # one lands on a row no rule judged, so it's refused and rolled back. Worded as any refusal,
  # since whether a row exists isn't something a refusal may say.
  defp refuse_unjudged_targets!(:ok, row, %{absent: [_field | _rest] = absent}) do
    raise_uncovered!(row, Enum.sort(absent), [])
  end

  defp refuse_unjudged_targets!(result, _row, _judged), do: result

  defp raise_uncovered!(row, uncovered, invalid) do
    raise Hologram.AccessDeniedError,
      message:
        "not allowed to update #{inspect(row.__struct__)} #{inspect(row.id)} - no allow line that holds covers #{Enum.map_join(uncovered, ", ", &inspect/1)}#{invalid_value_hint(uncovered, invalid)}"
  end

  # A refused field whose given value was invalid was judged on the stored one, which reads as a
  # wrong rule unless the refusal says so.
  defp invalid_value_hint(uncovered, invalid) do
    case Enum.filter(uncovered, &(&1 in invalid)) do
      [] ->
        ""

      [field] ->
        " (the value given for #{inspect(field)} is invalid, so its rule read the stored value)"

      fields ->
        names = Enum.map_join(fields, ", ", &inspect/1)

        " (the values given for #{names} are invalid, so their rules read the stored values)"
    end
  end

  # An update is judged as any write is - by its authority, on the trusted tier not at all - but by
  # the fields it changes rather than the operation alone.
  defp evaluate_update!(authority, row, fields, change) do
    if authority == :rules, do: check_fields!(row, fields, change), else: @not_judged
  end

  # The row goes first and its links follow, all inside one transaction: a refused value leaves the
  # links unwritten, and a link that raises takes the row with it.
  defp insert_as(%entity_type{id: id} = stamped, authority, revisions) do
    cleaned = clean(stamped)
    links = added_links(stamped)
    link_opts = stamp_opts(stamped.__meta__.stamp, nil)

    Authority.with_authority(authority, fn ->
      with {:ok, created} <- EntityOperations.create(cleaned, revisions) do
        apply_relationship_ops(entity_type, id, links, link_opts)

        {:ok, created}
      end
    end)
  end

  # The row the given change leaves, for the rules covering the given fields that read it, with the
  # columns whose stated value can't be on it and the clock reading the write is to be stored under:
  # read once, after the row's lock, so what a rule ranks by a write's timestamp is what lands.
  defp judge_change(%entity_type{} = row, fields, change) do
    if Policy.judges_change?(entity_type, fields) do
      clock_stamp = Clock.stamp()
      {values, invalid, missing} = Auth.judged_values(entity_type, change.values, :held)
      {deltas, unmovable} = Auth.judged_deltas(row, change.deltas)
      absent_edges = Auth.missing_edge_targets(entity_type, change.edges, :held)
      written = values_written(row, change, values, deltas, clock_stamp)
      new_row = Auth.after_row(row, written, deltas, change.edges)

      %{
        absent: changed_fields(entity_type, missing, absent_edges),
        clock_stamp: clock_stamp,
        invalid: changed_fields(entity_type, invalid ++ unmovable, []),
        new_row: new_row,
        unjudged: invalid ++ unmovable ++ missing
      }
    else
      @not_judged
    end
  end

  # What an update sets on the row: the values and amounts that can be on it, and the timestamps
  # one of them moves. An update of edges alone, or of nothing that can land, moves neither.
  defp values_written(_row, _change, values, deltas, _clock_stamp)
       when deltas == %{} and values == %{},
       do: values

  defp values_written(row, %{stamp: stamp}, values, _deltas, clock_stamp) do
    Map.merge(values, EntityOperations.written_timestamps(row, stamp, clock_stamp))
  end

  defp clock_opts(nil), do: []

  defp clock_opts(clock_stamp), do: [clock_stamp: clock_stamp]

  # An absent stamp is left absent rather than passed as nil: the option's presence is what says a
  # write was authored elsewhere, and a nil under the key would reach an update's statement.
  defp stamp_opts(nil, clock_stamp), do: clock_opts(clock_stamp)

  defp stamp_opts(stamp, clock_stamp), do: [{:stamp, stamp} | clock_opts(clock_stamp)]

  # The executor takes values and amounts apart: a put sets its column, an increment moves it.
  defp split_attribute_ops(attribute_ops) do
    Enum.reduce(attribute_ops, {%{}, %{}}, fn
      {name, {:put, value}}, {changes, deltas} -> {Map.put(changes, name, value), deltas}
      {name, {:increment, amount}}, {changes, deltas} -> {changes, Map.put(deltas, name, amount)}
    end)
  end

  # What a job records decides who it runs as, so no update may set it, whatever the claim: request
  # code forwarding params could otherwise choose the user a job runs as, or make it run as the
  # server. The worker records a job's progress through EntityOperations, below this check.
  defp refuse_framework_fields!(entity_type, names) do
    framework_name =
      if Reflection.job?(entity_type) do
        Enum.find(Job.framework_field_names(), &(&1 in names))
      end

    if framework_name do
      raise MisuseError, message: Job.framework_field_update_message(entity_type, framework_name)
    end

    :ok
  end

  # The server-only placeholder stands for a value its holder was never given, so writing it would
  # write something other than what it stands for. Only the named values are judged - an update of
  # another field leaves the ones a stripped entity carries alone.
  defp refuse_server_only_placeholder!(entity_type, values) do
    name = Entity.server_only_placeholder_field(entity_type, values)

    if name do
      raise MisuseError,
        message:
          "#{inspect(name)} of #{inspect(entity_type)} holds %Hologram.Entity.ServerOnly{}, not a value - the browser never gets a server-only value, so write a value or leave the field out"
    end

    :ok
  end

  # Asked of a job with no user to record. Only code the server trusts runs a job as the server: code
  # outside a session, or a trust claim. A client's write never does, and a job with no user that isn't the
  # server's runs as an anonymous session, so anything unforeseen fails closed.
  defp run_as_server?(%{__meta__: %Metadata{claim: :client}}), do: false

  defp run_as_server?(%{__meta__: %Metadata{claim: :trust}}), do: true

  defp run_as_server?(_entity), do: not Context.session?()

  # Whether a target of the given row being created has no row, locking the one found. See
  # absent_targets/1 for the ids left out.
  defp target_absent?(%entity_type{id: id}, target_type, target_id) do
    not (target_type == entity_type and target_id == id) and
      Validator.attribute_value_valid?(target_id, :id) and
      EntityOperations.get(target_type, target_id, lock: :key_share) == nil
  end

  defp update_as(entity_type, id, changes, opts, authority) do
    Authority.with_authority(authority, fn ->
      EntityOperations.update(entity_type, id, changes, opts)
    end)
  end

  defp update_attributes(_entity_type, _id, attribute_changes, attribute_deltas, _stamp_opts)
       when map_size(attribute_changes) == 0 and map_size(attribute_deltas) == 0,
       do: :ok

  defp update_attributes(entity_type, id, attribute_changes, attribute_deltas, stamp_opts) do
    # Deltas travel the way a stamp does: present only when the struct recorded some.
    opts =
      if attribute_deltas == %{}, do: stamp_opts, else: [{:deltas, attribute_deltas} | stamp_opts]

    EntityOperations.update(entity_type, id, attribute_changes, opts)
  end

  # Runs the function on the row in a transaction rerun on deadlock, the row read as the
  # transaction will commit it: nothing can change it between the claim's evaluation and the
  # write, because it is locked from here to the commit. Nothing is written before the lock, so a
  # row that isn't there is answered for with no rollback.
  defp with_locked_row(entity_type, id, fun) do
    Connection.retry_on_deadlock(fn ->
      case EntityOperations.get(entity_type, id, lock: :update) do
        nil -> {:error, :entity_not_found}
        row -> fun.(row)
      end
    end)
  end
end
