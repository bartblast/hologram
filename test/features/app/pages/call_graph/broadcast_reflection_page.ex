# The scenarios on this page verify that reflection functions ship for the schemas a broadcast
# brings, when client code calls them on a module it reads from state rather than names. No code on
# this page may name the fixtures, server-executed code (init/3) included, otherwise the page's
# bundle holds the functions and the scenarios silently stop testing the schemas' chunks. Nor may
# this page or any other app code call __schema__/2 on a module it doesn't name: only the message/1 of
# BroadcastExceptionFixture does, otherwise the exception scenario silently stops testing it.
defmodule HologramFeatureTests.CallGraph.BroadcastReflectionPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/call-graph/broadcast-reflection"

  layout HologramFeatureTests.Components.DefaultLayout

  state :error, :any
  state :received, :string
  state :result, :any
  state :schema_module, :any

  def init(_params, component, server) do
    {
      put_state(component, error: nil, received: "nothing", result: nil, schema_module: nil),
      put_subscription(server, :broadcast_reflection)
    }
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="read_changeset"> Read __changeset__/0 </button>
      <button $click="read_schema_fields"> Read __schema__/1 </button>
      <button $click="read_message"> Read message </button>
    </p>
    <p>
      Received: <strong id="received">{@received}</strong>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:put_error, params, component) do
    put_state(component, error: params.error, received: "exception")
  end

  def action(:put_schema_module, params, component) do
    put_state(component, received: "schema module", schema_module: params.module)
  end

  def action(:put_schema_struct, params, component) do
    %schema_module{} = params.struct

    put_state(component, received: "schema struct", schema_module: schema_module)
  end

  def action(:read_changeset, _params, component) do
    schema_module = component.state.schema_module

    put_state(component, :result, schema_module.__changeset__())
  end

  def action(:read_message, _params, component) do
    put_state(component, :result, Exception.message(component.state.error))
  end

  def action(:read_schema_fields, _params, component) do
    schema_module = component.state.schema_module

    put_state(component, :result, schema_module.__schema__(:fields))
  end
end
