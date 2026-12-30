defmodule Hologram.WriteBatch.Translation.BatchRows do
  @moduledoc false

  # The rows a batch writes, as its writes spell them at one step of the walk, each by the lives the
  # batch gives it: one begins with the create making the row, or with the first write of a row at
  # rest, and ends with the delete taking it. A row made again under its id begins another. A cancel
  # of a job is left out of them.

  # What tells a write from the others: the index it had in the batch as it arrived, or for one that
  # makes the row a create backfill made, the key of the write whose row it was made for, the
  # relationship, and which of the rows made for that one under that relationship's name it is. The
  # update of another row a moved value became has the key of the write it was in, and the label and id
  # of that row.
  @type key ::
          non_neg_integer
          | {:made, key, String.t(), non_neg_integer}
          | {:moved, key, String.t(), String.t()}

  # A write of a row, its key, and the fields it has whose values can't be known.
  @type change :: {map, key, MapSet.t()}

  @type life :: %{base: :created | :rest, changes: list(change), gone: boolean}

  @type t :: %{{String.t(), String.t()} => list(life)}

  @doc """
  Returns the rows the given writes write, by type label and id, each with its lives, the last one
  first. The function gives the fields of a write whose values can't be known.
  """
  @spec new(list({any, key}), ({any, key} -> MapSet.t())) :: t
  def new(writes, unreadable) do
    writes
    |> Enum.reduce(%{}, fn {entry, index} = write, acc ->
      case entry do
        %{"op" => op, "entity_type" => label, "entity_id" => id}
        when is_binary(label) and is_binary(id) ->
          lives = Map.get(acc, {label, id}, [])

          Map.put(acc, {label, id}, put_change(lives, op, {entry, index, unreadable.(write)}))

        _malformed ->
          acc
      end
    end)
    |> Map.new(fn {row, lives} ->
      {row, Enum.map(lives, &%{&1 | changes: Enum.reverse(&1.changes)})}
    end)
  end

  @doc """
  Returns the value the last write of the given life setting the given field sets it to, or `:error`
  when none does.
  """
  @spec fetch_set(life, String.t()) :: {:ok, any} | :error
  def fetch_set(life, field) do
    Enum.reduce(life.changes, :error, fn
      {%{"new_data" => %{^field => value}}, _key, _unreadable}, _earlier -> {:ok, value}
      _change, earlier -> earlier
    end)
  end

  @doc """
  Returns the last life of the given row, an untouched row at rest when the batch doesn't write it.
  """
  @spec last(t, String.t(), any) :: life
  def last(rows, label, id) do
    rows
    |> Map.get({label, id}, [])
    |> List.first(untouched())
  end

  @doc """
  Returns the life of the given row the change with the given key belongs to, or an untouched row at
  rest when there is none. A delete ends a life and is no change of it, so its key finds none.
  """
  @spec of_write(t, String.t(), any, key) :: life
  def of_write(rows, label, id, index) do
    rows
    |> Map.get({label, id}, [])
    |> Enum.find(untouched(), fn life ->
      Enum.any?(life.changes, fn {_entry, change_index, _unreadable} -> change_index == index end)
    end)
  end

  @doc """
  Returns the last lives of the given type's rows, by id.
  """
  @spec of_type(t, String.t()) :: list({String.t(), life})
  def of_type(rows, label) do
    for {{^label, id}, [life | _earlier]} <- rows, do: {id, life}
  end

  @doc """
  Returns the given rows without the given fields, held by the key of the write they're taken from: a create is
  left with nil for one, an update without it, and a link with its relationship among them is no change of its row.
  A value an update sent back unchanged is taken out when its field is among them as an unchanged one.
  """
  @spec without(t, %{key => MapSet.t(String.t() | {:links | :unchanged, String.t()})}) :: t
  def without(rows, fields_by_key) when fields_by_key == %{}, do: rows

  def without(rows, fields_by_key) do
    Map.new(rows, fn {row, lives} -> {row, Enum.map(lives, &life_without(&1, fields_by_key))} end)
  end

  defp life_without(life, fields_by_key) do
    changes =
      for {entry, key, unreadable} <- life.changes,
          fields = Map.get(fields_by_key, key, MapSet.new()),
          {:links, entry["relationship"]} not in fields,
          left = entry_without(entry, fields),
          do: {unchanged_without(left, fields), key, unreadable}

    %{life | changes: changes}
  end

  defp entry_without(%{"new_data" => %{} = new_data} = entry, fields) do
    {taken, left} = Map.split(new_data, MapSet.to_list(fields))

    if entry["op"] == "create",
      do: %{
        entry
        | "new_data" => Map.merge(left, Map.new(taken, fn {name, _value} -> {name, nil} end))
      },
      else: %{entry | "new_data" => left}
  end

  defp entry_without(entry, _fields), do: entry

  defp unchanged_without(%{unchanged: values} = entry, fields),
    do: %{
      entry
      | unchanged: Map.reject(values, fn {name, _value} -> {:unchanged, name} in fields end)
    }

  defp unchanged_without(entry, _fields), do: entry

  defp untouched, do: %{base: :rest, changes: [], gone: false}

  # A cancel carries no value, and one of a row gone already is applied as nothing, so it is no change
  # of a life and begins none. A fill reading the status or the end time of a job the batch cancels
  # therefore gets them as they were before the cancel.
  defp put_change(lives, "cancel", _change), do: lives

  defp put_change(lives, "create", change) do
    [%{base: :created, changes: [change], gone: false} | lives]
  end

  defp put_change([%{gone: false} = life | earlier], "delete", _change) do
    [%{life | gone: true} | earlier]
  end

  defp put_change(lives, "delete", _change), do: [%{untouched() | gone: true} | lives]

  defp put_change([%{gone: false} = life | earlier], _op, change) do
    [%{life | changes: [change | life.changes]} | earlier]
  end

  # A write of a row gone already refuses the batch when it's applied.
  defp put_change(lives, _op, change), do: [%{untouched() | changes: [change]} | lives]
end
