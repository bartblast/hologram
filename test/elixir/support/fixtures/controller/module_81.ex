# credo:disable-for-this-file Credo.Check.Readability.Specs
# Its run queues operations and completes, then fails the content type check that follows the render.
defmodule Hologram.Test.Fixtures.Controller.Module81 do
  use Hologram.Page

  route "/hologram-test-fixtures-controller-module81"

  layout Hologram.Test.Fixtures.LayoutFixture

  middleware :enrich

  def enrich(server, _opts) do
    server
    |> put_broadcast({:instance, server.instance_id}, :middleware_action, text: "middleware")
    |> put_stash(:my_stash_key, "my_stash_value")
    |> put_subscription(:room_middleware)
  end

  @impl Page
  def init(_params, _component, server) do
    server
    |> put_broadcast({:instance, server.instance_id}, :init_action, text: "init")
    |> put_cookie("my_cookie_name", 123)
    |> put_response_header("content-type", "text/csv")
    |> put_response_header("x-my-header", "my_value")
    |> put_session("my_session_key", 456)
    |> put_subscription(:room_page)
    |> put_user_id(7)
  end

  @impl Page
  def template do
    ~HOLO"Module81"
  end
end
