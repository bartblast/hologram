defmodule HologramClusterTests.BrowserHelpersTest do
  # async: false - the peer shares one database with the other tests.
  use HologramClusterTests.TestCase, async: false

  import Hologram.Commons.TestUtils, only: [wrap_term: 1]

  alias Hologram.Auth.RoleGrant
  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias HologramClusterTests.Entities.User
  alias HologramClusterTests.RemoteTaskPage

  # Read here rather than in test/support, since starting Wallaby adds the run's marker to the
  # config after test/support is compiled.
  @chromedriver Application.compile_env(:wallaby, :chromedriver)

  # With it a visit returns before the page's async scripts have run.
  @eager_capabilities Map.put(@chromedriver[:capabilities], :pageLoadStrategy, "eager")

  # Long enough for a click that doesn't wait for the mount to be lost.
  @page_bundle_delay 2_000

  describe "visit/2" do
    @sessions [[capabilities: @eager_capabilities]]
    feature "a click right after a visit reaches a page that mounts late", %{session: session} do
      user_table = Mapper.table_name(User)
      role_grant_table = Mapper.table_name(RoleGrant)

      # One statement, since the role grant store references the user table.
      {:ok, _result} =
        Connection.query(
          ~s(TRUNCATE "hologram_data"."#{role_grant_table}", "hologram_data"."#{user_table}"),
          []
        )

      [peer] = start_peers(1)
      rpc(peer, DB, :create!, [User.new(%{email: "viewer@example.com"})])

      start_supervised!({Proxy, upstreams: [peer.port]})

      policy = fn %{path: path}, _cluster_facts ->
        if String.starts_with?(path, "/hologram/page-"), do: Process.sleep(@page_bundle_delay)

        peer.port
      end

      session
      |> put_routing_policy(policy)
      |> visit(RemoteTaskPage)
      |> click(button("Sign in viewer"))
      |> assert_text(css("#result"), "signed_in_viewer")
    end

    test "a path raises, since there's no page to wait for", %{session: session} do
      # wrap_term/1 keeps the Elixir 1.20+ type checker from flagging the path.
      assert_raise FunctionClauseError, fn -> visit(session, wrap_term("/remote-task")) end
    end
  end
end
