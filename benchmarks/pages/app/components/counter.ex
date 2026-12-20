defmodule HologramPagesBenchmark.Components.Counter do
  use Hologram.Component

  prop :start, :integer

  state :count, :integer

  def init(props, component, _server) do
    put_state(component, :count, props.start)
  end

  def template do
    ~HOLO"""
    <span class="card">
      <button id="{@cid}" $click="increment">+</button>
      {@count}
    </span>
    """
  end

  def action(:increment, _params, component) do
    put_state(component, :count, component.state.count + 1)
  end
end
