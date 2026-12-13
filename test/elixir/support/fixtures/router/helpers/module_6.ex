defmodule Hologram.Test.Fixtures.Router.Helpers.Module6 do
  use Hologram.Page

  route "/hologram-test-fixtures-router-helpers-module6/:id/:id_slug"

  param :id, :integer
  param :id_slug, :string

  layout Hologram.Test.Fixtures.LayoutFixture

  @impl Page
  def template do
    ~HOLO""
  end
end
