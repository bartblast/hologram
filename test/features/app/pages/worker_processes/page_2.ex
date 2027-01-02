defmodule HologramFeatureTests.WorkerProcesses.Page2 do
  use Hologram.Page

  route "/worker-processes/2"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="read_process_info"> Read process info </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  # Page 1 must not call Process.info/2, also not indirectly.
  def action(:read_process_info, _params, component) do
    info =
      :worker_processes_pid
      |> :persistent_term.get()
      |> Process.info([:status, :trap_exit])

    put_state(component, :result, info)
  end
end
