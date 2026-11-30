# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Template.Renderer.Module195 do
  use Hologram.Component
  use Hologram.DB

  alias Hologram.Test.Fixtures.Entity.Module59

  derived :items, [Module59], fn -> Module59 end
  derived :item_count, :integer, fn items -> length(items) end

  @impl Component
  def template do
    ~HOLO"items ready = {ready?(:items)}, item_count ready = {ready?(:item_count)}"
  end
end
