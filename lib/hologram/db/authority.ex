defmodule Hologram.DB.Authority do
  @moduledoc false

  # How the writes the calling process is making got through access control. The oplog reads it and
  # stamps every effect written meanwhile with it, so each entry says why its write was let through:
  #
  #   * :rules - the access rules judged it, for the entry's actor, or for a visitor when it has none
  #   * :trust - server code in a session claimed trust
  #   * :outside_session - server code outside a session, with or without a trust claim
  #   * :creator_grant - a granted_to: :creator grant, whatever let the create itself through
  #   * :migration - a migration's write, which `Hologram.DB.Oplog.append_encoded/2` records without
  #     setting it here
  #   * :framework - Hologram's own bookkeeping, like a job's progress
  #
  # Process-local and not inherited, like the batch in `Hologram.WriteBatch.Ref` beside it.

  alias Hologram.Auth.Context

  @type t :: :creator_grant | :framework | :migration | :outside_session | :rules | :trust

  @key {__MODULE__, :authority}

  @doc """
  Returns the authority set for the calling process, or :framework when none is. A job's progress
  writes set none, so a path that forgets to set one is recorded as Hologram's own write, never as
  judged by the rules.
  """
  @spec get() :: t
  def get do
    Process.get(@key, :framework)
  end

  @doc """
  Returns the authority of a write with the given claim, made by the calling process. A trust claim
  is :trust in a session and :outside_session outside one, read from the calling process alone,
  since it may be resolved while a row is locked. Raises Hologram.MisuseError for no claim in a
  process started for a session's work that carries no session (see
  Hologram.Auth.Context.session?/0).
  """
  @spec resolve(:client | :trust | nil) :: t
  def resolve(:client), do: :rules

  def resolve(:trust) do
    if Context.in_session?(), do: :trust, else: :outside_session
  end

  def resolve(nil) do
    if Context.session?(), do: :rules, else: :outside_session
  end

  @doc """
  Runs the given function with the given authority set as the calling process' one and returns its
  result. The authority set before the call is restored afterwards, raised exceptions included, so
  nested calls compose.
  """
  @spec with_authority(t, (-> any)) :: any
  def with_authority(authority, fun) do
    previous_authority = Process.get(@key)
    Process.put(@key, authority)

    try do
      fun.()
    after
      restore(previous_authority)
    end
  end

  defp restore(nil), do: Process.delete(@key)

  defp restore(authority), do: Process.put(@key, authority)
end
