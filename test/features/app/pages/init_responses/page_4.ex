defmodule HologramFeatureTests.InitResponses.Page4 do
  use Hologram.Page

  route "/init-responses/4"

  layout HologramFeatureTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <h1>Init Responses / Page 4</h1>

    <p id="result">redirect target reached</p>
    """
  end
end
