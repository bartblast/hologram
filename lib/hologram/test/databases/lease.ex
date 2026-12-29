defmodule Hologram.Test.Databases.Lease do
  @moduledoc false

  # One lease of a test database (see Hologram.Test.Databases), from the start of the unit on it to the
  # database being empty again. Its lessor, linked to it, learns from it whether the database was
  # emptied, as the last thing it does, and before that whether the unit could be started.

  use GenServer

  require Logger

  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.DB.Listener
  alias Hologram.DB.Oplog
  alias Hologram.Realtime
  alias Hologram.Sync.Sessions
  alias Hologram.Test.BrowserSession
  alias Hologram.Test.DatabaseBootstrap

  # How long the streams may take to end once told to. One that still runs then is ended by what it
  # reads next.
  @cut_ms 2_000

  # An owner that is a test has its release called once its on_exit callbacks run, which is after it has
  # ended. As long as those may take.
  @owner_grace_ms 60_000

  @poll_ms 5

  # How long the unit may take to have all of its connections, unless told otherwise.
  @ready_ms 30_000

  @doc """
  Ends the lease. Returns once its unit has stopped, also when that was done already.
  """
  @spec release(pid) :: :ok
  def release(lease) do
    GenServer.call(lease, :release, :infinity)
  catch
    :exit, _reason -> :ok
  end

  @doc """
  Starts the lease, whose owner is told the instance once its unit is ready, after the lessor was sent
  `{:unit_ready, lease}`. When it can't be started, the lessor is sent `{:unit_failed, lease, error}`,
  and the owner is left to it.

  ## Options

    * `:from` - the owner's call to the lessor
    * `:group_leader` - what the unit's processes print through
    * `:hold` - the connection that holds the database
    * `:instance` - the instance to run on the database
    * `:lessor` - the process to tell whether the database was emptied
    * `:owner` - the process the database is leased to
    * `:owner_grace_ms` - how long after its owner has ended the lease is released when nothing else
      released it, 60 seconds by default
    * `:ready_ms` - how long the unit may take to have all of its connections, 30 seconds by default
  """
  @spec start_link(keyword) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  # The unit is linked to this process, so trapping exits has it stopped when the lessor stops.
  @impl GenServer
  def init(opts) do
    Process.flag(:trap_exit, true)
    Process.monitor(opts[:owner])

    state =
      opts
      |> Map.new()
      |> Map.put(:ready_ms, opts[:ready_ms] || @ready_ms)
      |> Map.put(:unit, nil)

    {:ok, state, {:continue, :start}}
  end

  @impl GenServer
  def handle_call(:release, _from, state) do
    {:reply, :ok, end_lease(state), {:continue, :reset}}
  end

  @impl GenServer
  def handle_continue(:reset, state) do
    send(state.lessor, {:reset, self(), reset(state.hold)})

    {:stop, :normal, state}
  end

  # The relay is there before the unit, which takes it as it starts.
  def handle_continue(:start, %{instance: instance} = state) do
    Store.start_relay(instance, state.group_leader)

    # For what looks an instance up here, when the lease ends.
    Instance.put_current(instance)

    case start_unit(instance, state.ready_ms) do
      {:ok, unit} ->
        Store.put_owner(state.owner, instance)
        send(state.lessor, {:unit_ready, self()})
        GenServer.reply(state.from, {:ok, instance})

        {:noreply, %{state | unit: unit}}

      {:error, error} ->
        Store.end_lease(instance)
        send(state.lessor, {:unit_failed, self(), error})

        {:noreply, state, {:continue, :reset}}
    end
  end

  # Not released at once: the owner's on_exit callbacks and the processes the test supervisor stops
  # then may still use the database.
  @impl GenServer
  def handle_info({:DOWN, _ref, :process, owner, _reason}, %{owner: owner} = state) do
    Process.send_after(self(), :owner_ended, state.owner_grace_ms || @owner_grace_ms)

    {:noreply, state}
  end

  def handle_info(:owner_ended, state) do
    {:noreply, end_lease(state), {:continue, :reset}}
  end

  # Said here, since all the test sees is that the processes of the unit aren't there.
  def handle_info({:EXIT, unit, reason}, %{unit: unit} = state) do
    Logger.error(
      "Hologram: what runs on the test database #{state.instance.database} stopped: " <>
        Exception.format_exit(reason)
    )

    {:noreply, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  @impl GenServer
  def terminate(_reason, %{unit: nil}), do: :ok

  def terminate(_reason, state) do
    Store.put_ending(state.instance)

    try do
      cut_streams(state.instance)
    after
      stop_unit(state.unit)
      Store.end_lease(state.instance)
    end
  end

  defp await_browser_ended(owner) do
    if GenServer.whereis(Wallaby.SessionStore), do: BrowserSession.await_teardown(owner)
  end

  # Past their connecting, the unit's connections can be stopped without a word, and a write is heard by
  # its dispatcher and its worker at once. Those two answer once they have started listening.
  defp await_ready(instance, ready_ms) do
    for {role, notifications} <- [
          {instance.dispatcher, instance.sync_notifications},
          {instance.worker, instance.job_notifications}
        ] do
      :sys.get_state(role, ready_ms)

      poll_until(fn ->
        match?({:ok, _ref}, Listener.listen(notifications, Oplog.channel()))
      end)
    end

    poll_until(fn ->
      [%{ready_conn_count: count}] = DBConnection.get_connection_metrics(instance.pool)

      count == Instance.Supervisor.pool_size()
    end)
  end

  # A stream that syncs ends with its session, any other one by being told to.
  defp cut_streams(instance) do
    deadline = System.monotonic_time(:millisecond) + @cut_ms

    Realtime.close_streams(instance)
    if Process.whereis(instance.sessions), do: Sessions.cut_all({:shutdown, :lease_ended})

    poll_until(fn ->
      no_streams?(instance) or System.monotonic_time(:millisecond) > deadline
    end)
  end

  # The sharing first, so no process that has no instance gets this one meanwhile. The streams before
  # the unit they read through, and the end of the lease after it, since the unit's own processes are
  # refused once it has ended. A stream that came between is told again. The lease is marked as ending
  # before its streams are looked for, so one that isn't found yet sees the mark.
  defp end_lease(%{instance: instance} = state) do
    Store.unshare(instance)

    try do
      await_browser_ended(state.owner)
      Store.put_ending(instance)
      cut_streams(instance)
    after
      # Not marked yet when waiting for the browser failed.
      Store.put_ending(instance)
      stop_unit(state.unit)
      Store.end_lease(instance)
      Realtime.close_streams(instance)
    end

    %{state | unit: nil}
  end

  defp no_streams?(instance) do
    streams =
      if Process.whereis(Hologram.PubSub) do
        Registry.lookup(Hologram.PubSub, Realtime.streams_topic(instance))
      else
        []
      end

    sessions = if Process.whereis(instance.sessions), do: Sessions.list(), else: []

    streams == [] and sessions == []
  end

  defp poll_until(fun) do
    unless fun.() do
      Process.sleep(@poll_ms)
      poll_until(fun)
    end
  end

  defp reset(hold) do
    DatabaseBootstrap.empty_slot!(hold)
  rescue
    error -> {:error, error}
  catch
    :exit, reason -> {:error, %RuntimeError{message: Exception.format_exit(reason)}}
  end

  # What waits for the unit is a process of its own, so that its listens end with it.
  defp start_unit(instance, ready_ms) do
    case Instance.Supervisor.start_link(instance: instance) do
      {:ok, unit} ->
        waiting = Task.async(fn -> await_ready(instance, ready_ms) end)

        case Task.yield(waiting, ready_ms) || Task.shutdown(waiting, :brutal_kill) do
          {:ok, _result} ->
            {:ok, unit}

          other ->
            stop_unit(unit)

            {:error, start_error(instance, ready_ms, other)}
        end

      {:error, reason} ->
        {:error, start_error(instance, ready_ms, {:exit, reason})}
    end
  end

  defp start_error(instance, ready_ms, nil) do
    RuntimeError.exception(
      "the test database #{instance.database} wasn't connected to within #{ready_ms} ms"
    )
  end

  defp start_error(instance, _ready_ms, {:exit, reason}) do
    RuntimeError.exception(
      "the test database #{instance.database} couldn't be used: " <> Exception.format_exit(reason)
    )
  end

  # One that crashed has ended by itself.
  defp stop_unit(nil), do: :ok

  defp stop_unit(unit) do
    Supervisor.stop(unit, :shutdown)
  catch
    :exit, _reason -> :ok
  end
end
