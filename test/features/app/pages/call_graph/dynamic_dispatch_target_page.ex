defmodule HologramFeatureTests.CallGraph.DynamicDispatchTargetPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/call-graph/dynamic-dispatch-target"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  # This page must not name a custom time zone database: it uses the one set on the page before it.
  def template do
    ~HOLO"""
    <p>
      <button $click="datetime_shift_zone_warsaw"> DateTime.shift_zone/2 (Europe/Warsaw) </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:datetime_shift_zone_warsaw, _params, component) do
    result = DateTime.shift_zone(~U[2024-06-15 12:00:00Z], "Europe/Warsaw")

    put_state(component, :result, result)
  end
end
