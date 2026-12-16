defmodule Hologram.Test.Fixtures.Router.Helpers.Module7 do
  use Hologram.Page

  route "/hologram-test-fixtures-router-helpers-module7"

  param :float_zero, :float, default: 0.0
  param :negative_zero, :float, default: -0.0

  layout Hologram.Test.Fixtures.LayoutFixture

  @impl Page
  def template do
    ~HOLO""
  end
end
