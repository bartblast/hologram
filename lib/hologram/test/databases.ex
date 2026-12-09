defmodule Hologram.Test.Databases do
  @moduledoc false

  # Leases the databases of a test run to its tests, so that they run at the same time. A test that
  # commits gets a database of its own, which starts empty. The other ones get a sandbox: a transaction
  # on a database they share, where nothing is ever committed.
  #
  # Nothing is made until the first lease. That one makes the run's template database, with the app's
  # schema, which the others are copies of. A copy is made when a test asks for a database and none is
  # free, up to a limit, and used again by later tests. A later test run drops them all (see
  # Hologram.Test.DatabaseBootstrap).
  #
  # Each lease of a database is a process of its own (see Hologram.Test.Databases.Lease), which starts
  # the unit on the database, and stops it and empties the database at the end. This one makes and
  # drops the databases, one at a time, and decides who gets which.
  #
  # The sandbox database and the pool to it are made when a test first asks for a sandbox. A sandbox is
  # a connection of the pool, owned by a process of its own (see Hologram.Test.SandboxOwner).
  #
  # It starts Hologram.DB.Instance.Store, which has to outlive every unit.

  # Not restarted, since the databases it made are there already. Shut down longer than by default, as
  # it stops the leases and their units first.
  use GenServer, restart: :temporary, shutdown: 60_000

  require Logger

  alias DBConnection.Ownership
  alias Hologram.DB
  alias Hologram.DB.Config
  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.DB.Mapper
  alias Hologram.DB.Protocol
  alias Hologram.Entity.Model
  alias Hologram.Realtime
  alias Hologram.Test.DatabaseBootstrap
  alias Hologram.Test.DatabaseBootstrap.Connection
  alias Hologram.Test.Databases.Lease
  alias Hologram.Test.SandboxOwner

  # How long the sandbox pool may still take to have a first connection once the try of another one has
  # failed, as it may be connecting then.
  @connect_grace_ms 5_000

  # What a database takes of the server's connections: its unit's 4 of the pool, its 2 listeners and
  # its run lock connection, and the one that holds it.
  @connections_per_slot 8

  # However few connections the server has left, so that two leases at once always fit.
  @min_slots 2

  # How long after its test has ended a sandbox is released when nothing else released it, as with the
  # lease of a database (see Hologram.Test.Databases.Lease).
  @owner_grace_ms 60_000

  # How long the sandbox pool may take to have a first connection before the connecting is looked into.
  # As long as the unit of a lease may take to have all of its own (see Hologram.Test.Databases.Lease).
  @ready_ms 30_000

  # What the sandbox pool sets its queue by, so that a test waits as long as the other ones take.
  @sandbox_queue_ms :timer.hours(24)

  # The sandbox pool gets one in so many of the connections the server has left.
  @sandbox_share 3

  # What is left of the server's connections for what the tests connect by themselves.
  @spare_connections 10

  @doc """
  Returns how many sandboxes and how many databases may be leased at once, when the server has the
  given number of connections left and the given number of tests run at once. Each has its part of the
  connections whether or not the other one is used.
  """
  @spec budget(integer, pos_integer) :: %{sandboxes: pos_integer, slots: pos_integer}
  def budget(free, max_cases) do
    usable = free - @spare_connections

    sandboxes =
      usable
      |> div(@sandbox_share)
      |> min(max_cases)
      |> max(1)

    slots =
      (usable - sandboxes)
      |> div(@connections_per_slot)
      |> min(max_cases)
      |> max(@min_slots)

    %{sandboxes: sandboxes, slots: slots}
  end

  @doc """
  Leases a database to the calling process, its owner, and returns the instance of the unit running on
  it. The database is empty, and no other process is leased it until the owner's lease is released.
  Waits while none is free, as long as it takes, behind those that asked before. Raises when the
  app declares no entities, when no database can be made and when its unit can't be started. The last
  two have it wait instead while two or more other databases are leased. For the last one only those
  whose units are ready count.

  A test can have two leases, of databases or sandboxes, when no other test takes two at that time.
  Tests that each have one and wait for a second one can wait for each other forever.

  A test registers `release/2` before it calls this, so that its lease ends however the test does.
  The calling process gets the instance's relay as its group leader (see
  `Hologram.DB.Instance.Relay`), through which what the test's processes print goes to the one it had.
  """
  @spec lease(GenServer.server()) :: Instance.t()
  def lease(server \\ __MODULE__) do
    request_lease(server, :lease)
  end

  @doc """
  Leases a sandbox to the calling process, its owner, and returns its instance: a connection to the
  run's sandbox database, in a transaction that is rolled back when the lease is released. Waits while
  none is free, as long as it takes. Raises when the app declares no entities, when the sandbox database
  can't be made and when none of its connections can be opened.

  As with `lease/1`, a test can have two leases only when no other test takes two, registers `release/2`
  before it calls this, and gets the instance's relay as its group leader.
  """
  @spec lease_sandbox(GenServer.server()) :: Instance.t()
  def lease_sandbox(server \\ __MODULE__) do
    request_lease(server, :lease_sandbox)
  end

  @doc """
  Ends every lease of the given process, and its wait for one. Returns once its units have stopped and
  its sandbox's connection was given back. The units' databases are emptied and the sandbox is rolled
  back after that. Returns :ok also for a process that has none.

  For an `on_exit` callback, where the owner has ended and so have the processes the test supervisor
  started. With Wallaby running, the owner's browser sessions are waited for first.
  """
  @spec release(pid, GenServer.server()) :: :ok
  def release(owner, server \\ __MODULE__) do
    {sandbox_owners, leases} = GenServer.call(server, {:release, owner}, :infinity)

    Enum.each(sandbox_owners, &SandboxOwner.await_released/1)
    Enum.each(leases, &Lease.release/1)
  end

  @doc """
  Starts the lessor.

  ## Options

    * `:connect_grace_ms` - how long the first sandbox still waits for a connection once the try of
      another one has failed, 5 seconds by default
    * `:database_opts` - the resolved database options, by default the configured ones
    * `:max_cases` - how many tests run at once, by default as ExUnit is configured
    * `:name` - the name the lessor is registered by, by default this module
    * `:owner_grace_ms` - how long after its owner has ended a lease is released when nothing else
      released it
    * `:ready_ms` - how long a lease of a database may wait for its unit's connections, and the first
      sandbox for one, before that counts as failed, 30 seconds by default
    * `:run` - the databases of the run, by default those `Hologram.Test.DatabaseBootstrap` made
  """
  @spec start_link(keyword) :: GenServer.on_start()
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  Starts the lessor under the given supervisor, with the options of `start_link/1`. From then on a
  process that belongs to no test is refused the data layer (see
  `Hologram.DB.Instance.current!/0`), unless the app declares no entities.

  The `:shared_test_database` setting, for Hologram's own test apps, has such a process use the run's
  database instead.
  """
  @spec start_under!(Supervisor.supervisor(), keyword) :: :ok
  def start_under!(supervisor, opts \\ []) do
    {:ok, _databases} = Supervisor.start_child(supervisor, {__MODULE__, opts})

    shared? = Application.get_env(:hologram, :shared_test_database, false) == true

    if Model.exists?() and not shared?, do: Store.refuse_unowned()

    :ok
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
           budget: nil,
           idle: [],
           leases: %{},
           next: 1,
           opts: opts,
           queue: :queue.new(),
           sandbox_connected?: false,
           sandbox_database: nil,
           sandbox_owners: MapSet.new(),
           sandbox_pool: nil,
           sandboxes: %{},
           store: store,
           template?: false
         }}

      {:error, reason} ->
        {:stop, reason}
    end
  end

  @impl GenServer
  def handle_call({:lease, group_leader}, {owner, _tag} = from, state) do
    number = System.unique_integer([:monotonic])
    waiter = %{from: from, group_leader: group_leader, number: number, owner: owner}

    {:noreply, serve(%{state | queue: :queue.in(waiter, state.queue)})}
  end

  def handle_call({:lease_sandbox, group_leader}, {owner, _tag} = from, state) do
    case start_sandbox_pool(state) do
      {:ok, new_state} ->
        {sandbox_owner, _ref} =
          new_state
          |> sandbox_pool_name()
          |> SandboxOwner.start()

        Process.monitor(owner)

        sandbox = %{from: from, group_leader: group_leader, instance: nil, owner: owner}

        {:noreply,
         put_sandbox_owner(
           sandbox_owner,
           put_in(new_state.sandboxes[sandbox_owner], sandbox)
         )}

      {:error, error, new_state} ->
        {:reply, {:error, error}, new_state}
    end
  end

  def handle_call({:release, owner}, _from, state) do
    {released, queue} =
      state.queue
      |> :queue.to_list()
      |> Enum.split_with(&(&1.owner == owner))

    for waiter <- released, do: refuse_released(waiter.from)

    leases = for {lease, %{waiter: %{owner: ^owner}}} <- state.leases, do: lease

    for {sandbox_owner, %{owner: ^owner} = sandbox} <- state.sandboxes do
      end_sandbox(sandbox_owner, sandbox)
    end

    # One that still waits for its connection isn't waited for.
    sandbox_owners =
      for {sandbox_owner, %{instance: %Instance{}, owner: ^owner}} <- state.sandboxes do
        sandbox_owner
      end

    new_state = %{
      state
      | leases: Enum.reduce(leases, state.leases, &put_in(&2[&1].released?, true)),
        queue: :queue.from_list(queue),
        sandboxes: Map.reject(state.sandboxes, fn {_pid, sandbox} -> sandbox.owner == owner end)
    }

    {:reply, {sandbox_owners, leases}, new_state}
  end

  # What keeps the pool from connecting is logged by its connections, so it's asked for with one more
  # for the tests that wait. When that one connects, the pool's own do too in a while. When it doesn't,
  # the pool may be connecting right then, with the connection that left none for this one, so a sandbox
  # may still say that it got it before that counts.
  @impl GenServer
  def handle_info(
        {:check_sandbox_pool, pool},
        %{sandbox_connected?: false, sandbox_pool: pool} = state
      ) do
    case connect_to_sandbox_database(state) do
      :ok ->
        {:noreply, check_sandbox_pool_later(state)}

      {:error, error} ->
        grace_ms = state.opts[:connect_grace_ms] || @connect_grace_ms
        Process.send_after(self(), {:sandbox_pool_failed, pool, error}, grace_ms)

        {:noreply, state}
    end
  end

  # A sandbox's owner that crashed. One that was released isn't known anymore.
  def handle_info({:DOWN, _ref, :process, pid, reason}, %{sandboxes: sandboxes} = state)
      when is_map_key(sandboxes, pid) do
    {sandbox, rest} = Map.pop!(sandboxes, pid)

    if sandbox.instance do
      Store.end_lease(sandbox.instance)
      Realtime.close_streams(sandbox.instance)
    else
      GenServer.reply(sandbox.from, {:error, error(:exit, reason)})
    end

    {:noreply, %{state | sandboxes: rest}}
  end

  # The test of a sandbox. Not released at once, as with the lease of a database, unless the test still
  # waited for it.
  def handle_info({:DOWN, _ref, :process, pid, _reason}, state) do
    grace_ms = state.opts[:owner_grace_ms] || @owner_grace_ms

    for {sandbox_owner, %{owner: ^pid} = sandbox} <- state.sandboxes do
      delay_ms = if sandbox.instance, do: grace_ms, else: 0

      Process.send_after(self(), {:sandbox_ended, sandbox_owner}, delay_ms)
    end

    {:noreply, state}
  end

  def handle_info({:EXIT, store, reason}, %{store: store} = state), do: {:stop, reason, state}

  # The next sandbox has it started again.
  def handle_info({:EXIT, pool, _reason}, %{sandbox_pool: pool} = state) do
    {:noreply, %{state | sandbox_pool: nil}}
  end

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
        Realtime.close_streams(lease.instance)

        # One whose unit failed has been told, or waits for another.
        if lease.status != :failed do
          GenServer.reply(lease.waiter.from, {:error, error(:exit, reason)})
        end

        drop_slot(lease.slot, state.opts)

        {:noreply, serve(%{state | leases: leases})}
    end
  end

  # The last word of a lease: its database, emptied or not. The connection that holds it may have broken
  # since, which no lease and no idle database was told of. One whose unit failed is the last to be used
  # again.
  def handle_info({:reset, pid, result}, state) do
    {%{slot: slot, status: status}, leases} = Map.pop!(state.leases, pid)

    case held(slot, result) do
      :ok ->
        idle =
          if status == :failed do
            Enum.concat(state.idle, [slot])
          else
            [slot | state.idle]
          end

        {:noreply, serve(%{state | idle: idle, leases: leases})}

      {:error, error} ->
        Logger.warning(
          "Hologram: the test database #{slot.database} can't be used again, so it's dropped: " <>
            Exception.message(error)
        )

        drop_slot(slot, state.opts)

        {:noreply, serve(%{state | leases: leases})}
    end
  end

  def handle_info({:sandbox_ended, sandbox_owner}, state) do
    {sandbox, sandboxes} = Map.pop(state.sandboxes, sandbox_owner)

    if sandbox, do: end_sandbox(sandbox_owner, sandbox)

    {:noreply, %{state | sandboxes: sandboxes}}
  end

  # The next sandbox has the pool started again.
  def handle_info(
        {:sandbox_pool_failed, pool, error},
        %{sandbox_connected?: false, sandbox_pool: pool} = state
      ) do
    # Those given are of an earlier pool.
    {waiting, given} =
      Map.split_with(state.sandboxes, fn {_pid, sandbox} -> is_nil(sandbox.instance) end)

    for {sandbox_owner, sandbox} <- waiting do
      Process.exit(sandbox_owner, :kill)
      GenServer.reply(sandbox.from, {:error, error})
    end

    stop(pool)

    {:noreply, %{state | sandbox_pool: nil, sandboxes: given}}
  end

  # A test that was released meanwhile has been told, and its sandbox's owner too.
  def handle_info({:sandbox_ready, sandbox_owner}, %{sandboxes: sandboxes} = state)
      when is_map_key(sandboxes, sandbox_owner) do
    sandbox = sandboxes[sandbox_owner]

    instance =
      Instance.new_sandbox(
        state.sandbox_database.database,
        sandbox_pool_name(state),
        sandbox_owner
      )

    Store.start_relay(instance, sandbox.group_leader)
    Store.put_owner(sandbox.owner, instance)
    GenServer.reply(sandbox.from, {:ok, instance})

    sandboxes = put_in(sandboxes[sandbox_owner].instance, instance)

    {:noreply, put_sandbox_connected(sandbox_owner, %{state | sandboxes: sandboxes})}
  end

  def handle_info({:sandbox_ready, sandbox_owner}, state) do
    {:noreply, put_sandbox_connected(sandbox_owner, state)}
  end

  # The unit of a lease that couldn't be started, as when the server has no connections left. The lease
  # still empties its database. The test waits for one of those that are ready, as the ones that start
  # can fail the same way. A test that was released meanwhile waits for nothing.
  def handle_info({:unit_failed, pid, error}, state) do
    %{released?: released?, waiter: waiter} = state.leases[pid]
    new_state = put_in(state.leases[pid].status, :failed)
    counts = Enum.frequencies_by(new_state.leases, fn {_pid, lease} -> lease.status end)
    ready = Map.get(counts, :ready, 0)

    if ready >= @min_slots and not released? do
      others = ready + Map.get(counts, :starting, 0)

      {:noreply, limit_slots(put_back(waiter, new_state), others, error)}
    else
      GenServer.reply(waiter.from, {:error, error})

      {:noreply, new_state}
    end
  end

  def handle_info({:unit_ready, pid}, state) do
    {:noreply, put_in(state.leases[pid].status, :ready)}
  end

  def handle_info(_message, state), do: {:noreply, state}

  # The leases first, since their units need the store, and the sandboxes need their pool.
  @impl GenServer
  def terminate(_reason, state) do
    for {sandbox_owner, sandbox} <- state.sandboxes do
      SandboxOwner.release(sandbox_owner)
      if sandbox.instance, do: SandboxOwner.await_released(sandbox_owner)
    end

    for {lease, _entry} <- state.leases, do: stop(lease)
    for slot <- state.idle, do: stop(slot.hold)
    if state.sandbox_pool, do: stop(state.sandbox_pool)
    if state.sandbox_database, do: stop(state.sandbox_database.hold)

    stop(state.store)
  end

  defp check_sandbox_pool_later(state) do
    ready_ms = state.opts[:ready_ms] || @ready_ms

    Process.send_after(self(), {:check_sandbox_pool, state.sandbox_pool}, ready_ms)

    state
  end

  # With the driver's timeouts, so that a server that doesn't answer is given up on.
  defp connect_to_sandbox_database(state) do
    connection_result =
      state
      |> sandbox_connection_opts()
      |> Connection.start()

    with {:ok, pid} <- connection_result, do: stop(pid)
  end

  # Makes a database as a copy of the template, which is made first when there is none, with the name
  # the function returns for the run.
  defp copy_template(state, name_fun) do
    with_maintenance_connection(state.opts, fn pid ->
      prepared = create_template(pid, put_budget(pid, state))

      try do
        database =
          state.opts
          |> run()
          |> name_fun.()

        {:ok, create_copy(pid, prepared, database), prepared}
      catch
        kind, reason -> {:error, error(kind, reason), prepared}
      end
    end)
  catch
    kind, reason -> {:error, error(kind, reason), state}
  end

  # A copy of the template, held by a connection to it.
  defp create_copy(maintenance_pid, state, database) do
    run = run(state.opts)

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

  # Marked ended before the rollback, since what its processes ask for after it is refused then. Its
  # streams are told to close before that, while they can still use it, and those that came meanwhile
  # after it. One that isn't given yet is taken back.
  defp end_sandbox(sandbox_owner, sandbox) do
    if sandbox.instance do
      Realtime.close_streams(sandbox.instance)
      Store.end_lease(sandbox.instance)
      Realtime.close_streams(sandbox.instance)
    else
      refuse_released(sandbox.from)
    end

    SandboxOwner.release(sandbox_owner)
  end

  # How many connections the server has left for the configured role. A superuser isn't held to its
  # role's limit. LEAST passes over a NULL.
  defp free_connections(maintenance_pid) do
    statement = """
    SELECT least(
      current_setting('max_connections')::int
        - current_setting('superuser_reserved_connections')::int
        - coalesce(current_setting('reserved_connections', true), '0')::int
        - (
          SELECT count(*) FROM pg_catalog.pg_stat_activity
          WHERE "backend_type" = 'client backend'
            OR ("backend_type" IS NULL AND "usesysid" IS NOT NULL)
        ),
      (
        SELECT "rolconnlimit" - (
          SELECT count(*) FROM pg_catalog.pg_stat_activity
          WHERE "backend_type" = 'client backend' AND "usesysid" = "r"."oid"
        )
        FROM pg_catalog.pg_roles AS "r"
        WHERE "rolname" = session_user AND "rolconnlimit" <> -1 AND NOT "rolsuper"
      )
    )
    """

    %{rows: [[free]]} = Connection.query!(maintenance_pid, statement)

    String.to_integer(free)
  end

  # Whether as many databases are leased as may be.
  defp full?(%{budget: nil}), do: false

  defp full?(state), do: map_size(state.leases) >= state.budget.slots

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

  # Fewer databases from now on, as enough tests run to go on with. Those that wait get the databases of
  # these, as far as they can be used again.
  defp limit_slots(state, slots, error) do
    Logger.warning(
      "Hologram: no more than #{slots} test databases are used at once: " <>
        Exception.message(error)
    )

    put_in(state.budget.slots, slots)
  end

  # Puts one that was served back among those that wait, before the ones that asked after it.
  defp put_back(waiter, state) do
    queue =
      [waiter | :queue.to_list(state.queue)]
      |> Enum.sort_by(& &1.number)
      |> :queue.from_list()

    %{state | queue: queue}
  end

  # Worked out once, by the first lease of either kind, so that neither counts the other's connections
  # as in use.
  defp put_budget(maintenance_pid, %{budget: nil} = state) do
    max_cases =
      Keyword.get_lazy(state.opts, :max_cases, fn -> ExUnit.configuration()[:max_cases] end)

    free = free_connections(maintenance_pid)

    %{state | budget: budget(free, max_cases)}
  end

  defp put_budget(_maintenance_pid, state), do: state

  # Only an owner that was started on this pool tells something about it. A late one of an earlier pool
  # would have this one never looked into.
  defp put_sandbox_connected(sandbox_owner, state) do
    if sandbox_owner in state.sandbox_owners do
      %{state | sandbox_connected?: true, sandbox_owners: MapSet.new()}
    else
      state
    end
  end

  # Needed only until the pool has its first connection.
  defp put_sandbox_owner(_sandbox_owner, %{sandbox_connected?: true} = state), do: state

  defp put_sandbox_owner(sandbox_owner, state) do
    %{state | sandbox_owners: MapSet.put(state.sandbox_owners, sandbox_owner)}
  end

  defp refuse_released(from) do
    error = RuntimeError.exception("the lease was released before it was given")

    GenServer.reply(from, {:error, error})
  end

  # Before anything connects, since an app without entities needs no server.
  defp request_lease(server, kind) do
    if not Model.exists?() do
      raise "there's no database to give the test, because the app has no entity types. Use " <>
              "the app's own test setup, like Ecto's sandbox"
    end

    if is_nil(GenServer.whereis(server)) do
      raise "no database can be leased: the process that leases them isn't running. " <>
              "Either the test helper doesn't call Hologram.Test.setup/0, which starts it, or " <>
              "it crashed, which its log tells"
    end

    case GenServer.call(server, {kind, Process.group_leader()}, :infinity) do
      {:ok, instance} ->
        Process.group_leader(self(), Store.relay(instance.id))

        instance

      {:error, error} ->
        raise error
    end
  end

  defp run(opts) do
    opts[:run] || DatabaseBootstrap.run() ||
      raise "no database can be leased: the test run has none. An app with entity types gets " <>
              "one from Hologram.Test.setup/0, called from its test helper"
  end

  defp sandbox_connection_opts(state) do
    state.opts
    |> database_opts()
    |> Config.postgrex_opts()
    |> Keyword.put(:database, state.sandbox_database.database)
  end

  defp sandbox_pool_name(state) do
    {:via, Registry, {Store.registry(), {state.sandbox_database.database, :sandbox_pool}}}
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
          limit_slots(new_state, map_size(leases), error)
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
        owner_grace_ms: state.opts[:owner_grace_ms],
        ready_ms: state.opts[:ready_ms]
      )

    lease = %{
      instance: instance,
      released?: false,
      slot: slot,
      status: :starting,
      waiter: waiter
    }

    %{state | leases: Map.put(state.leases, pid, lease)}
  end

  # The pool a run's sandboxes are connections of, on a database of its own. What goes wrong with its
  # connections is logged by them, while they go on trying.
  defp start_sandbox_pool(%{sandbox_database: nil} = state) do
    name_fun = &DatabaseBootstrap.sandbox_database_name(&1.database, &1.run_id)

    case copy_template(state, name_fun) do
      {:ok, database, new_state} ->
        start_sandbox_pool(%{new_state | sandbox_database: database})

      {:error, error, new_state} ->
        {:error, error, new_state}
    end
  end

  defp start_sandbox_pool(%{sandbox_pool: nil} = state) do
    {:ok, pool} =
      state
      |> sandbox_connection_opts()
      |> Keyword.merge(
        after_connect: {DB, :apply_session_settings, []},
        name: sandbox_pool_name(state),
        ownership_mode: :manual,
        pool: Ownership,
        pool_size: state.budget.sandboxes,
        queue_interval: @sandbox_queue_ms,
        queue_target: @sandbox_queue_ms
      )
      |> Protocol.start_link()

    new_state = %{
      state
      | sandbox_connected?: false,
        sandbox_owners: MapSet.new(),
        sandbox_pool: pool
    }

    {:ok, check_sandbox_pool_later(new_state)}
  end

  defp start_sandbox_pool(state), do: {:ok, state}

  # Whatever it is may have ended by itself.
  defp stop(pid) do
    GenServer.stop(pid, :shutdown)
  catch
    :exit, _reason -> :ok
  end

  # A number is never used again, so a database that couldn't be dropped isn't in the way.
  defp take_new_slot(state) do
    copy_template(%{state | next: state.next + 1}, fn run ->
      DatabaseBootstrap.slot_database_name(run.database, run.run_id, state.next)
    end)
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
