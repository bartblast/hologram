defmodule Hologram.WriteBatch.Translation.Fill do
  @moduledoc false

  # What a write built against an older model is given for a member added since, or made required
  # since, the way the rows at rest were given it: the member's backfill, or the default declared
  # for it, as `Hologram.Migration.Value.fills/2` reads them for a single row. A computed backfill
  # runs on the row as the whole batch leaves it, spelled by the names the model there gives its
  # members. So does what it reads of any other row the batch writes: one it makes is what its writes
  # say of it, one it deletes is gone, and one it changes is the row at rest under the values its
  # writes set, where those win their merge. Every other row is read as it is at rest, and so are the
  # system fields of a row the batch changes.
  #
  # The sender chooses what a write links to, so a row at rest other than the write's own is read only
  # when the acting user may read it as it stands there, and counts as missing otherwise: left out of
  # a set, as a row that is nowhere is, and not to be read through a reference.
  #
  # A value a write sends back unchanged has left its values by then (see
  # `Hologram.WriteBatch.Translation.Unchanged`) and fills nothing, but a fill another field of the row
  # calls for reads it where the row at rest doesn't have the field any more.
  #
  # A field server-only in the running model is one no client is told of, so a fill reads it of
  # the write's own row alone, and of any other row only as the sender itself set it, its merge
  # won or not: what such a row holds of it at rest, or a fill gave the batch's write of it, can't
  # be read. Neither can a value of another row of the batch that a fill made from such a field.
  # Both are the hidden fields of a write. A value kept with the unchanged ones is hidden apart from its
  # field, which no write of the batch sets, so it's still read at rest.
  #
  # A field deleted since has no revision at rest, so the oplog says when it was last edited (see
  # `Hologram.WriteBatch.Translation.Past`), and a value of it older than that loses its merge, one of the
  # write being filled included. The value wins where the log can't tell, and in a row the acting user may
  # not read or a field that was server-only when it was deleted, as whether it loses tells when the field
  # last changed. So does a value of another row that a create or a nil is filled from, unless what it lost
  # to is known, as the write could be refused without it. That's never known after a value of the batch that
  # can't be read, even where the log can tell what the field held. A value of another row no cast took is
  # none of these when a fill may read the log for it and a newer edit had replaced it, as it never counted.
  #
  # The log also says what a deleted field held when it was deleted. An update's fill settles the field it
  # fills when that still holds what the migration gave it (see
  # `Hologram.WriteBatch.Translation.Past.as_filled?/3`) and each value the batch has for the fill was weighed
  # against the newer edits: what the batch has no value of is read from the log then, and the value made wins
  # over the revision the row holds. It's read of another row the acting user may read, unless the field was
  # server-only then. One of the write's own row that was makes the filled one hidden.
  #
  # A fill that doesn't settle, a create's included, reads the log only for the fields of other rows deleted
  # since, under the same rules, and the value made is merged as any other. So a new row gets what the
  # migration gave the rows at rest, whatever became of the other row's values since. But a write is filled
  # again without what the log says of those fields when, with no field of it settled either, the batch is
  # refused for it as it's rewritten, a nil in it that had to be filled stays one, or a value in it breaks a
  # rule its field checks on the value alone. The whole batch is when it's refused all the same, or as it's
  # applied, or when too many of its writes wait on each other. A create or a nil reads a value of the batch
  # that lost then, or one sent back unchanged, or can't read its source. A nil is also filled from what a
  # value of its own row lost to.
  #
  # What a batch settled a field with goes with the value: the edits of deleted fields it was made from, which
  # a later old batch filling the same field of the row counts beside what the log says of them.
  #
  # What is read at rest is read under the names it has now, and cast back to the types the model at
  # the op gives it, an enum value to the label it had there. A to-one a write of the batch sets is
  # followed by the reference it sets, into the type the to-one points at in that model, whatever
  # became of the relationship since.

  alias Hologram.Auth
  alias Hologram.DB
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.EntityOperations
  alias Hologram.DB.Merge
  alias Hologram.Entity
  alias Hologram.Entity.Validator
  alias Hologram.Job
  alias Hologram.Migration.History
  alias Hologram.Migration.Value
  alias Hologram.Migration.Value.Evaluator
  alias Hologram.Migration.Value.Loader
  alias Hologram.Migration.Value.Resolver
  alias Hologram.Reflection
  alias Hologram.WriteBatch
  alias Hologram.WriteBatch.Translation.BatchRows
  alias Hologram.WriteBatch.Translation.Cast
  alias Hologram.WriteBatch.Translation.Past

  @edge_ops ["add_relationship", "delete_relationship"]

  # The ops that change what an enum attribute's values are called.
  @label_ops [:add_enum_value, :delete_enum_value, :rename_enum_value]

  @framework_owned Enum.map(Job.framework_field_names(), &Atom.to_string/1)

  # What a row read to settle a field holds the late edits of its own fields under, which no field is
  # called.
  @late_edits :"$late_edits"

  @system_fields Enum.map(Entity.system_attributes(), &elem(&1, 0))

  @type t :: %{
          backfill: {:constant, any} | {:computed, Resolver.resolved()},
          chunk_default: boolean,
          entity: module,
          field: String.t(),
          kind: :attribute | :relationship,
          member: atom,
          nulls_only: boolean,
          required: boolean,
          type: atom
        }

  # What a create backfill makes: a row of the target for each row whose reference it fills, given the
  # columns, each a fill of one of the target's members that reads the row the reference is on. An
  # optional reference makes none where no given column has a value. The labels of a column are what
  # the enum values read for it are called there, nil for one it doesn't have. One with no label stays as read.
  @type created :: %{
          columns: list(%{fill: t, given: boolean, labels: %{String.t() => String.t() | nil}}),
          optional: boolean,
          reference: t,
          target: module
        }

  # Where the walk stands when a write is filled: the acting user, the rows the batch writes as they're
  # spelled right before the op, the write's type, its key and the model right before the op, the steps
  # after it and the running model. The hidden fields are, by the key of the write holding them, those no
  # other row's fill may read, as the batch right before the op spells them. The unreadable fields are those
  # of the write whose values can't be known: one a fill couldn't give it, and one holding a value no cast
  # took, which is also there as uncast when that's all that is wrong with it. The superseded fields are
  # those no fill gave the write's row, as a newer edit had replaced what they'd be made from. The held back
  # fields are, by the key of the write holding them, those that won't land for that reason, though the other
  # fills may read them, as the batch right before the op spells them, and the landing batch is the batch's rows
  # without them. The log is nil when no step deletes a field an update of the batch sets, or one of another
  # row that a fill reads with logs_elsewhere? set, or when its point can't be read in the oplog, and in the
  # last way a write is rewritten. The logs_elsewhere? flag says whether a fill of the write that doesn't
  # settle reads the log for the fields of other rows, and the step is how many steps lead to the model. The
  # logged fields are, by the key of the write holding them, those a fill made from what the log says, as the
  # batch right before the op spells them, and the kept_out ones, given the same way, are those the fills of
  # the write may not read: those of the batch's other writes when it goes without copies, the settled ones
  # included, and all the logged ones when a value is checked for being made from the log. The logged_or_settled
  # fields are, given the same way, the logged ones with the settled ones, and the logged_types are these again,
  # each with the label of its type. The mark? flag says whether one made is checked so. The write settles when
  # it's an update of the batch's own whose own field is filled. The fields given as as_filled are those an
  # earlier translation of the batch settled in its row, under their current names. The settled fields are,
  # by the key of the write a fill gave them, those winning over the revision the row holds, and the
  # unsettled ones those any other fill gave a value.
  @type context :: %{
          actor_id: Entity.id() | nil,
          as_filled: list(String.t()),
          batch: BatchRows.t(),
          current: %{atom => any},
          entity: module,
          held_back: %{BatchRows.key() => MapSet.t(field)},
          hidden: %{BatchRows.key() => MapSet.t(field)},
          index: BatchRows.key() | nil,
          kept_out: %{BatchRows.key() => MapSet.t(field)},
          landing_batch: BatchRows.t(),
          later: list(History.step()),
          log: Past.log() | nil,
          logged: %{BatchRows.key() => MapSet.t(field)},
          logged_or_settled: %{BatchRows.key() => MapSet.t(field)},
          logged_types: MapSet.t({String.t(), field}),
          logs_elsewhere?: boolean,
          mark?: boolean,
          model: %{atom => any},
          settled: %{BatchRows.key() => %{String.t() => settled}},
          settles?: boolean,
          step: non_neg_integer,
          superseded: MapSet.t(field),
          unreadable: MapSet.t(field),
          unsettled: %{BatchRows.key() => MapSet.t(field)}
        }

  # The revision the row holds of a settled field, `:gone` when the running model doesn't have the field, and
  # what the batch's record says of it: the version of the file filling it and, as the sources, the edits of
  # deleted fields the batch made it from.
  @type settled :: {pos_integer | :gone, %{String.t() => any}}

  # A field as the wire spells it, the links of a to-many, or what a write holds of a field apart from its
  # value: one it sent back unchanged, or one no cast took.
  @type field ::
          String.t() | {:links, String.t()} | {:uncast, String.t()} | {:unchanged, String.t()}

  # A row a fill reads: what the batch does to it, and the row at rest under that, with the revisions
  # it holds when the batch writes it. The row at rest is `:unread` as long as only the batch is read,
  # and of a row the batch makes. Its past is read when the batch changes its fields and there is a log.
  @typep source :: %{
           id: String.t(),
           life: BatchRows.life(),
           past: Past.t() | nil,
           revisions: %{atom => pos_integer},
           stored: Evaluator.row() | :missing | :unread
         }

  @doc """
  Returns what the op of the given step fills, or nil when it fills nothing: its backfill, or for a
  required attribute it adds, or one it makes required keeping its type, the default declared for
  it. The member is the one the op names, the field the one a write sets, a to-one's reference field
  for a relationship, and the type the one its value has after the op.

  A declared default is the one the op's chunk of its migration file leaves, as the rows at rest
  took it, and so is whether the attribute is required and unique. An attribute added and retyped in
  one chunk takes it in the type the chunk leaves, as its column never had another, so a declared
  default read off the chunk, which `chunk_default` says, is cast by none of the chunk's later ops.
  So is one made required in a chunk that retypes it between types sharing a column, as a uuid and
  an id do.
  """
  @spec of(History.step(), %{atom => any} | nil) :: t | nil
  def of({op, pre_model, post_model, chunk_model}, chunk_start \\ nil) do
    case Value.fills([op], pre_model) do
      [fill] -> from_backfill(fill, post_model)
      [] -> declared_default(op, pre_model, post_model, {chunk_start, chunk_model})
    end
  end

  @doc """
  Returns whether the declared default the given op fills a nil with is one the migrator
  attaches to no column: the chunk of the file it's in, starting from the given model and leaving
  the given one, changes the attribute's column type. An attribute the chunk adds, or a backfill,
  fills whatever the type.
  """
  @spec retyped_default?(%{atom => any}, %{atom => any}, %{atom => any}) :: boolean
  def retyped_default?(chunk_start, chunk_model, %{op: :update_attribute} = op) do
    with :error <- Value.fetch_backfill(op),
         {_name, start_type, _start_opts} <-
           member(chunk_start, op.entity_type, :attribute, op.name),
         {_name, end_type, _end_opts} <- member(chunk_model, op.entity_type, :attribute, op.name) do
      column_type(start_type) != column_type(end_type)
    else
      _filled_or_added -> false
    end
  end

  def retyped_default?(_chunk_start, _chunk_model, _op), do: false

  @doc """
  Returns what the create backfill of the op of the given step makes, or nil when the op has none. The
  reference is the fill of the to-one the op is on, whose value is the id of the row made, so its own
  backfill holds none.
  """
  @spec created(History.step()) :: created | nil
  def created({op, pre_model, post_model, _chunk_model}) do
    case Value.fill(op, pre_model) do
      %{create: %{columns: columns, skip_nil: skip_nil, target: target}} = fill ->
        %{
          columns: Enum.map(columns, &created_column(&1, target)),
          optional: skip_nil,
          reference: from_backfill(%{fill | backfill: {:constant, nil}}, post_model),
          target: target
        }

      _no_create ->
        nil
    end
  end

  defp created_column(%{given: given, kind: kind, member: member, value: value}, target) do
    {name, _type, opts} = member
    {field, type} = written_field(kind, member)

    %{
      fill: %{
        backfill: {:computed, value.term},
        chunk_default: false,
        entity: target,
        field: field,
        kind: kind,
        member: name,
        nulls_only: false,
        required: opts[:optional] != true,
        type: type
      },
      given: given,
      labels: %{}
    }
  end

  # The field a write sets the member by, and the type of its value.
  defp written_field(:attribute, {name, type, _opts}), do: {Atom.to_string(name), type}

  defp written_field(:relationship, {name, _type, _opts}), do: {"#{name}_id", :id}

  @doc """
  Returns the entity type and name the member of the given fill has in the running model, or `:error`
  when it is gone.
  """
  @spec forward(t, context) :: {:ok, {module, atom}} | :error
  def forward(fill, context) do
    kind = if fill.kind == :relationship, do: :relationship, else: :field

    forward(context, fill.entity, kind, fill.member)
  end

  @doc """
  Returns the type the given one of the context's model is in the running model, or `:error` when it is
  gone.
  """
  @spec current_type(module, context) :: {:ok, module} | :error
  def current_type(entity_type, context), do: forward_type(context, entity_type)

  @doc """
  Returns the entity type and field the reference of the given to-one of the context's model has in the
  running model, or `:error` when it is gone, or is no to-one of the same type any more.
  """
  @spec current_reference(module, atom, context) :: {:ok, {module, atom}} | :error
  def current_reference(entity_type, name, context) do
    if stands?(context, entity_type, :relationship, name),
      do: forward(context, entity_type, :reference, reference_key(name)),
      else: :error
  end

  @doc """
  Returns whether the member of the given fill is required in the running model and has a declared
  default, so a create without it is given that.
  """
  @spec defaulted?(t, context) :: boolean
  def defaulted?(fill, context) do
    with true <- required?(fill, context),
         {:ok, {entity_type, name}} <- forward(fill, context) do
      {_name, _type, opts} = member(context.current, entity_type, fill.kind, name)

      opts[:default] != nil
    else
      _optional_or_gone -> false
    end
  end

  @doc """
  Returns whether the member of the given fill is required in the running model.
  """
  @spec required?(t, context) :: boolean
  def required?(fill, context) do
    with {:ok, {entity_type, name}} <- forward(fill, context),
         {_name, type, opts} <- member(context.current, entity_type, fill.kind, name) do
      not is_list(type) and opts[:optional] != true
    else
      _gone -> false
    end
  end

  @doc """
  Returns the fields the given fill of the write with the context's key, of the row with the given id,
  reads of the rows the batch leads it to, each with the label of the row's type and its id, as the
  model at the op names them.
  """
  @spec related_reads(t, any, context) :: list({String.t(), any, String.t()})
  def related_reads(%{backfill: {:computed, term}}, id, context) do
    label = Codec.encode_enum_value(context.entity)
    own = {id, BatchRows.of_write(context.batch, label, id, context.index)}

    for [_hop, _next | _rest] = path <- read_paths(term),
        read <- follow(path, [own], context.entity, context),
        do: read
  end

  def related_reads(_fill, _id, _context), do: []

  defp follow([name], rows, entity_type, _context) when is_atom(name) do
    for {id, _life} <- rows,
        do: {Codec.encode_enum_value(entity_type), id, Atom.to_string(name)}
  end

  # A set with nothing read of its rows.
  defp follow([_set], _rows, _entity_type, _context), do: []

  defp follow([{type, ref} | rest], rows, _entity_type, context) do
    ids = Enum.map(rows, &elem(&1, 0))

    pointing =
      for {id, life} <- BatchRows.of_type(context.batch, Codec.encode_enum_value(type)),
          {:ok, reference} <- [BatchRows.fetch_set(life, "#{ref}_id")],
          reference in ids,
          do: {id, life}

    follow(rest, pointing, type, context)
  end

  defp follow([hop | rest], rows, entity_type, context) do
    target = target(context.model, entity_type, hop)
    label = Codec.encode_enum_value(target)
    to_many? = to_many?(context.model, entity_type, hop)

    related =
      Enum.flat_map(rows, fn {_id, life} ->
        if to_many?,
          do: put_edges([], life.changes, Atom.to_string(hop)),
          else: set_reference(life, hop)
      end)

    follow(
      rest,
      Enum.map(related, &{&1, BatchRows.last(context.batch, label, &1)}),
      target,
      context
    )
  end

  defp set_reference(life, relationship) do
    case BatchRows.fetch_set(life, "#{relationship}_id") do
      {:ok, id} when id != nil -> [id]
      _none -> []
    end
  end

  @doc """
  Returns whether what the op of the first of the given steps fills is made from a field of another row
  that a later one of them deletes.
  """
  @spec reads_deleted_elsewhere?(list(History.step())) :: boolean
  def reads_deleted_elsewhere?(
        [{op, pre_model, _post_model, _chunk_model} = step | _later] = steps
      ) do
    terms =
      case of(step) || created(step) do
        nil -> []
        %{columns: columns} -> for %{fill: %{backfill: {:computed, term}}} <- columns, do: term
        %{backfill: {:computed, term}} -> [term]
        _constant -> []
      end

    terms
    |> Enum.flat_map(&read_paths/1)
    |> Enum.flat_map(&fields_elsewhere(&1, op.entity_type, pre_model))
    |> Enum.any?(fn {entity_type, field} -> Past.deleted?(steps, entity_type, field) end)
  end

  # The fields of other rows the path reads, each with its type, a reference it goes through included, and the
  # one the rows of a set point by.
  defp fields_elsewhere([{type, ref} | rest], _entity_type, model),
    do: [{type, "#{ref}_id"} | fields_at(rest, type, model)]

  defp fields_elsewhere([_name], _entity_type, _model), do: []

  defp fields_elsewhere([hop | rest], entity_type, model),
    do: fields_at(rest, target(model, entity_type, hop), model)

  defp fields_at([], _entity_type, _model), do: []

  defp fields_at([name], entity_type, _model), do: [{entity_type, Atom.to_string(name)}]

  defp fields_at([hop | rest], entity_type, model),
    do: [{entity_type, "#{hop}_id"} | fields_at(rest, target(model, entity_type, hop), model)]

  @doc """
  Returns whether one of the given wire values, by field, doesn't decode, or breaks a rule its field of the
  given entity type of the given running model checks on the value alone. A field the type doesn't have is
  passed over.
  """
  @spec breaks_rules?(%{atom => any}, module, %{String.t() => any}) :: boolean
  def breaks_rules?(model, entity_type, values) do
    own = own_fields(model, entity_type)

    Enum.any?(values, fn {field, value} ->
      case decode_carried(own, field, value) do
        {:ok, name, decoded} -> Entity.validate(entity_type, %{name => decoded}) != :ok
        :unknown -> false
        :error -> true
      end
    end)
  end

  @doc """
  Returns whether the running model lets only one row have what the given fill's member holds, alone or
  with other fields.
  """
  @spec unique?(t, context) :: boolean
  def unique?(fill, context) do
    with {:ok, {entity_type, name}} <- forward(fill, context),
         {_name, _type, opts} <- member(context.current, entity_type, fill.kind, name) do
      opts[:unique] == true or
        Enum.any?(context.current.entity_types[entity_type].uniques, fn {fields, _opts} ->
          name in fields
        end)
    else
      _gone -> false
    end
  end

  @doc """
  Returns whether no write may set the given field of the given entity type of the given model: it
  is a server-only attribute, or a job's attribute or reference field that is the framework's own. A
  name of no such field is not one.
  """
  @spec withheld?(%{atom => any}, module, String.t()) :: boolean
  def withheld?(model, entity_type, field) do
    entry = Map.fetch!(model.entity_types, entity_type)
    framework? = field in @framework_owned and Reflection.job?(entity_type)

    Enum.any?(entry.attributes, fn {name, _type, opts} ->
      Atom.to_string(name) == field and (opts[:server_only] == true or framework?)
    end) or
      (framework? and
         Enum.any?(entry.relationships, fn {name, type, _opts} ->
           not is_list(type) and "#{name}_id" == field
         end))
  end

  @doc """
  Returns the fields of the write's own row the given fill reads, as the model at the op names them.
  """
  @spec read_fields(t, context) :: list(String.t())
  def read_fields(%{backfill: {:computed, term}}, context) do
    term
    |> own_reads(context.model, context.entity)
    |> Enum.map(&elem(&1, 0))
  end

  def read_fields(_fill, _context), do: []

  @doc """
  Returns whether the value the given fill gives the write without the oplog is made from one that a newer edit
  had replaced, by the log of the context. It is too when the fill gives none with the log, as it reads such a
  value of another row. With it come the fields of the write's row whose values such an edit had replaced, each
  with the key of the write setting it.
  """
  @spec outdated(t, map, context) :: {boolean, list({String.t(), BatchRows.key()})}
  def outdated(fill, entry, context) do
    {result, replaced, _settled} =
      value(fill, entry, %{context | logs_elsewhere?: false, mark?: false, settles?: false})

    new_data = part(entry, "new_data")

    own = Map.get(context.held_back, context.index, MapSet.new())

    # The value of another write of the row isn't read where this one sets the field too, to one that lands.
    reads_replaced? =
      Enum.any?(replaced, fn {field, index} ->
        index == context.index or not is_map_key(new_data, field) or field in own
      end)

    outdated? =
      (result == :skip and filled_without_log?(fill, entry, context)) or
        (reads_replaced? and not value_stands?(fill, entry, context))

    {outdated?, replaced}
  end

  # Whether a fill of nils gives the same value with the log, for the batch without the values held back, as it
  # gives without it, like when a later write of the row that no newer edit had replaced sets what it reads. A nil
  # doesn't stand where the field needs a value.
  defp value_stands?(%{nulls_only: false}, _entry, _context), do: false

  defp value_stands?(fill, entry, context) do
    landing = %{
      context
      | batch: context.landing_batch,
        logs_elsewhere?: false,
        mark?: false,
        settles?: false
    }

    in_one_snapshot(fn ->
      standing = plain_value(fill, entry, landing)

      standing != nil and (standing != {:ok, nil} or optional?(fill, context)) and
        plain_value(fill, entry, without_log(context)) == standing
    end)
  end

  # Two values are compared as read from one snapshot, as a commit between the reads would make them differ too.
  defp in_one_snapshot(fun) do
    {:ok, result} = Connection.snapshot(fun)

    result
  end

  @doc """
  Returns whether the value the given fill gives the write is made from a field held back: the fill reads one
  of the write itself, or gives another value, or none, for the batch without those of its writes. A stored value
  one of them loses to is read either way, so it makes no difference. Neither does one of the write itself where a
  fill of nils gives the same value without it, unless that's nil.
  """
  @spec reads_held_back?(t, map, context) :: boolean
  def reads_held_back?(_fill, _entry, %{held_back: held_back}) when held_back == %{}, do: false

  def reads_held_back?(fill, entry, context) do
    own = Map.get(context.held_back, context.index, MapSet.new())
    context = %{context | mark?: false, settles?: false}

    in_one_snapshot(fn ->
      given = plain_value(fill, entry, context)

      reads_own? =
        (not fill.nulls_only or given == {:ok, nil}) and
          fill
          |> read_fields(context)
          |> Enum.any?(&(&1 in own))

      given != nil and
        (reads_own? or
           plain_value(fill, entry, %{context | batch: context.landing_batch}) != given)
    end)
  end

  defp plain_value(fill, entry, context) do
    case value(fill, entry, context) do
      {{:ok, value, _read, _hidden?, _logged?}, _replaced, _settled} -> {:ok, value}
      _none -> nil
    end
  end

  @doc """
  Returns whether the given fill reads a superseded field of the context.
  """
  @spec reads_superseded?(t, context) :: boolean
  def reads_superseded?(fill, context) do
    fill
    |> read_fields(context)
    |> Enum.any?(&(&1 in context.superseded))
  end

  @doc """
  Returns whether the given update carries a field the given fill reads that no current write
  can carry, or would but for a fill that couldn't give it: the input of a split or a merge, which
  the rows at rest were filled from before it went, or a field no write may set any more (see
  `withheld?/3`). A reference of a relationship only widened since
  still lands, as a link, so it is not one.
  """
  @spec reads_gone_field?(t, map, context) :: boolean
  def reads_gone_field?(%{backfill: {:computed, term}}, %{"new_data" => %{} = new_data}, context) do
    term
    |> own_reads(context.model, context.entity)
    |> Enum.any?(fn {field, name} ->
      (Map.has_key?(new_data, field) or field in context.unreadable) and
        not carriable?(context, name)
    end)
  end

  def reads_gone_field?(_fill, _entry, _context), do: false

  @doc """
  Returns the value the given fill gives the given create or update, as the wire carries it, with
  the fields of the write the fill read, spelled by the names the model at the op gives them,
  whether the field is hidden from the fills of other rows: it is server-only in the running model, or
  the fill made it from a field that is, or from a hidden one, and not as the sender set it, and whether
  the value is from the oplog: the fill gives another one, or none, without the oplog and the fields of the
  batch made from it, with nothing settled. A value that settles the field isn't from it by that alone.

  Returns `:skip` when the write's values, or the values or ids it reads of the batch, don't decode, for
  the parse to refuse, when an update's row is neither at rest nor made by the batch, and when the fill
  can't read its source: a row gone since, a field gone since unless the oplog can tell what another row
  held of it when it was deleted, a row the acting user may not read, a field of another row that is
  server-only in the running model, at rest or as a fill gave it, or a hidden one, a field of a write of
  the batch whose value can't be known, or a value at rest no cast takes back to the type the field had,
  as an enum value that had no label at the op. A fill that raises is skipped too. Returns `:unfillable`
  instead for a create of a member required right after the op and in the running model, and
  `:superseded` for an update when each value it carries that calls for the fill is one a newer edit had
  replaced. A fill of nils alone reads what such a field held when it was deleted instead, and returns
  `:unsourced` when that isn't known, or is nil and the running model has no optional field for it.

  A fill of nils alone also refills the field of an update that doesn't set it, when that settles it. It
  returns `:not_filled` when it doesn't, or when a required field would get nil.

  The answer comes with the fields of the row the fill would have read whose values a newer edit had
  replaced, each with the key of the write setting it, and with what settles the filled field when the value
  does (see `t:settled/0`), nil otherwise.
  """
  @spec value(t, map, context) ::
          {{:ok, any, list(String.t()), boolean, boolean}
           | :not_filled
           | :skip
           | :superseded
           | :unfillable
           | :unsourced, list({String.t(), BatchRows.key()}), settled | nil}
  def value(%{backfill: {:constant, value}} = fill, _entry, context) do
    hidden? = server_only_fill?(fill, context)

    {{:ok, Codec.encode_wire(value, fill.type), [], hidden?, false}, [], nil}
  end

  def value(%{backfill: {:computed, term}} = fill, entry, context) do
    own = own_fields(context.model, context.entity)

    with :ok <- check_lands(context),
         {:ok, carried} <- carried_values(entry, own, context) do
      sources =
        term
        |> own_reads(context.model, context.entity)
        |> Enum.filter(fn {_field, name} -> is_map_key(carried, name) end)

      refill? = refill?(fill, entry, context)
      found = read_row(fill, entry, {refill?, sources}, context)
      superseded = for {field, index} <- found.replaced, index == context.index, do: field
      left = Enum.reject(sources, fn {field, _name} -> field in superseded end)
      value = made_value(found.read, fill, entry, Enum.map(left, &elem(&1, 0)), context)
      lost? = superseded != [] and not calls_for_fill?(left, context)

      result =
        if refill?,
          do: refilled(value, fill, found, context),
          else: filled(value, lost?, {fill, entry}, found.replaced, context)

      settled = if is_tuple(result), do: found.settled

      if result == :not_filled,
        do: {:not_filled, [], nil},
        else: {mark(result, {fill, entry}, context), found.replaced, settled}
    else
      :skip -> {if(refill?(fill, entry, context), do: :not_filled, else: :skip), [], nil}
    end
  end

  defp mark({:ok, value, read, hidden?}, write, context),
    do: {:ok, value, read, hidden?, logged?(value, write, context)}

  defp mark(failed, _write, _context), do: failed

  # Whether the fill gives something else than the given value without the log. Only one that reads a field the
  # log can tell, or one of the batch made from it or settled, has to be asked. A settled field with the value it
  # would have without the log is read then too, but merged like any other, as it can lose to a newer edit.
  defp logged?(_value, _write, %{mark?: false}), do: false

  defp logged?(value, {fill, entry}, context) do
    reads_logged?(fill, context) and
      not match?(
        {:ok, ^value, _read, _hidden?, _logged?},
        value_without_log(fill, entry, %{
          context
          | as_filled: [],
            kept_out:
              Map.merge(context.kept_out, context.logged, fn _key, kept_out, logged ->
                MapSet.union(kept_out, logged)
              end),
            logs_elsewhere?: false,
            settled: %{}
        })
      )
  end

  defp reads_logged?(_fill, %{log: nil, logged_or_settled: fields}) when fields == %{}, do: false

  defp reads_logged?(%{backfill: {:computed, term}}, context) do
    term
    |> read_paths()
    |> Enum.flat_map(&path_fields(&1, context.entity, context.model))
    |> Enum.uniq()
    |> Enum.any?(fn {entity_type, name} ->
      deleted_as(context, entity_type, name) != nil or
        holds_logged?(context, entity_type, Atom.to_string(name))
    end)
  end

  # Whether a write of the batch gives a row of the type the field with a value from the log, or settles it.
  defp holds_logged?(%{logged_or_settled: fields}, _entity_type, _field) when fields == %{},
    do: false

  defp holds_logged?(%{logged_types: logged_types}, entity_type, field) do
    label = Codec.encode_enum_value(entity_type)

    Enum.any?(
      [field, {:links, field}, {:unchanged, field}],
      &MapSet.member?(logged_types, {label, &1})
    )
  end

  defp refilled({:ok, value, _read, _hidden?} = made, fill, %{settled: settled}, context)
       when settled != nil,
       do: if(value == nil and required?(fill, context), do: :not_filled, else: made)

  defp refilled(_not_made, _fill, _found, _context), do: :not_filled

  defp filled(value, lost?, {fill, _entry} = write, replaced, context) do
    cond do
      fill.nulls_only and unsourced?(value, write, replaced, context) -> :unsourced
      lost? and not fill.nulls_only -> :superseded
      true -> value
    end
  end

  # Whether the fill of nils is of an update that sent none.
  defp refill?(fill, entry, context) do
    context.settles? and fill.nulls_only and not is_map_key(part(entry, "new_data"), fill.field)
  end

  # Whether a nil stays one because a value it was to be filled from was replaced by a newer edit. One the
  # running model takes is a value to save when it would stay without the log too.
  defp unsourced?({:ok, value, _read, _hidden?}, _write, _replaced, _context) when value != nil,
    do: false

  defp unsourced?(value, {fill, entry}, replaced, context) do
    cond do
      replaced == [] and not reads_superseded?(fill, context) -> false
      not optional?(fill, context) -> true
      true -> not is_tuple(value) and filled_without_log?(fill, entry, context)
    end
  end

  @doc """
  Returns whether the given fill gives the write a value when it doesn't read the oplog.
  """
  @spec filled_without_log?(t, map, context) :: boolean
  def filled_without_log?(fill, entry, context),
    do: is_tuple(value_without_log(fill, entry, context))

  defp value_without_log(fill, entry, context) do
    {result, _replaced, _settled} = value(fill, entry, without_log(context))

    result
  end

  defp without_log(context),
    do: %{context | log: nil, mark?: false, superseded: MapSet.new()}

  defp optional?(fill, context),
    do: forward(fill, context) != :error and not required?(fill, context)

  # Whether one of the given fields of the write is gone since, as the ones an update is filled for are.
  defp calls_for_fill?(fields, context),
    do: Enum.any?(fields, fn {_field, name} -> not carriable?(context, name) end)

  defp made_value(read, %{backfill: {:computed, term}} = fill, entry, fields, context) do
    with {:ok, row, made_from_hidden?} <- read,
         {:ok, value} <- evaluate(term, row, fill.type) do
      {:ok, value, fields, made_from_hidden? or server_only_fill?(fill, context)}
    else
      :unreadable ->
        if entry["op"] == "create" and fill.required and required?(fill, context),
          do: :unfillable,
          else: :skip

      :skip ->
        :skip
    end
  end

  # A write of a type gone since is refused or dropped further on in the walk. A row a create backfill
  # made is dropped alone, and so is the update a moved value became, and what was made from it by then
  # stays, as it did at rest.
  defp check_lands(%{index: key}) when is_tuple(key), do: :ok

  defp check_lands(context) do
    case forward_type(context, context.entity) do
      {:ok, _current_type} -> :ok
      :error -> :skip
    end
  end

  # A fill gives a relationship a reference, which is never server-only.
  defp server_only_fill?(%{kind: :relationship}, _context), do: false

  defp server_only_fill?(fill, context),
    do: server_only?(context, fill.entity, fill.member)

  # Read from the batch alone, and when anything at rest has to be read too, all over, from one
  # snapshot. With the row comes whether the fill made its value from a hidden field, or from a
  # server-only one not as the sender set it. Beside it comes what only the oplog tells: the fields of the
  # row the fill reads whose values a newer edit had replaced, each with the key of the write setting it, and
  # what settles the filled field when the value does. A refill is of no use without that.
  defp read_row(%{backfill: {:computed, term}} = fill, entry, {refill?, sources}, context) do
    label = Codec.encode_enum_value(context.entity)
    life = BatchRows.of_write(context.batch, label, entry["entity_id"], context.index)
    row = {entry["entity_id"], life}
    paths = read_paths(term)
    current_field = current_field(fill, context)

    # A row the batch deletes is filled with what it and the rows deleted with it were. A row a create
    # makes is nowhere at rest, so a row there under its id isn't the write's own.
    context =
      Map.merge(context, %{
        at_rest?: false,
        create?: entry["op"] == "create",
        hide_own?: false,
        keep_gone?: life.gone,
        keep_sent?: fill.nulls_only or entry["op"] == "create",
        late_edits: [],
        nulls_only?: fill.nulls_only,
        own: {context.entity, entry["entity_id"], life.base},
        settling?: false,
        stamp: entry["stamp"]
      })

    case if(refill?, do: :at_rest, else: read_marked(row, paths, context)) do
      :at_rest ->
        {:ok, found} =
          Connection.snapshot(fn ->
            read_at_rest(row, paths, fill, {refill?, sources, current_field}, %{
              context
              | at_rest?: true
            })
          end)

        found

      read ->
        %{read: read, replaced: [], settled: nil}
    end
  end

  defp read_at_rest(
         row,
         paths,
         %{backfill: {:computed, term}} = fill,
         {refill?, sources, current_field},
         context
       ) do
    {source, late_edits} = own_source(row, fill, context)
    replaced = replaced_values(source, own_reads(term, context.model, context.entity), context)

    fields = MapSet.new(replaced, &elem(&1, 0))

    context = %{
      context
      | late_edits: late_edits,
        superseded: MapSet.union(context.superseded, fields)
    }

    with true <- edits?(sources, replaced, context),
         true <- as_filled?(source, fill, current_field, context),
         {:ok, made_from, _hidden?} = read <-
           read_marked(row, paths, %{context | settling?: true}) do
      revision = Map.get(source.revisions, current_field, :gone)

      %{read: read, replaced: replaced, settled: {revision, landing(made_from, context)}}
    else
      _not_settled ->
        read = if refill?, do: :skip, else: read_marked(row, paths, context)

        %{read: read, replaced: replaced, settled: nil}
    end
  end

  # The write's own row, when there is something to ask the log about it, with the late edits recorded for the
  # field of the given fill, which is there only after the op.
  defp own_source(_row, _fill, %{log: nil}), do: {nil, []}

  defp own_source({id, _life} = row, fill, context) do
    case load_sources([row], context.entity, context) do
      {:ok, %{^id => %{past: past} = source}} when past != nil ->
        late_edits = Past.late_edits(%{past | step: context.step + 1}, fill.field)

        {%{source | past: %{past | late_edits: late_edits}}, late_edits}

      {:ok, %{^id => source}} ->
        {source, []}

      _not_loaded ->
        {nil, []}
    end
  end

  defp landing(made_from, context) do
    %{
      "filled_by" => Past.file_version(context.log, context.step),
      "sources" => batch_edits(made_from)
    }
  end

  # The edits of deleted fields the batch made the given row from, the rows it was read with included.
  defp batch_edits(row) do
    related =
      for {_name, value} <- row,
          %{@late_edits => _edits} = related <- List.wrap(value),
          do: related

    Enum.uniq(row[@late_edits] ++ Enum.flat_map(related, &batch_edits/1))
  end

  # Whether one of the given sources the write carries is an edit of a field deleted since that still stands.
  defp edits?(sources, replaced, context) do
    Enum.any?(sources, fn {field, name} ->
      judged?(context, context.entity, name) and {field, context.index} not in replaced
    end)
  end

  # Whether the field of the given fill of an update still holds what the migration gave it. Not once a
  # write of the batch gives it another value. The field can be there only after the op.
  defp as_filled?(
         %{past: past} = source,
         fill,
         current_field,
         %{settles?: true, stamp: stamp} = context
       )
       when past != nil and is_integer(stamp) do
    given? =
      Enum.any?(source.life.changes, fn {entry, _index, _unreadable} ->
        part(entry, "new_data")[fill.field] != nil or
          is_map_key(part(entry, "attribute_ops"), fill.field)
      end)

    not given? and
      ("#{current_field}" in context.as_filled or
         Past.as_filled?(%{past | step: context.step + 1}, fill.field, stamp))
  end

  defp as_filled?(_source, _fill, _current_field, _context), do: false

  # What the field of the given fill is called in the running model, nil when it's gone.
  defp current_field(fill, context) do
    case forward(fill, context) do
      {:ok, {_entity_type, name}} when fill.kind == :relationship -> reference_key(name)
      {:ok, {_entity_type, name}} -> name
      :error -> nil
    end
  end

  # The values the batch sets the given fields of the row to that a newer edit had replaced.
  defp replaced_values(nil, _reads, _context), do: []

  defp replaced_values(source, reads, context) do
    for {key, name} <- reads,
        judged?(context, context.entity, name),
        field = %{entity: context.entity, key: key, name: name},
        {entry, index, unreadable} <- source.life.changes,
        is_map_key(part(entry, "new_data"), key) and key not in unreadable,
        replaced?(entry, source, field, context),
        do: {key, index}
  end

  # Whether the oplog has an edit of the field at least as new as the given write of it.
  defp replaced?(entry, source, field, context) do
    judged?(context, field.entity, field.name) and
      wins?(entry, nil, source, field, context) == {:ok, false}
  end

  # Whether the oplog is asked if a value of the field wins: the field is deleted since, and wasn't
  # server-only then.
  defp judged?(context, entity_type, name),
    do: deleted_as(context, entity_type, name) == :readable

  # Whether the field was server-only or not when a later step deleted it, nil when none does or there is
  # no log.
  defp deleted_as(%{log: nil}, _entity_type, _name), do: nil

  defp deleted_as(context, entity_type, name) do
    kind =
      if relationship_of(context.model, entity_type, :field, name),
        do: :reference,
        else: :attribute

    deleted =
      Enum.reduce_while(context.later, {entity_type, name}, fn {op, pre_model, _post, _chunk},
                                                               {type, member} ->
        case forward_op(op, type, kind, member) do
          :gone -> {:halt, {:deleted, member(pre_model, type, :attribute, member)}}
          moved -> {:cont, moved}
        end
      end)

    case deleted do
      {:deleted, {_name, _type, opts}} ->
        if opts[:server_only] == true, do: :server_only, else: :readable

      {:deleted, nil} ->
        :readable

      _stands ->
        nil
    end
  end

  # What is read of the write's own row is made from a hidden field when it can't be read with its own
  # hidden fields kept back as any other row's are, which only a read naming one has to be asked.
  defp read_marked({_id, life} = row, paths, context) do
    with {:ok, read} <- read_own(row, paths, context) do
      hidden? =
        names_hidden?(paths, life, context) and
          not match?({:ok, _read}, read_own(row, paths, %{context | hide_own?: true}))

      {:ok, read, hidden?}
    end
  end

  defp names_hidden?(paths, life, context) do
    hidden =
      Enum.reduce(life.changes, MapSet.new(), fn {_entry, index, _unreadable}, acc ->
        MapSet.union(acc, Map.get(context.hidden, index, MapSet.new()))
      end)

    paths
    |> Enum.flat_map(&path_fields(&1, context.entity, context.model))
    |> Enum.any?(fn {entity_type, name} ->
      field = Atom.to_string(name)

      server_only?(context, entity_type, name) or
        deleted_as(context, entity_type, name) == :server_only or
        (entity_type == context.entity and
           Enum.any?([field, {:links, field}, {:unchanged, field}], &(&1 in hidden)))
    end)
  end

  # The fields the given path reads, each with its type, a reference it goes through by its field and a
  # to-many by itself.
  defp path_fields([], _entity_type, _model), do: []

  defp path_fields([{type, ref} | rest], _entity_type, model),
    do: [{type, reference_key(ref)} | path_fields(rest, type, model)]

  defp path_fields([name | rest], entity_type, model) do
    case member(model, entity_type, :relationship, name) do
      {_name, [type], _opts} ->
        [{entity_type, name} | path_fields(rest, type, model)]

      {_name, type, _opts} ->
        [
          {entity_type, name},
          {entity_type, reference_key(name)} | path_fields(rest, type, model)
        ]

      _field ->
        [{entity_type, name}]
    end
  end

  # Whether the field the given one of a type at the op is in the running model is server-only.
  defp server_only?(context, entity_type, name) do
    with {:ok, {current_type, current}} <- forward(context, entity_type, :field, name),
         {_name, _type, opts} <- member(context.current, current_type, :attribute, current) do
      opts[:server_only] == true
    else
      _gone_or_no_attribute -> false
    end
  end

  # Whether a fill has the hidden fields of the given row to read: those of the write's own row alone.
  defp reads_hidden?(source, entity_type, context),
    do: not context.hide_own? and own?({source.id, source.life}, entity_type, context)

  defp own?({id, life}, entity_type, context),
    do: context.own == {entity_type, id, life.base}

  defp hidden?(index, field, context), do: marked?(context.hidden, index, field)

  defp kept_out?(index, field, context), do: marked?(context.kept_out, index, field)

  defp marked?(marked, index, field) do
    marked
    |> Map.get(index, MapSet.new())
    |> MapSet.member?(field)
  end

  defp read_own({id, life}, paths, %{at_rest?: false} = context) do
    id
    |> source(life)
    |> read_source(context.entity, paths, context)
  end

  defp read_own({id, life}, paths, context) do
    with {:ok, sources} <- load_sources([{id, life}], context.entity, context) do
      sources
      |> Map.get(id, %{source(id, life) | stored: :missing})
      |> read_source(context.entity, paths, context)
    end
  end

  defp from_backfill(fill, post_model) do
    {_name, _type, opts} = member = member(post_model, fill.entity, fill.kind, fill.member)
    {field, type} = written_field(fill.kind, member)

    backfill =
      case fill.backfill do
        {:computed, %{term: term}} -> {:computed, term}
        constant -> constant
      end

    %{
      backfill: backfill,
      chunk_default: false,
      entity: fill.entity,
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
  defp declared_default(%{op: :add_attribute} = op, _pre_model, post_model, {_start, chunk_model}) do
    case member(chunk_model, op.entity_type, :attribute, op.name) do
      nil ->
        declared = member(post_model, op.entity_type, :attribute, op.name)

        default_fill(op, declared, nulls_only: false, chunk_default: false)

      chunk_declared ->
        default_fill(op, chunk_declared, nulls_only: false, chunk_default: true)
    end
  end

  # A chunk that changes the column's type takes no default, whatever types its ops go through,
  # see retyped_default?/3. One that keeps it, through other types on the way, fills the default
  # it leaves, cast to its type by the chunk's later ops like any value of the op's type unless it's
  # stated in the type the chunk starts and ends in, and an op on the way that retypes fills nothing
  # the chunk doesn't leave. Without the model the chunk starts from, the op's own type stands in
  # for that type.
  defp declared_default(
         %{op: :update_attribute} = op,
         pre_model,
         post_model,
         {start, chunk_model}
       ) do
    {_name, from_type, from_opts} = member(pre_model, op.entity_type, :attribute, op.name)
    declared = member(post_model, op.entity_type, :attribute, op.name)
    chunk_declared = member(chunk_model, op.entity_type, :attribute, op.name)

    with true <- from_opts[:optional] == true,
         {declared, chunk?} <-
           chunk_declared(chunk_declared, declared, {from_type, start_type(start, op, from_type)}) do
      default_fill(op, declared, nulls_only: true, chunk_default: chunk?)
    else
      _not_tightened_or_none -> nil
    end
  end

  defp declared_default(_op, _pre_model, _post_model, _chunk_models), do: nil

  defp start_type(nil, _op, from_type), do: from_type

  defp start_type(start, op, from_type) do
    case member(start, op.entity_type, :attribute, op.name) do
      {_name, type, _opts} -> type
      nil -> from_type
    end
  end

  # The declaration the op fills a nil by, and whether it's the one the chunk leaves, in its type.
  defp chunk_declared(
         {_name, to_type, _opts} = chunk_declared,
         {_to_name, to_type, _to_opts},
         _types
       ) do
    {chunk_declared, false}
  end

  defp chunk_declared(
         {_name, chunk_type, chunk_opts} = chunk_declared,
         declared,
         {from_type, start_type}
       ) do
    {name, to_type, to_opts} = declared

    cond do
      column_type(chunk_type) == column_type(to_type) ->
        {chunk_declared, true}

      # A chunk that ends in the type it started in casts nothing, so the default it leaves fills
      # the column as it is: one the op is in the type of, or one stated in that type, whatever
      # types the chunk's ops go through on the way.
      column_type(chunk_type) == column_type(from_type) ->
        {chunk_declared, true}

      column_type(chunk_type) == column_type(start_type) and stated_in_type?(chunk_declared) ->
        {chunk_declared, true}

      chunk_opts[:optional] != true and chunk_opts[:default] != nil ->
        {{name, to_type, Keyword.put(to_opts, :default, chunk_opts[:default])}, false}

      from_type == to_type ->
        {declared, false}

      true ->
        nil
    end
  end

  defp chunk_declared(nil, declared, _types), do: {declared, false}

  defp stated_in_type?({_name, type, opts}) do
    opts[:optional] != true and Validator.attribute_value_valid?(opts[:default], type, opts)
  end

  # An id and a uuid share their column's type, so the migrator fills a tightening between them with
  # the declared default.
  defp column_type(:id), do: :uuid
  defp column_type(type), do: type

  defp default_fill(op, {_name, type, opts}, nulls_only: nulls_only, chunk_default: chunk?) do
    if opts[:optional] != true and opts[:default] != nil and opts[:unique] != true do
      %{
        backfill: {:constant, opts[:default]},
        chunk_default: chunk?,
        entity: op.entity_type,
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

  # The write's own values the model at the op knows, decoded as it types them, without those that
  # can't be known.
  defp carried_values(entry, own, context) do
    entry
    |> part("new_data")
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

  @doc false
  # The paths of names the term reads from the row it fills: a set of rows pointing at it under
  # its type and relationship, an attribute ranked over a set after the set's path.
  @spec read_paths(Resolver.resolved()) :: list(list(atom | {module, atom}))
  def read_paths({:name, path, _type}), do: [path]

  def read_paths({:function, _module, _function, args, _type}), do: Enum.map(args, &[&1])

  def read_paths({:value, _value, _type}), do: []

  def read_paths({kind, terms}) when kind in [:concat, :coalesce],
    do: Enum.flat_map(terms, &read_paths/1)

  def read_paths({:at, {:split, text, _separator}, _position}), do: read_paths(text)

  def read_paths({:count, set}), do: [set_path(set)]

  def read_paths({:most_common, set, attribute, _type, _ranks}) do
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

  # What the given paths read of the row, as the model at the op names and types it.
  @spec read_source(source, module, list(list(atom | {module, atom})), map) ::
          {:ok, Evaluator.row()} | :at_rest | :skip | :unreadable
  defp read_source(source, entity_type, paths, context) do
    paths
    |> Enum.group_by(&hd/1, &tl/1)
    |> reduce_ok(%{@late_edits => [], id: source.id}, fn {head, rests}, acc ->
      subpaths = Enum.reject(rests, &(&1 == []))

      with {:ok, value} <- read_head(source, entity_type, head, subpaths, context) do
        edits = late_edits(source, entity_type, head, context)

        {:ok, Map.merge(acc, %{@late_edits => edits ++ acc[@late_edits], head => value})}
      end
    end)
  end

  # What the batch set a field to that a later step deletes, for a settled value made from it. The newest of
  # its writes won. No value is kept where the batch's own is more than that write sent: an amount moved it,
  # or a fill made it, from what the record doesn't say.
  defp late_edits(source, entity_type, head, %{settling?: true} = context) when is_atom(head) do
    name =
      if field?(context.model, entity_type, head), do: head, else: reference_key(head)

    key = Atom.to_string(name)
    field = %{entity: entity_type, key: key, name: name}

    writes =
      for {entry, index, _unreadable} <- source.life.changes,
          own_value = sent_value(entry, Map.get(context.settled, index, %{}), key),
          own_value == :unknown or not replaced?(entry, source, field, context),
          do: {entry["stamp"], own_value}

    with [_write | _others] <- writes,
         true <- deleted_as(context, entity_type, name) != nil,
         {stamp, newest} = Enum.max_by(writes, &elem(&1, 0)),
         value = if(List.keymember?(writes, :unknown, 1), do: :unknown, else: newest),
         edit = %{entity_type: entity_type, field: key, id: source.id, stamp: stamp, value: value},
         {:ok, late_edit} <- Past.late_edit(context.log, context.step, edit) do
      [late_edit]
    else
      _none -> []
    end
  end

  defp late_edits(_source, _entity_type, _set, _context), do: []

  # What the write sets the field to, `:unknown` when it moves it or a fill gave it, nil when it does neither.
  defp sent_value(entry, settled, key) do
    case part(entry, "new_data") do
      %{^key => value} when not is_map_key(settled, key) -> {:ok, value}
      %{^key => _filled} -> :unknown
      _not_set -> if is_map_key(part(entry, "attribute_ops"), key), do: :unknown
    end
  end

  defp read_head(source, entity_type, {_type, _ref} = set, subpaths, context),
    do: read_referencing(source, entity_type, set, subpaths, context)

  defp read_head(source, entity_type, name, subpaths, context) do
    cond do
      subpaths == [] and field?(context.model, entity_type, name) ->
        field_value(source, entity_type, name, context)

      to_many?(context.model, entity_type, name) ->
        read_links(source, entity_type, name, subpaths, context)

      true ->
        read_to_one(source, entity_type, name, subpaths, context)
    end
  end

  # A row referred to that is neither at rest nor in the batch can't be read, and neither can one the
  # acting user may not read.
  defp read_to_one(source, entity_type, name, subpaths, context) do
    target = target(context.model, entity_type, name)

    with {:ok, id} when id != nil <-
           field_value(source, entity_type, reference_key(name), context),
         {:ok, sources} <- sources([id], target, context),
         {:ok, related} <- Map.fetch(sources, id) do
      read_source(related, target, subpaths, context)
    else
      {:ok, nil} -> {:ok, nil}
      :error -> :unreadable
      failed -> failed
    end
  end

  # The rows a to-many holds: those at rest under the batch's edges. A target that is nowhere is left
  # out, as one the acting user may not read is, so a count doesn't tell whether it's there.
  defp read_links(source, entity_type, name, subpaths, context) do
    target = target(context.model, entity_type, name)

    with {:ok, linked} <- linked_ids(source, entity_type, name, context),
         {:ok, sources} <- sources(linked, target, context) do
      linked
      |> Enum.filter(&Map.has_key?(sources, &1))
      |> map_ok(&read_source(Map.fetch!(sources, &1), target, subpaths, context))
    end
  end

  defp linked_ids(source, entity_type, name, context) do
    field = Atom.to_string(name)
    links = {:links, field}
    changes = source.life.changes
    reads_hidden? = reads_hidden?(source, entity_type, context)

    unreadable? =
      Enum.any?(changes, fn {_entry, index, unreadable} ->
        links in unreadable or kept_out?(index, links, context) or
          (hidden?(index, links, context) and not reads_hidden?)
      end)

    if unreadable? do
      :unreadable
    else
      with {:ok, stored_ids} <- stored_ids(source, entity_type, {entity_type, name}, context) do
        {:ok, put_edges(stored_ids, changes, field)}
      end
    end
  end

  # The ids the batch's edges of the relationship leave, the last linked first.
  defp put_edges(stored_ids, changes, field) do
    for {%{"op" => op, "relationship" => ^field} = edge, _index, _unreadable}
        when op in @edge_ops <- changes,
        reduce: stored_ids do
      acc ->
        unlinked = List.delete(acc, edge["target_id"])

        if op == "add_relationship", do: [edge["target_id"] | unlinked], else: unlinked
    end
  end

  # The rows pointing at the row by the given to-one: those at rest, and those the batch points at
  # it, of both the ones the batch leaves pointing at it.
  defp read_referencing(source, entity_type, {type, ref} = set, subpaths, context) do
    key = reference_key(ref)

    with {:ok, stored_ids} <- stored_ids(source, entity_type, set, context),
         ids = Enum.uniq(stored_ids ++ batch_ids(type, key, context)),
         {:ok, sources} <- sources(ids, type, context),
         {:ok, pointing} <- pointing(sources, source.id, {type, key}, context) do
      map_ok(pointing, &read_source(&1, type, subpaths, context))
    end
  end

  # The rows of the given type whose given reference the batch sets.
  defp batch_ids(type, key, context) do
    field = Atom.to_string(key)

    for {id, life} <- BatchRows.of_type(context.batch, Codec.encode_enum_value(type)),
        Enum.any?(life.changes, fn {entry, _index, unreadable} ->
          field in unreadable or Map.has_key?(part(entry, "new_data"), field)
        end),
        do: id
  end

  defp pointing(sources, id, {type, key}, context) do
    sources
    |> Map.values()
    |> reduce_ok([], fn source, acc ->
      with {:ok, reference} <- field_value(source, type, key, context) do
        {:ok, if(reference == id, do: [source | acc], else: acc)}
      end
    end)
  end

  # The ids of the rows at rest the row has by the given relationship, its own to-many or a to-one
  # pointing at it. Nothing at rest is linked to a row the batch makes. No test covers a row gone since it
  # was loaded, as it can't go within the one snapshot a fill reads from (see `read_row/4`).
  defp stored_ids(%{life: %{base: :created}}, _entity_type, _relationship, _context),
    do: {:ok, []}

  defp stored_ids(%{stored: :unread}, _entity_type, _relationship, _context), do: :at_rest

  defp stored_ids(%{stored: :missing}, _entity_type, _relationship, _context), do: :skip

  defp stored_ids(source, entity_type, {owner, name}, context) do
    if stands?(context, owner, :relationship, name) do
      {:ok, {_current_owner, current_name} = current} =
        forward(context, owner, :relationship, name)

      read = if to_many?(context.model, owner, name), do: current_name, else: current
      {:ok, current_type} = forward_type(context, entity_type)

      case Loader.load(%{read => %{}}, current_type, [source.id], DB.mapping()) do
        [row] -> {:ok, Enum.map(row[read], & &1.id)}
        [] -> :unreadable
      end
    else
      :unreadable
    end
  end

  # What the batch leaves of the rows of the given type at the op with the given ids, by id, without
  # those it deletes, those that are nowhere and those the acting user may not read.
  defp sources(ids, entity_type, context) do
    label = Codec.encode_enum_value(entity_type)

    ids
    |> Enum.reject(&gone?(&1, entity_type, context))
    |> Enum.map(&{&1, BatchRows.last(context.batch, label, &1)})
    |> load_sources(entity_type, context)
  end

  defp gone?(id, entity_type, context) do
    label = Codec.encode_enum_value(entity_type)

    not context.keep_gone? and BatchRows.last(context.batch, label, id).gone
  end

  defp load_sources(rows, entity_type, context) do
    {created, rest} = Enum.split_with(rows, fn {_id, life} -> life.base == :created end)

    with {:ok, loaded} <- load_rest(Map.new(rest), entity_type, context) do
      {:ok, Enum.into(created, loaded, fn {id, life} -> {id, source(id, life)} end)}
    end
  end

  defp load_rest(lives, _entity_type, _context) when lives == %{}, do: {:ok, %{}}

  defp load_rest(_lives, _entity_type, %{at_rest?: false}), do: :at_rest

  defp load_rest(lives, entity_type, context) do
    ids = Map.keys(lives)

    with {:ok, current_type} <- readable_type(entity_type, context),
         :ok <- check_ids(ids) do
      {:ok,
       %{}
       |> Loader.load(current_type, ids, DB.mapping())
       |> Enum.flat_map(
         &permitted_sources(&1, lives[&1.id], {entity_type, current_type}, context)
       )
       |> Map.new(&{&1.id, &1})}
    end
  end

  # What the batch leaves of the given row at rest, unless the acting user may not read it. The
  # write's own row is filled whether they may or not, as the rows at rest were. Only a write of the
  # row's fields merges with the revisions it holds. A row gone between the two reads of it counts as
  # missing. No test covers that, as both reads are from the one snapshot a fill reads from (see
  # `read_row/4`), which a row can't go from.
  defp permitted_sources(row, life, {entity_type, current_type}, context) do
    own? = own?({row.id, life}, entity_type, context)
    merges? = Enum.any?(life.changes, &changes_fields?/1)
    reads? = merges? or not own?
    stored = if reads?, do: EntityOperations.get(current_type, row.id)

    cond do
      reads? and stored == nil ->
        []

      own? or Auth.can?(context.actor_id, :read, stored) ->
        revisions = if merges?, do: stored.__meta__.revisions, else: %{}

        past = read_past({stored, life}, entity_type, context)

        [%{source(row.id, life) | past: past, revisions: revisions, stored: row}]

      true ->
        []
    end
  end

  # Read of a row the batch changes the fields of alone, and only when the acting user may read it.
  defp read_past(_row, _entity_type, %{log: nil}), do: nil

  defp read_past({stored, life}, entity_type, context) do
    if Enum.any?(life.changes, &changes_fields?/1) and
         Auth.can?(context.actor_id, :read, stored),
       do: Past.read(context.log, entity_type, context.step, stored.id, context.late_edits)
  end

  defp readable_type(entity_type, context) do
    with :error <- forward_type(context, entity_type), do: :unreadable
  end

  defp changes_fields?({entry, _index, _unreadable}),
    do: part(entry, "attribute_ops") != %{} or part(entry, "new_data") != %{}

  defp source(id, life), do: %{id: id, life: life, past: nil, revisions: %{}, stored: :unread}

  # The value the batch leaves the field with: what it was before the batch, then what each write
  # sets it to where that wins its merge, and the amounts they move it by. No write sets a system
  # field.
  defp field_value(source, _entity_type, :id, _context), do: {:ok, source.id}

  defp field_value(source, entity_type, name, context) do
    types = own_types(context.model, entity_type)
    field = %{entity: entity_type, key: Atom.to_string(name), name: name, type: types[name]}

    changes = if field.type == nil, do: [], else: source.life.changes

    with false <- context.settling? and Enum.any?(changes, &ahead?(&1, field.key)),
         {:ok, {value, _revision}} <-
           reduce_ok(changes, {:base, nil}, &apply_change(&1, &2, source, field, context)) do
      settled_value(value, source, field, context)
    else
      true -> :unweighed
      failed -> failed
    end
  end

  # Whether the write changes the field with a stamp ahead of the clock. One that leaves nothing to land never
  # has its stamp checked otherwise, and on record it would beat every later edit.
  defp ahead?({entry, _index, _unreadable}, key) do
    (is_map_key(part(entry, "new_data"), key) or is_map_key(part(entry, "attribute_ops"), key)) and
      entry["stamp"] > System.os_time(:microsecond) + WriteBatch.clock_allowance_ms() * 1000
  end

  defp own_types(model, entity_type) do
    model
    |> own_fields(entity_type)
    |> Map.values()
    |> Map.new()
  end

  # What the row at rest can't say of a field any more, a write sending it back unchanged does, and then the
  # log. What it sends is what the tab is given now, which can be made from edits newer than the delete. An
  # update changes a row the tab already has, so it's filled from what the tab has of the other row. A create
  # makes a new one, which gets what the migration gave the rows at rest, so the log goes first.
  defp settled_value(:base, source, field, %{create?: true} = context) do
    with :unreadable <- base_value(source, field, context),
         :unreadable <- value_at_delete(source, field, context),
         do: unchanged_value(source, field, context)
  end

  defp settled_value(:base, source, field, context) do
    with :unreadable <- base_value(source, field, context),
         :unreadable <- unchanged_value(source, field, context),
         do: value_at_delete(source, field, context)
  end

  defp settled_value(:unreadable, _source, _field, _context), do: :unreadable

  defp settled_value({:moved, amount}, source, field, context) do
    with {:ok, value} <- settled_value(:base, source, field, context),
         do: {:ok, add(value, amount)}
  end

  defp settled_value({kind, value}, _source, _field, _context) when kind in [:lost, :set],
    do: {:ok, value}

  defp base_value(%{life: %{base: :created}}, _field, _context), do: {:ok, nil}

  defp base_value(%{stored: :unread}, _field, _context), do: :at_rest

  defp base_value(%{stored: :missing}, _field, _context), do: :skip

  # A field server-only in the running model is read at rest of the write's own row alone.
  defp base_value(source, field, context) do
    cond do
      not stands?(context, field.entity, :field, field.name) ->
        :unreadable

      not reads_hidden?(source, field.entity, context) and
          server_only?(context, field.entity, field.name) ->
        :unreadable

      true ->
        back_value(source.stored, field.entity, field.name, field.type, context)
    end
  end

  # A late edit of the field is newer than what the tab was given of it.
  defp unchanged_value(source, field, context) do
    if context.settling? and late_edited?(source, field, context),
      do: :unreadable,
      else: sent_unchanged(source, field, context)
  end

  defp late_edited?(_source, _field, %{late_edits: []}), do: false

  defp late_edited?(source, field, context) do
    own? = own?({source.id, source.life}, field.entity, context)
    past = past_of(source, field.entity, own?, context)

    past != nil and Past.late_edited?(past, field.key)
  end

  defp sent_unchanged(source, field, context) do
    Enum.find_value(source.life.changes, :unreadable, fn {entry, index, _unreadable} ->
      with %{unchanged: %{} = values} when is_map_key(values, field.key) <- entry,
           false <- kept_out?(index, {:unchanged, field.key}, context),
           true <-
             reads_hidden?(source, field.entity, context) or
               not hidden?(index, {:unchanged, field.key}, context),
           {:ok, decoded} <- Codec.decode_wire(values[field.key], field.type) do
        {:ok, decoded}
      else
        _none -> nil
      end
    end)
  end

  # What the log says the field held when it was deleted. A fill that doesn't settle reads it of another row
  # only in a walk that lets it, and of the write's own row only to fill a nil in place of a value a newer edit
  # had replaced.
  defp value_at_delete(source, field, context) do
    own? = own?({source.id, source.life}, field.entity, context)

    with true <-
           context.settling? or (not own? and context.logs_elsewhere?) or
             (own? and context.nulls_only? and field.key in context.superseded),
         true <- reads_deleted?(source, field, context),
         past when past != nil <- past_of(source, field.entity, own?, context),
         {:ok, value} <- Past.value_at_delete(past, field.key, context.stamp) do
      {:ok, value}
    else
      _unknown -> :unreadable
    end
  end

  defp reads_deleted?(source, field, context) do
    case deleted_as(context, field.entity, field.name) do
      :readable -> true
      :server_only -> context.settling? and reads_hidden?(source, field.entity, context)
      nil -> false
    end
  end

  # The write's own row has no past when the acting user may not read it. Any other row read is one they may.
  defp past_of(source, _entity_type, true, _context), do: source.past

  defp past_of(source, entity_type, false, context),
    do:
      source.past ||
        Past.read(context.log, entity_type, context.step, source.id, context.late_edits)

  # What the field holds after one more write of the batch, with the revision it has then, nil as
  # long as it's the one at rest.
  defp apply_change({entry, index, unreadable}, {value, revision} = acc, source, field, context) do
    unreadable? =
      field.key in unreadable or kept_out?(index, field.key, context) or
        (hidden?(index, field.key, context) and
           not reads_hidden?(source, field.entity, context))

    case {unreadable?, part(entry, "new_data"), part(entry, "attribute_ops")} do
      {true, _new_data, _attribute_ops} ->
        apply_unreadable({entry, index, unreadable}, acc, source, field, context)

      {false, new_data, _attribute_ops} when is_map_key(new_data, field.key) ->
        apply_value({entry, index}, acc, source, field, context)

      {false, _new_data, attribute_ops} when is_map_key(attribute_ops, field.key) ->
        with {:ok, amount} <- decode_amount(attribute_ops[field.key]),
             {:ok, moved} <- move(value, amount, source, field, context) do
          {:ok, {moved, next_revision(entry, revision, source, field, context)}}
        end

      _not_written ->
        {:ok, acc}
    end
  end

  # A value no cast took is merged by its stamp where what it lost to can be read from the log, and changes
  # nothing when it lost. The field can't be read after any other value that can't be known.
  defp apply_unreadable({entry, index, unreadable}, acc, source, field, context) do
    {_value, revision} = acc

    merges? =
      {:uncast, field.key} in unreadable and context.logs_elsewhere? and
        not hidden?(index, field.key, context) and judged_elsewhere?(source, field, context)

    case if(merges?, do: wins?(entry, revision, source, field, context), else: {:ok, true}) do
      {:ok, true} -> {:ok, {:unreadable, revision}}
      {:ok, false} -> {:ok, acc}
      failed -> failed
    end
  end

  # The values of the write being filled count whether they win or not, but for one of a field deleted since
  # that the oplog says a newer edit had replaced. So does any of a field that is server-only in the running
  # model: no merge decides on one, as none can land, and whether it would win tells when the field last
  # changed, which no client is told.
  defp apply_value({entry, index}, {_value, revision} = acc, source, field, context) do
    with true <- not context.settling? or weighed?({entry, index}, source, field, context),
         {:ok, decoded} <- decode_set(entry["new_data"][field.key], field.type) do
      set = {{:set, decoded}, revision}
      own? = index == context.index

      verdict =
        if is_map_key(Map.get(context.settled, index, %{}), field.key),
          do: {:ok, true},
          else: wins?(entry, revision, source, field, context)

      case verdict do
        {:ok, true} ->
          {:ok, {{:set, decoded}, next_revision(entry, revision, source, field, context)}}

        lost_or_unknown when own? ->
          own_value({lost_or_unknown, entry}, {set, acc}, source, field, context)

        {:ok, false} ->
          {:ok, put_lost(acc, decoded, source, field, context)}

        failed ->
          failed
      end
    else
      false -> :unweighed
      failed -> failed
    end
  end

  # What the field holds after a value of another write lost its merge. Of a deleted field of another row that's
  # what the value lost to, where it's known, and when it isn't, a create or a nil is filled from the lost value.
  # So is any fill from a server-only field, which no merge decides on. Any other field holds what it did.
  # After a value of the batch that can't be read, what the next one lost to isn't known, whatever the log says,
  # as amounts can have moved it. One no cast took that lost its own merge isn't such a value (see
  # `apply_unreadable/5`).
  defp put_lost({value, revision} = acc, lost, source, field, context) do
    cond do
      server_only?(context, field.entity, field.name) ->
        {{:lost, lost}, revision}

      not judged_elsewhere?(source, field, context) ->
        acc

      true ->
        case winner(value, source, field, context) do
          {:ok, won} -> {{:set, won}, revision}
          :unreadable when context.keep_sent? -> {{:lost, lost}, revision}
          :unreadable -> acc
        end
    end
  end

  # Whether a fill that doesn't settle reads the field of another row, and the oplog judges its values.
  defp judged_elsewhere?(source, field, context) do
    not context.settling? and not own?({source.id, source.life}, field.entity, context) and
      judged?(context, field.entity, field.name)
  end

  # The value a deleted field of another row holds before a write, when it's one the batch won it with or one
  # the log tells, moved by the batch or not. One read though it lost is neither.
  defp winner(_value, _source, _field, %{logs_elsewhere?: false}), do: :unreadable

  defp winner({:set, value}, _source, _field, _context), do: {:ok, value}

  defp winner(:base, source, field, context), do: value_at_delete(source, field, context)

  defp winner({:moved, amount}, source, field, context) do
    with {:ok, value} <- value_at_delete(source, field, context), do: {:ok, add(value, amount)}
  end

  defp winner(_lost_or_unreadable, _source, _field, _context), do: :unreadable

  # Whether a value of the batch can go into a settled one, as its own merge can be told: the log has to
  # judge one of a field deleted since. One of the write's own row that still stands is merged only when it
  # lands, when it can lose to a save made meanwhile. Neither can one a fill settled once an old batch that
  # landed gave the field another value, which can be made from newer edits.
  defp weighed?(_change, %{life: %{base: :created}}, _field, _context), do: true

  defp weighed?({entry, index}, source, field, context) do
    cond do
      field.key in Map.get(context.unsettled, index, []) ->
        false

      is_map_key(Map.get(context.settled, index, %{}), field.key) ->
        not late_edited?(source, field, context)

      judged?(context, field.entity, field.name) ->
        source.past != nil and is_integer(entry["stamp"]) and
          Past.newest_edit(source.past, field.key, entry["stamp"]) != :unknown

      true ->
        not own?({source.id, source.life}, field.entity, context) and
          not server_only?(context, field.entity, field.name) and
          forward(context, field.entity, :field, field.name) != :error
    end
  end

  defp own_value({verdict, entry}, {set, acc}, source, field, context) do
    cond do
      verdict == :at_rest and judged?(context, field.entity, field.name) -> :at_rest
      replaced?(entry, source, field, context) -> {:ok, acc}
      true -> {:ok, set}
    end
  end

  defp decode_set(value, type) do
    with :error <- Codec.decode_wire(value, type), do: :skip
  end

  # An operation that isn't an increment, or whose amount isn't a whole number, a nil the codec takes
  # included, is left for the parse to refuse.
  defp decode_amount(%{"increment" => amount} = op) when map_size(op) == 1 do
    case Codec.decode_wire(amount, :integer) do
      {:ok, decoded} when is_integer(decoded) -> {:ok, decoded}
      _malformed -> :skip
    end
  end

  defp decode_amount(_malformed), do: :skip

  # What an amount leaves of the value it moves. A value that can't be known stays one, until a later
  # write sets the field, and a nil stays nil, as it does in the column. What an amount leaves of a
  # field that is no counter can't be known, whatever the field holds, so nothing tells whether it's
  # nil. An amount moving what the field held before the batch is kept as one, as a value that loses later on
  # can call for what the log says of the field instead of what the tab sent.
  defp move(_value, _amount, _source, %{type: type}, _context) when type != :integer,
    do: {:ok, :unreadable}

  defp move(value, amount, source, field, context) do
    case settled_value(value, source, field, context) do
      {:ok, held} when held == nil or is_integer(held) -> {:ok, moved(value, amount)}
      :unreadable -> {:ok, :unreadable}
      failed -> failed
    end
  end

  defp moved(:base, amount), do: {:moved, amount}

  defp moved({:moved, earlier}, amount), do: {:moved, earlier + amount}

  defp moved({kind, value}, amount), do: {kind, add(value, amount)}

  defp add(nil, _amount), do: nil

  defp add(value, amount), do: value + amount

  # Nothing else wrote a row the batch makes, and a client stamps each write above the ones before.
  defp wins?(_entry, _revision, %{life: %{base: :created}}, _field, _context), do: {:ok, true}

  defp wins?(%{"stamp" => stamp} = entry, revision, source, field, context)
       when is_integer(stamp) do
    with {:ok, held} <- held_revision(revision, stamp, source, field, context) do
      seen =
        entry
        |> part("base_revisions")
        |> Map.get(field.key, 0)

      {_winners, losers} =
        Merge.resolve(%{field.name => nil}, %{field.name => seen}, stamp, %{field.name => held})

      {:ok, losers == []}
    end
  end

  defp wins?(_malformed, _revision, _source, _field, _context), do: :skip

  # The revision a write that lands leaves the field with, as the update it makes does.
  defp next_revision(entry, revision, source, field, context) do
    with stamp when is_integer(stamp) <- entry["stamp"],
         {:ok, held} <- held_revision(revision, stamp, source, field, context) do
      max(stamp, held + 1)
    else
      _unknown -> revision
    end
  end

  # A field deleted since holds no revision, so its newest edit in the log stands in for it. One the log
  # can't tell for a write of the given stamp is none, which any value beats.
  defp held_revision(nil, _stamp, %{stored: :unread}, _field, _context), do: :at_rest

  defp held_revision(nil, _stamp, %{stored: :missing}, _field, _context), do: :skip

  defp held_revision(nil, stamp, source, field, context) do
    case forward(context, field.entity, :field, field.name) do
      {:ok, {_current_type, current}} -> {:ok, Map.get(source.revisions, current, 0)}
      :error -> {:ok, newest_edit(source, field, stamp, context)}
    end
  end

  defp held_revision(revision, _stamp, _source, _field, _context), do: {:ok, revision}

  defp newest_edit(%{past: past}, field, stamp, context) do
    with true <- past != nil and judged?(context, field.entity, field.name),
         {:ok, edited} when edited != nil <- Past.newest_edit(past, field.key, stamp) do
      edited
    else
      _none_or_unknown -> 0
    end
  end

  defp part(entry, key) do
    case Map.get(entry, key) do
      %{} = part -> part
      _absent -> %{}
    end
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
          %{op: kind, entity_type: ^type, attribute: ^member} when kind in @label_ops ->
            {[{step, {type, member}}], {type, member}}

          %{op: :update_attribute, entity_type: ^type, name: ^member} ->
            {[{step, {type, member}}], {type, member}}

          _other ->
            {[], forward_op(op, type, :attribute, member)}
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
      model.entity_types
      |> Map.fetch!(entity_type)
      |> Map.fetch!(:relationships)
      |> Enum.find(fn {relationship, type, _opts} ->
        not is_list(type) and reference_key(relationship) == name
      end)
    end
  end

  defp related_type([type]), do: type

  defp related_type(type), do: type

  # Whether a current write of the type can still carry what the given field of the write's own row
  # set: the field, unless no write may set it any more, or the links of a relationship widened since.
  defp carriable?(context, name) do
    case forward_member(context, context.entity, :field, name) do
      {type, member} ->
        (field?(context.current, type, member) or reference?(context.current, type, member)) and
          not withheld?(context.current, type, Atom.to_string(member))

      :error ->
        false
    end
  end

  defp reference?(model, entity_type, name) do
    case Map.fetch(model.entity_types, entity_type) do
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

  defp map_ok(elements, fun) do
    mapped =
      reduce_ok(elements, [], fn element, acc ->
        with {:ok, result} <- fun.(element), do: {:ok, [result | acc]}
      end)

    with {:ok, reversed} <- mapped, do: {:ok, Enum.reverse(reversed)}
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

  # The type and name the steps after the op leave the given member, or :error when one deletes it. A
  # reference field goes by its relationship, also once that's a to-many, and an attribute by itself,
  # since a to-many beside it can have the name its own would be taken from.
  defp forward_member(context, entity_type, :field, name) do
    kind =
      if relationship_of(context.model, entity_type, :field, name),
        do: :reference,
        else: :attribute

    forward_member(context, entity_type, kind, name)
  end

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
        {%{op: :rename_entity_type, from: type, to: to}, _pre, _post, _chunk}, type ->
          {:cont, to}

        {%{op: :delete_entity_type, entity_type: type}, _pre, _post, _chunk}, type ->
          {:halt, :error}

        _step, type ->
          {:cont, type}
      end)

    if found != :error and Map.has_key?(context.current.entity_types, found),
      do: {:ok, found},
      else: :error
  end

  defp forward_op(%{op: :rename_entity_type, from: type, to: to}, type, _kind, member),
    do: {to, member}

  defp forward_op(%{op: :delete_entity_type, entity_type: type}, type, _kind, _member), do: :gone

  defp forward_op(
         %{op: :rename_attribute, entity_type: type, from: member, to: to},
         type,
         :attribute,
         member
       ),
       do: {type, to}

  defp forward_op(
         %{op: :delete_attribute, entity_type: type, name: member},
         type,
         :attribute,
         member
       ),
       do: :gone

  defp forward_op(%{op: :rename_relationship, entity_type: type} = op, type, kind, member)
       when kind != :attribute do
    if member == relationship_key(op.from, kind),
      do: {type, relationship_key(op.to, kind)},
      else: {type, member}
  end

  defp forward_op(%{op: :delete_relationship, entity_type: type, name: name}, type, kind, member)
       when kind != :attribute do
    if member == relationship_key(name, kind), do: :gone, else: {type, member}
  end

  defp forward_op(_op, type, _kind, member), do: {type, member}

  # What the given relationship is called as itself, and as the field holding its reference.
  defp relationship_key(name, :relationship), do: name

  defp relationship_key(name, :reference), do: reference_key(name)

  defp stands_in?(model, entity_type, :relationship, name),
    do: member(model, entity_type, :relationship, name) != nil

  defp stands_in?(model, entity_type, _field, name), do: field?(model, entity_type, name)

  # A system field, an attribute or a to-one's reference field of the type in the given model.
  defp field?(model, entity_type, name) do
    case Map.fetch(model.entity_types, entity_type) do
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
    entry = Map.fetch!(model.entity_types, entity_type)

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

    case Map.fetch(model.entity_types, entity_type) do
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
