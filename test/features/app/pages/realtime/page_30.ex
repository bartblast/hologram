defmodule HologramFeatureTests.Realtime.Page30 do
  use Hologram.Page

  alias Hologram.UI.Link
  alias HologramFeatureTests.Realtime.Page31
  alias HologramFeatureTests.Realtime.Page32

  route "/realtime/30"

  layout HologramFeatureTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <h1>Page 30</h1>
    <button $click="put_page_31">Put Page 31</button>
    <button $click="put_page_32">Put Page 32</button>
    <Link to={Page31}>Go to Page 31</Link>
    <Link to={Page32}>Go to Page 32</Link>
    """
  end

  def action(:put_page_31, _params, component) do
    put_page(component, Page31)
  end

  def action(:put_page_32, _params, component) do
    put_page(component, Page32)
  end
end
