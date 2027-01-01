# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Template.Renderer.Module226 do
  use Hologram.Component
  use Hologram.DB

  alias Hologram.Test.Fixtures.Entity.Module70
  alias Hologram.Test.Fixtures.Entity.Module71

  derived :boxed, [Module71], fn -> filter(Module71, box.item_count > 0) end

  derived :counted, [Module70], fn -> include(Module70, item_count) end

  derived :filled, [Module70], fn -> filter(Module70, item_count > 0) end

  @impl Component
  def template do
    ~HOLO"""
    boxed = {length(@boxed)}
    counted = {counts(@counted)}
    filled = {counts(@filled)}
    """
  end

  defp counts(boxes), do: Enum.map_join(boxes, ", ", &inspect(&1.item_count))
end
