defmodule Hologram.Migration.DraftFills do
  @moduledoc false

  # Finds the backfill that keeps the dev database's rows when a draft run would make production
  # fill them otherwise (see `Hologram.Migration.RowEffects`). Dev applied the draft's first ops in
  # a run of their own; production renders the whole draft. A constant backfill on one of the
  # applied ops can make the whole draft give a column's rows what dev gave them, and leaves the
  # rows the applied ops give as they were, so the dev database stays in step with the edited draft.
  # A draft whose runs changed several columns gets one backfill per column, one run at a time.
  #
  # Every candidate is checked by rendering the edited ops, so the renderer's own checks decide
  # where a backfill may go and which values suit the member: a render that raises is no answer.

  alias Hologram.DB.Codec
  alias Hologram.Entity.Model
  alias Hologram.Migration.RowEffects
  alias Hologram.Migration.Value

  # The ops that can carry a backfill of a member, and the op renaming one, by the member's kind.
  @member_ops %{
    attribute: {[:add_attribute, :update_attribute], :rename_attribute},
    relationship: {[:add_relationship, :update_relationship], :rename_relationship}
  }

  @type answer :: %{
          column: {RowEffects.table_key(), String.t()},
          dev: any,
          dev_held: {:value, any} | {:nils, any} | :other,
          entity_type: module,
          member: {:attribute | :relationship, atom},
          op: %{atom => any},
          production: {:value, any} | :other | :refused,
          production_backfill?: boolean
        }

  @doc """
  Returns the backfill that keeps what the dev database gave the rows that existed before the
  draft, given the draft's ops, the ops the dev database holds as applied, which the draft's first
  ops are or differ from only in backfills that keep the rows, the model before the draft and the
  effects of dev's runs and of production's whole render (see `RowEffects.of/2`).

  The columns are tried in the order `RowEffects.differences/2` gives them, so the ones that cause
  a difference come first, and the first that has an answer wins. A column's candidates are the
  applied ops of its member that can carry a backfill, followed back through renames, the latest
  first, each with no backfill or a constant one, and the constants other than nil in dev's value.
  An answer puts the constant as the op's backfill, so that the edited ops leave the rows as the
  ops the dev database holds as applied do (see `RowEffects.same_rows?/3`), which is what a later
  run checks the edit against, and the edited draft leaves the column as
  dev's runs do, with no column differing that didn't differ before. Other columns can still
  differ, each to be answered on its own once this one is.

  Returns {:ok, answer}, a map with the fields of a `Hologram.Migration.Generator.ask_backfill/3`
  question but its :lines and :refused_elsewhere, and with the `:column` it answers, as the table,
  or group of created rows in it, and the column `RowEffects.differences/2` names, or :none. `:dev`
  is the backfill, and `:dev_held` what the rows hold in the dev database at the draft's end:
  `{:value, value}` when every row holds the constant, which differs from the backfill when a later
  op cast the column, `{:nils, value}` when the rows that held nil hold it and the others keep their
  own values, and :other when what they hold depends on the row. The member is named by its kind and the name the
  draft's end gives it, the entity type by the module whose table, or group of created rows in it,
  differs.
  `:production` is production's value when it's a constant, nil included, `:refused` when
  production would refuse the rows, and `:production_backfill?` whether a backfill of it on the
  same op leaves production's rows as they are.
  """
  @spec backfill_answer(
          list(%{atom => any}),
          list(%{atom => any}),
          %{atom => any},
          RowEffects.t(),
          RowEffects.t()
        ) :: {:ok, answer} | :none
  def backfill_answer(draft_ops, applied_ops, model, dev, production) do
    differences = RowEffects.differences(dev, production)

    context = %{
      applied_count: length(applied_ops),
      applied_ops: applied_ops,
      dev: dev,
      difference_keys: MapSet.new(differences, &difference_key/1),
      draft_ops: draft_ops,
      end_model: Model.fold(model, draft_ops),
      model: model,
      production: production
    }

    Enum.find_value(differences, :none, &column_answer(context, &1))
  end

  # A row set that differs names no member.
  defp column_answer(_context, %{member: nil}), do: nil

  defp column_answer(context, difference) do
    case member_kind(context.end_model, difference.entity_type, difference.member) do
      {:ok, kind} -> kind_answer(context, difference, kind)
      :error -> nil
    end
  end

  defp member_kind(model, entity_type, name) do
    case model.entity_types[entity_type] do
      %{attributes: attributes, relationships: relationships} ->
        cond do
          List.keymember?(attributes, name, 0) -> {:ok, :attribute}
          List.keymember?(relationships, name, 0) -> {:ok, :relationship}
          true -> :error
        end

      nil ->
        :error
    end
  end

  defp kind_answer(context, difference, kind) do
    candidates =
      for index <- candidate_indexes(context, difference, kind),
          value <- candidate_values(context, index, kind, difference.dev),
          do: {index, value}

    Enum.find_value(candidates, fn {index, value} ->
      if keeps_dev_rows?(context, difference, index, value),
        do: {:ok, answer(context, difference, kind, index, value)}
    end)
  end

  # The indexes of the applied ops that can carry a backfill of the member, the latest first,
  # following the member back through the renames of it and its entity type, up to the add of it.
  # One holding a computed backfill is left out: an edit of it doesn't keep the dev database in step.
  defp candidate_indexes(context, difference, kind) do
    {backfill_ops, rename_op} = @member_ops[kind]
    start = {[], {difference.entity_type, difference.member}}

    {indexes, _member} =
      context.draft_ops
      |> Enum.with_index()
      |> Enum.reverse()
      |> Enum.reduce(start, fn {op, index}, {indexes, member} ->
        indexes =
          if index < context.applied_count and candidate?(op, member, backfill_ops),
            do: [index | indexes],
            else: indexes

        {indexes, member_before(op, member, rename_op)}
      end)

    Enum.reverse(indexes)
  end

  defp candidate?(
         %{op: kind, entity_type: entity_type, name: name} = op,
         {entity_type, name},
         ops
       ) do
    kind in ops and constant_backfill?(op)
  end

  defp candidate?(_op, _member, _ops), do: false

  defp constant_backfill?(op) do
    case Value.fetch_backfill(op) do
      {:ok, %Value{}} -> false
      _constant_or_none -> true
    end
  end

  defp member_before(%{op: :rename_entity_type, from: from, to: to}, {to, name}, _rename_op),
    do: {from, name}

  defp member_before(
         %{op: rename_op, entity_type: entity_type, from: from, to: to},
         {entity_type, to},
         rename_op
       ),
       do: {entity_type, from}

  # Above the add, the name is another member's or none.
  defp member_before(%{op: kind, entity_type: entity_type, name: name}, {entity_type, name}, _op)
       when kind in [:add_attribute, :add_relationship],
       do: nil

  defp member_before(_op, member, _rename_op), do: member

  # The values to try as the op's backfill: the constants other than nil dev's value is built from,
  # outside computed and opaque ones, decoded as the type the op's backfill is of (the attribute's
  # right after the op, or an id), then the member's default right after the op, which dev's rows
  # took their value from when a later op cast or renamed it. A constant that fails to decode is
  # left out; whether a value suits the op is the render's to check. The op's own backfill isn't
  # tried: put back, it gives the draft as it is, whose rows differ from dev's.
  defp candidate_values(context, index, kind, dev_expr) do
    op = Enum.at(context.draft_ops, index)
    {type, default} = member_after(context, index, op, kind)

    decoded =
      for constant <- constants(dev_expr), {:ok, value} <- [decode(constant, type)], do: value

    decoded
    |> Enum.concat([default])
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end

  # The fold is op by op, since a fold of the ops up to one checks what only the whole draft
  # completes, as a delete's cleanup further down.
  defp member_after(context, index, op, kind) do
    after_op =
      context.draft_ops
      |> Enum.take(index + 1)
      |> Enum.reduce(context.model, &Model.fold_op(&2, &1))

    member_spec(after_op, op.entity_type, op.name, kind)
  end

  defp member_spec(_model, _entity_type, _name, :relationship), do: {:id, nil}

  defp member_spec(model, entity_type, name, :attribute) do
    case List.keyfind(model.entity_types[entity_type].attributes, name, 0) do
      {_name, type, opts} -> {type, opts[:default]}
      nil -> {nil, nil}
    end
  end

  defp decode(constant, type) do
    {:ok, Codec.decode(constant, type)}
  rescue
    _error -> :error
  end

  defp constants({:const, nil, _type}), do: []

  defp constants({:const, value, _type}), do: [value]

  defp constants({:fill_nil, expr, value}), do: constants(expr) ++ constants(value)

  defp constants({kind, _type_or_mapping, expr}) when kind in [:cast, :remap], do: constants(expr)

  defp constants(_expr), do: []

  # The edited draft has to leave the column as dev's runs do and make no column differ that didn't
  # before, so a draft whose runs changed two columns gets the answer for one, then for the other.
  defp keeps_dev_rows?(context, difference, index, value) do
    edited = with_backfill(context.draft_ops, index, value)
    edited_applied = Enum.take(edited, context.applied_count)

    RowEffects.same_rows?(context.applied_ops, edited_applied, context.model) and
      keeps_column?(context, difference, RowEffects.of([edited], context.model))
  rescue
    _error -> false
  end

  defp keeps_column?(context, difference, edited) do
    keys =
      context.dev
      |> RowEffects.differences(edited)
      |> MapSet.new(&difference_key/1)

    not MapSet.member?(keys, difference_key(difference)) and
      MapSet.subset?(keys, context.difference_keys)
  end

  defp difference_key(difference), do: {difference.table, difference.column}

  # Production's value and the one dev's rows hold are of the member's type at the draft's end.
  # Production's, offered as the op's backfill, is checked by the render like any other, so one of
  # another type than the op's is refused.
  defp answer(context, difference, kind, index, dev_value) do
    {type, _default} =
      member_spec(context.end_model, difference.entity_type, difference.member, kind)

    dev_held = dev_held(difference.dev, type)

    production =
      with {:const, constant, _type} <- difference.production,
           {:ok, value} <- decode(constant, type) do
        {:value, value}
      else
        {:refused, _table, _column} -> :refused
        _other -> :other
      end

    %{
      column: difference_key(difference),
      dev: dev_value,
      dev_held: dev_held,
      entity_type: difference.entity_type,
      member: {kind, difference.member},
      op: Enum.at(context.draft_ops, index),
      production: production,
      production_backfill?: production_backfill?(context, index, production)
    }
  end

  defp dev_held({:const, constant, _type}, type), do: held(:value, constant, type)

  defp dev_held({:fill_nil, _expr, {:const, constant, _type}}, type),
    do: held(:nils, constant, type)

  defp dev_held(_expr, _type), do: :other

  defp held(kind, constant, type) do
    case decode(constant, type) do
      {:ok, value} -> {kind, value}
      :error -> :other
    end
  end

  defp production_backfill?(_context, _index, {:value, nil}), do: false

  defp production_backfill?(context, index, {:value, value}) do
    edited = RowEffects.of([with_backfill(context.draft_ops, index, value)], context.model)

    RowEffects.same?(context.production, edited) and RowEffects.same?(edited, context.production)
  rescue
    _error -> false
  end

  defp production_backfill?(_context, _index, _other_or_refused), do: false

  defp with_backfill(ops, index, value) do
    List.update_at(ops, index, fn
      %{op: kind} = op when kind in [:add_attribute, :add_relationship] ->
        %{op | opts: Keyword.put(op.opts, :backfill, value)}

      op ->
        %{op | changes: Keyword.put(op.changes, :backfill, value)}
    end)
  end
end
