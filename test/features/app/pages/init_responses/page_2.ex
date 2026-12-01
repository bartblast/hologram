defmodule HologramFeatureTests.InitResponses.Page2 do
  use Hologram.Page

  alias HologramFeatureTests.InitResponses.Page4

  route "/init-responses/2"

  layout HologramFeatureTests.Components.DefaultLayout

  def init(_params, _component, server) do
    put_redirect(server, Page4)
  end

  def template do
    ~HOLO"""
    <h1>Init Responses / Page 2</h1>
    """
  end
end
