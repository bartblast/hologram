defmodule Hologram.Mutation.Translation do
  @moduledoc false

  # A batch built against an older data model, rewritten into the batch a client of the running
  # model would have sent for the same writes. It works on the batch as it arrived, before anything
  # is parsed, so everything after it - the parse, the clocks, the permission checks, the
  # constraints, the merge - judges the rewritten batch as it judges any other: no check is skipped
  # or loosened for a write that is older than the model.
  #
  # The steps are the ops of every migration file since the batch's point of the history, each
  # with the model before and after it (see `Hologram.Migration.History.steps_since/1`), walked in
  # order, so a chain of several deploys reads as one. An op changes each write that names what it
  # changes, in the names the walk has reached by then.
  #
  # Alongside the rewritten batch comes what it takes to answer in the write's own terms: where
  # each rewritten write came from, and what each write's fields are called now and were called
  # then.

  alias Hologram.Auth.RoleGrant
  alias Hologram.DB.Codec
  alias Hologram.Entity.Validator
  alias Hologram.Migration.History

  @edge_ops ["add_relationship", "delete_relationship"]

  @grant_label Codec.encode_enum_value(RoleGrant)

  # Keyed by the index of the write as the batch spelled it, written as a string, the way every
  # answer keys its writes.
  @type info :: %{
          left_out: %{String.t() => %{String.t() => any}},
          names: %{String.t() => %{String.t() => String.t()}},
          positions: list(non_neg_integer)
        }

  @doc """
  Returns the given batch, as the request decoded it, rewritten along the given steps, with what
  the answer needs to speak of it in the batch's own terms:

  - `positions` - the index each rewritten write had in the batch as it arrived, in order
  - `names` - per write as it arrived, each of its type's fields renamed since, under its current
    name, mapped to the name the write spelled it by
  - `left_out` - per write as it arrived, the fields and values it carried that no current write
    can, spelled as it spelled them

  The rewritten batch keeps the batch's own model hash. Anything malformed is passed through as it
  is, for the parse to refuse.
  """
  @spec translate(map, list(History.step())) :: {:ok, map, info}
  def translate(raw, steps) do
    case Map.get(raw, "writes") do
      entries when is_list(entries) ->
        walked =
          Enum.reduce(steps, %{renamed: %{}, writes: Enum.with_index(entries)}, &step/2)

        {:ok, Map.put(raw, "writes", Enum.map(walked.writes, &elem(&1, 0))), info(walked)}

      _not_a_list ->
        {:ok, raw, %{left_out: %{}, names: %{}, positions: []}}
    end
  end

  defp info(walked) do
    names =
      for {entry, index} <- walked.writes,
          renamed = Map.get(walked.renamed, type_label(entry), %{}),
          renamed != %{},
          into: %{},
          do: {Integer.to_string(index), renamed}

    %{left_out: %{}, names: names, positions: Enum.map(walked.writes, &elem(&1, 1))}
  end

  defp step({%{op: :rename_attribute} = op, _pre_model, _post_model}, walked) do
    label = Codec.encode_enum_value(op.entity)
    from = Atom.to_string(op.from)
    to = Atom.to_string(op.to)

    walked
    |> update_writes(label, &rename_field(&1, from, to))
    |> put_renamed(label, from, to)
  end

  # A to-one is set through its reference field, a to-many through edge entries naming it.
  defp step({%{op: :rename_relationship} = op, pre_model, _post_model}, walked) do
    label = Codec.encode_enum_value(op.entity)
    from = Atom.to_string(op.from)
    to = Atom.to_string(op.to)

    if to_many?(pre_model, op.entity, op.from) do
      walked
      |> update_writes(label, &rename_edge(&1, from, to))
      |> put_renamed(label, from, to)
    else
      walked
      |> update_writes(label, &rename_field(&1, "#{from}_id", "#{to}_id"))
      |> put_renamed(label, from, to)
      |> put_renamed(label, "#{from}_id", "#{to}_id")
    end
  end

  # A type is named by its label, in a write's own type and, on a grant, in the type the grant is
  # scoped to - the only place a type is a value, as the grant store's entity_type column is the
  # only one a type rename relabels at rest. What a write's fields were called goes with the type.
  defp step({%{op: :rename_entity} = op, _pre_model, _post_model}, walked) do
    from = Codec.encode_enum_value(op.from)
    to = Codec.encode_enum_value(op.to)

    walked
    |> update_writes(from, &Map.put(&1, "type", to))
    |> move_renamed(from, to)
    |> update_writes(
      @grant_label,
      &relabel_grant(&1, "entity_type", from, to, fn _data -> true end)
    )
  end

  # A value is spelled by its label, which only a write's values carry.
  defp step({%{op: :rename_enum_value} = op, _pre_model, _post_model}, walked) do
    attribute = Atom.to_string(op.attribute)
    from = Codec.encode_enum_value(op.from)
    to = Codec.encode_enum_value(op.to)

    update_writes(walked, Codec.encode_enum_value(op.entity), fn
      %{"data" => %{^attribute => ^from} = data} = entry ->
        Map.put(entry, "data", Map.put(data, attribute, to))

      entry ->
        entry
    end)
  end

  # A role of one type shares its label with the same name on any other, so only the grants scoped
  # to that type are its own. A global role's label is its module, which nothing else holds.
  defp step({%{op: :rename_role, entity: entity_type} = op, _pre_model, _post_model}, walked) do
    scope = Codec.encode_enum_value(entity_type)
    from = Codec.encode_enum_value(op.from)
    to = Codec.encode_enum_value(op.to)

    update_writes(
      walked,
      @grant_label,
      &relabel_grant(&1, "role", from, to, fn data -> data["entity_type"] == scope end)
    )
  end

  defp step({%{op: :rename_role} = op, _pre_model, _post_model}, walked) do
    from = Codec.encode_enum_value(op.from)
    to = Codec.encode_enum_value(op.to)

    update_writes(
      walked,
      @grant_label,
      &relabel_grant(&1, "role", from, to, fn _data -> true end)
    )
  end

  # Every other op leaves a write as it is: its additions, constraints and the like are judged by
  # the current rules when the rewritten batch is parsed and applied.
  defp step(_step, walked), do: walked

  defp move_renamed(walked, from, to) do
    case Map.pop(walked.renamed, from) do
      {nil, _renamed} -> walked
      {names, rest} -> %{walked | renamed: Map.put(rest, to, names)}
    end
  end

  # Each current name a rename reached, mapped to the name the batch spelled it by. A name renamed
  # back to itself is the batch's own again.
  defp put_renamed(walked, label, from, to) do
    renamed = Map.get(walked.renamed, label, %{})
    spelled = Map.get(renamed, from, from)

    rest = Map.delete(renamed, from)
    names = if spelled == to, do: rest, else: Map.put(rest, to, spelled)

    %{walked | renamed: Map.put(walked.renamed, label, names)}
  end

  # A grant's id is derived from its labels, so a grant relabeled takes the id its new labels derive,
  # as the grants at rest do. Only an id its old labels derived moves: any other is no id an older
  # client minted, and is left for the parse to refuse, rather than made right by the rewriting.
  defp relabel_grant(%{"data" => %{} = data} = entry, column, from, to, scoped?) do
    if data[column] == from and scoped?.(data) do
      relabeled = Map.put(data, column, to)

      old_id = grant_id(data)

      case entry do
        %{"id" => ^old_id} when old_id != nil ->
          %{entry | "data" => relabeled, "id" => grant_id(relabeled)}

        _not_derived ->
          %{entry | "data" => relabeled}
      end
    else
      entry
    end
  end

  defp relabel_grant(entry, _column, _from, _to, _scoped?), do: entry

  # The derivation reads the number an id spells, and raises on text that spells none.
  defp grant_id(%{"user_id" => user_id, "role" => role} = data)
       when is_binary(user_id) and is_binary(role) do
    entity_type = data["entity_type"]
    entity_id = data["entity_id"]

    if Validator.attribute_value_valid?(user_id, :id) and
         (entity_id == nil or Validator.attribute_value_valid?(entity_id, :id)) and
         (entity_type == nil or is_binary(entity_type)) do
      RoleGrant.derive_id_from_labels(user_id, entity_type, entity_id, role)
    end
  end

  defp grant_id(_data), do: nil

  defp rename_edge(%{"op" => op, "relationship" => from} = entry, from, to)
       when op in @edge_ops do
    Map.put(entry, "relationship", to)
  end

  defp rename_edge(entry, _from, _to), do: entry

  defp rename_field(entry, from, to) do
    Enum.reduce(["data", "deltas", "based_on"], entry, fn part, acc ->
      case Map.get(acc, part) do
        fields when is_map(fields) -> Map.put(acc, part, rename_key(fields, from, to))
        _absent -> acc
      end
    end)
  end

  # A write carrying both names already is no write the older model allowed, so it is left as it
  # came, for the parse to refuse the name the model no longer has, rather than losing one value.
  defp rename_key(fields, from, to) do
    if Map.has_key?(fields, from) and not Map.has_key?(fields, to) do
      {value, rest} = Map.pop(fields, from)

      Map.put(rest, to, value)
    else
      fields
    end
  end

  defp to_many?(model, entity_type, name) do
    model.entities
    |> Map.fetch!(entity_type)
    |> Map.fetch!(:relationships)
    |> Enum.any?(fn {relationship, type, _opts} -> relationship == name and is_list(type) end)
  end

  defp type_label(%{"type" => label}) when is_binary(label), do: label

  defp type_label(_entry), do: nil

  defp update_writes(walked, label, fun) do
    writes =
      Enum.map(walked.writes, fn {entry, index} ->
        if is_map(entry) and type_label(entry) == label,
          do: {fun.(entry), index},
          else: {entry, index}
      end)

    %{walked | writes: writes}
  end
end
