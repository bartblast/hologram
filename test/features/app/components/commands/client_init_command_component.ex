defmodule HologramFeatureTests.Components.Commands.ClientInitCommandComponent do
  use Hologram.Component

  state :result, :string

  def init(_props, component) do
    component
    |> put_state(:result, "none")
    |> put_command(:init_command, from: "client component")
  end

  def template do
    ~HOLO"""
    <p>
      Client component result: <strong id="client_component_result">{@result}</strong>
    </p>
    """
  end

  def action(:record_result, params, component) do
    put_state(component, :result, "client component got #{params.from}")
  end

  def command(:init_command, params, server) do
    put_action(server, :record_result, from: params.from)
  end
end
