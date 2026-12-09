defmodule Hologram.Test.Fixtures.Template.Renderer.Module137 do
  use Hologram.Component
  alias Hologram.UI.Runtime

  @impl Component
  def template do
    ~HOLO"""
    <!DOCTYPE html>
    <html>
      <head>
        <title>Module137</title>
        <Runtime />
      </head>
      <body>
        <slot />
      </body>
    </html>
    """
  end
end
