defmodule HologramFeatureTests.ErrorPages.Page4 do
  use Hologram.Page

  route "/error-pages/4/:id"

  param :id, :integer

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :string

  def init(%{id: 1}, component, _server) do
    put_state(component, :result, "record 1 found")
  end

  def init(_params, _component, server), do: put_status(server, :not_found)

  def template do
    ~HOLO"""
    <h1>Error Pages / Page 4</h1>

    <p>
      Result: <strong id="result">{@result}</strong>
    </p>
    """
  end
end
