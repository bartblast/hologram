defmodule HologramFeatureTests.LazySearchPage do
  use Hologram.Page
  use Hologram.DB

  alias HologramFeatureTests.Components.LazySearch.CheapShoes
  alias HologramFeatureTests.Entities.Shoe

  route "/lazy-search/:initial_term"

  param :initial_term, :string

  layout HologramFeatureTests.Components.DefaultLayout

  state :ready_in_action, :string, default: ""
  state :term, :string

  derived :shoes, [Shoe], fn term ->
    Shoe
    |> filter(contains(name, ^term))
    |> sort(name)
  end

  def init(params, component, _server) do
    put_state(component, :term, params.initial_term)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click={:search, term: "boot"}>Search boot</button>
      <button $click={:search, term: "runner"}>Search runner</button>
      <button $click={:search, term: "sandal"}>Search sandal</button>
    </p>
    <p>
      <button $click="ask_ready">Ask now</button>
      <button $click={:ask_ready_around_search, term: "boot"}>Ask around boot search</button>
      <button $click={:ask_ready_around_search, term: "runner"}>Ask around runner search</button>
    </p>
    <p>
      Ready in action: <strong id="ready_in_action"><code>{@ready_in_action}</code></strong>
    </p>
    <div id="search">
      <p>
        Term: <strong id="term"><code>{@term}</code></strong>
      </p>
      <p>
        Shoes: <strong id="shoes"><code>{Enum.map_join(@shoes, ",", & &1.name)}</code></strong>
      </p>
      {%if not ready?(:shoes)}
        <p id="searching">Searching</p>
      {/if}
      {%if ready?(:shoes) and @shoes == []}
        <p id="no_results">No results</p>
      {/if}
      <CheapShoes cid="cheap_shoes" shoes={@shoes} />
    </div>
    """
  end

  def action(:ask_ready, _params, component) do
    put_state(component, :ready_in_action, "#{ready?(component, :shoes)}")
  end

  def action(:ask_ready_around_search, params, component) do
    searched_component = put_state(component, :term, params.term)

    put_state(
      searched_component,
      :ready_in_action,
      "#{ready?(component, :shoes)},#{ready?(searched_component, :shoes)}"
    )
  end

  def action(:search, params, component) do
    put_state(component, :term, params.term)
  end
end
