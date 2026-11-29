defmodule HologramFeatureTests.CallGraph.ServerOnlyImplPage do
  use Hologram.Page

  alias HologramFeatureTests.ServerOnlyReport

  route "/call-graph/server-only-impl"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="print_in_browser"> Print in browser </button>
      <button $click={command: :print_on_server}> Print on server </button>
    </p>
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    """
  end

  def action(:print_in_browser, _params, component) do
    put_state(component, :result, to_string(%ServerOnlyReport{title: "browser"}))
  end

  def action(:show_result, params, component) do
    put_state(component, :result, params.result)
  end

  def command(:print_on_server, _params, server) do
    put_action(server, :show_result, result: to_string(%ServerOnlyReport{title: "server"}))
  end
end
