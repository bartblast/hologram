# A page rendering a binary that isn't valid UTF-8.
defmodule Hologram.Test.Fixtures.Controller.Module113 do
  use Hologram.Page

  route "/hologram-test-fixtures-controller-module113"

  layout Hologram.Test.Fixtures.LayoutFixture

  state :value, :string

  @impl Page
  def init(_params, component, _server) do
    put_state(component, :value, <<0xFF>>)
  end

  @impl Page
  def template do
    ~HOLO"""
    <div title="a{@value}b">a{@value}b</div>
    """
  end
end
