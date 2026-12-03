defmodule HologramFeatureTests.Middleware.Page12 do
  use Hologram.Page

  alias HologramFeatureTests.Middleware.Page13

  route "/middleware/12/:a/:b"

  param :a, :integer
  param :b, :string

  layout HologramFeatureTests.Components.DefaultLayout

  middleware :redirect

  def redirect(server, _opts) do
    put_redirect(server, Page13, a: server.params.a, b: server.params.b)
  end

  def template do
    ~HOLO"""
    <h1>Middleware / Page 12</h1>
    """
  end
end
