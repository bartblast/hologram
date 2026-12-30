# credo:disable-for-this-file Credo.Check.Readability.Specs
# Its middleware ends the command with the response the command's params name.
defmodule Hologram.Test.Fixtures.Controller.Module113 do
  use Hologram.Component

  alias Hologram.Test.Fixtures.Controller.Module4

  middleware :end_command

  def end_command(server, _opts) do
    end_with(server, server.params.response)
  end

  @impl Component
  def command(:my_command, _params, _server) do
    raise "command must not run when middleware produces a terminal response"
  end

  @impl Component
  def template do
    ~HOLO""
  end

  defp change_subscriptions(server) do
    server
    |> put_subscription(:room_b)
    |> delete_subscription(:room_a)
  end

  defp end_with(server, :forbidden_with_body) do
    server
    |> put_response_header("content-type", "text/plain")
    |> put_response_body("answered by middleware")
    |> put_status(403)
  end

  defp end_with(server, :forbidden_with_subscription_and_broadcast) do
    server
    |> subscribe_and_broadcast()
    |> put_status(403)
  end

  defp end_with(server, :forbidden_with_subscription_changes) do
    server
    |> change_subscriptions()
    |> put_response_header("content-type", "text/plain")
    |> put_response_header("x-my-header", "my_value")
    |> put_response_body("answered by middleware")
    |> put_status(403)
  end

  defp end_with(server, :moved_with_subscription_changes) do
    server
    |> change_subscriptions()
    |> put_status(301)
  end

  defp end_with(server, :no_content) do
    put_status(server, 204)
  end

  defp end_with(server, :no_content_with_subscription_and_broadcast) do
    server
    |> subscribe_and_broadcast()
    |> put_status(204)
  end

  defp end_with(server, :no_content_with_subscription_changes) do
    server
    |> change_subscriptions()
    |> put_status(204)
  end

  defp end_with(server, :not_modified) do
    put_status(server, 304)
  end

  defp end_with(server, :not_modified_with_subscription_changes) do
    server
    |> change_subscriptions()
    |> put_status(304)
  end

  defp end_with(server, :ok_with_body) do
    server
    |> put_response_header("content-type", "text/plain")
    |> put_response_body("answered by middleware")
    |> put_status(200)
  end

  defp end_with(server, :redirect_to_invalid_text) do
    server
    |> put_broadcast({:instance, server.instance_id}, :my_broadcast_action, text: "hi")
    |> put_user_id(7)
    |> put_redirect(<<"https://example.com/", 255>>)
  end

  defp end_with(server, :redirect_to_other_site) do
    put_redirect(server, "https://example.com" <> Module4.__route__())
  end

  defp end_with(server, :redirect_to_page) do
    put_redirect(server, "/hologram-test-fixtures-runtime-controller-module1/111/ccc/222")
  end

  defp end_with(server, :redirect_to_relative_path) do
    "/" <> path = Module4.__route__()
    put_redirect(server, path)
  end

  defp end_with(server, :redirect_to_unowned_path) do
    put_redirect(server, "/no-such-page")
  end

  defp end_with(server, :redirect_with_broadcast) do
    server
    |> put_broadcast({:instance, server.instance_id}, :my_broadcast_action, text: "hi")
    |> put_redirect(Module4)
  end

  defp end_with(server, :redirect_with_decorations) do
    server
    |> put_cookie("my_cookie_name", 123)
    |> put_response_header("content-encoding", "gzip")
    |> put_response_header("content-type", "text/html")
    |> put_response_header("x-my-header", "my_value")
    |> put_session("my_session_key", 456)
    |> put_redirect(Module4)
  end

  defp end_with(server, :redirect_with_status) do
    server
    |> put_redirect(Module4)
    |> put_status(303)
  end

  defp end_with(server, :redirect_with_subscription_and_broadcast) do
    server
    |> subscribe_and_broadcast()
    |> put_redirect(Module4)
  end

  defp end_with(server, :redirect_with_subscription_changes) do
    server
    |> change_subscriptions()
    |> put_redirect(Module4)
  end

  # The target page's param can't be cast.
  defp end_with(server, :redirect_with_uncastable_param) do
    server
    |> change_subscriptions()
    |> put_broadcast({:instance, server.instance_id}, :my_broadcast_action, text: "hi")
    |> put_user_id(7)
    |> put_redirect("/hologram-test-fixtures-runtime-controller-module1/abc/ccc/222")
  end

  defp subscribe_and_broadcast(server) do
    server
    |> put_subscription(:room_b)
    |> put_broadcast(:room_b, :my_broadcast_action, text: "hi")
  end
end
