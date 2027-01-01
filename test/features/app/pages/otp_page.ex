defmodule HologramFeatureTests.OtpPage do
  use Hologram.Page

  alias HologramFeatureTests.CounterServerFixture

  route "/otp"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="use_agent"> Use agent </button>
      <button $click="use_gen_server"> Use GenServer </button>
      <button $click="use_global_lock"> Use global lock </button>
      <button $click="use_global_name"> Use global name </button>
      <button $click="use_name_server"> Use name server </button>
      <button $click="use_supervisor"> Use supervisor </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:use_agent, _params, component) do
    {:ok, pid} = Agent.start_link(fn -> [1] end)

    initial_items = Agent.get(pid, & &1)
    update_result = Agent.update(pid, &[2 | &1])
    items = Agent.get(pid, & &1)
    stop_result = Agent.stop(pid)

    put_state(
      component,
      :result,
      {initial_items, update_result, items, stop_result, Process.alive?(pid)}
    )
  end

  def action(:use_gen_server, _params, component) do
    {:ok, pid} = CounterServerFixture.start_link(count: 1)

    initial_count = GenServer.call(pid, :count)
    cast_result = GenServer.cast(pid, {:add, 2})
    count = GenServer.call(pid, :count)
    stop_result = GenServer.stop(pid)

    put_state(
      component,
      :result,
      {initial_count, cast_result, count, stop_result, Process.alive?(pid)}
    )
  end

  # The holder sends :holder_done while it still has the lock, so the last function finds the message
  # only when it ran after the holder left.
  def action(:use_global_lock, _params, component) do
    action_pid = self()
    lock_id = {"counter", action_pid}

    holder_pid =
      spawn_link(fn ->
        :global.trans({"counter", self()}, fn ->
          send(action_pid, :holder_in)

          receive do
            :leave -> :ok
          end

          Process.sleep(100)
          send(action_pid, :holder_done)
        end)
      end)

    receive do
      :holder_in -> :ok
    end

    result_while_held = :global.trans(lock_id, fn -> :not_aborted end, [node()], 0)
    send(holder_pid, :leave)

    ran_after_holder? =
      :global.trans(lock_id, fn ->
        receive do
          :holder_done -> true
        after
          0 -> false
        end
      end)

    put_state(component, :result, {result_while_held, ran_after_holder?})
  end

  def action(:use_global_name, _params, component) do
    name = {:global, "counter"}
    {:ok, pid} = CounterServerFixture.start_link(count: 1, name: name)

    cast_result = GenServer.cast(name, {:add, 2})
    count = GenServer.call(name, :count)
    registered? = :global.whereis_name("counter") == pid
    stop_result = GenServer.stop(name)

    put_state(
      component,
      :result,
      {cast_result, count, registered?, stop_result, :global.whereis_name("counter")}
    )
  end

  def action(:use_name_server, _params, component) do
    sync_result = :global.sync()
    disconnect_result = :global.disconnect()
    info = GenServer.call(:global_name_server, :info)

    put_state(component, :result, {sync_result, disconnect_result, info})
  end

  # The supervisor gets the exit signal of the killed child before the action gets the DOWN message, so
  # it has restarted the child by the time it answers the action's call.
  def action(:use_supervisor, _params, component) do
    children = [{CounterServerFixture, count: 1, name: CounterServerFixture}]
    {:ok, supervisor} = Supervisor.start_link(children, strategy: :one_for_one)

    first_pid = Process.whereis(CounterServerFixture)
    GenServer.cast(first_pid, {:add, 2})
    first_count = GenServer.call(first_pid, :count)

    ref = Process.monitor(first_pid)
    Process.exit(first_pid, :kill)

    receive do
      {:DOWN, ^ref, :process, ^first_pid, :killed} -> :ok
    end

    [{CounterServerFixture, second_pid, :worker, [CounterServerFixture]}] =
      Supervisor.which_children(supervisor)

    second_count = GenServer.call(CounterServerFixture, :count)
    stop_result = Supervisor.stop(supervisor)

    put_state(
      component,
      :result,
      {first_count, second_count, first_pid == second_pid, stop_result,
       Process.alive?(second_pid)}
    )
  end
end
