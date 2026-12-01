defmodule HologramFeatureTests.Middleware.Component1 do
  use Hologram.Component

  middleware :record_param

  state :result, :any

  def record_param(server, _opts) do
    put_stash(server, :middleware_param, server.params.my_param)
  end

  def init(_props, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <button id="run_component_command" $click={command: :read_param, params: %{my_param: "component_command"}}>run component command</button>

    <p>
      Component result: <strong id="component_result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:show_param, params, component) do
    put_state(component, :result, params.value)
  end

  def command(:read_param, _params, server) do
    put_action(server, :show_param, value: get_stash(server, :middleware_param))
  end
end
