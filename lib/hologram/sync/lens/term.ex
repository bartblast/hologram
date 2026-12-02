defmodule Hologram.Sync.Lens.Term do
  @moduledoc false

  # A query term in the names of a tab served through a lens (see `Hologram.Sync.Lens`). The tab
  # names its query by a key spelled from its own term (see `Hologram.Sync.Carry.spell_query/1`), so
  # a term of the current model is compared with it only once it's in the same names.
  #
  # A name is resolved against the entity type of the row it's read on, so the walk carries the types
  # of the rows in scope, nearest first: the row the clauses are about, then each row above it.

  alias Hologram.Entity
  alias Hologram.Entity.Derived
  alias Hologram.Query
  alias Hologram.Sync.Lens

  @new Lens.new_since()

  @quantifiers [:all, :any, :none]

  @doc """
  Returns the given normalized query term in the names the tab has for what it reads, or `:error`
  when it reads anything new since, which no term of the tab's can name.

  System attributes, derived fields and inverses keep their names, since no migration renames them.
  An inverse of a relationship new since is new too, and so is a derived field or an inverse under a
  name the tab has for something renamed since. What a derived field is computed from isn't looked
  into: the tab computes it by its own code. It can pass on a value of any enum it reads though, so
  comparing one with a value that some enum has under another name for the tab, or has had added
  since, is refused too. So is comparing two enum fields when they don't share the tab's name of each
  value, or when one of them is derived and some enum has had a value of theirs renamed or added.

  Known limits, where a query keeps its key and is answered with other rows than the tab means:

    * An inverse declared with another `inverse:` since is read over the relationship it reverses now.
      The migration history records no inverses, so nothing tells the two apart.
    * A derived field is read by its current definition wherever the query names it, also when the
      definition has changed since, or a name it reads has been given to something else.

  The clauses, the alternatives and the includes keep their order, which may not be the canonical one
  under the old names. A key doesn't depend on it.
  """
  @spec to_old(Lens.t(), Query.t()) :: {:ok, Query.t()} | :error
  def to_old(lens, term) do
    {:ok, old_term(lens, term)}
  catch
    :new_since -> :error
  end

  # A derived field or an inverse (see `Hologram.Sync.Lens.old_name?/3`).
  defp code_name(lens, entity_type, name) do
    if Lens.old_name?(lens, entity_type, name), do: throw(:new_since), else: name
  end

  # Two enum fields compare by the names of their values, so the tab means the same comparison only
  # when each value has one old name on both sides. What a derived field passes on can come from any
  # enum, so with one on either side no enum may have changed a value.
  defp ensure_same_values(lens, {entity_type, name} = field, {other_type, other_name}) do
    derived? = Derived.declared?(entity_type, name) or Derived.declared?(other_type, other_name)

    same? =
      field
      |> enum_values()
      |> Enum.all?(fn value ->
        if derived? do
          not Lens.changed_enum_value?(lens, value)
        else
          Lens.old_enum_value(lens, entity_type, name, value) ==
            Lens.old_enum_value(lens, other_type, other_name, value)
        end
      end)

    if not same?, do: throw(:new_since)
  end

  # The values of an enum attribute or a derived enum field, or none for any other field. Two enum
  # fields compare only when they declare the same ones.
  defp enum_values({entity_type, name}) do
    definitions = entity_type.__attributes__() ++ entity_type.__derived__()

    case List.keyfind(definitions, name, 0) do
      {_name, :enum, opts} -> Keyword.fetch!(opts, :values)
      _other -> []
    end
  end

  # The type of the row a name's value is on, past the relationships it follows, with the last name.
  defp field_read(name, scope) do
    {entity_type, local_name} = read_on(name, scope)

    {hops, [last_name]} =
      local_name
      |> List.wrap()
      |> Enum.split(-1)

    {Derived.path_target(entity_type, hops), last_name}
  end

  defp known(@new), do: throw(:new_since)

  defp known(old), do: old

  defp old_clause(lens, {:or, alternatives}, scope) do
    {:or, Enum.map(alternatives, &old_clauses(lens, &1, scope))}
  end

  defp old_clause(lens, {quantifier, {source, clauses}}, scope) when quantifier in @quantifiers do
    {start_type, hops} = read_on(source, scope)
    related_type = Derived.path_target(start_type, hops)

    {quantifier,
     {with_name(source, old_hops(lens, start_type, hops)),
      old_clauses(lens, clauses, [related_type | scope])}}
  end

  defp old_clause(lens, {name, operator, operand}, scope) do
    {old_name(lens, name, scope), operator, old_operand(lens, name, operand, scope)}
  end

  defp old_clauses(lens, clauses, scope), do: Enum.map(clauses, &old_clause(lens, &1, scope))

  # An attribute, a to-one's reference field or a derived field holding a value.
  defp old_field(lens, entity_type, name) do
    cond do
      Derived.declared?(entity_type, name) ->
        code_name(lens, entity_type, name)

      relationship_name = referenced(entity_type, name) ->
        known(Lens.old_reference(lens, entity_type, relationship_name))

      true ->
        known(Lens.old_attribute(lens, entity_type, name))
    end
  end

  # A relationship, an inverse or a derived field, which an include may name whatever it holds.
  defp old_hop(lens, entity_type, name) do
    inverse = Entity.inverse_relationship(entity_type, name)

    cond do
      inverse ->
        known(Lens.old_relationship(lens, inverse.target, inverse.forward))
        code_name(lens, entity_type, name)

      Derived.declared?(entity_type, name) ->
        code_name(lens, entity_type, name)

      true ->
        known(Lens.old_relationship(lens, entity_type, name))
    end
  end

  # The type each hop leads to is looked up too: a derived field can hold rows of a type new since,
  # with nothing else in the term to name it.
  defp old_hops(lens, entity_type, hops) do
    {old_hops, _target_type} =
      Enum.map_reduce(hops, entity_type, fn hop, owner_type ->
        target_type = Derived.related_type(owner_type, hop)
        known(Lens.old_type(lens, target_type))

        {old_hop(lens, owner_type, hop), target_type}
      end)

    old_hops
  end

  defp old_include(lens, term) do
    Map.new(term.include, fn {name, sub_term} ->
      {old_hop(lens, term.entity, name), sub_term && old_term(lens, sub_term)}
    end)
  end

  defp old_name(lens, name, scope) do
    {entity_type, local_name} = read_on(name, scope)

    with_name(name, old_path(lens, entity_type, local_name))
  end

  defp old_operand(lens, name, {:attribute, other}, scope) do
    ensure_same_values(lens, field_read(name, scope), field_read(other, scope))

    {:attribute, old_name(lens, other, scope)}
  end

  defp old_operand(lens, name, operand, scope) do
    {owner_type, last_name} = field_read(name, scope)

    if is_list(operand) do
      Enum.map(operand, &old_value(lens, owner_type, last_name, &1))
    else
      old_value(lens, owner_type, last_name, operand)
    end
  end

  defp old_path(lens, entity_type, path) when is_list(path) do
    {hops, [name]} = Enum.split(path, -1)
    owner_type = Derived.path_target(entity_type, hops)

    lens
    |> old_hops(entity_type, hops)
    |> List.insert_at(-1, old_field(lens, owner_type, name))
  end

  defp old_path(lens, entity_type, name), do: old_field(lens, entity_type, name)

  defp old_sort(lens, term) do
    Enum.map(term.sort, fn {name, direction} ->
      {old_field(lens, term.entity, name), direction}
    end)
  end

  defp old_term(lens, term) do
    %{
      term
      | entity: known(Lens.old_type(lens, term.entity)),
        filter: old_clauses(lens, term.filter, [term.entity]),
        include: old_include(lens, term),
        sort: old_sort(lens, term)
    }
  end

  # An atom is an enum value or a boolean, and the lens knows values of enum attributes alone, so any
  # other attribute's value comes back as it is. A derived field's value can come from any enum (see
  # `Hologram.Sync.Lens.changed_enum_value?/2`).
  defp old_value(lens, entity_type, name, value) when is_atom(value) and value != nil do
    cond do
      not Derived.declared?(entity_type, name) ->
        known(Lens.old_enum_value(lens, entity_type, name, value))

      Lens.changed_enum_value?(lens, value) ->
        throw(:new_since)

      true ->
        value
    end
  end

  defp old_value(_lens, _entity_type, _name, value), do: value

  # The type of the row a name or a quantifier's source is read on, with the name as that row reads
  # it.
  defp read_on({:outer, levels, name}, scope), do: {Enum.at(scope, levels), name}

  defp read_on(name, [entity_type | _rows_above]), do: {entity_type, name}

  # The to-one relationship whose reference field the given name is, or nil.
  defp referenced(entity_type, name) do
    field = Atom.to_string(name)

    Enum.find_value(entity_type.__relationships__(), fn {relationship_name, type, _opts} ->
      if not is_list(type) and "#{relationship_name}_id" == field, do: relationship_name
    end)
  end

  defp with_name({:outer, levels, _name}, old_name), do: {:outer, levels, old_name}

  defp with_name(_name, old_name), do: old_name
end
