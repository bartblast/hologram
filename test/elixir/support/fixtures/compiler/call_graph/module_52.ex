# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module52 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module24
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Protocol2

  route "/hologram-test-fixtures-compiler-callgraph-module52"

  layout Hologram.Test.Fixtures.LayoutFixture

  state :held, :any
  state :result, :any
  state :schema, :atom

  def init(_params, component, _server) do
    put_state(component, :schema, Module24)
  end

  def template do
    ~HOLO"Module52 template"
  end

  # The page names no struct type with an implementation of the protocol: a broadcast brings it one,
  # and a synced row the other.
  def action(:receive, _params, component) do
    put_state(component, :result, Protocol2.my_fun(component.state.held))
  end
end
