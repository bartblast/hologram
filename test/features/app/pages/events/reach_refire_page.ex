defmodule HologramFeatureTests.Events.ReachRefirePage do
  use Hologram.Page

  route "/events/reach-refire"

  layout HologramFeatureTests.Components.DefaultLayout

  @batch_size 2

  @total_count 30

  state :item_count, :integer
  state :load_count, :integer

  def init(_params, component, _server) do
    put_state(component, item_count: @batch_size, load_count: 0)
  end

  def template do
    ~HOLO"""
    <div $reach_bottom="load_more" id="list" style="height: 300px; overflow: auto">
      {%for number <- 1..@item_count}
        <div style="height: 40px">Item {number}</div>
      {/for}
    </div>
    <p>
      Items: <strong id="item_count_result"><code>{@item_count}</code></strong>
    </p>
    <p>
      Loads: <strong id="load_count_result"><code>{@load_count}</code></strong>
    </p>
    """
  end

  def action(:load_more, _params, component) do
    put_state(component,
      item_count: min(component.state.item_count + @batch_size, @total_count),
      load_count: component.state.load_count + 1
    )
  end
end
