defmodule HologramFeatureTests.FixedOptions.FixedPrettyFormatPage do
  use Hologram.Page

  import Hologram.Commons.TestUtils, only: [wrap_term: 1]

  route "/fixed-options/fixed-pretty-format"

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
      "~p"
      |> :io_lib.format([wrap_term({:numbers, Enum.to_list(1..40)})])
      |> IO.iodata_to_binary()

    put_state(component, :result, result)
  end
end
