# credo:disable-for-this-file Credo.Check.Readability.Specs
# A page whose client code builds and inspects an entity type's struct.
defmodule Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module13 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module12
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module2

  route "/hologram-test-fixtures-mix-tasks-compile-hologram-module13"

  layout Module2

  state :text, :string

  @impl Page
  def init(_params, component, _server) do
    put_state(component, :text, "")
  end

  @impl Page
  def action(:build, _params, component) do
    put_state(component, :text, inspect(%Module12{label: "abc"}))
  end

  @impl Page
  def template do
    ~HOLO""
  end
end
