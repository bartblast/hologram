defmodule Hologram.Sync.Lens.OldTerm do
  @moduledoc false

  # The query of a tab served through a lens (see `Hologram.Sync.Lens`), read back from its key. The
  # key spells the whole normalized term in the tab's names (see `Hologram.Sync.Carry.spell_query/1`),
  # so a query over members only the tab's model has can be answered though no code of this build can
  # make it.
  #
  # A key comes from a client, which can write any. So no atom is made of it: a type, a member or an
  # enum value is found among the ones the lens gives the tab, and an operator among the ones there
  # are. A key is read only when the term spells back to it.
  #
  # Enum values, booleans, dates and times are all spelled as strings, so a value is read by the type
  # of the field it's compared with. That makes the walk carry the current types of the rows in scope,
  # as `Hologram.Sync.Lens.Term` does, nearest first: the row the clauses are about, then each row
  # above it.
  #
  # The term is then put in the current names, and one comparing or sorting by an enum attribute the
  # tab has other values of, or has in another order, in the current values that mean the same. Which
  # terms the tab and the current model mean the same by is `Hologram.Sync.Lens.Term`'s to say, so the
  # rest of the term is put back in the tab's names by it, and has to come back as it was.

  alias Hologram.Auth.RoleGrant
  alias Hologram.Component.Derived.QueryCheck
  alias Hologram.DB.Codec
  alias Hologram.Entity
  alias Hologram.Entity.Derived
  alias Hologram.Entity.Model
  alias Hologram.Entity.Validator
  alias Hologram.MisuseError
  alias Hologram.Query
  alias Hologram.Query.Stage
  alias Hologram.Sync.Carry
  alias Hologram.Sync.Lens

  @cardinalities %{"count" => :count, "one" => :one, "set" => :set}

  @directions %{"asc" => :asc, "desc" => :desc}

  @equality_operators [:!=, :==]

  # How deep lists and objects go in a key that's read. No app nests a query this far, and spelling a
  # term takes time by its depth times its length.
  @max_depth 100

  @membership_operators [:in, :not_in]

  @new Lens.new_since()

  @orderable_types [:date, :datetime, :enum, :float, :integer, :string, :time]

  @ordering_operators [:<, :<=, :>, :>=]

  @quantifiers %{"all" => :all, "any" => :any, "none" => :none}

  @search_operators [:contains, :contains_exact, :starts_with, :starts_with_exact]

  @operators Map.new(
               @equality_operators ++
                 @membership_operators ++ @ordering_operators ++ @search_operators,
               &{Atom.to_string(&1), &1}
             )

  @widenings [{:float, :integer}, {:integer, :float}]

  # What a name in the term is read as. The name is the tab's, and so are the values of an enum, but
  # for a derived one, whose values code declares. A name is `replaced?` when it's of a member given
  # to the tab, or read on a row such a member leads to. Any other one has a `current` name too, and
  # the `member` is what it ends at: the current type of the row, with its field's current name.
  @typep field :: %{
           current: Query.name() | nil,
           kind: :attribute | :derived | :given | :reference,
           member: {module, atom} | nil,
           name: Query.name(),
           opts: keyword,
           replaced?: boolean,
           type: atom
         }

  # What a name leading to related rows is, by the tab's name, with the current type of the rows. One
  # given to the tab has no current name.
  @typep hop :: %{
           current: atom | nil,
           kind: :derived | :inverse | :relationship,
           many?: boolean,
           name: atom,
           replaced?: boolean,
           target: module
         }

  # A clause, a list of them or a term in three forms. The last one is the current one, to be read. The
  # others are what's checked of it, in the tab's names and in the current ones: in place of a
  # comparison made of other values than the tab's, they test the field for nil, which says its name
  # alone, and they leave out a sort by such a field.
  @typep forms(form) :: {form, form, form}

  @doc """
  Returns the normalized query term with the given key, in the names of the tab the given lens serves,
  or `:error` for a key no query of the tab's can have. The lens has to be resolved (see
  `Hologram.Sync.Lens.resolve/2`).

  Every type, member and role the term names is one the tab's model has, and a member is one the tab
  can read: an attribute server-only for it, or turned server-only since, isn't. A type or a target of
  a relationship deleted since is refused too.

  An inverse or a derived field is the one the current code declares under the name, since the
  migration history records neither. An inverse is refused when the relationship it reverses now is
  new to the tab or was reshaped since.

  A query nested deeper than any written one is refused, whoever spelled it.

  A clause reading a member given to the tab (see `Hologram.Sync.Lens.given/2`), or reading a row
  through one, is held to what `Hologram.Query.Stage.filter/2` holds an app's query to, by the
  member's definition in the tab's model. Two enum attributes have their values compared only when
  both are given. Any other clause has its operator and values read but not judged, since the stage
  can judge it once it's in the current names.

  A value an enum attribute no longer has is left a string, unless the attribute is given to the tab
  with its old values. It's spelled the same.
  """
  @spec read(Lens.t(), String.t()) :: {:ok, Query.t()} | :error
  def read(lens, key) do
    term = old_set(lens, parse(key))

    if Carry.spell_query(term) == key, do: {:ok, term}, else: :error
  catch
    :unreadable -> :error
  end

  @doc """
  Returns the given term, one `read/2` returned for the given lens, as the normalized term of the
  current model that means the same rows to the tab, or `:error` when there's none.

  When values added to an enum since go out as an older one, a clause on that one is on all of them.
  When its values were put in another order too, or instead, a clause with `<`, `<=`, `>` or `>=` is
  on the values that come before or after the given one in the tab's order, and a sort goes by that
  order (see `t:Hologram.Query.ranked/0`).

  No row has a value deleted since, so a clause looking for one matches none. The place such a value
  had in the order is known only for an enum put in another order since. For any other, a clause with
  `<`, `<=`, `>` or `>=` on it is refused.

  The rest of the term is refused when `Hologram.Sync.Lens.Term.to_old/2` refuses it, when no query an
  app writes can have it, or when it names a server-only attribute. A term naming a member given to
  the tab is refused too.
  """
  @spec to_current(Lens.t(), Query.t()) :: {:ok, Query.t()} | :error
  def to_current(lens, old_term) do
    {checked_old_term, checked_term, current_term} = current_term(lens, old_term)

    if Lens.Term.to_old(lens, checked_term) == {:ok, checked_old_term} and
         QueryCheck.server_only_refusal(checked_term) == nil,
       do: {:ok, Stage.normalize(current_term)},
       else: :error
  rescue
    _error in MisuseError -> :error
  catch
    :unreadable -> :error
  end

  # Two fields compare when they have the same type, or when one widens to the other, and never a
  # field with itself.
  defp check_compared(%{name: name}, %{name: name}), do: refuse()

  defp check_compared(field, other) do
    same_type? = field.type == other.type or {field.type, other.type} in @widenings

    if not same_type? or other_values?(field, other), do: refuse()
  end

  defp check_operator(field, operator) when operator in @ordering_operators do
    if field.type not in @orderable_types or derived_string?(field), do: refuse()
  end

  defp check_operator(field, operator) when operator in @search_operators do
    if field.type != :string or derived_string?(field), do: refuse()
  end

  defp check_operator(_field, _operator), do: :ok

  # Any field is tested for nil, also one that never holds it, but nil has no order and no text.
  defp check_value(_field, operator, nil) do
    if operator not in @equality_operators and operator not in @membership_operators, do: refuse()
  end

  defp check_value(field, _operator, value) do
    if not value_fits?(field, value), do: refuse()
  end

  @spec current_clause(Lens.t(), Query.clause(), nonempty_list(module)) :: forms(Query.clause())
  defp current_clause(lens, {:or, alternatives}, scope) do
    {checked_old, checked, current} =
      alternatives
      |> Enum.map(&current_clauses(lens, &1, scope))
      |> unzip_forms()

    {{:or, checked_old}, {:or, checked}, {:or, current}}
  end

  defp current_clause(lens, {quantifier, {old_source, old_clauses}}, scope) do
    source = old_source(lens, spelled_name(old_source), scope)

    if source.replaced?, do: refuse()

    {checked_old, checked, current} =
      current_clauses(lens, old_clauses, [source.target | scope])

    {{quantifier, {old_source, checked_old}}, {quantifier, {source.current, checked}},
     {quantifier, {source.current, current}}}
  end

  defp current_clause(lens, {old_name, operator, {:attribute, other_name}} = old_clause, scope) do
    field = current_field(lens, old_name, scope)
    other = current_field(lens, other_name, scope)
    clause = {field.current, operator, {:attribute, other.current}}

    {old_clause, clause, clause}
  end

  defp current_clause(lens, {old_name, operator, operand} = old_clause, scope) do
    field = current_field(lens, old_name, scope)

    if field.kind == :attribute and field.type == :enum do
      enum_clause(lens, field, operator, operand)
    else
      clause = {field.current, operator, operand}

      {old_clause, clause, clause}
    end
  end

  @spec current_clauses(Lens.t(), list(Query.clause()), nonempty_list(module)) ::
          forms(list(Query.clause()))
  defp current_clauses(lens, old_clauses, scope) do
    old_clauses
    |> Enum.map(&current_clause(lens, &1, scope))
    |> unzip_forms()
  end

  defp current_field(lens, old_name, scope) do
    field = old_name(lens, spelled_name(old_name), scope)

    if field.replaced?, do: refuse(), else: field
  end

  defp current_include(lens, entity_type, old_include) do
    old_include
    |> Enum.map(fn
      {name, nil} ->
        {{name, nil}, {name, nil}, {name, nil}}

      {old_name, old_sub_term} ->
        hop = hop(lens, entity_type, spelled_name(old_name))

        if hop.replaced?, do: refuse()

        {checked_old, checked, current} = current_term(lens, old_sub_term)

        {{old_name, checked_old}, {hop.current, checked}, {hop.current, current}}
    end)
    |> unzip_forms()
  end

  defp current_sort(lens, entity_type, old_sort) do
    entries =
      Enum.map(old_sort, fn {old_name, direction} = old_entry ->
        field = current_field(lens, old_name, [entity_type])

        {old_entry, {sort_key(lens, field), direction}}
      end)

    {checked_old, checked} =
      entries
      |> Enum.reject(fn {_old_entry, {key, _direction}} -> is_tuple(key) end)
      |> Enum.unzip()

    {checked_old, checked, Enum.map(entries, fn {_old_entry, entry} -> entry end)}
  end

  # What's checked is built by the stages an app's query is, so they judge it. A query can't write an
  # include with clauses of its own, but the stages judge those as they do a term's.
  @spec current_term(Lens.t(), Query.t()) :: forms(Query.t())
  defp current_term(lens, old_term) do
    entity_type = current_type(lens, Codec.encode_enum_value(old_term.entity))

    {checked_old_filter, checked_filter, filter} =
      current_clauses(lens, old_term.filter, [entity_type])

    {checked_old_include, checked_include, include} =
      current_include(lens, entity_type, old_term.include)

    {checked_old_sort, checked_sort, sort} = current_sort(lens, entity_type, old_term.sort)

    staged_term =
      entity_type
      |> Stage.filter(predicates(checked_filter))
      |> Stage.sort(checked_sort)

    {
      %{
        old_term
        | filter: checked_old_filter,
          include: Map.new(checked_old_include),
          sort: checked_old_sort
      },
      %{
        old_term
        | entity: entity_type,
          filter: staged_term.filter,
          include: Map.new(checked_include),
          sort: staged_term.sort
      },
      %{
        old_term
        | entity: entity_type,
          filter: filter,
          include: Map.new(include),
          sort: sort
      }
    }
  end

  # The current type the tab calls by the given label, when the tab has it.
  defp current_type(lens, label) when is_binary(label) do
    Lens.current_type(lens, label) || refuse()
  end

  defp current_type(_lens, _label), do: refuse()

  # The value of the given enum attribute the tab calls by the given name. A grant's role can be one of
  # several, and then the term is refused, whichever of them this is.
  defp current_value(_lens, _member, nil), do: nil

  defp current_value(lens, {RoleGrant, :entity_type}, old_type),
    do: current_type(lens, Codec.encode_enum_value(old_type))

  defp current_value(lens, {RoleGrant, :role}, old_role) do
    {role, _old_role} =
      lens
      |> grant_roles()
      |> List.keyfind!(old_role, 1)

    role
  end

  defp current_value(lens, {entity_type, name}, old_value),
    do: Lens.current_enum_value(lens, entity_type, name, old_value)

  # A field computed from others, under a name the tab can't have for anything else.
  defp derived_field(lens, entity_type, name) do
    with {old_name, type, opts} <- find_definition(entity_type.__derived__(), name),
         true <- Derived.value_field?(entity_type, old_name),
         false <- Lens.old_name?(lens, entity_type, old_name) do
      %{
        current: old_name,
        kind: :derived,
        member: {entity_type, old_name},
        name: old_name,
        opts: opts,
        replaced?: false,
        type: type
      }
    else
      _other -> nil
    end
  end

  defp derived_hop(lens, entity_type, name) do
    with {old_name, type, _opts} <- find_definition(entity_type.__derived__(), name),
         false <- Derived.value_field?(entity_type, old_name),
         false <- Lens.old_name?(lens, entity_type, old_name) do
      %{
        current: old_name,
        kind: :derived,
        many?: is_list(type),
        name: old_name,
        replaced?: false,
        target: Derived.related_type(entity_type, old_name)
      }
    else
      _other -> nil
    end
  end

  # A computed string has neither the sort key nor the search forms stored with a string.
  defp derived_string?(field), do: field.kind == :derived and field.type == :string

  # A clause comparing the given enum attribute with a value, or with several. Each is looked up once,
  # since a client can repeat one as often as a key has room for.
  @spec enum_clause(Lens.t(), field, atom, any) :: forms(Query.clause())
  defp enum_clause(lens, field, operator, spelled_operand) do
    {entity_type, name} = field.member

    operand =
      if is_list(spelled_operand), do: Enum.uniq(spelled_operand), else: spelled_operand

    old_values = operand_values(operand)

    if Enum.any?(old_values, &is_number/1), do: refuse()

    cond do
      operator in @ordering_operators and other_order?(lens, field) ->
        replaced_clause(field, :in, ordered_values(lens, field, operator, operand))

      equality?(operator) and operand != nil and
          Lens.shared_enum_names?(lens, entity_type, name) ->
        current_values = equal_values(lens, field, old_values)

        replaced_clause(field, membership_operator(operator), current_values)

      true ->
        renamed_enum_clause(lens, field, operator, operand)
    end
  end

  # The current values the tab calls by one of the given ones, with nil when it's among them.
  defp equal_values(lens, %{member: {entity_type, name}}, old_values) do
    current_values =
      for {old_value, values} <- Lens.old_enum_order(lens, entity_type, name),
          old_value in old_values,
          value <- values,
          do: value

    if nil in old_values, do: [nil | current_values], else: current_values
  end

  defp equality?(operator),
    do: operator in @equality_operators or operator in @membership_operators

  # The field of the row of the given entity type that the tab calls by the given name.
  @spec field(Lens.t(), module, any) :: field
  defp field(lens, entity_type, name) when is_binary(name) do
    given_field(lens, entity_type, name) || stored_field(lens, entity_type, name) ||
      reference_field(lens, entity_type, name) || derived_field(lens, entity_type, name) ||
      refuse()
  end

  defp field(_lens, _entity_type, _name), do: refuse()

  defp find_definition(definitions, name) do
    Enum.find(definitions, fn {definition_name, _type, _opts} ->
      Atom.to_string(definition_name) == name
    end)
  end

  # A to-one is compared as its reference, and a to-many isn't compared.
  defp given_field(lens, entity_type, name) do
    lens
    |> Lens.given(entity_type)
    |> Enum.find_value(fn {old_name, given} ->
      key = Lens.given_key(old_name, given)

      if not is_list(given.type) and spelled?(key, name), do: given_field(key, given)
    end)
  end

  defp given_field(key, %{kind: :attribute} = given),
    do: %{
      current: nil,
      kind: :given,
      member: nil,
      name: key,
      opts: given.opts,
      replaced?: true,
      type: given.type
    }

  defp given_field(key, %{kind: :relationship}),
    do: %{
      current: nil,
      kind: :reference,
      member: nil,
      name: key,
      opts: [],
      replaced?: true,
      type: :id
    }

  defp given_hop(lens, entity_type, name) do
    lens
    |> Lens.given(entity_type)
    |> Enum.find_value(fn {old_name, given} ->
      if given.kind == :relationship and spelled?(old_name, name) do
        [old_target] = List.wrap(given.type)

        %{
          current: nil,
          kind: :relationship,
          many?: is_list(given.type),
          name: old_name,
          replaced?: true,
          target: current_type(lens, Codec.encode_enum_value(old_target))
        }
      end
    end)
  end

  # Every role the current model declares, on an entity type or globally, with the tab's name for it.
  defp grant_roles(lens) do
    entity_roles =
      for entity_type <- Model.entity_types(), {name, _opts} <- entity_type.__roles__() do
        {name, Lens.old_role(lens, entity_type, name)}
      end

    entity_roles ++ Enum.map(Model.roles(), &{&1, Lens.old_global_role(lens, &1)})
  end

  # The rows the tab calls by the given name, related to a row of the given entity type.
  @spec hop(Lens.t(), module, any) :: hop
  defp hop(lens, entity_type, name) when is_binary(name) do
    hop =
      given_hop(lens, entity_type, name) || relationship_hop(lens, entity_type, name) ||
        inverse_hop(lens, entity_type, name) || derived_hop(lens, entity_type, name) || refuse()

    # A derived field can hold rows of a type new since.
    if Lens.old_type(lens, hop.target) == @new, do: refuse(), else: hop
  end

  defp hop(_lens, _entity_type, _name), do: refuse()

  defp inverse_hop(lens, entity_type, name) do
    with {old_name, _type, _opts} <-
           find_definition(entity_type.__inverse_relationships__(), name),
         inverse = Entity.inverse_relationship(entity_type, old_name),
         false <- Lens.old_relationship(lens, inverse.target, inverse.forward) == @new,
         false <- Lens.old_name?(lens, entity_type, old_name) do
      %{
        current: old_name,
        kind: :inverse,
        many?: inverse.to_many?,
        name: old_name,
        replaced?: false,
        target: inverse.target
      }
    else
      _other -> nil
    end
  end

  defp known(known, name) when is_map_key(known, name), do: Map.fetch!(known, name)

  defp known(_known, _name), do: refuse()

  defp membership_operator(operator) when operator in [:==, :in], do: :in

  defp membership_operator(operator) when operator in [:!=, :not_in], do: :not_in

  defp old_bound(nil), do: nil

  defp old_bound(bound) when is_integer(bound) and bound >= 0, do: bound

  defp old_bound(_bound), do: refuse()

  defp old_clause(lens, %{"or" => [_first, _second | _others] = alternatives}, scope) do
    {:or,
     Enum.map(alternatives, fn alternative ->
       if alternative == [], do: refuse(), else: old_clauses(lens, alternative, scope)
     end)}
  end

  defp old_clause(
         lens,
         %{"filter" => clauses, "quantifier" => quantifier, "source" => source},
         scope
       ) do
    old_quantifier = known(@quantifiers, quantifier)
    old_source = old_source(lens, source, scope)

    # All over no condition says nothing, so no query has it.
    if old_quantifier == :all and clauses == [], do: refuse()

    {old_quantifier, {old_source.name, old_clauses(lens, clauses, [old_source.target | scope])}}
  end

  defp old_clause(lens, [name, operator, %{"attribute" => other_name}], scope) do
    field = old_name(lens, name, scope)
    old_operator = known(@operators, operator)
    other = old_name(lens, other_name, scope)

    if old_operator in @membership_operators, do: refuse()

    if field.replaced? or other.replaced? do
      check_operator(field, old_operator)
      check_operator(other, old_operator)
      check_compared(field, other)
    end

    {field.name, old_operator, {:attribute, other.name}}
  end

  defp old_clause(lens, [name, operator, operand], scope) do
    field = old_name(lens, name, scope)
    old_operator = known(@operators, operator)
    old_operand = old_operand(field, old_operator, operand)

    if field.replaced? do
      check_operator(field, old_operator)

      old_operand
      |> operand_values()
      |> Enum.each(&check_value(field, old_operator, &1))
    end

    {field.name, old_operator, old_operand}
  end

  defp old_clause(_lens, _clause, _scope), do: refuse()

  defp old_clauses(lens, clauses, scope) when is_list(clauses) do
    Enum.map(clauses, &old_clause(lens, &1, scope))
  end

  defp old_clauses(_lens, _clauses, _scope), do: refuse()

  defp old_include(lens, entity_type, include) when is_map(include) do
    Map.new(include, fn
      {name, nil} ->
        field = derived_field(lens, entity_type, name) || refuse()

        {field.name, nil}

      {name, sub_term} ->
        hop = hop(lens, entity_type, name)

        {hop.name, old_sub_term(lens, hop, sub_term)}
    end)
  end

  defp old_include(_lens, _entity_type, _include), do: refuse()

  # The field a clause names, under the name as the term has it: one of the row the clause is about, or
  # of a row above, past the to-ones a path follows.
  @spec old_name(Lens.t(), any, nonempty_list(module)) :: field
  defp old_name(lens, %{"name" => name, "outer" => levels}, scope) do
    field = old_path(lens, name, row_above(scope, levels))

    %{field | current: {:outer, levels, field.current}, name: {:outer, levels, field.name}}
  end

  defp old_name(lens, name, [entity_type | _rows_above]), do: old_path(lens, name, entity_type)

  defp old_operand(field, operator, [_value | _values] = values)
       when operator in @membership_operators,
       do: Enum.map(values, &old_value(field, &1))

  defp old_operand(field, operator, value)
       when operator not in @membership_operators and not is_list(value),
       do: old_value(field, value)

  defp old_operand(_field, _operator, _operand), do: refuse()

  defp old_opts(lens, entity_type, name, :enum, opts) do
    values = old_values(lens, entity_type, name, Keyword.fetch!(opts, :values))

    [values: Enum.reject(values, &(&1 == @new))]
  end

  defp old_opts(_lens, _entity_type, _name, _type, opts), do: opts

  defp old_path(lens, [_first, _second | _names] = path, entity_type) do
    {hop_names, [name]} = Enum.split(path, -1)

    {hops, target} =
      Enum.map_reduce(hop_names, entity_type, fn hop_name, owner_type ->
        hop = hop(lens, owner_type, hop_name)

        if hop.kind != :relationship or hop.many?, do: refuse()

        {hop, hop.target}
      end)

    field = field(lens, target, name)
    steps = Enum.concat(hops, [field])

    %{
      field
      | current: Enum.map(steps, & &1.current),
        name: Enum.map(steps, & &1.name),
        replaced?: Enum.any?(steps, & &1.replaced?)
    }
  end

  defp old_path(lens, name, entity_type), do: field(lens, entity_type, name)

  # A term of its own rows, which a normalized one orders down to the id, unless it only counts them.
  defp old_set(lens, spelled_term) do
    term = old_term(lens, spelled_term)

    ordered? =
      if term.cardinality == :count,
        do: term.sort == [],
        else: List.keymember?(term.sort, :id, 0)

    if ordered?, do: term, else: refuse()
  end

  # Rows are sorted by values with a sort key, which a reference and a computed string don't have.
  defp old_sort(lens, entity_type, entries) when is_list(entries) do
    Enum.map(entries, fn
      [name, direction] ->
        field = field(lens, entity_type, name)

        if field.kind == :reference or derived_string?(field), do: refuse()

        {field.name, known(@directions, direction)}

      _entry ->
        refuse()
    end)
  end

  defp old_sort(_lens, _entity_type, _entries), do: refuse()

  # A quantifier's source in both names, with the type of the rows it ranges over. Any relationships
  # lead to its set, which is the last one, and only that can be a derived field's.
  defp old_source(lens, %{"name" => names, "outer" => levels}, scope) do
    source = old_source(lens, names, [row_above(scope, levels)])

    %{source | current: {:outer, levels, source.current}, name: {:outer, levels, source.name}}
  end

  defp old_source(lens, [_first | _names] = names, [entity_type | _rows_above]) do
    {hops, target} =
      Enum.map_reduce(names, entity_type, fn name, owner_type ->
        hop = hop(lens, owner_type, name)

        {hop, hop.target}
      end)

    {earlier_hops, [set]} = Enum.split(hops, -1)

    if not set.many? or Enum.any?(earlier_hops, &(&1.kind == :derived)), do: refuse()

    %{
      current: Enum.map(hops, & &1.current),
      name: Enum.map(hops, & &1.name),
      replaced?: Enum.any?(hops, & &1.replaced?),
      target: target
    }
  end

  defp old_source(_lens, _source, _scope), do: refuse()

  # A set is included as a query of its own. One row, or the rows of a derived field, are the ones the
  # relationship or the field says, so nothing but what's included under them is.
  defp old_sub_term(lens, %{kind: kind, many?: true} = hop, sub_term) when kind != :derived do
    term = old_set(lens, sub_term)

    if term.cardinality == :set and term.entity == Lens.old_type(lens, hop.target),
      do: term,
      else: refuse()
  end

  defp old_sub_term(lens, hop, sub_term) do
    term = old_term(lens, sub_term)

    if %{term | include: %{}} == %Query{entity: Lens.old_type(lens, hop.target)},
      do: term,
      else: refuse()
  end

  defp old_term(lens, %{
         "cardinality" => cardinality,
         "entity" => label,
         "filter" => filter,
         "include" => include,
         "skip" => skip,
         "sort" => sort,
         "take" => take
       }) do
    entity_type = current_type(lens, label)

    %Query{
      cardinality: known(@cardinalities, cardinality),
      entity: Lens.old_type(lens, entity_type),
      filter: old_clauses(lens, filter, [entity_type]),
      include: old_include(lens, entity_type, include),
      skip: old_bound(skip),
      sort: old_sort(lens, entity_type, sort),
      take: old_bound(take)
    }
  end

  defp old_term(_lens, _term), do: refuse()

  defp old_value(_field, nil), do: nil

  # A value the enum no longer has matches no row. A given one keeps all the tab's values.
  defp old_value(%{type: :enum} = field, label) when is_binary(label) do
    field.opts
    |> Keyword.fetch!(:values)
    |> Enum.find(label, &(Codec.encode_enum_value(&1) == label))
  end

  defp old_value(%{type: :boolean}, "false"), do: false

  defp old_value(%{type: :boolean}, "true"), do: true

  # An instant no column holds can be one that can't be spelled either, which raises.
  defp old_value(%{type: type}, text)
       when type in [:date, :datetime, :time] and is_binary(text) do
    with {:ok, value} <- Codec.decode_json(text, type),
         true <- Validator.attribute_value_valid?(value, type) do
      value
    else
      _no_value -> refuse()
    end
  end

  defp old_value(%{type: type}, value)
       when type != :boolean and (is_binary(value) or is_number(value)),
       do: value

  defp old_value(_field, _value), do: refuse()

  # The names the tab has for the values of the given enum attribute. A role is a bare name, which
  # each entity type can have renamed on its own.
  defp old_values(lens, RoleGrant, :entity_type, values),
    do: Enum.map(values, &Lens.old_type(lens, &1))

  defp old_values(lens, RoleGrant, :role, _values) do
    lens
    |> grant_roles()
    |> Enum.map(fn {_role, old_role} -> old_role end)
  end

  defp old_values(lens, entity_type, name, values) do
    Enum.map(values, &Lens.old_enum_value(lens, entity_type, name, &1))
  end

  # A nil operand is a value too, which List.wrap/1 would make none of.
  defp operand_values(operand), do: if(is_list(operand), do: operand, else: [operand])

  # The current values the tab has before or after the given one, as the operator says. The given one
  # can be deleted since, and still has its place when the lens knows it.
  defp ordered_values(lens, %{member: {entity_type, name}}, operator, operand) do
    old_order = Lens.old_enum_order(lens, entity_type, name)

    place =
      Enum.find_index(old_order, fn {old_value, _values} ->
        operand in [old_value, Codec.encode_enum_value(old_value)]
      end)

    if place == nil, do: refuse()

    for {{_old_value, values}, other_place} <- Enum.with_index(old_order),
        apply(Kernel, operator, [other_place, place]),
        value <- values,
        do: value
  end

  # Whether the tab orders rows by the given enum attribute otherwise than the current model does.
  defp other_order?(lens, %{member: {entity_type, name}}) do
    Lens.reordered?(lens, entity_type, name) or
      Lens.shared_enum_names?(lens, entity_type, name)
  end

  # Whether the two are enums whose values the tab has others of, or has in another order. The order
  # it has those of a current enum in isn't known.
  defp other_values?(%{kind: :given, type: :enum} = field, %{kind: :given} = other),
    do: field.opts[:values] != other.opts[:values]

  defp other_values?(_field, _other), do: false

  # The spelling as plain terms: an object is a map, and a name or a quoted value a string. Text the
  # spelling never has, like a comma too many or a member twice, can pass here: the term then spells
  # another key.
  defp parse(key) do
    case parse_value(key, @max_depth) do
      {value, ""} -> value
      _trailing -> refuse()
    end
  end

  # No integer a column holds takes more characters than this, so a longer one isn't worth reading:
  # its other digits are left, where the spelling has none.
  defp parse_integer(text) do
    head = binary_part(text, 0, min(byte_size(text), 20))

    case Integer.parse(head) do
      {integer, after_integer} ->
        length = byte_size(head) - byte_size(after_integer)

        {integer, binary_part(text, length, byte_size(text) - length)}

      :error ->
        refuse()
    end
  end

  defp parse_items("]" <> rest, items, _depth), do: {Enum.reverse(items), rest}

  defp parse_items(text, items, depth) do
    case parse_value(text, depth) do
      {item, "," <> rest} -> parse_items(rest, [item | items], depth)
      {item, "]" <> _after_items = rest} -> parse_items(rest, [item | items], depth)
      _cut_off -> refuse()
    end
  end

  defp parse_members("}" <> rest, members, _depth), do: {members, rest}

  defp parse_members("\"" <> text, members, depth) do
    with {name, ":" <> spelled_value} <- parse_string(text, ""),
         {value, rest} <- parse_value(spelled_value, depth) do
      next_members = Map.put(members, name, value)

      case rest do
        "," <> other_members -> parse_members(other_members, next_members, depth)
        "}" <> _after_members -> parse_members(rest, next_members, depth)
        _cut_off -> refuse()
      end
    else
      _no_value -> refuse()
    end
  end

  defp parse_members(_text, _members, _depth), do: refuse()

  # Only the quote and the backslash are escaped.
  defp parse_string("\"" <> rest, text), do: {text, rest}

  defp parse_string(<<"\\", escaped, rest::binary>>, text) when escaped in [?", ?\\],
    do: parse_string(rest, <<text::binary, escaped>>)

  defp parse_string(<<byte, rest::binary>>, text) when byte != ?\\,
    do: parse_string(rest, <<text::binary, byte>>)

  defp parse_string(_text, _parsed), do: refuse()

  defp parse_value("null" <> rest, _depth), do: {nil, rest}

  defp parse_value("\"" <> text, _depth), do: parse_string(text, "")

  defp parse_value("[" <> text, depth) when depth > 0, do: parse_items(text, [], depth - 1)

  defp parse_value("{" <> text, depth) when depth > 0, do: parse_members(text, %{}, depth - 1)

  # Bits that are no number, like those of an infinity, match no float.
  defp parse_value(<<"float:", digits::binary-size(16), rest::binary>>, _depth) do
    case Base.decode16(digits, case: :lower) do
      {:ok, <<float::float-64>>} -> {float, rest}
      _other -> refuse()
    end
  end

  defp parse_value(text, _depth), do: parse_integer(text)

  # The given clauses as the stages take them.
  defp predicates(clauses) do
    Enum.map(clauses, fn
      {:or, alternatives} -> {:or, Enum.map(alternatives, &predicates/1)}
      {quantifier, {source, inner}} -> {quantifier, {source, predicates(inner)}}
      {name, operator, operand} -> {name, {operator, operand}}
    end)
  end

  defp reference_field(lens, entity_type, name) do
    Enum.find_value(entity_type.__relationships__(), fn {relationship_name, type, _opts} ->
      old_name =
        if not is_list(type), do: Lens.old_reference(lens, entity_type, relationship_name)

      if spelled?(old_name, name) do
        reference = String.to_existing_atom("#{relationship_name}_id")

        %{
          current: reference,
          kind: :reference,
          member: {entity_type, reference},
          name: old_name,
          opts: [],
          replaced?: false,
          type: :id
        }
      end
    end)
  end

  @spec refuse() :: no_return
  defp refuse, do: throw(:unreadable)

  defp relationship_hop(lens, entity_type, name) do
    Enum.find_value(entity_type.__relationships__(), fn {relationship_name, type, _opts} ->
      old_name = Lens.old_relationship(lens, entity_type, relationship_name)

      if spelled?(old_name, name) do
        [target] = List.wrap(type)

        %{
          current: relationship_name,
          kind: :relationship,
          many?: is_list(type),
          name: old_name,
          replaced?: false,
          target: target
        }
      end
    end)
  end

  # A clause the tab and the current model mean the same by for each of its values. One deleted since is
  # a string (see `old_value/2`), and no row has it, so it's left out of the values looked for.
  defp renamed_enum_clause(lens, field, operator, operand) do
    old_values = operand_values(operand)

    case Enum.reject(old_values, &is_binary/1) do
      ^old_values ->
        current_values = Enum.map(old_values, &current_value(lens, field.member, &1))
        current_operand = if is_list(operand), do: current_values, else: hd(current_values)
        clause = {field.current, operator, current_operand}

        {{field.name, operator, operand}, clause, clause}

      kept_values ->
        if not equality?(operator), do: refuse()

        if kept_values == [],
          do: replaced_clause(field, membership_operator(operator), []),
          else: renamed_enum_clause(lens, field, operator, kept_values)
    end
  end

  # A comparison of the given field made of other values than the tab's (see `t:forms/1`).
  defp replaced_clause(field, operator, operand) do
    {{field.name, :==, nil}, {field.current, :==, nil}, {field.current, operator, operand}}
  end

  # The type of the row the given number of quantifiers up, which is at least one.
  defp row_above([_entity_type | rows_above], levels) when is_integer(levels) and levels > 0,
    do: Enum.at(rows_above, levels - 1) || refuse()

  defp row_above(_scope, _levels), do: refuse()

  # What the current rows are sorted by for the given field: one the tab orders otherwise goes by the
  # tab's order.
  defp sort_key(lens, %{kind: :attribute, member: {entity_type, name}} = field) do
    if other_order?(lens, field) do
      ranks =
        for {_old_value, values} <- Lens.old_enum_order(lens, entity_type, name), do: values

      {:ranked, name, ranks}
    else
      field.current
    end
  end

  defp sort_key(_lens, field), do: field.current

  # The given name or source of a term as its key has it once parsed.
  defp spelled_name({:outer, levels, name}),
    do: %{"name" => spelled_name(name), "outer" => levels}

  defp spelled_name(names) when is_list(names), do: Enum.map(names, &Atom.to_string/1)

  defp spelled_name(name), do: Atom.to_string(name)

  # Whether the given text is the name the tab has for something, which is none for what's new since.
  defp spelled?(old_name, _text) when old_name in [nil, @new], do: false

  defp spelled?(old_name, text), do: Atom.to_string(old_name) == text

  # An attribute the tab has under the given name and is sent.
  defp stored_field(lens, entity_type, name) do
    server_only_names = Entity.server_only_attribute_names(entity_type)
    definitions = entity_type.__attributes__() ++ entity_type.__system_attributes__()

    Enum.find_value(definitions, fn {attribute, type, opts} ->
      old_name = Lens.old_attribute(lens, entity_type, attribute)

      if spelled?(old_name, name) and attribute not in server_only_names do
        old_opts = old_opts(lens, entity_type, attribute, type, opts)

        %{
          current: attribute,
          kind: :attribute,
          member: {entity_type, attribute},
          name: old_name,
          opts: old_opts,
          replaced?: false,
          type: type
        }
      end
    end)
  end

  # Forms of several clauses, or of several lists of them, as forms of the list they make.
  defp unzip_forms(forms) do
    {
      Enum.map(forms, &elem(&1, 0)),
      Enum.map(forms, &elem(&1, 1)),
      Enum.map(forms, &elem(&1, 2))
    }
  end

  # A value some enum no longer has is left a string, and only a given enum has all the tab's values.
  defp value_fits?(%{kind: kind, type: :enum}, value) when kind != :given and is_binary(value),
    do: true

  # A float is compared with an integer too, which is how a whole one is spelled.
  defp value_fits?(%{type: :float}, value) when is_integer(value),
    do: Validator.attribute_value_valid?(value, :integer)

  defp value_fits?(field, value),
    do: Validator.attribute_value_valid?(value, field.type, field.opts)
end
