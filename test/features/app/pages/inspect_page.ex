defmodule HologramFeatureTests.InspectPage do
  use Hologram.Page

  route "/inspect"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :string

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  # A button is clicked by a label the browser driver matches as a substring, so no label here may
  # contain another's.
  def template do
    ~HOLO"""
    <p>
      <button $click="descending_range"> Descending range </button>
      <button $click="keyword_list"> Keyword list </button>
      <button $click="limit"> Limit </button>
      <button $click="pretty"> Pretty </button>
    </p>
    <p>Result:</p>
    <pre id="result">{@result}</pre>
    """
  end

  def action(:descending_range, _params, component) do
    put_state(component, :result, inspect({10..1//-1, 10..1//-2}))
  end

  def action(:keyword_list, _params, component) do
    put_state(component, :result, inspect(nil: 1, true: 2, "a b": 3))
  end

  def action(:limit, _params, component) do
    put_state(component, :result, inspect([[1, 2, 3], {4, 5}, %{a: 6}, 7], limit: 5))
  end

  def action(:pretty, _params, component) do
    term = %{name: "abc", tags: [:first, :second, :third], size: {1.5, 20}}

    put_state(component, :result, inspect(term, pretty: true, width: 30))
  end
end
