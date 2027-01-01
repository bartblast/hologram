defmodule HologramFeatureTests.AppVersionPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  alias HologramFeatureTests.AppVersionFixture

  route "/app-version"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="quoted_version"> Quoted version </button>
    </p>
    <p>
      Result: <strong id="result" style="white-space: pre-wrap">{inspect(@result)}</strong>
    </p>
    """
  end

  def action(:quoted_version, _params, component) do
    put_state(component, :result, AppVersionFixture.quoted_version())
  end
end
