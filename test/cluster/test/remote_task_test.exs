defmodule HologramClusterTests.RemoteTaskTest do
  # async: false - the peers share one database, and every scenario writes into it.
  use HologramClusterTests.TestCase, async: false

  alias Hologram.Auth.RoleGrant
  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias HologramClusterTests.Entities.User
  alias HologramClusterTests.RemoteTaskHelpers

  # Below the 60 seconds a test gets, so a missing message fails here rather than as a timeout.
  @receive_timeout 10_000

  setup do
    # One statement, since the role grant store references the user table.
    tables =
      Enum.map_join([RoleGrant, User], ", ", &~s("hologram_data"."#{Mapper.table_name(&1)}"))

    {:ok, _result} = Connection.query("TRUNCATE #{tables}", [])

    [request_peer, task_peer] = start_peers(2)

    rpc(request_peer, Application, :put_env, [:hologram_cluster_tests, :task_node, task_peer.node])

    rpc(request_peer, DB, :create!, [User.new(%{email: "viewer@example.com"})])
    other = rpc(request_peer, DB, :create!, [User.new(%{email: "other@example.com"})])

    [other: other, request_peer: request_peer, task_peer: task_peer]
  end

  # A node with only OTP's code, so Hologram.Auth.Context is undefined there.
  defp start_bare_peer do
    {:ok, _pid, node} =
      :peer.start_link(%{
        name: :peer.random_name(~c"bare"),
        host: ~c"127.0.0.1",
        args: [~c"-setcookie", Atom.to_charlist(Node.get_cookie())]
      })

    assert :erpc.call(node, :code, :which, [Hologram.Auth.Context]) == :non_existing

    node
  end

  # Hands back the session, since assert_text/3 returns the element it matched.
  defp click_and_expect(session, label, result) do
    session
    |> click(button(label))
    |> assert_text(css("#result"), result)

    session
  end

  # The whole tab is pinned to the request peer, so the work provably moves to another node.
  defp sign_in_viewer(session, request_peer) do
    start_supervised!({Proxy, upstreams: [request_peer.port]})
    token = Proxy.register_policy(fn _request_facts, _cluster_facts -> request_peer.port end)

    session
    |> visit("/external")
    |> set_cookie(Proxy.route_cookie(), token)
    |> visit("/remote-task")
    |> click_and_expect("Sign in viewer", "signed_in_viewer")
  end

  feature "a task a request starts on another node's supervisor is refused",
          %{session: session, request_peer: request_peer} do
    session
    |> sign_in_viewer(request_peer)
    |> click_and_expect("Supervised read", "supervised_read_refused")
  end

  feature "a task on another node's supervisor that carries the user reads as the user",
          %{session: session, request_peer: request_peer} do
    session
    |> sign_in_viewer(request_peer)
    |> click_and_expect("Carried read", "carried_read_hidden")
  end

  feature "a process a request spawns on another node is refused",
          %{session: session, request_peer: request_peer} do
    session
    |> sign_in_viewer(request_peer)
    |> click_and_expect("Spawned read", "spawned_read_refused")
  end

  feature "a function a request runs on another node through erpc is refused",
          %{session: session, request_peer: request_peer} do
    session
    |> sign_in_viewer(request_peer)
    |> click_and_expect("Erpc read", "erpc_read_refused")
  end

  feature "a task on another node's supervisor that claims trust reads every row",
          %{session: session, request_peer: request_peer} do
    session
    |> sign_in_viewer(request_peer)
    |> click_and_expect("Trusted read", "trusted_read_visible")
  end

  test "a task server code starts on another node's supervisor keeps the server's authority",
       %{other: other, request_peer: request_peer, task_peer: task_peer} do
    assert rpc(request_peer, RemoteTaskHelpers, :supervised_read, [task_peer.node, other.id]) ==
             "visible"
  end

  test "work a node without Hologram starts on another node keeps the server's authority",
       %{other: other, request_peer: request_peer} do
    bare_node = start_bare_peer()

    assert :erpc.call(bare_node, :erpc, :call, [
             request_peer.node,
             RemoteTaskHelpers,
             :read,
             [other.id]
           ]) == "visible"
  end

  test "a process spawned on another node by a process that has since ended is refused",
       %{other: other, request_peer: request_peer, task_peer: task_peer} do
    {starter, reader} =
      rpc(request_peer, RemoteTaskHelpers, :spawn_reader_and_end, [task_peer.node, other.id])

    monitor = Process.monitor(starter)
    assert_receive {:DOWN, ^monitor, :process, ^starter, _reason}, @receive_timeout

    send(reader, {:read, self()})

    assert_receive {:read_result, ^reader, result}, @receive_timeout
    assert result == "refused"
  end
end
