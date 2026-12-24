# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module55 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module24
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module56

  route "/hologram-test-fixtures-compiler-callgraph-module55"

  layout Hologram.Test.Fixtures.LayoutFixture

  state :error, :any
  state :result, :string

  def init(_params, component, _server) do
    put_state(component, error: %Module56{schema: Module24})
  end

  def template do
    ~HOLO"Module55 template"
  end

  # Only the exception's message/1 calls a reflection function of the schema.
  def action(:print, _params, component) do
    put_state(component, :result, Exception.message(component.state.error))
  end
end
