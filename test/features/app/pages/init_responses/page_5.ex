defmodule HologramFeatureTests.InitResponses.Page5 do
  use Hologram.Page

  route "/init-responses/5/:id"

  param :id, :integer

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :string

  def init(%{id: 1}, component, _server) do
    put_state(component, :result, "record 1 found")
  end

  def init(%{id: id}, _component, server) do
    server
    |> put_response_header("content-type", "text/html; charset=utf-8")
    |> put_response_body("record #{id} not found")
    |> put_status(:not_found)
  end

  def template do
    ~HOLO"""
    <h1>Init Responses / Page 5</h1>

    <p id="result">{@result}</p>
    """
  end
end
