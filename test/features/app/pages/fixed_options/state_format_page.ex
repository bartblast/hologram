defmodule HologramFeatureTests.FixedOptions.StateFormatPage do
  use Hologram.Page

  import Hologram.Commons.TestUtils, only: [wrap_term: 1]

  route "/fixed-options/state-format"

  layout HologramFeatureTests.Components.DefaultLayout

  state :format, :string
  state :result, :string

  def init(_params, component, _server) do
    put_state(component, format: "~p", result: nil)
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
      component.state.format
      |> :io_lib.format([wrap_term({:numbers, Enum.to_list(1..40)})])
      |> IO.iodata_to_binary()

    put_state(component, :result, result)
  end
end
