defmodule Hologram.Mutation.Translation.Fill do
  @moduledoc false

  # What a write built against an older model is given for a member added since, or made required
  # since, the way the rows at rest were given it: the member's backfill, or the default declared
  # for it, as `Hologram.Migration.Value.fills/2` reads them for a single row. A computed backfill
  # runs on the write's own values as they stand at the op's step of the walk, spelled by the names
  # the model there gives them. What it reads of other rows, and what an update doesn't carry of its
  # own row, is read from the rows at rest, under the names they have now, and cast back to the types
  # the model there gives them, an enum value to the label it had there. A to-one the write carries is
  # followed by the reference it carries, into the type the to-one points at in that model, whatever
  # became of the relationship since.

  alias Hologram.DB
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.Entity
  alias Hologram.Entity.Validator
  alias Hologram.Migration.History
  alias Hologram.Migration.Value
  alias Hologram.Migration.Value.Evaluator
  alias Hologram.Migration.Value.Loader
  alias Hologram.Migration.Value.Resolver
  alias Hologram.Mutation.Translation.Cast

  # The ops that change what an enum attribute's values are called.
  @label_ops [:add_enum_value, :delete_enum_value, :rename_enum_value]

  @system_fields Enum.map(Entity.system_attributes(), &elem(&1, 0))

  @type t :: %{
          backfill: {:constant, any} | {:computed, Resolver.resolved()},
          chunk_default: boolean,
          field: String.t(),
          kind: :attribute | :relationship,
          member: atom,
          nulls_only: boolean,
          required: boolean,
          type: atom
        }

  # Where the walk stands when a write is filled: the write's type and the model right before the
  # op, the steps after it, the running model, and for a create, the targets the batch links it to,
  # by relationship. The unreadable fields are those of the write whose values can't be known: one a
  # fill couldn't give it, and one holding a value no cast took.
  @type context :: %{
          current: %{atom => any},
          edges: %{String.t() => list(any)},
          entity: module,
          later: list(History.step()),
          model: %{atom => any},
          unreadable: MapSet.t(field)
        }

  # A field as the wire spells it, or the links of a to-many.
  @type field :: String.t() | {:links, String.t()}

  @doc """
  Returns what the op of the given step fills, or nil when it fills nothing: its backfill, or for a
  required attribute it adds, or one it makes required keeping its type, the default declared for
  it. The member is the one the op names, the field the one a write sets, a to-one's reference field
  for a relationship, and the type the one its value has after the op.

  A declared default is the one the op's chunk of its migration file leaves, as the rows at rest
  took it, and so is whether the attribute is required and unique. An attribute added and retyped in
  one chunk takes it in the type the chunk leaves, as its column never had another, so a declared
  default read off the chunk, which `chunk_default` says, is cast by none of the chunk's later ops.
  One made required and retyped in one chunk keeps what is declared right after the op.
  """
  @spec of(History.step()) :: t | nil
  def of({op, pre_model, post_model, chunk_model}) do
    case Value.fills([op], pre_model) do
      [fill] -> from_backfill(fill, post_model)
      [] -> declared_default(op, pre_model, post_model, chunk_model)
    end
  end

  @doc """
  Returns the entity type and name the member of the given fill has in the running model, or `:error`
  when it is gone.
  """
  @spec forward(t, context) :: {:ok, {module, atom}} | :error
  def forward(fill, context) do
    kind = if fill.kind == :relationship, do: :relationship, else: :field

    forward(context, context.entity, kind, fill.member)
  end

  @doc """
  Returns whether the given update carries a field the given fill reads that no current write
  can carry, or would but for a fill that couldn't give it: the input of a split or a merge, which
  the rows at rest were filled from before it went. A reference of a relationship only widened since
  still lands, as a link, so it is not one.
  """
  @spec reads_gone_field?(t, map, context) :: boolean
  def reads_gone_field?(%{backfill: {:computed, term}}, %{"data" => %{} = data}, context) do
    term
    |> own_reads(context.model, context.entity)
    |> Enum.any?(fn {field, name} ->
      (Map.has_key?(data, field) or field in context.unreadable) and not carriable?(context, name)
    end)
  end

  def reads_gone_field?(_fill, _entry, _context), do: false

  @doc """
  Returns the value the given fill gives the given create or update, as the wire carries it, with
  the fields of the write the fill read, spelled by the names the model at the op gives them.

  Returns `:skip` when the write's values or ids don't decode, for the parse to refuse, when an
  update's row isn't at rest, and when the fill can't read its source: a field or a row gone since, a
  field of the write whose value can't be known, or a value at rest no cast takes back to the type the
  field had, as an enum value that had no label at the op. A fill that raises is skipped too. Returns
  `:unfillable` instead for a create of a member required right after the op and in the running model.
  """
  @spec value(t, map, context) :: {:ok, any, list(String.t())} | :skip | :unfillable
  def value(%{backfill: {:constant, value}} = fill, _entry, _context) do
    {:ok, Codec.encode_wire(value, fill.type), []}
  end

  def value(%{backfill: {:computed, term}} = fill, entry, context) do
    own = own_fields(context.model, context.entity)

    # A write of a type gone since is refused or dropped further on in the walk.
    with {:ok, _current_type} <- skip_gone(forward_type(context, context.entity)),
         {:ok, carried} <- carried_values(entry, own, context),
         :ok <- check_readable(term, context),
         {:ok, members} <- rest_reads(term, entry, carried, context),
         {:ok, row} <- read_row(members, term, entry, carried, context),
         {:ok, value} <- evaluate(term, row, fill.type) do
      read =
        term
        |> own_reads(context.model, context.entity)
        |> Enum.filter(fn {_field, name} -> Map.has_key?(carried, name) end)
        |> Enum.map(&elem(&1, 0))

      {:ok, value, read}
    else
      :unreadable ->
        if entry["op"] == "create" and fill.required and required?(fill, context),
          do: :unfillable,
          else: :skip

      :skip ->
        :skip
    end
  end

  defp skip_gone(:error), do: :skip

  defp skip_gone(found), do: found

  defp required?(fill, context) do
    with {:ok, {entity_type, name}} <- forward(fill, context),
         {_name, type, opts} <- member(context.current, entity_type, fill.kind, name) do
      not is_list(type) and opts[:optional] != true
    else
      _gone -> false
    end
  end

  # What the fill reads from the rows at rest comes from one snapshot.
  defp read_row([], term, entry, carried, context), do: row(term, entry, carried, context)

  defp read_row(_members, term, entry, carried, context) do
    {:ok, row} = Connection.snapshot(fn -> row(term, entry, carried, context) end)

    row
  end

  defp from_backfill(fill, post_model) do
    {_name, member_type, opts} = member(post_model, fill.entity, fill.kind, fill.member)

    {field, type} =
      case fill.kind do
        :attribute -> {Atom.to_string(fill.member), member_type}
        :relationship -> {"#{fill.member}_id", :id}
      end

    backfill =
      case fill.backfill do
        {:computed, %{term: term}} -> {:computed, term}
        constant -> constant
      end

    %{
      backfill: backfill,
      chunk_default: false,
      field: field,
      kind: fill.kind,
      member: fill.member,
      nulls_only: fill.nulls_only,
      required: opts[:optional] != true,
      type: type
    }
  end

  # The default the rows at rest took, which a unique attribute takes none of, as one value would
  # repeat its key.
  defp declared_default(%{op: :add_attribute} = op, _pre_model, post_model, chunk_model) do
    case member(chunk_model, op.entity, :attribute, op.name) do
      nil ->
        declared = member(post_model, op.entity, :attribute, op.name)

        default_fill(op, declared, nulls_only: false, chunk_default: false)

      chunk_declared ->
        default_fill(op, chunk_declared, nulls_only: false, chunk_default: true)
    end
  end

  defp declared_default(%{op: :change_attribute} = op, pre_model, post_model, chunk_model) do
    {_name, from_type, from_opts} = member(pre_model, op.entity, :attribute, op.name)
    {_name, to_type, _to_opts} = declared = member(post_model, op.entity, :attribute, op.name)

    declared =
      case member(chunk_model, op.entity, :attribute, op.name) do
        {_name, ^to_type, _opts} = chunk_declared -> chunk_declared
        _retyped_or_gone -> declared
      end

    if from_opts[:optional] == true and from_type == to_type,
      do: default_fill(op, declared, nulls_only: true, chunk_default: false)
  end

  defp declared_default(_op, _pre_model, _post_model, _chunk_model), do: nil

  defp default_fill(op, {_name, type, opts}, nulls_only: nulls_only, chunk_default: chunk?) do
    if opts[:optional] != true and opts[:default] != nil and opts[:unique] != true do
      %{
        backfill: {:constant, opts[:default]},
        chunk_default: chunk?,
        field: Atom.to_string(op.name),
        kind: :attribute,
        member: op.name,
        nulls_only: nulls_only,
        required: true,
        type: type
      }
    end
  end

  # The value as the wire carries it. One the field's type can't carry, as an Elixir fn can return,
  # fails the same way a raise does.
  defp evaluate(term, row, type) do
    value =
      term
      |> Evaluator.evaluate(row)
      |> Codec.encode_wire(type)

    {:ok, value}
  catch
    _kind, _reason -> :unreadable
  end

  # An id a read goes by is one the database can hold, or the write is left for the parse to refuse.
  defp check_ids(ids) do
    if Enum.all?(ids, &Validator.attribute_value_valid?(&1, :id)), do: :ok, else: :skip
  end

  # The fields of the write the term reads are ones whose values are known.
  defp check_readable(term, context) do
    sources =
      term
      |> read_paths()
      |> Enum.flat_map(&own_source(&1, context))

    if Enum.any?(sources, &(&1 in context.unreadable)), do: :unreadable, else: :ok
  end

  # The field of the write's own row the given path starts at.
  defp own_source([{_type, _ref} | _rest], _context), do: []

  defp own_source([name | rest], context) do
    cond do
      rest == [] and field?(context.model, context.entity, name) -> [Atom.to_string(name)]
      to_many?(context.model, context.entity, name) -> [{:links, Atom.to_string(name)}]
      true -> ["#{name}_id"]
    end
  end

  # The write's own values the model at the op knows, decoded as it types them, without those that
  # can't be known.
  defp carried_values(entry, own, context) do
    data =
      case Map.get(entry, "data") do
        %{} = data -> data
        _absent -> %{}
      end

    data
    |> Map.reject(fn {field, _value} -> field in context.unreadable end)
    |> Enum.reduce_while({:ok, %{}}, fn {field, value}, {:ok, acc} ->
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

  # The members the fill reads from the rows at rest, each with the entity type that holds it and
  # whether it is a field or a relationship, all of which have to stand there now. A create reads its
  # own fields from itself and its own to-many from the batch's links, and nothing at rest points at
  # a row not made yet. An update reads from its row at rest only what it doesn't carry. A row a
  # write refers to is read by the id it carries, so only the members read of that row have to stand.
  defp rest_reads(term, entry, carried, context) do
    create? = entry["op"] == "create"

    members =
      term
      |> read_paths()
      |> Enum.flat_map(&rest_members(&1, create?, carried, context))
      |> Enum.uniq()

    if Enum.all?(members, fn {type, kind, name} -> stands?(context, type, kind, name) end),
      do: {:ok, members},
      else: :unreadable
  end

  defp rest_members([{_type, _ref} | _rest], true, _carried, _context), do: []

  defp rest_members([{type, ref} | rest], false, _carried, context) do
    [{type, :relationship, ref} | members(rest, type, context.model)]
  end

  defp rest_members([name], create?, carried, context) do
    if create? or Map.has_key?(carried, name),
      do: [],
      else: members([name], context.entity, context.model)
  end

  defp rest_members([hop | rest], create?, carried, context) do
    related = members(rest, target(context.model, context.entity, hop), context.model)

    cond do
      not create? and not carries?(carried, hop, context) ->
        [{context.entity, :relationship, hop} | related]

      to_many?(context.model, context.entity, hop) ->
        related

      Map.get(carried, reference_key(hop)) == nil ->
        []

      true ->
        related
    end
  end

  # Whether the given values set the reference of the given relationship, one of the write's own.
  defp carries?(carried, hop, context) do
    not to_many?(context.model, context.entity, hop) and
      Map.has_key?(carried, reference_key(hop))
  end

  defp members([], _entity_type, _model), do: []

  # A set of rows is named by its relationship, which no field shares the name of.
  defp members([name], entity_type, model) do
    kind = if field?(model, entity_type, name), do: :field, else: :relationship

    [{entity_type, kind, name}]
  end

  defp members([hop | rest], entity_type, model) do
    [{entity_type, :relationship, hop} | members(rest, target(model, entity_type, hop), model)]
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
    {referencing, own_reads} =
      term
      |> Evaluator.reads()
      |> Map.split_with(&match?({{_type, _ref}, _subtree}, &1))

    {edge_reads, to_one_reads} =
      Map.split_with(own_reads, fn {hop, _subtree} ->
        to_many?(context.model, context.entity, hop)
      end)

    # Nothing at rest points at a row not made yet.
    row =
      Enum.reduce(referencing, Map.put(carried, :id, entry["id"]), fn {set, _subtree}, acc ->
        Map.put(acc, set, [])
      end)

    with {:ok, row} <- put_targets(row, to_one_reads, term, carried, context) do
      put_edges(row, edge_reads, term, context)
    end
  end

  defp row(term, entry, carried, context) do
    {to_one_reads, stored_reads} =
      term
      |> Evaluator.reads()
      |> Map.split_with(fn {hop, _subtree} ->
        is_atom(hop) and carries?(carried, hop, context)
      end)

    stored =
      case stored_paths(term, carried, context) do
        [] -> {:ok, %{id: entry["id"]}}
        paths -> stored_row(entry, stored_reads, paths, context)
      end

    with {:ok, row} <- stored do
      row
      |> Map.merge(carried)
      |> put_targets(to_one_reads, term, carried, context)
    end
  end

  # The paths the term reads that the write doesn't carry the first name of.
  defp stored_paths(term, carried, context) do
    term
    |> read_paths()
    |> Enum.reject(fn
      [{_type, _ref} | _rest] -> false
      [name] -> Map.has_key?(carried, name)
      [hop | _rest] -> carries?(carried, hop, context)
    end)
  end

  # The update's row as it stands at rest, with the related rows it doesn't carry the reference to.
  defp stored_row(entry, reads, paths, context) do
    {:ok, current_type} = forward_type(context, context.entity)

    with :ok <- check_ids([entry["id"]]),
         [stored] <-
           reads
           |> forward_reads(context.entity, context)
           |> Loader.load(current_type, [entry["id"]], DB.mapping()) do
      back_row(stored, context.entity, {reads, paths}, context)
    else
      _malformed_or_gone -> :skip
    end
  end

  # The rows at rest the write's own to-ones refer to, by the references it carries. A row not at
  # rest can't be read.
  defp put_targets(row, reads, term, carried, context) do
    paths = read_paths(term)

    reduce_ok(reads, row, fn {hop, subtree}, acc ->
      case Map.get(carried, reference_key(hop)) do
        nil -> {:ok, Map.put(acc, hop, nil)}
        id -> put_target(acc, hop, id, {subtree, paths_under(paths, hop)}, context)
      end
    end)
  end

  defp put_target(row, hop, id, tree, context) do
    target = target(context.model, context.entity, hop)

    with {:ok, read} <- read_targets([id], target, tree, context),
         {:ok, related} <- Map.fetch(read, id) do
      {:ok, Map.put(row, hop, related)}
    else
      :error -> :unreadable
      failed -> failed
    end
  end

  defp paths_under(paths, hop) do
    for [^hop | [_name | _rest] = rest] <- paths, do: rest
  end

  # A create's own to-many holds the targets the batch links it to. A target is read from the rows
  # at rest only when the term reads more of it than that it is there, and one not at rest yet holds
  # only its id.
  defp put_edges(row, edge_reads, term, context) do
    paths = read_paths(term)

    reduce_ok(edge_reads, row, fn {hop, subtree}, acc ->
      ids =
        context.edges
        |> Map.get(Atom.to_string(hop), [])
        |> Enum.uniq()

      hop_paths = paths_under(paths, hop)
      target = target(context.model, context.entity, hop)

      read =
        if ids != [] and hop_paths != [],
          do: read_targets(ids, target, {subtree, hop_paths}, context),
          else: {:ok, %{}}

      with {:ok, read} <- read do
        {:ok, Map.put(acc, hop, Enum.map(ids, &Map.get(read, &1, %{id: &1})))}
      end
    end)
  end

  # The rows of the given type at the op with the given ids, by id. The tree is the related rows to
  # read of each, with the paths of the fields to read.
  defp read_targets(ids, target, {subtree, _paths} = tree, context) do
    {:ok, current_type} = forward_type(context, target)

    with :ok <- check_ids(ids) do
      subtree
      |> forward_reads(target, context)
      |> Loader.load(current_type, ids, DB.mapping())
      |> back_related(target, tree, context)
      |> by_id()
    end
  end

  defp by_id({:ok, rows}), do: {:ok, Map.new(rows, &{&1.id, &1})}

  defp by_id(:unreadable), do: :unreadable

  defp forward_reads(reads, entity_type, context) do
    Map.new(reads, fn {read, subtree} ->
      {current, related_type} = forward_read(read, entity_type, context)

      {current, forward_reads(subtree, related_type, context)}
    end)
  end

  # What the given read is in the running model, with the type at the op of the rows it reads.
  defp forward_read({type, ref}, _entity_type, context) do
    {:ok, {_type, _ref} = current} = forward(context, type, :relationship, ref)

    {current, type}
  end

  defp forward_read(hop, entity_type, context) do
    {:ok, {_type, current_hop}} = forward(context, entity_type, :relationship, hop)

    {current_hop, target(context.model, entity_type, hop)}
  end

  # A row at rest with the members the fill reads, as the model at the op names and types them, and
  # the related rows it reads.
  defp back_row(nil, _entity_type, _tree, _context), do: {:ok, nil}

  defp back_row(row, entity_type, {reads, paths}, context) do
    with {:ok, own} <- back_fields(row, entity_type, paths, context) do
      reduce_ok(reads, own, fn {read, subtree}, acc ->
        put_related(acc, read, {subtree, paths_under(paths, read)}, row, entity_type, context)
      end)
    end
  end

  defp put_related(back, read, tree, row, entity_type, context) do
    {current, related_type} = forward_read(read, entity_type, context)

    with {:ok, related} <- back_related(Map.get(row, current), related_type, tree, context) do
      {:ok, Map.put(back, read, related)}
    end
  end

  defp back_related(rows, entity_type, tree, context) when is_list(rows) do
    back =
      reduce_ok(rows, [], fn row, acc ->
        with {:ok, back} <- back_row(row, entity_type, tree, context), do: {:ok, [back | acc]}
      end)

    with {:ok, reversed} <- back, do: {:ok, Enum.reverse(reversed)}
  end

  defp back_related(row, entity_type, tree, context),
    do: back_row(row, entity_type, tree, context)

  defp back_fields(row, entity_type, paths, context) do
    types =
      context.model
      |> own_fields(entity_type)
      |> Map.values()
      |> Map.new()

    names = for [name] <- paths, is_map_key(types, name), uniq: true, do: name

    reduce_ok(names, Map.take(row, @system_fields), fn name, acc ->
      with {:ok, value} <- back_value(row, entity_type, name, types[name], context) do
        {:ok, Map.put(acc, name, value)}
      end
    end)
  end

  # A value of an attribute retyped since is cast back to the type it had at the op, and one of an
  # enum at the op to the label it had there.
  defp back_value(row, entity_type, name, type, context) do
    {:ok, {current_type, current}} = forward(context, entity_type, :field, name)

    value = Map.get(row, current)

    case member(context.current, current_type, :attribute, current) do
      _nil when value == nil ->
        {:ok, nil}

      {_name, stored, _opts} when type == :enum ->
        back_label(value, stored, entity_type, name, context)

      {_name, stored, opts} when stored != type ->
        back_cast(value, {stored, opts}, type)

      _same_type_or_reference ->
        {:ok, value}
    end
  end

  defp back_cast(value, {stored, opts}, type) do
    wire = Codec.encode_wire(value, stored)

    with {:ok, cast} <- Cast.value(wire, stored, type, opts),
         {:ok, decoded} <- Codec.decode_wire(cast, type) do
      {:ok, decoded}
    else
      _not_cast -> :unreadable
    end
  end

  # An enum turned to text since holds its labels as text, the only type one is cast to.
  defp back_label(value, stored, entity_type, name, context) when stored in [:enum, :string] do
    {_name, :enum, opts} = member(context.model, entity_type, :attribute, name)

    back =
      {entity_type, name}
      |> label_chunks(context)
      |> Enum.reverse()
      |> reduce_ok(Codec.encode_wire(value, stored), &label_before_chunk/2)

    with {:ok, label} <- back do
      opts
      |> Keyword.get(:values, [])
      |> Enum.find_value(:unreadable, &if(Codec.encode_enum_value(&1) == label, do: {:ok, &1}))
    end
  end

  defp back_label(_value, _stored, _entity_type, _name, _context), do: :unreadable

  # The later steps that can change the labels of the given attribute at the op, in order, by the
  # chunk they're in, each with the attribute as it's called there.
  defp label_chunks(attribute, context) do
    {steps, _current} =
      Enum.flat_map_reduce(context.later, attribute, fn step, {type, member} ->
        op = elem(step, 0)

        case op do
          %{op: kind, entity: ^type, attribute: ^member} when kind in @label_ops ->
            {[{step, {type, member}}], {type, member}}

          %{op: :change_attribute, entity: ^type, name: ^member} ->
            {[{step, {type, member}}], {type, member}}

          _other ->
            {[], forward_op(op, type, :field, member)}
        end
      end)

    Enum.chunk_by(steps, fn {{_op, _pre_model, _post_model, chunk_model}, _attribute} ->
      chunk_model
    end)
  end

  # What the value of the given label was called before the given chunk. The rows at rest take only
  # what a chunk leaves, so a label it takes away and adds again, or turns to text, stayed on them,
  # and none held a label the enum didn't have right before it. Neighboring chunks leaving the same
  # model count as one, which lets no other label through, as the chunk after them checks its own.
  defp label_before_chunk(chunk, label) do
    [{{_op, pre_model, _post_model, _chunk_model}, {type, name}} | _later] = chunk

    before =
      chunk
      |> Enum.reverse()
      |> Enum.reduce(label, fn {step, _attribute}, acc -> label_before(elem(step, 0), acc) end)

    case member(pre_model, type, :attribute, name) do
      {_name, :enum, opts} -> if label?(opts, before), do: {:ok, before}, else: :unreadable
      _text -> {:ok, before}
    end
  end

  defp label?(opts, label) do
    opts
    |> Keyword.get(:values, [])
    |> Enum.any?(&(Codec.encode_enum_value(&1) == label))
  end

  defp label_before(%{op: :rename_enum_value} = op, label) do
    if label == Codec.encode_enum_value(op.to),
      do: Codec.encode_enum_value(op.from),
      else: label
  end

  defp label_before(_op, label), do: label

  # Whether the given member of the given type at the op can be read from the rows at rest: it is
  # still there, and a relationship, or the one whose reference the field is, still holds rows of
  # the type it held, as many.
  defp stands?(context, entity_type, kind, name) do
    forward(context, entity_type, kind, name) != :error and
      case relationship_of(context.model, entity_type, kind, name) do
        nil -> true
        {relationship, type, _opts} -> keeps_target?(context, entity_type, relationship, type)
      end
  end

  defp keeps_target?(context, entity_type, name, type) do
    case forward(context, entity_type, :relationship, name) do
      {:ok, {current_type, current}} ->
        {_name, current_target, _opts} =
          member(context.current, current_type, :relationship, current)

        is_list(type) == is_list(current_target) and
          forward_type(context, related_type(type)) == {:ok, related_type(current_target)}

      :error ->
        false
    end
  end

  defp relationship_of(model, entity_type, :relationship, name),
    do: member(model, entity_type, :relationship, name)

  defp relationship_of(model, entity_type, :field, name) do
    if member(model, entity_type, :attribute, name) == nil do
      model.entities
      |> Map.fetch!(entity_type)
      |> Map.fetch!(:relationships)
      |> Enum.find(fn {relationship, _type, _opts} -> reference_key(relationship) == name end)
    end
  end

  defp related_type([type]), do: type

  defp related_type(type), do: type

  # Whether a current write of the type can still carry what the given field of the write's own row
  # set: the field, or the links of a relationship widened since.
  defp carriable?(context, name) do
    case forward_member(context, context.entity, :field, name) do
      {type, member} ->
        field?(context.current, type, member) or reference?(context.current, type, member)

      :error ->
        false
    end
  end

  defp reference?(model, entity_type, name) do
    case Map.fetch(model.entities, entity_type) do
      {:ok, entry} ->
        Enum.any?(entry.relationships, fn {relationship, _type, _opts} ->
          reference_key(relationship) == name
        end)

      :error ->
        false
    end
  end

  # The accumulator after the function took every element, or what it returned instead of one.
  defp reduce_ok(elements, acc, fun) do
    Enum.reduce_while(elements, {:ok, acc}, fn element, {:ok, acc} ->
      case fun.(element, acc) do
        {:ok, acc} -> {:cont, {:ok, acc}}
        failed -> {:halt, failed}
      end
    end)
  end

  # The type and name the given field or relationship of the given type in the context's model has in
  # the running model, or :error when it is gone.
  defp forward(context, entity_type, kind, name) do
    with {type, member} <- forward_member(context, entity_type, kind, name),
         true <- stands_in?(context.current, type, kind, member) do
      {:ok, {type, member}}
    else
      _gone -> :error
    end
  end

  # The type and name the steps after the op leave the given member, or :error when one deletes it.
  defp forward_member(context, entity_type, kind, name) do
    Enum.reduce_while(context.later, {entity_type, name}, fn step, {type, member} ->
      case forward_op(elem(step, 0), type, kind, member) do
        :gone -> {:halt, :error}
        moved -> {:cont, moved}
      end
    end)
  end

  defp forward_type(context, entity_type) do
    found =
      Enum.reduce_while(context.later, entity_type, fn
        {%{op: :rename_entity, from: type, to: to}, _pre, _post, _chunk}, type -> {:cont, to}
        {%{op: :delete_entity, entity: type}, _pre, _post, _chunk}, type -> {:halt, :error}
        _step, type -> {:cont, type}
      end)

    if found != :error and Map.has_key?(context.current.entities, found),
      do: {:ok, found},
      else: :error
  end

  defp forward_op(%{op: :rename_entity, from: type, to: to}, type, _kind, member),
    do: {to, member}

  defp forward_op(%{op: :delete_entity, entity: type}, type, _kind, _member), do: :gone

  defp forward_op(
         %{op: :rename_attribute, entity: type, from: member, to: to},
         type,
         :field,
         member
       ),
       do: {type, to}

  defp forward_op(%{op: :delete_attribute, entity: type, name: member}, type, :field, member),
    do: :gone

  defp forward_op(%{op: :rename_relationship, entity: type} = op, type, kind, member) do
    if member == relationship_key(op.from, kind),
      do: {type, relationship_key(op.to, kind)},
      else: {type, member}
  end

  defp forward_op(%{op: :delete_relationship, entity: type, name: name}, type, kind, member) do
    if member == relationship_key(name, kind), do: :gone, else: {type, member}
  end

  defp forward_op(_op, type, _kind, member), do: {type, member}

  # What the given relationship is called as itself, and as the field holding its reference.
  defp relationship_key(name, :relationship), do: name

  defp relationship_key(name, :field), do: reference_key(name)

  defp stands_in?(model, entity_type, :field, name), do: field?(model, entity_type, name)

  defp stands_in?(model, entity_type, :relationship, name),
    do: member(model, entity_type, :relationship, name) != nil

  # A system field, an attribute or a to-one's reference field of the type in the given model.
  defp field?(model, entity_type, name) do
    case Map.fetch(model.entities, entity_type) do
      {:ok, entry} ->
        name in @system_fields or List.keymember?(entry.attributes, name, 0) or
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

  # The attribute or relationship of the given type, or nil when it has none of the name. A type can
  # have one of each while a file converts the one into the other.
  defp member(model, entity_type, kind, name) do
    list_key = if kind == :attribute, do: :attributes, else: :relationships

    case Map.fetch(model.entities, entity_type) do
      {:ok, %{^list_key => members}} -> List.keyfind(members, name, 0)
      :error -> nil
    end
  end

  defp target(model, entity_type, name) do
    {_name, type, _opts} = member(model, entity_type, :relationship, name)

    related_type(type)
  end

  defp to_many?(model, entity_type, name) do
    match?({_name, [_type], _opts}, member(model, entity_type, :relationship, name))
  end

  # The name comes from the migration history, so it's bounded by the files.
  # sobelow_skip ["DOS.BinToAtom"]
  defp reference_key(name) do
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    :"#{name}_id"
  end
end
