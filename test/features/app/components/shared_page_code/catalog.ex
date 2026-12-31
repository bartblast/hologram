defmodule HologramFeatureTests.Components.SharedPageCode.Catalog do
  use Hologram.Component

  prop :first_index, :integer

  state :index, :integer

  def init(props, component, _server) do
    put_state(component, :index, props.first_index)
  end

  def template do
    ~HOLO"""
    <p>Entry: <strong id="entry">{entry(@index)}</strong></p>
    <button $click="show_next">Show next</button>
    """
  end

  def action(:show_next, _params, component) do
    put_state(component, :index, component.state.index + 1)
  end

  # Has enough clauses for the code of the pages that use the component to go into a file they share.
  for index <- 1..300 do
    text = "entry #{index}, with a text long enough to make the code of the catalog big"

    def entry(unquote(index)), do: unquote(text)
  end
end
