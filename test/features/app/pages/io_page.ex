defmodule HologramFeatureTests.IOPage do
  use Hologram.Page

  route "/io"

  layout HologramFeatureTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <p>
      <button $click="inspect"> Inspect </button>
      <button $click="warn"> Warn </button>
    </p>
    """
  end

  def action(:inspect, _params, component) do
    # credo:disable-for-next-line Credo.Check.Warning.IoInspect
    IO.inspect({:a, 1.5, "b"})

    component
  end

  def action(:warn, _params, component) do
    IO.warn(["a", ?b, ["c"]])

    component
  end
end
