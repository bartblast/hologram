defmodule HologramFeatureTests.Middleware.Page21 do
  use Hologram.Page

  route "/middleware/21"

  layout HologramFeatureTests.Components.DefaultLayout

  # Page 20 doesn't declare the "c" param, so it's in the URL only, not in the params.
  middleware :redirect

  def redirect(server, _opts) do
    put_redirect(server, "/middleware/20/1?b=my+value&c=undeclared")
  end

  def template do
    ~HOLO"""
    <h1>Middleware / Page 21</h1>
    """
  end
end
