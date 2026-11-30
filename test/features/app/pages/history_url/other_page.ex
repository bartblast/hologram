defmodule HologramFeatureTests.HistoryUrl.OtherPage do
  use Hologram.Page

  alias Hologram.UI.Link
  alias HologramFeatureTests.HistoryUrl.CounterPage

  route "/history-url/other"

  layout HologramFeatureTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <h1>History URL / Other Page</h1>
    <p>
      <Link to={CounterPage}>Counter page link</Link>
    </p>
    """
  end
end
