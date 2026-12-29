defmodule Hologram.Query.Stage do
  @moduledoc false

  # What Hologram.Query's stages run: the query stages and the entity-struct stages, over the data
  # form - lists pairing attribute names or paths with predicate values, operator tuples,
  # membership lists, ranges and placeholders. Hologram.Query delegates its stages here, or expands to them
  # from the stages written in the query syntax, and documents them there. Normalization, the
  # refusal of a term holding placeholders and the predicate triples policies share are framework
  # internals, called on this module directly.

  alias Hologram.Entity
  alias Hologram.Entity.Derived
  alias Hologram.Entity.Metadata
  alias Hologram.Entity.ServerOnly
  alias Hologram.Entity.Validator
  alias Hologram.Job
  alias Hologram.MisuseError
  alias Hologram.Query
  alias Hologram.Query.Placeholder
  alias Hologram.Query.RowField
  alias Hologram.Reflection

  @directions [:asc, :desc]
  @equality_operators [:!=, :==]

  # The data form asks for an exact search with an option, and a triple holds it as an operator of
  # its own, so every executor switches on one atom.
  @exact_search_operators %{contains: :contains_exact, starts_with: :starts_with_exact}

  @membership_operators [:in, :not_in]
  @orderable_types [:date, :datetime, :enum, :float, :integer, :string, :time]
  @ordering_operators [:<, :<=, :>, :>=]
  # The clauses asking about the row after an update's change, by a role or an operation.
  @new_row_checks [:can, :has_role]

  @quantifiers [:all, :any, :none]
  @search_operators [:contains, :starts_with]

  # What a value of each type is, as a refusal of one that doesn't fit spells it - enum aside,
  # whose refusal names its declared values.
  @type_values %{
    boolean: "true or false",
    date: "an ISO Date from -4713-11-24 to 5874897-12-31",
    datetime: "a DateTime from -4713-11-24T00:00:00Z to 9999-12-31T23:59:59.999999Z",
    float: "a float, or an integer that fits in 64 bits",
    id: ~s(an entity id, 22 base62 characters like "02wLIRxqmq3AUo6vl2OW37"),
    integer: "an integer that fits in 64 bits",
    string: "a UTF-8 string with no NUL byte",
    time: "an ISO Time",
    uuid: ~s(a UUID string in lowercase, like "018f0000-0000-7000-8000-000000000001")
  }

  # The type pairs whose attributes compare though their types differ, compared on the wider type -
  # a widening keeps the value's meaning. An integer is the same number as a float. A date is not a
  # datetime: it becomes one instant only once a time zone is picked, and a comparison against it
  # means the day an instant falls on, which no widening says.
  @widenings [{:float, :integer}, {:integer, :float}]

  # What the query macros or an allow line saw where a name was written, which a refusal of the name
  # can add: where it stands (a comparison's or a search's left side, its right side, a sort or an
  # include name), how many quantifiers its clause is nested in, the name as the data form holds it,
  # the fix to name - a forgotten pin - or nil, and the spelling that reads the name on each row in
  # scope, nearest first - but none for the queried row where a quantifier binds the name itself.
  @type name_hint ::
          {:include | :key | :operand | :sort, non_neg_integer, Query.name(), String.t() | nil,
           list(String.t())}

  @doc false
  @spec add_relationship(Entity.t(), atom, Entity.t() | Entity.id()) :: Entity.t()
  def add_relationship(entity, relationship_name, target) do
    put_relationship_op(entity, relationship_name, target, :add, "add_relationship")
  end

  # Returns the polarity of a quantifier's condition, given the quantifier's own: whether the
  # condition holding for a related row helps the answer it stands in (:positive), hurts it
  # (:negative) or may do either (:both) - what a derived field's definition reads, since a derived
  # value can be compared either way and a derived set's bound turns a row joining it into one
  # leaving. A none's condition counts against it, so it turns the polarity around.
  @doc false
  @spec condition_polarity(:all | :any | :none, polarity) :: polarity
        when polarity: :both | :negative | :positive
  def condition_polarity(_quantifier, :both), do: :both

  def condition_polarity(:none, :positive), do: :negative

  def condition_polarity(:none, :negative), do: :positive

  def condition_polarity(_quantifier, polarity), do: polarity

  @doc false
  @spec count(module | Query.t()) :: Query.t()
  def count(query) do
    term = to_term(query)

    if term.cardinality != :set do
      raise MisuseError,
        message: "cardinality is already set to #{inspect(term.cardinality)}"
    end

    %{term | cardinality: :count}
  end

  @doc false
  @spec decrement(Entity.t(), atom, pos_integer) :: Entity.t()
  def decrement(entity, name, amount) do
    put_delta(entity, name, amount, -1, "decrement")
  end

  @doc false
  @spec delete_relationship(Entity.t(), atom, Entity.t() | Entity.id()) :: Entity.t()
  def delete_relationship(entity, relationship_name, target) do
    put_relationship_op(entity, relationship_name, target, :delete, "delete_relationship")
  end

  # The data form a filter lowers to, and what filter(^predicates) passes as is: a list pairing
  # attribute names - or paths, below - with predicate values: a plain value (equality), an
  # operator tuple, a bare membership list, a list of operator tuples applying all of them (a
  # conjunction), or an integer range. An or: entry holding a list of at least two predicate lists
  # is a disjunction, which becomes one {:or, alternatives} clause, each alternative the clauses of
  # its list.
  #
  # An {:attribute, name} tuple in a value position - bare (equality) or as the operand of a
  # comparison operator - names another attribute of the same row, which the triple stores as is.
  # The two attributes have to compare: the same type, or one widening to the other, two enums
  # declaring the same values in the same order, and never one attribute with itself.
  #
  # A path - a list of two or more names, to-one relationships followed in order and a filterable
  # name of the row at the end - stands wherever an attribute name does, as a key or inside an
  # {:attribute, path} operand, and the triple stores it as is. It is checked by the declaration
  # of the name it ends at.
  #
  # An any:, none: or all: entry whose value is a {source, predicates} pair is a quantifier, which
  # becomes one {quantifier, {source, clauses}} clause holding when any, none or all of the rows of a
  # related set match the predicates. The source is the list of relationships followed to the set -
  # any relationships, then a to-many, an inverse set or a derived set, a set before the last link
  # reading as the rows every path reaches - and the predicates are about one related row.
  # Inside them {:outer, levels, name} stands wherever a name does and names an attribute or a path
  # of the row the given number of quantifiers out - 1 for the row the quantifier is about - and a
  # source written {:outer, levels, list} is read from that row too. As with or:, the shape decides
  # rather than the name, so an attribute named any keeps every other spelling.
  #
  # A Hologram.Query.Placeholder struct exists only for the build's chain check
  # (Hologram.Compiler.QueryChains), which replays the queries browser code writes through these
  # stages with one wherever a value is pinned, since the value only exists at run time. In a value
  # position - bare, as an operator-tuple operand, as a membership list element, or as an end of a
  # range - the triple stores a {:placeholder, name} leaf instead of a concrete value, and value
  # validation is skipped (the concrete value is validated when the query is built with it at run
  # time). An ordering comparison with a placeholder operand still requires an orderable attribute,
  # and a range with a placeholder end an integer one. A placeholder also stands where a filtered
  # attribute's name goes ([{placeholder, value}]), an ordering key or direction goes, or a view
  # bound goes, storing a leaf in its place and skipping the checks that would need a concrete one. A
  # placeholder-keyed predicate leaves its operand unchecked too - the attribute's type is unknown,
  # so nothing about the operand can be judged against it, and a range there keeps its ends as they
  # are. The check never runs such a term, and the database executor and the reference interpreter
  # refuse one (see assert_no_placeholders!/1).
  #
  # Every concrete value an attribute is compared with - by equality, by an ordering operator, as a
  # membership list element or a range bound - fits the type of what the name reads, as
  # value_fits?/3 judges it, and an enum's is one it declares. Nil passes wherever it is taken: it
  # matches a row with nothing set. A value that doesn't fit would otherwise end on the server in a
  # database driver error far from the filter, and in the browser in a read answering the wrong
  # rows, since it unboxes each value to the attribute's type.
  #
  # A leaf's name is what the check could tell about the pinned value - the variable's name, or
  # :pinned for an expression like ^(n * 2). Nothing binds a leaf back to a value - both execution
  # tiers call the builder with real values and normalize THAT - so the name serves reading a
  # term, never evaluating one.
  #
  # A Hologram.Query.RowField struct in a value position - bare or as the operand of a comparison or
  # a search - stands for a field of the row a derived field is computed for, and is taken only by a
  # term with a source, whose owning type it names. The triple stores it as an attribute of the row
  # one level out of the term - {:attribute, {:outer, levels, name}}, as many levels as the clause
  # is nested under quantifiers, plus one - and it is judged as any attribute of another row is.
  #
  # The {:actor} leaf user_id() lowers to is refused anywhere in a filter, however it got there: a
  # filter means the same rows whoever asks, and the read policy is what narrows them to each user.
  # A policy condition names it through predicate_triples!/2 and /3 instead. A derived field's query
  # can't pin the acting user's id either, so its refusal says why its value can't depend on them.
  @doc false
  @spec filter(module | Query.t(), Query.predicates()) :: Query.t()
  def filter(query, predicates), do: filter(query, predicates, [])

  # The given hints say what the query macros saw where the predicates were written, which a
  # refusal of a name can name instead - see the name_hint type. They never reach the term, so the
  # term is the one filter/2 builds.
  @doc false
  @spec filter(module | Query.t(), Query.predicates(), list(name_hint)) :: Query.t()
  def filter(query, predicates, hints) when is_list(hints) do
    term = to_term(query)

    if not filterable_predicates?(predicates) do
      raise MisuseError,
        message:
          "filter predicates must be a list of name and value pairs - a name being an attribute or a path - got: #{inspect(predicates)}"
    end

    if term.source == nil do
      refuse_actor!(
        predicates,
        "a filter",
        "to filter by a user's id, pin a variable holding it: ^user_id"
      )
    else
      refuse_actor!(
        predicates,
        "a derived field's query",
        "a derived value is the same whoever reads it"
      )
    end

    if term.source == nil and row_field?(predicates) do
      raise MisuseError,
        message:
          "a row field stands for a field of the row a derived field is computed for, so only a derived field's query compares with one, got: #{inspect(predicates)}"
    end

    name_hints = %{entries: hints, outer_rows: length(term_scope(term)) - 1}
    triples = scoped_triples!(term_scope(term), predicates, name_hints)

    %{term | filter: term.filter ++ triples}
  end

  @doc false
  @spec include(module | Query.t(), atom | list) :: Query.t()
  def include(query, spec), do: include(query, spec, [])

  # The hints are filter/3's, about the names the spec was written with - only its own, since a
  # nested spec is pinned whole or built from paths, neither of which the macros leave hints for.
  @doc false
  @spec include(module | Query.t(), atom | list, list(name_hint)) :: Query.t()
  def include(query, name, hints) when is_atom(name) and is_list(hints) do
    term = to_term(query)
    sub_term = included_sub_term!(term.entity, name, include_hint(hints, name))

    %{term | include: put_included(term.include, name, sub_term)}
  end

  def include(query, spec, hints) when is_list(spec) and is_list(hints) do
    if spec == [] do
      raise MisuseError, message: "include spec must not be empty"
    end

    term = to_term(query)

    Enum.reduce(spec, term, fn entry, acc -> include_spec_entry!(acc, entry, hints) end)
  end

  def include(_query, spec, _hints) do
    raise MisuseError,
      message: "include spec must be a relationship name or a shape list, got: #{inspect(spec)}"
  end

  @doc false
  @spec increment(Entity.t(), atom, integer) :: Entity.t()
  def increment(entity, name, amount) do
    put_delta(entity, name, amount, 1, "increment")
  end

  # Returns a name as a message spells it: an attribute as inspect/1 does, a path as it is written,
  # and a name of a row above as the name it carries.
  @doc false
  @spec inspect_name(Query.name() | Query.placeholder()) :: String.t()
  def inspect_name({:outer, _levels, name}), do: inspect_name(name)

  def inspect_name(path) when is_list(path), do: Enum.join(path, ".")

  def inspect_name(name), do: inspect(name)

  # Returns whether a row joining the set a quantifier of the given kind reads can turn a granted
  # answer into a refusal, the quantifier standing at the given polarity: a joining row can only make
  # an any true and a none or an all false, so that is an any whose truth hurts and a none or an all
  # whose truth helps - and any of them at a polarity that may go either way.
  @doc false
  @spec joining_row_refuses?(:all | :any | :none, :both | :negative | :positive) :: boolean
  def joining_row_refuses?(_quantifier, :both), do: true

  def joining_row_refuses?(:any, polarity), do: polarity == :negative

  def joining_row_refuses?(_quantifier, polarity), do: polarity == :positive

  # Returns whether the given filter clauses name the acting user anywhere - inside a disjunction's
  # alternatives and a quantifier's condition included.
  @doc false
  @spec names_actor?(list(Query.policy_clause())) :: boolean
  def names_actor?(clauses) do
    Enum.any?(clauses, fn
      {:or, alternatives} -> Enum.any?(alternatives, &names_actor?/1)
      {check, {_asked, _chain}} when check in @new_row_checks -> false
      {quantifier, {_source, inner}} when quantifier in @quantifiers -> names_actor?(inner)
      {:logged_in} -> true
      {_name, _operator, value} -> value == {:actor}
    end)
  end

  # Returns the canonical form of the given query - the form executors run literally, in which two
  # queries reading the same rows compare equal. Normalization: sorts filter clauses into canonical
  # order, disjunctions all the way down, gives every set-returning shape a total deterministic
  # order by appending an ascending id tiebreaker (or the id ordering itself when no ordering is
  # set) unless id is already among the ordering keys, drops the ordering from counting queries
  # (counts are order-invariant, view bounds included), and normalizes included sub-terms
  # recursively - to-one includes embed a single entity and carry no ordering. Idempotent.
  @doc false
  @spec normalize(module | Query.t()) :: Query.t()
  def normalize(query) do
    query
    |> to_term()
    |> normalized_term()
  end

  # Returns the canonical order of the given filter clauses: every alternative of a disjunction
  # sorted, the alternatives sorted, and the clauses sorted - conjunction and disjunction are both
  # commutative, so two spellings of one query are one term only if the order goes all the way
  # down.
  @doc false
  @spec normalized_filter(list(Query.clause())) :: list(Query.clause())
  def normalized_filter(clauses) do
    clauses
    |> Enum.map(&normalized_clause/1)
    |> Enum.sort()
  end

  @doc false
  @spec one(module | Query.t()) :: Query.t()
  def one(query) do
    term = to_term(query)

    if term.cardinality != :set do
      raise MisuseError,
        message: "cardinality is already set to #{inspect(term.cardinality)}"
    end

    %{term | cardinality: :one}
  end

  # Returns the names the given filter clauses compare by order - with <, <=, > or >= - on both sides
  # of each comparison, resolved through the given prefixes, as predicate_references/2 resolves names.
  @doc false
  @spec ordered_references(list(Query.clause()), list(list(atom))) ::
          list({list(atom), atom | Query.placeholder()})
  def ordered_references(clauses, prefixes) do
    clauses
    |> resolved_triples(prefixes)
    |> Enum.filter(fn {_name, operator, _value} -> operator in @ordering_operators end)
    |> triple_references()
  end

  @doc false
  @spec paginate(module | Query.t(), keyword) :: Query.t()
  def paginate(query, opts) do
    if not Keyword.keyword?(opts) do
      raise MisuseError,
        message: "paginate options must be a keyword list, got: #{inspect(opts)}"
    end

    unknown_keys = Keyword.keys(opts) -- [:page, :size]

    if unknown_keys != [] do
      raise MisuseError,
        message:
          "unknown paginate option #{inspect(hd(unknown_keys))} - supported options: :page, :size"
    end

    page = validate_paginate_option!(opts, :page)
    size = validate_paginate_option!(opts, :size)

    query
    |> skip(paginate_skip(page, size))
    |> take(size)
  end

  @doc """
  Raises Hologram.MisuseError when the given query term holds a placeholder leaf anywhere
  `placeholder_names/1` looks, and returns :ok otherwise. The database executor and the reference
  interpreter call it before they read a term, so a placeholder never reaches SQL or the
  interpreter's matching.
  """
  @spec assert_no_placeholders!(Query.t()) :: :ok
  def assert_no_placeholders!(term) do
    case placeholder_names(term) do
      [] ->
        :ok

      [name | _rest] ->
        raise MisuseError,
          message:
            "cannot run a query term holding the placeholder #{inspect(name)} - a placeholder only stands in for a pinned value while the build checks a query, so a query that runs holds its values: build the term from the values themselves"
    end
  end

  @doc """
  Returns the names of every placeholder leaf in the given query term, filter attributes and
  values, view bounds, ordering keys and directions, and include sub-terms included - an
  empty list for a term with concrete values only.
  """
  @spec placeholder_names(Query.t()) :: list(atom)
  def placeholder_names(term) do
    filter_names =
      term.filter
      |> triples()
      |> Enum.flat_map(fn {name, _operator, value} ->
        value_placeholder_names(name) ++ value_placeholder_names(value)
      end)

    bound_names = Enum.flat_map([term.take, term.skip], &value_placeholder_names/1)

    order_names =
      Enum.flat_map(term.sort, fn {key, direction} ->
        value_placeholder_names(key) ++ value_placeholder_names(direction)
      end)

    include_names =
      term.include
      |> Map.values()
      |> Enum.reject(&is_nil/1)
      |> Enum.flat_map(&placeholder_names/1)

    filter_names ++ bound_names ++ order_names ++ include_names
  end

  # Returns every name the given filter clauses read, in order, as {relationships, name} pairs: the
  # compared attribute of every triple, and the one an attribute operand names beside it - the
  # alternatives of a disjunction and the conditions of quantifiers included. An attribute of the
  # row comes with no relationships, an attribute a path reaches with the relationships followed to
  # it, and an attribute a quantifier's condition reads with the relationships to the row it is
  # read on - its source's, or those of the row above it reaches. For readers that need what a
  # filter reads rather than how it compares.
  @doc false
  @spec predicate_references(list(Query.clause())) ::
          list({list(atom), atom | Query.placeholder()})
  def predicate_references(clauses), do: predicate_references(clauses, [[]])

  # Returns the names the given filter clauses read as predicate_references/1 does, resolved through
  # the given prefixes: the relationships to the row the clauses are about, then to each row above
  # it, nearest first - a derived field's query reads its owning row one level out, so its clauses
  # are resolved with the relationships to the set's rows first and those to the owning row next.
  @doc false
  @spec predicate_references(list(Query.clause()), list(list(atom))) ::
          list({list(atom), atom | Query.placeholder()})
  def predicate_references(clauses, prefixes) do
    clauses
    |> resolved_triples(prefixes)
    |> triple_references()
  end

  # Returns the clauses the given data-form predicates build for a row of the given type - what a
  # policy condition and a derived field's condition are built with. Unlike a filter it takes the
  # actor leaf, which a policy condition names the acting user with, so a caller that must not
  # refuses it with refuse_actor!/3 first.
  @doc false
  @spec predicate_triples!(module, Query.predicates()) :: list(Query.clause())
  def predicate_triples!(entity_type, predicates),
    do: predicate_triples!(entity_type, predicates, [])

  # The hints are filter/3's, about the names a policy condition was written with.
  @doc false
  @spec predicate_triples!(module, Query.predicates(), list(name_hint)) :: list(Query.clause())
  def predicate_triples!(entity_type, predicates, hints) when is_list(hints),
    do: scoped_triples!([entity_type], predicates, %{entries: hints, outer_rows: 0})

  # Returns the clauses the given data-form predicates of an update line build, read on a row of the
  # given type with the row after the change one level above it - which {:outer, levels, name} one
  # past the quantifiers around it names. The scope marks that row, since it's no row a hint's depth,
  # a row field or a refusal's count of the rows above a condition is about.
  @doc false
  @spec new_row_triples!(module, Query.policy_predicates(), list(name_hint)) ::
          list(Query.policy_clause())
  def new_row_triples!(entity_type, predicates, hints) when is_list(hints) do
    scope = [entity_type, {:new_row, entity_type}]

    scoped_triples!(scope, predicates, %{entries: hints, outer_rows: 0})
  end

  # A pinned value is only ever a value, never a tuple the stages read as notation of their own.
  @doc false
  @spec pinned_value(any) :: any
  def pinned_value(value) when is_tuple(value) do
    raise MisuseError,
      message:
        "a pinned value can't be a tuple, got: #{inspect(value)} - to compare with another attribute, write its name without the pin"
  end

  def pinned_value(value), do: value

  @doc false
  @spec put_attribute(Entity.t(), keyword | map) :: Entity.t()
  def put_attribute(entity, values) when is_list(values) or is_map(values) do
    entity_type = entity_type!(entity, "put_attribute")

    if is_list(values) and not Keyword.keyword?(values) do
      raise MisuseError,
        message:
          "put_attribute takes a keyword list or a map of attribute values, got: #{inspect(values)}"
    end

    values_map = Map.new(values)

    Enum.each(values_map, fn {name, _value} -> validate_put_name!(name, entity_type) end)

    %Metadata{attribute_ops: recorded_ops} = metadata = entity.__meta__

    # Stages apply in order: a put replaces whatever op the attribute carried - an earlier put or an
    # increment alike.
    ops =
      Enum.reduce(values_map, recorded_ops, fn {name, value}, acc ->
        Map.put(acc, name, {:put, value})
      end)

    entity
    |> Map.merge(values_map)
    |> Map.put(:__meta__, %Metadata{metadata | attribute_ops: ops})
  end

  def put_attribute(_entity, values) do
    raise MisuseError,
      message:
        "put_attribute takes a keyword list or a map of attribute values, got: #{inspect(values)}"
  end

  @doc false
  @spec put_attribute(Entity.t(), atom, any) :: Entity.t()
  def put_attribute(entity, name, value) do
    put_attribute(entity, [{name, value}])
  end

  # Raises when the given data-form predicates hold the actor leaf user_id() lowers to anywhere. The
  # acting user is a value only a policy condition names: a filter, a derived field's query and a
  # derived field's condition mean the same rows whoever asks, so the given subject says which of
  # them refuses it, and the given fix what to write instead. It runs before the triples are built,
  # so the reason comes first, before any check of what the leaf is compared with.
  @doc false
  @spec refuse_actor!(Query.predicates(), String.t(), String.t()) :: :ok
  def refuse_actor!(predicates, subject, fix) do
    if actor_value?(predicates) do
      raise MisuseError,
        message:
          "#{subject} can't name the acting user - only a policy condition can, got: #{inspect(predicates)} - #{fix}"
    end

    :ok
  end

  # Returns every chain of relationships the given filter clauses follow from the queried row, each
  # once, in the order first met: the relationships of a path, and the source of a quantifier - its
  # relationships after those leading to the row it is read on - with what its condition follows
  # behind them. The relationships along a chain may be to-many where a quantifier's source is.
  @doc false
  @spec relationship_chains(list(Query.clause())) :: list(list(atom))
  def relationship_chains(clauses), do: relationship_chains(clauses, [[]])

  # Returns the chains the given filter clauses follow as relationship_chains/1 does, resolved
  # through the given prefixes, as predicate_references/2 resolves names.
  @doc false
  @spec relationship_chains(list(Query.clause()), list(list(atom))) :: list(list(atom))
  def relationship_chains(clauses, prefixes) do
    clauses
    |> chains(prefixes)
    |> Enum.uniq()
  end

  @doc false
  @spec skip(module | Query.t(), non_neg_integer) :: Query.t()
  def skip(query, value) do
    set_view_bound!(query, :skip, value)
  end

  @doc false
  @spec sort(module | Query.t(), atom | list) :: Query.t()
  def sort(query, spec), do: sort(query, spec, [])

  # The hints are filter/3's, about the names the spec was written with.
  @doc false
  @spec sort(module | Query.t(), atom | list, list(name_hint)) :: Query.t()
  def sort(query, spec, hints) when is_list(hints) do
    term = to_term(query)

    entries = order_entries!(spec, term.entity, hints)

    %{term | sort: entries}
  end

  # Returns the query term a derived field's definition reads a set with: the set the given
  # relationships lead to from a row of the given owning entity type. Any relationship may be
  # followed - a to-one, a to-many or an inverse of either kind - and the last one is a set, a
  # to-many or an inverse set. A set before the last relationship makes the rows every path reaches
  # one set, each row once.
  @doc false
  @spec sourced(module, list(atom)) :: Query.t()
  def sourced(owner, chain) do
    if not Reflection.entity?(owner) do
      raise MisuseError,
        message:
          "#{inspect(owner)} is not an entity type module - a derived field's query starts from a row of the entity type declaring it"
    end

    if not is_list(chain) or chain == [] or not Enum.all?(chain, &is_atom/1) do
      raise MisuseError,
        message:
          "a derived field's query is sourced by a list of relationship names, got: #{inspect(chain)}"
    end

    {hops, [set_name]} = Enum.split(chain, -1)

    set_owner_type =
      Enum.reduce(hops, owner, &validate_chain_hop!(&1, &2, "a derived field's query"))

    target = validate_sourced_set!(set_name, set_owner_type)

    %Query{entity: target, source: {owner, chain}}
  end

  @doc false
  @spec take(module | Query.t(), non_neg_integer) :: Query.t()
  def take(query, value) do
    set_view_bound!(query, :take, value)
  end

  # Returns every predicate triple of the given filter clauses, in order, the ones inside a
  # disjunction's alternatives and a quantifier's condition included. Every name is resolved against
  # the queried row: a name a quantifier's condition reads gains the relationships to the row it is
  # read on in front, so it reads as a path - one through the to-many a source ends at. It names
  # the attribute and the type it is declared on, never which of the related rows.
  @doc false
  @spec triples(list(Query.clause())) :: list(Query.predicate())
  def triples(clauses), do: resolved_triples(clauses, [[]])

  @doc false
  @spec trust(Entity.t() | module | Query.t()) :: Entity.t() | Query.t()
  # A query term is a struct too, so the entity-struct clause has to say which struct it means -
  # every other stage takes one or the other, and this one takes both.
  def trust(%{__struct__: entity_type} = entity) when entity_type != Query do
    put_claim(entity, :trust, "trust")
  end

  def trust(query) do
    term = to_term(query)

    %{term | trust: true}
  end

  # Whether the given non-nil value fits an attribute of the given type and declaration options, as
  # a value a query compares the attribute with - what a write stores, as the entity validator
  # judges it, except that a float takes an integer too, the same number as a float when compared.
  # An integer is bounded as an integer attribute's value is: a bigger one is a driver error on the
  # server and no exact number in the browser.
  @spec value_fits?(any, atom, keyword) :: boolean
  defp value_fits?(value, :float, _opts) do
    is_float(value) or Validator.attribute_value_valid?(value, :integer)
  end

  defp value_fits?(value, type, opts), do: Validator.attribute_value_valid?(value, type, opts)

  # Returns every name the given data-form predicates spell, in order, without judging any of them:
  # each key, the name an {:attribute, name} operand carries bare, under an operator or in a list of
  # operator tuples, what the lists of an or: entry spell - a path as its list - and a quantifier's
  # source, a single relationship as its name. For readers of predicates no entity type was asked
  # about yet, such as the hint a build gives for a filter no entity type admits.
  @doc false
  @spec written_names(list) :: list(atom | Query.path())
  def written_names(predicates) do
    Enum.flat_map(predicates, fn
      {:or, alternatives} when is_list(alternatives) ->
        if Enum.all?(alternatives, &is_list/1) do
          Enum.flat_map(alternatives, &written_names/1)
        else
          [:or]
        end

      # A quantifier's condition names another type's attributes, so only its source is the
      # queried type's - a source read on a row above has nothing of the queried type to name.
      {quantifier, {source, predicates}}
      when quantifier in @quantifiers and is_list(predicates) and
             (is_list(source) or (is_tuple(source) and elem(source, 0) == :outer)) ->
        if is_list(source) and source != [], do: [written_source(source)], else: []

      {name, value} when is_atom(name) ->
        [name | written_operand_names(value)]

      {name, value} when is_list(name) ->
        if path?(name), do: [name | written_operand_names(value)], else: []

      _entry ->
        []
    end)
  end

  # Whether data-form predicates hold the actor leaf anywhere - as a value, an operand, a
  # membership element, inside a disjunction or a quantifier's condition - or ask whether a user is
  # logged in, which asks about the acting user too. No attribute value is a one-element tuple, so
  # neither can be anything else.
  defp actor_value?({:actor}), do: true

  defp actor_value?({:logged_in}), do: true

  defp actor_value?(list) when is_list(list), do: Enum.any?(list, &actor_value?/1)

  defp actor_value?(tuple) when is_tuple(tuple) do
    tuple
    |> Tuple.to_list()
    |> actor_value?()
  end

  defp actor_value?(_value), do: false

  # A path is defined where it ends, so its last name is looked up on the type its relationships
  # lead to.
  defp attribute_definition(entity_type, name) do
    {subject_type, subject_name} = subject(entity_type, name)

    definitions =
      subject_type.__attributes__() ++
        subject_type.__system_attributes__() ++ derived_value_definitions(subject_type)

    Enum.find(definitions, fn {definition_name, _type, _opts} ->
      definition_name == subject_name
    end)
  end

  defp attribute_names(entity_type) do
    definitions = entity_type.__attributes__() ++ entity_type.__system_attributes__()

    definitions
    |> Enum.map(fn {name, _type, _opts} -> name end)
    |> Enum.sort()
  end

  # The name an attribute operand reads, as a comparison or a search holds it - nil for any other
  # value.
  defp attribute_operand({:attribute, other}), do: other

  defp attribute_operand({operator, {:attribute, other}})
       when operator in @equality_operators or operator in @ordering_operators or
              operator in @search_operators,
       do: other

  defp attribute_operand({operator, {:attribute, other}, _opts})
       when operator in @search_operators,
       do: other

  defp attribute_operand(_value), do: nil

  defp attribute_operator({:attribute, _other}), do: :==

  defp attribute_operator({operator, {:attribute, _other}}), do: operator

  defp attribute_operator({operator, {:attribute, _other}, _opts}), do: operator

  # The operand may be read on another row than the predicate's own name - inside a quantifier, one
  # side can be the related row's and the other a row's above it - so each is looked up where it
  # lives.
  defp attribute_triple!(name, operator, other, entity_type, scope, hint \\ nil) do
    if operator in @ordering_operators do
      validate_orderable_attribute!(name, entity_type, operator)
    end

    if operator in @search_operators do
      validate_searchable_attribute!(name, entity_type, operator)
    end

    other_type = name_type!(scope, other)

    validate_operand_name!(other, other_type, hint)
    validate_comparable_attributes!(name, other, operator, entity_type, other_type)

    # Two compared attributes share a type, so the operand is orderable or searchable when the name
    # is - unless it is a derived string, which has no stored sort key or search forms.
    cond do
      operator in @ordering_operators ->
        validate_orderable_attribute!(other, other_type, operator)

      operator in @search_operators ->
        validate_searchable_attribute!(other, other_type, operator)

      true ->
        :ok
    end

    {name, operator, {:attribute, other}}
  end

  # A name the query macros left a fix for, or one another row in scope declares, is refused with
  # what reads it. An operand's fix comes ahead of the key - an unknown right side reading a
  # variable stays unknown whichever way the two are swapped - and any other refusal in the order
  # the triple makes it, an operand's row hint handed to the triple. A key's fix is about a
  # comparison with a name, the only one the macros leave it for, so a membership of the same name
  # doesn't take it.
  defp attribute_triples!(scope, {name, value}, name_hints) do
    entity_type = name_type!(scope, name)
    other = attribute_operand(value)
    key_fix = if other, do: name_hint(name_hints, :key, name, scope)

    # A row out of the scope's reach is the triple's to refuse, after the key, as it always was.
    other_type = if other != nil, do: name_type(scope, other)
    operand_fix = validate_fixed_operand!(other, other_type, name_hints, scope)

    validate_predicate_name!(
      local_name(name),
      entity_type,
      key_fix || row_hint(name_hints, :key, name, entity_type, scope)
    )

    # An operand another row declares is refused where the triple checks it, with that row's hint.
    case operand_fix == nil and other_type != nil and
           row_hint(name_hints, :operand, other, other_type, scope) do
      hint when is_binary(hint) ->
        [attribute_triple!(name, attribute_operator(value), other, entity_type, scope, hint)]

      _no_hint ->
        predicate_triples!(name, value, entity_type, scope)
    end
  end

  # Names reach type lookups already validated, so a name matching no attribute definition
  # is a to-one reference field - every reference column carries the entity id type.
  defp attribute_type(entity_type, name) do
    case attribute_definition(entity_type, name) do
      {_name, type, _opts} -> type
      nil -> :id
    end
  end

  # The relationship chains the given clauses follow, resolved against the queried row - a
  # quantifier's source before what its condition follows.
  defp chains(clauses, prefixes) do
    Enum.flat_map(clauses, fn
      {:or, alternatives} ->
        Enum.flat_map(alternatives, &chains(&1, prefixes))

      {quantifier, {source, inner}} when quantifier in @quantifiers ->
        chain = source_chain(source, prefixes)

        [chain | chains(inner, [chain | prefixes])]

      {name, _operator, operand} ->
        [name, operand_name(operand)]
        |> Enum.map(&resolved_name(&1, prefixes))
        |> Enum.flat_map(&name_relationships/1)

      {:logged_in} ->
        []
    end)
  end

  # Two attributes of one row as a message names them, the row's type said once - or of two rows,
  # each with its own.
  defp compared_attributes(name, other, entity_type, entity_type) do
    "attribute #{inspect_name(name)} with attribute #{inspect_name(other)} in #{inspect(entity_type)}"
  end

  defp compared_attributes(name, other, entity_type, other_entity_type) do
    "attribute #{inspect_name(name)} in #{inspect(entity_type)} with attribute #{inspect_name(other)} in #{inspect(other_entity_type)}"
  end

  # A query in a module attribute is built while its module compiles, when the entity type it starts
  # from may still be compiling, or be compiled but not loaded yet. The wait is a hard one, so an
  # entity type that can't finish compiling fails the build with its own error, not with a refusal
  # of the query. Outside a compile there is no wait, only an attempt to load the module.
  defp compiled_entity?(query) do
    if Reflection.alias?(query) do
      Code.ensure_compiled!(query)
      Reflection.entity?(query)
    else
      false
    end
  rescue
    ArgumentError -> false
  end

  defp constraint_tuple?({operator, _operand}), do: is_atom(operator)

  defp constraint_tuple?({operator, _operand, _opts}), do: operator in @search_operators

  defp constraint_tuple?(_value), do: false

  # A counter is an integer attribute that always holds a number: an optional one can be nil, and
  # there is nothing to add to nil.
  defp counter_attribute_names(entity_type) do
    entity_type.__attributes__()
    |> Enum.reject(fn {_name, _type, opts} -> Keyword.get(opts, :optional) == true end)
    |> integer_names()
  end

  # The derived field of the given name holding rows - one or a set - nil for any other name.
  defp derived_rows_definition(entity_type, name) do
    case List.keyfind(entity_type.__derived__(), name, 0) do
      {_name, type, _opts} = definition when is_list(type) -> definition
      {_name, type, _opts} = definition -> if Reflection.alias?(type), do: definition
      nil -> nil
    end
  end

  # What a derived field holds, as a message names it: one row or a set of them.
  defp derived_rows_spelled({_name, [_target], _opts}), do: "a set of rows"

  defp derived_rows_spelled({_name, _target, _opts}), do: "one row"

  # The element type of the derived set of the given name, refusing a derived field that holds no
  # set with the given reason, nil for a name that is no derived field.
  defp derived_set_target(name, entity_type, reason) do
    case List.keyfind(entity_type.__derived__(), name, 0) do
      {_name, [target], _opts} ->
        target

      {_name, type, _opts} = definition ->
        held =
          if Reflection.alias?(type),
            do: derived_rows_spelled(definition),
            else: "a #{inspect(type)} value"

        raise MisuseError,
          message:
            "#{inspect(name)} is a derived field holding #{held} in #{inspect(entity_type)} - #{reason}"

      nil ->
        nil
    end
  end

  # Whether a name is a derived string: a computed string has no stored sort key or folded form, so
  # it is not ordered or searched.
  defp derived_string?(entity_type, name) do
    {subject_type, subject_name} = subject(entity_type, name)

    match?({_name, :string, _opts}, List.keyfind(subject_type.__derived__(), subject_name, 0))
  end

  # The derived fields holding a value of an attribute type, declared the way an attribute is.
  defp derived_value_definitions(entity_type) do
    Enum.reject(entity_type.__derived__(), fn {_name, type, _opts} ->
      is_list(type) or Reflection.alias?(type)
    end)
  end

  defp derived_value_names(entity_type) do
    entity_type
    |> derived_value_definitions()
    |> Enum.map(fn {name, _type, _opts} -> name end)
  end

  # One alternative says what its predicates say alone, and an empty one says nothing at all - it
  # would make the disjunction hold for every row - so neither is a disjunction, and every executor
  # is spared both shapes. The lowering never produces either. An alternative asking whether a user
  # is logged in says something, so it counts as non-empty.
  defp disjunction!(scope, alternatives, name_hints) do
    if length(alternatives) < 2 do
      raise MisuseError,
        message:
          "a disjunction takes a list of at least two predicate lists, got: #{inspect(alternatives)}"
    end

    Enum.each(alternatives, fn alternative ->
      asked = Enum.reject(alternative, &(&1 == {:logged_in}))
      named = if new_row_top?(scope), do: Enum.reject(asked, &new_row_check?/1), else: asked

      if alternative == [] or not filterable_predicates?(named) do
        raise MisuseError,
          message:
            "an alternative of a disjunction is a non-empty list of name and value pairs, got: #{inspect(alternative)}"
      end
    end)

    {:or, Enum.map(alternatives, &scoped_triples!(scope, &1, name_hints))}
  end

  # The id of the entity an edge stage was handed, which is given as the entity or as its id. An id
  # doesn't tell the type of what it names, but an entity does, so one of another type is refused.
  defp edge_target_id!(target_id, _relationship_name, _entity_type, _stage)
       when is_binary(target_id),
       do: target_id

  defp edge_target_id!(%{__struct__: given_type} = target, relationship_name, entity_type, stage) do
    target_type = Entity.related_type(entity_type, relationship_name)

    cond do
      not Reflection.entity?(given_type) ->
        raise_not_edge_target!(target, stage)

      given_type != target_type ->
        raise MisuseError,
          message:
            "#{stage} takes a #{inspect(target_type)} for #{inspect(relationship_name)} of #{inspect(entity_type)}, got a #{inspect(given_type)}"

      target.id == nil ->
        raise MisuseError,
          message: "#{stage} takes an entity with an id, got a #{inspect(given_type)} without one"

      is_binary(target.id) ->
        target.id

      true ->
        raise_not_edge_target!(target, stage)
    end
  end

  defp edge_target_id!(target, _relationship_name, _entity_type, stage),
    do: raise_not_edge_target!(target, stage)

  # A stage on an entity struct: the struct's type, or a refusal naming the stage and printing what
  # it was handed - a query term passed where its rows belong prints as the term.
  defp entity_type!(%{__struct__: entity_type} = subject, stage) do
    if Reflection.entity?(entity_type) do
      entity_type
    else
      raise_not_entity_struct!(subject, stage)
    end
  end

  defp entity_type!(subject, stage), do: raise_not_entity_struct!(subject, stage)

  defp enum_values(entity_type, name) do
    {_name, :enum, opts} = attribute_definition(entity_type, name)

    Keyword.fetch!(opts, :values)
  end

  defp equality_triple!(name, operator, operand, entity_type) do
    if is_list(operand) or is_tuple(operand) or is_struct(operand, Range) do
      raise MisuseError,
        message:
          "invalid operand #{inspect(operand)} for operator #{inspect(operator)} on attribute #{inspect_name(name)}"
    end

    validate_operand_value!(name, operand, entity_type)

    {name, operator, operand}
  end

  defp filterable_names(entity_type) do
    Enum.sort(
      attribute_names(entity_type) ++
        reference_field_names(entity_type) ++ derived_value_names(entity_type)
    )
  end

  # Keyword.keyword?/1 with placeholder keys, paths and names of a row above admitted - a
  # placeholder names an attribute nobody knows yet, a path one of a related row, and
  # {:outer, levels, name} one of the row a number of quantifiers out.
  defp filterable_predicates?(predicates) when is_list(predicates) do
    Enum.all?(predicates, fn
      {%Placeholder{}, _value} -> true
      {name, _value} when is_atom(name) -> true
      {{:outer, levels, name}, _value} when is_integer(levels) -> local_name?(name)
      {name, _value} -> path?(name)
      _entry -> false
    end)
  end

  defp filterable_predicates?(_predicates), do: false

  # Whether the given name is a field the framework alone sets on the given type's jobs. It comes
  # before the relationships, so that one isn't answered with advice to set its reference, which
  # the update refuses too.
  defp framework_field?(name, entity_type) do
    Reflection.job?(entity_type) and name in Job.framework_field_names()
  end

  defp hint_suffix(nil), do: ""

  defp hint_suffix(hint), do: " - #{hint}"

  defp include_hint(hints, name) do
    Enum.find_value(hints, fn
      {:include, 0, ^name, fix, _spellings} when is_binary(fix) -> fix
      _entry -> nil
    end)
  end

  defp include_spec_entry!(term, name, hints) when is_atom(name) do
    include(term, name, hints)
  end

  # A function would narrow the set, which is what a derived field does - refused naming one.
  defp include_spec_entry!(_term, {name, function} = entry, _hints)
       when is_atom(name) and is_function(function) do
    raise MisuseError,
      message:
        "invalid include spec entry #{inspect(entry)} - include takes names and paths - a narrowed, ordered or bounded set is a derived field: derived :open_tasks, [Task], fn tasks -> filter(tasks, ...) end"
  end

  # The macros leave hints for bare names only, so a hint of this name is another element's.
  defp include_spec_entry!(term, {name, nested_spec}, _hints) when is_atom(name) do
    sub_term = nested_sub_term!(term.entity, name, nested_spec)

    %{term | include: put_included(term.include, name, sub_term)}
  end

  defp include_spec_entry!(_term, entry, _hints) do
    raise MisuseError,
      message:
        "invalid include spec entry #{inspect(entry)} - use a relationship name or a {name, spec} pair"
  end

  defp includable_definitions(entity_type) do
    Enum.concat(entity_type.__relationships__(), entity_type.__inverse_relationships__())
  end

  defp included_derived(name, entity_type) do
    case List.keyfind(entity_type.__derived__(), name, 0) do
      {_name, [target], _opts} ->
        {target, :derived_rows}

      {_name, type, _opts} ->
        {type, if(Reflection.alias?(type), do: :derived_rows, else: :derived_value)}

      nil ->
        nil
    end
  end

  defp included_kind(entity_type, name) do
    {_target, kind} = validate_included_name!(name, entity_type)

    kind
  end

  # What an include of the given name holds: nil for a derived value, which has nothing under it,
  # or the related type's whole term.
  defp included_sub_term!(entity_type, name, hint) do
    case validate_included_name!(name, entity_type, hint) do
      {_type, :derived_value} -> nil
      {target, _kind} -> to_term(target)
    end
  end

  # A range as it was written, an end only the run knows as its pin.
  defp inspect_range(%Range{first: first, last: last} = range) do
    if is_struct(first, Placeholder) or is_struct(last, Placeholder) do
      "#{inspect_range_end(first)}..#{inspect_range_end(last)}"
    else
      inspect(range)
    end
  end

  defp inspect_range_end(%Placeholder{name: :pinned}), do: "^(...)"

  defp inspect_range_end(%Placeholder{name: name}), do: "^#{name}"

  defp inspect_range_end(value), do: inspect(value)

  defp integer_names(definitions) do
    definitions
    |> Enum.filter(fn {_name, type, _opts} -> type == :integer end)
    |> Enum.map(fn {name, _type, _opts} -> name end)
  end

  defp inverse_relationship_names(entity_type) do
    Enum.map(entity_type.__inverse_relationships__(), fn {name, _type, _opts} -> name end)
  end

  # Where the write an inverse reads goes instead: the reference field of the related row for an
  # inverse of a to-one, the related row's own edge for an inverse of a to-many.
  defp inverse_write_fix(entity_type, name, stage) do
    inverse = Entity.inverse_relationship(entity_type, name)
    row = "the #{inspect(inverse.target)} row"

    if inverse.reference? do
      "set that reference on #{row} via put_attribute(:#{inverse.forward}_id, id)"
    else
      "record the edge on #{row} via #{stage}(:#{inverse.forward}, id)"
    end
  end

  defp joined_name([], name), do: name

  defp joined_name(prefix, name), do: prefix ++ List.wrap(name)

  # A name as the row it lives on declares it - an attribute or a path - whichever row that is.
  defp local_name({:outer, _levels, name}), do: name

  defp local_name(name), do: name

  defp local_name?(name), do: is_atom(name) or path?(name)

  # Two includes of one relationship are one include: what each includes merges, by the same rule
  # all the way down.
  defp merged_sub_term(nil, nil), do: nil

  defp merged_sub_term(included, sub_term) do
    merged_include =
      Enum.reduce(sub_term.include, included.include, fn {nested_name, nested_sub_term}, acc ->
        put_included(acc, nested_name, nested_sub_term)
      end)

    %{included | include: merged_include}
  end

  defp moved_value(entity, name, entity_type, delta, stage) do
    case Map.fetch!(entity, name) do
      value when is_integer(value) ->
        value + delta

      nil ->
        raise MisuseError,
          message:
            "#{inspect(name)} in #{inspect(entity_type)} holds nil - a counter always holds a number, so there is nothing for #{stage} to move - read the row first, or give the attribute a default"

      %ServerOnly{} ->
        raise MisuseError,
          message:
            "#{inspect(name)} in #{inspect(entity_type)} holds %Hologram.Entity.ServerOnly{}, not a number - read the row first"
    end
  end

  # The quantifiers a clause is nested in: the rows of the scope past the term's own, the rows
  # outside its clauses and an update line's row after the change left out.
  defp hint_depth(%{outer_rows: outer_rows}, scope) do
    length(written_rows(scope)) - 1 - outer_rows
  end

  # The fix the query macros left for the name written in the given position at the depth the
  # scope says, if any - the depth being the quantifiers the clause is nested in, which the scope
  # holds after the rows outside the term's clauses.
  defp name_hint(%{entries: entries} = name_hints, position, name, scope) do
    depth = hint_depth(name_hints, scope)

    Enum.find_value(entries, fn
      {^position, ^depth, ^name, fix, _spellings} when is_binary(fix) -> fix
      _entry -> nil
    end)
  end

  defp name_level({:outer, levels, _name}), do: levels

  defp name_level(_name), do: 0

  # The relationships a resolved name follows - none for an attribute of the queried row, a
  # placeholder or no name at all.
  defp name_relationships([_hop, _name | _rest] = path) do
    [Enum.drop(path, -1)]
  end

  defp name_relationships(_name), do: []

  # name_type!/2 without the refusal - nil for a row out of the scope's reach.
  defp name_type(scope, {:outer, levels, _name}) do
    if is_integer(levels) and levels >= 1 and levels < length(scope) do
      scope
      |> Enum.at(levels)
      |> scope_row_type()
    end
  end

  defp name_type(scope, _name), do: hd(scope)

  # The type a name is declared on: the row the clauses are about, or for {:outer, levels, name} the
  # row that many quantifiers out, which the scope holds after it.
  defp name_type!(scope, {:outer, levels, _name} = name) do
    if is_integer(levels) and levels >= 1 and levels < length(scope) do
      scope
      |> Enum.at(levels)
      |> scope_row_type()
    else
      rows_above = length(written_rows(scope)) - 1

      raise MisuseError,
        message:
          "#{inspect(name)} names no row above the condition it stands in, which has #{rows_spelled(rows_above)} above it - {:outer, levels, name} reads the row levels quantifiers out, from 1 up to the outermost row"
    end
  end

  defp name_type!(scope, _name), do: hd(scope)

  # What an include of the given name holds with what the nested spec names included under it - a
  # derived value has nothing under it.
  defp nested_sub_term!(entity_type, name, nested_spec) do
    case validate_included_name!(name, entity_type) do
      {type, :derived_value} ->
        raise MisuseError,
          message:
            "#{inspect(name)} is a #{inspect(type)} derived field in #{inspect(entity_type)} - nothing is included under it"

      {target, _kind} ->
        target
        |> to_term()
        |> include(nested_spec)
    end
  end

  defp normalize_membership_values(values) do
    Enum.map(values, fn
      %Placeholder{name: placeholder_name} -> {:placeholder, placeholder_name}
      value -> value
    end)
  end

  defp normalized_clause({:or, alternatives}) do
    sorted_alternatives =
      alternatives
      |> Enum.map(&normalized_filter/1)
      |> Enum.sort()

    {:or, sorted_alternatives}
  end

  defp normalized_clause({quantifier, {source, clauses}}) when quantifier in @quantifiers do
    {quantifier, {source, normalized_filter(clauses)}}
  end

  defp normalized_clause(triple), do: triple

  defp normalized_includes(term) do
    Map.new(term.include, fn
      {name, nil} ->
        {name, nil}

      {name, sub_term} ->
        ordered_sub_term = with_declared_order(sub_term, term.entity, name)

        {name, normalized_sub_term(ordered_sub_term, included_kind(term.entity, name))}
    end)
  end

  defp normalized_order(term) do
    ordering_keys = Enum.map(term.sort, fn {name, _direction} -> name end)

    cond do
      term.cardinality == :count -> []
      :id in ordering_keys -> term.sort
      true -> List.insert_at(term.sort, -1, {:id, :asc})
    end
  end

  defp normalized_sub_term(sub_term, :to_many), do: normalized_term(sub_term)

  # A to-one embeds one row, and a derived field's rows are the ones its definition states, so
  # neither carries an order of its own - only what it includes is normalized.
  defp normalized_sub_term(sub_term, kind) when kind in [:derived_rows, :to_one] do
    %{sub_term | include: normalized_includes(sub_term)}
  end

  defp normalized_term(term) do
    ordered_term = with_source_order(term)

    %{
      ordered_term
      | filter: normalized_filter(ordered_term.filter),
        include: normalized_includes(ordered_term),
        sort: normalized_order(ordered_term)
    }
  end

  defp operand_name({:attribute, name}), do: name

  defp operand_name(_operand), do: nil

  defp order_direction!(%Placeholder{name: placeholder_name}, _key),
    do: {:placeholder, placeholder_name}

  defp order_direction!(direction, _key) when direction in @directions, do: direction

  defp order_direction!(direction, key) do
    raise MisuseError,
      message:
        "invalid direction #{inspect(direction)} for attribute #{inspect(key)} - use :asc or :desc"
  end

  # A pinned sort spec is either a single ordering key or a whole spec list at run time - the build
  # check cannot tell which, and does not need to: it checks the term's ordering only when the
  # spec is written out. One entry stands for whatever arrives.
  defp order_entries!(%Placeholder{name: placeholder_name}, _entity_type, _hints) do
    [{{:placeholder, placeholder_name}, :asc}]
  end

  defp order_entries!(name, entity_type, hints) when is_atom(name) do
    [order_entry!(name, entity_type, hints)]
  end

  defp order_entries!(spec, entity_type, hints) when is_list(spec) do
    Enum.map(spec, &order_entry!(&1, entity_type, hints))
  end

  defp order_entries!(spec, _entity_type, _hints) do
    raise MisuseError,
      message: "sort spec must be an attribute name or a list, got: #{inspect(spec)}"
  end

  defp order_entry!({name, direction}, entity_type, hints) when is_atom(name) do
    validate_attribute_name!(name, entity_type, "ordered", sort_hint(hints, name))

    {name, order_direction!(direction, name)}
  end

  defp order_entry!({%Placeholder{name: placeholder_name}, direction}, _entity_type, _hints) do
    key = {:placeholder, placeholder_name}

    {key, order_direction!(direction, key)}
  end

  defp order_entry!(%Placeholder{name: placeholder_name}, _entity_type, _hints) do
    {{:placeholder, placeholder_name}, :asc}
  end

  defp order_entry!(name, entity_type, hints) when is_atom(name) do
    validate_attribute_name!(name, entity_type, "ordered", sort_hint(hints, name))

    {name, :asc}
  end

  defp order_entry!(entry, _entity_type, _hints) do
    raise MisuseError,
      message:
        "invalid sort entry #{inspect(entry)} - use an attribute name or an {attribute, :asc | :desc} tuple"
  end

  defp ordering_triple!(name, operator, operand, entity_type) do
    validate_orderable_attribute!(name, entity_type, operator)

    if is_nil(operand) or is_list(operand) or is_tuple(operand) or is_struct(operand, Range) do
      raise MisuseError,
        message:
          "invalid operand #{inspect(operand)} for operator #{inspect(operator)} on attribute #{inspect_name(name)}"
    end

    validate_operand_value!(name, operand, entity_type)

    {name, operator, operand}
  end

  # The query reads the owning row's fields through the function's arguments, pinned - which only
  # the right side of a comparison takes.
  defp owner_row_hint(scope, position, name, 1) do
    owner = List.last(scope)

    if name in filterable_names(owner) do
      fix =
        if position == :operand,
          do: "add it to the function's head and pin it: ^#{name}",
          else:
            "its fields are read through the function's arguments, pinned on the right side of a comparison"

      "#{inspect(owner)}, the row the derived field is computed for, declares #{name} - #{fix}"
    end
  end

  defp owner_row_hint(_scope, _position, _name, 0), do: nil

  # The skip a page produces depends on both options, so a placeholder in either makes it one too -
  # named for whichever option it varies with, page first. Nothing ever turns a leaf back into a
  # value: both tiers call the real builder with the component's real props, so the skip that runs
  # is the computed one.
  defp paginate_skip(%Placeholder{} = page, _size), do: page

  defp paginate_skip(_page, %Placeholder{} = size), do: size

  defp paginate_skip(page, size), do: (page - 1) * size

  defp path?([_hop, _name | _rest] = names), do: Enum.all?(names, &is_atom/1)

  defp path?(_name), do: false

  # Nothing about a placeholder-keyed predicate can be checked - the attribute is unknown, so its type,
  # its operators and its operand's shape are all unknown with it. The triple records what was
  # written, and the real builder validates for real at run time, once the attribute is known. Only
  # a search's options don't depend on the attribute, so those are checked.
  #
  # A bare attribute operand is an equality, as it is under an attribute's own name - read as an
  # operator tuple, it would store :attribute where the operator goes.
  defp placeholder_key_triple(placeholder_name, {:attribute, _other} = operand) do
    {{:placeholder, placeholder_name}, :==, operand}
  end

  defp placeholder_key_triple(placeholder_name, {operator, value}) when is_atom(operator) do
    {{:placeholder, placeholder_name}, operator, placeholder_operand(value)}
  end

  defp placeholder_key_triple(placeholder_name, {operator, value, opts})
       when operator in @search_operators do
    key = {:placeholder, placeholder_name}

    {key, search_operator!(key, operator, opts), placeholder_operand(value)}
  end

  defp placeholder_key_triple(placeholder_name, value) do
    {{:placeholder, placeholder_name}, :==, placeholder_operand(value)}
  end

  defp placeholder_operand(%Placeholder{name: placeholder_name}),
    do: {:placeholder, placeholder_name}

  defp placeholder_operand(values) when is_list(values), do: normalize_membership_values(values)

  defp placeholder_operand(value), do: value

  defp plain_value?(value) do
    not is_tuple(value) and not is_list(value) and not is_struct(value, Range)
  end

  defp predicate_triples!(name, {:in, %Range{} = range}, entity_type, scope) do
    predicate_triples!(name, range, entity_type, scope)
  end

  defp predicate_triples!(name, %Range{} = range, entity_type, _scope) do
    validate_membership_range!(range, name, entity_type)

    [
      {name, :>=, placeholder_operand(range.first)},
      {name, :<=, placeholder_operand(range.last)}
    ]
  end

  defp predicate_triples!(name, %Placeholder{name: placeholder_name}, _entity_type, _scope) do
    [{name, :==, {:placeholder, placeholder_name}}]
  end

  defp predicate_triples!(
         name,
         {operator, %Placeholder{name: placeholder_name}},
         entity_type,
         _scope
       )
       when is_atom(operator) do
    cond do
      operator in @equality_operators or operator in @membership_operators ->
        [{name, operator, {:placeholder, placeholder_name}}]

      operator in @ordering_operators ->
        validate_orderable_attribute!(name, entity_type, operator)
        [{name, operator, {:placeholder, placeholder_name}}]

      operator in @search_operators ->
        validate_searchable_attribute!(name, entity_type, operator)
        [{name, operator, {:placeholder, placeholder_name}}]

      true ->
        raise_unknown_operator!(operator, name)
    end
  end

  defp predicate_triples!(name, %RowField{} = row_field, entity_type, scope) do
    [row_field_triple!(name, :==, row_field, entity_type, scope)]
  end

  defp predicate_triples!(name, {operator, %RowField{} = row_field}, entity_type, scope)
       when operator in @equality_operators or operator in @ordering_operators or
              operator in @search_operators do
    [row_field_triple!(name, operator, row_field, entity_type, scope)]
  end

  defp predicate_triples!(name, {:attribute, other}, entity_type, scope)
       when is_atom(other) or is_list(other) or
              (is_tuple(other) and tuple_size(other) == 3 and elem(other, 0) == :outer) do
    [attribute_triple!(name, :==, other, entity_type, scope)]
  end

  defp predicate_triples!(name, {operator, {:attribute, other}}, entity_type, scope)
       when (operator in @equality_operators or operator in @ordering_operators or
               operator in @search_operators) and
              (is_atom(other) or is_list(other) or
                 (is_tuple(other) and tuple_size(other) == 3 and elem(other, 0) == :outer)) do
    [attribute_triple!(name, operator, other, entity_type, scope)]
  end

  defp predicate_triples!(name, {:actor}, entity_type, _scope) do
    validate_actor_attribute!(name, entity_type)

    [{name, :==, {:actor}}]
  end

  defp predicate_triples!(name, {operator, {:actor}}, entity_type, _scope)
       when operator in @equality_operators do
    validate_actor_attribute!(name, entity_type)

    [{name, operator, {:actor}}]
  end

  defp predicate_triples!(name, {operator, operand}, entity_type, _scope)
       when is_atom(operator) do
    cond do
      operator in @equality_operators ->
        [equality_triple!(name, operator, operand, entity_type)]

      operator in @membership_operators ->
        validate_membership_list!(operand, name, operator)
        Enum.each(operand, &validate_operand_value!(name, &1, entity_type))
        [{name, operator, normalize_membership_values(operand)}]

      operator in @ordering_operators ->
        [ordering_triple!(name, operator, operand, entity_type)]

      operator in @search_operators ->
        [search_triple!(name, operator, operand, entity_type)]

      true ->
        raise_unknown_operator!(operator, name)
    end
  end

  # An exact search is checked as the loose one, so that a refusal names the operator as it was
  # written, and only the triple holds the exact operator.
  defp predicate_triples!(name, {operator, operand, opts}, entity_type, scope)
       when operator in @search_operators do
    triple_operator = search_operator!(name, operator, opts)

    [{^name, ^operator, triple_operand}] =
      predicate_triples!(name, {operator, operand}, entity_type, scope)

    [{name, triple_operator, triple_operand}]
  end

  defp predicate_triples!(name, value, _entity_type, _scope) when is_tuple(value) do
    raise MisuseError,
      message: "invalid filter value #{inspect(value)} for attribute #{inspect_name(name)}"
  end

  defp predicate_triples!(name, values, entity_type, scope) when is_list(values) do
    cond do
      values == [] ->
        raise MisuseError,
          message: "filter list for attribute #{inspect_name(name)} must not be empty"

      Enum.all?(values, &constraint_tuple?/1) ->
        Enum.flat_map(values, fn value -> predicate_triples!(name, value, entity_type, scope) end)

      Enum.all?(values, &plain_value?/1) ->
        validate_membership_list!(values, name, :in)
        Enum.each(values, &validate_operand_value!(name, &1, entity_type))
        [{name, :in, normalize_membership_values(values)}]

      true ->
        raise MisuseError,
          message:
            "invalid filter list #{inspect(values)} for attribute #{inspect_name(name)} - use either a membership list of plain values or a list of operator tuples"
    end
  end

  defp predicate_triples!(name, value, entity_type, _scope) do
    validate_operand_value!(name, value, entity_type)

    [{name, :==, value}]
  end

  # A second claim is refused here, where it is written - a struct carrying two authorities would
  # have to pick one at the write, silently.
  defp put_claim(entity, claim, stage) do
    entity_type = entity_type!(entity, stage)

    %Metadata{claim: recorded_claim} = metadata = entity.__meta__

    if recorded_claim != nil do
      raise MisuseError,
        message:
          "#{inspect(entity_type)} already carries a claim (#{inspect(recorded_claim)}) - a write claims exactly one authority"
    end

    Map.put(entity, :__meta__, %Metadata{metadata | claim: claim})
  end

  # The two counter stages share everything but the sign they record. A sum that reaches zero is
  # dropped rather than recorded: a delta of nothing is not a change, and the wire refuses one.
  defp put_delta(entity, name, amount, sign, stage) do
    entity_type = entity_type!(entity, stage)

    validate_delta_name!(name, entity_type, stage)
    validate_amount!(amount, stage)

    %Metadata{attribute_ops: ops} = metadata = entity.__meta__

    case Map.get(ops, name) do
      # Stages apply in order: an increment after a put folds into the value, so the attribute
      # keeps one op.
      {:put, value} when is_integer(value) ->
        put_attribute(entity, name, value + sign * amount)

      {:put, value} ->
        raise MisuseError,
          message:
            "#{inspect(name)} in #{inspect(entity_type)} carries a put value that is not an integer (#{inspect(value)}) - #{stage} cannot move it"

      recorded ->
        delta = recorded_increment(recorded) + sign * amount

        recorded_ops =
          if delta == 0, do: Map.delete(ops, name), else: Map.put(ops, name, {:increment, delta})

        # The field previews the result the way a put value does - only the recorded amount is
        # written, so the row still computes the value from whatever it holds at the write.
        entity
        |> Map.put(name, moved_value(entity, name, entity_type, sign * amount, stage))
        |> Map.put(:__meta__, %Metadata{metadata | attribute_ops: recorded_ops})
    end
  end

  defp put_included(include, name, sub_term) do
    case Map.fetch(include, name) do
      {:ok, included} -> Map.put(include, name, merged_sub_term(included, sub_term))
      :error -> Map.put(include, name, sub_term)
    end
  end

  # The two edge stages share everything but the operation they record. The op is recorded under the
  # target's id, so an entity and its id name one edge.
  defp put_relationship_op(entity, relationship_name, target, op, stage) do
    entity_type = entity_type!(entity, stage)

    validate_edge_relationship_name!(relationship_name, entity_type, stage)

    target_id = edge_target_id!(target, relationship_name, entity_type, stage)

    %Metadata{relationship_ops: relationship_ops} = metadata = entity.__meta__

    recorded_ops = Map.put(relationship_ops, {relationship_name, target_id}, op)

    Map.put(entity, :__meta__, %Metadata{metadata | relationship_ops: recorded_ops})
  end

  # The source decides the related type the predicates are about, and the rows above them stay in
  # the scope, nearest first.
  defp quantifier!(scope, quantifier, {source, predicates} = value, name_hints) do
    {source_type, hops} = source_start!(scope, source)
    related_type = validate_source!(hops, source_type)

    if not filterable_predicates?(Enum.reject(predicates, &(&1 == {:logged_in}))) do
      raise MisuseError,
        message:
          "a quantifier's condition is a list of name and value pairs, got: #{inspect(predicates)}"
    end

    if quantifier == :all and predicates == [] do
      raise MisuseError,
        message:
          "all takes a condition - all over no condition says nothing, got: #{inspect(value)}"
    end

    {quantifier, {source, scoped_triples!([related_type | scope], predicates, name_hints)}}
  end

  defp quantifier_value?({source, predicates}) when is_list(predicates) do
    is_list(source) or match?({:outer, _levels, _hops}, source)
  end

  defp quantifier_value?(_value), do: false

  @spec raise_not_edge_target!(any, String.t()) :: no_return
  defp raise_not_edge_target!(target, stage) do
    raise MisuseError, message: "#{stage} takes an entity or an id, got: #{inspect(target)}"
  end

  @spec raise_not_entity_struct!(any, String.t()) :: no_return
  defp raise_not_entity_struct!(subject, stage) do
    raise MisuseError, message: "#{stage} takes an entity struct, got: #{inspect(subject)}"
  end

  # The compiler ends the wait for a module of another file shortly before it closes that module, but
  # only once the module can be loaded, so an open module that isn't loaded is the query's own.
  @spec raise_not_queryable!(any) :: no_return
  defp raise_not_queryable!(query) do
    if Reflection.alias?(query) and Module.open?(query) and not Code.ensure_loaded?(query) do
      raise MisuseError,
        message:
          "#{inspect(query)} is still compiling, so a query in its own module attribute can't start from it - move the query into a function"
    else
      raise MisuseError,
        message:
          "#{inspect(query)} is not an entity type module or a query term - a query starts from a module with the \"use Hologram.Entity\" directive"
    end
  end

  @spec raise_unknown_included_name!(atom, module, String.t() | nil) :: no_return
  defp raise_unknown_included_name!(name, entity_type, hint) do
    if name in attribute_names(entity_type) do
      raise MisuseError,
        message:
          "#{inspect(name)} is an attribute in #{inspect(entity_type)} - only relationships and derived fields can be included#{hint_suffix(hint)}"
    end

    known =
      entity_type
      |> Entity.loadable_names()
      |> Enum.map_join(", ", &inspect/1)

    raise MisuseError,
      message:
        "unknown relationship #{inspect(name)} in #{inspect(entity_type)} - known relationships and derived fields: #{known}#{hint_suffix(hint)}"
  end

  defp raise_unknown_operator!(operator, name) do
    raise MisuseError,
      message:
        "unknown operator #{inspect(operator)} in the filter predicate for attribute #{inspect_name(name)} - supported operators: :!=, :<, :<=, :==, :>, :>=, :contains, :in, :not_in, :starts_with"
  end

  # The known relationships are every relationship of the type - a source takes any of them.
  @spec raise_unknown_source_name!(atom, module, String.t()) :: no_return
  defp raise_unknown_source_name!(name, entity_type, source) do
    if name in attribute_names(entity_type) do
      raise MisuseError,
        message:
          "#{inspect(name)} is an attribute in #{inspect(entity_type)} - #{source} names relationships"
    end

    known =
      entity_type
      |> Entity.includable_names()
      |> Enum.map_join(", ", &inspect/1)

    raise MisuseError,
      message:
        "unknown relationship #{inspect(name)} in #{inspect(entity_type)} - known relationships: #{known}"
  end

  defp recorded_increment(nil), do: 0

  defp recorded_increment({:increment, amount}), do: amount

  defp reference(path) when is_list(path) do
    {relationship_names, [name]} = Enum.split(path, -1)

    {relationship_names, name}
  end

  defp reference(name), do: {[], name}

  defp reference_field_names(entity_type) do
    entity_type
    |> to_one_relationship_names()
    |> Enum.map(&String.to_existing_atom("#{&1}_id"))
  end

  defp relationship_names(entity_type) do
    Enum.map(entity_type.__relationships__(), fn {name, _type, _opts} -> name end)
  end

  # A name joined to the relationships leading from the queried row to the row it is read on - the
  # current row's, or those of the row above an outer name reaches. The prefixes hold them per row,
  # the current row's first.
  defp resolved_name({:placeholder, _name} = placeholder, _prefixes), do: placeholder

  defp resolved_name(nil, _prefixes), do: nil

  defp resolved_name({:outer, levels, name}, prefixes) do
    prefixes
    |> Enum.at(levels)
    |> joined_name(name)
  end

  defp resolved_name(name, [prefix | _rows_above]), do: joined_name(prefix, name)

  defp resolved_operand({:attribute, name}, prefixes),
    do: {:attribute, resolved_name(name, prefixes)}

  defp resolved_operand(operand, _prefixes), do: operand

  defp resolved_triples(clauses, prefixes) do
    Enum.flat_map(clauses, fn
      {:or, alternatives} ->
        Enum.flat_map(alternatives, &resolved_triples(&1, prefixes))

      {quantifier, {source, inner}} when quantifier in @quantifiers ->
        resolved_triples(inner, [source_chain(source, prefixes) | prefixes])

      {name, operator, operand} ->
        [{resolved_name(name, prefixes), operator, resolved_operand(operand, prefixes)}]

      {:logged_in} ->
        []
    end)
  end

  # Whether data-form predicates hold a row field anywhere - as a value, an operand, a membership
  # element, inside a disjunction or a quantifier's condition.
  defp row_field?(%RowField{}), do: true

  defp row_field?(list) when is_list(list), do: Enum.any?(list, &row_field?/1)

  defp row_field?(tuple) when is_tuple(tuple) do
    tuple
    |> Tuple.to_list()
    |> row_field?()
  end

  defp row_field?(_value), do: false

  # A row field names a field of the row the derived field belongs to, which is the last row of a
  # sourced term's scope - so it is that row's name, as many rows out as the scope holds above the
  # condition. It names an attribute, a reference field or a path to an attribute: a relationship
  # names a row, which a condition compares through one of its attributes.
  defp row_field_name!(%RowField{name: name} = row_field, scope) do
    rows = written_rows(scope)
    owner = List.last(rows)

    if row_field.owner != owner do
      raise MisuseError,
        message:
          "#{inspect(row_field)} reads a field of a #{inspect(row_field.owner)} row, but this query belongs to a derived field of #{inspect(owner)}"
    end

    if not (is_atom(name) or path?(name)) do
      raise MisuseError,
        message:
          "#{inspect(row_field)} names no field - a row field names an attribute by an atom, and a path by a list of two or more atoms"
    end

    {hops, [end_name]} =
      name
      |> List.wrap()
      |> Enum.split(-1)

    end_type = Enum.reduce(hops, owner, &validate_path_hop!/2)

    if end_name in Entity.includable_names(end_type) do
      spelled =
        name
        |> List.wrap()
        |> Enum.join(".")

      raise MisuseError,
        message:
          "#{inspect(row_field)} names the #{inspect(end_name)} relationship of #{inspect(end_type)} - a row field names an attribute: #{spelled}.<attribute>"
    end

    {:outer, length(rows) - 1, name}
  end

  # A row field where a placeholder keys the predicate is converted the same way, so no executor
  # meets the struct.
  defp row_field_operand(%RowField{} = row_field, scope),
    do: {:attribute, row_field_name!(row_field, scope)}

  defp row_field_operand({operator, %RowField{} = row_field}, scope),
    do: {operator, {:attribute, row_field_name!(row_field, scope)}}

  defp row_field_operand({operator, %RowField{} = row_field, opts}, scope)
       when operator in @search_operators,
       do: {operator, {:attribute, row_field_name!(row_field, scope)}, opts}

  defp row_field_operand(value, _scope), do: value

  defp row_field_triple!(name, operator, %RowField{} = row_field, entity_type, scope) do
    attribute_triple!(name, operator, row_field_name!(row_field, scope), entity_type, scope)
  end

  # Where a name is no field of the row it is read on, but another row in scope declares it: the
  # spelling the query macros left for that row - the nearest such - or, for a derived field's
  # owning row, which its query reads only through an argument, the argument that reads it. Only an
  # attribute name is looked for elsewhere, and only when the macros left hints or the term holds a
  # row outside its own. Sibling quantifiers can leave hints that only their spellings tell apart,
  # so every hint of the name at its place and depth is looked at.
  defp row_hint(%{entries: [], outer_rows: 0}, _position, _name, _row_type, _scope), do: nil

  defp row_hint(
         %{entries: entries, outer_rows: outer_rows} = name_hints,
         position,
         name,
         row_type,
         scope
       ) do
    local = local_name(name)

    if is_atom(local) and local not in filterable_names(row_type) do
      depth = hint_depth(name_hints, scope)

      spelling_lists =
        for {^position, ^depth, ^name, _fix, [_spelling | _spellings] = spellings} <- entries,
            do: spellings

      case spelled_row_hint(scope, local, name_level(name), spelling_lists) do
        nil -> owner_row_hint(scope, position, local, outer_rows)
        :unspelled -> nil
        hint -> hint
      end
    end
  end

  defp rows_spelled(0), do: "no row"

  defp rows_spelled(1), do: "1 row"

  defp rows_spelled(count), do: "#{count} rows"

  # Whether the scope is the top of an update line's condition, the one place a role or an operation
  # can be asked of the row after the change.
  defp new_row_top?(scope), do: match?([_row, {:new_row, _entity_type}], scope)

  # Whether a data-form entry asks a role or an operation of the row after the change, along a chain
  # of relationship names.
  defp new_row_check?({{check, _asked}, chain})
       when check in @new_row_checks and is_list(chain) do
    chain != [] and not List.improper?(chain) and Enum.all?(chain, &is_atom/1)
  end

  defp new_row_check?(_entry), do: false

  # The type of a row of a scope, an update line's row after the change among them.
  defp scope_row_type({:new_row, entity_type}), do: entity_type

  defp scope_row_type(entity_type), do: entity_type

  # The rows of a scope a condition is written about, without an update line's row after the change.
  defp written_rows(scope), do: Enum.reject(scope, &match?({:new_row, _entity_type}, &1))

  # The scope is the type of the row the predicates are about, then the type of each row above it,
  # nearest first - the queried type last, and past it an update line's row after the change.
  defp scoped_triples!(scope, predicates, name_hints) do
    Enum.flat_map(predicates, fn
      {%Placeholder{name: placeholder_name}, value} ->
        [placeholder_key_triple(placeholder_name, row_field_operand(value, scope))]

      # A role or an operation asked of the row after the change, which only the top of an update
      # line's condition has. The whole-model validation judges what it names.
      {{check, asked}, chain} = entry when check in @new_row_checks ->
        if new_row_top?(scope) and new_row_check?(entry),
          do: [{check, {asked, chain}}],
          else: attribute_triples!(scope, entry, name_hints)

      # The shape decides rather than the name, so or is no reserved attribute name: a list of lists
      # is no value any attribute takes - a membership list holds plain values and a list of
      # operator tuples holds tuples - and an attribute named or keeps every other spelling.
      {:or, alternatives} = entry when is_list(alternatives) ->
        if Enum.all?(alternatives, &is_list/1) do
          [disjunction!(scope, alternatives, name_hints)]
        else
          attribute_triples!(scope, entry, name_hints)
        end

      # The same goes for the quantifiers: a pair whose first element is a list or an outer tuple is
      # no operator tuple, so it is no value of an attribute named any, none or all.
      {quantifier, value} = entry when quantifier in @quantifiers ->
        if quantifier_value?(value) do
          [quantifier!(scope, quantifier, value, name_hints)]
        else
          attribute_triples!(scope, entry, name_hints)
        end

      # Whether a user is logged in reads no row, so it stands at any scope as it is.
      {:logged_in} ->
        [{:logged_in}]

      entry ->
        attribute_triples!(scope, entry, name_hints)
    end)
  end

  # The operator a search's triple holds, for the one option a search takes.
  defp search_operator!(_name, operator, mode: :exact),
    do: Map.fetch!(@exact_search_operators, operator)

  defp search_operator!(_name, operator, mode: :loose), do: operator

  defp search_operator!(name, operator, opts) do
    raise MisuseError,
      message:
        "operator #{inspect(operator)} on attribute #{inspect_name(name)} takes one option, mode: :loose (the default) or mode: :exact, got: #{inspect(opts)}"
  end

  # A search term is matched as text, so it is a string - a nil term has no text to look for, and a
  # list, a range or a tuple is another operator's operand.
  defp search_triple!(name, operator, operand, entity_type) do
    validate_searchable_attribute!(name, entity_type, operator)

    if not is_binary(operand) or not String.valid?(operand) do
      raise MisuseError,
        message:
          "invalid operand #{inspect(operand)} for operator #{inspect(operator)} on attribute #{inspect_name(name)} - a search term is a string"
    end

    # The database refuses a NUL in any text it's handed, so this can't simply match nothing.
    if String.contains?(operand, <<0>>) do
      raise MisuseError,
        message:
          "invalid operand #{inspect(operand)} for operator #{inspect(operator)} on attribute #{inspect_name(name)} - a search term can't hold a NUL byte"
    end

    {name, operator, operand}
  end

  defp set_view_bound!(_query, field, %RowField{} = row_field) do
    raise MisuseError,
      message:
        "#{field} must be a non-negative integer, got: #{inspect(row_field)} - a bound is known when the query is built, and a row field has no value then"
  end

  defp set_view_bound!(query, field, %Placeholder{name: placeholder_name}) do
    term = to_term(query)

    Map.replace!(term, field, {:placeholder, placeholder_name})
  end

  defp set_view_bound!(query, field, value) do
    term = to_term(query)

    if not is_integer(value) or value < 0 do
      raise MisuseError,
        message: "#{field} must be a non-negative integer, got: #{inspect(value)}"
    end

    Map.replace!(term, field, value)
  end

  defp settable_names(entity_type) do
    declared_names = Enum.map(entity_type.__attributes__(), fn {name, _type, _opts} -> name end)

    Enum.sort(declared_names ++ reference_field_names(entity_type))
  end

  defp sort_hint(hints, name) do
    Enum.find_value(hints, fn
      {:sort, 0, ^name, fix, _spellings} when is_binary(fix) -> fix
      _entry -> nil
    end)
  end

  # The relationships from the queried row to a quantifier's set: those to the row its source is read
  # on, then its own.
  defp source_chain({:outer, levels, hops}, prefixes), do: Enum.at(prefixes, levels) ++ hops

  defp source_chain(hops, [prefix | _rows_above]), do: prefix ++ hops

  # Where a source starts: the row the quantifier is about, or for {:outer, levels, hops} the row
  # that many quantifiers out.
  defp source_start!(scope, {:outer, _levels, hops} = source) do
    validate_source_shape!(hops, source)

    {name_type!(scope, source), hops}
  end

  defp source_start!(scope, hops) do
    validate_source_shape!(hops, hops)

    {hd(scope), hops}
  end

  # The nearest row the hints spell that declares the name, read the way every hint spells it - a
  # row the hints spell differently, or one of them leaves unspelled, has no one spelling to name,
  # and as the nearest row declaring the name it keeps a row farther out from being named instead.
  defp spelled_row_hint(_scope, _name, _own_level, []), do: nil

  defp spelled_row_hint(scope, name, own_level, spelling_lists) do
    levels =
      spelling_lists
      |> Enum.map(&length/1)
      |> Enum.max()

    level =
      Enum.find(0..(levels - 1)//1, fn level ->
        level != own_level and name in filterable_names(Enum.at(scope, level))
      end)

    spellings =
      if level do
        spelling_lists
        |> Enum.map(&Enum.at(&1, level))
        |> Enum.uniq()
      end

    case spellings do
      nil ->
        nil

      [spelling] when is_binary(spelling) ->
        "#{inspect(Enum.at(scope, level))} declares #{name}, read as #{spelling}"

      _no_one_spelling ->
        :unspelled
    end
  end

  # Where a name is declared: an attribute on the queried type, a path's last name on the type its
  # relationships lead to. The path is validated before anything asks.
  defp subject(entity_type, name) when is_list(name) do
    {hops, [subject_name]} = Enum.split(name, -1)

    {Entity.path_target(entity_type, hops), subject_name}
  end

  defp subject(entity_type, {:outer, _levels, name}), do: subject(entity_type, name)

  defp subject(entity_type, name), do: {entity_type, name}

  defp system_attribute_names(entity_type) do
    Enum.map(entity_type.__system_attributes__(), fn {name, _type, _opts} -> name end)
  end

  # The types of the rows a term's conditions can read, nearest first: the queried type, then for a
  # derived field's query the owning type, its row one level out.
  defp term_scope(%Query{entity: entity_type, source: {owner, _chain}}), do: [entity_type, owner]

  defp term_scope(%Query{entity: entity_type}), do: [entity_type]

  defp to_many_relationship_names(entity_type) do
    entity_type.__relationships__()
    |> Enum.filter(fn {_name, type, _opts} -> is_list(type) end)
    |> Enum.map(fn {name, _type, _opts} -> name end)
  end

  defp to_one_relationship_names(entity_type) do
    entity_type.__relationships__()
    |> Enum.reject(fn {_name, type, _opts} -> is_list(type) end)
    |> Enum.map(fn {name, _type, _opts} -> name end)
  end

  defp to_term(%Query{} = term), do: term

  defp to_term(query) do
    if Reflection.entity?(query) or compiled_entity?(query) do
      %Query{entity: query}
    else
      raise_not_queryable!(query)
    end
  end

  # The names predicate triples compare, as predicate_references/1 returns them.
  defp triple_references(triples) do
    Enum.flat_map(triples, fn
      {name, _operator, {:attribute, other}} -> [reference(name), reference(other)]
      {name, _operator, _value} -> [reference(name)]
    end)
  end

  # The actor leaf carries the acting user's entity id, so it compares only against names
  # holding an entity id - any other type would compile a comparison that never matches.
  defp validate_actor_attribute!(name, entity_type) do
    type = attribute_type(entity_type, name)

    if type != :id do
      raise MisuseError,
        message:
          "user_id() requires an id attribute - attribute #{inspect_name(name)} in #{inspect(entity_type)} has type #{inspect(type)}"
    end
  end

  # increment is the general form and takes any integer - a computed amount passes through with
  # its sign. decrement is the readable spelling for a literal move down, so an amount that is
  # not positive is refused: decrement(:stock, -1) has no sensible reading, and increment covers
  # it.
  defp validate_amount!(amount, "increment") when is_integer(amount), do: :ok

  defp validate_amount!(amount, "decrement") when is_integer(amount) and amount > 0, do: :ok

  defp validate_amount!(amount, "increment") do
    raise MisuseError, message: "increment takes an integer amount, got: #{inspect(amount)}"
  end

  defp validate_amount!(amount, "decrement") do
    raise MisuseError,
      message: "decrement takes a positive integer amount, got: #{inspect(amount)}"
  end

  defp validate_attribute_name!(name, entity_type, usage, hint) do
    orderable_derived_names =
      entity_type
      |> derived_value_definitions()
      |> Enum.reject(fn {_name, type, _opts} -> type == :string end)
      |> Enum.map(fn {name, _type, _opts} -> name end)

    attribute_names = Enum.sort(attribute_names(entity_type) ++ orderable_derived_names)

    cond do
      derived_string?(entity_type, name) ->
        raise MisuseError,
          message:
            "#{inspect(name)} is a derived string in #{inspect(entity_type)} - a string is #{usage} by the sort key stored with it, which a computed string has none of"

      name in attribute_names ->
        :ok

      name in relationship_names(entity_type) ->
        raise MisuseError,
          message:
            "#{inspect(name)} is a relationship in #{inspect(entity_type)} - only attributes can be #{usage}#{hint_suffix(hint)}"

      derived = derived_rows_definition(entity_type, name) ->
        raise MisuseError,
          message:
            "#{inspect(name)} is a derived field holding #{derived_rows_spelled(derived)} in #{inspect(entity_type)} - only attributes can be #{usage}"

      true ->
        known = Enum.map_join(attribute_names, ", ", &inspect/1)

        raise MisuseError,
          message:
            "unknown attribute #{inspect(name)} in #{inspect(entity_type)} - known attributes: #{known}#{hint_suffix(hint)}"
    end
  end

  # A source - a derived field's query's, or a quantifier's - follows any relationship to its set: a
  # to-one, a to-many or an inverse of either kind. A set before the last link reads as the rows
  # every path reaches.
  defp validate_chain_hop!(hop, entity_type, usage) do
    definitions = includable_definitions(entity_type)

    case List.keyfind(definitions, hop, 0) do
      {_name, type, _opts} ->
        type
        |> List.wrap()
        |> hd()

      nil ->
        validate_not_derived_hop!(
          hop,
          entity_type,
          "#{usage} goes through relationships, with a derived set only at its end"
        )

        raise_unknown_source_name!(hop, entity_type, usage)
    end
  end

  # Two attributes compare on one order and one notion of equality, so their types have to agree -
  # the same type, or a widening - and two enums have to declare the same values in the same order,
  # since a comparison reads positions. An attribute compared with itself says nothing anyone means.
  #
  # The two names may live on two rows - inside a quantifier, the related row and one above it - so
  # each is typed on its own row, and the same name on two rows is two attributes.
  defp validate_comparable_attributes!(name, name, operator, entity_type, _other_entity_type) do
    raise MisuseError,
      message:
        "operator #{inspect(operator)} compares attribute #{inspect_name(name)} in #{inspect(entity_type)} with itself"
  end

  defp validate_comparable_attributes!(name, other, operator, entity_type, other_entity_type) do
    type = attribute_type(entity_type, name)
    other_type = attribute_type(other_entity_type, other)
    compared = compared_attributes(name, other, entity_type, other_entity_type)

    cond do
      type != other_type and {type, other_type} not in @widenings ->
        raise MisuseError,
          message:
            "operator #{inspect(operator)} compares #{compared}, which have different types (#{inspect(type)} and #{inspect(other_type)}) - two attributes compare when they have the same type, or when one widens to the other (:integer to :float)"

      type == :enum and
          enum_values(entity_type, name) != enum_values(other_entity_type, other) ->
        raise MisuseError,
          message:
            "operator #{inspect(operator)} compares #{compared}, which declare different values (#{inspect(enum_values(entity_type, name))} and #{inspect(enum_values(other_entity_type, other))}) - two enum attributes compare only when they declare the same values in the same order"

      true ->
        :ok
    end
  end

  defp validate_delta_name!(name, entity_type, stage) do
    counter_names = counter_attribute_names(entity_type)
    system_names = system_attribute_names(entity_type)

    cond do
      name in counter_names ->
        :ok

      name in integer_names(entity_type.__attributes__()) ->
        raise MisuseError,
          message:
            "#{inspect(name)} in #{inspect(entity_type)} is optional and can hold nil - #{stage} moves attributes that always hold a number - declare it without optional: true, with a default"

      name in system_names ->
        raise MisuseError,
          message:
            "#{inspect(name)} is a system attribute of #{inspect(entity_type)} - it is managed automatically and can't be moved"

      name in attribute_names(entity_type) ->
        raise MisuseError,
          message:
            "#{inspect(name)} is a #{inspect(attribute_type(entity_type, name))} attribute of #{inspect(entity_type)} - #{stage} moves integer attributes only"

      name in relationship_names(entity_type) ->
        raise MisuseError,
          message:
            "#{inspect(name)} is a relationship in #{inspect(entity_type)} - #{stage} moves integer attributes only"

      Derived.declared?(entity_type, name) ->
        raise MisuseError, message: Derived.read_only_message(entity_type, name)

      true ->
        known = Enum.map_join(counter_names, ", ", &inspect/1)

        raise MisuseError,
          message:
            "unknown attribute #{inspect(name)} in #{inspect(entity_type)} - known counters: #{known}"
    end
  end

  # A declared to-many relationship - refused where it is written, with the fix named for the
  # names an edge stage is most often given by mistake. An inverse holds no edges of its own, so it
  # is refused naming where the fact it reads is written.
  defp validate_edge_relationship_name!(name, entity_type, stage) do
    to_many_names = to_many_relationship_names(entity_type)

    cond do
      name in to_many_names ->
        :ok

      name in inverse_relationship_names(entity_type) ->
        raise MisuseError,
          message:
            "#{inspect(name)} is an inverse relationship in #{inspect(entity_type)} - it reads #{Entity.describe_inverse(entity_type, name)}, so #{inverse_write_fix(entity_type, name, stage)}"

      framework_field?(name, entity_type) ->
        raise MisuseError, message: Job.framework_field_update_message(entity_type, name)

      name in to_one_relationship_names(entity_type) ->
        raise MisuseError,
          message:
            "#{inspect(name)} is a to-one relationship in #{inspect(entity_type)} - only to-many relationships hold edges - set its reference via put_attribute(:#{name}_id, id)"

      name in attribute_names(entity_type) ->
        raise MisuseError,
          message:
            "#{inspect(name)} is an attribute in #{inspect(entity_type)} - only to-many relationships hold edges - put it via put_attribute"

      Derived.declared?(entity_type, name) ->
        raise MisuseError, message: Derived.read_only_message(entity_type, name)

      true ->
        known = Enum.map_join(to_many_names, ", ", &inspect/1)

        raise MisuseError,
          message:
            "unknown relationship #{inspect(name)} in #{inspect(entity_type)} - known to-many relationships: #{known}"
    end
  end

  # Refuses an operand the query macros left a fix for, returning the fix - nil when there is none,
  # or no operand on a row in reach. The fix is about the name the operand starts at, so of a path
  # only the first hop is checked here, and the rest where the triple checks it, after the key.
  defp validate_fixed_operand!(nil, _other_type, _name_hints, _scope), do: nil

  defp validate_fixed_operand!(_other, nil, _name_hints, _scope), do: nil

  defp validate_fixed_operand!(other, other_type, name_hints, scope) do
    fix = name_hint(name_hints, :operand, other, scope)
    local = local_name(other)

    cond do
      fix == nil -> :ok
      path?(local) -> validate_path_hop!(hd(local), other_type, fix)
      true -> validate_operand_name!(other, other_type, fix)
    end

    fix
  end

  # A value compared with a name fits the type of what the name reads, refused where it is written
  # rather than where it is run: the database driver refuses it too, but only once the statement
  # reaches it, and by then nothing can name the filter it came from. An enum's value is one of the
  # values it declares, which the refusal lists. Nil and a placeholder's value are judged elsewhere,
  # nil by the operator taking it and a placeholder's when the query is built with real values.
  defp validate_operand_value!(_name, nil, _entity_type), do: :ok

  defp validate_operand_value!(_name, %Placeholder{}, _entity_type), do: :ok

  defp validate_operand_value!(name, value, entity_type) do
    case attribute_definition(entity_type, name) do
      {_name, :enum, opts} ->
        values = Keyword.fetch!(opts, :values)

        if value not in values do
          raise MisuseError,
            message:
              "#{inspect(value)} is not a value of attribute #{inspect_name(name)} in #{inspect(entity_type)} - the values are #{inspect(values)}"
        end

      definition ->
        {type, opts} =
          case definition do
            {_name, type, opts} -> {type, opts}
            nil -> {:id, []}
          end

        if not value_fits?(value, type, opts) do
          raise MisuseError,
            message:
              "#{inspect(value)} is not a value of attribute #{inspect_name(name)} in #{inspect(entity_type)} - the attribute has type #{inspect(type)}, which takes #{Map.fetch!(@type_values, type)}"
        end
    end

    :ok
  end

  # A hint is added where the name is no attribute at all - unknown, or a relationship's.
  defp validate_filtered_name!(name, entity_type, hint \\ nil) do
    filterable_names = filterable_names(entity_type)

    cond do
      name in filterable_names ->
        :ok

      name in to_one_relationship_names(entity_type) ->
        raise MisuseError,
          message:
            "#{inspect(name)} is a relationship in #{inspect(entity_type)} - only attributes can be filtered - filter its reference via :#{name}_id#{hint_suffix(hint)}"

      name in relationship_names(entity_type) or name in inverse_relationship_names(entity_type) ->
        raise MisuseError,
          message:
            "#{inspect(name)} is a relationship in #{inspect(entity_type)} - only attributes can be filtered#{hint_suffix(hint)}"

      derived = derived_rows_definition(entity_type, name) ->
        raise MisuseError,
          message:
            "#{inspect(name)} is a derived field holding #{derived_rows_spelled(derived)} in #{inspect(entity_type)} - only attributes can be filtered"

      true ->
        known = Enum.map_join(filterable_names, ", ", &inspect/1)

        raise MisuseError,
          message:
            "unknown attribute #{inspect(name)} in #{inspect(entity_type)} - known attributes: #{known}#{hint_suffix(hint)}"
    end
  end

  # A stored relationship or an inverse - a set of either is included as a to-many, a single
  # inverse as a to-one - or a derived field: one holding rows is included as its rows' type, one
  # holding a value as its type.
  defp validate_included_name!(name, entity_type, hint \\ nil) do
    definitions = includable_definitions(entity_type)

    case List.keyfind(definitions, name, 0) do
      {_name, [target], _opts} ->
        {target, :to_many}

      {_name, target, _opts} ->
        {target, :to_one}

      nil ->
        included_derived(name, entity_type) ||
          raise_unknown_included_name!(name, entity_type, hint)
    end
  end

  defp validate_membership_list!(values, name, _operator) when is_list(values) do
    if values == [] do
      raise MisuseError,
        message: "membership list for attribute #{inspect_name(name)} must not be empty"
    end

    Enum.each(values, fn
      value when is_list(value) or is_tuple(value) ->
        raise MisuseError,
          message:
            "invalid membership list element #{inspect(value)} for attribute #{inspect_name(name)} - membership lists hold plain values"

      value when is_struct(value, Range) or is_struct(value, RowField) ->
        raise MisuseError,
          message:
            "invalid membership list element #{inspect(value)} for attribute #{inspect_name(name)} - membership lists hold plain values"

      _value ->
        :ok
    end)
  end

  defp validate_membership_list!(operand, name, operator) do
    raise MisuseError,
      message:
        "operator #{inspect(operator)} on attribute #{inspect_name(name)} requires a list operand, got: #{inspect(operand)}"
  end

  defp validate_membership_range!(range, name, entity_type) do
    type = attribute_type(entity_type, name)

    if type != :integer do
      raise MisuseError,
        message:
          "range #{inspect_range(range)} requires an integer attribute - attribute #{inspect_name(name)} in #{inspect(entity_type)} has type #{inspect(type)}"
    end

    if range.step != 1 do
      raise MisuseError,
        message:
          "stepped range #{inspect(range)} for attribute #{inspect_name(name)} is not supported - membership ranges use step 1"
    end

    # An end only the run knows says nothing about the size.
    if is_integer(range.first) and is_integer(range.last) and Range.size(range) == 0 do
      raise MisuseError,
        message:
          "range #{inspect(range)} for attribute #{inspect_name(name)} is empty - it would match nothing"
    end

    validate_operand_value!(name, range.first, entity_type)
    validate_operand_value!(name, range.last, entity_type)
  end

  # A derived field holds no reference, so no relationship goes through it - a related row it holds
  # is read through the relationships its definition reads.
  defp validate_not_derived_hop!(hop, entity_type, reason) do
    if Derived.declared?(entity_type, hop) do
      raise MisuseError,
        message: "#{inspect(hop)} is a derived field in #{inspect(entity_type)} - #{reason}"
    end
  end

  # What an attribute operand names - another attribute of the row, or a path to one - refused in
  # the words a predicate's own name is.
  # The operand is quoted as it was written, a row above's wrapper included.
  defp validate_operand_name!(operand_name, entity_type, hint) do
    case local_name(operand_name) do
      name when is_atom(name) ->
        validate_filtered_name!(name, entity_type, hint)

      name ->
        if not path?(name) do
          raise MisuseError,
            message:
              "invalid attribute operand #{inspect({:attribute, operand_name})} - an attribute is named by an atom, and a path by a list of two or more atoms"
        end

        validate_path!(name, entity_type, hint)
    end
  end

  defp validate_orderable_attribute!(name, entity_type, operator) do
    if derived_string?(entity_type, name) do
      raise MisuseError,
        message:
          "operator #{inspect(operator)} requires an orderable attribute - #{inspect_name(name)} in #{inspect(entity_type)} is a derived string, and a string compares by the sort key stored with it, which a computed string has none of"
    end

    type = attribute_type(entity_type, name)

    if type not in @orderable_types do
      raise MisuseError,
        message:
          "operator #{inspect(operator)} requires an orderable attribute - attribute #{inspect_name(name)} in #{inspect(entity_type)} has type #{inspect(type)}, and boolean, id and uuid attributes have no order to compare by"
    end
  end

  defp validate_paginate_option!(opts, key) do
    case Keyword.fetch(opts, key) do
      {:ok, %Placeholder{} = placeholder} ->
        placeholder

      {:ok, value} when is_integer(value) and value >= 1 ->
        value

      {:ok, value} ->
        raise MisuseError,
          message: "#{key} must be a positive integer, got: #{inspect(value)}"

      :error ->
        raise MisuseError, message: "paginate requires the #{inspect(key)} option"
    end
  end

  # A path is followed hop by hop from the queried type, each hop a to-one relationship of the type
  # the hops before it lead to, and its last name is filterable on the type it ends at - so every
  # refusal names the type it was asked of. A hint is about the name the path starts at, so only its
  # first hop takes it.
  defp validate_path!(path, entity_type, hint) do
    {hops, [name]} = Enum.split(path, -1)

    end_type =
      case hops do
        [first_hop | later_hops] ->
          Enum.reduce(
            later_hops,
            validate_path_hop!(first_hop, entity_type, hint),
            &validate_path_hop!/2
          )

        [] ->
          entity_type
      end

    validate_filtered_name!(name, end_type)
  end

  # A hint - a forgotten pin the hop's name could also be - follows whichever refusal the hop meets.
  defp validate_path_hop!(hop, entity_type, hint \\ nil) do
    definitions = entity_type.__relationships__()

    if hop in inverse_relationship_names(entity_type) do
      raise MisuseError,
        message:
          "#{inspect(hop)} is an inverse relationship in #{inspect(entity_type)} - a path in a condition goes through to-one relationships that hold their reference#{hint_suffix(hint)}"
    end

    case Enum.find(definitions, fn {name, _type, _opts} -> name == hop end) do
      {_name, [_target], _opts} ->
        raise MisuseError,
          message:
            "#{inspect(hop)} is a to-many relationship in #{inspect(entity_type)} - a path in a condition goes through to-one relationships only#{hint_suffix(hint)}"

      {_name, target, _opts} ->
        target

      nil ->
        if hop in attribute_names(entity_type) do
          raise MisuseError,
            message:
              "#{inspect(hop)} is an attribute in #{inspect(entity_type)} - a path goes through relationships, and only its last name is an attribute#{hint_suffix(hint)}"
        end

        validate_not_derived_hop!(
          hop,
          entity_type,
          "a path in a condition goes through to-one relationships that hold their reference#{hint_suffix(hint)}"
        )

        known =
          entity_type
          |> relationship_names()
          |> Enum.map_join(", ", &inspect/1)

        raise MisuseError,
          message:
            "unknown relationship #{inspect(hop)} in #{inspect(entity_type)} - known relationships: #{known}#{hint_suffix(hint)}"
    end
  end

  defp validate_predicate_name!(name, entity_type, hint) when is_atom(name) do
    validate_filtered_name!(name, entity_type, hint)
  end

  defp validate_predicate_name!(name, entity_type, hint),
    do: validate_path!(name, entity_type, hint)

  # What DB.update/3 accepts as a change name - a declared attribute or a to-one reference field -
  # refused where it is written rather than at the write, with the fix named for the mistakes a
  # relationship invites.
  defp validate_put_name!(name, entity_type) do
    settable_names = settable_names(entity_type)

    cond do
      name in settable_names ->
        :ok

      framework_field?(name, entity_type) ->
        raise MisuseError, message: Job.framework_field_update_message(entity_type, name)

      name in to_one_relationship_names(entity_type) ->
        raise MisuseError,
          message:
            "#{inspect(name)} is a relationship in #{inspect(entity_type)} - only attributes can be put - set its reference via :#{name}_id"

      name in inverse_relationship_names(entity_type) ->
        raise MisuseError,
          message:
            "#{inspect(name)} is an inverse relationship in #{inspect(entity_type)} - only attributes can be put - it reads #{Entity.describe_inverse(entity_type, name)}, so write that instead"

      name in relationship_names(entity_type) ->
        raise MisuseError,
          message:
            "#{inspect(name)} is a relationship in #{inspect(entity_type)} - only attributes can be put - add its edges via add_relationship"

      name in system_attribute_names(entity_type) ->
        raise MisuseError,
          message:
            "#{inspect(name)} is a system attribute of #{inspect(entity_type)} - it is managed automatically and can't be put"

      Derived.declared?(entity_type, name) ->
        raise MisuseError, message: Derived.read_only_message(entity_type, name)

      true ->
        known = Enum.map_join(settable_names, ", ", &inspect/1)

        raise MisuseError,
          message:
            "unknown attribute #{inspect(name)} in #{inspect(entity_type)} - known attributes: #{known}"
    end
  end

  # A search matches text, so it reads a string attribute - its value, or its folded form for a
  # loose match.
  defp validate_searchable_attribute!(name, entity_type, operator) do
    if derived_string?(entity_type, name) do
      raise MisuseError,
        message:
          "operator #{inspect(operator)} requires a stored string - #{inspect_name(name)} in #{inspect(entity_type)} is a derived string, and a search reads the forms stored with a string"
    end

    type = attribute_type(entity_type, name)

    if type != :string do
      raise MisuseError,
        message:
          "operator #{inspect(operator)} requires a string attribute - attribute #{inspect_name(name)} in #{inspect(entity_type)} has type #{inspect(type)}"
    end
  end

  # A source follows any relationships and ends at a set - a to-many, an inverse set or a derived
  # set - whose type its predicates are about.
  defp validate_source!(hops, entity_type) do
    {earlier_hops, [set_name]} = Enum.split(hops, -1)

    set_owner_type =
      Enum.reduce(
        earlier_hops,
        entity_type,
        &validate_chain_hop!(&1, &2, "a quantifier's source")
      )

    validate_source_set!(set_name, set_owner_type)
  end

  defp validate_source_set!(name, entity_type) do
    case Entity.inverse_relationship(entity_type, name) do
      %{to_many?: true, target: target} ->
        target

      %{to_many?: false} ->
        raise MisuseError,
          message:
            "#{inspect(name)} is an inverse relationship holding one row in #{inspect(entity_type)} - any, none and all ask about the rows of a to-many relationship"

      nil ->
        case List.keyfind(entity_type.__relationships__(), name, 0) do
          {_name, [target], _opts} ->
            target

          {_name, _target, _opts} ->
            raise MisuseError,
              message:
                "#{inspect(name)} is a to-one relationship in #{inspect(entity_type)} - any, none and all ask about the rows of a to-many relationship - compare the related row through a path: #{name}.<attribute>"

          nil ->
            derived_set_target(name, entity_type, "any, none and all ask about the rows of a set") ||
              raise_unknown_source_name!(name, entity_type, "a quantifier's source")
        end
    end
  end

  defp validate_source_shape!(hops, source) do
    if hops == [] or not is_list(hops) or not Enum.all?(hops, &is_atom/1) do
      raise MisuseError,
        message:
          "a quantifier's source is a list of relationship names, or {:outer, levels, list}, got: #{inspect(source)}"
    end
  end

  defp validate_sourced_set!(name, entity_type) do
    definitions = includable_definitions(entity_type)

    case List.keyfind(definitions, name, 0) do
      {_name, [target], _opts} ->
        target

      {_name, _target, opts} ->
        kind =
          if Keyword.has_key?(opts, :inverse),
            do: "an inverse relationship holding one row",
            else: "a to-one relationship"

        raise MisuseError,
          message:
            "#{inspect(name)} is #{kind} in #{inspect(entity_type)} - a derived field's query reads a set - read the related row's attributes through a path: #{name}.<attribute>"

      nil ->
        derived_set_target(name, entity_type, "a derived field's query reads a set") ||
          raise_unknown_source_name!(name, entity_type, "a derived field's query")
    end
  end

  defp value_placeholder_names({:placeholder, name}), do: [name]

  defp value_placeholder_names(values) when is_list(values),
    do: Enum.flat_map(values, &value_placeholder_names/1)

  defp value_placeholder_names(_value), do: []

  # A set is read in the order its declaration names when its term states none, the way a later
  # sort replaces an earlier one - so a derived field's query keeps its own. Applied here rather
  # than where the include is built, so a term reads the same however its includes were written.
  defp with_declared_order(%{sort: []} = sub_term, entity_type, name) do
    case Entity.declared_order(entity_type, name) do
      [] -> sub_term
      declared -> %{sub_term | sort: order_entries!(declared, sub_term.entity, [])}
    end
  end

  defp with_declared_order(sub_term, _entity_type, _name), do: sub_term

  # A derived field's query reads its set in the order the set's declaration names when it states
  # none, as an include of the set is read.
  defp with_source_order(%Query{source: {owner, chain}} = term) do
    {hops, [set_name]} = Enum.split(chain, -1)

    with_declared_order(term, Entity.path_target(owner, hops), set_name)
  end

  defp with_source_order(term), do: term

  defp written_operand_name(name) when is_atom(name), do: [name]

  defp written_operand_name(name), do: if(path?(name), do: [name], else: [])

  defp written_operand_names({:attribute, name}), do: written_operand_name(name)

  defp written_operand_names({_operator, {:attribute, name}}), do: written_operand_name(name)

  defp written_operand_names({operator, {:attribute, name}, _opts})
       when operator in @search_operators,
       do: written_operand_name(name)

  defp written_operand_names(values) when is_list(values),
    do: Enum.flat_map(values, &written_operand_names/1)

  defp written_operand_names(_value), do: []

  defp written_source([relationship]), do: relationship

  defp written_source(hops), do: hops
end
