defmodule HologramFeatureTests.Security.FastPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/security/fast"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    # Holds the response back a little, so a page opened at the same time sends its request
    # before this one's session cookie lands, and still answers before the slow page.
    Process.sleep(300)

    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <div>
      <h1>Security / Fast Page</h1>
      <p>
        <button $click={command: :test_command, params: %{x: 500}}>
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
