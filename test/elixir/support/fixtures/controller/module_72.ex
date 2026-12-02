defmodule Hologram.Test.Fixtures.Controller.Module72 do
  use Hologram.Page

  route "/hologram-test-fixtures-controller-module72"

  layout Hologram.Test.Fixtures.LayoutFixture

  # Fixture intentionally raises in the template; Dialyzer flags this as no_return otherwise.
  @dialyzer {:no_return, template: 0}

  @impl Page
  def template do
    ~HOLO"""
    {raise("expected template error")}
    """
  end
end
