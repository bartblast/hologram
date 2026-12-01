defmodule Hologram.Test.Databases do
  @moduledoc false

  # Leases the databases of a test run to its tests, so that tests that commit run at the same time,
  # each on a database that starts empty. Nothing is made until the first lease. That one makes the
  # run's template database, with the app's schema, which the others are copies of. A copy is made
  # when a test asks for a database and none is free, up to a limit, and used again by later tests. A
  # later test run drops them all (see Hologram.Test.DatabaseBootstrap).
  #
  # Each lease is a process of its own (see Hologram.Test.Databases.Lease), which starts the unit on
  # the database, and stops it and empties the database at the end. This one makes and drops the
  # databases, one at a time, and decides who gets which.
  #
  # It starts Hologram.DB.Instance.Store, which has to outlive every unit.

  # Longer than the default, as it stops the leases and their units first.
  use GenServer, shutdown: 60_000

  require Logger

  alias Hologram.DB.Config
  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.DB.Mapper
  alias Hologram.Test.DatabaseBootstrap
  alias Hologram.Test.DatabaseBootstrap.Connection
  alias Hologram.Test.Databases.Lease

  # What a database takes of the server's connections: its unit's 4 of the pool, its 2 listeners and
  # its run lock connection, and the one that holds it.
  @connections_per_slot 8

  # However few connections the server has left, so that two leases at once always fit.
  @min_slots 2

  # What is left of the server's connections for what the tests connect by themselves.
  @spare_connections 10

  @doc """
  Leases a database to the calling process, its owner, and returns the instance of the unit running on
  it. The database is empty, and no other process is leased it until the owner's lease is released.
  Waits while none is free, as long as it takes, behind those that asked before. Raises when no
  database can be made or its unit can't be started.

  A test can have two leases when no other test takes two at that time. Tests that each have one and
  wait for a second one can wait for each other forever.

  A test registers `release/2` before it calls this, so that its lease ends however the test does.
  The calling process gets the instance's relay as its group leader (see
  `Hologram.DB.Instance.Relay`), through which what the test's processes print goes to the one it had.
  """
  @spec lease(GenServer.server()) :: Instance.t()
  def lease(server \\ __MODULE__) do
    case GenServer.call(server, {:lease, Process.group_leader()}, :infinity) do
      {:ok, instance} ->
        Process.group_leader(self(), Store.relay(instance.id))

        instance

      {:error, error} ->
        raise error
    end
  end

  @doc """
  Ends every lease of the given process, and its wait for one. Returns once their units have stopped.
  Their databases are emptied after that. Returns :ok also for a process that has none.

  For an `on_exit` callback, where the owner has ended and so have the processes the test supervisor
  started. With Wallaby running, the owner's browser sessions are waited for first.
  """
  @spec release(pid, GenServer.server()) :: :ok
  def release(owner, server \\ __MODULE__) do
    server
    |> GenServer.call({:release, owner}, :infinity)
    |> Enum.each(&Lease.release/1)
  end

  @doc """
  Starts the lessor.

  ## Options

    * `:database_opts` - the resolved database options, by default the configured ones
    * `:max_cases` - how many tests run at once, by default as ExUnit is configured
    * `:name` - the name the lessor is registered by, by default this module
    * `:owner_grace_ms` - how long after its owner has ended a lease is released when nothing else
      released it
    * `:run` - the databases of the run, by default those `Hologram.Test.DatabaseBootstrap` made
  """
  @spec start_link(keyword) :: GenServer.on_start()
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  # Trapping exits keeps it going when a connection to a database breaks, and has terminate/2 run when
  # its supervisor stops it.
  @impl GenServer
  def init(opts) do
    Process.flag(:trap_exit, true)

    case Store.start_link() do
      {:ok, store} ->
        {:ok,
         %{
           idle: [],
           leases: %{},
           max_slots: nil,
           next: 1,
           opts: opts,
           queue: :queue.new(),
           store: store,
           template?: false
         }}

      {:error, reason} ->
        {:stop, reason}
    end
  end

  @impl GenServer
  def handle_call({:lease, group_leader}, {owner, _tag} = from, state) do
    waiter = %{from: from, group_leader: group_leader, owner: owner}

    {:noreply, serve(%{state | queue: :queue.in(waiter, state.queue)})}
  end

  def handle_call({:release, owner}, _from, state) do
    {released, queue} =
      state.queue
      |> :queue.to_list()
      |> Enum.split_with(&(&1.owner == owner))

    for waiter <- released do
      error = RuntimeError.exception("the lease was released before it was given")
      GenServer.reply(waiter.from, {:error, error})
    end

    leases = for {lease, %{owner: ^owner}} <- state.leases, do: lease

    {:reply, leases, %{state | queue: :queue.from_list(queue)}}
  end

  @impl GenServer
  def handle_info({:EXIT, store, reason}, %{store: store} = state), do: {:stop, reason, state}

  # A lease that ended without reporting its database, or a connection that held a database no lease
  # has. One that holds a leased database is left to the lease, which can't empty it then.
  def handle_info({:EXIT, pid, reason}, state) do
    case Map.pop(state.leases, pid) do
      {nil, _leases} ->
        {broken, idle} = Enum.split_with(state.idle, &(&1.hold == pid))
        Enum.each(broken, &drop_slot(&1, state.opts))

        {:noreply, %{state | idle: idle}}

      {lease, leases} ->
        Store.end_lease(lease.instance)
        GenServer.reply(lease.from, {:error, error(:exit, reason)})
        drop_slot(lease.slot, state.opts)

        {:noreply, serve(%{state | leases: leases})}
    end
  end

  # The last word of a lease: its database, emptied or not. The connection that holds it may have broken
  # since, which no lease and no idle database was told of.
  def handle_info({:reset, pid, result}, state) do
    {%{slot: slot}, leases} = Map.pop!(state.leases, pid)

    case held(slot, result) do
      :ok ->
        {:noreply, serve(%{state | idle: [slot | state.idle], leases: leases})}

      {:error, error} ->
        Logger.warning(
          "Hologram: the test database #{slot.database} can't be used again, so it's dropped: " <>
            Exception.message(error)
        )

        drop_slot(slot, state.opts)

        {:noreply, serve(%{state | leases: leases})}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  # The leases first, since their units need the store.
  @impl GenServer
  def terminate(_reason, state) do
    for {lease, _entry} <- state.leases, do: stop(lease)
    for slot <- state.idle, do: stop(slot.hold)

    stop(state.store)
  end

  defp create_slot(maintenance_pid, state) do
    run = run(state.opts)

    database =
      DatabaseBootstrap.slot_database_name(run.database, run.run_id, state.next)

    hold =
      DatabaseBootstrap.create_slot!(
        maintenance_pid,
        database_opts(state.opts),
        database,
        template(run)
      )

    %{database: database, hold: hold}
  end

  defp create_template(_maintenance_pid, %{template?: true} = state), do: state

  defp create_template(maintenance_pid, state) do
    run = run(state.opts)

    DatabaseBootstrap.create_template!(
      maintenance_pid,
      database_opts(state.opts),
      template(run),
      run.run_database
    )

    %{state | template?: true}
  end

  defp database_opts(opts) do
    Keyword.get_lazy(opts, :database_opts, fn ->
      :hologram
      |> Application.get_env(:database, [])
      |> Config.resolve!(:test)
    end)
  end

  # Whether as many databases are leased as may be.
  defp full?(%{max_slots: nil}), do: false

  defp full?(state), do: map_size(state.leases) >= state.max_slots

  defp held(slot, :ok) do
    if Process.alive?(slot.hold) do
      :ok
    else
      {:error, RuntimeError.exception("the connection that holds it broke")}
    end
  end

  defp held(_slot, {:error, error}), do: {:error, error}

  # Left to a later run when it can't be dropped. FORCE, since a session may be what kept it from being
  # emptied.
  defp drop_slot(%{database: database, hold: hold}, opts) do
    stop(hold)

    with_maintenance_connection(opts, fn pid ->
      quoted_database = Mapper.quote_identifier(database)
      Connection.query!(pid, "DROP DATABASE IF EXISTS #{quoted_database} WITH (FORCE)")
    end)
  catch
    kind, reason ->
      Logger.warning(
        "Hologram: the test database #{database} couldn't be dropped: " <>
          Exception.format_banner(kind, reason)
      )
  end

  # What a lease raises in its owner.
  defp error(:error, reason), do: Exception.normalize(:error, reason)

  defp error(kind, reason) do
    kind
    |> Exception.format_banner(reason)
    |> RuntimeError.exception()
  end

  # As many databases as tests run at once, when the server's connections are enough for them.
  defp max_slots(maintenance_pid, opts) do
    statement = """
    SELECT current_setting('max_connections')::int
      - current_setting('superuser_reserved_connections')::int
      - coalesce(current_setting('reserved_connections', true), '0')::int
      - (
        SELECT count(*) FROM pg_catalog.pg_stat_activity
        WHERE "backend_type" = 'client backend'
          OR ("backend_type" IS NULL AND "usesysid" IS NOT NULL)
      )
    """

    %{rows: [[free]]} = Connection.query!(maintenance_pid, statement)

    by_connections = div(String.to_integer(free) - @spare_connections, @connections_per_slot)

    max_cases =
      Keyword.get_lazy(opts, :max_cases, fn -> ExUnit.configuration()[:max_cases] end)

    by_connections
    |> min(max_cases)
    |> max(@min_slots)
  end

  defp put_max_slots(maintenance_pid, %{max_slots: nil} = state) do
    %{state | max_slots: max_slots(maintenance_pid, state.opts)}
  end

  defp put_max_slots(_maintenance_pid, state), do: state

  defp run(opts) do
    opts[:run] || DatabaseBootstrap.run() ||
      raise "no database can be leased: the test run has none. An app with entities gets one from " <>
              "Hologram.Test.setup/0, called from its test helper"
  end

  # Gives those that wait what is free, in the order they asked. One that has ended is passed over.
  defp serve(state) do
    case :queue.out(state.queue) do
      {:empty, _queue} ->
        state

      {{:value, waiter}, queue} ->
        cond do
          not Process.alive?(waiter.owner) -> serve(%{state | queue: queue})
          full?(state) -> state
          true -> serve(waiter, queue, state)
        end
    end
  end

  defp serve(waiter, queue, %{idle: [slot | idle]} = state) do
    serve(start_lease(waiter, slot, %{state | idle: idle, queue: queue}))
  end

  defp serve(waiter, queue, %{idle: [], leases: leases} = state) do
    case take_new_slot(state) do
      {:ok, slot, new_state} ->
        serve(start_lease(waiter, slot, %{new_state | queue: queue}))

      {:error, error, new_state} ->
        if map_size(leases) >= @min_slots do
          # Enough tests run to go on with, so this one waits for their databases.
          Logger.warning(
            "Hologram: no more than #{map_size(leases)} test databases are used at once: " <>
              Exception.message(error)
          )

          %{new_state | max_slots: map_size(leases)}
        else
          GenServer.reply(waiter.from, {:error, error})

          serve(%{new_state | queue: queue})
        end
    end
  end

  defp start_lease(waiter, slot, state) do
    instance = Instance.new(slot.database)

    {:ok, pid} =
      Lease.start_link(
        from: waiter.from,
        group_leader: waiter.group_leader,
        hold: slot.hold,
        instance: instance,
        lessor: self(),
        owner: waiter.owner,
        owner_grace_ms: state.opts[:owner_grace_ms]
      )

    lease = %{from: waiter.from, instance: instance, owner: waiter.owner, slot: slot}

    %{state | leases: Map.put(state.leases, pid, lease)}
  end

  # Whatever it is may have ended by itself.
  defp stop(pid) do
    GenServer.stop(pid, :shutdown)
  catch
    :exit, _reason -> :ok
  end

  # A number is never used again, so a database that couldn't be dropped isn't in the way.
  defp take_new_slot(state) do
    with_maintenance_connection(state.opts, fn pid ->
      prepared = create_template(pid, put_max_slots(pid, state))
      next = %{prepared | next: prepared.next + 1}

      try do
        {:ok, create_slot(pid, prepared), next}
      catch
        kind, reason -> {:error, error(kind, reason), next}
      end
    end)
  catch
    kind, reason -> {:error, error(kind, reason), state}
  end

  defp template(run), do: DatabaseBootstrap.template_database_name(run.database, run.run_id)

  defp with_maintenance_connection(opts, fun) do
    connection_result =
      opts
      |> database_opts()
      |> DatabaseBootstrap.connection_opts("postgres")
      |> Connection.start()

    case connection_result do
      {:ok, pid} ->
        try do
          fun.(pid)
        after
          stop(pid)
        end

      {:error, error} ->
        raise error
    end
  end
end
