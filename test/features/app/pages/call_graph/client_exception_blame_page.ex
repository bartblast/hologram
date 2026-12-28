# The scenario on this page verifies that an exception's blame/2 ships with client code that names the
# exception. The server must not send the exception fixture to the browser, as its blame/2 would then
# come in a chunk too, and the scenario would silently stop testing that.
defmodule HologramFeatureTests.CallGraph.ClientExceptionBlamePage do
  use Hologram.Page

  alias HologramFeatureTests.ClientExceptionBlameFixture

  route "/call-graph/client-exception-blame"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="blame"> Blame </button>
    </p>
    <p>
      Result: <strong id="result">{@result}</strong>
    </p>
    """
  end

  def action(:blame, _params, component) do
    result =
      try do
        raise ClientExceptionBlameFixture, message: "from action"
      rescue
        error ->
          {blamed, _stacktrace} = Exception.blame(:error, error, __STACKTRACE__)
          Exception.message(blamed)
      end

    put_state(component, :result, result)
  end
end
