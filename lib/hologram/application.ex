defmodule Hologram.Application do
  @moduledoc false

  use Application

  alias Hologram.Auth.RoleGrant
  alias Hologram.Auth.SpawnMark
  alias Hologram.Entity.Model
  alias Hologram.Policy
  alias Hologram.Policy.Edges
  alias Hologram.Reflection
  alias Hologram.Runtime.ContentSecurityPolicy
  alias Hologram.Sync.Inverses
  alias Hologram.Sync.Lens
  alias Hologram.Sync.Rules
  alias Hologram.WriteBatch.Body

  @impl Application
  def start(_type, _args) do
    # Emptied also in a VM whose compile just filled them, so that the app always boots the same
    # way: the first read of the data model fills them again.
    RoleGrant.reset_resolution_cache()
    Model.reset_caches()
    Lens.reset_cache()
    Policy.reset_model_facts_cache()
    Edges.reset_index_cache()
    Rules.reset_cache()
    Inverses.reset_cache()

    # An earlier start in the same VM that ran a tracer leaves its handle behind, and with that
    # tracer gone every session would be refused. A start that runs a tracer puts a new one.
    SpawnMark.forget()

    # Before anything starts, so a policy no page could be served under fails the boot of the app
    # rather than its first request.
    if Hologram.enabled?() do
      ContentSecurityPolicy.validate_config!()
      validate_write_batch_limit!()
    end

    opts = [strategy: :one_for_one, name: Hologram.Supervisor]

    Hologram.env()
    |> children()
    |> Supervisor.start_link(opts)
  end

  defp children(:dev) do
    cond do
      not Hologram.enabled?() ->
        []

      # Live reload recompiles through Mix, so a dev build run without a Mix project, like a
      # release built as dev, runs without it.
      not Hologram.mix_project?() ->
        base_children()

      true ->
        # The task supervisor comes first: Hologram.LiveReload runs each live reload pass under
        # it, unlinked, so that a pass that fails is logged instead of taking the watcher down
        # with it.
        base_children() ++
          [{Task.Supervisor, name: Hologram.LiveReload.TaskSupervisor}, Hologram.LiveReload]
    end
  end

  defp children(_env) do
    if Hologram.enabled?() do
      base_children()
    else
      []
    end
  end

  defp base_children do
    # The database goes first - it must be running before anything that serves requests.
    database_children() ++
      [
        {Phoenix.PubSub, name: Hologram.PubSub},
        Hologram.Router.PageModuleResolver,
        Hologram.Assets.PathRegistry,
        Hologram.Assets.ManifestCache,
        Hologram.Assets.ChunkRegistry,
        Hologram.Assets.PageDigestRegistry,
        Hologram.Realtime.Handshake,
        Hologram.Realtime.SubscriptionRegistry,
        Hologram.Realtime.Tombstone,
        Hologram.Sync.PageTypes
      ]
  end

  # The database is activated by the data model: it starts exactly when the app declares
  # entity types, with no host-app ceremony. The database and the query cache start as a
  # restart-ordered unit - what the cache holds describes the model the database serves, so it
  # must repopulate whenever the database restarts.
  #
  # The spawn mark stays outside that unit: it holds the marks telling work a request moved to
  # another process from server code, and a restart storm in the unit would otherwise clear them
  # while those processes go on running.
  defp database_children do
    if Model.exists?() do
      [SpawnMark, Hologram.DB.Supervisor]
    else
      []
    end
  end

  # The build dir is Hologram's priv dir, which the code server can't place in an escript, say,
  # where no compile of the app wrote a record either.
  defp validate_write_batch_limit! do
    case :code.priv_dir(:hologram) do
      {:error, _reason} ->
        :ok

      priv_dir ->
        priv_dir
        |> to_string()
        |> Path.join(Reflection.max_write_batch_size_file_name())
        |> Body.validate_compiled_limit!()
    end
  end
end
