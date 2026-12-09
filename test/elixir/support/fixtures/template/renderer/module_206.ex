# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Template.Renderer.Module206 do
  use Hologram.Page

  route "/hologram-test-fixtures-template-renderer-module206"

  layout Hologram.Test.Fixtures.Template.Renderer.Module49

  state :name, :string

  derived :label, :string, fn name -> String.upcase(name) end

  @impl Page
  def init(_params, _component, server) do
    put_status(server, 404)
  end

  @impl Page
  def template do
    ~HOLO"label = {@label}"
  end
end
