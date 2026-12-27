defmodule Hologram.WriteBatch.Write do
  @moduledoc false

  # One write of a batch, as the server holds it once the envelope has been parsed: the op, the
  # entity type module, the id of the row it acts on, the stamp its writer authored, and what the op
  # carries - values keyed by field and decoded to the terms the model declares, the operations on
  # attributes and the revisions the writer saw - or, for an edge, the relationship and the row at
  # the other end. The old values are the grant a revocation takes, and empty for every other op. A
  # cancel of a job carries nothing more than the row, not even a stamp. An edge also says whether it
  # came from the same call as the write before it: one create/1 sends its row and each of its links
  # as writes of their own, and one update/1 its values and each of its edges.
  #
  # The create of a row made for an older build's update says which reference of which row it was made
  # for, and the fields the batch sent, each with its stamp. The applier sets it from the rewriting,
  # never from the wire. So it does the fields of such an update that win over what the row holds,
  # each with the revision the row had of it when the batch was rewritten.
  #
  # Every field is already checked against THIS build's model by the time one of these exists, so
  # what reads it does not check again.

  alias Hologram.Auth.Context
  alias Hologram.Auth.RoleGrant
  alias Hologram.Entity
  alias Hologram.Entity.Metadata

  defstruct attribute_ops: %{},
            base_revisions: %{},
            entity_id: nil,
            entity_type: nil,
            made_for: nil,
            new_data: %{},
            old_data: %{},
            op: nil,
            relationship: nil,
            same_call: false,
            settled: %{},
            stamp: nil,
            target_id: nil

  @type t :: %__MODULE__{
          attribute_ops: %{atom => {:increment, integer}},
          base_revisions: %{atom => pos_integer},
          entity_id: String.t() | nil,
          entity_type: module | nil,
          made_for:
            %{
              entity_id: String.t(),
              entity_type: module,
              field: atom,
              sent: %{atom => pos_integer}
            }
            | nil,
          new_data: %{atom => any},
          old_data: %{atom => any},
          op:
            :create | :update | :delete | :cancel | :add_relationship | :delete_relationship | nil,
          relationship: atom | nil,
          same_call: boolean,
          settled: %{atom => pos_integer},
          stamp: pos_integer | nil,
          target_id: String.t() | nil
        }

  @doc """
  Returns what the given edge write does, keyed the way a struct's metadata records an edge change.
  """
  @spec edge_op(t) :: {{atom, String.t()}, :add | :delete}
  def edge_op(%__MODULE__{op: :add_relationship} = write) do
    {{write.relationship, write.target_id}, :add}
  end

  def edge_op(%__MODULE__{op: :delete_relationship} = write) do
    {{write.relationship, write.target_id}, :delete}
  end

  @doc """
  Returns the entity struct the write's own verb would have handed the executor.

  A create builds a struct the way `Entity.new/2` does - the given id and values, with the declared
  defaults filled - and every other op names the row by id and records what it does on the struct's
  metadata, the way the pure stages record it. A cancel has nothing to record.

  The attribute fields of a non-create op's struct are the type's declared defaults and describe
  nothing: a write against an existing row carries what it changes, not a picture of the row, and
  the executor reads the recorded operations while the policy check reads the stored row.

  Every write but a grant's carries the client claim, which the writer evaluates like a
  server-side verb's own operation, except that it always does: a client is never the trusted
  tier, so what a server-side verb leaves to the actor's presence - evaluate, or write raw - a
  batch always evaluates, with the anonymous semantics when nobody is logged in.

  A grant of the role store is built without `Entity.new/2`, which refuses that type by name, and
  takes its granter from the acting user rather than from what the client sent - a browser says
  which role it is handing to whom, never who is handing it. It carries no claim: the
  applier routes a grant to `Auth.grant_role/3`'s own rules, so there is no operation here for the
  writer to evaluate. A revocation is built the same way from the grant it carries, so the gate
  can be asked about it whether or not the row is there.
  """
  @spec to_entity(t) :: struct
  def to_entity(%__MODULE__{op: :create, entity_type: RoleGrant} = write) do
    values =
      Map.merge(write.new_data, %{
        __meta__: %Metadata{stamp: write.stamp},
        granted_by_id: Context.actor_entity_id(),
        id: write.entity_id
      })

    struct!(RoleGrant, values)
  end

  def to_entity(%__MODULE__{op: :delete, entity_type: RoleGrant} = write) do
    metadata = %Metadata{revisions: write.base_revisions, stamp: write.stamp}

    struct!(RoleGrant, Map.merge(write.old_data, %{__meta__: metadata, id: write.entity_id}))
  end

  def to_entity(%__MODULE__{op: :create} = write) do
    values = Map.put(write.new_data, :id, write.entity_id)
    entity = Entity.new(write.entity_type, values)

    %{entity | __meta__: %Metadata{claim: :client, stamp: write.stamp}}
  end

  def to_entity(%__MODULE__{op: :update} = write) do
    metadata = %Metadata{
      attribute_ops: attribute_ops(write),
      claim: :client,
      revisions: write.base_revisions,
      stamp: write.stamp
    }

    entity = struct!(write.entity_type, id: write.entity_id)

    # The values go on the struct as well as into the changes, which is what put_attribute/2,3
    # does - a caller reads back what it wrote before the write has run.
    Map.merge(entity, Map.put(write.new_data, :__meta__, metadata))
  end

  def to_entity(%__MODULE__{op: :delete} = write) do
    metadata = %Metadata{claim: :client, revisions: write.base_revisions, stamp: write.stamp}

    struct!(write.entity_type, id: write.entity_id, __meta__: metadata)
  end

  def to_entity(%__MODULE__{op: :cancel} = write) do
    struct!(write.entity_type, id: write.entity_id, __meta__: %Metadata{claim: :client})
  end

  # An edge's stamp stays off the metadata: the executor reads it as the revision of the row's
  # columns and as its updated_at, and an edge changes neither. The applier gives it to the writer
  # beside the struct.
  def to_entity(write) do
    metadata = %Metadata{claim: :client, relationship_ops: Map.new([edge_op(write)])}

    struct!(write.entity_type, id: write.entity_id, __meta__: metadata)
  end

  # The values become puts beside the operations - what the stages would have recorded.
  defp attribute_ops(write) do
    puts = Map.new(write.new_data, fn {name, value} -> {name, {:put, value}} end)

    Map.merge(puts, write.attribute_ops)
  end
end
