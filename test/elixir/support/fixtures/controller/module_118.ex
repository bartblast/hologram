# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Controller.Module118 do
  use Hologram.Page

  route "/hologram-test-fixtures-controller-module118/:step"

  param :step, :string

  layout Hologram.Test.Fixtures.LayoutFixture

  middleware :go_to_done

  def go_to_done(server, _opts) do
    put_redirect(server, "done?from=start")
  end

  @impl Page
  def template do
    ~HOLO"Module118"
  end
end
