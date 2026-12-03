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
  # Values are native, as the evaluator's are (see `Hologram.Migration.Value.Evaluator`). A row may
  # have no value a stand-in can give, which isn't the same as nil: the caller keeps such a row from
  # the tab.

  require Logger

  alias Hologram.DB.Codec
  alias Hologram.Entity.Validator
  alias Hologram.Migration.Value
  alias Hologram.Migration.Value.Evaluator
  alias Hologram.Migration.Value.Resolver
  alias Hologram.Mutation.Translation.Cast
  alias Hologram.Sync.Lens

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
  #     each field the resolved term names, as it was spelled at the op, as a stand-in of its own.
  #   * `{:constant, value}` - the value
  @type t ::
          leaf
          | {:labels, %{atom => Lens.old(atom)}, t}
          | {:cast, atom, atom, t}
          | {:when_nil, t, t}
          | {:term, Resolver.resolved(), %{atom => t}, origin}
          | {:constant, any}

  @type leaf :: {:field, atom} | {:reference, atom}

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
  Returns the names of the current fields the given stand-in reads, each once and sorted.
  """
  @spec fields(t) :: list(atom)
  def fields(stand_in) do
    stand_in
    |> leaves()
    |> Enum.map(fn {_kind, name} -> name end)
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  Returns true if the given stand-in gives nil for every row, as it reads none of a row's fields.
  One that runs a fn is taken as able to give another value.
  """
  @spec always_nil?(t) :: boolean
  def always_nil?(stand_in), do: fixed_value(stand_in) == {:ok, nil}

  @doc """
  Returns the stand-in giving what the given op says old clients get, or `:unservable` when the op
  says nothing or its value reads rows other than the one it's computed for. The models are the
  one right before the op and the one right after it.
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
  @spec labels(t) :: list(%{atom => Lens.old(atom)})
  def labels({:labels, labels, inner}), do: [labels | labels(inner)]

  def labels({:cast, _from_type, _to_type, inner}), do: labels(inner)

  def labels({:when_nil, inner, other}), do: labels(inner) ++ labels(other)

  def labels({:term, _resolved, reads, _origin}),
    do: Enum.flat_map(reads, fn {_name, read} -> labels(read) end)

  def labels(_leaf_or_constant), do: []

  @doc """
  Returns true if the given stand-in may have no value to give for a row of the model it was last
  rewritten for: an enum value new since, one that doesn't cast back, or a fn, which can raise.
  """
  @spec may_give_none?(t) :: boolean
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

  def may_give_none?({:term, _resolved, reads, _origin}) do
    Enum.any?(reads, fn {_name, read} -> may_give_none?(read) end)
  end

  def may_give_none?({:constant, _value}), do: false

  @doc """
  Returns true if the given stand-in has no value to give for any row, whatever the row holds: it
  needs a constant the older model has no value for. A fn is taken as able to give one.
  """
  @spec never_gives?(t) :: boolean
  def never_gives?(stand_in) do
    fixed_value(stand_in) == :none or
      stand_in
      |> needed()
      |> Enum.any?(&never_gives?/1)
  end

  @doc """
  Returns true if the given stand-in can give nil for a row of the given entity type in the given
  model, the one it was last rewritten for.
  """
  @spec nilable?(t, %{atom => any}, module) :: boolean
  # The model has no system attributes, which are never nil in a stored row.
  def nilable?({:field, name}, model, entity_type) do
    Enum.any?(model.entities[entity_type].attributes, fn {attribute, _type, opts} ->
      attribute == name and opts[:optional] == true
    end)
  end

  def nilable?({:reference, name}, model, entity_type) do
    Enum.any?(model.entities[entity_type].relationships, fn {relationship, type, opts} ->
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
    nilable_term?(resolved, &nilable?(Map.fetch!(reads, &1), model, entity_type))
  end

  def nilable?({:constant, value}, _model, _entity_type), do: is_nil(value)

  @doc """
  Returns the given stand-in, computed from rows of the given entity type as they were right before
  the given op, as it is computed from them right after it. Returns `:unservable` when it reads a
  field the op leaves no value for. The entity type goes by its name right before the op. The models
  are the one right before the op and the one right after it.
  """
  @spec rewrite(t, %{atom => any}, module, models) :: {:ok, t} | :unservable
  def rewrite(stand_in, op, entity_type, {model, _next_model} = models) do
    leaf = changed_leaf(op, entity_type, model)

    if leaf in leaves(stand_in) do
      rewrite_leaf(stand_in, leaf, change(op, models))
    else
      {:ok, stand_in}
    end
  end

  @doc """
  Returns the value the given stand-in gives for the given row, or `:none` when it has none to
  give: the row doesn't have a field it reads, or holds a value the older model has none for, or a
  fn fails on it. The first failure of each `old_clients_get:` in a process is logged.
  """
  @spec value(t, %{atom => any}) :: {:ok, any} | :none
  def value({kind, name}, row) when kind in [:field, :reference] do
    case Map.fetch(row, name) do
      {:ok, value} -> {:ok, value}
      :error -> :none
    end
  end

  def value({:labels, labels, inner}, row) do
    with {:ok, value} <- value(inner, row) do
      older = Map.get(labels, value, value)

      if older == Lens.new_since(), do: :none, else: {:ok, older}
    end
  end

  def value({:cast, from_type, to_type, inner}, row) do
    with {:ok, value} <- value(inner, row) do
      cast(value, from_type, to_type)
    end
  end

  def value({:when_nil, inner, other}, row) do
    with {:ok, nil} <- value(inner, row) do
      value(other, row)
    end
  end

  def value({:term, resolved, reads, origin}, row) do
    with {:ok, values} <- read_values(reads, row) do
      evaluate(resolved, values, origin)
    end
  end

  def value({:constant, value}, _row), do: {:ok, value}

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

  # A to-one pointing at another entity type holds nothing an old tab could take.
  defp change_type(:relationship, _types, _op, _models), do: :unservable

  defp change_type(:attribute, {type, next_type}, op, models) do
    cond do
      Value.fetch_old_clients_get(op) != :error -> replace_with_option(op, models)
      cast_back(next_type, type) == :none -> :unservable
      true -> {:retype, next_type, type}
    end
  end

  # The field of the given entity type the given op changes, as a leaf naming it as it is before the
  # op, or nil.
  defp changed_leaf(%{op: kind, entity: entity_type} = op, entity_type, _model)
       when kind in [:add_enum_value, :delete_enum_value, :rename_enum_value],
       do: {:field, op.attribute}

  defp changed_leaf(%{op: kind, entity: entity_type} = op, entity_type, _model)
       when kind in [:delete_attribute, :modify_attribute],
       do: {:field, op.name}

  defp changed_leaf(%{op: kind, entity: entity_type} = op, entity_type, model)
       when kind in [:delete_relationship, :modify_relationship],
       do: to_one_leaf(model, entity_type, op.name)

  defp changed_leaf(%{op: :rename_attribute, entity: entity_type} = op, entity_type, _model),
    do: {:field, op.from}

  defp changed_leaf(%{op: :rename_relationship, entity: entity_type} = op, entity_type, model),
    do: to_one_leaf(model, entity_type, op.from)

  defp changed_leaf(_op, _entity_type, _model), do: nil

  defp evaluate(resolved, values, origin) do
    value = Evaluator.evaluate(resolved, values)

    if fits?(resolved, value, origin.type) do
      {:ok, value}
    else
      warn_once(resolved, origin, "gave a value that isn't of the type the member had")

      :none
    end
  catch
    kind, reason ->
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

  # What the given stand-in gives for every row, or `:varies` when it reads a field or runs a fn. No
  # fn is run to find out: a lens is built once for many tabs, and one failure would count for all.
  defp fixed_value(stand_in) do
    if leaves(stand_in) == [] and not runs_function?(stand_in),
      do: value(stand_in, %{}),
      else: :varies
  end

  defp leaves({kind, _name} = leaf) when kind in [:field, :reference], do: [leaf]

  defp leaves({:labels, _labels, inner}), do: leaves(inner)

  defp leaves({:cast, _from_type, _to_type, inner}), do: leaves(inner)

  defp leaves({:when_nil, inner, other}), do: leaves(inner) ++ leaves(other)

  defp leaves({:term, _resolved, reads, _origin}),
    do: Enum.flat_map(reads, fn {_name, read} -> leaves(read) end)

  defp leaves({:constant, _value}), do: []

  defp member_leaf(:attribute, name), do: {:field, name}

  defp member_leaf(:relationship, name), do: {:reference, reference_field(name)}

  # The stand-ins the given one has no value without.
  defp needed({:labels, _labels, inner}), do: [inner]

  defp needed({:cast, _from_type, _to_type, inner}), do: [inner]

  defp needed({:when_nil, inner, _other}), do: [inner]

  defp needed({:term, _resolved, reads, _origin}), do: Map.values(reads)

  defp needed(_leaf_or_constant), do: []

  # Whether the given term can give nil, where the given function tells it of each field it names.
  defp nilable_term?({:function, _module, _function, _args, _type}, _nilable_field?), do: true

  defp nilable_term?({:value, value, _type}, _nilable_field?), do: is_nil(value)

  defp nilable_term?({:name, [name], _type}, nilable_field?), do: nilable_field?.(name)

  defp nilable_term?({:concat, operands}, nilable_field?),
    do: Enum.any?(operands, &nilable_term?(&1, nilable_field?))

  # A split always has a first part.
  defp nilable_term?({:at, {:split, text, _separator}, {:value, 0, _type}}, nilable_field?),
    do: nilable_term?(text, nilable_field?)

  defp nilable_term?({:at, _split, _position}, _nilable_field?), do: true

  defp nilable_term?({:coalesce, values}, nilable_field?),
    do: Enum.all?(values, &nilable_term?(&1, nilable_field?))

  defp own_term(resolved, origin, entry) do
    if Evaluator.reads(resolved) == %{} do
      {:ok, {:term, resolved, read_leaves(resolved, entry), origin}}
    else
      :unservable
    end
  end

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

  defp put_change({kind, _name} = leaf, _changed_leaf, _change)
       when kind in [:field, :reference],
       do: leaf

  defp put_change({:labels, labels, inner}, leaf, change),
    do: {:labels, labels, put_change(inner, leaf, change)}

  defp put_change({:cast, from_type, to_type, inner}, leaf, change),
    do: {:cast, from_type, to_type, put_change(inner, leaf, change)}

  defp put_change({:when_nil, inner, other}, leaf, change),
    do: {:when_nil, put_change(inner, leaf, change), put_change(other, leaf, change)}

  defp put_change({:term, resolved, reads, origin}, leaf, change) do
    changed =
      Map.new(reads, fn {read, stand_in} -> {read, put_change(stand_in, leaf, change)} end)

    {:term, resolved, changed, origin}
  end

  defp put_change({:constant, _value} = constant, _leaf, _change), do: constant

  defp put_labels(labels, leaf) when labels == %{}, do: leaf

  defp put_labels(labels, leaf), do: {:labels, labels, leaf}

  # An attribute's name goes first where a to-one's reference has the same one, as it does where the
  # resolver reads it.
  defp read_leaf(entry, name) do
    reference? =
      Enum.any?(entry.relationships, fn {relationship, type, _opts} ->
        not is_list(type) and reference_field(relationship) == name
      end)

    if reference? and not List.keymember?(entry.attributes, name, 0),
      do: {:reference, name},
      else: {:field, name}
  end

  # An entity is resolved to its to-one's reference, also where an attribute has the same name. No
  # attribute's type is a reference, so the type tells them apart. A row's own id can have it too.
  defp read_leaves({:name, [name], {:reference, _target}}, _entry) when name != :id,
    do: %{name => {:reference, name}}

  defp read_leaves(resolved, entry) do
    resolved
    |> term_fields()
    |> Map.new(&{&1, read_leaf(entry, &1)})
  end

  defp read_values(reads, row) do
    Enum.reduce_while(reads, {:ok, %{}}, fn {name, read}, {:ok, values} ->
      case value(read, row) do
        {:ok, value} -> {:cont, {:ok, Map.put(values, name, value)}}
        :none -> {:halt, :none}
      end
    end)
  end

  # The names come from the release's own migrations, so the atoms this makes are bounded by the
  # history. The field of a relationship renamed or deleted since may name no field of any struct.
  # sobelow_skip ["DOS.BinToAtom"]
  defp reference_field(name) do
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    :"#{name}_id"
  end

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
      Value.resolve!(expression, next_model, op.entity, target)

    origin = %{entity: op.entity, line: op.line, name: op.name, type: type}

    case resolved do
      {:value, value, _type} -> {:ok, {:constant, value}}
      resolved -> own_term(resolved, origin, next_model.entities[op.entity])
    end
  end

  defp rewrite_leaf(_stand_in, _leaf, :unservable), do: :unservable

  defp rewrite_leaf(stand_in, leaf, change), do: {:ok, put_change(stand_in, leaf, change)}

  defp runs_function?({:labels, _labels, inner}), do: runs_function?(inner)

  defp runs_function?({:cast, _from_type, _to_type, inner}), do: runs_function?(inner)

  defp runs_function?({:when_nil, inner, other}),
    do: runs_function?(inner) or runs_function?(other)

  defp runs_function?({:term, {:function, _module, _function, _args, _type}, _reads, _origin}),
    do: true

  defp runs_function?({:term, _resolved, reads, _origin}),
    do: Enum.any?(reads, fn {_name, read} -> runs_function?(read) end)

  defp runs_function?(_leaf_or_constant), do: false

  # The fields of the row itself the given term names, of one that reads no other row.
  defp term_fields({:function, _module, _function, args, _type}), do: args

  defp term_fields({:value, _value, _type}), do: []

  defp term_fields({:name, [name], _type}), do: [name]

  defp term_fields({kind, terms}) when kind in [:coalesce, :concat],
    do: Enum.flat_map(terms, &term_fields/1)

  defp term_fields({:at, {:split, text, _separator}, _position}), do: term_fields(text)

  # The leaf reading the given relationship's reference in the given model, or nil for a to-many,
  # which has none.
  defp to_one_leaf(model, entity_type, name) do
    {_name, type, _opts} = List.keyfind(model.entities[entity_type].relationships, name, 0)

    if is_list(type), do: nil, else: member_leaf(:relationship, name)
  end

  # A session computes it for each row it sends, so one warning has to do for all of them.
  defp warn_once(resolved, origin, problem) do
    key = {__MODULE__, :warned, origin, resolved}

    if Process.put(key, true) != true do
      Logger.warning(
        "Hologram: the old_clients_get of #{inspect(origin.name)} on #{inspect(origin.entity)} " <>
          "(line #{origin.line} of its migration) #{problem}. Tabs of an older model " <>
          "aren't sent the rows it happens for."
      )
    end

    :ok
  end
end
