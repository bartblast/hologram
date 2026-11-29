defmodule Hologram.Mutation.Translation.Fill do
  @moduledoc false

  # What a write built against an older model is given for a member added since, or made required
  # since, the way the rows at rest were given it: the member's backfill, or the default declared
  # for it, as `Hologram.Migration.Value.fills/2` reads them for a single row. A computed backfill
  # runs on the write's own values as they stand at the op's step of the walk, spelled by the names
  # the model there gives them. What it reads of other rows, and what an update doesn't carry of its
  # own row, is read from the rows at rest, under the names they have now.

  alias Hologram.DB
  alias Hologram.DB.Codec
  alias Hologram.Entity
  alias Hologram.Entity.Validator
  alias Hologram.Migration.History
  alias Hologram.Migration.Value
  alias Hologram.Migration.Value.Evaluator
  alias Hologram.Migration.Value.Loader
  alias Hologram.Migration.Value.Resolver

  @system_fields Enum.map(Entity.system_attributes(), &elem(&1, 0))

  @type t :: %{
          backfill: {:constant, any} | {:computed, Resolver.resolved()},
          field: String.t(),
          nulls_only: boolean,
          type: atom
        }

  # Where the walk stands when a write is filled: the write's type and the model right before the
  # op, the steps after it, the running model, and for a create, the targets the batch links it to,
  # by relationship.
  @type context :: %{
          current: %{atom => any},
          edges: %{String.t() => list(any)},
          entity: module,
          later: list(History.step()),
          model: %{atom => any}
        }

  @doc """
  Returns what the given op fills, read against the models before and after it, or nil when it
  fills nothing: its backfill, or for a required attribute it adds, or one it makes required
  keeping its type, the default declared for it. The field is the one a write sets, a to-one's
  reference field for a relationship, and the type the one its value has after the op.
  """
  @spec of(%{atom => any}, %{atom => any}, %{atom => any}) :: t | nil
  def of(op, pre_model, post_model) do
    case Value.fills([op], pre_model) do
      [fill] -> from_backfill(fill, post_model)
      [] -> declared_default(op, pre_model, post_model)
    end
  end

  @doc """
  Returns whether the given update carries a field the given fill reads that no current write
  can carry: the input of a split or a merge, which the rows at rest were filled from before it
  went.
  """
  @spec reads_gone_field?(t, map, context) :: boolean
  def reads_gone_field?(%{backfill: {:computed, term}}, %{"data" => %{} = data}, context) do
    term
    |> own_reads(context.model, context.entity)
    |> Enum.any?(fn {field, name} ->
      Map.has_key?(data, field) and forward(context, context.entity, name) == :error
    end)
  end

  def reads_gone_field?(_fill, _entry, _context), do: false

  @doc """
  Returns the value the given fill gives the given create or update, as the wire carries it, with
  the fields of the write the fill read, spelled by the names the model at the op gives them.

  Returns `:skip` when the write's values or ids don't decode, for the parse to refuse, when an
  update's row isn't at rest, and when an update's fill reads a field gone since or raises.
  Returns `:unfillable` when a create's fill reads a field of another row gone since, or raises.
  """
  @spec value(t, map, context) :: {:ok, any, list(String.t())} | :skip | :unfillable
  def value(%{backfill: {:constant, value}} = fill, _entry, _context) do
    {:ok, Codec.encode_wire(value, fill.type), []}
  end

  def value(%{backfill: {:computed, term}} = fill, entry, context) do
    own = own_fields(context.model, context.entity)
    refusal = if entry["op"] == "create", do: :unfillable, else: :skip

    # A write of a type gone since is refused or dropped further on in the walk.
    with {:ok, _current_type} <- skip_gone(forward_type(context, context.entity)),
         {:ok, carried} <- carried_values(entry, own),
         :ok <- check_reads(term, entry, carried, context, refusal),
         {:ok, row} <- row(term, entry, carried, context),
         {:ok, value} <- evaluate(term, row, fill.type, refusal) do
      read =
        term
        |> own_reads(context.model, context.entity)
        |> Enum.filter(fn {_field, name} -> Map.has_key?(carried, name) end)
        |> Enum.map(&elem(&1, 0))

      {:ok, value, read}
    end
  end

  defp skip_gone(:error), do: :skip

  defp skip_gone(found), do: found

  defp from_backfill(fill, post_model) do
    {field, type} =
      case fill.kind do
        :attribute ->
          {_name, type, _opts} = attribute(post_model, fill.entity, fill.member)

          {Atom.to_string(fill.member), type}

        :relationship ->
          {"#{fill.member}_id", :id}
      end

    backfill =
      case fill.backfill do
        {:computed, %{term: term}} -> {:computed, term}
        constant -> constant
      end

    %{backfill: backfill, field: field, nulls_only: fill.nulls_only, type: type}
  end

  # The default the rows at rest took, which a unique attribute takes none of, as one value would
  # repeat its key.
  defp declared_default(%{op: :add_attribute} = op, _pre_model, post_model) do
    default_fill(post_model, op.entity, op.name, false)
  end

  defp declared_default(%{op: :change_attribute} = op, pre_model, post_model) do
    {_name, from_type, from_opts} = attribute(pre_model, op.entity, op.name)
    {_name, to_type, _to_opts} = attribute(post_model, op.entity, op.name)

    if from_opts[:optional] == true and from_type == to_type,
      do: default_fill(post_model, op.entity, op.name, true)
  end

  defp declared_default(_op, _pre_model, _post_model), do: nil

  defp default_fill(model, entity_type, name, nulls_only) do
    {_name, type, opts} = attribute(model, entity_type, name)

    if opts[:optional] != true and opts[:default] != nil and opts[:unique] != true do
      %{
        backfill: {:constant, opts[:default]},
        field: Atom.to_string(name),
        nulls_only: nulls_only,
        type: type
      }
    end
  end

  # The value as the wire carries it. One the field's type can't carry, as an Elixir fn can return,
  # fails the same way a raise does.
  defp evaluate(term, row, type, refusal) do
    value =
      term
      |> Evaluator.evaluate(row)
      |> Codec.encode_wire(type)

    {:ok, value}
  catch
    _kind, _reason -> refusal
  end

  defp references(refs) do
    refs
    |> Map.values()
    |> Enum.reject(&is_nil/1)
  end

  # An id a read goes by is one the database can hold, or the write is left for the parse to refuse.
  defp check_ids(ids) do
    if Enum.all?(ids, &Validator.attribute_value_valid?(&1, :id)), do: :ok, else: :skip
  end

  # The write's own values the model at the op knows, decoded as it types them.
  defp carried_values(entry, own) do
    data =
      case Map.get(entry, "data") do
        %{} = data -> data
        _absent -> %{}
      end

    Enum.reduce_while(data, {:ok, %{}}, fn {field, value}, {:ok, acc} ->
      case decode_carried(own, field, value) do
        {:ok, name, decoded} -> {:cont, {:ok, Map.put(acc, name, decoded)}}
        :unknown -> {:cont, {:ok, acc}}
        :error -> {:halt, :skip}
      end
    end)
  end

  defp decode_carried(own, field, value) do
    with {:ok, {name, type}} <- fetch_own(own, field),
         {:ok, decoded} <- Codec.decode_wire(value, type) do
      {:ok, name, decoded}
    end
  end

  defp fetch_own(own, field) do
    case Map.fetch(own, field) do
      {:ok, member} -> {:ok, member}
      :error -> :unknown
    end
  end

  # Every member the fill reads from the rows at rest has to stand there now. A create reads its
  # own fields from itself and its own to-many from the batch's links, and nothing at rest points
  # at a row not made yet. An update reads from its row at rest only what it doesn't carry.
  defp check_reads(term, entry, carried, context, refusal) do
    create? = entry["op"] == "create"

    gone? =
      term
      |> read_paths()
      |> Enum.flat_map(&rest_members(&1, create?, carried, context))
      |> Enum.any?(fn {entity_type, name} -> forward(context, entity_type, name) == :error end)

    if gone?, do: refusal, else: :ok
  end

  defp rest_members([{_type, _ref} | _rest], true, _carried, _context), do: []

  defp rest_members([{type, ref} | rest], false, _carried, context) do
    [{type, ref} | members(rest, type, context.model)]
  end

  defp rest_members([name], create?, carried, context) do
    if create? or Map.has_key?(carried, name), do: [], else: [{context.entity, name}]
  end

  defp rest_members([hop | rest], create?, _carried, context) do
    target = target(context.model, context.entity, hop)

    if create? and to_many?(context.model, context.entity, hop),
      do: members(rest, target, context.model),
      else: [{context.entity, hop} | members(rest, target, context.model)]
  end

  defp members([], _entity_type, _model), do: []

  defp members([name], entity_type, _model), do: [{entity_type, name}]

  defp members([hop | rest], entity_type, model) do
    [{entity_type, hop} | members(rest, target(model, entity_type, hop), model)]
  end

  # The paths of names the term reads from the row it fills: a set of rows pointing at it under
  # its type and relationship, an attribute ranked over a set after the set's path.
  defp read_paths({:name, path, _type}), do: [path]

  defp read_paths({:function, _module, _function, args, _type}), do: Enum.map(args, &[&1])

  defp read_paths({:value, _value, _type}), do: []

  defp read_paths({kind, terms}) when kind in [:concat, :coalesce],
    do: Enum.flat_map(terms, &read_paths/1)

  defp read_paths({:at, {:split, text, _separator}, _position}), do: read_paths(text)

  defp read_paths({:count, set}), do: [set_path(set)]

  defp read_paths({:most_common, set, attribute, _type, _ranks}) do
    path =
      set
      |> set_path()
      |> List.insert_at(-1, attribute)

    [path]
  end

  defp set_path({:relationship, path}), do: path

  defp set_path({:referencing, type, ref}), do: [{type, ref}]

  # The fields of the write's own row the term reads, a to-one it reads through by its reference,
  # each as the wire spells it and as the row holds it.
  defp own_reads(term, model, entity_type) do
    term
    |> read_paths()
    |> Enum.flat_map(fn
      [{_type, _ref} | _rest] ->
        []

      [name] ->
        [{Atom.to_string(name), name}]

      [hop | _rest] ->
        if to_many?(model, entity_type, hop), do: [], else: [{"#{hop}_id", reference_key(hop)}]
    end)
    |> Enum.uniq()
  end

  defp row(term, %{"op" => "create"} = entry, carried, context) do
    {edge_reads, rest_reads} =
      term
      |> Evaluator.reads()
      |> Map.split_with(fn
        {{_type, _ref}, _subtree} -> false
        {hop, _subtree} -> to_many?(context.model, context.entity, hop)
      end)

    # Nothing at rest points at a row not made yet.
    {referencing, at_rest_reads} =
      Map.split_with(rest_reads, &match?({{_type, _ref}, _sub}, &1))

    with {:ok, row} <- at_rest_row(at_rest_reads, entry, carried, context),
         {:ok, row} <- put_edges(row, edge_reads, term, context) do
      filled =
        referencing
        |> Enum.reduce(row, fn {set, _subtree}, acc -> Map.put(acc, set, []) end)
        |> Map.put(:id, entry["id"])

      {:ok, filled}
    end
  end

  defp row(term, entry, carried, context) do
    reads = Evaluator.reads(term)

    missing =
      term
      |> own_reads(context.model, context.entity)
      |> Enum.reject(fn {_field, name} -> Map.has_key?(carried, name) end)

    if missing == [] and reads == %{} do
      {:ok, Map.put(carried, :id, entry["id"])}
    else
      update_row(entry, carried, reads, context)
    end
  end

  # A create's row as the to-one reads see it: its references, under the current names, with the
  # rows at rest they point at attached, and its own values.
  defp at_rest_row(reads, _entry, carried, _context) when reads == %{}, do: {:ok, carried}

  defp at_rest_row(reads, entry, carried, context) do
    refs =
      for {hop, _subtree} <- reads, into: %{} do
        {:ok, {_type, current_hop}} = forward(context, context.entity, hop)

        {reference_key(current_hop), Map.get(carried, reference_key(hop))}
      end

    with :ok <- check_ids(references(refs)) do
      row =
        refs
        |> Map.put(:id, entry["id"])
        |> attach(context.entity, reads, context)
        |> Map.merge(carried)

      {:ok, row}
    end
  end

  # The update's row as it stands at rest, under the references the update sets.
  defp update_row(entry, carried, reads, context) do
    {:ok, current_type} = forward_type(context, context.entity)

    refs =
      for {hop, _subtree} <- reads,
          not match?({_type, _ref}, hop),
          Map.has_key?(carried, reference_key(hop)),
          into: %{} do
        {:ok, {_type, current_hop}} = forward(context, context.entity, hop)

        {reference_key(current_hop), Map.fetch!(carried, reference_key(hop))}
      end

    with :ok <- check_ids([entry["id"] | references(refs)]),
         [stored] <- Loader.load(%{}, current_type, [entry["id"]], DB.mapping()) do
      row =
        stored
        |> Map.merge(refs)
        |> attach(context.entity, reads, context)
        |> Map.merge(carried)

      {:ok, row}
    else
      _skip -> :skip
    end
  end

  # The related rows at rest, under the names they have now, read back under the names the model
  # at the op gives them.
  defp attach(row, entity_type, reads, context) do
    {:ok, current_type} = forward_type(context, entity_type)

    row
    |> Loader.attach_related(
      current_type,
      forward_reads(reads, entity_type, context),
      DB.mapping()
    )
    |> back_row(entity_type, reads, context)
  end

  # A create's own to-many holds the targets the batch links it to. A target is read from the rows
  # at rest only when the term reads more of it than that it is there, and one not at rest yet holds
  # only its id.
  defp put_edges(row, edge_reads, term, context) do
    paths = read_paths(term)

    Enum.reduce_while(edge_reads, {:ok, row}, fn {hop, subtree}, {:ok, acc} ->
      ids =
        context.edges
        |> Map.get(Atom.to_string(hop), [])
        |> Enum.uniq()

      stubs = Enum.map(ids, &%{id: &1})

      targets =
        if ids != [] and Enum.any?(paths, &match?([^hop, _name | _rest], &1)),
          do:
            read_targets(ids, stubs, target(context.model, context.entity, hop), subtree, context),
          else: {:ok, stubs}

      case targets do
        {:ok, targets} -> {:cont, {:ok, Map.put(acc, hop, targets)}}
        :skip -> {:halt, :skip}
      end
    end)
  end

  defp read_targets(ids, stubs, target, subtree, context) do
    {:ok, current_type} = forward_type(context, target)

    with :ok <- check_ids(ids) do
      read =
        subtree
        |> forward_reads(target, context)
        |> Loader.load(current_type, ids, DB.mapping())
        |> Map.new(&{&1.id, back_row(&1, target, subtree, context)})

      {:ok, Enum.map(stubs, &Map.get(read, &1.id, &1))}
    end
  end

  defp forward_reads(reads, entity_type, context) do
    Map.new(reads, fn
      {{type, ref}, subtree} ->
        {:ok, current} = forward(context, type, ref)

        {current, forward_reads(subtree, type, context)}

      {hop, subtree} ->
        {:ok, {_type, current_hop}} = forward(context, entity_type, hop)

        {current_hop, forward_reads(subtree, target(context.model, entity_type, hop), context)}
    end)
  end

  defp back_row(nil, _entity_type, _reads, _context), do: nil

  defp back_row(row, entity_type, reads, context) do
    own =
      for {_field, {name, _type}} <- own_fields(context.model, entity_type),
          {:ok, {_current_type, current}} <- [forward(context, entity_type, name)],
          into: Map.take(row, @system_fields) do
        {name, Map.get(row, current)}
      end

    Enum.reduce(reads, own, fn
      {{type, ref} = set, subtree}, acc ->
        {:ok, current} = forward(context, type, ref)

        rows = Enum.map(Map.get(row, current, []), &back_row(&1, type, subtree, context))

        Map.put(acc, set, rows)

      {hop, subtree}, acc ->
        {:ok, {_type, current_hop}} = forward(context, entity_type, hop)
        target = target(context.model, entity_type, hop)

        related =
          case Map.get(row, current_hop) do
            rows when is_list(rows) -> Enum.map(rows, &back_row(&1, target, subtree, context))
            related -> back_row(related, target, subtree, context)
          end

        Map.put(acc, hop, related)
    end)
  end

  # The type and name the given member of the given type at the op has in the running model, along
  # the steps after the op, or :error when it is gone.
  defp forward(context, entity_type, name) do
    found =
      Enum.reduce_while(context.later, {entity_type, name}, fn {op, _pre_model, _post_model},
                                                               {type, member} ->
        case forward_op(op, type, member) do
          :gone -> {:halt, :error}
          moved -> {:cont, moved}
        end
      end)

    with {type, member} <- found,
         true <- member?(context.current, type, member) do
      {:ok, {type, member}}
    else
      _gone -> :error
    end
  end

  defp forward_type(context, entity_type) do
    found =
      Enum.reduce_while(context.later, entity_type, fn
        {%{op: :rename_entity, from: type, to: to}, _pre, _post}, type -> {:cont, to}
        {%{op: :delete_entity, entity: type}, _pre, _post}, type -> {:halt, :error}
        _step, type -> {:cont, type}
      end)

    if found != :error and Map.has_key?(context.current.entities, found),
      do: {:ok, found},
      else: :error
  end

  defp forward_op(%{op: :rename_entity, from: type, to: to}, type, member), do: {to, member}

  defp forward_op(%{op: :delete_entity, entity: type}, type, _member), do: :gone

  defp forward_op(%{op: :rename_attribute, entity: type, from: member, to: to}, type, member),
    do: {type, to}

  defp forward_op(%{op: :delete_attribute, entity: type, name: member}, type, member), do: :gone

  defp forward_op(%{op: :rename_relationship, entity: type} = op, type, member) do
    cond do
      member == op.from -> {type, op.to}
      member == reference_key(op.from) -> {type, reference_key(op.to)}
      true -> {type, member}
    end
  end

  defp forward_op(%{op: :delete_relationship, entity: type, name: name}, type, member) do
    if member in [name, reference_key(name)], do: :gone, else: {type, member}
  end

  defp forward_op(_op, type, member), do: {type, member}

  # A system field, an attribute, a relationship, or a to-one's reference field of the type in the
  # given model.
  defp member?(model, entity_type, name) do
    case Map.fetch(model.entities, entity_type) do
      {:ok, entry} ->
        name in @system_fields or List.keymember?(entry.attributes, name, 0) or
          List.keymember?(entry.relationships, name, 0) or
          Enum.any?(entry.relationships, fn {relationship, type, _opts} ->
            not is_list(type) and reference_key(relationship) == name
          end)

      :error ->
        false
    end
  end

  # The fields a write of the type sets in the given model, as the wire spells them, each with the
  # name the row holds it under and its type.
  defp own_fields(model, entity_type) do
    entry = Map.fetch!(model.entities, entity_type)

    attributes =
      Map.new(entry.attributes, fn {name, type, _opts} -> {Atom.to_string(name), {name, type}} end)

    for {name, type, _opts} <- entry.relationships, not is_list(type), into: attributes do
      key = reference_key(name)

      {Atom.to_string(key), {key, :id}}
    end
  end

  defp attribute(model, entity_type, name) do
    model.entities
    |> Map.fetch!(entity_type)
    |> Map.fetch!(:attributes)
    |> List.keyfind!(name, 0)
  end

  defp target(model, entity_type, name) do
    {_name, type, _opts} =
      model.entities
      |> Map.fetch!(entity_type)
      |> Map.fetch!(:relationships)
      |> List.keyfind!(name, 0)

    if is_list(type), do: hd(type), else: type
  end

  defp to_many?(model, entity_type, name) do
    case List.keyfind(Map.fetch!(model.entities, entity_type).relationships, name, 0) do
      {^name, type, _opts} -> is_list(type)
      nil -> false
    end
  end

  # The name comes from the migration history, so it's bounded by the files.
  # sobelow_skip ["DOS.BinToAtom"]
  defp reference_key(name) do
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    :"#{name}_id"
  end
end
