# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Controller.Module67 do
  use Hologram.Page

  route "/hologram-test-fixtures-controller-module67/:my_param"

  param :my_param, :string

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
    |> put_action(:my_action)
    |> put_broadcast({:instance, server.instance_id}, :init_action, text: "init")
    |> put_broadcast(:room_error_page, :echoed_action, text: "echoed")
    |> put_broadcast(:room_page, :unechoed_action, text: "unechoed")
    |> put_cookie("my_cookie_name", 123)
    |> put_response_header("content-security-policy", "default-src 'none'")
    |> put_response_header("content-type", "text/csv")
    |> put_response_header("x-my-header", "my_value")
    |> put_session("my_session_key", 456)
    |> put_subscription(:room_page)
    |> put_user_id(7)
    |> put_status(:forbidden)
  end

  @impl Page
  def template do
    ~HOLO"Module67"
  end
end
