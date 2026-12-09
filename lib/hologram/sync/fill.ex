defmodule Hologram.Sync.Fill do
  @moduledoc false

  # What a browser arriving with nothing is sent of one entity type: every row of it its user may
  # read, read through the type's read rules the way the server render reads, rather than through
  # the queries pages run. Every row a user may read is what the browser holds once it is filled,
  # so a type is either sent whole or not at all - and once it has been, the browser can answer any
  # query over it from what it holds.
  #
  # A row travels with the target ids of its to-many relationships and of its inverses of a
  # to-many, which is how the wire states a set (see `Hologram.Sync.WireData.row/1`): the rows of
  # the other side are sent as their own type's rows, and the set is the fact pairing the two.
  # Each set holds only the targets the user may read, since an include is read through the
  # target type's own read rules. A to-one adds nothing beside its reference field, and an inverse
  # of a to-one nothing beside the reference fields of its rows. A set whose targets are of a type
  # sync sends nothing of is left out: it would name rows the browser never gets. So is one whose
  # targets are of a lazy type (`sync_mode: :lazy`), which is never filled: only the queries reading
  # it send its rows, and those bring the pairs with them.
  #
  # The rows and the number saying how far the browser's own batches are in them are read in one
  # snapshot. A frame's number lands the browser's pending batches on the rows that frame carries,
  # so a number read a moment apart from the rows can say a batch is missing from rows that hold
  # it - and the browser applies it a second time - or say one is in rows read before it committed.

  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.DB.QueryRunner
  alias Hologram.Entity
  alias Hologram.Query
  alias Hologram.Query.Stage
  alias Hologram.Reflection
  alias Hologram.Sync.PackedIds
  alias Hologram.WriteBatch.Record

  @held_chunk_size 500

  @doc """
  Returns the rows of the given entity type the given user may read, as the fill sends them (see
  `term/2`), with the highest sequence number at which the given replica has had a batch confirmed,
  both read in one snapshot (see `read_now/4`).
  """
  @spec read(module, Hologram.Server.identity_id() | nil, String.t() | nil, list(module)) ::
          {list(struct), non_neg_integer | nil}
  def read(entity_type, actor_user_id, replica_id, synced_types) do
    {:ok, read} =
      Connection.snapshot(fn ->
        read_now(entity_type, actor_user_id, replica_id, synced_types)
      end)

    read
  end

  @doc """
  Reads what `read/4` reads in whatever transaction the caller is in, which agrees with itself only
  when that transaction reads every statement from one snapshot - what `read/4` opens.

  A nil user reads as a visitor, through the read rules, never through the trusted tier. A nil
  replica has no number.
  """
  @spec read_now(module, Hologram.Server.identity_id() | nil, String.t() | nil, list(module)) ::
          {list(struct), non_neg_integer | nil}
  def read_now(entity_type, actor_user_id, replica_id, synced_types) do
    applied_seq = replica_id && Record.highest_confirmed_seq(replica_id)

    rows =
      entity_type
      |> term(synced_types)
      # Sync sends every number as stored: the client holds back the ones above the final it is
      # told, so it shows each number once it is final, without the row being sent again.
      |> QueryRunner.run_policied(DB.mapping(), actor_user_id, raw: true)

    {rows, applied_seq}
  end

  @doc """
  Returns the rows of the given ids of the given entity type the given user may read, as `read/4`
  reads them, with the same number, both read in one snapshot: what a client holding those rows,
  and only those, is told of them again - the rows of a lazy type (`sync_mode: :lazy`) it holds,
  when a grant moved what its user may read of every row of the type. An id whose row is gone or
  the user may not read is left out.

  Read by chunks of #{@held_chunk_size} ids, so a client holding many rows never makes one
  statement of them all. Given no ids, reads nothing and has no number.
  """
  @spec read_held_rows(
          module,
          list(Entity.id()),
          Hologram.Server.identity_id() | nil,
          String.t() | nil,
          list(module)
        ) :: {list(struct), non_neg_integer | nil}
  def read_held_rows(entity_type, ids, actor_user_id, replica_id, synced_types) do
    {:ok, read} =
      Connection.snapshot(fn ->
        read_held_rows_now(entity_type, ids, actor_user_id, replica_id, synced_types)
      end)

    read
  end

  @doc """
  Reads what `read_held_rows/5` reads in whatever transaction the caller is in, as `read_now/4`
  reads what `read/4` does.
  """
  @spec read_held_rows_now(
          module,
          list(Entity.id()),
          Hologram.Server.identity_id() | nil,
          String.t() | nil,
          list(module)
        ) :: {list(struct), non_neg_integer | nil}
  def read_held_rows_now(entity_type, ids, actor_user_id, replica_id, synced_types)

  def read_held_rows_now(_entity_type, [], _actor_user_id, _replica_id, _synced_types),
    do: {[], nil}

  def read_held_rows_now(entity_type, ids, actor_user_id, replica_id, synced_types) do
    applied_seq = replica_id && Record.highest_confirmed_seq(replica_id)
    all = term(entity_type, synced_types)

    rows =
      ids
      |> Enum.chunk_every(@held_chunk_size)
      |> Enum.flat_map(fn chunk ->
        all
        |> Stage.filter(id: {:in, chunk})
        |> QueryRunner.run_policied(DB.mapping(), actor_user_id, raw: true)
      end)

    {rows, applied_seq}
  end

  @doc """
  Returns the ids of the rows of the given entity type the given user may read, packed (see
  `Hologram.Sync.PackedIds.pack/1`) - read through the type's read rules as `read/4` reads its rows,
  but without their sets: what a returning client is taken to hold of the type. A nil user reads as
  a visitor.

  Packed by Postgres: a client may hold every row of a big type, and decoding each row to keep its
  id costs several times what reading it does.
  """
  @spec read_ids(module, Hologram.Server.identity_id() | nil) :: binary
  def read_ids(entity_type, actor_user_id) do
    packed_ids_sql = PackedIds.ids_sql(~s|"$rows"."id"|)

    entity_type
    |> Stage.normalize()
    |> QueryRunner.run_policied_aggregate(DB.mapping(), actor_user_id, packed_ids_sql, raw: true)
  end

  @doc false
  # The sets a row of the given entity type is sent with: its to-many relationships and its inverses
  # of a to-many whose other end is of one of the given synced types and isn't lazy - the ones
  # `term/2` includes.
  @spec set_names(module, MapSet.t(module)) :: list(atom)
  def set_names(entity_type, synced), do: set_names_to(entity_type, &filled?(&1, synced))

  @doc false
  # The sets of `set_names/2`, and those whose other end is lazy.
  @spec synced_set_names(module, MapSet.t(module)) :: list(atom)
  def synced_set_names(entity_type, synced) do
    set_names_to(entity_type, &MapSet.member?(synced, &1))
  end

  @doc """
  Returns the query term the fill reads the given entity type with: every row of it, with every
  to-many relationship and every inverse of a to-many whose target is one of the given synced
  types, and not a lazy one, included.
  """
  @spec term(module, list(module)) :: Query.t()
  def term(entity_type, synced_types) do
    synced = MapSet.new(synced_types)

    entity_type
    |> set_names(synced)
    |> Enum.reduce(Stage.normalize(entity_type), &Stage.include(&2, &1))
  end

  # Whether the fill sends every row of the given entity type the user may read: one of the given
  # synced types, and not one only the queries reading it send rows of.
  defp filled?(entity_type, synced) do
    MapSet.member?(synced, entity_type) and not Reflection.lazy_entity?(entity_type)
  end

  defp set_names_to(entity_type, target?) do
    to_many =
      for {name, [target], _opts} <- entity_type.__relationships__(),
          target?.(target),
          do: name

    to_many_inverses =
      for {name, _type, _opts} <- entity_type.__inverse_relationships__(),
          inverse = Entity.inverse_relationship(entity_type, name),
          not inverse.reference?,
          target?.(inverse.target),
          do: name

    Enum.sort(to_many ++ to_many_inverses)
  end
end
