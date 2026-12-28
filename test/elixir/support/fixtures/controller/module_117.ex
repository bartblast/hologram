# credo:disable-for-this-file Credo.Check.Readability.Specs
# Its middleware and init/3 send the server struct they get to the process that runs them.
defmodule Hologram.Test.Fixtures.Controller.Module117 do
  use Hologram.Page

  route "/hologram-test-fixtures-controller-module117/:project_id"

  param :project_id, :integer
  param :filter, :atom, default: :all
  param :ratio, :float, default: 1.0
  param :tab, :string, default: "overview"

  layout Hologram.Test.Fixtures.LayoutFixture

  middleware :report_run

  def report_run(server, _opts) do
    send(self(), {:middleware_run, server})
    server
  end

  @impl Page
  def init(_params, component, server) do
    send(self(), {:init_run, server})
    component
  end

  @impl Page
  def template do
    ~HOLO"Module117"
  end
end
