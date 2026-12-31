# Has the fixture, but no code that loads, deletes or lists modules.
defmodule HologramFeatureTests.CodeLoading.Page2 do
  use Hologram.Page

  alias Hologram.UI.Link
  alias HologramFeatureTests.CodeLoading.Page1
  alias HologramFeatureTests.CodeLoadingFixture

  route "/code-loading/2"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :integer

  def init(_params, component, _server) do
    put_state(component, :result, 0)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="read_version"> Read version </button>
    </p>
    <p>
      <Link to={Page1}>Page 1 link</Link>
    </p>
    <p>
      Result: <strong id="result">{@result}</strong>
    </p>
    """
  end

  def action(:read_version, _params, component) do
    put_state(component, :result, CodeLoadingFixture.version())
  end
end
