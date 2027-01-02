defmodule HologramFeatureTests.WorkerProcesses.Page1 do
  use Hologram.Page
  use Hologram.JS

  alias Hologram.UI.Link
  alias HologramFeatureTests.WorkerProcesses.Page2

  route "/worker-processes/1"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="start_process"> Start process </button>
      <Link to={Page2}>Page 2 link</Link>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  # The test puts the runtime's class with the slots into the global. Page 2 gets the PID from the
  # persistent term.
  def action(:start_process, _params, component) do
    JS.set(:workerProcessesTestThreads, :nextSpawnSlot, 1)
    pid = spawn(fn -> Process.sleep(:infinity) end)

    put_state(component, :result, :persistent_term.put(:worker_processes_pid, pid))
  end
end
