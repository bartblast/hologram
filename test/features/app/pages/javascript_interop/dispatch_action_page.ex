defmodule HologramFeatureTests.JavaScriptInterop.DispatchActionPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/js-interop/dispatch-action"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      Call result: <strong id="call_result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  # Keeps an entry for each dispatch, so that a test can tell which ones ran.
  def action(:dispatch_logged, params, component) do
    log = List.wrap(component.state.result)

    put_state(component, :result, [map_size(params) | log])
  end

  def action(:dispatch_with_params, params, component) do
    put_state(component, :result, {params.amount, params.label})
  end

  def action(:dispatch_with_value_param, params, component) do
    put_state(component, :result, params)
  end

  def action(:dispatch_without_params, _params, component) do
    put_state(component, :result, :dispatched)
  end
end
