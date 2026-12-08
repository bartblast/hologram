# A page with a route param and query params with defaults.
defmodule Hologram.Test.Fixtures.Controller.Module111 do
  use Hologram.Page

  route "/hologram-test-fixtures-controller-module111/:param_a"

  param :param_a, :string
  param :category, :string, default: nil
  param :page, :integer, default: 1

  layout Hologram.Test.Fixtures.LayoutFixture

  @impl Page
  def template do
    ~HOLO"""
    param_a = {@param_a}, category = {inspect(@category)}, page = {@page}
    """
  end
end
