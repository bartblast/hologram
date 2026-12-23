defmodule HologramFeatureTests.FixedOptions.CapitalizePage do
  use Hologram.Page

  import Hologram.Commons.TestUtils, only: [wrap_term: 1]

  route "/fixed-options/capitalize"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :string

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  # The result isn't inspected, so that only the action can bring printing code into the bundle.
  def template do
    ~HOLO"""
    <p>
      <button $click="capitalize"> Capitalize </button>
    </p>
    <p>Result:</p>
    <pre id="result">{@result}</pre>
    """
  end

  def action(:capitalize, _params, component) do
    result =
      "ΣΟΦΙΑ"
      |> wrap_term()
      |> String.capitalize()

    put_state(component, :result, result)
  end
end
