defmodule Hologram.WriteBatch.Envelope do
  @moduledoc false

  # A batch as it arrived, checked and decoded: the batch's own id, the replica's identity and
  # sequence number, the model it was built against, the sync position the writer's copy stood at,
  # and its writes as Write structs.
  #
  # Everything a client sends is checked HERE, against this build's own model - a type it does not
  # have, a field a client may not write, a value that is not that field's spelling - so what the
  # applier runs is well-formed by construction, and a broken or forged envelope is answered as a
  # bad request rather than reaching the database and crashing there.
  #
  # A refusal names the first thing wrong and stops. It is written for whoever is building a
  # client, so it says which write and which field rather than which guard.
  #
  # Two kinds of value are answered differently: a date or datetime spelled as text that this
  # server can't read, and an id, an edge target or a reference's previous target that is text but
  # no entity id. A browser could queue one before its own checks refused it, and a bad request
  # would hold that browser's queue for good, so it's refused as a value of the write instead.

  alias Hologram.Auth.RoleGrant
  alias Hologram.DB
  alias Hologram.DB.Codec
  alias Hologram.Entity
  alias Hologram.Entity.Validator
  alias Hologram.Job
  alias Hologram.Reflection
  alias Hologram.WriteBatch.Write

  @edge_ops [:add_relationship, :delete_relationship]

  # The largest number a bigint column holds.
  @max_seq 9_223_372_036_854_775_807

  @ops "create, update, delete, cancel, add_relationship, delete_relationship"

  defstruct answered_through: nil,
            batch_id: nil,
            copy: nil,
            data_model_digest: nil,
            instance_id: nil,
            replica_id: nil,
            seq: nil,
            writes: []

  @type t :: %__MODULE__{
          answered_through: non_neg_integer | nil,
          batch_id: String.t() | nil,
          copy: String.t() | nil,
          data_model_digest: String.t() | nil,
          instance_id: String.t() | nil,
          replica_id: String.t() | nil,
          seq: non_neg_integer | nil,
          writes: list(Write.t())
        }

  @doc """
  Returns the data model digest of the given decoded JSON object's batch, or what is wrong with it as
  a message.

  Only the spelling `Hologram.Entity.Model.digest/0` gives is taken, lowercase hex, since digests are
  compared as text.
  """
  @spec data_model_digest(map) :: {:ok, String.t()} | {:error, String.t()}
  def data_model_digest(raw) do
    value = Map.get(raw, "data_model_digest")

    if is_binary(value) and String.match?(value, ~r/\A[0-9a-f]{32}\z/) do
      {:ok, value}
    else
      {:error, "data_model_digest must be 32 lowercase hex characters"}
    end
  end

  @doc """
  Returns the identity of the given decoded JSON object's batch - its own id, its replica id, its
  sequence number and the data model digest it was built against - read the way `parse/1` reads
  them, or `:error` when one of them is malformed. Asked before a batch built against an older model
  is rewritten, which its writes have to be before they can be parsed.
  """
  @spec identity(map) ::
          {:ok,
           %{
             batch_id: String.t(),
             data_model_digest: String.t(),
             replica_id: String.t(),
             seq: non_neg_integer
           }}
          | :error
  def identity(raw) do
    with {:ok, batch_id} <- batch_id(raw),
         {:ok, replica_id} <- replica_id(raw),
         {:ok, seq} <- seq(raw),
         {:ok, data_model_digest} <- data_model_digest(raw) do
      {:ok,
       %{
         batch_id: batch_id,
         data_model_digest: data_model_digest,
         replica_id: replica_id,
         seq: seq
       }}
    else
      {:error, _message} -> :error
    end
  end

  @doc """
  Parses the given decoded JSON object into an envelope, or returns the first thing wrong with it
  as a message whoever is building a client can act on.

  A date or datetime spelled as text this server can't read, or an id, an edge target or a
  reference's previous target that is text but no entity id, answers
  `{:refused, envelope, index, violations}` instead: the envelope with its identity and no writes,
  the position of the write holding the value, and the violation naming its field.
  """
  @spec parse(map) ::
          {:ok, t}
          | {:refused, t, non_neg_integer, %{atom => list({:type, atom})}}
          | {:error, String.t()}
  def parse(raw) do
    with {:ok, batch_id} <- batch_id(raw),
         {:ok, instance_id} <- string(raw, "instance_id"),
         {:ok, replica_id} <- replica_id(raw),
         {:ok, seq} <- seq(raw),
         {:ok, data_model_digest} <- data_model_digest(raw),
         {:ok, copy} <- copy(raw),
         {:ok, answered_through} <- answered_through(raw) do
      envelope = %__MODULE__{
        answered_through: answered_through,
        batch_id: batch_id,
        copy: copy,
        data_model_digest: data_model_digest,
        instance_id: instance_id,
        replica_id: replica_id,
        seq: seq
      }

      case writes(raw) do
        {:ok, writes} -> {:ok, %{envelope | writes: writes}}
        {:refused, index, violations} -> {:refused, envelope, index, violations}
        {:error, message} -> {:error, message}
      end
    end
  end

  # The operations on attributes, keyed the way new_data is. A write that only moves a counter carries
  # no new_data at all, so both are optional and at least one has to name a field.
  defp attribute_ops(entry, entity_type) do
    case Map.get(entry, "attribute_ops") do
      nil -> {:ok, %{}}
      ops when is_map(ops) -> decode_attribute_ops(ops, entity_type)
      _other -> {:error, "attribute_ops must be an object"}
    end
  end

  # The highest number of the replica's batches up to which the browser held every answer when the
  # batch was opened, or nil when the browser doesn't say. Batches numbered above it had no answer
  # there.
  defp answered_through(raw) do
    case Map.get(raw, "answered_through") do
      nil -> {:ok, nil}
      value when is_integer(value) and value >= 0 and value <= @max_seq -> {:ok, value}
      _other -> {:error, "answered_through must be a non-negative integer"}
    end
  end

  # What the writer saw: the revision of each column the write touches, as of when it decided. An
  # entry missing altogether reads as no revisions, which is a write based on nothing having been
  # seen - the merge reads revision 0 for each of its columns, so only its stamp can win them.
  defp base_revisions(entry, entity_type) do
    case Map.get(entry, "base_revisions") do
      nil -> {:ok, %{}}
      revisions when is_map(revisions) -> decode_base_revisions(revisions, entity_type)
      _other -> {:error, "base_revisions must be an object"}
    end
  end

  # An entity id's spelling, which bounds its size and shape. The message never repeats the value:
  # for a visitor's batch the id is the only proof that a resend is theirs.
  defp batch_id(raw) do
    value = Map.get(raw, "batch_id")

    if Validator.attribute_value_valid?(value, :id) do
      {:ok, value}
    else
      {:error, "batch_id must be an entity id"}
    end
  end

  # A call sends its values first and its edges after them, so what joins the write before it is
  # always an edge, and the write it joins is a create, an update or an edge of the same row. The
  # marker is read on every op, so one anywhere else is refused rather than ignored.
  defp call_position(%Write{same_call: false}, _previous), do: :ok

  defp call_position(%Write{op: op}, _previous) when op not in @edge_ops do
    {:error, "same_call joins only an edge to the write before it"}
  end

  defp call_position(%Write{entity_id: entity_id, entity_type: entity_type}, %Write{
         entity_id: entity_id,
         entity_type: entity_type,
         op: op
       })
       when op in [:create, :update | @edge_ops],
       do: :ok

  defp call_position(_write, _previous) do
    {:error, "same_call joins a write to a create, update or edge of the same row before it"}
  end

  # A refusal of a call names the write it starts at. The writes parsed so far are newest first, so
  # the ones marked same_call at their head are this call's, and the write below them leads it. An
  # entry marked same_call with nothing before it is the envelope's own mistake, and has no lead.
  defp call_start(%{"same_call" => true}, index, writes) do
    followers =
      writes
      |> Enum.take_while(& &1.same_call)
      |> length()

    max(index - followers - 1, 0)
  end

  defp call_start(_entry, index, _writes), do: index

  # A write names no authority. The server judges it by what it does - the verb's own operation -
  # under the session's own actor, so a claim could only ask for more than that, and is refused by
  # name rather than ignored. Null is what an older
  # bundle sent for no claim, and is no claim.
  defp no_claim(entry) do
    case Map.get(entry, "claim") do
      nil -> :ok
      _claim -> {:error, "a write claims nothing - the server judges it by what it does"}
    end
  end

  # The sync position the writer's copy stood at when the batch was opened, as the browser holds it,
  # or nil when it had none yet. It's kept as sent: one this server can't decode, or that's from
  # another sync setup, is read as no copy when it's needed, since an old browser can hold it
  # honestly.
  defp copy(raw) do
    case Map.get(raw, "copy") do
      nil -> {:ok, nil}
      value when is_binary(value) -> {:ok, value}
      _other -> {:error, "copy must be a string"}
    end
  end

  # The role a grant carries has to be one the entity's own type declares, which is the check
  # grant_role/3 runs before it writes. A row naming no entity type is a type-wide or a global
  # grant: there is no type here to read declarations from, and the applier refuses both outright.
  defp declared_role(write) do
    case grant(write) do
      %{entity_type: label} = grant when label != nil ->
        declared_role(label, Map.get(grant, :role))

      _no_entity_type ->
        :ok
    end
  end

  defp declared_role(label, role) do
    with {:ok, entity_type} <- grant_entity_type(label) do
      declared = Enum.map(entity_type.__roles__(), fn {name, _opts} -> name end)

      if role in declared do
        :ok
      else
        {:error, "role #{inspect(role)} is not declared on #{inspect(entity_type)}"}
      end
    end
  end

  defp decode_attribute_op(name, op, fields, entity_type) do
    case Map.fetch(fields, name) do
      {:ok, {field, _type}} ->
        with {:ok, decoded} <- decode_operation(name, op) do
          {:ok, {field, decoded}}
        end

      :error ->
        {:error,
         ~s("#{name}" is not a counter of #{inspect(entity_type)} a client can move - a counter is a required integer attribute)}
    end
  end

  defp decode_attribute_op_into({name, op}, {:ok, decoded}, fields, entity_type) do
    case decode_attribute_op(name, op, fields, entity_type) do
      {:ok, {field, value}} -> {:cont, {:ok, Map.put(decoded, field, value)}}
      {:error, message} -> {:halt, {:error, message}}
    end
  end

  defp decode_attribute_ops(ops, entity_type) do
    fields = movable_fields(entity_type)

    Enum.reduce_while(ops, {:ok, %{}}, &decode_attribute_op_into(&1, &2, fields, entity_type))
  end

  defp decode_base_revisions(revisions, entity_type) do
    fields = settable_fields(entity_type)

    Enum.reduce_while(revisions, {:ok, %{}}, &decode_revision_into(&1, &2, fields, entity_type))
  end

  defp decode_data(values, entity_type) do
    fields = settable_fields(entity_type)

    Enum.reduce_while(values, {:ok, %{}}, &decode_field_into(&1, &2, fields, entity_type))
  end

  defp decode_field(name, value, fields, entity_type) do
    case Map.fetch(fields, name) do
      {:ok, {field, type}} ->
        decode_value(name, value, field, type)

      :error ->
        {:error, ~s("#{name}" is not a field of #{inspect(entity_type)} a client can write)}
    end
  end

  defp decode_field_into({name, value}, {:ok, decoded}, fields, entity_type) do
    case decode_field(name, value, fields, entity_type) do
      {:ok, {field, value}} -> {:cont, {:ok, Map.put(decoded, field, value)}}
      {:refused, violations} -> {:halt, {:refused, violations}}
      {:error, message} -> {:halt, {:error, message}}
    end
  end

  defp decode_increment(name, amount) do
    case Codec.decode_wire(amount, :integer) do
      {:ok, decoded} when is_integer(decoded) and decoded != 0 ->
        # Bounded here, to the range a put's value is judged against, so an amount no column can
        # hold is refused with the rest of a malformed entry, before any row is read.
        if Validator.attribute_value_valid?(decoded, :integer) do
          {:ok, {:increment, decoded}}
        else
          {:error, ~s(attribute_ops."#{name}" is out of range for an integer attribute)}
        end

      _other ->
        {:error, ~s(attribute_ops."#{name}" must increment by a non-zero integer)}
    end
  end

  # A decrement is an increment by a negative number.
  defp decode_operation(name, %{"increment" => amount} = op) when map_size(op) == 1,
    do: decode_increment(name, amount)

  defp decode_operation(name, _op),
    do: {:error, ~s(attribute_ops."#{name}" must be an object with one operation, increment)}

  defp decode_revision(name, revision, fields, entity_type) do
    case Map.fetch(fields, name) do
      {:ok, {field, _type}} when is_integer(revision) and revision > 0 ->
        {:ok, {field, revision}}

      {:ok, _field} ->
        {:error, ~s(base_revisions."#{name}" must be a positive integer)}

      :error ->
        {:error, ~s("#{name}" is not a field of #{inspect(entity_type)} a client can write)}
    end
  end

  defp decode_revision_into({name, revision}, {:ok, decoded}, fields, entity_type) do
    case decode_revision(name, revision, fields, entity_type) do
      {:ok, {field, value}} -> {:cont, {:ok, Map.put(decoded, field, value)}}
      {:error, message} -> {:halt, {:error, message}}
    end
  end

  defp decode_value(name, value, field, type) do
    case Codec.decode_wire(value, type) do
      {:ok, decoded} ->
        {:ok, {field, decoded}}

      :error when type in [:date, :datetime] and is_binary(value) ->
        {:refused, %{field => [{:type, type}]}}

      :error ->
        {:error, ~s("#{name}" is not a valid #{type_word(type)})}
    end
  end

  # A delete takes the whole row, so there is nothing for it to carry values for - except a
  # revocation, which carries the grant it revokes: the gate is asked about the grant the write
  # states, whether or not the row is there to read it from, so a row that is not there answers
  # nothing a row that is would not.
  defp delete_old_data(entry, RoleGrant) do
    case Map.get(entry, "old_data") do
      values when is_map(values) and values != %{} -> decode_data(values, RoleGrant)
      _other -> {:error, "a role grant is revoked by the grant it states"}
    end
  end

  defp delete_old_data(entry, _entity_type) do
    with :ok <- no_old_data(entry), do: {:ok, %{}}
  end

  # A grant's id is a function of the grant - the browser derives it from the same four columns
  # the server does - so an id that is not that derivation was not minted by an honest client.
  # Refused here rather than trusted: the applier reads a present grant back by this id, and a
  # forged one would name a row that is not the grant the columns describe. A column that is
  # absent derives to a different id and lands here too, which is a bad request where the
  # writer's own validation would be a raise.
  #
  # The derivation reads the number an id spells, so an id that is not one derives nothing - and
  # no id could have been derived from it either.
  defp derived_id(write) do
    grant = grant(write)
    user_id = Map.get(grant, :user_id)
    entity_type = Map.get(grant, :entity_type)
    entity_id = Map.get(grant, :entity_id)
    role = Map.get(grant, :role)

    if Enum.all?([user_id, entity_id], &(&1 == nil or Validator.attribute_value_valid?(&1, :id))) and
         write.entity_id == RoleGrant.derive_id(user_id, entity_type, entity_id, role) do
      :ok
    else
      {:error, "a role grant's id is derived from the grant it names"}
    end
  end

  defp entity_id(entry) do
    value = Map.get(entry, "entity_id")

    cond do
      Validator.attribute_value_valid?(value, :id) -> {:ok, value}
      is_binary(value) -> {:refused, %{id: [{:type, :id}]}}
      true -> {:error, "entity_id must be an entity id"}
    end
  end

  defp entity_type(entry) do
    case Map.get(entry, "entity_type") do
      label when is_binary(label) -> resolve_entity_type(label)
      _other -> {:error, "entity_type must be a string"}
    end
  end

  # A job's status, its failure record and its actor are the framework's to write - the create
  # stamps the actor, the worker records the rest - so a client is refused them by name, the way it
  # is refused a server-only attribute.
  defp framework_owned(entity_type) do
    if Reflection.job?(entity_type), do: Job.framework_field_names(), else: []
  end

  # The grant a write of the store states: the one a create puts in, or the one a delete takes.
  defp grant(%Write{op: :create, new_data: grant}), do: grant

  defp grant(%Write{op: :delete, old_data: grant}), do: grant

  # A grant row is put in whole by grant_role and taken out whole by revoke_role, so those are the
  # two things a client naming the store has to say. An update or an edge is refused rather than
  # evaluated, because neither verb has a rule for one to be judged by.
  # An enum decodes to whatever atom it spells rather than to a declared value - membership is the
  # write's to judge, as the label of any other enum is - but a grant's label has to resolve to a
  # module HERE, because the declared-role check reads that module's declarations. A label naming
  # no entity type is therefore answered the way an unknown write type is, rather than left to a
  # layer that raises instead of answering: the grant path validates through insert_if_absent,
  # whose refusal is a broken invariant rather than something a client can be told.
  defp grant_entity_type(label) do
    case RoleGrant.entity_type(label) do
      nil -> {:error, ~s(entity_type "#{label}" is not an entity type of this build)}
      entity_type -> {:ok, entity_type}
    end
  end

  defp grant_op(op) when op in [:create, :delete], do: :ok

  defp grant_op(_op), do: {:error, "a role grant is created or deleted whole"}

  # A grant names its scope one of three ways - a type and an id, a type alone, or neither -
  # and an id with no type is none of them, whether the type is sent as nil or not sent at all.
  # Refused here rather than in the applier, which resolves the type first and would raise on
  # nothing to resolve.
  defp grant_scope(write) do
    grant = grant(write)

    if Map.get(grant, :entity_type) == nil and Map.get(grant, :entity_id) != nil do
      {:error, "a role grant naming an entity id names its entity type too"}
    else
      :ok
    end
  end

  # A grant is granted TO someone: the reference is required on the store, and the grant path
  # validates by raising rather than answering, so an absent user is refused here where a client
  # can be told - the id derives for the shape either way.
  defp grant_user(write) do
    grant = grant(write)

    case Map.get(grant, :user_id) do
      nil -> {:error, "a role grant names the user it is granted to"}
      _user_id -> :ok
    end
  end

  defp job_type(entity_type) do
    if Reflection.job?(entity_type) do
      :ok
    else
      {:error, "#{inspect(entity_type)} is not a job type - only a job can be cancelled"}
    end
  end

  # The counters a client may move: the settable fields narrowed to the attributes an increment
  # can apply to - a required integer, which is the one shape that always holds a number to add to.
  defp movable_fields(entity_type) do
    optional_names =
      entity_type.__attributes__()
      |> Enum.filter(fn {_name, _type, opts} -> Keyword.get(opts, :optional) == true end)
      |> Enum.map(fn {name, _type, _opts} -> Atom.to_string(name) end)

    entity_type
    |> settable_fields()
    |> Enum.filter(fn {name, {_field, type}} ->
      type == :integer and name not in optional_names
    end)
    |> Map.new()
  end

  defp new_data(entry, entity_type) do
    case Map.get(entry, "new_data") do
      values when is_map(values) -> decode_data(values, entity_type)
      _other -> {:error, "new_data must be an object"}
    end
  end

  # Only an update moves a counter: a create sets every field outright, a delete takes the row, a
  # cancel sets only what the server says, and an edge changes no column.
  defp no_attribute_ops(entry) do
    case Map.get(entry, "attribute_ops") do
      nil -> :ok
      ops when ops == %{} -> :ok
      _other -> {:error, "only an update carries attribute_ops"}
    end
  end

  # A cancel isn't merged: whether it comes too late is for the job's status to say, so what its
  # writer had seen of the row decides nothing.
  defp no_base_revisions(entry) do
    case Map.get(entry, "base_revisions") do
      nil -> :ok
      revisions when revisions == %{} -> :ok
      _other -> {:error, "a cancel carries no base_revisions"}
    end
  end

  # A delete takes the whole row and a cancel sets what the server says, so there is nothing for
  # either to set - one that does was built by something that does not know what it is.
  defp no_new_data(entry, noun) do
    case Map.get(entry, "new_data") do
      nil -> :ok
      values when values == %{} -> :ok
      _other -> {:error, "#{noun} carries no new_data"}
    end
  end

  # Only an update replaces a target, and only a revocation states the row it takes: a create has
  # none before it, and any other delete, a cancel or an edge sets no reference.
  defp no_old_data(entry) do
    case Map.get(entry, "old_data") do
      nil -> :ok
      targets when targets == %{} -> :ok
      _other -> {:error, "only an update or a revocation carries old_data"}
    end
  end

  # A field set and moved by one write would be assigned twice in one statement, and the two say
  # different things about the same column.
  defp no_overlap(new_data, attribute_ops) do
    both =
      new_data
      |> Map.keys()
      |> Enum.filter(&Map.has_key?(attribute_ops, &1))
      |> Enum.sort()

    case both do
      [] -> :ok
      [name | _rest] -> {:error, ~s("#{name}" is both set and moved by one write)}
    end
  end

  # Only a cancel carries none: what it sets is stamped by the server's own clock.
  defp no_stamp(entry) do
    case Map.get(entry, "stamp") do
      nil -> :ok
      _other -> {:error, "a cancel carries no stamp"}
    end
  end

  defp old_target({name, target_id}, :ok, fields, new_data) do
    {field, _type} = Map.get(fields, name, {nil, nil})

    cond do
      not is_map_key(new_data, field) ->
        {:halt, {:error, ~s(old_data."#{name}" is not a to-one reference the update sets)}}

      target_id == nil or Validator.attribute_value_valid?(target_id, :id) ->
        {:cont, :ok}

      is_binary(target_id) ->
        {:halt, {:refused, %{field => [{:type, :id}]}}}

      true ->
        {:halt, {:error, ~s(old_data."#{name}" must be an entity id or null)}}
    end
  end

  defp parse_cancel(entry) do
    with {:ok, entity_type} <- entity_type(entry),
         :ok <- job_type(entity_type),
         {:ok, entity_id} <- entity_id(entry),
         :ok <- no_new_data(entry, "a cancel"),
         :ok <- no_attribute_ops(entry),
         :ok <- no_old_data(entry),
         :ok <- no_base_revisions(entry),
         :ok <- no_claim(entry),
         :ok <- no_stamp(entry) do
      {:ok, %Write{entity_id: entity_id, entity_type: entity_type, op: :cancel}}
    end
  end

  defp parse_create(entry) do
    with {:ok, entity_type} <- entity_type(entry),
         {:ok, entity_id} <- entity_id(entry),
         {:ok, new_data} <- new_data(entry, entity_type),
         :ok <- no_attribute_ops(entry),
         :ok <- no_old_data(entry),
         :ok <- no_claim(entry),
         {:ok, stamp} <- stamp(entry) do
      {:ok,
       %Write{
         entity_id: entity_id,
         entity_type: entity_type,
         new_data: new_data,
         op: :create,
         stamp: stamp
       }}
    end
  end

  defp parse_delete(entry) do
    with {:ok, entity_type} <- entity_type(entry),
         {:ok, entity_id} <- entity_id(entry),
         :ok <- no_new_data(entry, "a delete"),
         {:ok, old_data} <- delete_old_data(entry, entity_type),
         :ok <- no_attribute_ops(entry),
         {:ok, base_revisions} <- base_revisions(entry, entity_type),
         :ok <- no_claim(entry),
         {:ok, stamp} <- stamp(entry) do
      {:ok,
       %Write{
         base_revisions: base_revisions,
         entity_id: entity_id,
         entity_type: entity_type,
         old_data: old_data,
         op: :delete,
         stamp: stamp
       }}
    end
  end

  defp parse_update(entry) do
    with {:ok, entity_type} <- entity_type(entry),
         {:ok, entity_id} <- entity_id(entry),
         {:ok, new_data} <- update_new_data(entry, entity_type),
         {:ok, attribute_ops} <- attribute_ops(entry, entity_type),
         :ok <- some_change(new_data, attribute_ops),
         :ok <- no_overlap(new_data, attribute_ops),
         {:ok, base_revisions} <- base_revisions(entry, entity_type),
         :ok <- update_old_data(entry, entity_type, new_data),
         :ok <- no_claim(entry),
         {:ok, stamp} <- stamp(entry) do
      {:ok,
       %Write{
         attribute_ops: attribute_ops,
         base_revisions: base_revisions,
         entity_id: entity_id,
         entity_type: entity_type,
         new_data: new_data,
         op: :update,
         stamp: stamp
       }}
    end
  end

  defp parse_edge(entry, op) do
    with {:ok, entity_type} <- entity_type(entry),
         {:ok, entity_id} <- entity_id(entry),
         {:ok, relationship} <- relationship(entry, entity_type),
         {:ok, target_id} <- target_id(entry, relationship),
         :ok <- no_attribute_ops(entry),
         :ok <- no_old_data(entry),
         :ok <- no_claim(entry),
         {:ok, stamp} <- stamp(entry) do
      {:ok,
       %Write{
         entity_id: entity_id,
         entity_type: entity_type,
         op: op,
         relationship: relationship,
         stamp: stamp,
         target_id: target_id
       }}
    end
  end

  defp parse_write(entry) when is_map(entry) do
    parsed =
      case Map.get(entry, "op") do
        "add_relationship" -> parse_edge(entry, :add_relationship)
        "cancel" -> parse_cancel(entry)
        "create" -> parse_create(entry)
        "delete" -> parse_delete(entry)
        "delete_relationship" -> parse_edge(entry, :delete_relationship)
        "update" -> parse_update(entry)
        _other -> {:error, "op must be one of #{@ops}"}
      end

    with {:ok, write} <- parsed,
         {:ok, same_call} <- same_call(entry) do
      validate_grant_write(%{write | same_call: same_call})
    end
  end

  defp parse_write(_entry), do: {:error, "a write must be an object"}

  # The writes before this one are in the accumulator, newest first, so the one a same_call write
  # joins is at its head.
  defp parse_write_into({entry, index}, {:ok, writes}) do
    with {:ok, write} <- parse_write(entry),
         :ok <- call_position(write, List.first(writes)) do
      {:cont, {:ok, [write | writes]}}
    else
      {:refused, violations} -> {:halt, {:refused, call_start(entry, index, writes), violations}}
      {:error, message} -> {:halt, {:error, "write #{index}: #{message}"}}
    end
  end

  defp parse_writes(entries) do
    result =
      entries
      |> Enum.with_index()
      |> Enum.reduce_while({:ok, []}, &parse_write_into/2)

    case result do
      {:ok, writes} -> {:ok, Enum.reverse(writes)}
      {:refused, index, violations} -> {:refused, index, violations}
      {:error, message} -> {:error, message}
    end
  end

  # The reference field's atom already exists - the entity macro puts it on the struct - so this
  # asks for it rather than creating one, the way every other reader of a reference field does.
  defp reference_fields(entity_type) do
    entity_type.__relationships__()
    |> Enum.reject(fn {_name, type, _opts} -> is_list(type) end)
    |> Map.new(fn {name, _type, _opts} ->
      field = "#{name}_id"

      {field, {String.to_existing_atom(field), :id}}
    end)
  end

  defp relationship(entry, entity_type) do
    case Map.get(entry, "relationship") do
      name when is_binary(name) -> resolve_relationship(name, entity_type)
      _other -> {:error, "relationship must be a string"}
    end
  end

  # Only the spelling the server gives its replica ids is taken, since they are compared as text.
  defp replica_id(raw) do
    value = Map.get(raw, "replica_id")

    if Validator.attribute_value_valid?(value, :uuid) do
      {:ok, value}
    else
      {:error, "replica_id must be a lowercase UUID"}
    end
  end

  defp resolve_entity_type(label) do
    entity_type = String.to_existing_atom("Elixir." <> label)

    if Map.has_key?(DB.mapping(), entity_type) do
      {:ok, entity_type}
    else
      {:error, unknown_type_message(label)}
    end
  rescue
    # A label naming no atom this build ever compiled is the same answer as one naming an atom
    # that is not an entity type: a client is told what this build does not have, not how it
    # failed to look it up.
    ArgumentError -> {:error, unknown_type_message(label)}
  end

  # Whether the write came from the same call as the write before it - one create/1 with its
  # links, or one update/1 changing a value and an edge, or several edges.
  defp same_call(entry) do
    case Map.get(entry, "same_call") do
      nil -> {:ok, false}
      true -> {:ok, true}
      _other -> {:error, "same_call must be true when given"}
    end
  end

  defp some_change(new_data, attribute_ops) when new_data == %{} and attribute_ops == %{} do
    {:error, "an update must change at least one field"}
  end

  defp some_change(_new_data, _attribute_ops), do: :ok

  # A to-ONE is not an edge: it is set through its reference field like any other value, so naming
  # one here is refused the same way naming no relationship at all is.
  defp resolve_relationship(name, entity_type) do
    to_many =
      entity_type.__relationships__()
      |> Enum.filter(fn {_name, type, _opts} -> is_list(type) end)
      |> Enum.map(fn {relationship_name, _type, _opts} -> relationship_name end)

    case Enum.find(to_many, &(Atom.to_string(&1) == name)) do
      nil ->
        {:error, ~s("#{name}" is not a to-many relationship of #{inspect(entity_type)})}

      relationship ->
        {:ok, relationship}
    end
  end

  defp seq(raw) do
    case Map.get(raw, "seq") do
      value when is_integer(value) and value > @max_seq ->
        {:error, "seq must be at most #{@max_seq}"}

      value when is_integer(value) and value >= 0 ->
        {:ok, value}

      _other ->
        {:error, "seq must be a non-negative integer"}
    end
  end

  # The fields a client may write: the declared attributes minus the server-only ones, which a
  # client is never told exist, and the to-one references under their id spelling, without a job's
  # framework fields.
  defp settable_fields(entity_type) do
    withheld = Entity.server_only_attribute_names(entity_type) ++ framework_owned(entity_type)

    attributes =
      Map.new(entity_type.__attributes__(), fn {name, type, _opts} ->
        {Atom.to_string(name), {name, type}}
      end)

    attributes
    |> Map.merge(reference_fields(entity_type))
    |> Map.reject(fn {_field, {name, _type}} -> name in withheld end)
  end

  defp stamp(entry) do
    case Map.get(entry, "stamp") do
      value when is_integer(value) and value > 0 -> {:ok, value}
      _other -> {:error, "stamp must be a positive integer"}
    end
  end

  defp string(raw, key) do
    case Map.get(raw, key) do
      value when is_binary(value) and value != "" -> {:ok, value}
      _other -> {:error, "#{key} must be a string"}
    end
  end

  defp target_id(entry, relationship) do
    value = Map.get(entry, "target_id")

    cond do
      Validator.attribute_value_valid?(value, :id) -> {:ok, value}
      is_binary(value) -> {:refused, %{relationship => [{:type, :id}]}}
      true -> {:error, "target_id must be an entity id"}
    end
  end

  defp type_word(:enum), do: "enum value"

  defp type_word(:id), do: "entity id"

  defp type_word(:uuid), do: "UUID"

  defp type_word(type), do: Atom.to_string(type)

  defp unknown_type_message(label) do
    ~s(entity_type "#{label}" is not an entity type of this build)
  end

  # An update carrying only attribute_ops has no new_data at all, which reads as no values rather than
  # as a malformed entry - a create's still must be there.
  defp update_new_data(entry, entity_type) do
    case Map.get(entry, "new_data") do
      nil -> {:ok, %{}}
      _values -> new_data(entry, entity_type)
    end
  end

  # The target each to-one reference the update sets had in the row its writer held. Only checked:
  # setting a reference replaces the target it had, so a write that still sets one has no use for
  # this.
  defp update_old_data(entry, entity_type, new_data) do
    case Map.get(entry, "old_data") do
      nil ->
        :ok

      targets when is_map(targets) ->
        fields = reference_fields(entity_type)

        Enum.reduce_while(targets, :ok, &old_target(&1, &2, fields, new_data))

      _other ->
        {:error, "old_data must be an object"}
    end
  end

  # The grant store is written through Auth.grant_role and Auth.revoke_role, never through the
  # writer, so a batch naming it is putting one grant in or taking one out. What it cannot be is
  # refused here, where whoever is building a client is told what they built - leaving the applier
  # the two shapes it routes, and its own refusals about authority rather than about shape. Both
  # shapes state the grant - a revocation carries the grant it revokes - so every step reads it, and
  # the id has to derive from it either way.
  defp validate_grant_write(%Write{entity_type: RoleGrant} = write) do
    with :ok <- grant_op(write.op),
         :ok <- grant_scope(write),
         :ok <- grant_user(write),
         :ok <- declared_role(write),
         :ok <- derived_id(write) do
      {:ok, write}
    end
  end

  defp validate_grant_write(write), do: {:ok, write}

  defp writes(raw) do
    case Map.get(raw, "writes") do
      entries when is_list(entries) -> parse_writes(entries)
      _other -> {:error, "writes must be a list"}
    end
  end
end
