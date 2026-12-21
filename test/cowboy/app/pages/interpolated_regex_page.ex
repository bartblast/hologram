defmodule HologramCowboyTests.InterpolatedRegexPage do
  use Hologram.Page

  route "/interpolated-regex"

  layout HologramCowboyTests.Components.DefaultLayout

  state :prefix, :string
  state :result, :string

  def init(_params, component, _server) do
    put_state(component, prefix: "room", result: "none")
  end

  def template do
    ~HOLO"""
    <p>Result: <strong id="result">{@result}</strong></p>
    <button id="run" $click="run">Run</button>
    """
  end

  def action(:run, _params, component) do
    [_match, number] = Regex.run(~r/#{component.state.prefix} (\d+)/, "go to room 42")

    put_state(component, :result, "found #{number}")
  end
end
