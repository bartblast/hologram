defmodule HologramFeatureTests.Security.SlowPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/security/slow"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    # Holds the response back, so a page opened at the same time answers first and this
    # one's session cookie is the one the browser keeps.
    Process.sleep(1_000)

    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <div>
      <h1>Security / Slow Page</h1>
      <p>
        <button $click={command: :test_command, params: %{x: 400}}>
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
