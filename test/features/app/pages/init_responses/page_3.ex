defmodule HologramFeatureTests.InitResponses.Page3 do
  use Hologram.Page

  route "/init-responses/3"

  layout HologramFeatureTests.Components.DefaultLayout

  def init(_params, _component, server) do
    server
    |> put_response_header("content-type", "text/html; charset=utf-8")
    |> put_response_body("access forbidden by init")
    |> put_status(:forbidden)
  end

  def template do
    ~HOLO"""
    <h1>Init Responses / Page 3</h1>
    """
  end
end
