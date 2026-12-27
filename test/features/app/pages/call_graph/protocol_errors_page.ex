defmodule HologramFeatureTests.CallGraph.ProtocolErrorsPage do
  use Hologram.Page

  import Hologram.Commons.TestUtils, only: [wrap_term: 1]

  alias HologramFeatureTests.ProtocolFixture

  route "/call-graph/protocol-errors"

  layout HologramFeatureTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <button $click="app_protocol"> App protocol </button>
    <button $click="enum"> Enum </button>
    """
  end

  def action(:app_protocol, _params, component) do
    format_unsupported()

    component
  end

  def action(:enum, _params, component) do
    map_unsupported()

    component
  end

  def format_unsupported do
    123
    |> wrap_term()
    |> ProtocolFixture.format()
  end

  def map_unsupported do
    123
    |> wrap_term()
    |> Enum.map(&(&1 + 1))
  end
end
