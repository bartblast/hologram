defmodule Hologram.Test.Fixtures.Controller.Module62 do
  use Hologram.Page

  route "/hologram-test-fixtures-controller-module62"

  layout Hologram.Test.Fixtures.LayoutFixture

  # Fixture intentionally raises after queueing a broadcast and setting a status to exercise the
  # skip-on-raise path; Dialyzer flags this as no_return otherwise.
  @dialyzer {:no_return, init: 3}

  @impl Page
  def init(_params, _component, server) do
    server =
      server
      |> put_broadcast({:instance, server.instance_id}, :my_broadcast_action, text: "hi")
      |> put_status(:forbidden)

    raise "boom"
    server
  end

  @impl Page
  def template do
    ~HOLO""
  end
end
