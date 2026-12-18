defmodule HologramFeatureTests.RestoredCompiledFunPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  alias Hologram.UI.Link
  alias HologramFeatureTests.EmptyPage

  route "/restored-compiled-fun"

  layout HologramFeatureTests.Components.DefaultLayout

  state :multiplier, :any
  state :result, :any

  def init(_params, component, _server) do
    put_state(component, multiplier: nil, result: nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="put_multiplier"> Put multiplier </button>
      <button $click="call_multiplier"> Call multiplier </button>
    </p>
    <p>
      <Link to={EmptyPage}>Empty page link</Link>
      <a href="/external">External link</a>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  # The fun is made on the client: the server can't serialize a fun of a compiled Erlang module.
  def action(:put_multiplier, _params, component) do
    put_state(component, multiplier: :compiled_fixture.multiplier(3), result: :multiplier_put)
  end

  def action(:call_multiplier, _params, component) do
    put_state(component, :result, component.state.multiplier.(7))
  end
end
