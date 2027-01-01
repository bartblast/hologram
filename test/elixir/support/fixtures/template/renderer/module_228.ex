# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Template.Renderer.Module228 do
  use Hologram.Page
  use Hologram.DB

  alias Hologram.Test.Fixtures.Entity.Module70
  alias Hologram.Test.Fixtures.Entity.Module72

  route "/hologram-test-fixtures-template-renderer-module228"

  layout Hologram.Test.Fixtures.Template.Renderer.Module49

  derived :counted, [Module70], fn -> include(Module70, item_count) end

  derived :filled, [Module70], fn -> filter(Module70, item_count > 0) end

  derived :labels, [Module72], fn -> include(Module72, box_item_count) end

  @impl Page
  def template do
    ~HOLO"""
    counted = {length(@counted)}
    filled = {length(@filled)}
    label boxes = {Enum.map_join(@labels, ", ", &inspect(&1.box))}
    label counts = {Enum.map_join(@labels, ", ", &inspect(&1.box_item_count))}
    """
  end
end
