defmodule HologramFeatureTests.InspectPage do
  use Hologram.Page
  use Hologram.DB

  alias HologramFeatureTests.Entities.Event
  alias HologramFeatureTests.Entities.Track
  alias HologramFeatureTests.InspectFixtures.DerivedStruct
  alias HologramFeatureTests.InspectFixtures.ImplementedStruct
  alias HologramFeatureTests.InspectFixtures.PlainStruct
  alias HologramFeatureTests.InspectFixtures.RaisingStruct

  route "/inspect"

  layout HologramFeatureTests.Components.DefaultLayout

  derived :tracks, [Track], fn -> sort(Track, title) end

  state :derived_struct, DerivedStruct
  state :implemented_struct, ImplementedStruct
  state :plain_struct, PlainStruct
  state :query, :any
  state :result, :string

  def init(_params, component, _server) do
    query =
      Track
      |> filter(title != "abc")
      |> include(album)
      |> sort(title: :desc)
      |> take(5)

    put_state(component,
      derived_struct: %DerivedStruct{name: "abc", secret: "my_secret"},
      implemented_struct: %ImplementedStruct{amount: 5, currency: "EUR"},
      plain_struct: %PlainStruct{size: 1, label: "abc", held_on: ~D[2026-03-01]},
      query: query,
      result: nil
    )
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
      <button $click="custom_fun"> Custom function </button>
      <button $click="date_query"> Date query </button>
      <button $click="derived_struct"> Derived implementation </button>
      <button $click="descending_range"> Descending range </button>
      <button $click="entity"> Entity </button>
      <button $click="implemented_struct"> Own implementation </button>
      <button $click="keyword_list"> Keyword list </button>
      <button $click="limit"> Limit </button>
      <button $click="map_set"> Map set </button>
      <button $click="plain_struct"> Without implementation </button>
      <button $click="pretty"> Pretty </button>
      <button $click="printable_limit"> Cut text </button>
      <button $click="raising_struct"> Raising implementation </button>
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

  def action(:custom_fun, _params, component) do
    term = {1, [2, "abc"], component.state.plain_struct}

    put_state(component, :result, inspect(term, inspect_fun: &mark_integers/2))
  end

  def action(:date_query, _params, component) do
    query = filter(Event, held_on: ^~D[2026-03-01])

    put_state(component, :result, inspect(query))
  end

  def action(:derived_struct, _params, component) do
    put_state(component, :result, inspect(component.state.derived_struct))
  end

  def action(:descending_range, _params, component) do
    put_state(component, :result, inspect({10..1//-1, 10..1//-2}))
  end

  def action(:entity, _params, component) do
    [track] = component.derived.tracks

    put_state(component, :result, inspect(track))
  end

  def action(:implemented_struct, _params, component) do
    put_state(component, :result, inspect([component.state.implemented_struct]))
  end

  def action(:keyword_list, _params, component) do
    put_state(component, :result, inspect(nil: 1, true: 2, "a b": 3))
  end

  def action(:limit, _params, component) do
    put_state(component, :result, inspect([[1, 2, 3], {4, 5}, %{a: 6}, 7], limit: 5))
  end

  def action(:map_set, _params, component) do
    put_state(component, :result, inspect(MapSet.new([3, 1, 2])))
  end

  def action(:plain_struct, _params, component) do
    put_state(component, :result, inspect(component.state.plain_struct))
  end

  def action(:pretty, _params, component) do
    term = [name: "abc", tags: [:first, :second, :third], size: {1.5, 20}]

    put_state(component, :result, inspect(term, pretty: true, width: 30))
  end

  def action(:printable_limit, _params, component) do
    put_state(component, :result, inspect({"abcdef", ~c"abcdef"}, printable_limit: 3))
  end

  def action(:raising_struct, _params, component) do
    opts = [custom_options: [sort_maps: true]]

    put_state(component, :result, inspect(%RaisingStruct{value: 1}, opts))
  end

  def action(:server_query, _params, component) do
    put_state(component, :result, inspect(component.state.query))
  end

  def action(:structs, _params, component) do
    opts = [structs: false, custom_options: [sort_maps: true]]

    put_state(component, :result, inspect({1..10//2}, opts))
  end

  @doc """
  Prints each integer in angle brackets, and any other term the default way.
  """
  @spec mark_integers(any, Inspect.Opts.t()) :: Inspect.Algebra.t()
  def mark_integers(integer, _opts) when is_integer(integer), do: "<#{integer}>"

  def mark_integers(term, opts), do: Inspect.inspect(term, opts)
end
