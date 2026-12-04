defmodule HologramFeatureTests.ErrorPages.ErrorPage2 do
  use Hologram.ErrorPage

  status :not_found

  layout HologramFeatureTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <h1>Error Pages / Error Page 2</h1>

    <p>
      Status: <strong id="status">{@status}</strong>
    </p>
    """
  end
end
