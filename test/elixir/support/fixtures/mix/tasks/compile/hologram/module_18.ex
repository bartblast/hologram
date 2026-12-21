# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module18 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module24
  alias Hologram.Test.Fixtures.Compiler.DynamicCallGate.Module3

  route "/hologram-test-fixtures-mix-tasks-compile-hologram-module18"

  layout Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module2

  state :module, :atom
  state :result, :any

  @impl Page
  def init(_params, component, _server) do
    put_state(component, :module, Module24)
  end

  @impl Page
  def template do
    ~HOLO""
  end

  # Both calls call __changeset__/0 on the module in state, through functions erlc inlines.
  @impl Page
  def action(:reflect, _params, component) do
    put_state(component, :result, Module3.through_inlined(component))
  end

  def action(:reflect_through_two, _params, component) do
    put_state(component, :result, Module3.through_two_inlined(component))
  end
end
