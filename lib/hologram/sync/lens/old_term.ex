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

  alias Hologram.Auth.RoleGrant
  alias Hologram.DB.Codec
  alias Hologram.Entity
  alias Hologram.Entity.Derived
  alias Hologram.Entity.Model
  alias Hologram.Entity.Validator
  alias Hologram.Query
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
  # to the tab, or read on a row such a member leads to.
  @typep field :: %{
           kind: :attribute | :derived | :given | :reference,
           name: Query.name(),
           opts: keyword,
           replaced?: boolean,
           type: atom
         }

  # What a name leading to related rows is, by the tab's name, with the current type of the rows.
  @typep hop :: %{
           kind: :derived | :inverse | :relationship,
           many?: boolean,
           name: atom,
           replaced?: boolean,
           target: module
         }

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

  # The current type the tab calls by the given label, when the tab has it.
  defp current_type(lens, label) when is_binary(label) do
    Lens.current_type(lens, label) || refuse()
  end

  defp current_type(_lens, _label), do: refuse()

  # A field computed from others, under a name the tab can't have for anything else.
  defp derived_field(lens, entity_type, name) do
    with {old_name, type, opts} <- find_definition(entity_type.__derived__(), name),
         true <- Derived.value_field?(entity_type, old_name),
         false <- Lens.old_name?(lens, entity_type, old_name) do
      %{kind: :derived, name: old_name, opts: opts, replaced?: false, type: type}
    else
      _other -> nil
    end
  end

  defp derived_hop(lens, entity_type, name) do
    with {old_name, type, _opts} <- find_definition(entity_type.__derived__(), name),
         false <- Derived.value_field?(entity_type, old_name),
         false <- Lens.old_name?(lens, entity_type, old_name) do
      %{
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
    do: %{kind: :given, name: key, opts: given.opts, replaced?: true, type: given.type}

  defp given_field(key, %{kind: :relationship}),
    do: %{kind: :reference, name: key, opts: [], replaced?: true, type: :id}

  defp given_hop(lens, entity_type, name) do
    lens
    |> Lens.given(entity_type)
    |> Enum.find_value(fn {old_name, given} ->
      if given.kind == :relationship and spelled?(old_name, name) do
        [old_target] = List.wrap(given.type)

        %{
          kind: :relationship,
          many?: is_list(given.type),
          name: old_name,
          replaced?: true,
          target: current_type(lens, Codec.encode_enum_value(old_target))
        }
      end
    end)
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
    {old_source, target} = old_source(lens, source, scope)

    # All over no condition says nothing, so no query has it.
    if old_quantifier == :all and clauses == [], do: refuse()

    {old_quantifier, {old_source, old_clauses(lens, clauses, [target | scope])}}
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

      # A nil operand is a value too, which List.wrap/1 would make none of.
      values = if is_list(old_operand), do: old_operand, else: [old_operand]

      Enum.each(values, &check_value(field, old_operator, &1))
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

    %{field | name: {:outer, levels, field.name}}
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

    old_path =
      hops
      |> Enum.map(& &1.name)
      |> List.insert_at(-1, field.name)

    %{field | name: old_path, replaced?: field.replaced? or Enum.any?(hops, & &1.replaced?)}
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

  # A quantifier's source with the type of the rows it ranges over. Any relationships lead to its set,
  # which is the last one, and only that can be a derived field's.
  defp old_source(lens, %{"name" => names, "outer" => levels}, scope) do
    {old_names, target} = old_source(lens, names, [row_above(scope, levels)])

    {{:outer, levels, old_names}, target}
  end

  defp old_source(lens, [_first | _names] = names, [entity_type | _rows_above]) do
    {hops, target} =
      Enum.map_reduce(names, entity_type, fn name, owner_type ->
        hop = hop(lens, owner_type, name)

        {hop, hop.target}
      end)

    {earlier_hops, [set]} = Enum.split(hops, -1)

    if not set.many? or Enum.any?(earlier_hops, &(&1.kind == :derived)), do: refuse()

    {Enum.map(hops, & &1.name), target}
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
    entity_roles =
      for entity_type <- Model.entity_types(), {name, _opts} <- entity_type.__roles__() do
        Lens.old_role(lens, entity_type, name)
      end

    entity_roles ++ Enum.map(Model.roles(), &Lens.old_global_role(lens, &1))
  end

  defp old_values(lens, entity_type, name, values) do
    Enum.map(values, &Lens.old_enum_value(lens, entity_type, name, &1))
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

  defp reference_field(lens, entity_type, name) do
    Enum.find_value(entity_type.__relationships__(), fn {relationship_name, type, _opts} ->
      old_name =
        if not is_list(type), do: Lens.old_reference(lens, entity_type, relationship_name)

      if spelled?(old_name, name) do
        %{kind: :reference, name: old_name, opts: [], replaced?: false, type: :id}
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
          kind: :relationship,
          many?: is_list(type),
          name: old_name,
          replaced?: false,
          target: target
        }
      end
    end)
  end

  # The type of the row the given number of quantifiers up, which is at least one.
  defp row_above([_entity_type | rows_above], levels) when is_integer(levels) and levels > 0,
    do: Enum.at(rows_above, levels - 1) || refuse()

  defp row_above(_scope, _levels), do: refuse()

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

        %{kind: :attribute, name: old_name, opts: old_opts, replaced?: false, type: type}
      end
    end)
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
