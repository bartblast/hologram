defmodule HologramFeatureTests.ErrorPages.Page2 do
  use Hologram.Page

  route "/error-pages/2"

  layout HologramFeatureTests.Components.DefaultLayout

  middleware :deny

  def deny(server, _opts), do: put_status(server, :forbidden)

  def template do
    ~HOLO"""
    <h1>Error Pages / Page 2</h1>
    """
  end
end
