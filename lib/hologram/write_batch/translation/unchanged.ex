defmodule Hologram.WriteBatch.Translation.Unchanged do
  @moduledoc false

  # The values a tab built against an older model sends back as it was given them. An update carries
  # every field the code puts, changed or not, and a computed value written back would take the place
  # of the one it was computed from.
  #
  # A value is compared with what the tab would be given for the row now, whatever revision the write
  # was based on: after a save the browser bases the next one on the first one's stamp, so the
  # revision doesn't say what the tab was showing.

  alias Hologram.DB.Codec
  alias Hologram.Entity
  alias Hologram.Entity.Validator
  alias Hologram.Sync.Lens
  alias Hologram.Sync.Lens.Related
  alias Hologram.Sync.Lens.StandIn

  @doc """
  Returns, for each update of the given batch as it arrived, by its index as a string, the fields
  whose values are the ones the tab is given for the row as it stands, spelled as the write spells
  them. An update with none has no entry. Only a field the tab is given a computed value of can be
  one (see `Hologram.Sync.Lens.computed_fields/2`).

  A field an earlier write of the batch changed on the same row isn't unchanged, as setting a value
  and setting it back are two changes. Neither is any field of a row the batch created or deleted
  before. A row is read only when the given user, nil for an anonymous one, may read it, and so is
  what its values are computed from, or the answer would tell whether a guessed value is right.

  Returns an empty map when no lens serves the batch's model. Anything malformed is unchanged in
  nothing, for the parse to refuse. Has to be called outside a transaction.
  """
  @spec find(map, Entity.id() | nil) :: %{String.t() => list(String.t())}
  def find(%{"data_model_digest" => data_model_digest, "writes" => entries}, actor_id)
      when is_binary(data_model_digest) and is_list(entries) do
    # Most batches need no lens.
    with true <- Enum.any?(entries, &sets_fields?/1),
         {:ok, lens} <- Lens.for_digest(data_model_digest) do
      writes =
        entries
        |> Enum.with_index()
        |> Enum.map(fn {entry, index} -> {entry, index, computed_fields(lens, entry)} end)

      compare(writes, readable_rows(writes, actor_id))
    else
      _nothing_to_compare -> %{}
    end
  end

  def find(_malformed, _actor_id), do: %{}

  # The sets of the fields the batch changed so far are kept by row, with `:whole` for a row it
  # created or deleted.
  defp compare(writes, rows) do
    {unchanged, _changed} =
      Enum.reduce(writes, {%{}, %{}}, fn {entry, index, computed}, {unchanged, changed} ->
        changed_fields = Map.get(changed, row_key(entry), MapSet.new())
        names = unchanged_names(entry, computed, rows, changed_fields)

        {if(names == [],
           do: unchanged,
           else: Map.put(unchanged, Integer.to_string(index), names)
         ), put_changed(changed, entry, names)}
      end)

    unchanged
  end

  # The computed fields an update sets, with the current type of its row, or nil when it sets none.
  defp computed_fields(lens, %{"entity_type" => label, "new_data" => new_data} = entry) do
    with true <- sets_fields?(entry),
         entity_type when entity_type != nil <- Lens.current_type(lens, label),
         fields when fields != %{} <-
           lens
           |> Lens.computed_fields(entity_type)
           |> Map.take(Map.keys(new_data)) do
      {entity_type, fields}
    else
      _none -> nil
    end
  end

  defp computed_fields(_lens, _entry), do: nil

  defp equal?(%Date{} = left, %Date{} = right), do: Date.compare(left, right) == :eq

  defp equal?(%DateTime{} = left, %DateTime{} = right), do: DateTime.compare(left, right) == :eq

  defp equal?(%Time{} = left, %Time{} = right), do: Time.compare(left, right) == :eq

  defp equal?(left, right), do: left == right

  defp gives?(sent, {stand_in, type}, row) do
    with {:ok, decoded} <- Codec.decode_wire(sent, type),
         {:ok, given} <- StandIn.value(stand_in, row) do
      equal?(decoded, given)
    else
      _malformed_or_not_given -> false
    end
  end

  # A revision of any field the parse refuses, as with every value taken out the update is gone.
  defp malformed_base_revisions?(%{"base_revisions" => %{} = revisions}) do
    Enum.any?(revisions, fn {_name, revision} -> not (is_integer(revision) and revision > 0) end)
  end

  defp malformed_base_revisions?(entry), do: entry["base_revisions"] != nil

  # A previous target the parse refuses, which it wouldn't see with the value taken out.
  defp malformed_old_data?(%{"old_data" => %{} = targets}, name) when is_map_key(targets, name),
    do: not (targets[name] == nil or Validator.attribute_value_valid?(targets[name], :id))

  defp malformed_old_data?(_entry, _name), do: false

  defp put_changed(changed, %{"op" => op} = entry, _names) when op in ["create", "delete"],
    do: Map.put(changed, row_key(entry), :whole)

  defp put_changed(changed, %{"op" => "update"} = entry, names) do
    fields =
      for part <- ["attribute_ops", "new_data"],
          %{} = values <- [entry[part]],
          {name, _value} <- values,
          name not in names,
          into: MapSet.new(),
          do: name

    Map.update(changed, row_key(entry), fields, fn
      :whole -> :whole
      earlier -> MapSet.union(earlier, fields)
    end)
  end

  defp put_changed(changed, _entry, _names), do: changed

  # The rows the computed fields are of, by type and id, each type read at once.
  defp readable_rows(writes, actor_id) do
    sets = for {entry, _index, {entity_type, fields}} <- writes, do: {entity_type, entry, fields}

    sets
    |> Enum.group_by(&elem(&1, 0))
    |> Map.new(fn {entity_type, type_sets} ->
      ids =
        type_sets
        |> Enum.map(fn {_entity_type, entry, _fields} -> entry["entity_id"] end)
        |> Enum.uniq()

      stand_ins =
        for {_entity_type, _entry, fields} <- type_sets,
            {name, {stand_in, _type}} <- fields,
            into: %{},
            do: {name, stand_in}

      {entity_type, Related.readable_with(stand_ins, entity_type, ids, actor_id)}
    end)
  end

  defp row_key(%{"entity_type" => label, "entity_id" => id}), do: {label, id}

  defp row_key(_malformed), do: nil

  # An update with a same_call marker, a malformed stamp or a malformed revision is no write a client
  # sends, so it's left for the parse to refuse.
  defp sets_fields?(%{"same_call" => marker}) when marker != nil, do: false

  defp sets_fields?(
         %{
           "op" => "update",
           "entity_type" => label,
           "new_data" => %{} = new_data,
           "stamp" => stamp
         } = entry
       )
       when is_binary(label) and new_data != %{} and is_integer(stamp) and stamp > 0 do
    Validator.attribute_value_valid?(entry["entity_id"], :id) and
      not malformed_base_revisions?(entry)
  end

  defp sets_fields?(_entry), do: false

  defp unchanged_names(_entry, nil, _rows, _changed_fields), do: []

  defp unchanged_names(_entry, _computed, _rows, :whole), do: []

  defp unchanged_names(entry, {entity_type, fields}, rows, changed_fields) do
    %{"entity_id" => id, "new_data" => new_data} = entry

    case rows do
      %{^entity_type => %{^id => row}} ->
        for {name, field} <- fields,
            name not in changed_fields,
            not malformed_old_data?(entry, name),
            gives?(new_data[name], field, row),
            do: name

      _unreadable ->
        []
    end
  end
end
