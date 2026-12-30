defmodule HologramFeatureTests.Components.Commands.InitCommandComponent do
  use Hologram.Component

  state :result, :string

  def init(_props, component, _server) do
    component
    |> put_state(:result, "none")
    |> put_command(:init_command, from: "component")
  end

  def template do
    ~HOLO"""
    <p>
      Component result: <strong id="component_result">{@result}</strong>
    </p>
    """
  end

  def action(:record_result, params, component) do
    put_state(component, :result, "component got #{params.from}")
  end

  def command(:init_command, params, server) do
    put_action(server, :record_result, from: params.from)
  end
end
