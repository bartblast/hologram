defmodule HologramFeatureTests.ErrorPages.Page5 do
  use Hologram.Page

  alias HologramFeatureTests.ErrorPages.Page2

  route "/error-pages/5"

  layout HologramFeatureTests.Components.DefaultLayout

  middleware :redirect

  def redirect(server, _opts), do: put_redirect(server, Page2)

  def template do
    ~HOLO"""
    <h1>Error Pages / Page 5</h1>
    """
  end
end
