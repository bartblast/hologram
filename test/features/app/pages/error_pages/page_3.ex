defmodule HologramFeatureTests.ErrorPages.Page3 do
  use Hologram.Page

  route "/error-pages/3"

  layout HologramFeatureTests.Components.DefaultLayout

  middleware :deny

  def deny(server, _opts), do: put_status(server, :unauthorized)

  def template do
    ~HOLO"""
    <h1>Error Pages / Page 3</h1>
    """
  end
end
