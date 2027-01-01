defmodule HologramFeatureTests.JavaScriptInterop.AwaitingStringCharsPage do
  use Hologram.Page
  use Hologram.JS

  alias HologramFeatureTests.AwaitingStructFixture

  route "/js-interop/awaiting-string-chars"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :string

  def init(_params, component, _server) do
    put_state(component, :result, "none")
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="run_to_string"> Run to_string/1 </button>
    </p>
    <p>
      Result: <strong id="result">{@result}</strong>
    </p>
    """
  end

  def action(:run_to_string, _params, component) do
    struct = %AwaitingStructFixture{task: JS.call(:Promise, :resolve, ["text of the task"])}

    put_state(component, :result, to_string(struct))
  end
end
