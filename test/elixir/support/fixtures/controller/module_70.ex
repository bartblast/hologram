# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Controller.Module70 do
  use Hologram.Page

  route "/hologram-test-fixtures-controller-module70/:my_param"

  param :my_param, :string

  layout Hologram.Test.Fixtures.LayoutFixture

  middleware :fail

  # Fixture intentionally raises in middleware; Dialyzer flags this as no_return otherwise.
  @dialyzer {:no_return, fail: 2}

  def fail(_server, _opts) do
    raise "expected middleware error"
  end

  @impl Page
  def template do
    ~HOLO"Module70"
  end
end
