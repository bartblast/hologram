defmodule HologramFeatureTests.Security.HeldPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/security/held"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    # Holds the response until the test registered under this module's name lets it go, so the test
    # can open another page and act in it before this one's session cookie lands, or until the test
    # exits without letting it go.
    case Process.whereis(__MODULE__) do
      nil ->
        :ok

      test_pid ->
        ref = Process.monitor(test_pid)
        send(test_pid, {:held, self()})

        receive do
          :release -> :ok
          {:DOWN, ^ref, :process, _pid, _reason} -> :ok
        end

        Process.demonitor(ref, [:flush])
    end

    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <div>
      <h1>Security / Held Page</h1>
      <p>
        <button $click={command: :test_command, params: %{x: 600}}>
          Test Command
        </button>
      </p>
      <p>
        Result: <strong id="result"><code>{inspect(@result)}</code></strong>
      </p>
    </div>
    """
  end

  def action(:render_command_result, params, component) do
    put_state(component, :result, params.y)
  end

  def command(:test_command, params, server) do
    put_action(server, :render_command_result, y: params.x + 1)
  end
end
