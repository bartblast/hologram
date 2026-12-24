defmodule HologramFeatureTests.FixedOptions.FixedFormatPage do
  use Hologram.Page

  import Hologram.Commons.TestUtils, only: [wrap_term: 1]

  route "/fixed-options/fixed-format"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :string

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  # The result isn't inspected, so that only the action can bring printing code into the bundle.
  def template do
    ~HOLO"""
    <p>
      <button $click="format"> Format </button>
    </p>
    <p>Result:</p>
    <pre id="result">{@result}</pre>
    """
  end

  def action(:format, _params, component) do
    result =
      "~s, ~w, ~w and ~w"
      |> :io_lib.format([
        "text",
        wrap_term(:atom),
        wrap_term(:"quoted atom"),
        wrap_term({1.5, [:nested]})
      ])
      |> IO.iodata_to_binary()

    put_state(component, :result, result)
  end
end
