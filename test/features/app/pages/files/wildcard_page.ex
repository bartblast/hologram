# Reads files only with Path.wildcard/2, so the file system's script loads because of it alone.
defmodule HologramFeatureTests.Files.WildcardPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/files/wildcard"

  layout HologramFeatureTests.Components.DefaultLayout

  state :dropped, :list
  state :path, :string
  state :result, :any

  def init(_params, component, _server) do
    put_state(component, dropped: [], path: "", result: nil)
  end

  # The path's input isn't bound to the state, for the reason given in Page2.
  def template do
    ~HOLO"""
    <h1>Files / Wildcard</h1>
    <div $drop="dropped" id="zone" style="width: 200px; height: 100px; background-color: lightblue;">
      Drop zone
    </div>
    <p>
      <input id="path" type="text" $change="put_path" />
    </p>
    <p>
      <button $click="find_all"> Find all </button>
      <button $click="find_visible"> Find visible </button>
    </p>
    <p>
      Dropped paths: <strong id="dropped"><code>{Enum.map_join(@dropped, "\n", & &1.path)}</code></strong>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:dropped, params, component) do
    put_state(component, :dropped, params.event.data_transfer.files)
  end

  def action(:find_all, _params, component) do
    put_state(component, :result, Path.wildcard(component.state.path, match_dot: true))
  end

  def action(:find_visible, _params, component) do
    put_state(component, :result, Path.wildcard(component.state.path))
  end

  def action(:put_path, params, component) do
    put_state(component, :path, params.event.value)
  end
end
