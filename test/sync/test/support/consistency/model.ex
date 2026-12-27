defmodule HologramSyncTests.Consistency.Model do
  @moduledoc false

  # What each user may read in a state of the test's tables, worked out from the read rules
  # written again in Elixir rather than asked of Hologram - the oracle the consistency checks
  # compare the simulated clients against. `model_test.exs` keeps it honest: for a state with every
  # rule's branches, it answers what Hologram's own reads answer.
  #
  # A state holds rows as the wire carries them - each row's declared attributes and reference
  # ids, keyed by their names as strings, with ids, strings and booleans as JSON has them - so a
  # client's store compares with it directly.

  alias Hologram.Auth.RoleGrant
  alias Hologram.DB
  alias Hologram.DB.Codec
  alias Hologram.DB.QueryCache
  alias Hologram.Entity
  alias Hologram.Policy
  alias Hologram.Query
  alias HologramSyncTests.Entities.Board
  alias HologramSyncTests.Entities.Card
  alias HologramSyncTests.Entities.Notice
  alias HologramSyncTests.Entities.NoticeBlock
  alias HologramSyncTests.Entities.Space
  alias HologramSyncTests.Entities.SpaceMember
  alias HologramSyncTests.Entities.Tag
  alias HologramSyncTests.Entities.User

  @types [Board, Card, Notice, NoticeBlock, Space, SpaceMember, Tag, User]

  # Every type a state holds. Grant rows are among them even when the build doesn't sync them, since
  # the grants decide who reads a board.
  @state_types [RoleGrant | @types]

  # The to-many relationships a row travels with as a set of ids, by type: a card's tags, and the
  # inverse of that on a tag. Every other relationship is a to-one, whose reference field is the
  # row's, or the inverse of one, which travels as the other rows' reference fields.
  @sets %{Card => %{"tags" => Tag}, Tag => %{"cards" => Card}}

  @typedoc """
  A state of the test's tables: the rows of each type by id, role grants included, the card and tag
  pairs, the viewer grants on boards, each `{user_id, board_id}`, or `{user_id, :all}` for a
  type-wide one, and the numbers each row holds as stored, `{server_created_seq,
  server_updated_seq}` by type and id.
  """
  @type state :: %{
          grants: MapSet.t({String.t(), String.t() | :all}),
          pairs: MapSet.t({String.t(), String.t()}),
          rows: %{module => %{String.t() => map}},
          seqs: %{module => %{String.t() => {pos_integer, pos_integer}}}
        }

  @doc """
  Returns the rows of each type the given user may read in the given state, keyed by id, each with
  its fields and, for a card and a tag, the ids of the other side of their pairs it may read, sorted
  - what a client of the user holds once it's caught up. Nil is an anonymous session.

  A row of a type the server sends verdicts on holds them too, under `"$verdicts"`, when the build
  checks permissions in the browser.
  """
  @spec expected(state, String.t() | nil) :: %{module => %{String.t() => map}}
  def expected(state, user_id) do
    Map.new(types(), fn type ->
      rows =
        for {id, fields} <- Map.fetch!(state.rows, type),
            readable?(state, user_id, type, id),
            into: %{},
            do: {id, expected_row(state, user_id, type, id, fields)}

      {type, rows}
    end)
  end

  @doc """
  Returns the declared fields a row of the given type travels with, as the wire names them, sorted:
  its attributes and the reference field of each to-one relationship.
  """
  @spec fields(module) :: list(String.t())
  def fields(type) do
    attributes =
      Enum.map(type.__attributes__(), fn {name, _type, _opts} -> Atom.to_string(name) end)

    references =
      for {name, target, _opts} <- type.__relationships__(), is_atom(target), do: "#{name}_id"

    Enum.sort(attributes ++ references)
  end

  @doc """
  Returns whether the given user may read the row of the given type with the given id in the given
  state, by the read rules of the type. Nil is an anonymous session, which reads tags alone: every
  other rule names the acting user, and a `none` naming it is false without one.
  """
  @spec readable?(state, String.t() | nil, module, String.t()) :: boolean
  def readable?(state, user_id, type, id) do
    rows = Map.fetch!(state.rows, type)

    case Map.fetch(rows, id) do
      {:ok, row} -> readable_row?(state, user_id, type, id, row)
      :error -> false
    end
  end

  @doc """
  Returns the current state of the test's tables. Read with the server's own authority, so every
  row is read whoever is acting, and in a statement per type, one for the pairs and one per type
  for the numbers - a caller wanting one moment reads it where no write can commit in between.

  Role grants are read whether or not the build syncs them.
  """
  @spec snapshot() :: state
  def snapshot do
    rows =
      Map.new(@state_types, fn type ->
        rows =
          type
          |> read_all()
          |> Map.new(&{&1.id, wire_fields(type, &1)})

        {type, rows}
      end)

    # DB.sql reads a uuid column in the UUID spelling, and the rows hold entity ids.
    %{rows: pair_rows} =
      DB.sql!(~s(SELECT "source_id", "target_id" FROM "hologram_data"."#{tags_table()}"))

    pairs =
      MapSet.new(pair_rows, fn [source_id, target_id] ->
        {Entity.uuid_to_id(source_id), Entity.uuid_to_id(target_id)}
      end)

    board_type = Codec.encode_enum_value(Board)

    grants =
      for {_id, %{"entity_type" => ^board_type, "role" => "viewer"} = grant} <- rows[RoleGrant],
          into: MapSet.new(),
          do: {grant["user_id"], grant["entity_id"] || :all}

    %{grants: grants, pairs: pairs, rows: rows, seqs: seqs()}
  end

  @doc """
  Returns the sets a row of the given type travels with, by name, each with the type of the rows it
  names.
  """
  @spec sets(module) :: %{String.t() => module}
  def sets(type), do: Map.get(@sets, type, %{})

  @doc """
  Returns the entity types the test syncs, sorted. Role grants are among them when the build checks
  permissions in the browser.
  """
  @spec types() :: list(module)
  def types do
    if QueryCache.permission_checking?(), do: Enum.sort(@state_types), else: Enum.sort(@types)
  end

  defp expected_row(state, user_id, type, id, fields) do
    row = Map.merge(fields, sets(state, user_id, type, id))

    case verdicts(state, user_id, type, id, fields) do
      none when none == %{} -> row
      verdicts -> Map.put(row, "$verdicts", verdicts)
    end
  end

  defp member?(state, space_id, user_id) do
    state.rows
    |> Map.fetch!(SpaceMember)
    |> Enum.any?(fn {_id, member} ->
      member["space_id"] == space_id and member["user_id"] == user_id
    end)
  end

  defp readable_row?(_state, _user_id, Tag, _id, _row), do: true

  defp readable_row?(_state, nil, _type, _id, _row), do: false

  defp readable_row?(state, user_id, Board, id, row) do
    viewer?(state, user_id, id) or
      (row["archived"] == false and member?(state, row["space_id"], user_id))
  end

  defp readable_row?(state, user_id, Card, _id, row) do
    readable?(state, user_id, Board, row["board_id"])
  end

  defp readable_row?(state, user_id, Notice, id, _row) do
    state.rows
    |> Map.fetch!(NoticeBlock)
    |> Enum.all?(fn {_id, block} -> block["notice_id"] != id or block["user_id"] != user_id end)
  end

  # A grant on a board is read by its holder and by the board's viewers, a type-wide one by its
  # holder alone, other type-wide viewers left out.
  defp readable_row?(state, user_id, RoleGrant, _id, row) do
    row["user_id"] == user_id or
      (row["entity_id"] != nil and viewer?(state, user_id, row["entity_id"]))
  end

  defp readable_row?(state, user_id, Space, id, _row), do: member?(state, id, user_id)

  defp readable_row?(_state, user_id, User, id, _row), do: id == user_id

  defp readable_row?(_state, user_id, type, _id, row) when type in [NoticeBlock, SpaceMember] do
    row["user_id"] == user_id
  end

  # A card's tags and a tag's cards, kept to the ones the user may read, as the fill keeps a set.
  defp sets(state, user_id, type, id) do
    type
    |> sets()
    |> Map.new(fn {name, target_type} ->
      named =
        state.pairs
        |> Enum.map(&other_side(type, &1, id))
        |> Enum.reject(&is_nil/1)

      {name, set_ids(state, user_id, target_type, named)}
    end)
  end

  defp other_side(Card, {id, tag_id}, id), do: tag_id

  defp other_side(Tag, {card_id, id}, id), do: card_id

  defp other_side(_type, _pair, _id), do: nil

  defp set_ids(state, user_id, type, ids) do
    ids
    |> Enum.filter(&readable?(state, user_id, type, &1))
    |> Enum.sort()
  end

  defp read_all(type) do
    type
    |> Query.trust()
    |> DB.read()
  end

  # Read as stored: a read through the rules hides a number above the final limit, and the checks
  # judge what a client was shown against the numbers as they are. The ids come back in the UUID
  # spelling and are keyed by the entity id spelling the rows use.
  defp seqs do
    Map.new(@state_types, fn type ->
      %{rows: rows} =
        DB.sql!(
          ~s(SELECT "id", "server_created_seq", "server_updated_seq" ) <>
            ~s(FROM "hologram_data"."#{DB.table_name(type)}")
        )

      {type,
       Map.new(rows, fn [id, created_seq, updated_seq] ->
         {Entity.uuid_to_id(id), {created_seq, updated_seq}}
       end)}
    end)
  end

  defp tags_table, do: DB.join_table_name(Card, :tags)

  # The answer to an operation the server sends its verdict on, for a row the user may read. An
  # operation with no clause here raises, so a rule added to the app can't go unchecked.
  defp verdict(_state, _user_id, type, :read, _id, _row) when type in [Board, Notice, Space],
    do: true

  defp verdict(state, user_id, Board, operation, _id, row)
       when operation in [:rename, {:update, :name}] do
    row["archived"] == false and member?(state, row["space_id"], user_id)
  end

  defp verdict(state, user_id, Board, operation, id, row)
       when operation in [:archive, {:update, :archived}] do
    viewer?(state, user_id, id) and member?(state, row["space_id"], user_id)
  end

  # Only the keys are the library's, since each holds a digest of its rules.
  defp verdicts(state, user_id, type, id, row) do
    if QueryCache.permission_checking?() do
      type
      |> Policy.verdict_operations()
      |> Map.new(fn {key, operation} ->
        {key, verdict(state, user_id, type, operation, id, row)}
      end)
    else
      %{}
    end
  end

  defp viewer?(state, user_id, board_id) do
    MapSet.member?(state.grants, {user_id, board_id}) or
      MapSet.member?(state.grants, {user_id, :all})
  end

  defp wire_fields(type, entity) do
    type
    |> fields()
    |> Map.new(&{&1, wire_value(Map.fetch!(entity, String.to_existing_atom(&1)))})
  end

  # The enums of the test's rows are the grants' alone: an entity type and a role.
  defp wire_value(value) when is_atom(value) and not is_boolean(value) and value != nil,
    do: Codec.encode_enum_value(value)

  defp wire_value(value), do: value
end
