defmodule HologramFeatureTests.InspectPage do
  use Hologram.Page
  use Hologram.DB

  alias HologramFeatureTests.Entities.Track

  route "/inspect"

  layout HologramFeatureTests.Components.DefaultLayout

  state :query, :any
  state :result, :string

  def init(_params, component, _server) do
    query =
      Track
      |> filter(title != "abc")
      |> include(album)
      |> sort(title: :desc)
      |> take(5)

    component
    |> put_state(:query, query)
    |> put_state(:result, nil)
  end

  # A button is clicked by a label the browser driver matches as a substring, so no label here may
  # contain another's.
  def template do
    ~HOLO"""
    <p>
      <button $click="base"> Base </button>
      <button $click="binaries"> Binaries </button>
      <button $click="browser_query"> Browser query </button>
      <button $click="charlists"> Charlists </button>
      <button $click="descending_range"> Descending range </button>
      <button $click="keyword_list"> Keyword list </button>
      <button $click="limit"> Limit </button>
      <button $click="pretty"> Pretty </button>
      <button $click="printable_limit"> Cut text </button>
      <button $click="server_query"> Server query </button>
      <button $click="structs"> Structs </button>
    </p>
    <p>Result:</p>
    <pre id="result">{@result}</pre>
    """
  end

  def action(:base, _params, component) do
    put_state(component, :result, inspect({255, -10, 1..20, <<1, 171>>}, base: :hex))
  end

  def action(:binaries, _params, component) do
    put_state(component, :result, inspect({"abc", ["żó"]}, binaries: :as_binaries))
  end

  def action(:browser_query, _params, component) do
    query =
      Track
      |> filter(title: "abc")
      |> include(album)
      |> sort(title)
      |> take(10)

    put_state(component, :result, inspect(query))
  end

  def action(:charlists, _params, component) do
    put_state(component, :result, inspect({~c"abc", [~c"def"]}, charlists: :as_lists))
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
    term = [name: "abc", tags: [:first, :second, :third], size: {1.5, 20}]

    put_state(component, :result, inspect(term, pretty: true, width: 30))
  end

  def action(:printable_limit, _params, component) do
    put_state(component, :result, inspect({"abcdef", ~c"abcdef"}, printable_limit: 3))
  end

  def action(:server_query, _params, component) do
    put_state(component, :result, inspect(component.state.query))
  end

  def action(:structs, _params, component) do
    opts = [structs: false, custom_options: [sort_maps: true]]

    put_state(component, :result, inspect({1..10//2}, opts))
  end
end
