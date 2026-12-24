# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Template.Renderer.Module215 do
  use Hologram.Component

  alias Hologram.Test.Helpers

  @impl Component
  def init(_props, component, _server) do
    Helpers.insert_oplog_row()

    component
  end

  @impl Component
  def template do
    ~HOLO"logged"
  end
end
