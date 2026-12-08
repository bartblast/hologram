defmodule HologramFeatureTests.TrustedHtml.Page3 do
  use Hologram.Page

  route "/trusted-html/3"

  layout HologramFeatureTests.Components.DefaultLayout

  state :content, :any

  def init(_params, component, _server) do
    put_state(component, :content, trust_html("<nobr>inner</nobr>"))
  end

  # The render checks refuse trusted HTML the browser moves out of a p, so this page uses a move
  # they don't model: a nobr start tag closes the nobr it sits in, which only the page's
  # hydration check catches.
  def template do
    ~HOLO"""
    <nobr>outer {@content}</nobr>
    """
  end
end
