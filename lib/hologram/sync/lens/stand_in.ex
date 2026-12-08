defmodule Hologram.Sync.Lens.StandIn do
  @moduledoc false

  # What a tab built against an older data model gets for a member it can't be sent as it is now:
  # a small tree computing the member's value, as it was named and typed at some point of the
  # migration history, from a current row.
  #
  # A stand-in is made at one op and rewritten by each op after it. The rewrites touch only the
  # fields the tree reads, so a member the tab reads itself and a field an `old_clients_get:`
  # reads follow the same rules, and whatever is around a field stays right: it takes the field's
  # value as it was before the op, which is what the field is rewritten to give. What an op puts
  # in place of a field is spelled as of that op already, so the same op never rewrites it again.
  #
  # What an `old_clients_get:` reads of related rows goes by the same rules: each relationship it
  # goes through and each field of a related row is rewritten by the ops on that row's own type.
  #
  # Values are native, as the evaluator's are (see `Hologram.Migration.Value.Evaluator`). A row may
  # have no value a stand-in can give, which isn't the same as nil: the caller keeps such a row from
  # the tab.

  require Logger

  alias Hologram.DB.Codec
  alias Hologram.Entity.NotIncluded
  alias Hologram.Entity.Validator
  alias Hologram.Migration.Value
  alias Hologram.Migration.Value.Evaluator
  alias Hologram.Migration.Value.Resolver
  alias Hologram.Sync.Lens
  alias Hologram.WriteBatch.Translation.Cast

  # What each node gives:
  #
  #   * `{:field, name}` - the current attribute or system field of that name
  #   * `{:reference, name}` - the current reference field of that name, `:<relationship>_id` of a
  #     to-one. Told from an attribute, which may have the same name until a later op of its file
  #     deletes the to-one.
  #   * `{:labels, labels, inner}` - the older enum value the inner one is mapped to, itself when it
  #     isn't mapped, and no value when it's new since (see `Lens.new_since/0`)
  #   * `{:cast, from_type, to_type, inner}` - the inner value cast back from its current type
  #   * `{:when_nil, inner, other}` - the inner value, or the other one when it's nil
  #   * `{:term, resolved, reads, origin}` - what an `old_clients_get:` computes. The reads hold
  #     what the resolved term names of the row, under the keys it has there for the evaluator, as
  #     they were spelled at the op: each field as a stand-in of its own, and what it reads of
  #     related rows as `{:related, link, entity_type, reads}`. The link and the entity type of the
  #     related rows are the current ones, and the reads hold what is read of each of those rows.
  #   * `{:one_link, related, several}` - the id of the only row a to-many leads to, for the to-one it
  #     was turned from: nil with no row, and with several what the other stand-in gives. The rows are
  #     the ones the user may read, so a current tab of theirs has the same links.
  #   * `{:constant, value}` - the value
  #   * `:none` - no value for any row
  @type t ::
          leaf
          | {:labels, %{atom => Lens.old(atom)}, t}
          | {:cast, atom, atom, t}
          | {:when_nil, t, t}
          | {:term, Resolver.resolved(), reads, origin}
          | {:one_link, related, t}
          | {:constant, any}
          | :none

  @type leaf :: {:field, atom} | {:reference, atom}

  @type reads :: %{(atom | {module, atom}) => t | related}

  @type related :: {:related, link, module, reads}

  # A to-one or a stored to-many of the row, or the rows of a type whose to-one points at it.
  @type link :: {:to_one, atom} | {:to_many, atom} | {:referencing, module, atom}

  # The op a term was written on, for the warning, and the type its value has to be of.
  @type origin :: %{entity: module, line: pos_integer, name: atom, type: Resolver.type()}

  # The model right before an op and the one right after it.
  @type models :: {%{atom => any}, %{atom => any}}

  # The current type and the older one, for the pairs whose values all cast back to the very value
  # they would be cast from, and for the pairs where some don't: a fraction, a time of day, a text
  # spelling no number or spelling it another way, an integer no float holds, a date past the last
  # datetime. A migration casts no column the way back of any other pair.
  @exact_casts [{:float, :string}, {:id, :uuid}, {:integer, :string}, {:uuid, :id}]

  @partial_casts [
    {:date, :datetime},
    {:datetime, :date},
    {:float, :integer},
    {:integer, :float},
    {:string, :float},
    {:string, :integer}
  ]

  # No text a number casts to is longer, the longest being a float's like -2.2250738585072014e-308.
  @number_text_max_bytes 24

  @doc """
  Returns how the values of the given current type cast back to the given older type, another one:
  `:exact` when each of them does, `:partial` when some don't, and `:none` when no value does.
  """
  @spec cast_back(atom, atom) :: :exact | :none | :partial
  def cast_back(from_type, to_type) do
    pair = {from_type, to_type}

    cond do
      pair in @exact_casts -> :exact
      pair in @partial_casts -> :partial
      true -> :none
    end
  end

  @doc """
  Returns the names of the current fields of the row itself the given stand-in reads, each once and
  sorted. The reference of a to-one it reads a related row through is one of them.
  """
  @spec fields(t | related) :: list(atom)
  def fields(stand_in) do
    names =
      stand_in
      |> leaves()
      |> Enum.map(fn {_kind, name} -> name end)

    references =
      for {:related, {:to_one, name}, _type, _reads} <- related(stand_in),
          do: reference_field(name)

    (names ++ references)
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  Returns the names of the current fields of the row itself the given stand-in reads as values, each
  once and sorted: those `fields/1` gives, less the references of the to-ones it only goes through.
  """
  @spec read_fields(t | related) :: list(atom)
  def read_fields(stand_in) do
    stand_in
    |> leaves()
    |> Enum.map(fn {_kind, name} -> name end)
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  Returns true if the given stand-in gives nil for every row it has a value for, whatever it reads
  of them. One that runs a fn is taken as able to give another value.
  """
  @spec always_nil?(t) :: boolean
  def always_nil?(stand_in),
    do: fixed_value(stand_in) == {:ok, nil} or gives_only_nil?(stand_in)

  @doc """
  Returns the stand-in giving what the given op says old clients get, or `:unservable` when the op
  says nothing. The models are the one right before the op and the one right after it.
  """
  @spec from_option(%{atom => any}, models) :: {:ok, t} | :unservable
  def from_option(op, models) do
    case Value.fetch_old_clients_get(op) do
      {:ok, value} when value in [nil, []] -> {:ok, {:constant, value}}
      {:ok, value} -> resolve_option(value, op, models)
      :error -> :unservable
    end
  end

  @doc """
  Returns the labels of every enum the given stand-in reads or is of, each current to older as they
  were at the point they were noted.
  """
  @spec labels(t | related) :: list(%{atom => Lens.old(atom)})
  def labels({:labels, labels, inner}), do: [labels | labels(inner)]

  def labels({:cast, _from_type, _to_type, inner}), do: labels(inner)

  def labels({:when_nil, inner, other}), do: labels(inner) ++ labels(other)

  def labels({:term, _resolved, reads, _origin}), do: reads_labels(reads)

  def labels({:related, _link, _type, reads}), do: reads_labels(reads)

  def labels({:one_link, _related, several}), do: labels(several)

  def labels(_leaf_or_constant), do: []

  @doc """
  Returns true if the given stand-in may have no value to give for a row of the model it was last
  rewritten for: an enum value new since, one that doesn't cast back, a fn, which can raise, a
  to-one's related row, which the user may not read, or several links where the tab has one.
  """
  @spec may_give_none?(t | related) :: boolean
  def may_give_none?({kind, _name}) when kind in [:field, :reference], do: false

  # Labels or a cast around a constant give every row the same.
  def may_give_none?({:labels, _labels, {:constant, _value}} = stand_in),
    do: value(stand_in, %{}) == :none

  def may_give_none?({:labels, labels, inner}) do
    Lens.new_since() in Map.values(labels) or may_give_none?(inner)
  end

  def may_give_none?({:cast, _from_type, _to_type, {:constant, _value}} = stand_in),
    do: value(stand_in, %{}) == :none

  def may_give_none?({:cast, from_type, to_type, inner}) do
    cast_back(from_type, to_type) != :exact or may_give_none?(inner)
  end

  def may_give_none?({:when_nil, inner, other}) do
    may_give_none?(inner) or may_give_none?(other)
  end

  def may_give_none?({:term, {:function, _module, _function, _args, _type}, _reads, _origin}),
    do: true

  def may_give_none?({:term, _resolved, reads, _origin}), do: any_may_give_none?(reads)

  def may_give_none?({:related, {:to_one, _name}, _type, _reads}), do: true

  # A row the user may not read is only left out of a set.
  def may_give_none?({:related, _link, _type, reads}), do: any_may_give_none?(reads)

  def may_give_none?({:one_link, _related, several}), do: may_give_none?(several)

  def may_give_none?({:constant, _value}), do: false

  def may_give_none?(:none), do: true

  @doc """
  Returns the given trees of related data, each as `reads/1` gives it, as one.
  """
  @spec merge_reads(Enumerable.t()) :: %{(atom | {module, atom}) => map}
  def merge_reads(trees), do: Enum.reduce(trees, %{}, &deep_merge(nil, &1, &2))

  @doc """
  Returns true if the given stand-in has no value to give for any row of the given entity type in the
  given model, whatever the row holds: it needs a constant the older model has no value for. A fn is
  taken as able to give one. The model is the one `nilable?/3` takes.
  """
  @spec never_gives?(t, %{atom => any}, module) :: boolean
  def never_gives?(stand_in, model, entity_type) do
    fixed_value(stand_in) == :none or
      stand_in
      |> needed()
      |> Enum.any?(&needs_none?(&1, model, entity_type))
  end

  @doc """
  Returns true if the given stand-in can give nil for a row of the given entity type in the given
  model, the one it was last rewritten for. The model has to have the types of the related rows it
  reads through a to-one too.
  """
  @spec nilable?(t, %{atom => any}, module) :: boolean
  # The model has no system attributes, which are never nil in a stored row.
  def nilable?({:field, name}, model, entity_type) do
    Enum.any?(model.entity_types[entity_type].attributes, fn {attribute, _type, opts} ->
      attribute == name and opts[:optional] == true
    end)
  end

  def nilable?({:reference, name}, model, entity_type) do
    Enum.any?(model.entity_types[entity_type].relationships, fn {relationship, type, opts} ->
      not is_list(type) and reference_field(relationship) == name and opts[:optional] == true
    end)
  end

  def nilable?({:labels, _labels, inner}, model, entity_type),
    do: nilable?(inner, model, entity_type)

  def nilable?({:cast, _from_type, _to_type, inner}, model, entity_type),
    do: nilable?(inner, model, entity_type)

  def nilable?({:when_nil, inner, other}, model, entity_type) do
    nilable?(inner, model, entity_type) and nilable?(other, model, entity_type)
  end

  def nilable?({:term, resolved, reads, _origin}, model, entity_type) do
    nilable_term?(resolved, &nilable_path?(&1, reads, model, entity_type))
  end

  # Nothing requires a to-many to lead to a row.
  def nilable?({:one_link, _related, _several}, _model, _entity_type), do: true

  def nilable?({:constant, value}, _model, _entity_type), do: is_nil(value)

  def nilable?(:none, _model, _entity_type), do: false

  @doc """
  Returns the related rows the given stand-in reads, for
  `Hologram.Policy.Edges.derive_stand_ins/2`: for every step it takes to them, the chain of keys
  `reads/1` has them under, their entity type, and the names of the current fields it reads of them.
  Rows that are only counted or gone through have none. Empty when it reads the row itself only.
  """
  @spec paths(t | related) :: list({list(atom | {module, atom}), module, list(atom)})
  def paths(stand_in) do
    stand_in
    |> related()
    |> Enum.flat_map(fn {:related, link, type, reads} ->
      key = row_key(link)
      related_reads = Map.values(reads)

      names =
        related_reads
        |> Enum.flat_map(&fields/1)
        |> Enum.uniq()
        |> Enum.sort()

      further_paths =
        for read <- related_reads,
            {chain, further_type, further_names} <- paths(read),
            do: {[key | chain], further_type, further_names}

      [{[key], type, names} | further_paths]
    end)
  end

  @doc """
  Returns, for every chain of keys `paths/1` gives, the names `read_fields/1` gives of the related
  rows at its end.
  """
  @spec read_paths(t | related) :: %{list(atom | {module, atom}) => list(atom)}
  def read_paths(stand_in) do
    stand_in
    |> related()
    |> Enum.flat_map(fn {:related, link, _type, reads} ->
      key = row_key(link)
      related_reads = Map.values(reads)

      names =
        related_reads
        |> Enum.flat_map(&read_fields/1)
        |> Enum.uniq()
        |> Enum.sort()

      further =
        for read <- related_reads,
            {chain, further_names} <- read_paths(read),
            do: {[key | chain], further_names}

      [{[key], names} | further]
    end)
    |> Enum.reduce(%{}, fn {chain, names}, paths ->
      Map.update(paths, chain, names, &Enum.sort(Enum.uniq(&1 ++ names)))
    end)
  end

  @doc """
  Returns the related data the given stand-in reads, in the shape
  `Hologram.Migration.Value.Evaluator.reads/1` gives and in current names, or an empty map when it
  reads the row itself only.
  """
  @spec reads(t | related) :: %{(atom | {module, atom}) => map}
  def reads(stand_in) do
    stand_in
    |> related()
    |> Enum.map(fn {:related, link, _type, reads} ->
      subtree =
        reads
        |> Enum.map(fn {_key, read} -> reads(read) end)
        |> merge_reads()

      %{row_key(link) => subtree}
    end)
    |> merge_reads()
  end

  @doc """
  Returns the highest revision among the fields the given stand-in reads, or nil when none of them
  has one or it reads none. The fields are those of the given row and of the related rows it holds,
  the references they are found by included. Takes the row as `value/2` does, each row a struct with
  its revisions.

  The link of a to-many that was a to-one has no revision, and neither has what stands in for
  several. What a tab writes there becomes links, which no revision judges.
  """
  @spec revision(t, map) :: pos_integer | nil
  def revision(stand_in, row) do
    stand_in
    |> revisions(row)
    |> Enum.max(fn -> nil end)
  end

  @doc """
  Returns the given stand-in, computed from rows of the given entity type as they were right before
  the given op, as it is computed from them right after it. Returns `:unservable` when it reads a
  field the op leaves no value for, or related rows the op leaves no way to. The entity type goes by
  its name right before the op. The models are the one right before the op and the one right after
  it.
  """
  @spec rewrite(t, %{atom => any}, module, models) :: {:ok, t} | :unservable
  # It goes with its type.
  def rewrite(
        stand_in,
        %{op: :delete_entity_type, entity_type: entity_type},
        entity_type,
        _models
      ),
      do: {:ok, stand_in}

  # The links go first, so that what the op puts in a field's place, spelled as of the op, isn't
  # rewritten.
  def rewrite(stand_in, op, entity_type, {model, _next_model} = models) do
    linked = drop_links(stand_in, op, entity_type)

    if breaks_link?(linked, op, entity_type, models) do
      :unservable
    else
      relinked = rename_links(linked, op, entity_type)
      leaf = changed_leaf(op, model)

      if leaf != nil and reads_leaf?(relinked, entity_type, {op.entity_type, leaf}),
        do: rewrite_leaf(relinked, entity_type, {op.entity_type, leaf}, change(op, models)),
        else: {:ok, relinked}
    end
  end

  @doc """
  Returns the value the given stand-in gives for the given row, or `:none` when it has none to
  give: the row doesn't have a field it reads, or holds a value the older model has none for, or a
  fn fails on it. The first failure of each `old_clients_get:` in a process is logged.

  The row holds the related data `reads/1` names, in the shape
  `Hologram.Migration.Value.Evaluator` takes. A to-one's name the row doesn't have is a field it
  doesn't have, which is how a related row the user may not read is told from a nil reference.
  """
  @spec value(t, map) :: {:ok, any} | :none
  def value(stand_in, row), do: value(stand_in, row, :lenient)

  # Gives what `value/2` does, for an app's tests of its migrations, which have to fail rather than
  # see a row kept from the tab: a field the row doesn't have and a fn that fails raise, and so does
  # a fn giving a value of another type than the member had. A row holding one value only of a
  # to-many that was a to-one has to give its id.
  @doc false
  @spec value!(t, map) :: {:ok, any} | :none
  def value!(stand_in, row), do: value(stand_in, row, :strict)

  defp value({kind, name}, row, mode) when kind in [:field, :reference] do
    case Map.fetch(row, name) do
      {:ok, value} -> {:ok, value}
      :error -> missing(mode, name)
    end
  end

  defp value({:labels, labels, inner}, row, mode) do
    with {:ok, value} <- value(inner, row, mode) do
      older = Map.get(labels, value, value)

      if older == Lens.new_since(), do: :none, else: {:ok, older}
    end
  end

  defp value({:cast, from_type, to_type, inner}, row, mode) do
    with {:ok, value} <- value(inner, row, mode) do
      cast(value, from_type, to_type)
    end
  end

  defp value({:when_nil, inner, other}, row, mode) do
    with {:ok, nil} <- value(inner, row, mode) do
      value(other, row, mode)
    end
  end

  defp value({:term, resolved, reads, origin}, row, mode),
    do: evaluate(resolved, reads, row, {origin, mode})

  # A row read for something else has its relationships, but holds no related rows.
  defp value({:one_link, {:related, link, _type, _reads}, several}, row, mode) do
    case {Map.fetch(row, row_key(link)), mode} do
      {{:ok, []}, _mode} -> {:ok, nil}
      {{:ok, [%{id: nil}]}, :strict} -> refuse_no_id!(row_key(link))
      {{:ok, [%{id: id}]}, _mode} -> {:ok, id}
      {{:ok, [_row]}, :strict} -> refuse_no_id!(row_key(link))
      {{:ok, [_row | _others]}, _mode} -> value(several, row, mode)
      {_not_loaded, _mode} -> missing(mode, row_key(link))
    end
  end

  defp value({:constant, value}, _row, _mode), do: {:ok, value}

  defp value(:none, _row, _mode), do: :none

  defp any_may_give_none?(reads),
    do: Enum.any?(reads, fn {_key, read} -> may_give_none?(read) end)

  # Whether the op leaves no way to some related rows the stand-in reads: a relationship it goes
  # through is deleted or points elsewhere, or the rows' type is deleted. So does one turned
  # optional whose op says what old clients get, as the rows that value leads to aren't the ones it
  # leads to now.
  defp breaks_link?(stand_in, op, entity_type, models) do
    stand_in
    |> related()
    |> Enum.any?(fn {:related, link, related_type, reads} ->
      (op.op == :delete_entity_type and op.entity_type == related_type) or
        changes_link?(op, link_member(link, entity_type), models) or
        Enum.any?(reads, fn {_key, read} -> breaks_link?(read, op, related_type, models) end)
    end)
  end

  defp cast(nil, _from_type, _to_type), do: {:ok, nil}

  # The texts a string turned float can have held that the driver gives no float for.
  defp cast(:NaN, :float, :string), do: {:ok, "NaN"}

  defp cast(:inf, :float, :string), do: {:ok, "Infinity"}

  defp cast(:"-inf", :float, :string), do: {:ok, "-Infinity"}

  # Reading a text of a million digits takes long, and raises past a limit.
  defp cast(value, :string, _to_type)
       when is_binary(value) and byte_size(value) > @number_text_max_bytes,
       do: :none

  # Counts only when the older value is one the current value would be cast from. A row of another
  # model can hold a value of another type here, which the codec would raise on.
  defp cast(value, from_type, to_type) do
    with true <- Validator.attribute_value_valid?(value, from_type),
         wire = Codec.encode_wire(value, from_type),
         {:ok, older} <- Cast.value(wire, from_type, to_type),
         {:ok, recast} when recast == wire <- Cast.value(older, to_type, from_type),
         {:ok, native} <- Codec.decode_wire(older, to_type) do
      {:ok, native}
    else
      _no_cast_back -> :none
    end
  end

  # What the given op does to the field it changes: `{:relabel, fun}` gives the field's labels after
  # it, `{:replace, stand_in}` what the field's value before it is computed from, and
  # `{:retype, type, older_type}` the type it has after it and the one before.
  defp change(%{op: :add_enum_value} = op, _models) do
    case Value.fetch_old_clients_get(op) do
      {:ok, older} -> {:relabel, &Map.put(&1, op.value, Map.get(&1, older, older))}
      :error -> {:relabel, &Map.put(&1, op.value, Lens.new_since())}
    end
  end

  # One the older model has keeps its label, since rows no longer hold it.
  defp change(%{op: :delete_enum_value} = op, _models) do
    {:relabel,
     fn labels ->
       if labels[op.value] == Lens.new_since(), do: Map.delete(labels, op.value), else: labels
     end}
  end

  defp change(%{op: :rename_enum_value} = op, _models) do
    {:relabel,
     fn labels ->
       {older, others} = Map.pop(labels, op.from, op.from)

       Map.put(others, op.to, older)
     end}
  end

  defp change(%{op: :rename_attribute} = op, _models), do: {:replace, {:field, op.to}}

  defp change(%{op: :rename_relationship} = op, _models),
    do: {:replace, {:reference, reference_field(op.to)}}

  defp change(%{op: kind} = op, models) when kind in [:delete_attribute, :delete_relationship],
    do: replace_with_option(op, models)

  defp change(op, {model, next_model} = models) do
    {kind, {name, type, opts}} = Value.fill_member(op, model)
    {^kind, {^name, next_type, next_opts}} = Value.fill_member(op, next_model)
    leaf = member_leaf(kind, name)

    cond do
      # No client is sent a server_only value, an old one included.
      next_opts[:server_only] == true -> :unservable
      next_type != type -> change_type(kind, {type, next_type}, op, models)
      opts[:optional] != true and next_opts[:optional] == true -> fill_nil(leaf, op, models)
      true -> {:replace, leaf}
    end
  end

  # With no option, a row with several links has no value.
  defp change_type(:relationship, {type, [type]}, op, models) do
    several =
      case from_option(op, models) do
        {:ok, stand_in} -> stand_in
        :unservable -> :none
      end

    {:replace, {:one_link, {:related, {:to_many, op.name}, type, %{}}, several}}
  end

  # A relationship pointing at another entity type holds nothing an old tab could take.
  defp change_type(:relationship, _types, _op, _models), do: :unservable

  defp change_type(:attribute, {type, next_type}, op, models) do
    cond do
      Value.fetch_old_clients_get(op) != :error -> replace_with_option(op, models)
      cast_back(next_type, type) == :none -> :unservable
      true -> {:retype, next_type, type}
    end
  end

  # The field the given op changes, as a leaf naming it as it is before the op, or nil. It's one of
  # the entity type the op is on.
  defp changed_leaf(%{op: kind} = op, _model)
       when kind in [:add_enum_value, :delete_enum_value, :rename_enum_value],
       do: {:field, op.attribute}

  defp changed_leaf(%{op: kind} = op, _model) when kind in [:delete_attribute, :update_attribute],
    do: {:field, op.name}

  defp changed_leaf(%{op: kind} = op, model)
       when kind in [:delete_relationship, :update_relationship],
       do: to_one_leaf(model, op.entity_type, op.name)

  defp changed_leaf(%{op: :rename_attribute} = op, _model), do: {:field, op.from}

  defp changed_leaf(%{op: :rename_relationship} = op, model),
    do: to_one_leaf(model, op.entity_type, op.from)

  defp changed_leaf(_op, _model), do: nil

  # Whether the given op makes the given relationship lead to other rows than it did. The member is
  # the entity type the relationship is declared on and its name.
  defp changes_link?(%{op: :delete_relationship} = op, member, _models),
    do: member == {op.entity_type, op.name}

  defp changes_link?(%{op: :update_relationship} = op, member, {model, next_model}) do
    if member == {op.entity_type, op.name} do
      {_name, type, opts} = relationship(model, op.entity_type, op.name)
      {_next_name, next_type, next_opts} = relationship(next_model, op.entity_type, op.name)
      turned_optional? = opts[:optional] != true and next_opts[:optional] == true

      type != next_type or (turned_optional? and Value.fetch_old_clients_get(op) != :error)
    else
      false
    end
  end

  defp changes_link?(_op, _member, _models), do: false

  defp deep_merge(_key, left, right), do: Map.merge(left, right, &deep_merge/3)

  # A deleted to-many that old clients get as empty leaves no link to give.
  defp drop_links(stand_in, %{op: :delete_relationship} = op, entity_type) do
    if Value.fetch_old_clients_get(op) == {:ok, []},
      do: drop_links_to(stand_in, {op.entity_type, op.name}, entity_type),
      else: stand_in
  end

  defp drop_links(stand_in, _op, _entity_type), do: stand_in

  defp drop_links_to({:related, link, type, reads}, member, _entity_type),
    do: {:related, link, type, map_reads(reads, &drop_links_to(&1, member, type))}

  defp drop_links_to({:one_link, {:related, link, _type, _reads}, _several} = node, member, type) do
    if link_member(link, type) == member,
      do: {:constant, nil},
      else: map_inner(node, &drop_links_to(&1, member, type))
  end

  defp drop_links_to(stand_in, member, entity_type),
    do: map_inner(stand_in, &drop_links_to(&1, member, entity_type))

  defp evaluate(resolved, reads, row, {origin, mode}) do
    with {:ok, value} <- term_value(resolved, reads, row, mode) do
      cond do
        fits?(resolved, value, origin.type) ->
          {:ok, value}

        mode == :strict ->
          raise ArgumentError,
                "the old_clients_get of #{inspect(origin.name)} on #{inspect(origin.entity)} " <>
                  "(line #{origin.line} of its migration) gave a value that isn't of the type " <>
                  "the member had: #{inspect(value)}"

        true ->
          warn_once(resolved, origin, "gave a value that isn't of the type the member had")

          :none
      end
    end
  catch
    kind, reason ->
      if mode == :strict, do: :erlang.raise(kind, reason, __STACKTRACE__)

      warn_once(resolved, origin, failure(kind, reason))

      :none
  end

  # Names the exception only, since its message can hold the row's values.
  defp failure(:error, reason) do
    %exception{} = Exception.normalize(:error, reason, [])

    "raised #{inspect(exception)}"
  end

  defp failure(:exit, _reason), do: "exited"

  defp failure(:throw, _value), do: "threw a value"

  defp field_revisions(row, fields) do
    row.__meta__.revisions
    |> Map.take(fields)
    |> Map.values()
  end

  defp fill_nil(leaf, op, models) do
    with {:ok, _value} <- Value.fetch_old_clients_get(op),
         {:ok, other} <- from_option(op, models) do
      {:replace, {:when_nil, leaf, other}}
    else
      :error -> {:replace, leaf}
      :unservable -> :unservable
    end
  end

  defp fits?(_resolved, nil, _type), do: true

  # Only a fn can give anything else than the type it was resolved for.
  defp fits?({:function, _module, _function, _args, _type}, value, type) do
    case type do
      {:enum, _owner, _name, values} -> value in values
      type -> Validator.attribute_value_valid?(value, Resolver.codec_type(type))
    end
  end

  defp fits?(_resolved, _value, _type), do: true

  # What the given stand-in gives for every row, or `:varies` when it reads a field or related rows,
  # or runs a fn. No fn is run to find out: a lens is built once for many tabs, and one failure would
  # count for all.
  defp fixed_value(stand_in) do
    if leaves(stand_in) == [] and related(stand_in) == [] and not runs_function?(stand_in),
      do: value(stand_in, %{}),
      else: :varies
  end

  # The same as `always_nil?/1`, for what reads a row.
  defp gives_only_nil?({:labels, _labels, inner}), do: always_nil?(inner)

  defp gives_only_nil?({:cast, _from_type, _to_type, inner}), do: always_nil?(inner)

  defp gives_only_nil?({:when_nil, inner, other}), do: always_nil?(inner) and always_nil?(other)

  defp gives_only_nil?({:term, resolved, reads, _origin}), do: only_nil_term?(resolved, reads)

  defp gives_only_nil?(_one_link_leaf_or_constant), do: false

  # The fields of the row itself the given stand-in reads.
  defp leaves({kind, _name} = leaf) when kind in [:field, :reference], do: [leaf]

  defp leaves({:labels, _labels, inner}), do: leaves(inner)

  defp leaves({:cast, _from_type, _to_type, inner}), do: leaves(inner)

  defp leaves({:when_nil, inner, other}), do: leaves(inner) ++ leaves(other)

  defp leaves({:term, _resolved, reads, _origin}),
    do: Enum.flat_map(reads, fn {_name, read} -> leaves(read) end)

  defp leaves({:related, _link, _type, _reads}), do: []

  defp leaves({:one_link, _related, several}), do: leaves(several)

  defp leaves({:constant, _value}), do: []

  defp leaves(:none), do: []

  # The entity type the link's relationship is declared on and its name, for a link of a row of the
  # given type.
  defp link_member({:referencing, type, name}, _entity_type), do: {type, name}

  defp link_member({_kind, name}, entity_type), do: {entity_type, name}

  # The revisions of what a row is found by that the row itself holds: the reference of one that
  # points at the main row.
  defp link_revisions({:referencing, _type, name}, row),
    do: field_revisions(row, [reference_field(name)])

  defp link_revisions(_link, _row), do: []

  # The given node with what the given function gives for each node right inside it.
  defp map_inner({:labels, labels, inner}, fun), do: {:labels, labels, fun.(inner)}

  defp map_inner({:cast, from_type, to_type, inner}, fun),
    do: {:cast, from_type, to_type, fun.(inner)}

  defp map_inner({:when_nil, inner, other}, fun), do: {:when_nil, fun.(inner), fun.(other)}

  defp map_inner({:term, resolved, reads, origin}, fun),
    do: {:term, resolved, map_reads(reads, fun), origin}

  defp map_inner({:one_link, related, several}, fun),
    do: {:one_link, fun.(related), fun.(several)}

  defp map_inner(leaf_or_constant, _fun), do: leaf_or_constant

  defp map_reads(reads, fun), do: Map.new(reads, fn {key, read} -> {key, fun.(read)} end)

  # The given node with what the given function gives for each related node of the row itself.
  defp map_related({:related, _link, _type, _reads} = related, fun), do: fun.(related)

  defp map_related(stand_in, fun), do: map_inner(stand_in, &map_related(&1, fun))

  # A row of an app's test has to give what is read of it, keys leading to related rows included.
  defp missing(:lenient, _key), do: :none

  defp missing(:strict, key) do
    raise Hologram.MisuseError,
          "the row gives no #{inspect(key)}, which what old tabs get is computed from - give it " <>
            "in the row"
  end

  # A row of an app's test holding one row only of a to-many that was a to-one has to give its id.
  defp refuse_no_id!(key) do
    raise Hologram.MisuseError,
          "the only row under #{inspect(key)} gives no :id, which what old tabs get is - give it " <>
            "in the row"
  end

  defp member_leaf(:attribute, name), do: {:field, name}

  defp member_leaf(:relationship, name), do: {:reference, reference_field(name)}

  # The stand-ins the given one has no value without.
  defp needed({:labels, _labels, inner}), do: [inner]

  defp needed({:cast, _from_type, _to_type, inner}), do: [inner]

  defp needed({:when_nil, inner, other}) do
    if always_nil?(inner), do: [inner, other], else: [inner]
  end

  # What only a fallback reads isn't needed.
  defp needed({:term, resolved, reads, _origin}) do
    resolved
    |> without_fallbacks(reads)
    |> own_reads(reads)
    |> Map.values()
  end

  # What stands in for several links isn't needed, since a row may have fewer.
  defp needed(_one_link_leaf_or_constant), do: []

  # Whether a needed stand-in, or one of what's read of related rows, never gives a value. Those are
  # needed only through a required to-one, since a row may have none of any others.
  defp needs_none?({:related, {:to_one, name}, type, reads}, model, entity_type) do
    not nilable?({:reference, reference_field(name)}, model, entity_type) and
      Enum.any?(reads, fn {_key, read} -> needs_none?(read, model, type) end)
  end

  defp needs_none?({:related, _set_link, _type, _reads}, _model, _entity_type), do: false

  defp needs_none?(stand_in, model, entity_type), do: never_gives?(stand_in, model, entity_type)

  # One that gives no value for any row gives nothing but nil either.
  defp only_nil_path?([name], reads) do
    read = Map.fetch!(reads, name)

    always_nil?(read) or fixed_value(read) == :none
  end

  defp only_nil_path?([key | rest], reads) do
    {:related, _link, _type, related_reads} = Map.fetch!(reads, key)

    only_nil_path?(rest, related_reads)
  end

  # The same for a term with the given reads. A fn is taken as able to give another value.
  defp only_nil_term?({:value, value, _type}, _reads), do: is_nil(value)

  defp only_nil_term?({:name, path, _type}, reads), do: only_nil_path?(path, reads)

  defp only_nil_term?({:most_common, set, attribute, _type, _ranks}, reads) do
    set
    |> set_keys()
    |> Enum.concat([attribute])
    |> only_nil_path?(reads)
  end

  defp only_nil_term?({:concat, operands}, reads),
    do: Enum.any?(operands, &only_nil_term?(&1, reads))

  defp only_nil_term?({:at, {:split, text, _separator}, _position}, reads),
    do: only_nil_term?(text, reads)

  defp only_nil_term?({:coalesce, values}, reads),
    do: Enum.all?(values, &only_nil_term?(&1, reads))

  defp only_nil_term?(_count_or_function, _reads), do: false

  # The given reads, only with what the given term names.
  defp own_reads(term, reads) do
    term
    |> term_paths()
    |> Enum.reduce(%{}, fn {keys, field}, taken -> take_read(taken, reads, keys, field) end)
  end

  # Whether the given path can give nil: what it ends in, or a reference on the way.
  defp nilable_path?([name], reads, model, entity_type),
    do: nilable?(Map.fetch!(reads, name), model, entity_type)

  defp nilable_path?([hop | rest], reads, model, entity_type) do
    {:related, {:to_one, name}, related_type, related_reads} = Map.fetch!(reads, hop)

    nilable?({:reference, reference_field(name)}, model, entity_type) or
      nilable_path?(rest, related_reads, model, related_type)
  end

  # Whether the given term can give nil, where the given function tells it of each path it names.
  defp nilable_term?({:function, _module, _function, _args, _type}, _nilable_path?), do: true

  defp nilable_term?({:value, value, _type}, _nilable_path?), do: is_nil(value)

  defp nilable_term?({:name, path, _type}, nilable_path?), do: nilable_path?.(path)

  defp nilable_term?({:count, _set}, _nilable_path?), do: false

  # The set may be empty.
  defp nilable_term?({:most_common, _set, _attribute, _type, _ranks}, _nilable_path?), do: true

  defp nilable_term?({:concat, operands}, nilable_path?),
    do: Enum.any?(operands, &nilable_term?(&1, nilable_path?))

  # A split always has a first part.
  defp nilable_term?({:at, {:split, text, _separator}, {:value, 0, _type}}, nilable_path?),
    do: nilable_term?(text, nilable_path?)

  defp nilable_term?({:at, _split, _position}, _nilable_path?), do: true

  defp nilable_term?({:coalesce, values}, nilable_path?),
    do: Enum.all?(values, &nilable_term?(&1, nilable_path?))

  # The labels right around a field are the field's own, so a later op on its enum goes into them.
  defp put_change({:labels, labels, leaf}, leaf, {:relabel, relabel}),
    do: put_labels(relabel.(labels), leaf)

  defp put_change(leaf, leaf, {:relabel, relabel}), do: put_labels(relabel.(%{}), leaf)

  # Both are cast back, so that the cast of the field stays right around it, where a later type
  # change looks for it. A nil casts to itself, so it gives what casting the whole would.
  defp put_change(
         {:cast, from_type, to_type, leaf},
         leaf,
         {:replace, {:when_nil, leaf, other}}
       ),
       do: {:when_nil, {:cast, from_type, to_type, leaf}, {:cast, from_type, to_type, other}}

  # The labels stay right around the field the same way, for a later op on its enum.
  defp put_change({:labels, labels, leaf}, leaf, {:replace, {:when_nil, leaf, other}}),
    do: {:when_nil, {:labels, labels, leaf}, {:labels, labels, other}}

  defp put_change(leaf, leaf, {:replace, stand_in}), do: stand_in

  # Cast back over all the type changes at once, since a type between can't hold every value both
  # ends can: a float turned integer and float again goes out as it is. Every pair a chain of casts
  # back joins has a cast back of its own.
  defp put_change({:cast, type, oldest_type, leaf}, leaf, {:retype, next_type, type}) do
    if next_type == oldest_type,
      do: leaf,
      else: {:cast, next_type, oldest_type, leaf}
  end

  defp put_change(leaf, leaf, {:retype, next_type, type}), do: {:cast, next_type, type, leaf}

  # The related rows' own fields are changed by `put_changes/4`.
  defp put_change({:related, _link, _type, _reads} = related, _leaf, _change), do: related

  defp put_change(stand_in, leaf, change),
    do: map_inner(stand_in, &put_change(&1, leaf, change))

  # The related rows go first, so that what is put in place of a field of the row itself isn't
  # changed again.
  defp put_changes(stand_in, entity_type, {changed_type, leaf} = changed, change) do
    nested =
      map_related(stand_in, fn {:related, link, type, reads} ->
        {:related, link, type, map_reads(reads, &put_changes(&1, type, changed, change))}
      end)

    if entity_type == changed_type, do: put_change(nested, leaf, change), else: nested
  end

  defp put_labels(labels, leaf) when labels == %{}, do: leaf

  defp put_labels(labels, leaf), do: {:labels, labels, leaf}

  # Adds what's read at the end of the given keys, each leading to related rows: a field with its
  # type, or nil when the rows are only counted.
  defp put_read(reads, [], nil, _entity_type, _model), do: reads

  defp put_read(reads, [], {name, type}, entity_type, model),
    do: Map.put(reads, name, read_leaf(model.entity_types[entity_type], name, type))

  defp put_read(reads, [key | rest], field, entity_type, model) do
    {link, related_type} = read_link(key, entity_type, model)

    {:related, ^link, ^related_type, related_reads} =
      Map.get(reads, key, {:related, link, related_type, %{}})

    changed = put_read(related_reads, rest, field, related_type, model)

    Map.put(reads, key, {:related, link, related_type, changed})
  end

  # An entity is resolved to its to-one's reference, also where an attribute has the same name. No
  # attribute's type is a reference, so the type tells them apart. A row's own id can have it too.
  defp read_leaf(_entry, name, {:reference, _target}) when name != :id, do: {:reference, name}

  # An attribute's name goes first where a to-one's reference has the same one, as it does where the
  # resolver reads it.
  defp read_leaf(entry, name, _type) do
    reference? =
      Enum.any?(entry.relationships, fn {relationship, type, _opts} ->
        not is_list(type) and reference_field(relationship) == name
      end)

    if reference? and not List.keymember?(entry.attributes, name, 0),
      do: {:reference, name},
      else: {:field, name}
  end

  # The link the given key of a row of the given entity type stands for, with the type of the rows
  # it leads to.
  defp read_link({type, name}, _entity_type, _model), do: {{:referencing, type, name}, type}

  defp read_link(name, entity_type, model) do
    case relationship(model, entity_type, name) do
      {^name, [type], _opts} -> {{:to_many, name}, type}
      {^name, type, _opts} -> {{:to_one, name}, type}
    end
  end

  defp read_set(rows, reads, mode) do
    values = Enum.map(rows, &read_values(reads, &1, mode))

    if :none in values,
      do: :none,
      else: {:ok, Enum.map(values, fn {:ok, row_values} -> row_values end)}
  end

  # A row of the set has to have every value read of it, and one the user may not read isn't in it.
  # A row read for something else has its relationships, but holds no related rows.
  defp read_value({:related, link, _type, reads}, row, mode) do
    case Map.fetch(row, row_key(link)) do
      {:ok, nil} -> {:ok, nil}
      {:ok, %NotIncluded{}} -> :none
      {:ok, rows} when is_list(rows) -> read_set(rows, reads, mode)
      {:ok, related_row} -> read_values(reads, related_row, mode)
      :error -> missing(mode, row_key(link))
    end
  end

  defp read_value(stand_in, row, mode), do: value(stand_in, row, mode)

  defp read_values(reads, row, mode) do
    Enum.reduce_while(reads, {:ok, %{}}, fn {key, read}, {:ok, values} ->
      case read_value(read, row, mode) do
        {:ok, value} -> {:cont, {:ok, Map.put(values, key, value)}}
        :none -> {:halt, :none}
      end
    end)
  end

  defp reads_labels(reads), do: Enum.flat_map(reads, fn {_key, read} -> labels(read) end)

  # Whether the given stand-in of the given entity type reads the given leaf of the type it's with,
  # of the row itself or of related rows.
  defp reads_leaf?(stand_in, entity_type, {changed_type, leaf} = changed) do
    (entity_type == changed_type and leaf in leaves(stand_in)) or
      stand_in
      |> related()
      |> Enum.any?(fn {:related, _link, type, reads} ->
        Enum.any?(reads, fn {_key, read} -> reads_leaf?(read, type, changed) end)
      end)
  end

  defp reads_revisions(reads, row),
    do: Enum.flat_map(reads, fn {_key, read} -> revisions(read, row) end)

  # The names come from the release's own migrations, so the atoms this makes are bounded by the
  # history. The field of a relationship renamed or deleted since may name no field of any struct.
  # sobelow_skip ["DOS.BinToAtom"]
  defp reference_field(name) do
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    :"#{name}_id"
  end

  # What the given stand-in reads of the rows related to the row itself.
  defp related({:related, _link, _type, _reads} = related), do: [related]

  defp related({:labels, _labels, inner}), do: related(inner)

  defp related({:cast, _from_type, _to_type, inner}), do: related(inner)

  defp related({:when_nil, inner, other}), do: related(inner) ++ related(other)

  defp related({:term, _resolved, reads, _origin}),
    do: Enum.flat_map(reads, fn {_key, read} -> related(read) end)

  defp related({:one_link, related, several}), do: [related | related(several)]

  defp related(_leaf_or_constant), do: []

  defp related_revisions({:related, link, _type, reads}, row) do
    related_rows =
      case Map.get(row, row_key(link)) do
        %NotIncluded{} -> []
        related -> List.wrap(related)
      end

    for related_row <- related_rows,
        revision <- link_revisions(link, related_row) ++ reads_revisions(reads, related_row),
        do: revision
  end

  defp relationship(model, entity_type, name),
    do: List.keyfind(model.entity_types[entity_type].relationships, name, 0)

  defp rename_link({:referencing, type, name}, op, _entity_type) do
    {:referencing, rename_type(type, op), rename_relationship(name, op, type)}
  end

  defp rename_link({kind, name}, op, entity_type),
    do: {kind, rename_relationship(name, op, entity_type)}

  # The given stand-in with the relationships it goes through, and the types of the related rows,
  # under their names right after the given op.
  defp rename_links(stand_in, op, entity_type) do
    map_related(stand_in, fn {:related, link, type, reads} ->
      {:related, rename_link(link, op, entity_type), rename_type(type, op),
       map_reads(reads, &rename_links(&1, op, type))}
    end)
  end

  defp rename_relationship(
         name,
         %{op: :rename_relationship, entity_type: entity_type, from: name} = op,
         entity_type
       ),
       do: op.to

  defp rename_relationship(name, _op, _entity_type), do: name

  defp rename_type(type, %{op: :rename_entity_type, from: type} = op), do: op.to

  defp rename_type(type, _op), do: type

  defp replace_with_option(op, models) do
    with {:ok, stand_in} <- from_option(op, models) do
      {:replace, stand_in}
    end
  end

  # A constant resolves as a literal in an expression does, as the check that took it resolved it.
  defp resolve_option(value, op, {model, next_model}) do
    expression = if is_struct(value, Value), do: value, else: %Value{term: {:value, value}}
    {kind, member} = Value.fill_member(op, model)

    target =
      kind
      |> Value.fill_target(member, op)
      |> Map.put(:option, :old_clients_get)

    %{term: resolved, type: type} =
      Value.resolve!(expression, next_model, op.entity_type, target)

    origin = %{entity: op.entity_type, line: op.line, name: op.name, type: type}

    case resolved do
      {:value, value, _type} ->
        {:ok, {:constant, value}}

      resolved ->
        {:ok, {:term, resolved, term_reads(resolved, op.entity_type, next_model), origin}}
    end
  end

  defp revisions(read, row) do
    revised = without_links(read)

    related =
      revised
      |> related()
      |> Enum.flat_map(&related_revisions(&1, row))

    field_revisions(row, fields(revised)) ++ related
  end

  defp rewrite_leaf(_stand_in, _entity_type, _changed, :unservable), do: :unservable

  defp rewrite_leaf(stand_in, entity_type, changed, change),
    do: {:ok, put_changes(stand_in, entity_type, changed, change)}

  # The key a row holds the rows the given link leads to under, as the loader puts it.
  defp row_key({:referencing, type, name}), do: {type, name}

  defp row_key({_kind, name}), do: name

  defp runs_function?({:labels, _labels, inner}), do: runs_function?(inner)

  defp runs_function?({:cast, _from_type, _to_type, inner}), do: runs_function?(inner)

  defp runs_function?({:when_nil, inner, other}),
    do: runs_function?(inner) or runs_function?(other)

  defp runs_function?({:term, {:function, _module, _function, _args, _type}, _reads, _origin}),
    do: true

  defp runs_function?({:term, _resolved, reads, _origin}),
    do: Enum.any?(reads, fn {_name, read} -> runs_function?(read) end)

  defp runs_function?(_leaf_or_constant), do: false

  defp set_keys({:referencing, type, name}), do: [{type, name}]

  defp set_keys({:relationship, path}), do: path

  # The given term with what each coalesce in it gives for the row in its place. A fallback is read only
  # when the values before it are nil, so one the row has no value for takes nothing from them.
  defp settle_coalesces({:coalesce, values}, reads, row, mode) do
    Enum.reduce_while(values, {:ok, {:value, nil, nil}}, fn value, all_nil ->
      case term_value(value, reads, row, mode) do
        {:ok, nil} -> {:cont, all_nil}
        {:ok, given} -> {:halt, {:ok, {:value, given, nil}}}
        :none -> {:halt, :none}
      end
    end)
  end

  defp settle_coalesces({:concat, operands}, reads, row, mode) do
    settled = Enum.map(operands, &settle_coalesces(&1, reads, row, mode))

    if :none in settled,
      do: :none,
      else: {:ok, {:concat, Enum.map(settled, fn {:ok, operand} -> operand end)}}
  end

  defp settle_coalesces({:at, {:split, text, separator}, position}, reads, row, mode) do
    with {:ok, settled} <- settle_coalesces(text, reads, row, mode) do
      {:ok, {:at, {:split, settled, separator}, position}}
    end
  end

  defp settle_coalesces(term, _reads, _row, _mode), do: {:ok, term}

  defp take_read(taken, _reads, [], nil), do: taken

  defp take_read(taken, reads, [], {name, _type}),
    do: Map.put(taken, name, Map.fetch!(reads, name))

  defp take_read(taken, reads, [key | rest], field) do
    {:related, link, type, related_reads} = Map.fetch!(reads, key)
    {:related, ^link, ^type, related_taken} = Map.get(taken, key, {:related, link, type, %{}})

    Map.put(
      taken,
      key,
      {:related, link, type, take_read(related_taken, related_reads, rest, field)}
    )
  end

  # What the given term reads, each as the keys leading to related rows and the field read of them
  # with its type: nil for rows that are only counted. A fn's fields are told by name alone.
  defp term_paths({:function, _module, _function, args, _type}),
    do: Enum.map(args, &{[], {&1, nil}})

  defp term_paths({:value, _value, _type}), do: []

  defp term_paths({:name, path, type}) do
    {hops, [name]} = Enum.split(path, -1)

    [{hops, {name, type}}]
  end

  defp term_paths({kind, terms}) when kind in [:coalesce, :concat],
    do: Enum.flat_map(terms, &term_paths/1)

  defp term_paths({:at, {:split, text, _separator}, _position}), do: term_paths(text)

  defp term_paths({:count, set}), do: [{set_keys(set), nil}]

  defp term_paths({:most_common, set, attribute, type, _ranks}),
    do: [{set_keys(set), {attribute, type}}]

  defp term_reads(resolved, entity_type, model) do
    resolved
    |> term_paths()
    |> Enum.reduce(%{}, fn {keys, field}, reads ->
      put_read(reads, keys, field, entity_type, model)
    end)
  end

  defp term_value(term, reads, row, mode) do
    with {:ok, settled} <- settle_coalesces(term, reads, row, mode),
         own_reads = own_reads(settled, reads),
         {:ok, values} <- read_values(own_reads, row, mode) do
      {:ok, Evaluator.evaluate(settled, values)}
    end
  end

  # The leaf reading the given relationship's reference in the given model, or nil for a to-many,
  # which has none.
  defp to_one_leaf(model, entity_type, name) do
    {_name, type, _opts} = relationship(model, entity_type, name)

    if is_list(type), do: nil, else: member_leaf(:relationship, name)
  end

  # A session computes it for each row it sends, so one warning has to do for all of them.
  defp warn_once(resolved, origin, problem) do
    key = {__MODULE__, :warned, origin, resolved}

    if Process.put(key, true) != true do
      Logger.warning(
        "Hologram: the old_clients_get of #{inspect(origin.name)} on #{inspect(origin.entity)} " <>
          "(line #{origin.line} of its migration) #{problem}. Tabs of an older data model " <>
          "aren't sent the rows it happens for."
      )
    end

    :ok
  end

  # The given term with each coalesce in it only up to the first value that isn't nil for every row, as
  # what comes after it isn't read for each of them.
  defp without_fallbacks({:coalesce, values}, reads) do
    {only_nil, others} = Enum.split_while(values, &only_nil_term?(&1, reads))
    always_read = only_nil ++ Enum.take(others, 1)

    {:coalesce, Enum.map(always_read, &without_fallbacks(&1, reads))}
  end

  defp without_fallbacks({:concat, operands}, reads),
    do: {:concat, Enum.map(operands, &without_fallbacks(&1, reads))}

  defp without_fallbacks({:at, {:split, text, separator}, position}, reads),
    do: {:at, {:split, without_fallbacks(text, reads), separator}, position}

  defp without_fallbacks(term, _reads), do: term

  # The given node with nothing read for a link, which has no revision.
  defp without_links({:one_link, _related, _several}), do: :none

  defp without_links({:related, _link, _type, _reads} = related), do: related

  defp without_links(stand_in), do: map_inner(stand_in, &without_links/1)
end
