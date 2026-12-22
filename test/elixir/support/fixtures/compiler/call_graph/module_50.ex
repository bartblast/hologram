# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module50 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module24
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module51

  route "/hologram-test-fixtures-compiler-callgraph-module50"

  layout Hologram.Test.Fixtures.LayoutFixture

  state :result, :string
  state :wrapper, :map

  def init(_params, component, _server) do
    put_state(component, wrapper: %Module51{schema: Module24})
  end

  def template do
    ~HOLO"Module50 template"
  end

  # Only the struct's String.Chars implementation calls a reflection function of the schema.
  def action(:print, _params, component) do
    put_state(component, :result, to_string(component.state.wrapper))
  end
end
