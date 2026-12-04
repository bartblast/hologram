defmodule HologramFeatureTests.Middleware.Page16 do
  use Hologram.Page

  alias HologramFeatureTests.Middleware.Component1

  route "/middleware/16"

  layout HologramFeatureTests.Components.DefaultLayout

  middleware :record_param

  state :result, :any

  def record_param(server, _opts) do
    put_stash(server, :middleware_param, server.params[:my_param])
  end

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <h1>Middleware / Page 16</h1>

    <button id="run_page_command" $click={command: :read_param, params: %{my_param: "page_command"}}>run page command</button>

    <p>
      Page result: <strong id="page_result"><code>{inspect(@result)}</code></strong>
    </p>

    <Component1 cid="component_1" />
    """
  end

  def action(:show_param, params, component) do
    put_state(component, :result, params.value)
  end

  def command(:read_param, _params, server) do
    put_action(server, :show_param, value: get_stash(server, :middleware_param))
  end
end
