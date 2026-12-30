defmodule HologramFeatureTests.Components.JavaScriptInterop.StoredFunctionComponent do
  use Hologram.Component

  prop :fun, :any

  state :result, :any

  def init(_props, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="call_stored_fun"> Call stored fun </button>
    </p>
    <p>
      Stored fun result: <strong id="stored_fun_result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  # Nothing here awaits, but the stored function can.
  def action(:call_stored_fun, _params, component) do
    put_state(component, :result, component.props.fun.())
  end
end
