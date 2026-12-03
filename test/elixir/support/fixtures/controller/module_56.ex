defmodule Hologram.Test.Fixtures.Controller.Module56 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.Controller.Module4

  route "/hologram-test-fixtures-controller-module56"

  layout Hologram.Test.Fixtures.LayoutFixture

  @impl Page
  def init(_params, _component, server) do
    server
    |> put_cookie("my_cookie_name", 123)
    |> put_response_header("x-my-header", "my_value")
    |> put_session("my_session_key", 456)
    |> put_user_id(7)
    |> put_redirect(Module4)
  end

  @impl Page
  def template do
    ~HOLO"Module56"
  end
end
