defmodule HologramFeatureTests.Components.ComponentProcesses.Component1 do
  use Hologram.Component

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  alias HologramFeatureTests.CounterServerFixture

  @table :component_processes_table

  state :pid, :any
  state :result, :any

  def init(_props, component, _server) do
    put_state(component, pid: nil, result: nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button id="{@cid}_compare_pids" $click="compare_pids"> Compare PIDs </button>
      <button id="{@cid}_crash" $click="crash"> Crash </button>
      <button id="{@cid}_find_server" $click="find_server"> Find server </button>
      <button id="{@cid}_receive_message" $click="receive_message"> Receive message </button>
      <button id="{@cid}_save_pid" $click="save_pid"> Save PID </button>
      <button id="{@cid}_send_late_message" $click="send_late_message"> Send late message </button>
      <button id="{@cid}_start_server" $click="start_server"> Start server </button>
      <button id="{@cid}_use_server" $click="use_server"> Use server </button>
    </p>
    <p>
      Result: <strong id="{@cid}_result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  # Whether the process of the saved PID is alive, and whether this action runs in it.
  def action(:compare_pids, _params, component) do
    pid = component.state.pid

    put_state(component, :result, {Process.alive?(pid), pid == self()})
  end

  def action(:crash, _params, _component) do
    raise "my crash"
  end

  def action(:find_server, _params, component) do
    put_state(component, :result, find_server())
  end

  def action(:receive_message, _params, component) do
    result =
      receive do
        message -> {:received, message}
      after
        0 -> :no_message
      end

    put_state(component, :result, result)
  end

  def action(:save_pid, _params, component) do
    put_state(component, pid: self(), result: self())
  end

  # The message comes once the action has ended.
  def action(:send_late_message, _params, component) do
    Process.send_after(self(), :my_message, 50)

    put_state(component, :result, :action_ended)
  end

  # The supervisor is linked to the component's process, which owns the table too, so both go when it
  # ends.
  def action(:start_server, _params, component) do
    children = [{CounterServerFixture, count: 1, name: CounterServerFixture}]
    {:ok, _supervisor} = Supervisor.start_link(children, strategy: :one_for_one)

    :ets.new(@table, [:named_table])
    :ets.insert(@table, {:my_key, "my value"})

    put_state(component, :result, :started)
  end

  # Only the owner of the table can write to it.
  def action(:use_server, _params, component) do
    GenServer.cast(CounterServerFixture, {:add, 2})
    count = GenServer.call(CounterServerFixture, :count)
    :ets.insert(@table, {:my_key, count})

    put_state(component, :result, {count, :ets.lookup(@table, :my_key)})
  end

  # Public, so that the component that takes this one's cid can look for them, too.
  def find_server do
    {Process.whereis(CounterServerFixture), :ets.whereis(@table)}
  end
end
