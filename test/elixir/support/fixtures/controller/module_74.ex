defmodule Hologram.Test.Fixtures.Controller.Module74 do
  use Hologram.Page

  route "/hologram-test-fixtures-controller-module74"

  layout Hologram.Test.Fixtures.Controller.Module73

  @impl Page
  def template do
    ~HOLO"Module74"
  end
end
