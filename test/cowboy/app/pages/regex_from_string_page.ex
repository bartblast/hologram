defmodule HologramCowboyTests.RegexFromStringPage do
  use Hologram.Page

  route "/regex-from-string"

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
    regex = Regex.compile!(component.state.prefix <> " (\\d+)")
    [_match, number] = Regex.run(regex, "go to room 42")

    put_state(component, :result, "found #{number}")
  end
end
