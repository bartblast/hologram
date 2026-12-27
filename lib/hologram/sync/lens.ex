defmodule Hologram.Sync.Lens do
  @moduledoc false

  # What a tab built against an older data model calls each thing the current model declares: the
  # name every entity type, attribute, relationship, enum value and role had at the point of the
  # migration history the tab's bundle was built at, or that it is new since. Worked out from the
  # ops of every migration file after that point, walked forward in order, so a chain of several
  # deploys reads as one.
  #
  # Additions, renames and changes that leave a row's shape as it was are served by the current rows
  # under the tab's own names, with what is new left out. A deleted attribute or relationship is
  # served when its op says what old clients get, and so is a deleted entity type, whose rows the tab
  # is told to drop. An attribute of another type is cast back, or goes out as what its op says. A
  # member turned optional goes out as it is, with what its op says in place of nil, or without the
  # rows holding nil when it says nothing. An enum value added since goes out as the older one its op
  # says old clients get, or keeps the rows holding it from the tab when it says nothing. A to-one
  # turned into a to-many goes out as the only row it leads to, and a row leading to several as its op
  # says, or not at all when it says nothing. A change of something added since needs nothing, since
  # the tab never had it. Anything else a tab's code could miss - a deleted role, a type with no cast
  # back, an attribute turned server-only, a relationship to another entity type - makes the chain
  # unservable, and the tab is told to reload as before.
  #
  # The state is keyed by the names the model has at each step of the walk, and maps each to its
  # name at the tab's point, or a marker saying it is new since (see `new_since/0`). A name the
  # walk never touched is absent and means itself, so a chain renaming one attribute costs one
  # entry, whatever the size of the model. The model term at the tab's point answers what the
  # ops can't: whether an attribute was server-only for the tab, what the tab takes a deleted member
  # to hold, and which entity type the tab took as its user.
  #
  # A member the tab has that no current one goes out as is given: a stand-in computes its value
  # from the current row (see `Hologram.Sync.Lens.StandIn`), and it's sent under the member's old
  # name. A row a stand-in has no value for is kept from the tab. The op deleting or reshaping the
  # member makes the stand-in, and each op after it rewrites it, so it always reads fields of the
  # current row. One can read related rows too, which a row read on its own doesn't hold, so what
  # the tab gets for a row of such a type is worked out by `Hologram.Sync.Lens.Related`.

  alias Hologram.Auth.RoleGrant
  alias Hologram.DB.Codec
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Migration.History
  alias Hologram.Migration.Value
  alias Hologram.Policy.Edges
  alias Hologram.Sync.Lens.StandIn

  # `data_model_digest` is the digest of the running data model the lens translates from, set by
  # `for_digest/1` for the stream starting a session with it, and the session before everything it
  # sends, to check that model still runs.
  #
  # `deleted_types` are the entity types the tab has that a file has deleted since, sorted, under the
  # tab's own names. The current model can use one of the names again for another type.
  #
  # `reordered` holds the enum attributes whose values a file has put in another order since, under
  # the names the model has at each step of the walk, each with its values in the tab's order, under
  # the tab's names. Those are all the values the tab has, the ones deleted since included. A reorder
  # of an attribute new since isn't noted. It stands apart from `types`, since an order translates no
  # name: points sharing a digest share the order too, so it has no say in whether they agree (see
  # `for_digest/3`).
  defstruct data_model_digest: nil,
            deleted_types: [],
            global_roles: %{},
            reordered: %{},
            resolved: nil,
            types: %{}

  # The values of the members given to the tab for a row, and their revisions, by the members' old
  # names.
  @type given_row :: {%{atom => any}, %{atom => pos_integer}}

  @type old(name) :: name | :"$new"

  @type t :: %__MODULE__{
          data_model_digest: String.t() | nil,
          deleted_types: list(module),
          global_roles: %{module => old(module)},
          reordered: %{module => %{atom => list(atom)}},
          resolved: resolved | nil,
          types: %{module => type_entry}
        }

  # What the lens answers for a name new since. An atom no declared name can be: attribute and
  # relationship names can't hold a `$`, enum values and entity role names begin with a lowercase
  # letter or an underscore unless they are modules, and entity types and global roles are
  # modules.
  @new :"$new"

  @type history :: History.t()

  # The lens in what a frame spells: labels, wire keys and encoded enum values (see `resolve/2`).
  @type resolved :: %{
          by_label: %{String.t() => module},
          by_old_label: %{String.t() => module},
          entity_types: MapSet.t(module),
          grant_global_roles: %{String.t() => old(String.t())},
          grant_roles: %{String.t() => %{String.t() => old(String.t())}},
          grant_types: %{String.t() => old(String.t())},
          wire: %{module => wire_entry}
        }

  @type wire_entry :: %{
          edges: %{String.t() => old(String.t())},
          enums: %{atom => %{String.t() => old(String.t())}},
          keys: %{atom => old(atom)},
          label: old(String.t())
        }

  @grant_label Codec.encode_enum_value(RoleGrant)

  @system_fields Enum.map(Entity.system_attributes(), &elem(&1, 0))

  # What a frame spells of a type the lens changes nothing of, bar its label.
  @untouched_wire %{edges: %{}, enums: %{}, keys: %{}, label: nil}

  # Where a delta's data holds what the tab gets for the members given to it, from `put_given/4`
  # until the delta is translated. It never goes out.
  @given :"$given"

  # A type entry mapping no name of the type to another, and giving the tab nothing.
  @untouched_entry %{
    attributes: %{},
    enums: %{},
    given: %{},
    merged: %{},
    old: nil,
    relationships: %{},
    required: [],
    reshaped: [],
    roles: %{}
  }

  # `given` holds the old members no current one goes out as, by their old names. A member that is
  # only renamed stays in `attributes` or `relationships`, where a current member whose old one is
  # given is new since.
  #
  # `merged` holds the values added to each enum attribute since that go out as an older one, which
  # still stands in the enum, in the order they were added. So the tab calls both by one name in
  # `enums`, and means the older one by it.
  #
  # `required` holds the current fields, sorted, that go out as they are for a member the tab's
  # model requires, and can hold nil now. It's worked out at the end of the walk.
  #
  # `reshaped` holds the current fields that are new since because of a change of their own member,
  # which is given to the tab as it was. What it's given needn't be computed from them. A to-one turned
  # into a to-many needs no entry here, since the tab is always given a value read from the to-many.
  @type type_entry :: %{
          attributes: %{atom => old(atom)},
          enums: %{atom => %{atom => old(atom)}},
          given: %{atom => given},
          merged: %{atom => list(atom)},
          old: old(module),
          relationships: %{atom => old(atom)},
          required: list(atom),
          reshaped: list(StandIn.leaf()),
          roles: %{atom => old(atom)}
        }

  # What the tab gets for a member, and the member's definition in the tab's model.
  @type given :: %{
          kind: :attribute | :relationship,
          opts: keyword,
          required?: boolean,
          stand_in: StandIn.t(),
          type: atom | [module]
        }

  # Changes of an attribute's options that leave every row's shape as an old tab expects it:
  # defaults and bounds are checked on writes, and a column made unique or required keeps the
  # values it held. A fill of the NULLs a required column held changes rows at rest, which the
  # migration logs, and the caller fills the tab again after any migration (see
  # `Hologram.Sync.Cursor.types_digest/4`).
  @attribute_keys_kept [
    :backfill,
    :default,
    :format,
    :in,
    :length,
    :max,
    :max_length,
    :min,
    :min_length,
    :unique
  ]

  # Changes that say what rows hold from then on, which a stand-in can answer for.
  @keys_reshaping [:old_clients_get, :optional, :type]

  @member_deletes [:delete_attribute, :delete_relationship]

  @member_updates [:update_attribute, :update_relationship]

  @relationship_keys_kept [:backfill, :sort, :unique]

  @role_keys_kept [:extends, :granted_to]

  @doc """
  Returns the lens a tab built at a point of the migration history is served through, given the
  model term at that point (see `Hologram.Entity.Model.fold/3`) and the ops of every migration file
  after it, in order - or `:unservable` when one of them changes something the tab's code reads in
  a way that no renaming, cast back or value the op says old clients get can give back.

  No ops give the lens that changes nothing. When one of them deletes an attribute or a
  relationship, changes its type or turns it optional, all have to be ones the model term folds by,
  since what the tab gets is worked out from the models around the op.
  """
  @spec build(%{atom => any}, list(map)) :: {:ok, t} | :unservable
  def build(old_model, ops) do
    # Only what the tab gets for a deleted or reshaped member needs the models between the ops.
    model = if Enum.any?(ops, &(&1.op in @member_deletes or reshapes?(&1))), do: old_model

    start = {%__MODULE__{}, old_model.user_entity_type, model}

    step_fun = fn op, {lens, user_entity_type, model} ->
      next_model = model && Model.fold_op(model, op)
      models = {model, next_model}

      with %__MODULE__{} = rewritten <- rewrite_given(lens, op, models),
           {%__MODULE__{} = stepped, next_user_entity_type} <-
             step(op, rewritten, user_entity_type, old_model, models) do
        {:cont, {stepped, next_user_entity_type, next_model}}
      else
        _unservable -> {:halt, :unservable}
      end
    end

    case Enum.reduce_while(ops, start, step_fun) do
      :unservable ->
        :unservable

      {lens, _user_entity_type, model} ->
        if keeps_all_rows?(lens, model),
          do: :unservable,
          else: {:ok, put_required(lens, old_model, model)}
    end
  end

  @doc """
  Returns the lens a tab of the given client digest is served through, resolved for the current
  model's entity types, or `:error` when it can't be served through one: the digest names no point
  of the release's migration history, the release's files no longer say what that point held, or a
  change since it can't be given back (see `build/2`).

  A client digest names one point of the history (see `Hologram.Migration.History.build/3`). Once a
  history leading to the running model is read, it is kept for that model, and each point's lens is
  built once and kept under a key of its own, so a lens a session holds is never replaced under it.
  Each is worked out by one process at a time, so a wave of old tabs reconnecting after a deploy
  reads the table and builds a point's lens once, and a digest naming no point then costs one map
  lookup. A history leading elsewhere is not kept, nor is a read the database fails, which raises.
  """
  @spec for_digest(String.t()) :: {:ok, t} | :error
  def for_digest(data_model_digest) do
    current_digest = Model.digest()
    entity_types = Model.entity_types()

    with {:ok, history} <- History.read(current_digest),
         {:ok, versions} <- History.positions(history, data_model_digest) do
      agreed(versions, &cached_lens(current_digest, &1, history, entity_types))
    end
  end

  @doc """
  Returns the history `for_digest/3` reads (see `Hologram.Migration.History.build/3`).
  """
  @spec history(
          %{String.t() => String.t()},
          list(%{atom => any}),
          %{String.t() => DateTime.t()}
        ) :: history
  defdelegate history(recorded, migrations, applied \\ %{}), to: History, as: :build

  @doc """
  Returns what `for_digest/1` answers for the given digest, given the history (see `history/3`) and
  the current model's entity types.

  A recorded point the release has no migration for can't be served from, and neither can one
  before a recorded version the release lacks, since its ops are what the lens is built from. Nor
  can one whose files aren't the ones the database had applied by then - one since removed, or one
  applied out of order, like an older file merged late - unless they still fold to the digest the
  point recorded.

  A client digest names one point, so a tab built before two attributes swapped names through a
  temporary one is served through a lens that swaps them back, even when the swap ends at a model
  of the same data model digest.
  """
  @spec for_digest(String.t(), history, list(module)) :: {:ok, t} | :error
  def for_digest(data_model_digest, history, entity_types) do
    with {:ok, versions} <- History.positions(history, data_model_digest) do
      agreed(versions, &lens_at(&1, history, entity_types))
    end
  end

  @doc """
  Drops what `for_digest/1` keeps, the history it read included: on each compile and start of the
  app, since a migration file added while the data model stays changes what a kept lens must hold,
  and in tests that change the migration table.
  """
  @spec reset_cache() :: :ok
  def reset_cache do
    History.reset_cache()

    for {key, _value} <- :persistent_term.get(),
        is_tuple(key) and tuple_size(key) > 1 and elem(key, 0) == __MODULE__ do
      :persistent_term.erase(key)
    end

    :ok
  end

  @doc """
  Returns whether some enum attribute has the given value under another name for the tab, has had it
  added since, or has another value now that the tab calls by it - so the value, met without the
  attribute it comes from, may not mean what it means to the tab.
  """
  @spec changed_enum_value?(t, atom) :: boolean
  def changed_enum_value?(lens, value) do
    names =
      for {_entity_type, entry} <- lens.types,
          values <- Map.values(entry.enums) ++ given_labels(entry),
          {current, old} when current != old <- values,
          do: [current, old]

    Enum.any?(names, &(value in &1))
  end

  @doc """
  Returns the current value of the given enum attribute of the given entity type that the tab calls
  by the given name. A name the tab has for none of the changed values is returned as it is. When a
  value added since goes out under the name too, it's the older one.
  """
  @spec current_enum_value(t, module, atom, any) :: any
  def current_enum_value(lens, entity_type, attribute, old_value) do
    lens
    |> type_entry(entity_type)
    |> own_values(attribute)
    |> current_name(old_value)
  end

  @doc """
  Returns the current names of everything the tab has under another name, by the tab's name: entity
  types, attributes, relationships, reference fields of relationships, enum values and roles. One
  name can stand for several things, each renamed on its own. An enum value added since that goes out
  as an older one isn't among them, since the tab means the older one by the name.
  """
  @spec current_names(t) :: %{atom => list(atom)}
  def current_names(lens) do
    type_names = Enum.map(lens.types, fn {entity_type, entry} -> {entity_type, entry.old} end)

    # A type new since has members the walk may have renamed, none of which the tab knows.
    member_names =
      for {_entity_type, entry} <- lens.types,
          entry.old != @new,
          name <- member_names(entry),
          do: name

    [type_names, lens.global_roles, member_names]
    |> Enum.concat()
    |> Enum.reject(fn {current, old} -> old in [@new, current] end)
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.group_by(fn {_current, old} -> old end, fn {current, _old} -> current end)
  end

  @doc """
  Returns the current role that the tab calls by the given name: one of the given entity type, or a
  global one for nil. A name the tab has for none of the changed roles is returned as it is.
  """
  @spec current_role(t, module | nil, any) :: any
  def current_role(lens, nil, old_role), do: current_name(lens.global_roles, old_role)

  def current_role(lens, entity_type, old_role) do
    lens
    |> type_entry(entity_type)
    |> Map.fetch!(:roles)
    |> current_name(old_role)
  end

  @doc """
  Returns the current entity type of the given type label as the tab spells it - a type it names
  by its name at its point of the history - or nil for a label naming no type of the current model.
  Asked of a resolved lens (see `resolve/2`).
  """
  @spec current_type(t, String.t()) :: module | nil
  def current_type(%__MODULE__{resolved: resolved} = lens, old_label) do
    case Map.fetch(resolved.by_old_label, old_label) do
      {:ok, entity_type} ->
        entity_type

      :error ->
        entity_type = existing_module(old_label)

        # A current type under a name the walk touched was renamed to it, or created under it:
        # the tab's type of that name is another, or none.
        if MapSet.member?(resolved.entity_types, entity_type) and
             not Map.has_key?(lens.types, entity_type),
           do: entity_type
    end
  end

  @doc """
  Returns whether the given type label, as the tab spells it, is of an entity type it has that was
  deleted since, with its migration saying what old clients get.
  """
  @spec deleted_type?(t, String.t()) :: boolean
  def deleted_type?(lens, old_label), do: Enum.any?(lens.deleted_types, &(label(&1) == old_label))

  @doc """
  Returns the given message of a sync session to its client - deltas, the links at held rows or a
  completeness marker - translated into the tab's names, and any other message as it is (see
  `resolve/2`).

  Every delta's type takes its old label, and a delta of a type new since is dropped. A row's data
  and revisions take the old keys, without the keys of what is new since, and its enum values
  their old labels. What `put_given/4` put in the delta goes under the old names. A patch left with
  nothing to say is dropped, and so is an edge of a relationship new since. Verdicts pass as they
  are: a verdict is keyed by a digest of its condition, so one whose condition the tab's rules spell
  the same way keeps its key and meaning, and one they spell otherwise is a key the tab never asks
  for. A row marked as the tab's own keeps its mark.

  A grant's entity type and role take their old labels too: an entity role is named per entity
  type, a global role by its module when the grant names no entity type.

  A row the tab can't be told about (see `servable?/2`) is to be kept from it before this: one
  reaching here goes as a dropped delta rather than with a label the tab doesn't know.
  """
  @spec message(t, tuple) :: tuple
  def message(lens, {:sync_deltas, cursor, deltas, claim, final_seq}) do
    {:sync_deltas, cursor, Enum.flat_map(deltas, &delta(lens, &1)), claim, final_seq}
  end

  def message(lens, {:sync_synced, {:types, types, applied_seq}, cursor, final_seq}) do
    old_types =
      types
      |> Enum.map(&old_type(lens, &1))
      |> Enum.reject(&(&1 == @new))

    {:sync_synced, {:types, old_types, applied_seq}, cursor, final_seq}
  end

  def message(lens, {:sync_query, {:held, ids_by_label, links}}) do
    {:sync_query, {:held, ids_by_label, Enum.flat_map(links, &delta(lens, &1))}}
  end

  def message(_lens, message), do: message

  @doc """
  Returns the given delta, putting or patching a row of the given entity type, with the given values
  of the row (see `given_values/2`) and their revisions (see `given_revisions/2`) as the tab is sent
  them, for `message/2` to put under their old names. A put takes every one of them, and a patch
  those computed from a field it carries or from related rows, whose changes are in no delta of the
  row.
  """
  @spec put_given(t, map, module, given_row) :: map
  def put_given(lens, delta, entity_type, {values, revisions}) do
    sent =
      for {name, given} <- given(lens, entity_type),
          delta.op == :put_entity or reads_related?(given) or reads_any?(given, delta.data),
          do: {name, given_key(name, given), given}

    data = Map.new(sent, fn {name, key, given} -> {key, wire_value(values[name], given)} end)

    key_revisions =
      for {name, key, _given} <- sent,
          revision = revisions[name],
          into: %{},
          do: {key, revision}

    put_in(delta, [:data, @given], Map.put(data, :"$revisions", key_revisions))
  end

  @doc """
  Returns the given lens with what a frame spells worked out for it, from the given entity types
  of the current model: each type's old label, the wire keys of its attributes and relationships -
  a to-one's reference field, a to-many's set - with their old names, and the old labels of its
  enum values. An inverse of a to-many whose relationship is new since, or whose name the tab has
  for another member (see `old_name?/3`), is a set the tab never had. Other inverses keep their names: they are declared in code, not in the model, so the history
  says nothing of them. An inverse of a to-one never travels, its rows' reference fields saying
  what it holds.
  """
  @spec resolve(t, list(module)) :: t
  def resolve(lens, entity_types) do
    current_types = MapSet.new(entity_types)

    # A type new since is dropped whatever its module declares, listed or not.
    new_types =
      for {entity_type, %{old: @new}} <- lens.types,
          into: %{},
          do: {entity_type, %{@untouched_wire | label: @new}}

    wire =
      entity_types
      |> Enum.map(&{&1, wire_entry(lens, &1)})
      |> Enum.reject(fn {entity_type, entry} -> untouched?(lens, entity_type, entry) end)
      |> Map.new()
      |> Map.merge(new_types)

    # A renamed type the current model lists, so the two ways `current_type/2` answers agree.
    by_old_label =
      for {entity_type, %{old: old}} <- lens.types,
          old != @new,
          MapSet.member?(current_types, entity_type),
          into: %{},
          do: {label(old), entity_type}

    resolved = %{
      by_label: Map.new(wire, fn {entity_type, _entry} -> {label(entity_type), entity_type} end),
      by_old_label: by_old_label,
      entity_types: current_types,
      grant_global_roles:
        Map.new(lens.global_roles, fn {role, old} -> {label(role), old_label(old)} end),
      grant_roles:
        Map.new(lens.types, fn {entity_type, entry} ->
          {label(entity_type),
           Map.new(entry.roles, fn {role, old} -> {label(role), old_label(old)} end)}
        end),
      grant_types:
        Map.new(lens.types, fn {entity_type, entry} ->
          {label(entity_type), old_label(entry.old)}
        end),
      wire: wire
    }

    %{lens | resolved: resolved}
  end

  @doc """
  Returns the given row with the rows of its to-many sets the tab can't be told about left out
  (see `servable?/2`), so no set it is sent names a row it is kept from. A set new since, which the
  tab is never sent, is left empty, so it names no row either.

  The given function says which rows the tab can be told about.
  """
  @spec servable_members(t, struct, (struct -> boolean)) :: struct
  def servable_members(lens, %entity_type{} = row, servable?) do
    to_many = for {name, [_target], _opts} <- entity_type.__relationships__(), do: name
    inverses = for {name, _type, _opts} <- entity_type.__inverse_relationships__(), do: name

    sets = Enum.filter(to_many ++ inverses, &is_list(Map.get(row, &1)))

    Enum.reduce(sets, row, fn name, acc ->
      if new_set?(lens, entity_type, name),
        do: Map.put(acc, name, []),
        else: Map.update!(acc, name, &Enum.filter(&1, servable?))
    end)
  end

  @doc """
  Returns whether the tab can be told about the given row: not when it holds an enum value new
  since, which the tab's code has no label for and no older one stands in for, nor when it holds nil
  in a member the tab's model requires, nor when a member given to the tab has no value that model
  allows, nor for a role grant naming an entity type or a role new since.

  A row of a type `reads_related?/2` is true for has to hold the related rows its stand-ins read
  (see `Hologram.Sync.Lens.Related.servable/3`).
  """
  @spec servable?(t, struct) :: boolean
  def servable?(lens, row), do: given_values(lens, row) != :none

  @doc """
  Returns whether the tab has every value of the given row that it's sent as it is, bar its name. A
  row it lacks one of is kept from it, whatever it's given for the row (see `servable?/2`).
  """
  @spec known_values?(t, struct) :: boolean
  def known_values?(lens, %RoleGrant{entity_type: nil, role: role}) do
    old_global_role(lens, role) != @new
  end

  def known_values?(lens, %RoleGrant{entity_type: entity_type, role: role}) do
    old_type(lens, entity_type) != @new and old_role(lens, entity_type, role) != @new
  end

  def known_values?(lens, %entity_type{} = row) do
    known_labels?(lens, entity_type, row, &entity_type.__attributes__/0) and
      Enum.all?(type_entry(lens, entity_type).required, &(not is_nil(Map.get(row, &1))))
  end

  @doc """
  Returns the values of the members given to the tab for the given row, by the members' old names,
  or `:none` when the tab can't be told about the row (see `servable?/2`). The values
  are native: `put_given/4` writes them as a frame carries them.

  The row has to hold the related rows the type's stand-ins read (see
  `Hologram.Sync.Lens.StandIn.value/2`).
  """
  @spec given_values(t, struct) :: {:ok, %{atom => any}} | :none
  def given_values(lens, %entity_type{} = row) do
    if known_values?(lens, row) do
      lens
      |> given(entity_type)
      |> Enum.reduce_while({:ok, %{}}, &put_given_value(&1, &2, row))
    else
      :none
    end
  end

  @doc """
  Returns the revisions of what `given_values/2` gives for the given row, by the members' old names.
  One computed from no field with a revision has none.

  A value's revision is the highest of the fields it's computed from, the ones of related rows
  included, so the tab takes it as newer whenever one of them moved.
  """
  @spec given_revisions(t, struct) :: %{atom => pos_integer}
  def given_revisions(lens, %entity_type{} = row) do
    for {name, given} <- given(lens, entity_type),
        revision = StandIn.revision(given.stand_in, row),
        into: %{},
        do: {name, revision}
  end

  @doc """
  Returns whether the tab is given a value computed from related rows for rows of the given entity
  type. Such a value can move with no change of the row itself.
  """
  @spec reads_related?(t, module) :: boolean
  def reads_related?(lens, entity_type) do
    lens
    |> given(entity_type)
    |> Enum.any?(fn {_name, given} -> reads_related?(given) end)
  end

  @doc """
  Returns whether the tab is given a value computed from a set of related rows, for rows of the
  given entity type. Such a value can move with no change but of what its user may read: a related
  row they may no longer read leaves the set, while through a to-one the whole row is kept from the
  tab.
  """
  @spec reads_related_set?(t, module) :: boolean
  def reads_related_set?(lens, entity_type) do
    lens
    |> related_paths(entity_type)
    |> Enum.any?(fn {chain, _type, _names} ->
      {hops, [step]} = Enum.split(chain, -1)

      entity_type
      |> Entity.path_target(hops)
      |> set_step?(step)
    end)
  end

  @doc """
  Returns what the tab is given a value computed from of related rows, by entity type, as
  `Hologram.Policy.Edges.index/2` takes it (see `Hologram.Sync.Lens.StandIn.paths/1`). A type given
  no such value is left out, and so is one new since.
  """
  @spec related_paths(t) :: %{module => Edges.paths()}
  def related_paths(lens) do
    for {entity_type, _entry} <- lens.types,
        paths = related_paths(lens, entity_type),
        paths != [],
        into: %{},
        do: {entity_type, paths}
  end

  @doc """
  Returns whether the tab can be kept from some row of the given entity type (see `servable?/2`) -
  which a caller holding only ids has to read rows to find out.
  """
  @spec withholds?(t, module) :: boolean
  def withholds?(lens, RoleGrant) do
    new_grant_values(lens) != %{entity_types: [], roles: %{}}
  end

  # A stand-in gives an enum value the tab lacks only through a label new since or a fn, and
  # `StandIn.may_give_none?/1` is true for both.
  def withholds?(lens, entity_type) do
    new_enum_values(lens, entity_type) != %{} or type_entry(lens, entity_type).required != [] or
      lens
      |> given(entity_type)
      |> Enum.any?(fn {_name, given} ->
        StandIn.may_give_none?(given.stand_in) or gives_refused_nil?(given, entity_type)
      end)
  end

  @doc """
  Returns whether the tab can be kept from some row of the given entity type for a reason only the
  values computed from the row tell, so no clause of a query can leave it out (see
  `Hologram.Sync.Lens.Term.withhold/2`): a value that doesn't cast back, an `old_clients_get:` with no
  value for the row, one giving nil for a member the tab's model requires, or a to-many that was a
  to-one leading to several rows, or to none when the tab's model requires it.
  """
  @spec hides_past_clauses?(t, module) :: boolean
  # A grant is kept from the tab only for the entity type or the role it names.
  def hides_past_clauses?(_lens, RoleGrant), do: false

  def hides_past_clauses?(lens, entity_type) do
    lens
    |> given(entity_type)
    |> Enum.any?(fn {_name, given} ->
      StandIn.may_give_none?(given.stand_in) or
        (gives_refused_nil?(given, entity_type) and not bare?(given.stand_in))
    end)
  end

  @doc """
  Returns the fields of the given entity type whose rows holding nil are kept from the tab, sorted:
  each goes out as it is for a member the tab's model requires, and is optional now. One a stand-in
  does more than read isn't among them.
  """
  @spec required_fields(t, module) :: list(atom)
  def required_fields(lens, entity_type) do
    given_fields =
      for {_name, %{stand_in: {_kind, field} = stand_in} = given} <- given(lens, entity_type),
          bare?(stand_in),
          gives_refused_nil?(given, entity_type),
          do: field

    (type_entry(lens, entity_type).required ++ given_fields)
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  Returns the values new since of each enum attribute of the given entity type that the tab is sent,
  by attribute: a row holding one is kept from the tab (see `servable?/2`). One that goes out as an
  older value isn't among them, and an attribute with no such value is left out. A role grant's values
  are `new_grant_values/1`'s.
  """
  @spec new_enum_values(t, module) :: %{atom => list(atom)}
  def new_enum_values(lens, entity_type) do
    for {attribute, values} <- sent_enums(lens, entity_type, &entity_type.__attributes__/0),
        new_values = new_names(values),
        new_values != [],
        into: %{},
        do: {attribute, new_values}
  end

  @doc """
  Returns what a role grant can name that is new since, which keeps the grant from the tab (see
  `servable?/2`): the entity types, and the roles by the entity type they are held on, the global
  ones under nil. The roles of an entity type new since are left out, since the type alone decides.
  """
  @spec new_grant_values(t) :: %{
          entity_types: list(module),
          roles: %{(module | nil) => list(atom)}
        }
  def new_grant_values(lens) do
    {new_types, known_types} =
      Enum.split_with(lens.types, fn {_entity_type, entry} -> entry.old == @new end)

    entity_roles =
      Enum.map(known_types, fn {entity_type, entry} -> {entity_type, entry.roles} end)

    roles =
      for {scope, roles} <- [{nil, lens.global_roles} | entity_roles],
          new_roles = new_names(roles),
          new_roles != [],
          into: %{},
          do: {scope, new_roles}

    entity_types =
      new_types
      |> Enum.map(fn {entity_type, _entry} -> entity_type end)
      |> Enum.sort()

    %{entity_types: entity_types, roles: roles}
  end

  @doc """
  Returns what the lens answers for a name new since, which the tab's model doesn't have.
  """
  @spec new_since() :: :"$new"
  def new_since, do: @new

  @doc """
  Returns what the tab calls the given attribute of the given entity type, or the new-since
  marker (see `new_since/0`).
  """
  @spec old_attribute(t, module, atom) :: old(atom)
  def old_attribute(lens, entity_type, name), do: old_member(lens, entity_type, :attributes, name)

  @doc """
  Returns the values the tab has for the given enum attribute of the given entity type, in its order,
  each with the current values that go out as it. The attribute is one the tab has. A value deleted
  since has none, and is there only when the attribute is `reordered?/3`, since its place isn't known
  otherwise.
  """
  @spec old_enum_order(t, module, atom) :: list({atom, list(atom)})
  def old_enum_order(lens, entity_type, attribute) do
    {_name, :enum, opts} = List.keyfind!(entity_type.__attributes__(), attribute, 0)
    values = Keyword.fetch!(opts, :values)

    old_values =
      case lens.reordered do
        %{^entity_type => %{^attribute => old_values}} ->
          old_values

        _not_reordered ->
          declared_order(lens, entity_type, attribute)
      end

    current_values = Enum.group_by(values, &old_enum_value(lens, entity_type, attribute, &1))

    Enum.map(old_values, &{&1, Map.get(current_values, &1, [])})
  end

  @doc """
  Returns what the tab calls the given value of the given enum attribute of the given entity type,
  or the new-since marker - for a value added since that no older one stands in for, or a value of an
  attribute or a type added since. Several values can have one name (see `shared_enum_names?/3`).
  """
  @spec old_enum_value(t, module, atom, atom) :: old(atom)
  def old_enum_value(lens, entity_type, attribute, value) do
    case old_attribute(lens, entity_type, attribute) do
      @new ->
        @new

      _old_attribute ->
        values = Map.get(type_entry(lens, entity_type).enums, attribute, %{})

        Map.get(values, value, value)
    end
  end

  @doc """
  Returns what the tab calls the given global role module, or the new-since marker.
  """
  @spec old_global_role(t, module) :: old(module)
  def old_global_role(lens, role), do: Map.get(lens.global_roles, role, role)

  @doc """
  Returns what the given inverse of a to-many of the given entity type reverses, in the tab's names:
  the entity type its rows are of, and the name of the relationship there. An inverse `resolve/2`
  takes for a set the tab never had gives the new-since marker (see `new_since/0`), and so does one
  of an entity type new since.
  """
  @spec old_inverse(t, module, atom) :: {module, atom} | :"$new"
  def old_inverse(lens, entity_type, name) do
    %{forward: forward, target: target} =
      inverse = Entity.inverse_relationship(entity_type, name)

    if old_type(lens, entity_type) == @new or new_inverse?(lens, entity_type, name, inverse),
      do: @new,
      else: {old_type(lens, target), old_relationship(lens, target, forward)}
  end

  @doc """
  Returns whether the tab calls an attribute, a relationship or a to-one's reference field of the
  given entity type, renamed since or given to it, by the given name. A derived field or an inverse
  of that name is then another thing than the tab's: code declares those, so the history doesn't say
  that the name is new.
  """
  @spec old_name?(t, module, atom) :: boolean
  def old_name?(lens, entity_type, name) do
    entry = type_entry(lens, entity_type)

    old_references =
      for {relationship_name, type, _opts} <- entity_type.__relationships__(),
          not is_list(type),
          old = entry.relationships[relationship_name],
          do: "#{old}_id"

    given_names = Enum.flat_map(entry.given, fn {old, given} -> [old, given_key(old, given)] end)

    name in Map.values(entry.attributes) or name in Map.values(entry.relationships) or
      name in given_names or Atom.to_string(name) in old_references
  end

  @doc """
  Returns what the tab calls the reference field of the given to-one relationship of the given
  entity type, or the new-since marker.
  """
  @spec old_reference(t, module, atom) :: old(atom)
  def old_reference(lens, entity_type, relationship_name) do
    case old_relationship(lens, entity_type, relationship_name) do
      @new -> @new
      old -> reference_key(old)
    end
  end

  @doc """
  Returns what the tab calls the given relationship of the given entity type, or the new-since
  marker.
  """
  @spec old_relationship(t, module, atom) :: old(atom)
  def old_relationship(lens, entity_type, name) do
    old_member(lens, entity_type, :relationships, name)
  end

  @doc """
  Returns what the tab calls the given role of the given entity type, or the new-since marker.
  """
  @spec old_role(t, module, atom) :: old(atom)
  def old_role(lens, entity_type, name), do: old_member(lens, entity_type, :roles, name)

  @doc """
  Returns what the tab gets for the given row of the given entity type, or `:withheld` when the tab
  isn't told about it, for an app's tests of its migrations. The row is a plain map of its fields by
  atom, values native, in the shape the given model - the current one, which the lens translates
  from - has (see `Hologram.Migration.Rows`).

  The row comes out with the tab's names of its attributes, relationships and reference fields, its
  enum values with the tab's labels, and without what is new since and the server-only attributes.
  System fields go out as they are. Nested rows and `{Type, ref}` lists come out the same way under
  the tab's names, without the rows the tab isn't told about. A nested to-one row it isn't told
  about leaves its reference, when the row gives its id. A `{Type, ref}` list the tab has no link
  for is left out. The members the tab has that no current one goes out as are given to it, as
  serving gives them (see `given_values/2`): a to-one under its reference field.

  A row is withheld when it holds an enum value new since, which no older one stands in for, or is
  of a type new since, or of one deleted since with old clients getting none of its rows. So is one
  holding nil in a member the tab's model requires, or one a given member has no value for the tab
  of.

  A nested row reads the id the reference beside it gives, and a row in a `{Type, ref}` list reads
  the row holding the list as the row under `ref`, its id as the reference.

  Raises `Hologram.MisuseError` for a row that isn't a map, a type the model doesn't have, a field
  its type doesn't have there, a value of the wrong kind for a to-one or a to-many, a to-one whose
  reference and row disagree on nil, a nested row whose id or reference the row holding it
  contradicts, a row under `ref` in a `{Type, ref}` list that gives rows of its own or disagrees
  with the row holding the list, or a field a given member is computed from that the row doesn't
  give, the keys leading to related rows included. A fn an `old_clients_get:` runs that raises lets
  the exception through, and one giving a value of another type than the member had raises.
  """
  @spec old_row(t, module, %{(atom | {module, atom}) => any}, %{atom => any}) ::
          {:ok, map} | :withheld
  def old_row(lens, entity_type, row, model) when is_map(row) and not is_struct(row),
    do: old_row(lens, entity_type, row, model, %{})

  def old_row(_lens, entity_type, row, _model) do
    raise Hologram.MisuseError,
          "expected a #{inspect(entity_type)} row as a map, got: #{inspect(row)}"
  end

  # The implied fields are the ones the row holding a nested row gives for it: its id, by the
  # reference beside it, or, in a {Type, ref} list, the holder as the row under the to-one and its
  # id as the reference. They're read as the row's own, and not given back.
  defp old_row(lens, entity_type, row, model, implied) do
    Enum.each(implied, fn {field, value} ->
      case Map.fetch(row, field) do
        {:ok, given} -> check_implied!({model, entity_type}, field, given, value)
        :error -> :ok
      end
    end)

    case model.entity_types do
      %{^entity_type => definitions} ->
        old_known_row(lens, entity_type, {row, implied}, model, definitions)

      _missing ->
        if entity_type in lens.deleted_types do
          :withheld
        else
          raise Hologram.MisuseError,
                "there is no entity type #{inspect(entity_type)} right after the migration"
        end
    end
  end

  @doc """
  Returns what the tab calls the given entity type, or the new-since marker.
  """
  @spec old_type(t, module) :: old(module)
  def old_type(lens, entity_type), do: type_entry(lens, entity_type).old

  @doc """
  Returns whether the values of the given enum attribute of the given entity type have been put in
  another order since, so the tab orders rows by it otherwise. A value added among the others moves
  none of those the tab has, so it doesn't count. An order a later file takes back does.
  """
  @spec reordered?(t, module, atom) :: boolean
  def reordered?(lens, entity_type, attribute) do
    lens.reordered
    |> Map.get(entity_type, %{})
    |> Map.has_key?(attribute)
  end

  @doc """
  Returns the enum attributes whose values stand in another order for the tab than in the current
  model, each with its entity type. Unlike with `reordered?/3`, an order a later file takes back doesn't
  count. Neither does the place of a value deleted since, which no row has.
  """
  @spec reordered_enums(t) :: list({module, atom})
  def reordered_enums(lens) do
    for {entity_type, attributes} <- lens.reordered,
        {attribute, old_values} <- attributes,
        declared_order = declared_order(lens, entity_type, attribute),
        Enum.filter(old_values, &(&1 in declared_order)) != declared_order,
        do: {entity_type, attribute}
  end

  @doc """
  Returns the attributes, reference fields and to-manys new since that the tab has other values for,
  each with its entity type: the field of a member given to the tab as it was before a change, and any
  other a given member is computed from, of the row itself or of a related one. One the tab is sent
  too isn't among them, whatever is computed from it.
  """
  @spec replaced_fields(t) :: list({module, atom})
  def replaced_fields(lens) do
    own_fields =
      for {entity_type, entry} <- lens.types,
          field <- new_fields(entity_type, entry),
          field in reshaped_fields(entry) or field in given_fields(entry),
          do: {entity_type, field}

    related_fields =
      for {entity_type, paths} <- related_paths(lens),
          path <- paths,
          {type, field} <- path_fields(entity_type, path),
          new_field?(lens, type, field),
          do: {type, field}

    Enum.uniq(own_fields ++ related_fields)
  end

  @doc """
  Returns whether the tab calls several values of the given enum attribute of the given entity type by
  one name, since a value added to it goes out as an older one. The tab then takes rows for equal that
  the current model tells apart.
  """
  @spec shared_enum_names?(t, module, atom) :: boolean
  def shared_enum_names?(lens, entity_type, attribute) do
    lens
    |> type_entry(entity_type)
    |> merged_values(attribute) != []
  end

  @doc """
  Returns the stand-ins of the members given to the tab for rows of the given entity type, by the
  members' old names.
  """
  @spec given_stand_ins(t, module) :: %{atom => StandIn.t()}
  def given_stand_ins(lens, entity_type) do
    lens
    |> given(entity_type)
    |> Map.new(fn {name, given} -> {name, given.stand_in} end)
  end

  @doc """
  Returns the fields of the given entity type the tab can set whose value it isn't simply sent as
  stored, under the names its writes spell them by, each with the stand-in computing what it's given
  and the type that value has in its model. They are the members given to the tab, but for a to-many,
  which links set, and the enum attributes with a value renamed since or standing in for an older one,
  there still or deleted since. Such a value can go out under its own name and still not be the one the
  tab's model had by it. An enum no op changed isn't among them.
  """
  @spec computed_fields(t, module) :: %{String.t() => {StandIn.t(), atom}}
  def computed_fields(lens, entity_type) do
    entry = type_entry(lens, entity_type)
    server_only = Entity.server_only_attribute_names(entity_type)

    relabeled =
      for {attribute, values} <- entry.enums,
          attribute not in server_only,
          Enum.any?(values, fn {_value, old} -> old != @new end),
          old_name = old_attribute(lens, entity_type, attribute),
          old_name != @new,
          into: %{},
          do: {Atom.to_string(old_name), {stand_in(lens, entity_type, old_name), :enum}}

    for {name, %{type: type} = given} <- given(lens, entity_type),
        not is_list(type),
        into: relabeled do
      key = given_key(name, given)
      wire_type = if given.kind == :relationship, do: :id, else: type

      {Atom.to_string(key), {given.stand_in, wire_type}}
    end
  end

  @doc """
  Returns the enum attributes `shared_enum_names?/3` is true for, each with its entity type.
  """
  @spec shared_enums(t) :: list({module, atom})
  def shared_enums(lens) do
    for {entity_type, entry} <- lens.types,
        {attribute, [_value | _others]} <- entry.merged,
        do: {entity_type, attribute}
  end

  @doc """
  Returns the stand-in computing what the tab has in the given member of the given entity type from a
  current row: the one of a member given to the tab, or for any other attribute the current one it's
  sent as, with the labels of its enum values that changed. Those can be of values deleted since too.

  The member goes by its name in the tab's model, which has to have it. A relationship that isn't
  given to the tab has no stand-in.
  """
  @spec stand_in(t, module, atom) :: StandIn.t()
  def stand_in(lens, entity_type, old_name) do
    entry = type_entry(lens, entity_type)

    case entry.given do
      %{^old_name => given} ->
        given.stand_in

      _not_given ->
        name = current_name(entry.attributes, old_name)
        put_labels({:field, name}, entry, name)
    end
  end

  # Whether the tab's model allows the given value for the member given to it.
  defp allowed?(nil, given), do: not given.required?

  defp allowed?(value, %{type: :enum} = given), do: value in Keyword.fetch!(given.opts, :values)

  defp allowed?(_value, _given), do: true

  # Whether the stand-in reads a field as it is, so a clause on the field says what it gives.
  defp bare?({kind, _name}), do: kind in [:field, :reference]

  defp bare?(_stand_in), do: false

  # The marker of what is new since is no name of the tab's, though a client can send it as one.
  defp current_name(_names, @new), do: @new

  defp current_name(names, old_name) do
    {current, _old} =
      Enum.find(names, {old_name, old_name}, fn {_current, old} -> old == old_name end)

    current
  end

  defp delta(lens, %{type: label} = delta) do
    wire = wire_for(lens, label)

    cond do
      wire.label == @new ->
        []

      label == @grant_label and delta.op in [:put_entity, :patch_entity] ->
        translate_grant(lens, delta)

      Map.has_key?(delta, :data) ->
        translate_data(%{delta | type: wire.label}, wire)

      true ->
        [%{delta | type: wire.label}]
    end
  end

  defp existing_module(label) do
    String.to_existing_atom("Elixir." <> label)
  rescue
    # No atom spells the label, or it is longer than any atom.
    _error in [ArgumentError, SystemLimitError] -> nil
  end

  # The tab is sent nothing of a type new since.
  defp given(lens, entity_type) do
    case type_entry(lens, entity_type) do
      %{old: @new} -> %{}
      entry -> entry.given
    end
  end

  # The current fields the members given to the tab are computed from, each once.
  defp given_fields(entry) do
    entry.given
    |> Enum.flat_map(fn {_name, given} -> StandIn.fields(given.stand_in) end)
    |> Enum.uniq()
  end

  # The labels of the enums deleted since that a given member is or is computed from, as they were
  # when they were deleted, next to those of the current ones it reads.
  defp given_labels(entry) do
    Enum.flat_map(entry.given, fn {_name, given} -> StandIn.labels(given.stand_in) end)
  end

  # A to-one travels as its reference field, and a to-many under its own name.
  defp given_key(name, %{kind: :relationship, type: type}) when not is_list(type),
    do: reference_key(name)

  defp given_key(name, _given), do: name

  # Whether some row can give nil for a member the tab's model requires. The stand-in was last
  # rewritten for the current model, whose definitions the modules of the entity types have.
  defp gives_refused_nil?(given, entity_type) do
    given.required? and
      StandIn.nilable?(given.stand_in, read_model(given.stand_in, entity_type), entity_type)
  end

  defp grant_role(resolved, nil, role), do: Map.get(resolved.grant_global_roles, role, role)

  defp grant_role(resolved, type_label, role) do
    resolved.grant_roles
    |> Map.get(type_label, %{})
    |> Map.get(role, role)
  end

  defp label(module), do: Codec.encode_enum_value(module)

  # Last, so that what is given goes out whatever the current members are called.
  defp merge_given(data, nil), do: data

  defp merge_given(data, given) do
    Map.merge(data, given, fn
      :"$revisions", revisions, given_revisions -> Map.merge(revisions, given_revisions)
      _key, _value, given_value -> given_value
    end)
  end

  # An inverse is new to the tab when its relationship is, and when the tab has its name for another
  # member.
  defp new_inverse?(lens, entity_type, name, inverse) do
    old_relationship(lens, inverse.target, inverse.forward) == @new or
      old_name?(lens, entity_type, name)
  end

  defp old_label(@new), do: @new

  defp old_label(name), do: label(name)

  defp old_value(wire, key, value) do
    case wire.enums do
      %{^key => values} when is_binary(value) -> Map.get(values, value, value)
      _not_an_enum -> value
    end
  end

  # Every field is translated, and what each given member reads is checked, so a row of the wrong
  # shape raises whether it's withheld or not. The given members are computed as `given_values/2`
  # computes them, only for a row the tab has every value of. A member the tab's model requires that
  # the row doesn't give keeps it from the tab no more than an enum value it doesn't give.
  defp old_known_row(lens, entity_type, {row, implied}, model, definitions) do
    server_only = server_only_names(definitions.attributes)

    # The row nested rows take what they imply from, with what was implied for this one and what
    # the rows of its {Type, ref} lists give of it, which the labels it holds are checked in.
    given_row = full_row(row, implied)

    fields =
      Enum.flat_map(row, fn {field, value} ->
        old_row_field(
          lens,
          {entity_type, definitions, server_only, given_row},
          model,
          field,
          value
        )
      end)

    given = given(lens, entity_type)
    read_row = with_references(row, {entity_type, read_tree(given)}, model, implied)

    Enum.each(given, fn {name, given} ->
      check_reads!(given.stand_in, read_row, {entity_type, name})
    end)

    with true <- old_type(lens, entity_type) != @new,
         true <- known_labels?(lens, entity_type, given_row, fn -> definitions.attributes end),
         true <-
           Enum.all?(
             type_entry(lens, entity_type).required,
             &(Map.fetch(read_row, &1) != {:ok, nil})
           ),
         {:ok, given_fields} <- old_given_fields(given, read_row) do
      {:ok, Map.new(fields ++ given_fields)}
    else
      _withheld -> :withheld
    end
  end

  # What the tab gets for the members given to it, as `given_values/2` gives it but under the keys
  # `put_given/4` sends it by, values native. A fn that fails or gives a value of another type raises
  # rather than keeping the row from the tab, so every member is computed before one with no value
  # withholds the row, whatever their order.
  defp old_given_fields(given, row) do
    fields =
      Enum.map(given, fn {name, given} ->
        with {:ok, value} <- StandIn.value!(given.stand_in, row),
             true <- allowed?(value, given) do
          {given_key(name, given), value}
        else
          _no_value -> :none
        end
      end)

    if :none in fields, do: :none, else: {:ok, fields}
  end

  # The fields the given stand-in reads have to be in the row, and so do those it reads of related
  # rows and the keys leading to them. The reference of a to-one it only goes through needn't be:
  # the to-one's row is. One it reads as a value is, whether or not it goes through the to-one too,
  # as an operand the stand-in doesn't reach for this row may read it for another.
  defp check_reads!(stand_in, row, member) do
    paths = StandIn.paths(stand_in)
    read_paths = StandIn.read_paths(stand_in)
    chains = Enum.map(paths, &elem(&1, 0))

    check_fields!(
      row,
      StandIn.fields(stand_in),
      StandIn.read_fields(stand_in),
      {[], chains},
      member
    )

    for {chain, _type, names} <- paths,
        related_row <- related_rows!(row, chain, member) do
      check_fields!(related_row, names, Map.get(read_paths, chain, []), {chain, chains}, member)
    end

    :ok
  end

  defp check_fields!(row, names, read, {chain, chains}, member) do
    gone_through =
      for [_key | _rest] = further <- chains,
          Enum.drop(further, -1) == chain,
          key = List.last(further),
          is_atom(key),
          do: reference_key(key)

    Enum.each(names, fn name ->
      unless Map.has_key?(row, name) or (name in gone_through and name not in read),
        do: refuse_missing!(chain, name, member)
    end)
  end

  defp related_rows!(row, chain, member) do
    chain
    |> Enum.with_index()
    |> Enum.reduce([row], fn {key, depth}, rows ->
      Enum.flat_map(rows, &related_rows_at!(&1, key, Enum.take(chain, depth), member))
    end)
  end

  defp related_rows_at!(row, key, walked, member) do
    case Map.fetch(row, key) do
      {:ok, nil} -> []
      {:ok, related_rows} when is_list(related_rows) -> related_rows
      {:ok, related_row} -> [related_row]
      :error -> refuse_missing!(walked, key, member)
    end
  end

  defp refuse_missing!(walked, key, {entity_type, name}) do
    given = if walked == [], do: key, else: List.insert_at(walked, -1, key)

    raise Hologram.MisuseError,
          "a #{inspect(entity_type)} row gives no #{inspect(given)}, which what old tabs get for " <>
            "#{inspect(name)} is computed from - give it in the row"
  end

  # The chains of keys the given members' stand-ins read related rows by, as a tree of the keys
  # each step takes.
  defp read_tree(given) do
    for {_name, given} <- given,
        {chain, _type, _names} <- StandIn.paths(given.stand_in),
        reduce: %{} do
      tree -> put_chain(tree, chain)
    end
  end

  defp put_chain(tree, []), do: tree

  defp put_chain(tree, [key | rest]),
    do: Map.update(tree, key, put_chain(%{}, rest), &put_chain(&1, rest))

  # The given row with the fields the row holding it implies, and the reference of each to-one whose
  # row it gives, nil for a nil row, as a stand-in reads it. The related rows the tree of keys reads
  # get the same, the rest stay as given, so a row read back from a row it's nested in finds the
  # list it's in, and no related row is gone through more than a chain reads it. A related row of a
  # type the model doesn't have is kept from the tab, and stays as it is.
  defp with_references(row, {entity_type, tree}, model, implied) do
    row = full_row(row, implied)

    case model.entity_types do
      %{^entity_type => definitions} ->
        Enum.reduce(row, row, fn field, read_row ->
          put_references(field, {read_row, row}, {definitions, tree}, model)
        end)

      _missing ->
        row
    end
  end

  defp put_references({{type, _ref} = key, rows}, {read_row, row}, {_definitions, tree}, model)
       when is_list(rows) do
    case tree do
      %{^key => subtree} ->
        implied = list_implied(row, key)

        Map.put(
          read_row,
          key,
          Enum.map(rows, &with_references(&1, {type, subtree}, model, implied))
        )

      _not_read ->
        read_row
    end
  end

  defp put_references({key, value}, {row, given_row}, {definitions, tree}, model)
       when is_atom(key) do
    case List.keyfind(definitions.relationships, key, 0) do
      {^key, [target], _opts} ->
        case tree do
          %{^key => subtree} when is_list(value) ->
            Map.put(
              row,
              key,
              Enum.map(value, &with_references(&1, {target, subtree}, model, %{}))
            )

          _not_read ->
            row
        end

      {^key, target, _opts} ->
        put_to_one({key, value}, {row, given_row}, {target, tree}, model)

      nil ->
        row
    end
  end

  defp put_references(_field, {row, _given_row}, _definitions, _model), do: row

  defp put_to_one({key, value}, {row, given_row}, {target, tree}, model) do
    implied = implied(given_row, reference_key(key), :id)

    related_row =
      case tree do
        %{^key => subtree} when value != nil ->
          with_references(value, {target, subtree}, model, implied)

        _not_read ->
          value
      end

    row
    |> Map.put(key, related_row)
    |> put_reference(reference_key(key), related_id(value, implied))
  end

  # The id of the given to-one row, read without going through its lists when it or the row holding
  # it gives it, as a list row's to-one is the whole row holding the list.
  defp related_id(nil, _implied), do: {:ok, nil}

  defp related_id(value, implied) do
    case Map.merge(implied, value) do
      %{id: id} ->
        {:ok, id}

      _no_id ->
        value
        |> full_row(implied)
        |> Map.fetch(:id)
    end
  end

  defp put_reference(row, key, {:ok, id}), do: Map.put_new(row, key, id)

  defp put_reference(row, _key, :error), do: row

  defp old_row_field(
         lens,
         {entity_type, _definitions, _server_only, row},
         model,
         {type, ref},
         rows
       )
       when is_atom(type) and is_atom(ref) do
    with %{relationships: relationships} <- model.entity_types[type],
         {^ref, ^entity_type, _opts} <- List.keyfind(relationships, ref, 0) do
      refuse_unnamed_holder!(row, entity_type, {type, ref}, rows)
      implied = list_implied(row, {type, ref})
      old_rows = old_rows(lens, type, {rows, implied}, model, {entity_type, {type, ref}})

      case {old_type(lens, type), old_relationship(lens, type, ref)} do
        {@new, _old_ref} -> []
        {_old_type, @new} -> []
        {old_type, old_ref} -> [{{old_type, old_ref}, old_rows}]
      end
    else
      _no_link -> refuse_row_field!(entity_type, {type, ref})
    end
  end

  defp old_row_field(lens, {entity_type, definitions, server_only, row}, model, field, value)
       when is_atom(field) do
    cond do
      field in @system_fields ->
        [{field, value}]

      List.keymember?(definitions.attributes, field, 0) ->
        old_attribute_field(lens, entity_type, server_only, field, value)

      true ->
        old_relationship_field(lens, {entity_type, definitions, row}, model, field, value)
    end
  end

  defp old_row_field(
         _lens,
         {entity_type, _definitions, _server_only, _row},
         _model,
         field,
         _value
       ) do
    refuse_row_field!(entity_type, field)
  end

  # An enum value new since keeps the row from the tab (see `known_labels?/4`), so what it's mapped
  # to here is never sent.
  defp old_attribute_field(lens, entity_type, server_only, field, value) do
    old_name = old_attribute(lens, entity_type, field)

    if old_name == @new or field in server_only do
      []
    else
      values = Map.get(type_entry(lens, entity_type).enums, field, %{})
      old_value = if is_atom(value), do: Map.get(values, value, value), else: value

      [{old_name, old_value}]
    end
  end

  defp old_relationship_field(lens, {entity_type, definitions, row}, model, field, value) do
    case List.keyfind(definitions.relationships, field, 0) do
      {name, [target], _opts} ->
        old_rows = old_rows(lens, target, {value, %{}}, model, {entity_type, name})

        case old_relationship(lens, entity_type, name) do
          @new -> []
          old_name -> [{old_name, old_rows}]
        end

      {name, target, _opts} ->
        check_reference!(entity_type, row, name, value)

        implied =
          row
          |> Map.get(name)
          |> row_values()
          |> Map.merge(implied(row, reference_key(name), :id))

        old_to_one_field(lens, {entity_type, name, target}, model, {value, implied})

      nil ->
        old_reference_field(lens, {entity_type, definitions}, field, value)
    end
  end

  defp old_to_one_field(lens, {entity_type, name, target}, model, value_implied) do
    old_one = old_one(lens, target, value_implied, model, {entity_type, name})

    case {old_relationship(lens, entity_type, name), old_one} do
      {@new, _old_one} -> []
      {old_name, {:ok, old_row}} -> [{old_name, old_row}]
      {_old_name, {:withheld, nil}} -> []
      {old_name, {:withheld, id}} -> [{reference_key(old_name), id}]
    end
  end

  defp old_reference_field(lens, {entity_type, definitions}, field, value) do
    reference =
      Enum.find(definitions.relationships, fn {name, type, _opts} ->
        not is_list(type) and reference_key(name) == field
      end)

    case reference do
      nil ->
        refuse_row_field!(entity_type, field)

      {name, _target, _opts} ->
        case old_relationship(lens, entity_type, name) do
          @new -> []
          old_name -> [{reference_key(old_name), value}]
        end
    end
  end

  # A nested to-one row the tab isn't told about leaves the id it gives, or a copy of it a row of
  # its lists gives, nil when none gives one.
  defp old_one(_lens, _target, {nil, _implied}, _model, _place), do: {:ok, nil}

  defp old_one(lens, target, {row, implied}, model, _place)
       when is_map(row) and not is_struct(row) do
    case old_row(lens, target, row, model, implied) do
      {:ok, old_row} ->
        {:ok, old_row}

      :withheld ->
        case related_id(row, implied) do
          {:ok, id} -> {:withheld, id}
          :error -> {:withheld, nil}
        end
    end
  end

  defp old_one(_lens, _target, {value, _implied}, _model, {entity_type, name}) do
    raise Hologram.MisuseError,
          "#{inspect(name)} of a #{inspect(entity_type)} row is a to-one, given as a row or nil, " <>
            "got: #{inspect(value)}"
  end

  defp old_rows(lens, target, {rows, implied}, model, {entity_type, field}) when is_list(rows) do
    Enum.flat_map(rows, fn
      row when is_map(row) and not is_struct(row) ->
        case old_row(lens, target, row, model, implied) do
          {:ok, old_row} -> [old_row]
          :withheld -> []
        end

      row ->
        raise Hologram.MisuseError,
              "#{inspect(field)} of a #{inspect(entity_type)} row holds rows as maps, got: " <>
                inspect(row)
    end)
  end

  defp old_rows(_lens, _target, {value, _implied}, _model, {entity_type, field}) do
    raise Hologram.MisuseError,
          "#{inspect(field)} of a #{inspect(entity_type)} row is a list of rows, got: " <>
            inspect(value)
  end

  # A row in a {Type, ref} list that gives the row under `ref` gives the row holding the list again,
  # so it gives no rows of its own and agrees with it.
  defp check_implied!({_model, entity_type}, ref, nil, holder) when is_map(holder) do
    raise Hologram.MisuseError,
          "#{inspect(ref)} of a #{inspect(entity_type)} row is nil, but the row is in a list " <>
            "of the row it points at by #{inspect(ref)}"
  end

  defp check_implied!({model, entity_type}, ref, given, holder)
       when is_map(holder) and is_map(given) and not is_struct(given) do
    holder_relationships = holder_relationships(model, entity_type, ref)

    Enum.each(given, fn {field, value} ->
      if not is_atom(field) or List.keymember?(holder_relationships, field, 0) do
        raise Hologram.MisuseError,
              "the row under #{inspect(ref)} of a #{inspect(entity_type)} row gives " <>
                "#{inspect(field)}, but it is the row holding the list, so its nested rows " <>
                "are given there"
      end

      check_holder_field!(entity_type, ref, {field, value}, holder)
    end)
  end

  defp check_implied!(_type, _ref, _given, holder) when is_map(holder), do: :ok

  defp check_implied!({_model, entity_type}, field, given, value) when given != value do
    raise Hologram.MisuseError,
          "#{inspect(field)} of a #{inspect(entity_type)} row is #{inspect(given)}, " <>
            "but the row it is nested in says #{inspect(value)}"
  end

  defp check_implied!(_type, _field, _given, _value), do: :ok

  defp check_holder_field!(entity_type, ref, {field, value}, holder) do
    case Map.fetch(holder, field) do
      {:ok, holding} when holding != value ->
        raise Hologram.MisuseError,
              "#{inspect(field)} of the row under #{inspect(ref)} of a " <>
                "#{inspect(entity_type)} row is #{inspect(value)}, but the row holding the " <>
                "list, which it is, says #{inspect(holding)}"

      _same_or_missing ->
        :ok
    end
  end

  # The relationships of the type the given to-one points at, none for a type the model doesn't
  # have, which the row's own check refuses.
  defp holder_relationships(model, entity_type, ref) do
    with %{relationships: relationships} <- model.entity_types[entity_type],
         {^ref, target, _opts} when is_atom(target) <- List.keyfind(relationships, ref, 0),
         %{relationships: target_relationships} <- model.entity_types[target] do
      target_relationships
    else
      _not_known -> []
    end
  end

  # The given row with the fields implied for it, and with the values the rows in its
  # `{Type, ref}` lists give under `ref`, as those rows give the row holding the list again. Two
  # of them disagreeing raises.
  defp full_row(row, implied) do
    row =
      Map.merge(implied, row, fn
        _ref, holder, given when is_map(holder) and is_map(given) and not is_struct(given) ->
          Map.merge(holder, given)

        _field, _implied, given ->
          given
      end)

    Enum.reduce(row, row, fn
      {{type, ref}, rows}, full when is_atom(type) and is_atom(ref) and is_list(rows) ->
        Enum.reduce(rows, full, &merge_holder_values(&1, &2, {type, ref}))

      _field, full ->
        full
    end)
  end

  defp merge_holder_values(%{} = list_row, full, {type, ref}) when not is_struct(list_row) do
    case Map.fetch(list_row, ref) do
      {:ok, given} when is_map(given) and not is_struct(given) ->
        given
        |> Enum.filter(fn {field, value} -> is_atom(field) and holder_value?(value) end)
        |> Enum.reduce(full, fn {field, value}, full ->
          check_holder_field!(type, ref, {field, value}, full)
          Map.put(full, field, value)
        end)

      _no_row ->
        full
    end
  end

  defp merge_holder_values(_list_row, full, _key), do: full

  # The values of the given row under a to-one, with the ones the row holding a {Type, ref} list
  # gives when it's that row, so the nested row reads them as its own. Its {Type, ref} lists come
  # along to be read, as the row holding the list a row is in holds the list whatever copy of it the
  # row gives.
  defp row_values(row) when is_map(row) and not is_struct(row) do
    row
    |> Enum.filter(fn
      {{type, ref}, rows} -> is_atom(type) and is_atom(ref) and is_list(rows)
      {field, value} -> is_atom(field) and holder_value?(value)
    end)
    |> Map.new()
  end

  defp row_values(_row), do: %{}

  defp holder_value?(value) when is_list(value), do: false

  defp holder_value?(value) when is_map(value), do: is_struct(value)

  defp holder_value?(_value), do: true

  # A row in a {Type, ref} list reads the row holding the list as the row under the to-one, the
  # list it's in with it, and its id as the to-one's reference.
  defp list_implied(row, {_type, ref}) do
    row
    |> implied(:id, reference_key(ref))
    |> Map.put(ref, row)
  end

  # A row of a {Type, ref} list that gives its reference needs the row holding the list to give its
  # id, itself or through a copy of it a row of its lists gives, as that's the id it points at.
  defp refuse_unnamed_holder!(%{id: id}, _entity_type, _field, _rows) when id != nil, do: :ok

  defp refuse_unnamed_holder!(_row, entity_type, {type, ref} = field, rows) when is_list(rows) do
    reference_key = reference_key(ref)

    Enum.each(rows, fn
      %{^reference_key => reference} when is_nil(reference) ->
        raise Hologram.MisuseError,
              "a #{inspect(type)} row under #{inspect(field)} gives #{inspect(reference_key)} " <>
                "nil, but it points at the #{inspect(entity_type)} row holding it"

      %{^reference_key => reference} ->
        raise Hologram.MisuseError,
              "a #{inspect(type)} row under #{inspect(field)} gives #{inspect(reference_key)} " <>
                "#{inspect(reference)}, but the #{inspect(entity_type)} row holding it gives no " <>
                ":id - give it :id #{inspect(reference)}"

      _unnamed ->
        :ok
    end)
  end

  defp refuse_unnamed_holder!(_row, _entity_type, _field, _rows), do: :ok

  # A to-one given both as its reference and as its row is nil in both or in neither.
  defp check_reference!(entity_type, row, name, value) do
    reference_key = reference_key(name)

    case Map.fetch(row, reference_key) do
      {:ok, reference} when is_nil(reference) != is_nil(value) ->
        raise Hologram.MisuseError,
              "#{inspect(reference_key)} of a #{inspect(entity_type)} row is " <>
                "#{inspect(reference)}, but the row under #{inspect(name)} is #{inspect(value)}"

      _agreeing_or_missing ->
        :ok
    end
  end

  # The field a nested row reads as its own, by the field of the row holding it, when that one
  # gives it.
  defp implied(row, from, to) do
    case row do
      %{^from => value} when value != nil -> %{to => value}
      _not_given -> %{}
    end
  end

  defp refuse_row_field!(entity_type, field) do
    raise Hologram.MisuseError,
          "#{inspect(entity_type)} has no field #{inspect(field)} right after the migration - " <>
            "a row is given in the shape the model has there"
  end

  defp put_given_value({name, given}, {:ok, values}, row) do
    with {:ok, value} <- StandIn.value(given.stand_in, row),
         true <- allowed?(value, given) do
      {:cont, {:ok, Map.put(values, name, value)}}
    else
      _no_value -> {:halt, :none}
    end
  end

  defp translate_data(%{op: op, data: data} = delta, wire)
       when op in [:put_relationship, :unsync_relationship] do
    case Map.get(wire.edges, data.relationship, data.relationship) do
      @new -> []
      old -> [%{delta | data: %{data | relationship: old}}]
    end
  end

  defp translate_data(%{op: op} = delta, _wire)
       when op in [:keep_hashed, :unsync_hashed] do
    [delta]
  end

  defp translate_data(%{op: op, data: data} = delta, wire) do
    {given, current_data} = Map.pop(data, @given)

    case translate_fields(current_data, wire) do
      :unservable ->
        []

      translated ->
        old_data = merge_given(translated, given)

        if op == :patch_entity and says_nothing?(old_data),
          do: [],
          else: [%{delta | data: old_data}]
    end
  end

  defp translate_fields(data, wire) do
    Enum.reduce_while(data, %{}, fn {key, value}, acc ->
      case translate_field(wire, key, value) do
        @new -> {:halt, :unservable}
        :dropped -> {:cont, acc}
        {old_key, old_value} -> {:cont, Map.put(acc, old_key, old_value)}
      end
    end)
  end

  # A grant's values name what the model declares: its entity type and its role, which is the
  # entity type's own or, on a grant naming none, a global role. Its own attributes are the
  # framework's and never change.
  defp translate_grant(lens, %{data: data} = delta) do
    resolved = lens.resolved
    type_label = Map.get(data, :entity_type)
    old_type = if type_label, do: Map.get(resolved.grant_types, type_label, type_label)
    old_role = if Map.has_key?(data, :role), do: grant_role(resolved, type_label, data.role)

    if old_type == @new or old_role == @new do
      []
    else
      old_data =
        data
        |> replace_present(:entity_type, old_type)
        |> replace_present(:role, old_role)

      [%{delta | data: old_data}]
    end
  end

  defp replace_present(data, key, value) do
    if Map.has_key?(data, key), do: Map.put(data, key, value), else: data
  end

  defp translate_field(wire, :"$revisions", revisions) do
    old_revisions =
      for {key, revision} <- revisions,
          old_key = Map.get(wire.keys, key, key),
          old_key != @new,
          into: %{},
          do: {old_key, revision}

    {:"$revisions", old_revisions}
  end

  defp translate_field(_wire, :"$verdicts", verdicts), do: {:"$verdicts", verdicts}

  defp translate_field(wire, key, value) do
    case {Map.get(wire.keys, key, key), old_value(wire, key, value)} do
      {@new, _value} -> :dropped
      {_old_key, @new} -> @new
      {old_key, old_value} -> {old_key, old_value}
    end
  end

  defp says_nothing?(data) do
    Enum.all?(data, fn
      {:"$revisions", revisions} -> revisions == %{}
      _value -> false
    end)
  end

  defp untouched?(lens, entity_type, entry) do
    not Map.has_key?(lens.types, entity_type) and entry.keys == %{} and entry.edges == %{}
  end

  # A given to-many is sent as the ids it holds, as any other is.
  defp wire_value(value, %{kind: :attribute, type: type}), do: Codec.encode_wire(value, type)

  defp wire_value(value, %{type: [_target]}), do: value

  defp wire_value(value, _to_one), do: Codec.encode_wire(value, :id)

  defp wire_for(lens, label) do
    case Map.fetch(lens.resolved.by_label, label) do
      {:ok, entity_type} -> Map.fetch!(lens.resolved.wire, entity_type)
      :error -> %{@untouched_wire | label: label}
    end
  end

  defp wire_entry(lens, entity_type) do
    entry = type_entry(lens, entity_type)

    attribute_keys = Map.new(entry.attributes)

    {relationship_keys, edges} =
      Enum.reduce(entity_type.__relationships__(), {%{}, %{}}, fn {name, type, _opts},
                                                                  {keys, edges} ->
        case {old_relationship(lens, entity_type, name), is_list(type)} do
          {^name, _to_many?} ->
            {keys, edges}

          {@new, false} ->
            {Map.put(keys, reference_key(name), @new), edges}

          {old, false} ->
            {Map.put(keys, reference_key(name), reference_key(old)), edges}

          {old, true} ->
            {Map.put(keys, name, old), Map.put(edges, edge_name(name), edge_name(old))}
        end
      end)

    new_inverses =
      for {name, _type, _opts} <- entity_type.__inverse_relationships__(),
          inverse = Entity.inverse_relationship(entity_type, name),
          not inverse.reference?,
          new_inverse?(lens, entity_type, name, inverse),
          do: name

    enums =
      Map.new(entry.enums, fn {attribute, values} ->
        {attribute, Map.new(values, fn {value, old} -> {label(value), old_label(old)} end)}
      end)

    %{
      edges: Map.merge(edges, Map.new(new_inverses, &{edge_name(&1), @new})),
      enums: enums,
      keys:
        attribute_keys
        |> Map.merge(relationship_keys)
        |> Map.merge(Map.new(new_inverses, &{&1, @new})),
      label: old_label(entry.old)
    }
  end

  # An edge names its relationship as a string (see `Hologram.Sync.Pot`).
  defp edge_name(@new), do: @new

  defp edge_name(name), do: Atom.to_string(name)

  # The names come from the release's own migrations, so the atoms this makes are bounded by the
  # history. A tab's old reference field may name no field any current struct has.
  # sobelow_skip ["DOS.BinToAtom"]
  # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
  defp reference_key(name), do: :"#{name}_id"

  # Each point's lens, or that it can't be served, under a key of its own: one per version, kept
  # for the same current model until a compile or start of the app drops it (see `reset_cache/0`).
  defp cached_lens(current_digest, version, history, entity_types) do
    History.cached({__MODULE__, :lens, current_digest, version}, current_digest, fn ->
      case lens_at(version, history, entity_types) do
        {:ok, lens} -> {:keep, {:ok, %{lens | data_model_digest: current_digest}}}
        :error -> {:keep, :error}
      end
    end)
  end

  defp lens_at(version, history, entity_types) do
    with {:ok, old_model, later} <- History.model_at(version, history),
         {:ok, lens} <- build(old_model, Enum.flat_map(later, & &1.ops)) do
      {:ok, resolve(lens, entity_types)}
    else
      _unservable -> :error
    end
  end

  # The lens of the latest of the points a digest stands for, when every one of them gives the same
  # translation (see `for_digest/3`).
  # Built latest first, stopping at the first point that disagrees, or can't be served from.
  defp agreed([latest], lens_at), do: lens_at.(latest)

  defp agreed([latest | earlier], lens_at) do
    with {:ok, lens} <- lens_at.(latest) do
      translation = translation(lens)

      if Enum.all?(earlier, &agrees?(lens_at.(&1), translation)),
        do: {:ok, lens},
        else: :error
    end
  end

  defp agrees?({:ok, lens}, translation), do: translation(lens) == translation

  defp agrees?(:error, _translation), do: false

  # What a lens does to the names it maps, without the names it leaves as they are: a walk through
  # a rename and back records the name as its own old one, which a walk that never touched it
  # leaves out, and both translate it alike.
  defp translation(lens) do
    types =
      for {entity_type, entry} <- lens.types,
          entry = changed_entry(entity_type, entry),
          into: %{},
          do: {entity_type, entry}

    {types, changed(lens.global_roles), lens.deleted_types}
  end

  defp changed_entry(entity_type, entry) do
    enums =
      for {attribute, values} <- entry.enums,
          changed = changed(values),
          changed != %{},
          into: %{},
          do: {attribute, changed}

    changed = %{
      attributes: changed(entry.attributes),
      enums: enums,
      given: entry.given,
      merged: Map.reject(entry.merged, fn {_attribute, values} -> values == [] end),
      old: entry.old,
      relationships: changed(entry.relationships),
      required: entry.required,
      reshaped: Enum.sort(entry.reshaped),
      roles: changed(entry.roles)
    }

    if changed == %{@untouched_entry | old: entity_type}, do: nil, else: changed
  end

  defp changed(names), do: Map.reject(names, fn {name, old} -> name == old end)

  # The walk keeps the user entity type under its name at each step, beside the lens: a file
  # renaming it can also set it again under its new name, which moves nothing (see
  # `Hologram.Migration.Diff`).
  defp step(
         %{op: :rename_entity_type, from: from, to: to} = op,
         lens,
         user_entity_type,
         old_model,
         _models
       ) do
    {apply_op(op, lens, old_model), if(user_entity_type == from, do: to, else: user_entity_type)}
  end

  defp step(
         %{op: :set_user_entity_type, entity_type: user_entity_type},
         lens,
         user_entity_type,
         _old_model,
         _models
       ) do
    {lens, user_entity_type}
  end

  # Deleting the user entity type leaves the app with none.
  defp step(
         %{op: :delete_entity_type, entity_type: user_entity_type},
         _lens,
         user_entity_type,
         _old_model,
         _models
       ) do
    {:unservable, nil}
  end

  defp step(%{op: kind} = op, lens, user_entity_type, old_model, models)
       when kind in @member_deletes do
    {delete_member(lens, op, old_model, models), user_entity_type}
  end

  defp step(%{op: kind} = op, lens, user_entity_type, old_model, models)
       when kind in @member_updates do
    {update_member(lens, op, old_model, models), user_entity_type}
  end

  defp step(op, lens, user_entity_type, old_model, _models) do
    {apply_op(op, lens, old_model), user_entity_type}
  end

  defp apply_op(%{op: :create_entity_type, entity_type: entity_type}, lens, _old_model) do
    put_type(lens, entity_type, %{new_entry(entity_type) | old: @new})
  end

  # The tab never had a type added since. One it has goes by the op's option, whose only value is none
  # of the type's rows.
  defp apply_op(%{op: :delete_entity_type, entity_type: entity_type} = op, lens, _old_model) do
    case {old_type(lens, entity_type), Value.fetch_old_clients_get(op)} do
      {@new, _option} ->
        drop_type(lens, entity_type)

      {old_type, {:ok, []}} ->
        dropped = drop_type(lens, entity_type)
        %{dropped | deleted_types: Enum.sort([old_type | lens.deleted_types])}

      {_old_type, :error} ->
        :unservable
    end
  end

  defp apply_op(%{op: :rename_entity_type, from: from, to: to}, lens, _old_model) do
    entry = type_entry(lens, from)
    types = Map.delete(lens.types, from)

    %{lens | reordered: rename_key(lens.reordered, from, to), types: Map.put(types, to, entry)}
  end

  defp apply_op(%{op: :add_attribute, entity_type: entity_type, name: name}, lens, _old_model) do
    put_member(lens, entity_type, :attributes, name, @new)
  end

  defp apply_op(
         %{op: :rename_attribute, entity_type: entity_type, from: from, to: to},
         lens,
         _old_model
       ) do
    lens
    |> rename_reordered(entity_type, from, to)
    |> update_type(entity_type, fn entry ->
      %{
        rename_in(entry, :attributes, from, to)
        | enums: rename_key(entry.enums, from, to),
          merged: rename_key(entry.merged, from, to),
          reshaped: rename_reshaped(entry, {:field, from}, {:field, to})
      }
    end)
  end

  # With a create backfill too: the attributes whose values it moved still hold them, or are deleted
  # with what old clients get in their place.
  defp apply_op(%{op: :add_relationship, entity_type: entity_type, name: name}, lens, _old_model) do
    put_member(lens, entity_type, :relationships, name, @new)
  end

  defp apply_op(
         %{op: :rename_relationship, entity_type: entity_type, from: from, to: to},
         lens,
         _old_model
       ) do
    update_type(lens, entity_type, fn entry ->
      reshaped =
        rename_reshaped(entry, member_leaf(:relationships, from), member_leaf(:relationships, to))

      %{rename_in(entry, :relationships, from, to) | reshaped: reshaped}
    end)
  end

  # The older value can be one added since itself, and then the new one goes the same way.
  defp apply_op(%{op: :add_enum_value} = op, lens, _old_model) do
    old =
      case Value.fetch_old_clients_get(op) do
        {:ok, older} -> enum_value_name(lens, op, older)
        :error -> @new
      end

    added = update_enum(lens, op.entity_type, op.attribute, &Map.put(&1, op.value, old))

    if old == @new, do: added, else: update_merged(added, op, &List.insert_at(&1, -1, op.value))
  end

  # A value the tab has keeps its name, since rows no longer hold it. One added since is dropped, or
  # the tab's reads would name a value the enum doesn't have (see `new_enum_values/2`).
  defp apply_op(%{op: :delete_enum_value} = op, lens, old_model) do
    entry = type_entry(lens, op.entity_type)
    merged = merged_values(entry, op.attribute)
    old = enum_value_name(lens, op, op.value)
    heirs = Enum.filter(merged, &(entry.enums[op.attribute][&1] == old))

    cond do
      old == @new or op.value in merged ->
        lens
        |> update_enum(op.entity_type, op.attribute, &Map.delete(&1, op.value))
        |> update_merged(op, &List.delete(&1, op.value))

      heirs != [] ->
        inherit_enum_value(lens, op, hd(heirs), old_model)

      true ->
        lens
    end
  end

  defp apply_op(%{op: :rename_enum_value} = op, lens, _old_model) do
    old = enum_value_name(lens, op, op.from)

    lens
    |> update_enum(op.entity_type, op.attribute, fn values ->
      values
      |> Map.delete(op.from)
      |> Map.put(op.to, old)
    end)
    |> update_merged(op, fn merged ->
      Enum.map(merged, &if(&1 == op.from, do: op.to, else: &1))
    end)
  end

  defp apply_op(%{op: :add_role, entity_type: entity_type, name: name}, lens, _old_model) do
    put_member(lens, entity_type, :roles, name, @new)
  end

  defp apply_op(%{op: :create_role, role: role}, lens, _old_model) do
    %{lens | global_roles: Map.put(lens.global_roles, role, @new)}
  end

  # The tab never had a role added since, nor the grants of it the op deletes.
  defp apply_op(%{op: :delete_role, entity_type: entity_type, name: name}, lens, _old_model) do
    if old_role(lens, entity_type, name) == @new do
      update_type(lens, entity_type, &drop_in(&1, :roles, name))
    else
      :unservable
    end
  end

  defp apply_op(%{op: :delete_role, role: role}, lens, _old_model) do
    if old_global_role(lens, role) == @new do
      %{lens | global_roles: Map.delete(lens.global_roles, role)}
    else
      :unservable
    end
  end

  defp apply_op(
         %{op: :rename_role, entity_type: entity_type, from: from, to: to},
         lens,
         _old_model
       ) do
    update_type(lens, entity_type, &rename_in(&1, :roles, from, to))
  end

  defp apply_op(%{op: :rename_role, from: from, to: to}, lens, _old_model) do
    {old, global_roles} = Map.pop(lens.global_roles, from, from)

    %{lens | global_roles: Map.put(global_roles, to, old)}
  end

  defp apply_op(%{op: :reorder_enum_values} = op, lens, old_model) do
    put_reordered(lens, op, old_model)
  end

  defp apply_op(%{op: op}, lens, _old_model) when op in [:add_unique, :delete_unique], do: lens

  defp apply_op(%{op: :update_role, changes: changes}, lens, _old_model) do
    if Enum.all?(changes, fn {key, _value} -> key in @role_keys_kept end) do
      lens
    else
      :unservable
    end
  end

  # A user entity type that changes, arrives or leaves, the grants deleted with it, a draft op, and
  # any op this doesn't know.
  defp apply_op(_op, _lens, _old_model), do: :unservable

  # The tab's names of the current values of an enum attribute, in the order the current model declares
  # them. A value that goes out as an older one has no name of its own, and one new since has none.
  # A name can be `false`, which a plain match in the comprehension would filter out.
  defp declared_order(lens, entity_type, attribute) do
    {_name, :enum, opts} = List.keyfind!(entity_type.__attributes__(), attribute, 0)

    merged =
      lens
      |> type_entry(entity_type)
      |> merged_values(attribute)

    for value <- Keyword.fetch!(opts, :values) -- merged,
        old_value <- [old_enum_value(lens, entity_type, attribute, value)],
        old_value != @new,
        do: old_value
  end

  # The tab goes without what it never had, and is given what the op says old clients get for a
  # member it has. The option's value is in the enum's labels right before the op, so it's mapped to
  # the tab's as a value of the enum was.
  defp delete_member(lens, op, old_model, models) do
    kind = member_kind(op)
    dropped = drop_member(lens, op.entity_type, kind, op.name)

    with {_old_name, _type, _opts} = member <-
           tab_member(lens, old_model, op.entity_type, kind, op.name),
         {:ok, stand_in} <- StandIn.from_option(op, models) do
      put_given_member(dropped, op.entity_type, kind, member, put_op_labels(stand_in, lens, op))
    else
      nil -> dropped
      :unservable -> :unservable
    end
  end

  defp drop_in(entry, kind, name), do: Map.update!(entry, kind, &Map.delete(&1, name))

  # What the walk noted of the type goes, as a type of the same name created later is another one.
  defp drop_type(lens, entity_type) do
    %{
      lens
      | reordered: Map.delete(lens.reordered, entity_type),
        types: Map.delete(lens.types, entity_type)
    }
  end

  # What the walk noted of the attribute's values goes, as they are no longer of the same enum.
  defp drop_enum(lens, entity_type, name) do
    reordered = Map.replace_lazy(lens.reordered, entity_type, &Map.delete(&1, name))

    update_type(%{lens | reordered: reordered}, entity_type, fn entry ->
      entry
      |> drop_in(:enums, name)
      |> drop_in(:merged, name)
    end)
  end

  # Everything the walk noted of the member goes, since another one can take its name.
  defp drop_member(lens, entity_type, kind, name) do
    kept = if kind == :attributes, do: drop_enum(lens, entity_type, name), else: lens

    update_type(kept, entity_type, fn entry ->
      dropped = drop_in(entry, kind, name)

      %{dropped | reshaped: List.delete(entry.reshaped, member_leaf(kind, name))}
    end)
  end

  defp drop_retyped_enum(lens, %{op: :update_attribute, changes: changes} = op) do
    if Keyword.has_key?(changes, :type), do: drop_enum(lens, op.entity_type, op.name), else: lens
  end

  defp drop_retyped_enum(lens, _op), do: lens

  # What the tab calls the given value of the enum the op is on, or the new-since marker.
  defp enum_value_name(lens, op, value) do
    lens
    |> type_entry(op.entity_type)
    |> Map.fetch!(:enums)
    |> Map.get(op.attribute, %{})
    |> Map.get(value, value)
  end

  # With the older value the op deletes gone, the tab means the first one added since that goes out as
  # it by its name. A later one can have been added as that one. It needn't stand where the older one
  # stood among the others.
  defp inherit_enum_value(lens, op, heir, old_model) do
    lens
    |> update_enum(op.entity_type, op.attribute, &Map.delete(&1, op.value))
    |> update_merged(op, &List.delete(&1, heir))
    |> put_reordered(op, old_model)
  end

  defp member_kind(%{op: op}) when op in [:delete_attribute, :update_attribute], do: :attributes

  defp member_kind(_op), do: :relationships

  # The current field of an attribute or a to-one, as a stand-in names it.
  defp member_leaf(:attributes, name), do: {:field, name}

  defp member_leaf(:relationships, name), do: {:reference, reference_key(name)}

  # The current names of a type's members with the tab's. The values of an attribute new since are
  # left out, since the tab knows none of them, and so are those the tab doesn't mean by the name they
  # go out under.
  defp member_names(entry) do
    references =
      for {name, old} <- entry.relationships,
          old != @new,
          do: {reference_key(name), reference_key(old)}

    enum_values =
      for {attribute, _values} <- entry.enums,
          Map.get(entry.attributes, attribute) != @new,
          value <- own_values(entry, attribute),
          do: value

    Enum.concat([entry.attributes, entry.relationships, references, enum_values, entry.roles])
  end

  defp merged_values(entry, attribute), do: Map.get(entry.merged, attribute, [])

  # A change of what the tab never had needs nothing. One turned from server-only is new since, as it's
  # only sent from then on.
  defp update_member(
         lens,
         %{changes: changes, entity_type: entity_type, name: name} = op,
         old_model,
         models
       ) do
    kind = member_kind(op)

    cond do
      not Enum.all?(changes, &servable_change?(kind, &1, changes)) ->
        :unservable

      never_had?(lens, old_model, entity_type, kind, name) ->
        update_new_member(lens, op)

      changes[:server_only] == true ->
        :unservable

      reshapes?(op) ->
        reshape_member(lens, op, old_model, models)

      true ->
        lens
    end
  end

  defp update_new_member(lens, %{changes: changes} = op) do
    retyped = drop_retyped_enum(lens, op)

    if Keyword.has_key?(changes, :server_only),
      do: put_member(retyped, op.entity_type, member_kind(op), op.name, @new),
      else: retyped
  end

  # Whether the tab never had the current member: added since, server-only for it, or reshaped so
  # that the tab is given another one in its place.
  defp never_had?(lens, old_model, entity_type, kind, name) do
    old_member(lens, entity_type, kind, name) == @new or
      (kind == :attributes and server_only_for_tab?(lens, old_model, entity_type, name))
  end

  defp new_entry(entity_type) do
    %{@untouched_entry | old: entity_type}
  end

  # Whether the tab has no such attribute, reference field or to-many, or no such type at all.
  defp new_field?(lens, entity_type, field) do
    entry = type_entry(lens, entity_type)

    entry.old == @new or Map.get(entry.relationships, field) == @new or
      field in new_fields(entity_type, entry)
  end

  # The attributes and reference fields new since. A to-many has no reference field, so an attribute
  # can have the name its own would be taken from.
  defp new_fields(entity_type, entry) do
    reference_keys =
      entry.relationships
      |> new_names()
      |> Enum.reject(&is_list(Entity.relationship_target(entity_type, &1)))
      |> Enum.map(&reference_key/1)

    new_names(entry.attributes) ++ reference_keys
  end

  defp new_names(names), do: Enum.sort(for {name, @new} <- names, do: name)

  # A to-many or an inverse new to the tab is a set `resolve/2` drops from what it is sent.
  defp new_set?(lens, entity_type, name) do
    case Entity.inverse_relationship(entity_type, name) do
      nil -> old_relationship(lens, entity_type, name) == @new
      inverse -> new_inverse?(lens, entity_type, name, inverse)
    end
  end

  # The values the enum the op is on has in the tab's model, in its order, or nil when it isn't an enum
  # there.
  defp old_enum_values(lens, op, old_model) do
    with old_name when old_name != @new <- old_attribute(lens, op.entity_type, op.attribute),
         {_name, :enum, opts} <-
           old_model.entity_types
           |> Map.fetch!(old_type(lens, op.entity_type))
           |> Map.fetch!(:attributes)
           |> List.keyfind!(old_name, 0) do
      Keyword.fetch!(opts, :values)
    else
      _no_enum -> nil
    end
  end

  defp old_member(lens, entity_type, kind, name) do
    entry = type_entry(lens, entity_type)
    members = Map.fetch!(entry, kind)

    if entry.old == @new, do: @new, else: Map.get(members, name, name)
  end

  # The changed values of an enum attribute with the tab's names, without the ones added since that go
  # out as an older one.
  defp own_values(entry, attribute) do
    merged = merged_values(entry, attribute)

    entry.enums
    |> Map.get(attribute, %{})
    |> Map.reject(fn {value, _old} -> value in merged end)
  end

  # The definitions of the given entity type and of the related ones the given stand-in reads, as
  # the model term has them.
  defp read_model(stand_in, entity_type) do
    related_types =
      stand_in
      |> StandIn.paths()
      |> Enum.map(fn {_chain, type, _names} -> type end)

    entity_types =
      Map.new([entity_type | related_types], fn type ->
        {type, %{attributes: type.__attributes__(), relationships: type.__relationships__()}}
      end)

    %{entity_types: entity_types}
  end

  # What a path of a stand-in reads of related rows (see `Hologram.Sync.Lens.StandIn.paths/1`), each
  # field with its entity type: the fields it names, and what its last step is taken by.
  # The steps before it have paths of their own.
  defp path_fields(entity_type, {chain, type, names}) do
    {hops, [step]} = Enum.split(chain, -1)

    step_field =
      entity_type
      |> Entity.path_target(hops)
      |> step_field(step)

    [step_field | Enum.map(names, &{type, &1})]
  end

  # Every update moves server_updated_seq, and no patch carries it.
  defp reads_any?(given, data) do
    given.stand_in
    |> StandIn.fields()
    |> Enum.any?(&(&1 == :server_updated_seq or is_map_key(data, &1)))
  end

  defp reads_related?(%{stand_in: stand_in}), do: StandIn.reads(stand_in) != %{}

  # Each path once, in an order of its own, so lenses reading the same have equal ones.
  defp related_paths(lens, entity_type) do
    lens
    |> given(entity_type)
    |> Enum.flat_map(fn {_name, given} -> StandIn.paths(given.stand_in) end)
    |> Enum.uniq()
    |> Enum.sort()
  end

  # What a step to related rows is taken by, with its entity type: a reference field, or a to-many.
  defp step_field(_entity_type, {type, name}), do: {type, reference_key(name)}

  defp step_field(entity_type, name) do
    case Entity.inverse_relationship(entity_type, name) do
      %{reference?: true, forward: forward, target: target} ->
        {target, reference_key(forward)}

      %{forward: forward, target: target} ->
        {target, forward}

      nil ->
        if set_step?(entity_type, name),
          do: {entity_type, name},
          else: {entity_type, reference_key(name)}
    end
  end

  # Whether a step can lead to several rows, or finds the row it leads to by that row's own
  # reference: either way a row its user may not read isn't there for them.
  defp set_step?(_entity_type, {_type, _name}), do: true

  defp set_step?(entity_type, name) do
    Entity.inverse_relationship(entity_type, name) != nil or
      is_list(Entity.relationship_target(entity_type, name))
  end

  # Keeps the member as one that's only renamed when its values still go out as they are. Otherwise
  # the current member is new since, and the tab's one is given.
  defp reshape_member(lens, op, old_model, {model, _next_model} = models) do
    kind = member_kind(op)

    {_name, type, _opts} =
      model.entity_types
      |> Map.fetch!(op.entity_type)
      |> Map.fetch!(kind)
      |> List.keyfind!(op.name, 0)

    leaf = member_leaf(kind, op.name)
    unchanged = put_op_labels(leaf, lens, op)

    # A to-many has no field a stand-in could read, and leads to other rows with another type. Turned
    # optional, its set goes out as it is.
    result =
      cond do
        not is_list(type) -> StandIn.rewrite(unchanged, op, op.entity_type, models)
        Keyword.has_key?(op.changes, :type) -> :unservable
        true -> {:ok, unchanged}
      end

    case result do
      :unservable ->
        :unservable

      {:ok, ^unchanged} ->
        lens

      {:ok, stand_in} ->
        member = tab_member(lens, old_model, op.entity_type, kind, op.name)

        lens
        |> drop_retyped_enum(op)
        |> put_member(op.entity_type, kind, op.name, @new)
        |> put_given_member(op.entity_type, kind, member, stand_in)
        |> put_reshaped(op, leaf)
    end
  end

  defp reshaped_fields(entry), do: Enum.map(entry.reshaped, fn {_kind, field} -> field end)

  # Whether the op changes what rows can hold in a member, so that the tab may need a stand-in.
  defp reshapes?(%{op: kind, changes: changes}) when kind in @member_updates,
    do: Keyword.has_key?(changes, :type) or changes[:optional] == true

  defp reshapes?(_op), do: false

  # What the tab is given, computed from the rows as the op leaves them. An op can change what's
  # read of the related rows of any type.
  defp rewrite_given(lens, op, models) do
    given =
      for {entity_type, entry} <- lens.types,
          {name, given} <- entry.given,
          do: {entity_type, name, given.stand_in}

    Enum.reduce_while(given, lens, fn {entity_type, name, stand_in}, acc ->
      case StandIn.rewrite(stand_in, op, entity_type, models) do
        {:ok, rewritten} ->
          {:cont, put_in(acc.types[entity_type].given[name].stand_in, rewritten)}

        :unservable ->
          {:halt, :unservable}
      end
    end)
  end

  # Whether a member has no value the tab can take for any row, as with a constant that is an enum
  # value new since, or a nil where it requires a value. The tab would lose all rows of the type, so
  # it's better off reloading.
  defp keeps_all_rows?(lens, model) do
    Enum.any?(lens.types, fn {entity_type, entry} ->
      Enum.any?(entry.given, fn {_name, given} ->
        StandIn.never_gives?(given.stand_in, model, entity_type) or
          (given.required? and StandIn.always_nil?(given.stand_in))
      end)
    end)
  end

  # The enum attributes of the given type the walk changed values of, that the tab is sent: an
  # attribute new since is left out of what it is sent, and a server-only one is never sent, so
  # their values can't keep a row from it. A type new since is never served. The given function
  # gives the type's attribute definitions in the current model, which its module has when it's
  # served. It's called only when the walk changed values of an enum, so a type with none needs no
  # module.
  defp sent_enums(lens, entity_type, attributes) do
    entry = type_entry(lens, entity_type)

    if entry.old == @new or entry.enums == %{} do
      []
    else
      server_only = server_only_names(attributes.())

      Enum.reject(entry.enums, fn {attribute, _values} ->
        Map.get(entry.attributes, attribute) == @new or attribute in server_only
      end)
    end
  end

  # Whether the tab has a label for each enum value the given row holds that it's sent: a row held
  # in a struct or as a plain map, given what `sent_enums/3` takes.
  defp known_labels?(lens, entity_type, row, attributes) do
    lens
    |> sent_enums(entity_type, attributes)
    |> Enum.all?(fn {attribute, values} ->
      value = Map.get(row, attribute)

      is_nil(value) or not is_atom(value) or Map.get(values, value, value) != @new
    end)
  end

  defp server_only_names(attributes) do
    for {name, _type, opts} <- attributes, opts[:server_only] == true, do: name
  end

  # Whether a change of the given key of a member can be served, as long as the stand-in for it can.
  # A key this doesn't know can't.
  defp servable_change?(_kind, {key, _value}, _changes) when key in @keys_reshaping, do: true

  defp servable_change?(:attributes, {:server_only, _flag}, _changes), do: true

  # An enum's values come with its type, and change by ops of their own after that.
  defp servable_change?(:attributes, {:values, _values}, changes),
    do: Keyword.has_key?(changes, :type)

  defp servable_change?(:attributes, {key, _value}, _changes), do: key in @attribute_keys_kept

  defp servable_change?(:relationships, {key, _value}, _changes),
    do: key in @relationship_keys_kept

  # An attribute the tab had can only have become server-only since through a change the walk
  # refuses, so it is server-only for the tab exactly when the tab's model term says so.
  defp server_only_for_tab?(lens, old_model, entity_type, name) do
    with old_type when old_type != @new <- old_type(lens, entity_type),
         old_name when old_name != @new <- old_attribute(lens, entity_type, name),
         %{attributes: attributes} <- Map.get(old_model.entity_types, old_type) do
      Enum.any?(attributes, fn {attribute, _type, opts} ->
        attribute == old_name and opts[:server_only] == true
      end)
    else
      _new_or_unknown -> false
    end
  end

  defp put_given_member(lens, entity_type, kind, {old_name, type, opts}, stand_in) do
    given = %{
      kind: if(kind == :attributes, do: :attribute, else: :relationship),
      opts: opts,
      required?: not is_list(type) and opts[:optional] != true,
      stand_in: stand_in,
      type: type
    }

    update_type(lens, entity_type, &put_in(&1, [:given, old_name], given))
  end

  # The given stand-in with what it gives mapped to the tab's values of the given current attribute,
  # when it's an enum the walk changed values of.
  defp put_labels(stand_in, entry, attribute) do
    labels =
      entry.enums
      |> Map.get(attribute, %{})
      |> changed()

    if labels == %{}, do: stand_in, else: {:labels, labels, stand_in}
  end

  defp put_member(lens, entity_type, kind, name, old) do
    update_type(lens, entity_type, &put_in(&1, [kind, name], old))
  end

  # The given stand-in for the member the op is on, with the labels of the attribute when it's one.
  defp put_op_labels(stand_in, lens, op) when op.op in [:delete_attribute, :update_attribute] do
    put_labels(stand_in, type_entry(lens, op.entity_type), op.name)
  end

  defp put_op_labels(stand_in, _lens, _op), do: stand_in

  # Notes that the values of the enum the op is on no longer stand in the tab's order, with that order.
  # The tab has none for an attribute new since, nor for a server-only one that was no enum then.
  defp put_reordered(lens, op, old_model) do
    case old_enum_values(lens, op, old_model) do
      nil ->
        lens

      old_values ->
        attributes =
          lens.reordered
          |> Map.get(op.entity_type, %{})
          |> Map.put(op.attribute, old_values)

        %{lens | reordered: Map.put(lens.reordered, op.entity_type, attributes)}
    end
  end

  # Notes the fields turned optional since in the given model, the current one. It's nil when no op
  # could have turned one.
  defp put_required(lens, _old_model, nil), do: lens

  defp put_required(lens, old_model, model) do
    Enum.reduce(model.entity_types, lens, fn {entity_type, definitions}, acc ->
      case turned_optional(lens, old_model, entity_type, definitions) do
        [] -> acc
        fields -> update_type(acc, entity_type, &%{&1 | required: fields})
      end
    end)
  end

  # A to-many has no field of its own to note.
  defp put_reshaped(lens, op, leaf) do
    if is_list(op.changes[:type]),
      do: lens,
      else: update_type(lens, op.entity_type, &%{&1 | reshaped: [leaf | &1.reshaped]})
  end

  defp put_type(lens, entity_type, entry) do
    %{lens | types: Map.put(lens.types, entity_type, entry)}
  end

  defp rename_in(entry, kind, from, to) do
    {old, members} =
      entry
      |> Map.fetch!(kind)
      |> Map.pop(from, from)

    Map.put(entry, kind, Map.put(members, to, old))
  end

  defp rename_key(map, from, to) do
    case Map.pop(map, from) do
      {nil, map} -> map
      {value, others} -> Map.put(others, to, value)
    end
  end

  defp rename_reshaped(entry, from, to) do
    Enum.map(entry.reshaped, &if(&1 == from, do: to, else: &1))
  end

  defp rename_reordered(lens, entity_type, from, to) do
    reordered = Map.replace_lazy(lens.reordered, entity_type, &rename_key(&1, from, to))

    %{lens | reordered: reordered}
  end

  # The member's definition in the tab's model, or nil for one the tab never had: added since, or
  # server-only for it, as `server_only_for_tab?/4` says.
  defp tab_member(lens, old_model, entity_type, kind, name) do
    case old_member(lens, entity_type, kind, name) do
      @new ->
        nil

      old_name ->
        {_name, _type, opts} =
          member =
          old_model.entity_types
          |> Map.fetch!(old_type(lens, entity_type))
          |> Map.fetch!(kind)
          |> List.keyfind!(old_name, 0)

        if opts[:server_only] == true, do: nil, else: member
    end
  end

  # The fields of the given current members, sorted, that go out as they are for a member the tab's
  # model requires, and can hold nil now.
  defp turned_optional(lens, old_model, entity_type, definitions) do
    fields =
      for kind <- [:attributes, :relationships],
          {name, type, opts} <- Map.fetch!(definitions, kind),
          not is_list(type) and opts[:optional] == true,
          {_old_name, _old_type, old_opts} <-
            [tab_member(lens, old_model, entity_type, kind, name)],
          old_opts[:optional] != true,
          do: if(kind == :attributes, do: name, else: reference_key(name))

    Enum.sort(fields)
  end

  defp type_entry(lens, entity_type) do
    Map.get(lens.types, entity_type, new_entry(entity_type))
  end

  defp update_enum(lens, entity_type, attribute, fun) do
    update_type(lens, entity_type, fn entry ->
      values = Map.get(entry.enums, attribute, %{})

      %{entry | enums: Map.put(entry.enums, attribute, fun.(values))}
    end)
  end

  defp update_merged(lens, op, fun) do
    update_type(lens, op.entity_type, fn entry ->
      merged =
        entry
        |> merged_values(op.attribute)
        |> fun.()

      %{entry | merged: Map.put(entry.merged, op.attribute, merged)}
    end)
  end

  defp update_type(lens, entity_type, fun) do
    entry = type_entry(lens, entity_type)

    put_type(lens, entity_type, fun.(entry))
  end
end
