defmodule HologramSyncTests.QueryCacheWithoutChecks do
  @moduledoc false

  # The query cache of a build where no page checks permissions in the browser. Whether one does is
  # decided for the whole build, and this app's build has a page that does, so a test covers the
  # other kind by swapping what the server reads of the build at run time.
  #
  # It holds what this app's build would without its `can?`: role grants aren't synced, and every
  # other type still is, as a query of its own reads it. Two things stay those of the compiled
  # build: the page types, which only order the fill, and the JavaScript bundle, which the simulated
  # clients never run.

  @behaviour Hologram.DB.QueryCache

  import ExUnit.Callbacks, only: [on_exit: 1]

  alias Hologram.Auth.RoleGrant
  alias Hologram.DB.QueryCache

  @impl QueryCache
  def dump_path, do: QueryCache.dump_path()

  @impl QueryCache
  def persistent_term_key, do: __MODULE__

  @doc """
  Makes the server read this query cache until the calling test exits.
  """
  @spec install() :: :ok
  def install do
    data =
      QueryCache.persistent_term_key()
      |> :persistent_term.get()
      |> Map.put(:permission_checking?, false)
      |> Map.update!(:synced_types, &List.delete(&1, RoleGrant))

    # Put before the switch and erased after it, so a session still running finds one either way.
    :persistent_term.put(persistent_term_key(), data)
    Application.put_env(:hologram, :query_cache_impl, __MODULE__)

    on_exit(fn ->
      Application.delete_env(:hologram, :query_cache_impl)
      :persistent_term.erase(persistent_term_key())
    end)

    :ok
  end
end
