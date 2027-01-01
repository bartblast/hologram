defmodule HologramFeatureTests.JavaScriptInterop.PendingSwappedActionPage do
  use Hologram.Page

  route "/js-interop/pending-swapped-action"

  layout HologramFeatureTests.Components.DefaultLayout

  # The dispatch has its arguments in the order before Hologram 0.14.
  def template do
    ~HOLO"""
    <script>
      Hologram.dispatchAction("dispatch_pending", "page");
    </script>
    <h1>Pending swapped action page</h1>
    """
  end

  def action(:dispatch_pending, _params, component) do
    component
  end
end
