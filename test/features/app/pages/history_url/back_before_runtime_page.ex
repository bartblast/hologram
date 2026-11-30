defmodule HologramFeatureTests.HistoryUrl.BackBeforeRuntimePage do
  use Hologram.Page

  route "/history-url/back-before-runtime"

  layout HologramFeatureTests.Components.BackBeforeRuntimeLayout

  def template do
    ~HOLO"""
    <h1>History URL / Back Before Runtime Page</h1>
    """
  end
end
