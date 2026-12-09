defmodule HologramFeatureTests.ErrorPages.ErrorPage3 do
  use Hologram.ErrorPage

  alias Hologram.UI.Link
  alias HologramFeatureTests.ErrorPages.Page1

  status :internal_server_error

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :string, default: "none"

  def template do
    ~HOLO"""
    <h1>Error Pages / Error Page 3</h1>

    <p>
      <button $click="put_result">Run action</button>
    </p>

    <p>
      <Link to={Page1}>Origin link</Link>
    </p>

    <p>
      Status: <strong id="status">{@status}</strong>
    </p>
    <p>
      Result: <strong id="result">{@result}</strong>
    </p>
    """
  end

  def action(:put_result, _params, component) do
    put_state(component, :result, "action ran on error page 3")
  end
end
