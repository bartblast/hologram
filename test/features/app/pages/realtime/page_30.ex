defmodule HologramFeatureTests.Realtime.Page30 do
  use Hologram.Page

  alias Hologram.UI.Link
  alias HologramFeatureTests.Realtime.Page31
  alias HologramFeatureTests.Realtime.Page32
  alias HologramFeatureTests.Realtime.Page34
  alias HologramFeatureTests.Realtime.Page35
  alias HologramFeatureTests.Realtime.Page36

  route "/realtime/30"

  layout HologramFeatureTests.Components.DefaultLayout

  state :received, :string

  def init(_params, component, _server) do
    put_state(component, :received, "none")
  end

  def template do
    ~HOLO"""
    <h1>Page 30</h1>
    <p>Received: <strong id="received">{@received}</strong></p>
    <button $click="put_page_31">Put Page 31</button>
    <button $click="put_page_32">Put Page 32</button>
    <button $click="put_page_34">Put Page 34</button>
    <button $click="put_page_35">Put Page 35</button>
    <button $click="put_page_36">Put Page 36</button>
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

  def action(:put_page_34, _params, component) do
    put_page(component, Page34)
  end

  def action(:put_page_35, _params, component) do
    put_page(component, Page35)
  end

  def action(:put_page_36, _params, component) do
    put_page(component, Page36)
  end

  def action(:show, params, component) do
    put_state(component, :received, params[:message])
  end
end
