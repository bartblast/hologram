defmodule HologramCowboyTests.RegexInStatePage do
  use Hologram.Page

  route "/regex-in-state"

  layout HologramCowboyTests.Components.DefaultLayout

  state :regex, :any
  state :result, :string

  # The page's only regex is made here, on the server, so its client code makes none.
  def init(_params, component, _server) do
    put_state(component, regex: ~r/room (\d+)/, result: "none")
  end

  def template do
    ~HOLO"""
    <p>Result: <strong id="result">{@result}</strong></p>
    <button id="run" $click="run">Run</button>
    """
  end

  def action(:run, _params, component) do
    [_match, number] = Regex.run(component.state.regex, "go to room 42")

    put_state(component, :result, "found #{number}")
  end
end
