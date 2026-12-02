defmodule Hologram.Test.Fixtures.Controller.Module76 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.Controller.Module75

  route "/hologram-test-fixtures-controller-module76"

  layout Hologram.Test.Fixtures.LayoutFixture

  @impl Page
  def template do
    ~HOLO"""
    <Module75 cid="my_component" />
    """
  end
end
