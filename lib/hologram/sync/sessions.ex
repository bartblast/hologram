defmodule Hologram.Sync.Sessions do
  @moduledoc false

  # The sync sessions of the calling process's instance (see `Hologram.DB.Instance`), which on a
  # node with no other instance are every session on it, each with the user it serves and what its
  # tab's values are read from - what every batch of changes is judged for. A session joins when it
  # starts and leaves by dying, so the list needs no bookkeeping of its own: a session that crashes
  # takes its entry with it.
  #
  # Keyed by the session's own process rather than all under one key: a registry clears a process's
  # entries by its key, and one key shared by every session makes each exit scan all of them - tens
  # of thousands of sessions leaving at once, as on a deploy, take seconds to be cleared.
  #
  # Registering links the session to the registry, so the registry being replaced - a restart of
  # the sync unit - stops every session in it that doesn't trap exits (see
  # `Hologram.Sync.Supervisor`).

  alias Hologram.Auth
  alias Hologram.DB.Instance
  alias Hologram.Policy.Edges

  @typedoc """
  What a tab built against an older data model is given values read from: the digest of the current
  model its lens leads to, and the related rows the values are computed from (see
  `Hologram.Sync.Lens.related_paths/1`). It's nil for a tab given no such value, and for a current
  one: a change of a row is all either has to hear of.
  """
  @type reads :: {String.t(), %{module => Edges.paths()}} | nil

  @doc """
  Returns the child spec of the registry the sessions are kept in, named `:name`, the default
  instance's name unless given.
  """
  @spec child_spec(keyword) :: Supervisor.child_spec()
  def child_spec(opts) do
    name = Keyword.get_lazy(opts, :name, fn -> Instance.default().sessions end)

    Registry.child_spec(keys: :unique, name: name)
  end

  @doc """
  Cuts every session of the calling process's instance on this node with the given reason. Each one
  stops once it has read what was queued ahead of the cut, and its client comes back through the
  doors. A reason other than `:normal` or `{:shutdown, term}` is stopped with as
  `{:shutdown, reason}`, since a cut is on purpose.
  """
  @spec cut_all(term) :: :ok
  def cut_all(reason) do
    Enum.each(list(), fn {session, _user_id, _reads} -> send(session, {:cut, reason}) end)
  end

  @doc """
  Returns every session of the calling process's instance on this node, each with the user it
  serves and what its tab's values are read from. The user is an id in the spelling Hologram
  generates, or nil for an anonymous one - and for a user id in any other spelling, which names no
  user entity (see `Hologram.Auth.canonical_id/1`).
  """
  @spec list() :: list({pid, String.t() | nil, reads})
  def list do
    Registry.select(registry(), [{{:"$1", :_, {:"$2", :"$3"}}, [], [{{:"$1", :"$2", :"$3"}}]}])
  end

  @doc """
  Adds the calling process to the sessions of its instance on this node, serving the given user -
  nil for an anonymous one - with what its tab's values are read from. A process registers once: a
  second registration raises, since it would have every batch judged and sent to it twice.
  """
  @spec register(any, reads) :: :ok
  def register(user_id, reads \\ nil) do
    {:ok, _owner} = Registry.register(registry(), self(), {Auth.canonical_id(user_id), reads})

    :ok
  end

  @doc """
  Returns the name of the registry the sessions of the calling process's instance are kept in.
  """
  @spec registry() :: atom
  def registry, do: Instance.current!().sessions
end
