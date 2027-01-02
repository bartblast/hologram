defmodule HologramFeatureTests.WorkerProcesses.OldCodePage do
  use Hologram.Page
  use Hologram.JS

  @module :worker_processes_old_code

  route "/worker-processes/old-code"

  layout HologramFeatureTests.Components.DefaultLayout

  state :beam, :any
  state :result, :any

  def init(_params, component, _server) do
    put_state(component, beam: compile_module(), result: nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="check_old_code"> Check old code </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  # Only worker 1 loads the module, so only its code table can tell that the process runs old code.
  def action(:check_old_code, _params, component) do
    owner = self()
    beam = component.state.beam

    pid =
      spawn_on_worker(fn ->
        {:module, @module} = :code.load_binary(@module, ~c"old_code.beam", beam)
        # credo:disable-for-next-line Credo.Check.Refactor.Apply
        apply(@module, :wait, [owner])
      end)

    receive do: ({:waiting, ^pid} -> :ok)

    runs_old_code_before? = :erlang.check_process_code(pid, @module)

    deleter = spawn_on_worker(fn -> send(owner, {:deleted, self(), :code.delete(@module)}) end)
    deleted? = receive do: ({:deleted, ^deleter, deleted?} -> deleted?)

    result =
      {runs_old_code_before?, deleted?, :erlang.check_process_code(pid, @module),
       :erlang.check_old_code(@module)}

    put_state(component, :result, result)
  end

  # Returns the BEAM file of the module, without loading it.
  def compile_module do
    forms =
      Enum.map(
        [
          ~c"-module(#{@module}).",
          ~c"-export([wait/1]).",
          ~c"wait(Owner) -> Owner ! {waiting, self()}, receive stop -> ok end."
        ],
        &parse_form/1
      )

    {:ok, @module, beam} = :compile.forms(forms)

    beam
  end

  defp parse_form(source) do
    {:ok, tokens, _end_location} = :erl_scan.string(source)
    {:ok, form} = :erl_parse.parse_form(tokens)

    form
  end

  # The test puts the runtime's class with the slots into the global.
  defp spawn_on_worker(fun) do
    JS.set(:workerProcessesTestThreads, :nextSpawnSlot, 1)
    spawn(fun)
  end
end
