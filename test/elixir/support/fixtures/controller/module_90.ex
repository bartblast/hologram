# Redirects to a page with a param that can't be cast.
defmodule Hologram.Test.Fixtures.Controller.Module90 do
  use Hologram.Page

  route "/hologram-test-fixtures-controller-module90"

  layout Hologram.Test.Fixtures.LayoutFixture

  @impl Page
  def init(_params, _component, server) do
    server
    |> put_broadcast({:instance, server.instance_id}, :init_action, text: "init")
    |> put_user_id(7)
    |> put_redirect("/hologram-test-fixtures-runtime-controller-module1/abc/ccc/222")
  end

  @impl Page
  def template do
    ~HOLO"Module90"
  end
end
