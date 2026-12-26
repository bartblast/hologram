defmodule Hologram.Realtime.RemovalNotes do
  @moduledoc false

  # The subscriptions the page request or command running in the calling process removed itself, with
  # the time of each removal. A handler's own removal doesn't count against a subscribe after it, and
  # only the notes can tell it from one made elsewhere meanwhile.
  #
  # Process-local and not inherited: a removal made in a process the handler spawned has no order
  # relative to the subscribe, so it isn't noted.

  @key {__MODULE__, :notes}

  @doc """
  Returns the noted removals of the given subscription key, under any identity: the time in
  milliseconds of the newest one per noted key (see `put/2`).
  """
  @spec get({atom | tuple, String.t()}) :: %{tuple => integer}
  def get({channel, cid}) do
    @key
    |> Process.get(%{})
    |> Map.filter(fn {key, _removed_at} ->
      match?({_identity, ^channel, ^cid}, key) or match?({_identity, ^channel}, key)
    end)
  end

  @doc """
  Notes a removal made at the given time in milliseconds. The key is `{identity, channel, cid}`, or
  `{identity, channel}` for a removal from the whole channel. Does nothing in a process that never
  ran a page request or a command.
  """
  @spec put(tuple, integer) :: :ok
  def put(key, removed_at) do
    if notes = Process.get(@key) do
      Process.put(@key, Map.put(notes, key, removed_at))
    end

    :ok
  end

  @doc """
  Starts the notes of a page request or a command. Drops the ones of the request before it, since a
  connection's process can serve several.
  """
  @spec start() :: :ok
  def start do
    Process.put(@key, %{})
    :ok
  end
end
