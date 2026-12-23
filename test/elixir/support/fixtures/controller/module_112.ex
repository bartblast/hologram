# credo:disable-for-this-file Credo.Check.Readability.Specs
# Its middleware signs the visitor in, and each run of its init/3 records who it ran as.
defmodule Hologram.Test.Fixtures.Controller.Module112 do
  use Hologram.Page

  alias Hologram.Auth.Context

  route "/hologram-test-fixtures-controller-module112"

  layout Hologram.Test.Fixtures.LayoutFixture

  middleware :sign_in

  def sign_in(server, _opts) do
    put_user_id(server, 7)
  end

  @impl Page
  def init(_params, component, server) do
    runs = Process.get(:module_112_runs, [])
    Process.put(:module_112_runs, [{server.user_id, Context.actor_user_id()} | runs])

    component
  end

  @impl Page
  def template do
    ~HOLO"Module112"
  end
end
