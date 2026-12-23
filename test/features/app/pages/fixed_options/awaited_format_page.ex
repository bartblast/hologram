defmodule HologramFeatureTests.FixedOptions.AwaitedFormatPage do
  use Hologram.Page
  use Hologram.JS

  import Hologram.Commons.TestUtils, only: [wrap_term: 1]

  js_import from: "../actions/helpers.mjs", as: :helpers

  route "/fixed-options/awaited-format"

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
    :helpers
    |> JS.call(:slowValue, [10])
    |> Task.await()

    result =
      "~p"
      |> :io_lib.format([wrap_term({:numbers, Enum.to_list(1..40)})])
      |> IO.iodata_to_binary()

    put_state(component, :result, result)
  end
end
