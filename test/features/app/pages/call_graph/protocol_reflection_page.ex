# The scenarios on this page verify that reflection functions ship when the only code on the page that
# calls them is a struct's protocol implementation or an exception's message/1. They don't show which
# rule shipped the functions, since every schema's chunk also holds the ones another page calls on a
# module read from state. The compiler's unit tests cover the rules one by one. Client-reachable code
# on this page (template, actions) must not name the fixtures nor call a reflection function itself,
# otherwise the page's own calls ship the functions too.
defmodule HologramFeatureTests.CallGraph.ProtocolReflectionPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  alias HologramFeatureTests.ExceptionReflectionFixture
  alias HologramFeatureTests.OwnReflectionFixture
  alias HologramFeatureTests.ProtocolReflectionFixture
  alias HologramFeatureTests.ReflectionFixture

  route "/call-graph/protocol-reflection"

  layout HologramFeatureTests.Components.DefaultLayout

  state :error, :any
  state :own_struct, :any
  state :result, :any
  state :struct, :any

  def init(_params, component, _server) do
    put_state(component,
      error: %ExceptionReflectionFixture{schema_module: ReflectionFixture},
      own_struct: %OwnReflectionFixture{},
      result: nil,
      struct: %ProtocolReflectionFixture{schema_module: ReflectionFixture}
    )
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="print_struct"> Print struct </button>
      <button $click="read_message"> Read message </button>
      <button $click="print_own_struct"> Print own struct </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:print_own_struct, _params, component) do
    put_state(component, :result, to_string(component.state.own_struct))
  end

  def action(:print_struct, _params, component) do
    put_state(component, :result, to_string(component.state.struct))
  end

  def action(:read_message, _params, component) do
    put_state(component, :result, Exception.message(component.state.error))
  end
end
