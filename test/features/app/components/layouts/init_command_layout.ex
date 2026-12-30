defmodule HologramFeatureTests.Components.InitCommandLayout do
  use Hologram.Component

  alias Hologram.UI.Runtime
  alias HologramFeatureTests.Components.CommonLayoutStyles

  state :result, :string

  def init(_props, component, _server) do
    component
    |> put_state(:result, "none")
    |> put_command(:init_command, from: "layout")
  end

  def template do
    ~HOLO"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <Runtime />
        <CommonLayoutStyles />
      </head>
      <body>
        <p>
          Layout result: <strong id="layout_result">{@result}</strong>
        </p>
        <slot />
      </body>
    </html>
    """
  end

  def action(:record_result, params, component) do
    put_state(component, :result, "layout got #{params.from}")
  end

  def command(:init_command, params, server) do
    put_action(server, :record_result, from: params.from)
  end
end
