defmodule HologramFeatureTests.Patching.Page25 do
  use Hologram.Page

  alias Hologram.UI.Runtime
  alias HologramFeatureTests.Components.CommonLayoutStyles

  route "/patching/25"

  layout HologramFeatureTests.Components.EmptyLayout

  state :countries, :list
  state :country, :string

  def init(_params, component, _server) do
    put_state(component, countries: [], country: "PL")
  end

  def template do
    ~HOLO"""
    <!DOCTYPE html>
    <html>
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <Runtime />
        <CommonLayoutStyles />
      </head>
      <body>
        <p>
          <select id="select" value={@country}>
            <option value="">Choose</option>
            {%for country <- @countries}
              <option value={country}>{country}</option>
            {/for}
          </select>
        </p>

        <p>
          <button $click="load_countries">Load Countries</button>
          <button $click="load_other_countries_and_pick">Load Other Countries And Pick</button>
        </p>

        <div id="result">{length(@countries)}</div>
      </body>
    </html>
    """
  end

  def action(:load_countries, _params, component) do
    put_state(component, :countries, ["DE", "PL"])
  end

  def action(:load_other_countries_and_pick, _params, component) do
    put_state(component, countries: ["FR", "IT", "NL"], country: "IT")
  end
end
