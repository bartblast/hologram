defmodule Hologram.Sync.Lens.Term do
  @moduledoc false

  # A query term in the names of a tab served through a lens (see `Hologram.Sync.Lens`). The tab
  # names its query by a key spelled from its own term (see `Hologram.Sync.Carry.spell_query/1`), so
  # a term of the current model is compared with it only once it's in the same names.
  #
  # A name is resolved against the entity type of the row it's read on, so the walk carries the types
  # of the rows in scope, nearest first: the row the clauses are about, then each row above it.

  alias Hologram.Auth.RoleGrant
  alias Hologram.DB.Codec
  alias Hologram.Entity
  alias Hologram.Entity.Derived
  alias Hologram.Entity.Model
  alias Hologram.Query
  alias Hologram.Query.Stage
  alias Hologram.Query.Window
  alias Hologram.Sync.Lens

  @equality_operators [:!=, :==, :in, :not_in]

  @new Lens.new_since()

  @order_operators [:<, :<=, :>, :>=]

  @quantifiers [:all, :any, :none]

  @doc """
  Returns the given normalized query term in the names the tab has for what it reads, or `:error`
  when it reads anything new since, which no term of the tab's can name.

  System attributes, derived fields and inverses keep their names, since no migration renames them.
  An inverse of a relationship new since is new too, and so is a derived field or an inverse under a
  name the tab has for something renamed since. What a derived field is computed from is looked into
  only for enums in another order and for fields the tab has other values of (see below): the tab
  computes it by its own code. It can pass on a value of any enum it reads though, so comparing one
  with a value that some enum has under another name for the tab, has had added since, or has renamed
  to another, is refused too. So is comparing two enum fields when they don't share the tab's name of
  each value, or when one of them is derived and some enum has had a value of theirs renamed or added.

  The tab can have the values of an enum attribute in another order, since they have been reordered,
  and it can call several by one name, since one added goes out as an older one. A query comparing such
  an attribute with a value, or sorted by it, gets the tab's names all the same, so the tab can mean
  other rows by it, or another order of them, than the given term: run the one `widen/2` returns. With
  several values of one name, terms naming different ones of them can become the same. A list of such
  an attribute's values keeps a repeated name once, in its first place. Left with one name of several,
  it becomes a comparison with it, `==` for `in` and `!=` for `not_in`: that's how code from before a
  value was split most often says it. A list repeating a value itself keeps every name, since the tab
  has the same repeats in a list it passes as an argument.

  Comparing such an attribute with another field is refused: with `<`, `<=`, `>` or `>=` in both cases,
  and with any operator when several of its values have one name. Reordered values that stand in the
  tab's order again are no reason to refuse (see `Hologram.Sync.Lens.reordered_enums/1`), and neither
  is a value added among them, which moves none the tab has.

  A derived enum field handing on the values of a reordered attribute is ordered as the attribute is,
  and `widen/2` leaves it as it is. So a query sorted by one, or comparing one with `<`, `<=`, `>` or
  `>=`, is refused. An include sorted by one isn't: its rows are all sent, and the tab orders them
  itself, by the values it has.

  A derived field can go by that order too: compare by it, or sort by it the rows it takes some of. The
  server computes one that a filter, a path or the query's own sort reads, so a query reading it is
  refused (see `Hologram.Entity.Derived.ordered_reads/2`). The tab computes one that's only included,
  or that an include is sorted by, in its own order, from the rows it's sent. So a query with such a
  one is refused only when the server picks those rows by a comparison in that order (see
  `Hologram.Query.Window.embed_rows/2`).

  A query naming a derived field computed from an attribute with several values of one name is refused
  whatever the field does with it: the tab computes it from the older value. The same goes for a
  derived field computed from a field the tab has another value for (see
  `Hologram.Sync.Lens.replaced_fields/1`). In both cases that's also through a related row, or a
  derived field it reads or includes. What the rows of a derived field include counts only where the
  query includes the field, not where it filters by it.

  A role grant's entity type and role are values the model supplies. A role takes its old name only
  when every entity type and global role declaring it has it under that name for the tab, and nothing
  else the tab calls by it has another name now. So a role renamed on one entity type alone is refused
  when others share its name, and so is one that an entity type has had added since: a quantifier
  over grants counts the new ones too. Both values are ordered by their names, so a query ordered by
  one is refused once a rename has moved it among the others, or when a role's old name is refused. An
  include ordered by one isn't.

  Known limits, where a query keeps its key and is answered with other rows than the tab means, also
  once widened:

    * An inverse declared with another `inverse:` since is read over the relationship it reverses now.
      The migration history records no inverses, so nothing tells the two apart.
    * A derived field is read by its current definition wherever the query names it, also when the
      definition has changed since, or a name it reads has been given to something else. That goes
      for the order of the values a derived enum field makes up itself too: only code declares it, so
      the migration history doesn't say that it was another.

  The clauses, the alternatives and the includes keep their order, which may not be the canonical one
  under the old names. A key doesn't depend on it.
  """
  @spec to_old(Lens.t(), Query.t()) :: {:ok, Query.t()} | :error
  def to_old(lens, term) do
    ensure_same_narrowings(lens, term)

    {:ok, old_term(lens, term, :read)}
  catch
    :new_since -> :error
  end

  @doc """
  Returns the given normalized query term as the one that means to the database what the term
  `to_old/2` makes of it means to the tab. The term is in the current names, and so is the returned
  one, which is normalized too. `to_old/2` has to accept the given term.

  The two differ only where the term compares an enum attribute with a value, or sorts by one, and the
  tab has other values of it or has them in another order:

    * When values added since go out as an older one, a value stands for every current value the tab
      calls by the same name, so `==` and `in` become `in` all of those, and `!=` and `not_in` become
      `not_in` all of those. A test for nil stays, also in a list.
    * When that's so, or when the values have been reordered, `<`, `<=`, `>` and `>=` become `in` the
      current values that compare that way in the tab's order. There may be none, and a value new
      since that goes out as no other has no place in that order, so it's never among them. A sort goes
      by the tab's order (see `t:Hologram.Query.ranked/0`).

  Only the tab's names of the values the term compares with count, not which of the current values it
  names. So terms the tab spells with one key are widened to the same term.

  A comparison with another field stays as it is, since `to_old/2` refuses the ones the tab means
  otherwise. So does what a derived field is computed from.
  """
  @spec widen(Lens.t(), Query.t()) :: Query.t()
  def widen(lens, term) do
    lens
    |> widened_term(term)
    |> Stage.normalize()
  end

  @doc """
  Returns the given read term (see `Hologram.Sync.Subscription.read_term/2`), in the current names,
  without the rows the tab is kept from (see `Hologram.Sync.Lens.servable?/2`), so a page is filled
  and a count is taken over the rows it can be told about.

  That goes for the rows the term answers with and the sets it includes, at any level. A to-one
  include and a derived field's rows are read by their own rules whatever the term's clauses say, so
  a row kept from the tab can still come with those, for the caller to leave out of the result.

  What the term's own clauses, a derived field and the access rules read is judged by the rows as
  they are: a row whose comment has moved to a status new since still has that comment.
  """
  @spec withhold(Lens.t(), Query.t()) :: Query.t()
  def withhold(lens, read_term) do
    lens
    |> servable_set(read_term)
    |> Stage.normalize()
  end

  # A derived field or an inverse (see `Hologram.Sync.Lens.old_name?/3`).
  defp code_name(lens, entity_type, name) do
    if Lens.old_name?(lens, entity_type, name), do: throw(:new_since), else: name
  end

  # A derived field, which the tab computes from the values it has. It gets others than the current
  # ones where a value goes out as an older one, and where a member is given to it. What its rows
  # include counts only where it's included itself (see `Hologram.Entity.Derived.stored_reads/3`).
  #
  # One the query reads is computed by the server too, to tell which rows answer, so what it goes by
  # the order of has to be in the tab's order. The tab alone computes one that's only included.
  defp derived_name(lens, entity_type, name, kind) do
    other_fields = Lens.shared_enums(lens) ++ Lens.replaced_fields(lens)

    if other_fields != [] do
      reads = Derived.stored_reads(entity_type, name, kind)

      if Enum.any?(reads, &(&1 in other_fields)), do: throw(:new_since)
    end

    if kind == :read do
      entity_type
      |> Derived.ordered_reads(name)
      |> Enum.each(&ensure_same_order(lens, &1))
    end

    code_name(lens, entity_type, name)
  end

  # For a field the query compares with a value or is sorted by. `widen/2` gives a stored enum the tab's
  # order, but not a derived one.
  defp ensure_answerable_order(lens, {entity_type, name} = field) do
    if Derived.declared?(entity_type, name),
      do: ensure_same_read_order(lens, field),
      else: ensure_same_grant_order(lens, field)
  end

  # The rows an included derived field is computed from are sent only where they match what its
  # definition compares them with, so a comparison by order can leave out rows the tab needs.
  #
  # What the query compares itself is widened, or refused by its own order, so only the includes'
  # narrowings count here, and only those left once the query's reads are embedded too: a set they need
  # whole is sent whole. A count is answered with no rows.
  defp ensure_same_narrowings(_lens, %{cardinality: :count}), do: :ok

  defp ensure_same_narrowings(lens, term) do
    included_narrowings = narrowings(%{term | filter: [], sort: []})

    for {_path, field} = narrowing <- narrowings(term), narrowing in included_narrowings do
      ensure_same_order(lens, field)
    end
  end

  # The values of a role grant's enums are in the order of their labels, so a rename can move one,
  # and the tab then means another order, which `widen/2` doesn't give. Any other field is left to it.
  defp ensure_same_grant_order(lens, {RoleGrant, name} = field)
       when name in [:entity_type, :role] do
    old_labels =
      for value <- enum_values(field),
          old = old_enum_value(lens, RoleGrant, name, value),
          old != @new,
          do: Codec.encode_enum_value(old)

    if old_labels != Enum.sort(old_labels), do: throw(:new_since)
  end

  defp ensure_same_grant_order(_lens, _field), do: :ok

  # For a stored field whose order `widen/2` doesn't give: one compared with another field, or one a
  # derived field goes by or hands on.
  defp ensure_same_order(lens, {entity_type, name} = field) do
    if field in Lens.reordered_enums(lens) or Lens.shared_enum_names?(lens, entity_type, name),
      do: throw(:new_since)

    ensure_same_grant_order(lens, field)
  end

  # The same for any field the query itself orders or compares by, a derived one among them, whose
  # order is that of the stored enums it hands on.
  defp ensure_same_read_order(lens, {entity_type, name}) do
    entity_type
    |> Derived.handed_on_fields(name)
    |> Enum.each(&ensure_same_order(lens, &1))
  end

  # Two enum fields compare by the names of their values, so the tab means the same comparison only
  # when each value has one old name on both sides, which no other value has. What a derived field
  # passes on can come from any enum, so with one on either side no enum may have changed a value. A
  # derived field's own values keep their names here, so a role compared with one has to have kept its
  # name too.
  defp ensure_same_values(lens, {entity_type, name} = field, {other_type, other_name}) do
    shared? =
      Lens.shared_enum_names?(lens, entity_type, name) or
        Lens.shared_enum_names?(lens, other_type, other_name)

    derived? = Derived.declared?(entity_type, name) or Derived.declared?(other_type, other_name)

    same? =
      field
      |> enum_values()
      |> Enum.all?(fn value ->
        old_enum_value(lens, entity_type, name, value) ==
          old_enum_value(lens, other_type, other_name, value) and
          not (derived? and Lens.changed_enum_value?(lens, value))
      end)

    if shared? or not same?, do: throw(:new_since)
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

  defp equality_operator(:in), do: :==

  defp equality_operator(:not_in), do: :!=

  # The type of the row a name's value is on, past the relationships it follows, with the last name.
  defp field_read(name, scope) do
    {entity_type, local_name} = read_on(name, scope)

    {hops, [last_name]} =
      local_name
      |> List.wrap()
      |> Enum.split(-1)

    {Derived.path_target(entity_type, hops), last_name}
  end

  # The terms of everything the given term includes, at any level, each with the names leading to it,
  # last first. A derived value has none.
  defp included_terms(term, path) do
    Enum.flat_map(term.include, fn
      {_name, nil} -> []
      {name, sub_term} -> [{[name | path], sub_term} | included_terms(sub_term, [name | path])]
    end)
  end

  defp known(@new), do: throw(:new_since)

  defp known(old), do: old

  defp membership_operator(operator) when operator in [:==, :in], do: :in

  defp membership_operator(operator) when operator in [:!=, :not_in], do: :not_in

  # The stored fields compared by order to pick the rows sent beside the given term's own, each with
  # the path to those rows. The rows the access rules read are left out, since they only add to what's
  # sent.
  defp narrowings(term) do
    for {path, sub_term} <- included_terms(Window.embed_rows(term, false), []),
        {names, name} <- Stage.ordered_references(sub_term.filter, [[]]),
        do: {path, {Derived.path_target(sub_term.entity, names), name}}
  end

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

  defp old_clause(lens, {name, operator, {:attribute, other}}, scope) do
    field = field_read(name, scope)
    other_field = field_read(other, scope)

    if operator in @order_operators do
      ensure_same_read_order(lens, field)
      ensure_same_read_order(lens, other_field)
    end

    ensure_same_values(lens, field, other_field)

    {old_name(lens, name, scope), operator, {:attribute, old_name(lens, other, scope)}}
  end

  defp old_clause(lens, {name, operator, operand}, scope) do
    {entity_type, last_name} = field = field_read(name, scope)

    if operator in @order_operators, do: ensure_answerable_order(lens, field)

    old_operand = old_operand(lens, field, operand)

    {old_operator, spelled_operand} =
      if is_list(operand) and Lens.shared_enum_names?(lens, entity_type, last_name),
        do: old_membership(operator, operand, old_operand),
        else: {operator, old_operand}

    {old_name(lens, name, scope), old_operator, spelled_operand}
  end

  defp old_clauses(lens, clauses, scope), do: Enum.map(clauses, &old_clause(lens, &1, scope))

  # What the tab calls a value of an enum attribute, or the new-since marker.
  defp old_enum_value(lens, RoleGrant, :entity_type, value), do: Lens.old_type(lens, value)

  defp old_enum_value(lens, RoleGrant, :role, value), do: old_grant_role(lens, value)

  defp old_enum_value(lens, entity_type, name, value) do
    Lens.old_enum_value(lens, entity_type, name, value)
  end

  # An attribute, a to-one's reference field or a derived field holding a value. The kind is `:included`
  # for a sort key of an include, and `:read` for any other name.
  defp old_field(lens, entity_type, name, kind) do
    cond do
      Derived.declared?(entity_type, name) ->
        derived_name(lens, entity_type, name, kind)

      relationship_name = referenced(entity_type, name) ->
        known(Lens.old_reference(lens, entity_type, relationship_name))

      true ->
        known(Lens.old_attribute(lens, entity_type, name))
    end
  end

  # A grant's role is a bare name, which several entity types can declare and each rename on its own.
  # The name means the same grants to the tab only when it pairs with one old name both ways.
  defp old_grant_role(lens, role) do
    roles = roles(lens)
    old_names = for {^role, old} <- roles, do: old

    case old_names do
      [@new] ->
        @new

      [old] ->
        shared? = Enum.any?(roles, fn {name, other} -> other == old and name != role end)

        if shared?, do: throw(:new_since), else: old

      _old_names_differ ->
        throw(:new_since)
    end
  end

  # A relationship, an inverse or a derived field, which an include may name whatever it holds. The kind
  # is `:included` for an include, and `:read` for a hop of a path or of a quantifier's source.
  defp old_hop(lens, entity_type, name, kind) do
    inverse = Entity.inverse_relationship(entity_type, name)

    cond do
      inverse ->
        known(Lens.old_relationship(lens, inverse.target, inverse.forward))
        code_name(lens, entity_type, name)

      Derived.declared?(entity_type, name) ->
        derived_name(lens, entity_type, name, kind)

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

        {old_hop(lens, owner_type, hop, :read), target_type}
      end)

    old_hops
  end

  defp old_include(lens, term) do
    Map.new(term.include, fn {name, sub_term} ->
      {old_hop(lens, term.entity, name, :included),
       sub_term && old_term(lens, sub_term, :included)}
    end)
  end

  # The operator and the operand of a list of an enum's values, in the tab's names, where several can
  # have one name. A list repeating a value is most often an argument, which the tab has with the same
  # repeats.
  defp old_membership(operator, values, old_values) do
    unique_old_values = Enum.uniq(old_values)

    cond do
      Enum.uniq(values) != values ->
        {operator, old_values}

      match?([_old_value], unique_old_values) and length(values) > 1 ->
        {equality_operator(operator), hd(unique_old_values)}

      true ->
        {operator, unique_old_values}
    end
  end

  defp old_name(lens, name, scope) do
    {entity_type, local_name} = read_on(name, scope)

    with_name(name, old_path(lens, entity_type, local_name))
  end

  defp old_operand(lens, {entity_type, name}, operand) do
    if is_list(operand) do
      Enum.map(operand, &old_value(lens, entity_type, name, &1))
    else
      old_value(lens, entity_type, name, operand)
    end
  end

  defp old_path(lens, entity_type, path) when is_list(path) do
    {hops, [name]} = Enum.split(path, -1)
    owner_type = Derived.path_target(entity_type, hops)

    lens
    |> old_hops(entity_type, hops)
    |> List.insert_at(-1, old_field(lens, owner_type, name, :read))
  end

  defp old_path(lens, entity_type, name), do: old_field(lens, entity_type, name, :read)

  # The rows of the query itself are shown in the server's order. Those of an include are all sent, and
  # the tab orders them itself.
  defp old_sort(lens, term, kind) do
    Enum.map(term.sort, fn {name, direction} ->
      if kind == :read, do: ensure_answerable_order(lens, {term.entity, name})

      {old_field(lens, term.entity, name, kind), direction}
    end)
  end

  # The kind is `:read` for the query itself and `:included` for what it includes.
  defp old_term(lens, term, kind) do
    %{
      term
      | entity: known(Lens.old_type(lens, term.entity)),
        filter: old_clauses(lens, term.filter, [term.entity]),
        include: old_include(lens, term),
        sort: old_sort(lens, term, kind)
    }
  end

  # An atom is an enum value or a boolean, and the lens knows values of enum attributes alone, so any
  # other attribute's value comes back as it is. A derived enum's value can come from any enum (see
  # `Hologram.Sync.Lens.changed_enum_value?/2`), while a derived boolean's is no enum value.
  defp old_value(lens, entity_type, name, value) when is_atom(value) and value != nil do
    cond do
      not Derived.declared?(entity_type, name) ->
        known(old_enum_value(lens, entity_type, name, value))

      enum_values({entity_type, name}) != [] and Lens.changed_enum_value?(lens, value) ->
        throw(:new_since)

      true ->
        value
    end
  end

  defp old_value(_lens, _entity_type, _name, value), do: value

  # The current values the tab has before or after the given one, as the operator says.
  defp ordered_values(lens, {entity_type, name} = field, operator, value) do
    places =
      lens
      |> Lens.old_enum_order(entity_type, name)
      |> Enum.with_index()
      |> Enum.flat_map(fn {{_old_value, values}, place} -> Enum.map(values, &{&1, place}) end)
      |> Map.new()

    compared_place = Map.fetch!(places, value)

    for current_value <- enum_values(field),
        place = places[current_value],
        apply(Kernel, operator, [place, compared_place]),
        do: current_value
  end

  # Whether the tab orders rows by the given field otherwise than the current model does, which only an
  # enum attribute can be.
  defp other_order?(lens, {entity_type, name}) do
    Lens.reordered?(lens, entity_type, name) or Lens.shared_enum_names?(lens, entity_type, name)
  end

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

  # Every role the current model declares, on an entity type or globally, with the tab's name for it,
  # each pair of names once.
  defp roles(lens) do
    entity_roles =
      for entity_type <- Model.entity_types(), {name, _opts} <- entity_type.__roles__() do
        {name, Lens.old_role(lens, entity_type, name)}
      end

    global_roles = Enum.map(Model.roles(), &{&1, Lens.old_global_role(lens, &1)})

    Enum.uniq(entity_roles ++ global_roles)
  end

  # The current values the tab calls by the name of one of the given ones, with nil when it's among
  # them.
  defp same_name_values(lens, {entity_type, name} = field, values) do
    old_values =
      for value <- values,
          value != nil,
          do: Lens.old_enum_value(lens, entity_type, name, value)

    current_values =
      for current_value <- enum_values(field),
          Lens.old_enum_value(lens, entity_type, name, current_value) in old_values,
          do: current_value

    if nil in values, do: [nil | current_values], else: current_values
  end

  defp servable_include(lens, term) do
    Map.new(term.include, fn {name, sub_term} ->
      cond do
        Derived.declared?(term.entity, name) -> {name, sub_term}
        set?(term.entity, name) -> {name, servable_set(lens, sub_term)}
        true -> {name, %{sub_term | include: servable_include(lens, sub_term)}}
      end
    end)
  end

  # The rule of `Hologram.Sync.Lens.servable?/2` as predicates. A `not_in` without nil, and a `!=` of
  # a value, hold for a row with no value.
  defp servable_predicates(lens, RoleGrant) do
    %{entity_types: new_types, roles: new_roles} = Lens.new_grant_values(lens)

    type_predicates = if new_types == [], do: [], else: [entity_type: {:not_in, new_types}]

    role_predicates =
      for {entity_type, roles} <- new_roles do
        {:or, [[entity_type: {:!=, entity_type}], [role: {:not_in, roles}]]}
      end

    type_predicates ++ role_predicates
  end

  defp servable_predicates(lens, entity_type) do
    enum_predicates =
      for {attribute, values} <- Lens.new_enum_values(lens, entity_type) do
        {attribute, {:not_in, values}}
      end

    nil_predicates =
      for field <- Lens.required_fields(lens, entity_type) do
        {field, {:!=, nil}}
      end

    enum_predicates ++ nil_predicates
  end

  defp servable_set(lens, term) do
    filtered_term = Stage.filter(term, servable_predicates(lens, term.entity))

    %{filtered_term | include: servable_include(lens, term)}
  end

  # Whether the relationship or the inverse of the given name leads to a set of rows.
  defp set?(entity_type, name) do
    definitions = entity_type.__relationships__() ++ entity_type.__inverse_relationships__()

    match?({_name, [_target], _opts}, List.keyfind(definitions, name, 0))
  end

  defp widened_clause(lens, {:or, alternatives}, scope) do
    {:or, Enum.map(alternatives, &widened_clauses(lens, &1, scope))}
  end

  defp widened_clause(lens, {quantifier, {source, clauses}}, scope)
       when quantifier in @quantifiers do
    {start_type, hops} = read_on(source, scope)
    related_type = Derived.path_target(start_type, hops)

    {quantifier, {source, widened_clauses(lens, clauses, [related_type | scope])}}
  end

  defp widened_clause(_lens, {_name, _operator, {:attribute, _other}} = clause, _scope),
    do: clause

  defp widened_clause(_lens, {_name, _operator, nil} = clause, _scope), do: clause

  defp widened_clause(lens, {name, operator, operand} = clause, scope) do
    {entity_type, last_name} = field = field_read(name, scope)

    cond do
      operator in @order_operators and other_order?(lens, field) ->
        {name, :in, ordered_values(lens, field, operator, operand)}

      operator in @equality_operators and Lens.shared_enum_names?(lens, entity_type, last_name) ->
        values = same_name_values(lens, field, List.wrap(operand))

        {name, membership_operator(operator), values}

      true ->
        clause
    end
  end

  defp widened_clauses(lens, clauses, scope),
    do: Enum.map(clauses, &widened_clause(lens, &1, scope))

  defp widened_sort(lens, term) do
    Enum.map(term.sort, fn {name, direction} ->
      {widened_sort_key(lens, term.entity, name), direction}
    end)
  end

  defp widened_sort_key(lens, entity_type, name) do
    if other_order?(lens, {entity_type, name}) do
      old_order = Lens.old_enum_order(lens, entity_type, name)

      {:ranked, name, Enum.map(old_order, fn {_old_value, values} -> values end)}
    else
      name
    end
  end

  defp widened_term(lens, term) do
    include =
      Map.new(term.include, fn {name, sub_term} ->
        {name, sub_term && widened_term(lens, sub_term)}
      end)

    %{
      term
      | filter: widened_clauses(lens, term.filter, [term.entity]),
        include: include,
        sort: widened_sort(lens, term)
    }
  end

  defp with_name({:outer, levels, _name}, old_name), do: {:outer, levels, old_name}

  defp with_name(_name, old_name), do: old_name
end
