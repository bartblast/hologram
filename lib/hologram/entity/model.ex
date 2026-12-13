defmodule Hologram.Entity.Model do
  @moduledoc false

  alias Hologram.Auth.RoleGrant
  alias Hologram.Commons.CryptographicUtils
  alias Hologram.Commons.PLT
  alias Hologram.Entity
  alias Hologram.Reflection

  # Flag options, whose false is neutral. The option-introduction rule: no option may
  # give nil (or false, for flags) a meaning distinct from absence - every option
  # decides its neutral value at introduction, and normalization collapses neutrals to
  # absence, so two spellings of one model always produce one term. Value options treat
  # nil as neutral uniformly (default: false stays - a boolean default of false is a
  # real default, not a flag).
  @flag_opts [:optional, :server_only, :unique]

  # A to-many's order shapes its reads and nothing stored, so it stays on the declaration and out
  # of the model: declaring or changing one needs no migration and no new digest.
  @read_opts [:sort]

  # One-time transition values ride the migration op, never the model: a backfill is
  # what existing rows receive as the column arrives, and old_clients_get is what tabs of the
  # model before the op are sent, not something the entity declares.
  @transition_opts [:backfill, :old_clients_get]

  @digest_bytes 16

  @compiler_key {__MODULE__, :compiler}
  @digest_key {__MODULE__, :digest}
  @facts_key {__MODULE__, :facts}
  @hold_key {__MODULE__, :hold}

  @doc """
  Runs the given function with the calling process registered as the compile running in this VM,
  and returns what it returns. The process, and the tasks it starts, read the data model through a
  hold (see `hold/0`): the compile is what validates the code the hold is about. Compiles in one VM
  are serialized by the compiler lock, so there is one at a time.
  """
  @spec compiling((-> result)) :: result when result: any
  def compiling(fun) do
    :persistent_term.put(@compiler_key, self())

    try do
      fun.()
    after
      :persistent_term.erase(@compiler_key)
    end
  end

  @doc """
  Returns the term of the project's compiled data model, the one `digest/0` is the digest of.

  Derived and cached with the digest (see `identified/0`), so the two describe the same model as
  long as no compile replaces it between the two calls. Raises while the model is under a hold (see
  `ensure_released!/0`).
  """
  @spec current() :: %{atom => any}
  def current do
    {_data_model_digest, model} = identified()

    model
  end

  @doc """
  Returns the id of the hold the data model is under, or nil when there is none (see `hold/0`).
  """
  @spec current_hold() :: pos_integer | nil
  def current_hold, do: :persistent_term.get(@hold_key, nil)

  @doc """
  Returns the digest identifying the project's compiled data model.

  Derived and cached with the term it is the digest of (see `identified/0`). Raises while the model
  is under a hold (see `ensure_released!/0`).
  """
  @spec digest() :: String.t()
  def digest do
    {data_model_digest, _model} = identified()

    data_model_digest
  end

  @doc """
  Returns the digest identifying the given data model term - a lowercase hex string of the truncated
  SHA-256 of the term's deterministic external representation.

  Terms describing the same model share a digest, across builds and machines - the term is
  normalized, so a model spelled two ways hashes once, and any declared change to it hashes
  differently. What the term leaves out is left out here too: policies never reach the digest, so
  changing who may read a row is not a change to the data itself. The grant store's fixed part and
  the system attributes are carried in the term from the running Hologram, so a Hologram version
  that changes either changes every digest (changing the grant store's in a deployed database is
  #1939), and the rest of the store and the system columns derive from the term.
  """
  @spec digest(%{atom => any}) :: String.t()
  def digest(model) do
    # Pins the binary format, so a new default in Erlang doesn't change the digest. A digest that
    # changes makes every browser download its data again.
    model
    |> :erlang.term_to_binary([:deterministic, minor_version: 2])
    |> CryptographicUtils.short_digest(@digest_bytes)
  end

  @doc """
  Returns the empty model term - a model with no entity types, no global roles, and no
  designated user entity type.

  It carries the role grant store's fixed part and the system attributes from the running
  Hologram, like `from_modules/2`, so a history folded from empty equals the term derived from the
  modules.
  """
  @spec empty() :: %{atom => any}
  def empty do
    %{
      entity_types: %{},
      role_grant: RoleGrant.fixed_shape(),
      roles: [],
      system_attributes: Entity.system_attributes(),
      user_entity_type: nil
    }
  end

  @doc """
  Returns :ok when the calling process may read the data model, and raises
  `Hologram.StaleDataModelError` when it may not: the model is under a hold (see `hold/0`) and the
  process is neither the compile running in this VM nor a task that compile started (see
  `compiling/1`).

  Every runtime read of model state calls it first, so that nothing reads a model the loaded code
  may be ahead of - neither a cache filled before the hold nor one filled since.
  """
  @spec ensure_released!() :: :ok
  def ensure_released! do
    if held?() do
      raise Hologram.StaleDataModelError
    end

    :ok
  end

  @doc """
  Returns the entity type modules of the project's compiled data model, sorted by name.

  Cached for the lifetime of the runtime, with the global roles and the user entity type (see
  `put_facts/3`). The compiler fills the cache in the VM it runs in, and a read that finds the cache
  empty fills it from the module info dump the last compile wrote, without reading a beam. A
  missing dump raises. The application boot resets the cache, so a recompiled data model is picked
  up. Raises while the model is under a hold (see `ensure_released!/0`).
  """
  @spec entity_types() :: list(module)
  def entity_types, do: facts().entity_types

  @doc """
  Returns the model term derived from the given entity type modules and global role
  modules.

  The term carries declared facts only: :entity_types maps each entity type module to its
  :attributes, :relationships, and :roles in the reflection tuple shapes and its :uniques, the
  keys declared with unique, each a {fields, opts} tuple of its field names in declared order and
  its options (a :when holds the != nil checks a row passes to be covered by the key, see
  `normalize_unique/2`), and :roles
  lists the global roles in the shape an entity type's roles have, each one its module with its
  opts. Members and global roles are sorted by name and every opts keyword list is sorted by key,
  so two terms describing the same model always compare equal. A role's :extends is stored as a
  sorted list of its targets without repeats, one target or many, so the two spellings of one
  target and any order of several give one term, and a role that extends none has no :extends.

  :user_entity_type is the entity type module designated as the app's user (nil when none is
  designated) - a declared fact like any other, carried in the term so a replayed history
  states the user entity type as it stood at that point rather than as the current modules
  spell it.

  A job type's actor points at the designated user entity type among the given ones, and a job
  type has no actor when none of them is designated.

  A to-many's sort option is left out - it orders reads and changes nothing stored.

  :role_grant is the role grant store's fixed part - its fields with their types and options, and
  its identity - from the running Hologram (see `Hologram.Auth.RoleGrant.fixed_shape/0`), carried
  always, also when the model derives no store. The parts the rest of the term supplies (its enum
  values are the entity type and global role module names and the entity role names, its targets
  the user entity type) are placeholders, filled in when the physical mapping is derived, at any
  point in history. A Hologram version that changes the fixed part changes every digest; changing
  it in a deployed database is #1939. No fold op touches it.

  :system_attributes is the attributes every row carries beside the ones it declares, the grant
  store's included, in the shape `Hologram.Entity.system_attributes/0` returns, from the running
  Hologram like :role_grant, so the physical mapping derives the system columns a row was written
  under: it takes each one's name, type and optionality from the term, and the id column stays the
  mapper's own. A Hologram version that changes them changes every digest. No fold op touches it.
  """
  @spec from_modules(list(module), list(module)) :: %{atom => any}
  def from_modules(entity_types, role_modules \\ []) do
    user_entity_type = Enum.find(entity_types, &Reflection.user_entity?/1)

    entries =
      entity_types
      |> Enum.reject(&(&1 == RoleGrant))
      |> Map.new(fn entity_type ->
        entry = %{
          attributes: normalize_members(entity_type.__attributes__()),
          relationships: normalize_members(relationships(entity_type, user_entity_type)),
          roles: normalize_roles(entity_type.__roles__()),
          uniques: entity_type.__uniques__()
        }

        {entity_type, entry}
      end)

    roles =
      role_modules
      |> Enum.map(&{&1, [extends: &1.__extends__()]})
      |> normalize_roles()

    %{
      entity_types: entries,
      role_grant: RoleGrant.fixed_shape(),
      roles: roles,
      system_attributes: Entity.system_attributes(),
      user_entity_type: user_entity_type
    }
  end

  @doc """
  Returns whether the project declares a data model at all.

  An app with no entity types has no database - the application tree gates the whole data layer on
  exactly that - so this is what tells a caller whether anything downstream of it can be reached.

  Answered from the cached entity types (see `entity_types/0`), and the cache matters here: this
  is read on every client handshake.
  """
  @spec exists?() :: boolean
  def exists?, do: facts().entity_types != []

  @doc """
  Returns whether the calling process may not read the data model (see `ensure_released!/0`).
  """
  @spec held?() :: boolean
  def held? do
    case :persistent_term.get(@hold_key, nil) do
      nil -> false
      _hold -> not compiler?()
    end
  end

  @doc """
  Puts the data model under a new hold, replacing any it was under: the code loaded in the VM may
  be ahead of the model the last compile validated, so model state built before is not to be read
  with it, and neither is model state built from it before a compile validates it (see
  `ensure_released!/0`). Live reload holds the model from a save until the runtime has loaded what
  the compile that follows derived from it.
  """
  @spec hold() :: :ok
  def hold do
    :persistent_term.put(@hold_key, System.unique_integer([:positive, :monotonic]))
  end

  @doc """
  Returns the digest of the project's compiled data model together with the term it is the digest
  of, in one read, so that the two describe the same model whatever a compile replaces meanwhile.

  Derived from the cached entity types and global roles (see `entity_types/0` and `roles/0`) on
  the first call, which reads what every one of them declares and costs far more than the writes
  the digest stamps, so the answer is cached beside them. Filling or resetting the cache drops it,
  so a recompiled data model is picked up. Raises while the model is under a hold (see
  `ensure_released!/0`).
  """
  @spec identified() :: {String.t(), %{atom => any}}
  def identified do
    ensure_released!()

    case :persistent_term.get(@digest_key, nil) do
      nil ->
        %{entity_types: entity_types, roles: role_modules} = facts()

        model = from_modules(entity_types, role_modules)
        identified = {digest(model), model}

        :persistent_term.put(@digest_key, identified)

        identified

      identified ->
        identified
    end
  end

  @doc """
  Returns the given key's fields with its options in normal form.

  A key's :when is a list of `{field, {:!=, nil}}` checks, the rows the key covers. It's kept in
  the order the key names the fields, with no check repeated, so two spellings of one condition
  give one term and one model digest. A :when naming a field outside the key keeps that check
  after the key's own ones.
  """
  @spec normalize_unique(list(atom), keyword) :: {list(atom), keyword}
  def normalize_unique(fields, opts) do
    case Keyword.fetch(opts, :when) do
      {:ok, conditions} ->
        positions =
          fields
          |> Enum.with_index()
          |> Map.new()

        normalized =
          conditions
          |> Enum.uniq()
          |> Enum.sort_by(fn {field, _predicate} -> Map.get(positions, field, length(fields)) end)

        {fields, Keyword.put(opts, :when, normalized)}

      :error ->
        {fields, opts}
    end
  end

  @doc """
  Returns the neutral value of the given option - the value whose meaning equals the
  option's absence: false for flag options, nil for value options.

  The removal spelling of the migration update ops: a change setting an option to its
  neutral value removes it from the term.
  """
  @spec neutral_value(atom) :: false | nil
  def neutral_value(key) when key in @flag_opts, do: false

  def neutral_value(_key), do: nil

  @doc """
  Fills the cache of the project's compiled data model with the given entity type modules, global
  role modules and user entity type (nil when none is designated), replacing what it held, and
  drops the term and the digest derived from the previous ones.
  """
  @spec put_facts(list(module), list(module), module | nil) :: :ok
  def put_facts(entity_types, role_modules, user_entity) do
    facts = %{entity_types: entity_types, roles: role_modules, user_entity: user_entity}

    :persistent_term.put(@facts_key, facts)
    :persistent_term.erase(@digest_key)

    :ok
  end

  @doc """
  Releases the data model from the hold it is under, if any (see `hold/0`).
  """
  @spec release() :: :ok
  def release do
    :persistent_term.erase(@hold_key)

    :ok
  end

  @doc false
  @spec reset_caches() :: :ok
  def reset_caches do
    :persistent_term.erase(@facts_key)
    :persistent_term.erase(@digest_key)

    :ok
  end

  @doc """
  Returns the global role modules of the project's compiled data model, sorted by name. Cached
  with the entity types (see `entity_types/0`).
  """
  @spec roles() :: list(module)
  def roles, do: facts().roles

  @doc """
  Returns the entity type module designated as the user entity type of the project's compiled
  data model, or nil when none is designated. Cached with the entity types (see `entity_types/0`).
  """
  @spec user_entity() :: module | nil
  def user_entity, do: facts().user_entity

  @doc """
  Returns the given model term with the given migration ops applied, in order.

  Replaying a history from empty/0 reconstructs the model as it stood at that point,
  which is what lets a migration file be rendered long after the modules it names are
  gone. An op that contradicts the model it is applied to raises - a delete of an entity
  type that is not there, a create of one that already is - and so does an unresolved
  draft op, which has no meaning to replay.

  The given ops are also checked as one migration file: a relationship left pointing at a
  deleted entity type, a user entity type change that leaves the role grants behind, and a
  required attribute or to-one relationship added without a value for its rows to an entity
  type the ops did not create before it, or created rows of since. `validate_filled_adds: false` skips that last check, for a caller
  folding a file piece by piece after folding it whole - a piece cannot tell an entity type
  an earlier piece created from one that predates the file. The other two hold for each
  piece on its own: a piece is applied on its own, and one that deletes a target or changes
  the user entity type without its cleanup would apply in the wrong order. A piece folded
  after one that deletes the role grants has its cleanup applied already, which
  `grants_deleted: true` says. Only the renderer passes it, for the pieces of one file: the
  runs of a dev draft commit apart, so a grant delete in one run never covers a later run.
  """
  @spec fold(%{atom => any}, list(%{atom => any}), keyword) :: %{atom => any}
  def fold(model, ops, opts \\ []) do
    {created_targets, folded} =
      Enum.map_reduce(ops, model, fn op, acc ->
        next_model = apply_op(op, acc)

        {created_target(op, next_model), next_model}
      end)

    deleted_types =
      for %{op: :delete_entity_type, entity_type: entity_type} <- ops, do: entity_type

    validate_deleted_targets!(folded, deleted_types)

    if Keyword.get(opts, :validate_filled_adds, true) do
      ops
      |> Enum.zip(created_targets)
      |> validate_filled_adds!()
    end

    validate_grant_deletes!(model, ops, Keyword.get(opts, :grants_deleted, false))

    folded
  end

  @doc """
  Returns the given model with the given op applied, leaving out the checks `fold/3` makes over a
  whole list of ops, which a single op of a valid file can fail on its own: a delete and the
  cleanup it needs are two ops.
  """
  @spec fold_op(%{atom => any}, %{atom => any}) :: %{atom => any}
  def fold_op(model, op), do: apply_op(op, model)

  defp apply_op(%{op: :add_attribute} = op, model) do
    validate_added_enum_values!(op)
    validate_backfill_value!(op)

    added =
      add_member(model, op.entity_type, :attributes, "attribute", {op.name, op.type, op.opts})

    validate_key_name_free!(model, op.entity_type, "attribute", op.name)

    added
  end

  defp apply_op(%{op: :add_enum_value} = op, model) do
    update_enum_attribute(model, op, fn values, opts ->
      if op.value in values do
        raise_enum_value_exists!(op, op.value)
      end

      {insert_enum_value(values, op), opts}
    end)
  end

  defp apply_op(%{op: :add_relationship} = op, model) do
    member = {op.name, op.type, op.opts}

    validate_unique_relationship!(member, op.entity_type)

    added = add_member(model, op.entity_type, :relationships, "relationship", member)

    validate_key_name_free!(model, op.entity_type, "relationship", op.name)

    added
  end

  defp apply_op(%{op: :add_role} = op, model) do
    add_member(model, op.entity_type, :roles, "role", {op.name, op.opts})
  end

  defp apply_op(%{op: :add_unique} = op, model) do
    entry = fetch_entity!(model, op.entity_type)

    validate_key_shape!(op)
    validate_key_opts!(op)
    Enum.each(op.fields, &validate_key_field!(entry, op, &1))
    validate_key_absent!(entry, op)

    put_in(
      model,
      [:entity_types, op.entity_type, :uniques],
      Enum.sort([normalize_unique(op.fields, op.opts) | entry.uniques])
    )
  end

  defp apply_op(%{op: :create_entity_type} = op, model) do
    validate_absent!(model, op.entity_type)

    entry = %{attributes: [], relationships: [], roles: [], uniques: []}

    put_in(model, [:entity_types, op.entity_type], entry)
  end

  defp apply_op(%{op: :create_role} = op, model) do
    if member?(model.roles, op.role) do
      raise Hologram.CompileError,
        message: "role #{inspect(op.role)} already exists at this point in migration history"
    end

    %{model | roles: normalize_roles([{op.role, op.opts} | model.roles])}
  end

  defp apply_op(%{op: :delete_attribute} = op, model) do
    deleted = delete_member(model, op.entity_type, :attributes, "attribute", op.name)

    validate_no_key!(model, op.entity_type, "attribute", op.name)

    deleted
  end

  defp apply_op(%{op: :delete_entity_type} = op, model) do
    fetch_entity!(model, op.entity_type)

    entity_types = Map.delete(model.entity_types, op.entity_type)

    user_entity_type =
      if model.user_entity_type == op.entity_type, do: nil, else: model.user_entity_type

    %{model | entity_types: entity_types, user_entity_type: user_entity_type}
  end

  defp apply_op(%{op: :delete_enum_value} = op, model) do
    update_enum_attribute(model, op, fn values, opts ->
      if op.value not in values do
        raise_no_enum_value!(op, op.value)
      end

      if opts[:default] == op.value do
        raise Hologram.CompileError,
          message:
            "enum value #{inspect(op.value)} is the default of attribute " <>
              "#{inspect(op.attribute)} on #{inspect(op.entity_type)} - " <>
              "change the default before deleting the value"
      end

      {values -- [op.value], opts}
    end)
  end

  defp apply_op(%{op: :delete_relationship} = op, model) do
    deleted = delete_member(model, op.entity_type, :relationships, "relationship", op.name)

    validate_no_key!(model, op.entity_type, "relationship", op.name)

    deleted
  end

  defp apply_op(%{op: :delete_role, entity_type: _entity_type} = op, model) do
    extended_by = extending_roles(model, op.entity_type, op.name)

    if extended_by != [] do
      raise Hologram.CompileError,
        message:
          "role #{inspect(op.name)} on #{inspect(op.entity_type)} is extended by " <>
            "#{Enum.map_join(Enum.sort(extended_by), ", ", &inspect/1)} - " <>
            "delete or change the extending roles first"
    end

    delete_member(model, op.entity_type, :roles, "role", op.name)
  end

  defp apply_op(%{op: :delete_role, role: _role} = op, model) do
    fetch_role!(model, op.role)

    extended_by =
      for {module, opts} <- model.roles, op.role in List.wrap(opts[:extends]), do: module

    if extended_by != [] do
      raise Hologram.CompileError,
        message:
          "role #{inspect(op.role)} is extended by " <>
            "#{Enum.map_join(Enum.sort(extended_by), ", ", &inspect/1)} - " <>
            "delete or change the extending roles first"
    end

    %{model | roles: Keyword.delete(model.roles, op.role)}
  end

  defp apply_op(%{op: :delete_unique} = op, model) do
    uniques = members!(model, op.entity_type, :uniques)
    keys = Enum.map(uniques, fn {fields, _opts} -> fields end)

    if op.fields not in keys do
      raise Hologram.CompileError,
        message:
          "no such key #{inspect(op.fields)} on #{inspect(op.entity_type)} " <>
            "at this point in migration history#{existing_keys_note(keys, op.fields)}"
    end

    put_in(
      model,
      [:entity_types, op.entity_type, :uniques],
      Enum.reject(uniques, fn {fields, _opts} -> fields == op.fields end)
    )
  end

  # A data op folds to nothing: the model term carries declarations, and deleting rows
  # declares nothing. It rides the history so the file states the deletion it performs.
  defp apply_op(%{op: :delete_role_grants}, model), do: model

  defp apply_op(%{op: :rename_attribute} = op, model) do
    renamed = rename_member(model, op.entity_type, :attributes, "attribute", op.from, op.to)

    validate_key_name_free!(model, op.entity_type, "attribute", op.to)
    validate_key_rename!(model, op, "attribute", :relationships)

    rename_key_field(renamed, op.entity_type, op.from, op.to)
  end

  defp apply_op(%{op: :rename_entity_type} = op, model) do
    entry = fetch_entity!(model, op.from)
    validate_absent!(model, op.to)

    entity_types =
      model.entity_types
      |> Map.delete(op.from)
      |> Map.put(op.to, entry)
      |> Map.new(fn {entity_type, entry} -> {entity_type, retarget(entry, op.from, op.to)} end)

    user_entity_type =
      if model.user_entity_type == op.from, do: op.to, else: model.user_entity_type

    %{model | entity_types: entity_types, user_entity_type: user_entity_type}
  end

  defp apply_op(%{op: :rename_enum_value} = op, model) do
    update_enum_attribute(model, op, &rename_enum_value_member(&1, &2, op))
  end

  defp apply_op(%{op: :rename_relationship} = op, model) do
    renamed = rename_member(model, op.entity_type, :relationships, "relationship", op.from, op.to)

    validate_key_name_free!(model, op.entity_type, "relationship", op.to)
    validate_key_rename!(model, op, "relationship", :attributes)

    rename_key_field(renamed, op.entity_type, op.from, op.to)
  end

  defp apply_op(%{op: :rename_role, entity_type: _entity_type} = op, model) do
    renamed = rename_member(model, op.entity_type, :roles, "role", op.from, op.to)

    roles =
      renamed
      |> members!(op.entity_type, :roles)
      |> Enum.map(&retarget_role_opts(&1, op.from, op.to))

    put_members(renamed, op.entity_type, :roles, roles)
  end

  defp apply_op(%{op: :rename_role, from: _from} = op, model) do
    opts = fetch_role!(model, op.from)

    if member?(model.roles, op.to) do
      raise Hologram.CompileError,
        message: "role #{inspect(op.to)} already exists at this point in migration history"
    end

    roles =
      model.roles
      |> Keyword.delete(op.from)
      |> Keyword.put(op.to, opts)
      |> Enum.map(&retarget_role_opts(&1, op.from, op.to))
      |> Enum.sort()

    %{model | roles: roles}
  end

  defp apply_op(%{op: :reorder_enum_values} = op, model) do
    update_enum_attribute(model, op, fn values, opts ->
      if Enum.sort(op.values) != Enum.sort(values) do
        raise_not_a_permutation!(op, values)
      end

      {op.values, opts}
    end)
  end

  defp apply_op(%{op: :resolve!} = op, _model) do
    raise Hologram.CompileError,
      message:
        "unresolved resolve! op at line #{op.line} - " <>
          "a draft migration is resolved by hand before it can be replayed"
  end

  defp apply_op(%{op: :set_user_entity_type, entity_type: nil}, model) do
    %{model | user_entity_type: nil}
  end

  # Setting the user entity type to the one already set is a plain re-set rather than an error: a
  # question resolved as a rename retargets the user entity type while folding, which can make
  # the file's own set_user_entity_type op redundant by the time it applies - refusing there would
  # refuse a file the generator wrote.
  defp apply_op(%{op: :set_user_entity_type} = op, model) do
    fetch_entity!(model, op.entity_type)

    %{model | user_entity_type: op.entity_type}
  end

  defp apply_op(%{op: :update_attribute} = op, model) do
    update_member(
      model,
      op.entity_type,
      :attributes,
      "attribute",
      op.name,
      &update_attribute_member(&1, op)
    )
  end

  defp apply_op(%{op: :update_relationship} = op, model) do
    update_member(model, op.entity_type, :relationships, "relationship", op.name, fn
      {name, type, opts} ->
        new_type = Keyword.get(op.changes, :type, type)
        new_opts = Keyword.merge(opts, Keyword.delete(op.changes, :type))
        member = {name, new_type, normalize_opts(new_opts)}

        validate_unique_relationship!(member, op.entity_type)
        validate_key_relationship!(model, op.entity_type, member)

        member
    end)
  end

  defp apply_op(%{op: :update_role, entity_type: _entity_type} = op, model) do
    update_member(model, op.entity_type, :roles, "role", op.name, fn {name, opts} ->
      {name, normalize_opts(Keyword.merge(opts, op.changes))}
    end)
  end

  defp apply_op(%{op: :update_role, role: _role} = op, model) do
    opts = fetch_role!(model, op.role)
    new_opts = Keyword.merge(opts, op.changes)

    %{model | roles: normalize_roles(Keyword.put(model.roles, op.role, new_opts))}
  end

  defp add_member(model, entity_type, list_key, kind, member) do
    name = elem(member, 0)
    members = members!(model, entity_type, list_key)

    if member?(members, name) do
      raise_member_exists!(kind, name, entity_type)
    end

    put_members(model, entity_type, list_key, [normalize_member(member) | members])
  end

  # The compile, or a task it started: a task's callers name the process that started it, and the
  # tasks that one started in turn.
  defp compiler? do
    case :persistent_term.get(@compiler_key, nil) do
      nil -> false
      pid -> pid == self() or pid in Process.get(:"$callers", [])
    end
  end

  defp delete_member(model, entity_type, list_key, kind, name) do
    members = members!(model, entity_type, list_key)

    if not member?(members, name) do
      raise_no_member!(kind, name, entity_type)
    end

    put_members(model, entity_type, list_key, Enum.reject(members, &(elem(&1, 0) == name)))
  end

  # What the entity type does hold, for the op that named a key it does not: the same fields
  # in the order the key keeps them, or its keys - one a rename earlier in the file respelled
  # is among them.
  defp existing_keys_note([], _fields), do: ""

  defp existing_keys_note(keys, fields) do
    sorted_fields = if is_list(fields) and not List.improper?(fields), do: Enum.sort(fields)

    case Enum.find(keys, &(Enum.sort(&1) == sorted_fields)) do
      nil -> " - its keys are: #{Enum.map_join(keys, ", ", &inspect/1)}"
      key -> " - the key over these fields is #{inspect(key)}"
    end
  end

  defp extending_roles(model, entity_type, name) do
    for {role_name, opts} <- members!(model, entity_type, :roles),
        role_name != name,
        name in List.wrap(opts[:extends]),
        do: role_name
  end

  defp facts do
    ensure_released!()

    case :persistent_term.get(@facts_key, nil) do
      nil ->
        load_facts()

        :persistent_term.get(@facts_key)

      facts ->
        facts
    end
  end

  defp fetch_entity!(model, entity_type) do
    case Map.fetch(model.entity_types, entity_type) do
      {:ok, entry} ->
        entry

      :error ->
        raise Hologram.CompileError,
          message:
            "no such entity type #{inspect(entity_type)} at this point in migration history"
    end
  end

  defp describe_enum_values([], _word), do: nil

  defp describe_enum_values([value], word), do: "#{inspect(value)} is #{word}"

  defp describe_enum_values(values, word) do
    "#{Enum.map_join(values, ", ", &inspect/1)} are #{word}"
  end

  defp fetch_role!(model, role) do
    case Keyword.fetch(model.roles, role) do
      {:ok, opts} ->
        opts

      :error ->
        raise Hologram.CompileError,
          message: "no such role #{inspect(role)} at this point in migration history"
    end
  end

  defp insert_enum_value(values, op) do
    before_ref = Keyword.get(op.opts, :before)
    after_ref = Keyword.get(op.opts, :after)

    cond do
      before_ref && after_ref ->
        raise Hologram.CompileError,
          message: "add_enum_value takes at most one of before: and after:"

      before_ref ->
        List.insert_at(values, position_index!(values, before_ref, op), op.value)

      after_ref ->
        List.insert_at(values, position_index!(values, after_ref, op) + 1, op.value)

      true ->
        List.insert_at(values, -1, op.value)
    end
  end

  # Fills the cache from the module info dump, through a PLT that lives only for the read: the
  # running app keeps the three lists, not the info of every module.
  defp load_facts do
    dump_path = Path.join(Reflection.build_dir(), Reflection.module_info_plt_dump_file_name())

    refuse_first_build_read!(dump_path)

    module_info_plt = PLT.start()

    try do
      PLT.load(module_info_plt, dump_path)

      put_facts(
        Reflection.list_entities(module_info_plt),
        Reflection.list_roles(module_info_plt),
        Reflection.user_entity(module_info_plt)
      )
    after
      PLT.stop(module_info_plt)
    end
  end

  defp member?(members, name) do
    Enum.any?(members, &(elem(&1, 0) == name))
  end

  defp members!(model, entity_type, list_key) do
    model
    |> fetch_entity!(entity_type)
    |> Map.fetch!(list_key)
  end

  defp naming_key(model, entity_type, name) do
    model
    |> members!(entity_type, :uniques)
    |> Enum.find_value(fn {fields, _opts} -> if name in fields, do: fields end)
  end

  # Text needs at least 1 character unless it says otherwise (Validator.effective_opts/2), so on a
  # :string with no :length a min_length of 1 spells the default and leaves the term like an absent
  # option.
  defp normalize_member({name, :string, opts}) do
    normalized_opts = normalize_opts(opts)

    if normalized_opts[:min_length] == 1 and not Keyword.has_key?(normalized_opts, :length) do
      {name, :string, Keyword.delete(normalized_opts, :min_length)}
    else
      {name, :string, normalized_opts}
    end
  end

  defp normalize_member({name, type, opts}), do: {name, type, normalize_opts(opts)}

  defp normalize_member({name, opts}), do: {name, normalize_opts(opts)}

  defp normalize_members(members) do
    members
    |> Enum.map(&normalize_member/1)
    |> Enum.sort()
  end

  # Values are normalized before the neutral ones are dropped, so a value whose normal form is
  # neutral (an extends with no targets) leaves the term like an absent option. Of an option given
  # twice the first value counts, as it does for Keyword.get/2.
  defp normalize_opts(opts) do
    opts
    |> Enum.uniq_by(fn {key, _value} -> key end)
    |> Enum.map(fn {key, value} -> {key, normalize_value(key, value)} end)
    |> Enum.reject(fn {key, value} ->
      key in @read_opts or key in @transition_opts or is_nil(value) or
        (value == false and key in @flag_opts)
    end)
    |> Enum.sort()
  end

  # A role's extends takes one role name or a list of them, and a list's order carries no
  # meaning, so the term keeps the targets as a sorted list without repeats - the form a merged
  # declaration already has. No targets is the neutral nil, which the update ops spell for a
  # removed extension.
  defp normalize_value(:extends, targets) do
    sorted_targets =
      targets
      |> List.wrap()
      |> Enum.uniq()
      |> Enum.sort()

    if sorted_targets == [], do: nil, else: sorted_targets
  end

  # A regex carries a compiled pattern that differs from one read of a declaration to the next,
  # so two terms holding one never compare equal - the model keeps what the declaration says
  # instead, which is the pattern and the flags it was written with.
  defp normalize_value(_key, %Regex{} = regex) do
    {:regex, Regex.source(regex), Regex.opts(regex)}
  end

  defp normalize_value(_key, value) do
    value
  end

  defp normalize_roles(roles) do
    roles
    |> Enum.map(&normalize_member/1)
    |> Enum.sort()
  end

  defp position_index!(values, ref, op) do
    case Enum.find_index(values, &(&1 == ref)) do
      nil -> raise_no_enum_value!(op, ref)
      index -> index
    end
  end

  defp prune_values(opts, :enum), do: opts

  defp prune_values(opts, _type), do: Keyword.delete(opts, :values)

  defp put_members(model, entity_type, list_key, members) do
    put_in(model, [:entity_types, entity_type, list_key], Enum.sort(members))
  end

  defp raise_enum_value_exists!(op, value) do
    raise Hologram.CompileError,
      message:
        "enum value #{inspect(value)} already exists on attribute #{inspect(op.attribute)} " <>
          "of #{inspect(op.entity_type)} at this point in migration history"
  end

  defp raise_member_exists!(kind, name, entity_type) do
    raise Hologram.CompileError,
      message:
        "#{kind} #{inspect(name)} already exists on #{inspect(entity_type)} " <>
          "at this point in migration history"
  end

  defp raise_no_enum_value!(op, value) do
    raise Hologram.CompileError,
      message:
        "no such enum value #{inspect(value)} on attribute #{inspect(op.attribute)} " <>
          "of #{inspect(op.entity_type)} at this point in migration history"
  end

  defp raise_no_member!(kind, name, entity_type) do
    raise Hologram.CompileError,
      message:
        "no such #{kind} #{inspect(name)} on #{inspect(entity_type)} " <>
          "at this point in migration history"
  end

  defp raise_not_a_permutation!(op, current_values) do
    missing = current_values -- op.values
    new = op.values -- current_values

    segments =
      [describe_enum_values(missing, "missing"), describe_enum_values(new, "new")]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" and ")

    raise Hologram.CompileError,
      message:
        "reorder_enum_values changes order only - #{segments} - " <>
          "a rename is rename_enum_value, a removal is delete_enum_value, " <>
          "an addition is add_enum_value"
  end

  # The first compile writes the dump once every module is compiled, so code that runs while one is,
  # a module body's, finds none yet. Any other missing dump is left for the read to raise over.
  defp refuse_first_build_read!(dump_path) do
    if Code.can_await_module_compilation?() and File.stat(dump_path) == {:error, :enoent} do
      raise Hologram.CompileError,
        message:
          "this code runs while its module compiles and needs the data model, which isn't built yet - move the code into a function"
    end

    :ok
  end

  # The relationships of the given type in a model whose user entity type is the given one.
  defp relationships(entity_type, user_entity_type) do
    if Reflection.job?(entity_type) do
      Entity.resolve_relationships(entity_type.__declared_relationships__(), user_entity_type)
    else
      entity_type.__relationships__()
    end
  end

  defp rename_enum_value_member(values, opts, op) do
    if op.from not in values do
      raise_no_enum_value!(op, op.from)
    end

    if op.to in values do
      raise_enum_value_exists!(op, op.to)
    end

    renamed = Enum.map(values, fn value -> if value == op.from, do: op.to, else: value end)

    # The retargeting principle one level down: value-referencing options follow the
    # renamed value, so a rename is always one instruction.
    new_opts = if opts[:default] == op.from, do: Keyword.put(opts, :default, op.to), else: opts

    {renamed, new_opts}
  end

  # A key names its fields, in its fields and in its condition, so it follows the rename of one:
  # the index stays, over the same column under its new name.
  defp rename_key_field(model, entity_type, from, to) do
    update_in(model, [:entity_types, entity_type, :uniques], fn keys ->
      keys
      |> Enum.map(fn {fields, opts} ->
        {retarget_targets(fields, from, to), rename_condition_field(opts, from, to)}
      end)
      |> Enum.sort()
    end)
  end

  defp rename_condition_field(opts, from, to) do
    case Keyword.fetch(opts, :when) do
      {:ok, conditions} ->
        renamed =
          Enum.map(conditions, fn
            {^from, predicate} -> {to, predicate}
            condition -> condition
          end)

        Keyword.put(opts, :when, renamed)

      :error ->
        opts
    end
  end

  defp rename_member(model, entity_type, list_key, kind, from, to) do
    members = members!(model, entity_type, list_key)

    if not member?(members, from) do
      raise_no_member!(kind, from, entity_type)
    end

    if member?(members, to) do
      raise_member_exists!(kind, to, entity_type)
    end

    renamed =
      Enum.map(members, fn member ->
        if elem(member, 0) == from, do: put_elem(member, 0, to), else: member
      end)

    put_members(model, entity_type, list_key, renamed)
  end

  # A renamed entity type is still the target of every relationship that pointed at it,
  # so the new name replaces the old one across the whole term.
  defp retarget(entry, from, to) do
    relationships =
      Enum.map(entry.relationships, fn
        {name, ^from, opts} -> {name, to, opts}
        {name, [^from], opts} -> {name, [to], opts}
        relationship -> relationship
      end)

    %{entry | relationships: relationships}
  end

  # The term holds extends as a sorted list, and the renamed target can land anywhere in it, so
  # the retargeted list is normalized again. Keyword.replace/3 keeps the option in place, so the
  # opts stay sorted.
  defp retarget_role_opts({name, opts}, from, to) do
    case Keyword.fetch(opts, :extends) do
      {:ok, targets} ->
        renamed_targets = retarget_targets(targets, from, to)
        retargeted = normalize_value(:extends, renamed_targets)

        {name, Keyword.replace(opts, :extends, retargeted)}

      :error ->
        {name, opts}
    end
  end

  defp retarget_targets(targets, from, to) do
    Enum.map(targets, fn target -> if target == from, do: to, else: target end)
  end

  defp update_attribute_member({name, type, opts}, op) do
    new_type = Keyword.get(op.changes, :type, type)

    validate_values_change!(op, type, new_type)

    new_opts =
      opts
      |> Keyword.merge(Keyword.delete(op.changes, :type))
      |> prune_values(new_type)

    validate_enum_values!(op, new_type, new_opts)

    normalize_member({name, new_type, new_opts})
  end

  defp update_enum_attribute(model, op, fun) do
    update_member(model, op.entity_type, :attributes, "attribute", op.attribute, fn
      {name, type, opts} ->
        if type != :enum do
          raise Hologram.CompileError,
            message:
              "attribute #{inspect(op.attribute)} on #{inspect(op.entity_type)} " <>
                "is not an :enum attribute"
        end

        current_values = Keyword.fetch!(opts, :values)
        {values, new_opts} = fun.(current_values, opts)
        final_opts = Keyword.put(new_opts, :values, values)

        {name, type, normalize_opts(final_opts)}
    end)
  end

  defp update_member(model, entity_type, list_key, kind, name, fun) do
    members = members!(model, entity_type, list_key)

    if not member?(members, name) do
      raise_no_member!(kind, name, entity_type)
    end

    updated =
      Enum.map(members, fn member ->
        if elem(member, 0) == name, do: fun.(member), else: member
      end)

    put_members(model, entity_type, list_key, updated)
  end

  defp target_type([target]), do: target

  defp target_type(target), do: target

  defp validate_absent!(model, entity_type) do
    if Map.has_key?(model.entity_types, entity_type) do
      raise Hologram.CompileError,
        message:
          "entity type #{inspect(entity_type)} already exists at this point in migration history"
    end
  end

  # The same requirement update_attribute enforces when a type becomes :enum, at the other
  # door into an enum attribute - without it the values are missing from the model and the
  # first enum op raises a bare KeyError, naming neither the attribute nor its entity.
  defp validate_added_enum_values!(%{type: :enum} = op) do
    if op.opts[:values] in [nil, []] do
      raise Hologram.CompileError,
        message:
          "adding attribute #{inspect(op.name)} to #{inspect(op.entity_type)} " <>
            "as :enum requires values:"
    end
  end

  defp validate_added_enum_values!(_op), do: :ok

  # A backfill is the value the rows predating the column receive, so nil is not one - it
  # is the absence the backfill exists to fill. Left to run, it reads as a fill to the
  # pre-flight, which then skips the check that would have refused, and the column is
  # tightened over the NULLs it just wrote - a not-null violation from PostgreSQL, mid-apply.
  defp validate_backfill_value!(op) do
    if Keyword.has_key?(op.opts, :backfill) and is_nil(op.opts[:backfill]) do
      raise Hologram.CompileError,
        message:
          "backfill: nil on attribute #{inspect(op.name)} of #{inspect(op.entity_type)} - " <>
            "a backfill is the value existing rows receive, so it needs one - make the " <>
            "attribute optional: true instead, or declare backfill: <value>"
    end
  end

  # Checked on what the ops leave behind rather than op by op, because their order inside
  # one file is free: deleting the entity before its inbound relationship is fine, and the
  # generator emits exactly that.
  #
  # A reference outliving its target is not merely an odd model. Every model a file leaves
  # behind is applied on its own, and the table cannot be dropped while a foreign key still
  # points at it - PostgreSQL refuses the file mid-deploy, in wording of its own. Refusing
  # while folding moves that to where the history is read: before the boot touches
  # anything, and in a message naming the relationship to delete.
  #
  # Scoped to the types this fold deletes, so a model built around one entity type may
  # still name targets it does not carry.
  defp validate_deleted_targets!(model, deleted_types) do
    dangling =
      for {entity_type, entry} <- model.entity_types,
          {name, target, _opts} <- entry.relationships,
          type <- [target_type(target)],
          type in deleted_types,
          not Map.has_key?(model.entity_types, type) do
        "#{inspect(name)} on #{inspect(entity_type)} targets #{inspect(type)}"
      end

    if dangling != [] do
      raise Hologram.CompileError,
        message:
          "relationship targets deleted at this point in migration history - " <>
            "#{Enum.join(Enum.sort(dangling), ", ")} - delete the relationship in the " <>
            "migration that deletes its target, or an earlier one"
    end
  end

  defp validate_enum_values!(op, :enum, opts) do
    if opts[:values] in [nil, []] do
      raise Hologram.CompileError,
        message:
          "changing attribute #{inspect(op.name)} on #{inspect(op.entity_type)} " <>
            "to :enum requires values:"
    end
  end

  defp validate_enum_values!(_op, _type, _opts), do: :ok

  # The rename-vs-replace footgun guard: writing a new value list is never a legal
  # move - the only exception is a type change TO :enum, which must bring the initial
  # values.
  # A required attribute or to-one relationship added to a table that already stands meets the
  # rows that predate it, and leaves them without a value - which the apply refuses once it
  # counts them. The value is the author's to supply: the model cannot carry it, and the
  # database this file will meet is not the one it was generated against, so an empty table
  # today proves nothing about the one that runs it next.
  #
  # Entities the same ops created before the add are exempt - their table is born here,
  # holding nothing. Before the add, by its position: an entity type the ops create and then
  # rename stays created under its new name, and one they rename away leaves its old name to
  # whatever the ops create under it later - an add before that lands on the renamed table
  # and its rows. A create backfill into it ends the exemption, since its rows stand from there
  # on. Each op comes with the type it creates rows of, nil when it creates none.
  #
  # A value is what fills the rows, so the options are read for one rather than for their
  # presence: nil is what every option means by its own absence, and normalization drops it,
  # so default: nil leaves exactly the attribute that was written without a default at all.
  defp validate_filled_adds!(targeted_ops) do
    {unfilled, _created_types} =
      Enum.reduce(targeted_ops, {[], MapSet.new()}, fn {op, created_target},
                                                       {unfilled, created_types} ->
        unfilled = if unfilled?(op, created_types), do: [op | unfilled], else: unfilled

        {unfilled, track_created(op, MapSet.delete(created_types, created_target))}
      end)

    {relationships, attributes} = Enum.split_with(unfilled, &(&1.op == :add_relationship))

    if attributes != [] do
      raise Hologram.CompileError,
        message:
          "required attributes added without a value for existing rows - " <>
            "#{unfilled_names(attributes)} - declare backfill: <value> for a " <>
            "one-time value, default: <value> to give every row one, or optional: true " <>
            "to leave them empty"
    end

    if relationships != [] do
      raise Hologram.CompileError,
        message:
          "required to-one relationships added without a value for existing rows - " <>
            "#{unfilled_names(relationships)} - declare backfill: <entity or id> for a " <>
            "one-time value, or optional: true to leave them empty"
    end
  end

  # A to-many stores no column on the row, so existing rows simply hold none.
  defp filled?(%{op: :add_relationship, type: type}) when is_list(type), do: true

  defp filled?(%{op: :add_relationship} = op) do
    op.opts[:optional] == true or not is_nil(op.opts[:backfill])
  end

  defp filled?(op) do
    op.opts[:optional] == true or not is_nil(op.opts[:default]) or
      not is_nil(op.opts[:backfill])
  end

  # The type a create backfill makes rows of, read in the model right after its op, since an op
  # tightening a relationship doesn't name it. Nil for any other op.
  defp created_target(%{op: kind, entity_type: entity_type, name: name} = op, model)
       when kind in [:add_relationship, :update_relationship] do
    options = if kind == :add_relationship, do: op.opts, else: op.changes

    with %{term: {:create, _pairs}} <- options[:backfill],
         {_name, target, _opts} <-
           List.keyfind(model.entity_types[entity_type].relationships, name, 0) do
      target
    else
      _no_create -> nil
    end
  end

  defp created_target(_op, _model), do: nil

  defp track_created(%{op: :create_entity_type, entity_type: entity_type}, created_types) do
    MapSet.put(created_types, entity_type)
  end

  defp track_created(%{op: :delete_entity_type, entity_type: entity_type}, created_types) do
    MapSet.delete(created_types, entity_type)
  end

  defp track_created(%{op: :rename_entity_type} = op, created_types) do
    rename_created(created_types, op)
  end

  defp track_created(_op, created_types), do: created_types

  defp unfilled?(%{op: kind} = op, created_types)
       when kind in [:add_attribute, :add_relationship] do
    not MapSet.member?(created_types, op.entity_type) and not filled?(op)
  end

  defp unfilled?(_op, _created_types), do: false

  defp unfilled_names(ops) do
    ops
    |> Enum.map(&"#{inspect(&1.name)} on #{inspect(&1.entity_type)}")
    |> Enum.sort()
    |> Enum.join(", ")
  end

  defp rename_created(created_types, op) do
    if MapSet.member?(created_types, op.from) do
      created_types
      |> MapSet.delete(op.from)
      |> MapSet.put(op.to)
    else
      created_types
    end
  end

  # Grants reference the user entity type's rows, so anything that makes those rows no longer
  # the user's leaves the grants describing rows that aren't - a user entity type that changes
  # to another one, one that is removed, and the deletion of the type itself. The file has
  # to say so - the deletion is never inferred, because a reviewer reading the file would not
  # see it.
  #
  # Walks the ops rather than comparing the entering and folded terms: a rename inside the
  # same file changes the user entity type without moving a row, and is exempt for that reason.
  defp validate_grant_deletes!(model, ops, grants_deleted?) do
    deletes_grants? = grants_deleted? or Enum.any?(ops, &(&1.op == :delete_role_grants))

    # The fold is for its raise - the user entity type it threads is scaffolding, not a result.
    _final_user_entity_type =
      Enum.reduce(ops, model.user_entity_type, fn
        %{op: :rename_entity_type} = op, user_entity_type ->
          if user_entity_type == op.from, do: op.to, else: user_entity_type

        %{op: :delete_entity_type} = op, user_entity_type ->
          validate_user_entity_type_delete!(user_entity_type, op.entity_type, deletes_grants?)

          if user_entity_type == op.entity_type, do: nil, else: user_entity_type

        %{op: :set_user_entity_type} = op, user_entity_type ->
          validate_grants_deleted!(user_entity_type, op.entity_type, deletes_grants?)

          op.entity_type

        _op, user_entity_type ->
          user_entity_type
      end)

    :ok
  end

  defp validate_grants_deleted!(user_entity_type, target, _deletes_grants?)
       when user_entity_type in [nil, target],
       do: :ok

  defp validate_grants_deleted!(_user_entity_type, _target, true), do: :ok

  defp validate_grants_deleted!(user_entity_type, nil, _deletes_grants?) do
    raise Hologram.CompileError,
      message:
        "the user entity type is removed, and role grants reference " <>
          "#{inspect(user_entity_type)} rows - add `delete_role_grants()` above it, which " <>
          "empties the role grant store in the same migration"
  end

  defp validate_grants_deleted!(user_entity_type, target, _deletes_grants?) do
    raise Hologram.CompileError,
      message:
        "the user entity type changes from #{inspect(user_entity_type)} to " <>
          "#{inspect(target)}, and role grants reference #{inspect(user_entity_type)} rows - " <>
          "add `delete_role_grants()` above it, which empties the role grant store in " <>
          "the same migration"
  end

  # The declaration refuses these too, so only a hand-written op reaches them: two keys over the
  # same fields in any order would build two indexes refusing the same rows.
  defp validate_key_absent!(entry, op) do
    sorted_fields = Enum.sort(op.fields)

    case Enum.find(entry.uniques, fn {fields, _opts} -> Enum.sort(fields) == sorted_fields end) do
      nil ->
        :ok

      {existing, _opts} ->
        raise Hologram.CompileError,
          message:
            "key #{inspect(existing)} already exists on #{inspect(op.entity_type)} " <>
              "at this point in migration history"
    end
  end

  # A key's index is over columns of the entity's own table: an attribute has one, a to-one
  # has its reference, and a to-many keeps its references in a join table.
  defp validate_key_field!(entry, op, field) do
    relationship = List.keyfind(entry.relationships, field, 0)

    cond do
      member?(entry.attributes, field) and relationship != nil ->
        raise Hologram.CompileError,
          message:
            "key #{inspect(op.fields)} on #{inspect(op.entity_type)} names #{inspect(field)}, " <>
              "which is both an attribute and a relationship at this point in migration " <>
              "history - a key names one field"

      member?(entry.attributes, field) ->
        :ok

      match?({_name, [_target], _opts}, relationship) ->
        raise Hologram.CompileError,
          message:
            "key #{inspect(op.fields)} on #{inspect(op.entity_type)} names #{inspect(field)}, " <>
              "a to-many relationship at this point in migration history - a to-many holds " <>
              "no reference a row could repeat"

      relationship != nil ->
        :ok

      true ->
        raise Hologram.CompileError,
          message:
            "key #{inspect(op.fields)} on #{inspect(op.entity_type)} names #{inspect(field)}, " <>
              "which is not an attribute or a to-one relationship of it at this point in " <>
              "migration history"
    end
  end

  # A key names its fields bare, so the name of one belongs to a single member while the key
  # stands: an attribute and a relationship sharing it would leave the key meaning either.
  # The declaration refuses the shared name outright - a replay meets it only between the
  # ops of a member changing kind, and the diff takes the key away before those. Asked of
  # a name a member is about to take (here), and of a key's own field renamed onto a name
  # the other kind of member holds (see validate_key_rename!/4).
  defp validate_key_name_free!(model, entity_type, kind, name) do
    case naming_key(model, entity_type, name) do
      nil ->
        :ok

      key ->
        raise Hologram.CompileError,
          message:
            "#{kind} #{inspect(name)} on #{inspect(entity_type)} would share its name with " <>
              "a field of key #{inspect(key)} at this point in migration history - delete " <>
              "the key first with `delete_unique #{inspect(key)}`"
    end
  end

  defp validate_key_rename!(model, op, kind, other_list_key) do
    key = naming_key(model, op.entity_type, op.from)
    other_members = members!(model, op.entity_type, other_list_key)

    if key != nil and member?(other_members, op.to) do
      raise Hologram.CompileError,
        message:
          "#{kind} #{inspect(op.from)} on #{inspect(op.entity_type)} is named by key " <>
            "#{inspect(key)}, and the name #{inspect(op.to)} is taken by another member " <>
            "at this point in migration history - delete the key first with " <>
            "`delete_unique #{inspect(key)}`"
    end

    :ok
  end

  # A to-one that becomes a to-many loses the reference column a key over it indexes.
  defp validate_key_relationship!(model, entity_type, {name, [_target], _opts}) do
    case naming_key(model, entity_type, name) do
      nil ->
        :ok

      key ->
        raise Hologram.CompileError,
          message:
            "relationship #{inspect(name)} on #{inspect(entity_type)} becomes to-many, and " <>
              "key #{inspect(key)} names it at this point in migration history - a to-many " <>
              "holds no reference a row could repeat - delete the key first with " <>
              "`delete_unique #{inspect(key)}`"
    end
  end

  defp validate_key_relationship!(_model, _entity_type, _member), do: :ok

  # The declaration's own bounds: a one-field key is spelled unique: true on the field, and
  # an index holds 32 columns at most.
  defp validate_key_shape!(op) do
    valid? =
      is_list(op.fields) and not List.improper?(op.fields) and
        Enum.all?(op.fields, &is_atom/1) and length(op.fields) in 2..32 and
        Enum.uniq(op.fields) == op.fields

    if not valid? do
      raise Hologram.CompileError,
        message:
          "invalid key #{inspect(op.fields)} on #{inspect(op.entity_type)} - " <>
            "a key is a list of 2 to 32 distinct field names"
    end
  end

  # Only a hand-written op reaches these, since the declaration and the migration DSL lower a
  # condition themselves. An op's fields can come from a call, so a check on a field outside the
  # key is known only here.
  defp validate_key_opts!(op) do
    conditions = valid_key_conditions(op.opts)

    if conditions == :error do
      raise Hologram.CompileError,
        message:
          "invalid options #{inspect(op.opts)} of key #{inspect(op.fields)} on " <>
            "#{inspect(op.entity_type)} - a key takes only when:, a list of " <>
            "{field, {:!=, nil}} checks"
    end

    case Enum.find(conditions, fn {field, _predicate} -> field not in op.fields end) do
      nil ->
        :ok

      {field, _predicate} ->
        raise Hologram.CompileError,
          message:
            "key #{inspect(op.fields)} on #{inspect(op.entity_type)} has a condition on " <>
              "#{inspect(field)}, which is not a field of the key - a key's condition takes " <>
              "only != nil checks on the key's own fields"
    end
  end

  defp valid_key_conditions([]), do: []

  defp valid_key_conditions(when: [_condition | _rest] = conditions) do
    valid? =
      not List.improper?(conditions) and
        Enum.all?(conditions, &match?({field, {:!=, nil}} when is_atom(field), &1))

    if valid?, do: conditions, else: :error
  end

  defp valid_key_conditions(_opts), do: :error

  # A key cannot outlive a field it names, and dropping it with the field would loosen what
  # the rows may repeat without the file saying so - the same reason a user entity type change
  # has to carry its own delete_role_grants line.
  defp validate_no_key!(model, entity_type, kind, name) do
    case naming_key(model, entity_type, name) do
      nil ->
        :ok

      key ->
        raise Hologram.CompileError,
          message:
            "#{kind} #{inspect(name)} on #{inspect(entity_type)} is named by key " <>
              "#{inspect(key)} at this point in migration history - delete the key first " <>
              "with `delete_unique #{inspect(key)}`"
    end
  end

  # The declaration refuses a unique to-many, so only a hand-written op reaches this - a unique
  # index is over the reference a to-one stores on its row, and a to-many stores none there.
  defp validate_unique_relationship!({name, [_target], opts}, entity_type) do
    if Keyword.get(opts, :unique) == true do
      raise Hologram.CompileError,
        message:
          "unique relationship #{inspect(name)} on #{inspect(entity_type)} is to-many at this " <>
            "point in migration history - unique applies to a to-one relationship, and a " <>
            "to-many holds no reference to repeat"
    end

    :ok
  end

  defp validate_unique_relationship!(_member, _entity_type), do: :ok

  defp validate_user_entity_type_delete!(user_entity_type, entity, _deletes_grants?)
       when user_entity_type != entity,
       do: :ok

  defp validate_user_entity_type_delete!(_user_entity_type, _entity, true), do: :ok

  defp validate_user_entity_type_delete!(user_entity_type, _entity, _deletes_grants?) do
    raise Hologram.CompileError,
      message:
        "the designated user entity type #{inspect(user_entity_type)} is deleted, and role " <>
          "grants reference #{inspect(user_entity_type)} rows - add `delete_role_grants()` " <>
          "above it, which empties the role grant store in the same migration"
  end

  defp validate_values_change!(op, old_type, new_type) do
    becoming_enum? = old_type != :enum and new_type == :enum

    if Keyword.has_key?(op.changes, :values) and not becoming_enum? do
      raise Hologram.CompileError,
        message:
          "enum values change through add_enum_value, rename_enum_value, " <>
            "delete_enum_value, or reorder_enum_values - update_attribute never " <>
            "carries values:"
    end
  end
end
