defmodule Hologram.Auth.RoleGrant do
  @moduledoc """
  The role store: one row per granted role.

  A grant states a fact - this user holds this role here - and the row IS that fact. Rows are
  written by `Hologram.Auth.grant_role/2,3,4` and removed by `Hologram.Auth.revoke_role/2,3,4`, and
  never constructed: `new/1` raises, the way it does for any entity the framework owns.

  ## What a row says

    * `user_id` - who holds the role.
    * `entity_type` - the entity type module the role is held on, or nil for a global role.
    * `entity_id` - the id of the row it is held on, or nil for a type-wide or global grant.
    * `role` - an entity role name (`:organizer`) or a global role module (`MyApp.Roles.Admin`).
    * `granted_by_id` - the logged-in user who passed the grant's gate or created the row it is on,
      or nil for a grant made outside a session or through a `grant_role` trust claim.

  The two scope columns tell the three kinds of grant apart by which of them are set:

      # on one trip
      %RoleGrant{user_id: alice, entity_type: MyApp.Trip, entity_id: trip_id, role: :organizer}

      # on every trip
      %RoleGrant{user_id: alice, entity_type: MyApp.Trip, entity_id: nil, role: :organizer}

      # app-wide
      %RoleGrant{user_id: alice, entity_type: nil, entity_id: nil, role: MyApp.Roles.Admin}

  One person can hold several roles on one entity, and the store keeps a row per grant rather
  than merging them - somebody invited to a trip and then made its organizer has two rows.

  ## Reading the store

  Grants are read with an ordinary query, filtered by the read rules the framework supplies -
  a user always sees the grants they hold, and sees other people's on an entity when they hold
  one of that type's `allow :read_roles` roles.

      RoleGrant
      |> filter(entity_id in [^trip_id, nil] and entity_type == MyApp.Trip)
      |> include(user)
      |> sort(created_at)

  The `nil` beside the id is load-bearing. A type-wide grant is held on every row of its type,
  so `Hologram.Auth.can?/3` answers true for it on this trip while its own `entity_id` is nil -
  a filter naming the id alone leaves those holders out, and the list then disagrees with the
  permission checks around it. A membership list containing nil matches missing values too,
  which is what puts the two back in step. Naming `entity_type` beside it is what keeps global
  grants, whose `entity_type` is nil as well, out of the answer.

  ## The enum values are the app's own

  Both enums are computed from the compiled data model rather than declared here: `entity_type`
  takes the app's entity type modules, and `role` the union of every entity's declared role
  names and the app's global role modules. So the store's shape changes with the model, and a
  role renamed in a declaration is a value renamed in this table.
  """

  # This module implements the entity contract by hand instead of through use Hologram.Entity,
  # because three parts of its definition are facts of the app, unknown when the dep compiles: the
  # role enum values (the app's declared role names and global role modules), the entity_type enum
  # values (the app's entity type modules), and the relationship targets (the app's designated
  # user entity type). The reflection functions below compute those facts when called, from the
  # compiled data model, so every consumer reading entity definitions through the standard
  # reflection interface once the app is compiled sees an ordinary, fully resolved definition. A
  # reader that runs while the app compiles reads the relationships through
  # __declared_relationships__/0, which needs no model. Keep the hand-written contract in sync
  # with what use Hologram.Entity generates - new/0,1 included, which delegates to the same
  # engine. The defoverridable accompanying the generated constructor has no counterpart here: it
  # exists so that a module can redefine what the macro injected into it, and nothing is injected
  # into this one.

  alias Hologram.DB.Codec
  alias Hologram.DB.Mapper
  alias Hologram.Entity
  alias Hologram.Entity.Metadata
  alias Hologram.Entity.Model
  alias Hologram.Entity.NotIncluded

  # Sixteen bytes drawn once, on 2026-09-02, and fixed forever after: every grant id ever derived
  # hangs off them, so changing them would rename every row in the store.
  @namespace <<0x8B, 0x2F, 0x65, 0x0D, 0xD0, 0xCF, 0x15, 0x26, 0xDF, 0xEC, 0x20, 0x9A, 0x31, 0xD9,
               0xF6, 0x6C>>

  @resolution_key {__MODULE__, :resolution}

  defstruct __meta__: %Metadata{},
            created_at: nil,
            entity_id: nil,
            entity_type: nil,
            granted_by: %NotIncluded{__meta__: %{field: :granted_by}},
            granted_by_id: nil,
            id: nil,
            role: nil,
            server_created_at: nil,
            server_created_seq: nil,
            server_updated_at: nil,
            server_updated_seq: nil,
            updated_at: nil,
            user: %NotIncluded{__meta__: %{field: :user}},
            user_id: nil

  @type t :: %__MODULE__{
          __meta__: Metadata.t(),
          created_at: DateTime.t() | nil,
          entity_id: Entity.id() | nil,
          entity_type: atom | nil,
          granted_by: struct | NotIncluded.t() | nil,
          granted_by_id: Entity.id() | nil,
          id: Entity.id() | nil,
          role: atom | module | nil,
          server_created_at: DateTime.t() | nil,
          server_created_seq: integer | nil,
          server_updated_at: DateTime.t() | nil,
          server_updated_seq: integer | nil,
          updated_at: DateTime.t() | nil,
          user: struct | NotIncluded.t() | nil,
          user_id: Entity.id() | nil
        }

  @doc """
  Returns the list of attribute definitions for the role grant entity type, sorted by attribute name.
  The enum value sets are computed from the compiled data model: entity_type values are the entity type modules, and role values are the union of the entity types' declared role names and the global role modules.
  """
  @spec __attributes__() :: list({atom, atom, keyword})
  def __attributes__, do: resolved_shape().attributes

  # The relationships with the placeholder a job type declares its actor with, for a reader that can't
  # read the data model or has a model of its own to resolve them in (see
  # Hologram.Entity.resolve_relationships/2).
  @doc false
  @spec __declared_relationships__() :: list({atom, :user_entity, keyword})
  def __declared_relationships__ do
    Enum.map(fixed_shape().relationships, fn {name, :user_entity_type, opts} ->
      {name, :user_entity, opts}
    end)
  end

  @doc """
  Returns the list of derived field definitions for the role grant entity type.
  Empty - a grant row computes nothing from other rows.
  """
  @spec __derived__() :: list({atom, atom | module | list(module), keyword})
  def __derived__, do: []

  @doc false
  @spec __derived_builder_calls__() :: list(atom)
  def __derived_builder_calls__, do: []

  @doc false
  @spec __derived_locations__() :: %{atom => {String.t(), pos_integer}}
  def __derived_locations__, do: %{}

  @doc """
  Returns the list of inverse relationship definitions for the role grant entity type.
  Empty - a grant row reverses no relationship.
  """
  @spec __inverse_relationships__() :: list({atom, module | list(module), keyword})
  def __inverse_relationships__, do: []

  @doc """
  Returns true to indicate that the callee module is an entity type module.
  """
  @spec __is_hologram_entity__() :: boolean
  def __is_hologram_entity__, do: true

  @doc """
  Returns the list of policy definitions for the role grant entity type.
  Empty - the visibility policy of role grants is framework-supplied, not declared.
  """
  @spec __policies__() ::
          list({atom, term, atom | {atom, atom} | nil, keyword, atom | nil, nil})
  def __policies__, do: []

  @doc """
  Returns the module each policy definition of the role grant entity type was declared in, in the order of __policies__/0.
  Empty - the visibility policy of role grants is framework-supplied, not declared.
  """
  @spec __policy_sources__() :: list(module)
  def __policy_sources__, do: []

  @doc false
  @spec __policy_hints__() :: list(list(Hologram.Query.Stage.name_hint()))
  def __policy_hints__, do: []

  @doc false
  @spec __relationship_locations__() :: %{atom => {String.t(), pos_integer}}
  def __relationship_locations__, do: %{}

  @doc """
  Returns the list of relationship definitions for the role grant entity type, sorted by relationship name.
  Both targets are the app's designated user entity type, computed from the compiled data model.
  """
  @spec __relationships__() :: list({atom, module, keyword})
  def __relationships__, do: resolved_shape().relationships

  @doc """
  Returns the role declarations of the role grant entity type as written, with the module each was declared in.
  Empty - roles are granted on entities, and a grant row is not one.
  """
  @spec __role_declarations__() :: list({atom, keyword, module})
  def __role_declarations__, do: []

  @doc """
  Returns the list of role definitions for the role grant entity type.
  Empty - roles are granted on entities, and a grant row is not one.
  """
  @spec __roles__() :: list({atom, keyword})
  def __roles__, do: []

  @doc """
  Returns the list of system attribute definitions present on every entity type, sorted by attribute name.
  """
  @spec __system_attributes__() :: list({atom, atom, keyword})
  def __system_attributes__, do: Entity.system_attributes()

  @doc """
  Returns the keys declared with unique for the role grant entity type.
  Empty - the store's own unique index is the framework's, derived beside its table rather than declared.
  """
  @spec __uniques__() :: list({list(atom), keyword})
  def __uniques__, do: []

  @doc false
  @spec derive_id(String.t(), atom | nil, String.t() | nil, atom) :: String.t()
  # A grant's identity is the FACT it states - this user, this entity, this role - which is what
  # the store's own unique index says. So the id is a function of that fact rather than of the
  # moment it was minted: a UUIDv5 (RFC 9562 name-based, SHA-1) over the four parts under the
  # namespace below. The browser derives the same id from the same grant, so a grant made in two
  # places at once is ONE row on every tier and there is nothing to reconcile afterwards - see
  # `deriveGrantId` in `assets/js/elixir/hologram/auth.mjs`, its hand-written twin, and the parser,
  # which recomputes this from a write's columns and refuses an id that disagrees. The four
  # parameters are identity_columns/0, in that order.
  #
  # The cost, which is deliberate: these ids are not time-ordered, so this table's primary key
  # gives up the insert locality UUIDv7 buys every other table. Recorded in `02a-database.md`
  # beside the id-format lock - it is confined to the least-inserted table in an app, on the one
  # index of its five that the framework only ever point-looks-up.
  def derive_id(user_id, entity_type, entity_id, role) do
    derive_id_from_labels(
      user_id,
      entity_type && Codec.encode_enum_value(entity_type),
      entity_id,
      Codec.encode_enum_value(role)
    )
  end

  @doc false
  @spec derive_id_from_labels(String.t(), String.t() | nil, String.t() | nil, String.t()) ::
          String.t()
  # derive_id/4 over the parts as the store spells them - the entity type's label and the role's,
  # the way a row read back as text holds them. The migrator reads a relabeled grant that way and
  # derives the id its new labels give it, so the derivation itself lives here alone.
  # The ids it takes and the one it returns are entity ids; the two it hashes are spelled in the
  # lowercase 8-4-4-4-12 form, the spelling ids had when grant ids were first derived, so that a
  # grant keeps the number it was given then.
  # sobelow_skip ["Crypto.WeakHash"]
  def derive_id_from_labels(user_id, entity_type, entity_id, role) do
    name = Enum.join([uuid_spelling(user_id), entity_type, uuid_spelling(entity_id), role], "\n")

    # A nil part joins as the empty string, and no part can contain a newline - a uuid, an enum
    # label and a module name are all spelled without one - so the four are unambiguous.
    <<time_low_and_mid::48, _version::4, time_high::12, _variant::2, rest::62, _tail::binary>> =
      :crypto.hash(:sha, @namespace <> name)

    Codec.decode(<<time_low_and_mid::48, 5::4, time_high::12, 2::2, rest::62>>, :id)
  end

  @doc false
  @spec fill_shape(
          %{
            attributes: list({atom, atom, keyword}),
            identity: list(atom),
            relationships: list({atom, atom, keyword})
          },
          list(module),
          list(atom | module),
          module | nil
        ) :: %{
          attributes: list({atom, atom, keyword}),
          identity_columns: list(String.t()),
          relationships: list({atom, module | nil, keyword})
        }
  # The one rule that turns a fixed shape into the store's definition, given the facts the rest of
  # the model supplies: the entity type values, the role values and the user entity type. The
  # reflection functions call it on fixed_shape/0 and the mapper on the shape a model term carries,
  # so the two cannot disagree on what a placeholder stands for. A placeholder this build doesn't
  # know raises rather than deriving a store the shape doesn't describe.
  def fill_shape(shape, entity_type_values, role_values, user_entity_type) do
    values = %{entity_types: entity_type_values, roles: role_values}

    attributes =
      Enum.map(shape.attributes, fn {name, type, opts} ->
        {name, type, fill_values(opts, values)}
      end)

    relationships =
      Enum.map(shape.relationships, fn {name, target, opts} ->
        {name, fill_target(target, user_entity_type), opts}
      end)

    %{
      attributes: attributes,
      identity_columns: identity_columns(shape),
      relationships: relationships
    }
  end

  @doc false
  @spec fixed_shape() :: %{
          attributes: list({atom, atom, keyword}),
          identity: list(atom),
          relationships: list({atom, atom, keyword})
        }
  # The part of the store's shape Hologram's code fixes, carried in the model term so that the
  # data model digest covers it and a stored term derives the store as it stood under its digest.
  # The parts the rest of the term supplies are placeholders naming their source - :entity_types
  # (the model's entity type modules), :roles (entity role names and global role modules) and
  # :user_entity_type (the designated user entity type) - none of which can be a module name.
  # Members are sorted by name and opts by key, like the rest of the term. :identity is the store's
  # key, by field name in index order - what identity_columns/0 spells as columns.
  def fixed_shape do
    %{
      attributes: [
        {:entity_id, :id, [optional: true]},
        {:entity_type, :enum, [optional: true, values: :entity_types]},
        {:role, :enum, [values: :roles]}
      ],
      identity: [:user, :entity_type, :entity_id, :role],
      relationships: [
        {:granted_by, :user_entity_type, [optional: true]},
        {:user, :user_entity_type, []}
      ]
    }
  end

  @doc false
  @spec entity_type(atom) :: module | nil
  # A stored label IS the entity type module, so the only question left is membership: the value
  # set is this build's entity types, and a value outside it names no type here. Answers nil for
  # such a label, which a stored row's column cannot hold but a client's write can - an enum
  # decodes to whatever atom it spells rather than to a declared value.
  def entity_type(label) do
    if label in resolved(:entity_type_values), do: label
  end

  @doc false
  @spec identity_columns() :: list(String.t())
  # The one list of what a grant IS: the columns whose values make one grant different from
  # another, in the order the store's unique index holds them. derive_id/4 takes exactly these
  # four, in this order, and the mapper's unique index is over exactly these - and they must stay
  # the same set, because the applier reads a present grant back by the id the columns derive.
  # An index wider than the derivation lets two distinct grants derive one id, and the second is
  # swallowed by the primary key; one narrower lets one fact carry two ids, and the read-back
  # after the conflict finds nothing. A column outside this list is free to add - granted_by_id
  # already is one - and a column inside it renames every row in the store.
  def identity_columns, do: identity_columns(fixed_shape())

  @doc """
  Raises - a role grant is written through grant_role/revoke_role and constructed nowhere.
  Present so that this type answers the constructor every entity type answers, with the refusal the engine already gives it.
  """
  @spec new(%{optional(atom) => any} | keyword) :: t
  def new(values \\ []), do: Entity.new(__MODULE__, values)

  @doc false
  @spec reset_resolution_cache() :: :ok
  def reset_resolution_cache do
    :persistent_term.erase(@resolution_key)

    :ok
  end

  @doc """
  Returns the entity type designated as the app's user, or nil when none is designated.

  Read from the cached resolution the store's own definition uses.
  """
  @spec user_entity() :: module | nil
  def user_entity, do: resolved(:user_entity)

  defp build_resolution do
    entity_types = Enum.reject(Model.entity_types(), &(&1 == __MODULE__))

    entity_type_values = Enum.sort_by(entity_types, &Codec.encode(&1, :enum))

    entity_role_names =
      Enum.flat_map(entity_types, fn entity_type ->
        Enum.map(entity_type.__roles__(), fn {name, _opts} -> name end)
      end)

    role_values =
      entity_role_names
      |> Enum.concat(Model.roles())
      |> Enum.uniq()
      |> Enum.sort_by(&Codec.encode(&1, :enum))

    %{
      entity_type_values: entity_type_values,
      role_values: role_values,
      user_entity: Model.user_entity()
    }
  end

  defp fill_target(:user_entity_type, user_entity_type), do: user_entity_type

  defp fill_target(placeholder, _user_entity_type) do
    raise ArgumentError, "unknown relationship target placeholder #{inspect(placeholder)}"
  end

  defp fill_values(opts, values) do
    case Keyword.fetch(opts, :values) do
      {:ok, placeholder} ->
        case Map.fetch(values, placeholder) do
          {:ok, filled} -> Keyword.replace!(opts, :values, filled)
          :error -> raise ArgumentError, "unknown enum values placeholder #{inspect(placeholder)}"
        end

      :error ->
        opts
    end
  end

  # A shape's identity needs nothing the model supplies, so the running code's list is a constant
  # of fixed_shape/0 and reads no model state.
  defp identity_columns(shape) do
    relationship_names = Enum.map(shape.relationships, fn {name, _target, _opts} -> name end)

    Enum.map(shape.identity, fn field ->
      if field in relationship_names,
        do: Mapper.reference_column_name(field),
        else: Atom.to_string(field)
    end)
  end

  # An id the derivation hashes, in the lowercase 8-4-4-4-12 form. The caller has checked it is an
  # entity id - its number is taken as it is spelled.
  defp uuid_spelling(nil), do: nil

  defp uuid_spelling(id) do
    id
    |> Codec.encode(:id)
    |> Codec.decode(:uuid)
  end

  # The resolution is derived from the model cache (see Hologram.Entity.Model), and definition
  # reads happen per write and per query build - so it is derived once and kept, like the
  # physical name mapping. The compiler and the application boot reset the cache, so a
  # recompiled data model is picked up.
  defp resolved(key) do
    Model.ensure_released!()

    case :persistent_term.get(@resolution_key, nil) do
      nil ->
        resolution = build_resolution()
        :persistent_term.put(@resolution_key, resolution)
        Map.fetch!(resolution, key)

      resolution ->
        Map.fetch!(resolution, key)
    end
  end

  defp resolved_shape do
    fill_shape(
      fixed_shape(),
      resolved(:entity_type_values),
      resolved(:role_values),
      resolved(:user_entity)
    )
  end
end
