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
    """
  end

  # Nothing here awaits, so this action can't wait for a stored function that does.
  def action(:call_stored_fun, _params, component) do
    put_state(component, :result, component.props.fun.())
  end
end
