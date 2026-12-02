# Its run queues operations and completes, then its state can't be serialized into the response.
defmodule Hologram.Test.Fixtures.Controller.Module89 do
  use Hologram.Page

  route "/hologram-test-fixtures-controller-module89"

  layout Hologram.Test.Fixtures.LayoutFixture

  state :callback, :any

  @impl Page
  def init(_params, component, server) do
    new_component = put_state(component, :callback, fn -> :ok end)

    new_server =
      server
      |> put_broadcast({:instance, server.instance_id}, :init_action, text: "init")
      |> put_subscription(:room_page)
      |> put_user_id(7)

    {new_component, new_server}
  end

  @impl Page
  def template do
    ~HOLO"Module89"
  end
end
