# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Controller.Module6 do
  use Hologram.Component
  alias Hologram.Component.Action
  alias Hologram.Test.Fixtures.Entity.Module15

  @impl Component
  def command(:my_command_a, _params, server) do
    %{server | next_action: nil}
  end

  def command(:my_command_b, %{a: a, b: b}, server) do
    action = %Action{
      name: :my_action_b,
      params: %{c: a + b},
      target: nil
    }

    %{server | next_action: action}
  end

  def command(:my_command_c, %{a: a, b: b}, server) do
    action = %Action{
      name: :my_action_c,
      params: %{c: a + b},
      target: "my_target_2"
    }

    %{server | next_action: action}
  end

  def command(:my_command_with_action_holding_struct, _params, server) do
    put_action(server, :my_action, date: ~D[2026-10-05])
  end

  def command(:my_command_with_cookies, _params, server) do
    put_cookie(server, "my_cookie_name", "my_cookie_value")
  end

  def command(:my_command_with_content_security_policy, _params, server) do
    put_response_header(server, "content-security-policy", "script-src 'self'")
  end

  def command(:my_command_with_content_type, _params, server) do
    put_response_header(server, "content-type", "text/plain")
  end

  def command(:my_command_with_response_header, _params, server) do
    put_response_header(server, "x-my-header", "my_value")
  end

  def command(:my_command_with_session, _params, server) do
    put_session(server, "my_session_key", "my_session_value")
  end

  def command(:my_command_without_cookies, _params, server) do
    %{server | next_action: nil}
  end

  def command(:my_command_reporting_run, _params, server) do
    send(self(), :my_command_reporting_run_ran)

    %{server | next_action: nil}
  end

  def command(:my_command_without_session, _params, server) do
    %{server | next_action: nil}
  end

  def command(:my_command_accessing_cid, _params, server) do
    put_action(server, :my_action_echoing_cid, cid: server.cid)
  end

  def command(:my_command_accessing_cookie, _params, server) do
    put_action(server, get_cookie(server, "my_cookie_name"))
  end

  def command(:my_command_accessing_instance_id, _params, server) do
    put_action(server, :my_action_echoing_instance_id, instance_id: server.instance_id)
  end

  def command(:my_command_accessing_session, _params, server) do
    put_action(server, get_session(server, "my_session_key"))
  end

  def command(:my_command_accessing_subscriptions, _params, server) do
    put_action(server, :my_action_echoing_subscriptions, subscriptions: server.subscriptions)
  end

  def command(:my_command_changing_user_id, _params, server) do
    %{server | user_id: 7}
  end

  def command(:my_command_setting_false_user_id, _params, server) do
    %{server | user_id: false}
  end

  def command(:my_command_changing_user_id_then_raising, _params, server) do
    server = %{server | user_id: 7}
    raise "boom"
    server
  end

  def command(:my_command_deleting_subscription, _params, server) do
    delete_subscription(server, :room_a)
  end

  def command(:my_command_deleting_subscription_and_broadcasting, _params, server) do
    server
    |> delete_subscription(:room_a)
    |> put_broadcast(:room_a, :test_action)
  end

  def command(:my_command_putting_subscription_and_broadcasting, _params, server) do
    server
    |> put_subscription(:room_a)
    |> put_broadcast(:room_a, :test_action)
  end

  def command(:my_command_deleting_subscription_then_raising, _params, server) do
    server = delete_subscription(server, :room_a)
    raise "boom"
    server
  end

  def command(:my_command_putting_and_deleting_subscriptions, _params, server) do
    server
    |> put_subscription(:room_b)
    |> delete_subscription(:room_a)
  end

  def command(:my_command_putting_subscription, _params, server) do
    put_subscription(server, :room_a)
  end

  def command(:my_command_putting_subscription_then_raising, _params, server) do
    server = put_subscription(server, :room_a)
    raise "boom"
    server
  end

  def command(:my_command_queueing_broadcast, _params, server) do
    put_broadcast(server, {:instance, server.instance_id}, :my_broadcast_action, text: "hi")
  end

  def command(:my_command_queueing_broadcast_then_raising, _params, server) do
    put_broadcast(server, {:instance, server.instance_id}, :my_broadcast_action, text: "hi")
    raise "boom"
  end

  def command(:my_command_returning_entity_row, _params, server) do
    row = %Module15{
      id: "test-id-6",
      label: "Report",
      secret_note: "note_secret_v5",
      token: "tok_H2sB"
    }

    action = %Action{
      name: :my_action_receiving_entity_row,
      params: %{row: row},
      target: nil
    }

    %{server | next_action: action}
  end

  def command(:my_command_self_echo_broadcast_only, _params, server) do
    put_broadcast(server, :room_a, :test_action, text: "hi")
  end

  def command(:my_command_self_echo_two_channels, _params, server) do
    server
    |> put_broadcast(:room_b, :second)
    |> put_broadcast(:room_a, :first)
  end

  def command(:my_command_self_echo_holding_struct, _params, server) do
    server
    |> put_subscription({:instance, server.instance_id})
    |> put_broadcast({:instance, server.instance_id}, :test_action, time: ~T[12:34:56])
  end

  def command(:my_command_self_echo_put_broadcast_subscribed, _params, server) do
    server
    |> put_subscription({:instance, server.instance_id})
    |> put_broadcast({:instance, server.instance_id}, :test_action, text: "hi")
  end

  def command(:my_command_self_echo_put_broadcast_unsubscribed, _params, server) do
    put_broadcast(server, {:instance, "other-instance"}, :test_action, text: "hi")
  end

  @impl Component
  def template do
    ~HOLO""
  end
end
