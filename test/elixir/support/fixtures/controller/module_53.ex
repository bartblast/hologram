# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Controller.Module53 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.LayoutFixture

  route "/hologram-test-fixtures-controller-module53"

  layout LayoutFixture

  middleware :record_params

  def record_params(server, _opts) do
    put_stash(server, :middleware_params, server.params)
  end

  @impl Page
  def command(:my_command, _params, server) do
    put_action(server, :my_action, middleware_params: get_stash(server, :middleware_params))
  end

  @impl Page
  def template do
    ~HOLO"Module53"
  end
end
