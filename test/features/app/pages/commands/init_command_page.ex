defmodule HologramFeatureTests.Commands.InitCommandPage do
  use Hologram.Page

  alias HologramFeatureTests.Components.Commands.ClientInitCommandComponent
  alias HologramFeatureTests.Components.Commands.InitCommandComponent

  route "/commands/init-command"

  layout HologramFeatureTests.Components.InitCommandLayout

  state :client_component_shown?, :boolean
  state :results, :any

  # The layout, the page and the components name their commands and actions the same, so a command
  # that went to another one of them would show in the wrong result.
  def init(_params, component, _server) do
    component
    |> put_state(client_component_shown?: false, results: [])
    |> put_command(:init_command, from: "page")
  end

  # The results are a list, so a command that ran twice shows twice.
  def template do
    ~HOLO"""
    <h1>Init command title</h1>
    <p>
      Page results: <strong id="page_results">{Enum.join(@results, ", ")}</strong>
    </p>
    <InitCommandComponent cid="init_command_component" />
    <button $click="show_client_component">Show client component</button>
    {%if @client_component_shown?}
      <ClientInitCommandComponent cid="client_init_command_component" />
    {/if}
    """
  end

  def action(:record_result, params, component) do
    put_state(component, :results, ["page got #{params.from}" | component.state.results])
  end

  def action(:show_client_component, _params, component) do
    put_state(component, :client_component_shown?, true)
  end

  def command(:init_command, params, server) do
    put_action(server, :record_result, from: params.from)
  end
end
