defmodule HologramFeatureTests.OverlappingActionsPage do
  use Hologram.Page

  alias HologramFeatureTests.Components.ActionWrites.Todos
  alias HologramFeatureTests.Components.OverlappingActions.Writer

  route "/overlapping-actions"

  layout HologramFeatureTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <Writer cid="first" label="first" />
    <Writer cid="second" label="second" />
    <Todos cid="todos" />
    """
  end
end
