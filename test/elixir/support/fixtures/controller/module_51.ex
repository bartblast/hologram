defmodule Hologram.Test.Fixtures.Controller.Module51 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.Controller.Module52
  alias Hologram.Test.Fixtures.LayoutFixture

  route "/hologram-test-fixtures-controller-module51/:aaa/:bbb"

  param :aaa, :integer
  param :bbb, :integer

  layout LayoutFixture

  state :server_params, :map

  @impl Page
  def init(_params, component, server) do
    put_state(component, server_params: server.params)
  end

  @impl Page
  def template do
    ~HOLO"""
    page = {inspect(@server_params)}, <Module52 cid="my_component" />
    """
  end
end
