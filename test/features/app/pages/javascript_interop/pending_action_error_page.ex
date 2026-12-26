defmodule HologramFeatureTests.JavaScriptInterop.PendingActionErrorPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/js-interop/pending-action-error"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :list

  def init(_params, component, _server) do
    put_state(component, :result, [])
  end

  # The first dispatch has a key too long for an atom.
  def template do
    ~HOLO"""
    <script>
      Hologram.dispatchAction("dispatch_pending", "page", \{["a".repeat(256)]: 1\});
      Hologram.dispatchAction("dispatch_pending", "page", \{a: 1, b: 2\});
    </script>
    <p>
      Call result: <strong id="call_result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  # Keeps an entry for each dispatch, so that the test can tell which ones ran.
  def action(:dispatch_pending, params, component) do
    put_state(component, :result, [map_size(params) | component.state.result])
  end
end
