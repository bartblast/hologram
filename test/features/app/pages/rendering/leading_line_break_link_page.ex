defmodule HologramFeatureTests.Rendering.LeadingLineBreakLinkPage do
  use Hologram.Page

  alias Hologram.UI.Link
  alias HologramFeatureTests.Rendering.LeadingLineBreakPage

  route "/rendering/leading-line-break-link"

  layout HologramFeatureTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <Link to={LeadingLineBreakPage}>Leading line break page link</Link>
    """
  end
end
