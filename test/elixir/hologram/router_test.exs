defmodule Hologram.RouterTest do
  use Hologram.Test.BasicCase, async: false

  import ExUnit.CaptureLog
  import Hologram.Router
  import Hologram.Test.Stubs
  import Mox

  alias Hologram.Assets.PathRegistry, as: AssetPathRegistry
  alias Hologram.Commons.ETS
  alias Hologram.Controller
  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.LiveReload
  alias Hologram.Migrator.Dev
  alias Hologram.Realtime
  alias Hologram.Realtime.Handshake
  alias Hologram.Realtime.InstanceToken
  alias Hologram.Realtime.SSE
  alias Hologram.Reflection
  alias Hologram.Router.SearchTree
  alias Hologram.Runtime.CSRFProtection
  alias Hologram.Test.Fixtures.Router.Module1
  alias Hologram.Test.Fixtures.Router.Module2

  use_module_stub :asset_manifest_cache
  use_module_stub :asset_path_registry
  use_module_stub :chunk_registry
  use_module_stub :page_digest_registry
  use_module_stub :page_module_resolver

  # An error page is defined inline rather than in a file fixture, because a file fixture would be an
  # error page of the app the compile.hologram Mix task tests compile.
  defmodule ErrorPage1 do
    use Hologram.ErrorPage

    status 404

    layout Hologram.Test.Fixtures.LayoutFixture

    @impl Page
    def template, do: ~HOLO""
  end

  # Defined inline too, because its route matches any path with one segment.
  defmodule Page1 do
    use Hologram.Page

    route "/:file_name"

    param :file_name, :string

    layout Hologram.Test.Fixtures.LayoutFixture

    @impl Page
    def template, do: ~HOLO"Page1, file_name = {@file_name}"
  end

  # Its route is matched before the one of Page1 for the same path.
  defmodule Page2 do
    use Hologram.Page

    route "/router-test-static"

    layout Hologram.Test.Fixtures.LayoutFixture

    @impl Page
    def template, do: ~HOLO"Page2"
  end

  @page_modules Reflection.list_pages()

  setup :set_mox_global

  setup do
    original_hologram_start_flag = System.get_env("HOLOGRAM_START")
    System.put_env("HOLOGRAM_START", "1")

    # Tests running in or outside dev set HOLOGRAM_ENV, and the env the run had comes back after.
    original_hologram_env = System.get_env("HOLOGRAM_ENV")

    on_exit(fn ->
      if original_hologram_start_flag do
        System.put_env("HOLOGRAM_START", original_hologram_start_flag)
      else
        System.delete_env("HOLOGRAM_START")
      end

      if original_hologram_env do
        System.put_env("HOLOGRAM_ENV", original_hologram_env)
      else
        System.delete_env("HOLOGRAM_ENV")
      end
    end)

    setup_asset_path_registry(AssetPathRegistryStub)
    AssetPathRegistry.register("hologram/runtime.js", "/hologram/runtime-1234567890abcdef.js")

    setup_asset_manifest_cache(AssetManifestCacheStub)

    setup_chunk_registry(ChunkRegistryStub)

    # Every page of the test build preloads no chunk.
    Enum.each(@page_modules, &ETS.put(ChunkRegistryStub.ets_table_name(), {:page, &1}, []))

    setup_page_digest_registry(PageDigestRegistryStub)

    setup_page_module_resolver(PageModuleResolverStub)

    wait_for_process_cleanup(Hologram.PubSub)
    start_supervised!({Phoenix.PubSub, name: Hologram.PubSub})

    wait_for_process_cleanup(Hologram.Realtime.SubscriptionRegistry)
    start_supervised!(Hologram.Realtime.SubscriptionRegistry)

    wait_for_process_cleanup(Handshake)
    start_supervised!(Handshake)

    :ok
  end

  defp assert_passed_on(conn) do
    assert conn.halted == false
    assert conn.resp_body == nil
    assert conn.state == :unset
    assert conn.status == nil
  end

  # The body of a page request, as Plug.Parsers leaves it when it has parsed it upstream.
  defp page_request_json do
    [
      2,
      %{
        "t" => "m",
        "d" => [
          ["aclient_claimed_sub_keys", %{"t" => "l", "d" => []}],
          ["ainstance_id", "b074657374696e7374616e6365"],
          [
            "b0#{Base.encode16("instance_token", case: :lower)}",
            "b0#{Base.encode16(InstanceToken.issue("testinstance"), case: :lower)}"
          ]
        ]
      }
    ]
  end

  describe "bundles" do
    # The router serves the bundles from Hologram's own build dir, which can't be stubbed, so each
    # test writes a bundle there under a name of its own and removes it afterwards.
    setup do
      bundles_dir = Reflection.bundles_dir()
      File.mkdir_p!(bundles_dir)

      file_name = "runtime-#{System.unique_integer([:positive])}.js"
      file_path = Path.join(bundles_dir, file_name)

      File.write!(file_path, "my_bundle_content")
      File.write!(file_path <> ".gz", "my_gzip_copy_content")

      on_exit(fn ->
        File.rm(file_path)
        File.rm(file_path <> ".gz")
      end)

      [file_name: file_name]
    end

    test "serves a bundle from the bundles dir", %{file_name: file_name} do
      conn =
        :get
        |> Plug.Test.conn("/hologram/#{file_name}")
        |> call([])

      assert conn.halted == true
      assert conn.status == 200
      assert conn.resp_body == "my_bundle_content"
      assert Plug.Conn.get_resp_header(conn, "content-type") == ["text/javascript"]
      assert Plug.Conn.get_resp_header(conn, "vary") == ["Accept-Encoding"]
    end

    test "serves the gzip copy of a bundle to a client that accepts gzip", %{file_name: file_name} do
      conn =
        :get
        |> Plug.Test.conn("/hologram/#{file_name}")
        |> Plug.Conn.put_req_header("accept-encoding", "gzip")
        |> call([])

      assert conn.status == 200
      assert conn.resp_body == "my_gzip_copy_content"
      assert Plug.Conn.get_resp_header(conn, "content-encoding") == ["gzip"]
      assert Plug.Conn.get_resp_header(conn, "content-type") == ["text/javascript"]
      assert Plug.Conn.get_resp_header(conn, "vary") == ["Accept-Encoding"]

      assert Plug.Conn.get_resp_header(conn, "cache-control") == [
               "public, max-age=31536000, immutable"
             ]
    end

    test "lets the client cache a bundle for good", %{file_name: file_name} do
      conn =
        :get
        |> Plug.Test.conn("/hologram/#{file_name}")
        |> call([])

      assert Plug.Conn.get_resp_header(conn, "cache-control") == [
               "public, max-age=31536000, immutable"
             ]
    end

    test "lets the client cache a bundle for good when it revalidates", %{file_name: file_name} do
      [etag] =
        :get
        |> Plug.Test.conn("/hologram/#{file_name}")
        |> call([])
        |> Plug.Conn.get_resp_header("etag")

      conn =
        :get
        |> Plug.Test.conn("/hologram/#{file_name}")
        |> Plug.Conn.put_req_header("if-none-match", etag)
        |> call([])

      assert conn.status == 304

      assert Plug.Conn.get_resp_header(conn, "cache-control") == [
               "public, max-age=31536000, immutable"
             ]
    end

    test "serves the data model bundle, for good" do
      file_name = "data-model-#{System.unique_integer([:positive])}.js"
      file_path = Path.join(Reflection.bundles_dir(), file_name)

      File.write!(file_path, "my_data_model_bundle_content")
      on_exit(fn -> File.rm(file_path) end)

      conn =
        :get
        |> Plug.Test.conn("/hologram/#{file_name}")
        |> call([])

      assert conn.status == 200
      assert conn.resp_body == "my_data_model_bundle_content"

      assert Plug.Conn.get_resp_header(conn, "cache-control") == [
               "public, max-age=31536000, immutable"
             ]
    end

    test "passes a request for a missing bundle on" do
      conn =
        :get
        |> Plug.Test.conn("/hologram/runtime-22222222.js")
        |> call([])

      assert conn.halted == false
      assert conn.resp_body == nil
      assert conn.state == :unset
      assert conn.status == nil
    end
  end

  describe "/hologram/command" do
    test "routes POST command request whose body Plug.Parsers left unread" do
      {masked_csrf_token, unmasked_csrf_token} = CSRFProtection.generate_tokens()

      Code.ensure_loaded!(Module2)

      body =
        ~s([4,{"t":"m","d":[["ainstance_id","stest-instance"],) <>
          ~s(["sinstance_token","s#{InstanceToken.issue("test-instance")}"],["amodule","a#{Module2}"],) <>
          ~s(["aname","amy_command"],["aparams",{"t":"m","d":[]}],) <>
          ~s(["asub_receipts",{"t":"l","d":[]}],["atarget","smy_target"]]}])

      conn =
        :post
        |> Plug.Test.conn("/hologram/command", body)
        |> Plug.Test.init_test_session(%{CSRFProtection.session_key() => unmasked_csrf_token})
        |> Plug.Conn.put_req_header("x-csrf-token", masked_csrf_token)
        |> call([])

      assert conn.halted == true
      assert conn.status == 200
      assert %{"action" => [4, "anil"], "status" => 1} = Jason.decode!(conn.resp_body)
    end

    test "routes POST command request whose body Plug.Parsers parsed" do
      {masked_csrf_token, unmasked_csrf_token} = CSRFProtection.generate_tokens()

      # A command reaches a component the server rendered, so its module, and the command name
      # the request carries, are loaded.
      Code.ensure_loaded!(Module2)

      # Simulate that JSON has already been parsed upstream by Plug.Parsers
      parsed_json = [
        2,
        %{
          "t" => "m",
          "d" => [
            ["ainstance_id", "b074657374696e7374616e6365"],
            [
              "b0#{Base.encode16("instance_token", case: :lower)}",
              "b0#{Base.encode16(InstanceToken.issue("testinstance"), case: :lower)}"
            ],
            ["amodule", "a#{Module2}"],
            ["aname", "amy_command"],
            ["aparams", %{"t" => "m", "d" => []}],
            ["asub_receipts", %{"t" => "l", "d" => []}],
            ["atarget", "b0746573745f746172676574"]
          ]
        }
      ]

      conn =
        :post
        |> Plug.Test.conn("/hologram/command", "")
        |> Plug.Test.init_test_session(%{CSRFProtection.session_key() => unmasked_csrf_token})
        |> Map.put(:body_params, %{"_json" => parsed_json})
        |> Plug.Conn.put_req_header("x-csrf-token", masked_csrf_token)
        |> call([])

      assert Jason.decode!(conn.resp_body) == %{
               "action" => [4, "anil"],
               "chunks" => [],
               "selfEchoChannels" => [4, %{"t" => "l", "d" => []}],
               "selfEchoes" => [4, %{"t" => "l", "d" => []}],
               "status" => 1,
               "subReceiptAdds" => [4, %{"t" => "l", "d" => []}],
               "subReceiptDrops" => [4, %{"t" => "l", "d" => []}],
               "subReceiptDropsRefused" => false
             }
    end
  end

  describe "/hologram/dev/database" do
    setup do
      # Loaded, so its calls can be counted.
      Code.ensure_loaded!(Dev)

      on_exit(fn -> :persistent_term.erase({Dev, :status}) end)
    end

    test "answers GET with whether the dev database is in step, in dev" do
      System.put_env("HOLOGRAM_ENV", "dev")
      :persistent_term.put({Dev, :status}, :mismatch)

      conn =
        :get
        |> Plug.Test.conn("/hologram/dev/database")
        |> call([])

      assert conn.status == 200
      assert Jason.decode!(conn.resp_body) == %{"in_step" => false}
    end

    test "routes POST to the generator run, in dev" do
      System.put_env("HOLOGRAM_ENV", "dev")

      count =
        count_calls({Dev, :run, 0}, fn ->
          conn =
            :post
            |> Plug.Test.conn("/hologram/dev/database", "")
            |> Plug.Test.init_test_session(%{})
            |> call([])

          # Refused for the missing CSRF token, which the controller checks before it runs.
          assert conn.status == 403
        end)

      assert count == 0
    end

    test "answers GET with 404 outside dev" do
      System.put_env("HOLOGRAM_ENV", "test")

      conn =
        :get
        |> Plug.Test.conn("/hologram/dev/database")
        |> call([])

      assert conn.status == 404
      assert conn.halted
    end

    test "answers POST with 404 outside dev" do
      System.put_env("HOLOGRAM_ENV", "test")

      count =
        count_calls({Dev, :run, 0}, fn ->
          conn =
            :post
            |> Plug.Test.conn("/hologram/dev/database", "")
            |> Plug.Test.init_test_session(%{})
            |> call([])

          assert conn.status == 404
          assert conn.halted
        end)

      assert count == 0
    end

    # The router leaves the wait for the data model to the controller, which waits after the token
    # check.
    test "runs with a valid CSRF token, waiting on the data model once, in dev" do
      System.put_env("HOLOGRAM_ENV", "dev")
      {masked_csrf_token, unmasked_csrf_token} = CSRFProtection.generate_tokens()

      runs =
        count_calls({Dev, :run, 0}, fn ->
          waits =
            count_calls({LiveReload, :await_model, 0}, fn ->
              conn =
                :post
                |> Plug.Test.conn("/hologram/dev/database", "")
                |> Plug.Test.init_test_session(%{
                  CSRFProtection.session_key() => unmasked_csrf_token
                })
                |> Plug.Conn.put_req_header("x-csrf-token", masked_csrf_token)
                |> call([])

              assert conn.status == 200
              assert %{"result" => _result} = Jason.decode!(conn.resp_body)
            end)

          assert waits == 1
        end)

      assert runs == 1
    end
  end

  describe "/hologram/identity-tag" do
    test "routes GET identity tag request" do
      conn =
        :get
        |> Plug.Test.conn("/hologram/identity-tag")
        |> Plug.Test.init_test_session(%{})
        |> call([])

      assert conn.status == 204
      assert [_identity_tag] = Plug.Conn.get_resp_header(conn, "hologram-identity-tag")
    end
  end

  # Where the client of an earlier release asks for a page.
  describe "/hologram/page" do
    # Asks with a valid page request, so that only the address can refuse it.
    defp request_page_by_module(module_str, query_string \\ "") do
      :post
      |> Plug.Test.conn("/hologram/page/#{module_str}?#{query_string}", "")
      |> Plug.Test.init_test_session(%{})
      |> Map.put(:body_params, %{"_json" => page_request_json()})
      |> call([])
    end

    defp assert_refused(conn, status) do
      assert conn.halted
      assert conn.resp_body == ""
      assert conn.status == status
      assert Plug.Conn.get_resp_header(conn, "cache-control") == ["no-store"]
      assert Plug.Conn.get_resp_header(conn, "hologram-page-data") == []
    end

    test "refuses a request for a page, which isn't run" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module1, :dummy_module_1_digest)

      count =
        count_calls({Controller, :handle_subsequent_page_request, 2}, fn ->
          "Hologram.Test.Fixtures.Router.Module1"
          |> request_page_by_module("a=123&b=xyz")
          |> assert_refused(409)
        end)

      assert count == 0
    end

    test "refuses a request for an unknown module" do
      "Hologram.RouterTest.UnknownPage#{System.unique_integer([:positive])}"
      |> request_page_by_module()
      |> assert_refused(409)
    end

    test "refuses a request for an error page" do
      "Hologram.RouterTest.ErrorPage1"
      |> request_page_by_module("status=404")
      |> assert_refused(409)
    end
  end

  describe "/hologram/ping" do
    test "routes GET ping request" do
      conn =
        :get
        |> Plug.Test.conn("/hologram/ping")
        |> call([])

      assert conn.resp_body == "pong"
    end
  end

  describe "/hologram/sse" do
    test "returns 401 when no Hologram session ID is present" do
      conn =
        :get
        |> Plug.Test.conn("/hologram/sse")
        |> Plug.Test.init_test_session(%{})
        |> call([])

      assert conn.halted == true
      assert conn.status == 401
      assert conn.resp_body == "Unauthorized"
    end

    test "opens an SSE stream when a Hologram session ID is present" do
      instance_id = "test-instance-id"
      session_id = "some-session-id"
      handshake_id = "test-handshake-#{:erlang.unique_integer([:positive])}"

      Handshake.insert(
        handshake_id,
        [],
        {instance_id, session_id, nil},
        System.system_time(:millisecond) + Handshake.stash_ttl_ms()
      )

      conn =
        :get
        |> Plug.Test.conn("/hologram/sse?instance_id=#{instance_id}&handshake_id=#{handshake_id}")
        |> Plug.Test.init_test_session(%{hologram_session_id: session_id})

      # SSE.stream/1 blocks in a receive loop forever; run it in a Task so the
      # test process can drive it, then send {:close, _reason} to terminate the
      # loop cleanly and await the final conn for assertions.
      task = Task.async(fn -> call(conn, []) end)
      Process.sleep(50)
      send(task.pid, {:close, :test_done})
      result_conn = Task.await(task)

      assert result_conn.status == 200
      assert result_conn.state == :chunked

      # The conn must be halted so the endpoint pipeline does not fall through to a
      # host router after the stream closes. Without it, the committed response is
      # re-dispatched and surfaces as a masked Plug.Conn.AlreadySentError.
      assert result_conn.halted == true

      assert result_conn.resp_headers == [
               {"cache-control", "no-cache"},
               {"content-type", "text/event-stream"},
               {"connection", "close"}
             ]
    end
  end

  describe "/hologram/subscriptions" do
    # Answered 401 without a session, which an unrouted path is not.
    test "routes POST subscriptions request" do
      conn =
        :post
        |> Plug.Test.conn("/hologram/subscriptions", "")
        |> Plug.Test.init_test_session(%{})
        |> call([])

      assert conn.halted == true
      assert conn.status == 401
      assert conn.resp_body == "Unauthorized"
    end
  end

  describe "/hologram/sync" do
    test "routes POST sync request whose body Plug.Parsers left unread" do
      Phoenix.PubSub.subscribe(
        Hologram.PubSub,
        Realtime.instance_announce_topic("my_instance_id")
      )

      {masked_csrf_token, unmasked_csrf_token} = CSRFProtection.generate_tokens()

      body =
        ~s({"instance_id":"my_instance_id",) <>
          ~s("instance_token":"#{InstanceToken.issue("my_instance_id")}","number":1,"ops":[["release","my_key"]],) <>
          ~s("replaces":[],"token":"my_token"})

      conn =
        :post
        |> Plug.Test.conn("/hologram/sync", body)
        |> Plug.Test.init_test_session(%{CSRFProtection.session_key() => unmasked_csrf_token})
        |> Plug.Conn.put_req_header("x-csrf-token", masked_csrf_token)
        |> call([])

      assert conn.halted == true
      assert conn.status == 204
      assert_received {:sync_request, "my_token", _request}
    end

    test "routes POST sync request whose body Plug.Parsers parsed" do
      Phoenix.PubSub.subscribe(
        Hologram.PubSub,
        Realtime.instance_announce_topic("my_instance_id")
      )

      unmasked_csrf_token = CSRFProtection.generate_unmasked_token()

      conn =
        :post
        |> Plug.Test.conn("/hologram/sync", "")
        |> Plug.Test.init_test_session(%{CSRFProtection.session_key() => unmasked_csrf_token})
        |> Plug.Conn.put_req_header(
          "x-csrf-token",
          CSRFProtection.get_masked_token(unmasked_csrf_token)
        )
        |> Map.put(:body_params, %{
          "instance_id" => "my_instance_id",
          "instance_token" => InstanceToken.issue("my_instance_id"),
          "number" => 1,
          "ops" => [["release", "my_key"]],
          "replaces" => [],
          "token" => "my_token"
        })
        |> call([])

      assert conn.halted == true
      assert conn.status == 204
      assert_received {:sync_request, "my_token", _request}
    end
  end

  describe "/hologram/websocket" do
    test "upgrades websocket connection" do
      conn =
        :get
        |> Plug.Test.conn("/hologram/websocket")
        |> Map.put(:req_headers, [
          {"host", "localhost"},
          {"upgrade", "websocket"},
          {"connection", "Upgrade"},
          {"sec-websocket-key", "dGhlIHNhbXBsZSBub25jZQ=="},
          {"sec-websocket-version", "13"}
        ])
        |> call([])

      assert conn.halted == true
      assert conn.state == :upgraded
      assert conn.status == 101
    end
  end

  describe "/hologram/write" do
    # Answered 403 without a CSRF token, which only the write controller does.
    test "routes POST write request" do
      conn =
        :post
        |> Plug.Test.conn("/hologram/write", "")
        |> Plug.Test.init_test_session(%{})
        |> call([])

      assert conn.halted == true
      assert conn.resp_body == "Forbidden"
      assert conn.status == 403
    end
  end

  describe "catch-all route" do
    test "request path is matched" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module1, :dummy_module_1_digest)

      # An atom param is cast to an atom that already exists, one the app's own code holds.
      param_atom = :xyz

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-router-module1/123/#{param_atom}")
        |> Plug.Test.init_test_session(%{})
        |> call([])

      assert String.contains?(conn.resp_body, "Module1 page, a = 123, b = #{inspect(param_atom)}")

      # Initial pages include runtime script
      assert String.contains?(conn.resp_body, "hologram/runtime")
    end

    test "request path is not matched" do
      conn =
        :get
        |> Plug.Test.conn("/my-unmatched-request-path")
        |> call([])

      assert conn.halted == false
      assert conn.resp_body == nil
      assert conn.state == :unset
      assert conn.status == nil
    end

    test "leaves a request path with an empty segment to the app's own routes" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module1, :dummy_module_1_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-router-module1//123/xyz")
        |> Plug.Test.init_test_session(%{})
        |> call([])

      assert conn.halted == false
      assert conn.resp_body == nil
      assert conn.state == :unset
      assert conn.status == nil
    end

    test "leaves a POST to /hologram/mutation to the app's own routes" do
      conn =
        :post
        |> Plug.Test.conn("/hologram/mutation", "")
        |> call([])

      assert conn.halted == false
      assert conn.resp_body == nil
      assert conn.state == :unset
      assert conn.status == nil
    end
  end

  describe "client's page request" do
    defp request_page_as_client(path) do
      :post
      |> Plug.Test.conn(path, "")
      |> Plug.Conn.put_req_header("content-type", "application/json")
      |> Plug.Conn.put_req_header("hologram-page-request", "true")
      |> Plug.Test.init_test_session(%{})
      |> Map.put(:body_params, %{"_json" => page_request_json()})
      |> call([])
    end

    test "is answered with the page's data at the page's address" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module1, :dummy_module_1_digest)

      # An atom param is cast to an atom that already exists, one the app's own code holds.
      param_atom = :xyz

      conn =
        request_page_as_client("/hologram-test-fixtures-router-module1/123/#{param_atom}")

      response = Jason.decode!(conn.resp_body)

      assert Plug.Conn.get_resp_header(conn, "hologram-page-data") == ["true"]
      assert response["type"] == "page"
      # The page renders its params, so the tree carrying the render shows them cast.
      assert Jason.encode!(response["tree"]) =~ "a = 123, b = #{inspect(param_atom)}"
    end

    test "is answered with the page the router gives the address to when another page's route matches it too" do
      for page_module <- [Page1, Page2] do
        ETS.put(PageDigestRegistryStub.ets_table_name(), page_module, :dummy_page_digest)
        ETS.put(ChunkRegistryStub.ets_table_name(), {:page, page_module}, [])
      end

      search_tree =
        %SearchTree.Node{}
        |> SearchTree.add_route("/:file_name", Page1)
        |> SearchTree.add_route("/router-test-static", Page2)

      :persistent_term.put(PageModuleResolverStub.persistent_term_key(), {search_tree, %{}})

      static_conn = request_page_as_client("/router-test-static")

      assert Plug.Conn.get_resp_header(static_conn, "hologram-page-data") == ["true"]
      assert static_conn.resp_body =~ "Page2"
      refute static_conn.resp_body =~ "Page1"

      param_conn = request_page_as_client("/other")

      assert Plug.Conn.get_resp_header(param_conn, "hologram-page-data") == ["true"]
      assert param_conn.resp_body =~ "Page1"
      refute param_conn.resp_body =~ "Page2"
    end

    test "is refused at an address no page owns rather than left to the app's own routes" do
      "/my-unmatched-request-path"
      |> request_page_as_client()
      |> assert_refused(404)
    end

    test "is told from a POST without the header, which gets the page as a document" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module1, :dummy_module_1_digest)

      conn =
        :post
        |> Plug.Test.conn("/hologram-test-fixtures-router-module1/123/xyz", "")
        |> Plug.Test.init_test_session(%{})
        |> call([])

      assert conn.status == 200
      assert conn.resp_body =~ "hologram/runtime"
      assert Plug.Conn.get_resp_header(conn, "hologram-page-data") == []
    end

    test "is told from a GET with the header, which gets the page as a document" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module1, :dummy_module_1_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-router-module1/123/xyz")
        |> Plug.Conn.put_req_header("hologram-page-request", "true")
        |> Plug.Test.init_test_session(%{})
        |> call([])

      assert conn.status == 200
      assert conn.resp_body =~ "hologram/runtime"
      assert Plug.Conn.get_resp_header(conn, "hologram-page-data") == []
    end
  end

  describe "data model wait" do
    setup do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module1, :dummy_module_1_digest)

      :ok
    end

    # A save holds the data model until its live reload has compiled it, and a page reads it.
    test "a page request waits on the data model in dev" do
      System.put_env("HOLOGRAM_ENV", "dev")

      count =
        count_calls({LiveReload, :await_model, 0}, fn ->
          :get
          |> Plug.Test.conn("/hologram-test-fixtures-router-module1/123/xyz")
          |> Plug.Test.init_test_session(%{})
          |> call([])
        end)

      assert count == 1
    end

    test "a subsequent page request waits on the data model in dev" do
      System.put_env("HOLOGRAM_ENV", "dev")

      count =
        count_calls({LiveReload, :await_model, 0}, fn ->
          :post
          |> Plug.Test.conn("/hologram-test-fixtures-router-module1/123/xyz", "")
          |> Plug.Conn.put_req_header("hologram-page-request", "true")
          |> Plug.Test.init_test_session(%{})
          |> Map.put(:body_params, %{"_json" => page_request_json()})
          |> call([])
        end)

      assert count == 1
    end

    # Answered 403 without a CSRF token, after the wait.
    test "a command request waits on the data model in dev" do
      System.put_env("HOLOGRAM_ENV", "dev")

      count =
        count_calls({LiveReload, :await_model, 0}, fn ->
          :post
          |> Plug.Test.conn("/hologram/command", "")
          |> Plug.Test.init_test_session(%{})
          |> call([])
        end)

      assert count == 1
    end

    # Answered 403 without a CSRF token, after the wait.
    test "a write request waits on the data model in dev" do
      System.put_env("HOLOGRAM_ENV", "dev")

      count =
        count_calls({LiveReload, :await_model, 0}, fn ->
          :post
          |> Plug.Test.conn("/hologram/write", "")
          |> Plug.Test.init_test_session(%{})
          |> call([])
        end)

      assert count == 1
    end

    # It goes on to the app's own routes, which can read the data model too.
    test "a request for a path that is no page waits on the data model in dev" do
      System.put_env("HOLOGRAM_ENV", "dev")

      count =
        count_calls({LiveReload, :await_model, 0}, fn ->
          :get
          |> Plug.Test.conn("/my-unmatched-request-path")
          |> call([])
        end)

      assert count == 1
    end

    test "a page request doesn't wait on the data model outside dev" do
      System.put_env("HOLOGRAM_ENV", "test")

      count =
        count_calls({LiveReload, :await_model, 0}, fn ->
          :get
          |> Plug.Test.conn("/hologram-test-fixtures-router-module1/123/xyz")
          |> Plug.Test.init_test_session(%{})
          |> call([])
        end)

      assert count == 0
    end
  end

  describe "dev database notice" do
    setup do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module1, :dummy_module_1_digest)

      on_exit(fn -> :persistent_term.erase({Dev, :status}) end)

      System.put_env("HOLOGRAM_ENV", "dev")
      :persistent_term.put({Dev, :status}, :mismatch)
    end

    test "answers a page request with the notice document in dev while the database is behind" do
      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-router-module1/123/xyz")
        |> Plug.Test.init_test_session(%{})
        |> call([])

      assert conn.halted
      assert conn.status == 503
      assert conn.resp_body =~ ~s(id="hologram-database-notice")
      refute conn.resp_body =~ "Module1 page"
    end

    # It carries no page-data header, so the client loads the path as a new document, which gets
    # the notice document too.
    test "answers a subsequent page request with the notice document in dev" do
      conn =
        :post
        |> Plug.Test.conn("/hologram-test-fixtures-router-module1/123/xyz", "")
        |> Plug.Conn.put_req_header("hologram-page-request", "true")
        |> Plug.Test.init_test_session(%{})
        |> Map.put(:body_params, %{"_json" => page_request_json()})
        |> call([])

      assert conn.halted
      assert conn.status == 503
      assert conn.resp_body =~ ~s(id="hologram-database-notice")
      assert Plug.Conn.get_resp_header(conn, "hologram-page-data") == []
    end

    # Stands in for the live reload, whose save during a page's bundle wait leaves the dev
    # database behind after the router checked it.
    defp start_live_reload_leaving_database_behind do
      test_pid = self()

      pid =
        spawn_link(fn ->
          Process.register(self(), LiveReload)
          send(test_pid, :registered)
          answer_live_reload()
        end)

      assert_receive :registered

      on_exit(fn -> Process.exit(pid, :kill) end)
    end

    defp answer_live_reload do
      receive do
        {:"$gen_call", from, {:await_page, _page_module}} ->
          :persistent_term.put({Dev, :status}, :mismatch)
          GenServer.reply(from, :ok)

        {:"$gen_call", from, _request} ->
          GenServer.reply(from, :ok)
      end

      answer_live_reload()
    end

    test "answers a page request with the notice document when the database falls behind during its bundle wait" do
      :persistent_term.put({Dev, :status}, :in_step)
      start_live_reload_leaving_database_behind()

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-router-module1/123/xyz")
        |> Plug.Test.init_test_session(%{})
        |> call([])

      assert conn.status == 503
      assert conn.resp_body =~ ~s(id="hologram-database-notice")
      refute conn.resp_body =~ "Module1 page"
    end

    test "answers a subsequent page request with the notice document when the database falls behind during its bundle wait" do
      :persistent_term.put({Dev, :status}, :in_step)
      start_live_reload_leaving_database_behind()

      conn =
        :post
        |> Plug.Test.conn("/hologram-test-fixtures-router-module1/123/xyz", "")
        |> Plug.Conn.put_req_header("hologram-page-request", "true")
        |> Plug.Test.init_test_session(%{})
        |> Map.put(:body_params, %{"_json" => page_request_json()})
        |> call([])

      assert conn.status == 503
      assert conn.resp_body =~ ~s(id="hologram-database-notice")
      assert Plug.Conn.get_resp_header(conn, "hologram-page-data") == []
    end

    test "refuses a command request in dev while the database is behind" do
      conn =
        :post
        |> Plug.Test.conn("/hologram/command", "")
        |> Plug.Test.init_test_session(%{})
        |> call([])

      assert conn.status == 503
      assert %{"error" => _error} = Jason.decode!(conn.resp_body)
    end

    test "refuses a write request in dev while the database is behind" do
      conn =
        :post
        |> Plug.Test.conn("/hologram/write", "")
        |> Plug.Test.init_test_session(%{})
        |> call([])

      assert conn.status == 503
      assert %{"error" => _error} = Jason.decode!(conn.resp_body)
    end

    test "passes a path that is no page on in dev while the database is behind" do
      conn =
        :get
        |> Plug.Test.conn("/my-unmatched-request-path")
        |> call([])

      assert conn.halted == false
      assert conn.state == :unset
    end

    # Answered 401 for the missing session by the stream's route, not 503.
    test "lets the SSE stream through in dev while the database is behind" do
      conn =
        :get
        |> Plug.Test.conn("/hologram/sse")
        |> Plug.Test.init_test_session(%{})
        |> call([])

      assert conn.status == 401
    end

    # The notice's own requests, with the token and the session the document gave.
    test "the notice document's token runs the generator and the status route answers, in dev" do
      document_conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-router-module1/123/xyz")
        |> Plug.Test.init_test_session(%{})
        |> call([])

      [masked_csrf_token] =
        Regex.run(~r/data-csrf-token="([^"]+)"/, document_conn.resp_body, capture: :all_but_first)

      session = Plug.Conn.get_session(document_conn)

      runs =
        count_calls({Dev, :run, 0}, fn ->
          run_conn =
            :post
            |> Plug.Test.conn("/hologram/dev/database", "")
            |> Plug.Test.init_test_session(session)
            |> Plug.Conn.put_req_header("x-csrf-token", masked_csrf_token)
            |> call([])

          assert run_conn.status == 200
          assert %{"result" => _result} = Jason.decode!(run_conn.resp_body)
        end)

      assert runs == 1

      status_conn =
        :get
        |> Plug.Test.conn("/hologram/dev/database")
        |> call([])

      assert status_conn.status == 200
      assert %{"in_step" => _in_step} = Jason.decode!(status_conn.resp_body)
    end

    test "serves the page in dev once the database is in step" do
      :persistent_term.put({Dev, :status}, :in_step)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-router-module1/123/xyz")
        |> Plug.Test.init_test_session(%{})
        |> call([])

      assert conn.status == 200
      assert conn.resp_body =~ "Module1 page"
    end

    # Answered 403 for the missing CSRF token, past the gate.
    test "lets a command request through outside dev, whatever status is stored" do
      System.delete_env("HOLOGRAM_ENV")

      conn =
        :post
        |> Plug.Test.conn("/hologram/command", "")
        |> Plug.Test.init_test_session(%{})
        |> call([])

      assert conn.status == 403
    end

    # Answered 403 for the missing CSRF token, past the gate.
    test "lets a write request through outside dev, whatever status is stored" do
      System.delete_env("HOLOGRAM_ENV")

      conn =
        :post
        |> Plug.Test.conn("/hologram/write", "")
        |> Plug.Test.init_test_session(%{})
        |> call([])

      assert conn.status == 403
    end

    test "serves the page outside dev, whatever status is stored" do
      System.delete_env("HOLOGRAM_ENV")

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-router-module1/123/xyz")
        |> Plug.Test.init_test_session(%{})
        |> call([])

      assert conn.status == 200
      assert conn.resp_body =~ "Module1 page"
    end
  end

  describe "replaced bundles" do
    setup do
      System.put_env("HOLOGRAM_ENV", "dev")

      AssetPathRegistry.register("hologram/data-model.js", "/hologram/data-model-22222222.js")
      AssetPathRegistry.register("hologram/runtime.js", "/hologram/runtime-22222222.js")
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module1, "22222222")

      :ok
    end

    defp assert_reload_script(conn) do
      assert conn.halted
      assert conn.status == 200

      assert conn.resp_body ==
               ~s|if (document.readyState !== "complete") location.reload();|

      assert Plug.Conn.get_resp_header(conn, "cache-control") == ["no-store"]
      assert ["text/javascript" <> _charset] = Plug.Conn.get_resp_header(conn, "content-type")
    end

    defp request_bundle(file_name, method \\ :get) do
      method
      |> Plug.Test.conn("/hologram/#{file_name}")
      |> call([])
    end

    test "answers a request for a chunk with the reload script" do
      assert_reload_script(request_bundle("chunk-33333333.js"))
    end

    test "answers a request for a data model with the reload script" do
      assert_reload_script(request_bundle("data-model-33333333.js"))
    end

    test "answers a request for a page with the reload script" do
      file_name = "page-Hologram.Test.Fixtures.Router.Module1-33333333.js"

      assert_reload_script(request_bundle(file_name))
    end

    test "answers a request for a runtime with the reload script" do
      assert_reload_script(request_bundle("runtime-33333333.js"))
    end

    # The registry learns of the new runtime only after the old one is deleted.
    test "answers a request for a runtime the registry lets go of during the wait" do
      task = Task.async(fn -> request_bundle("runtime-22222222.js") end)

      refute Task.yield(task, 100)
      AssetPathRegistry.register("hologram/runtime.js", "/hologram/runtime-33333333.js")

      task
      |> Task.await()
      |> assert_reload_script()
    end

    test "doesn't wait on the data model" do
      count =
        count_calls({LiveReload, :await_model, 0}, fn -> request_bundle("runtime-33333333.js") end)

      assert count == 0
    end

    # The only one of the kinds tested here, since it waits for the registry to let go of the file. The
    # others are in the tests of LiveReload.replaced_bundle?/2.
    test "passes a request for a page the registry names on" do
      file_name = "page-Hologram.Test.Fixtures.Router.Module1-22222222.js"

      assert_passed_on(request_bundle(file_name))
    end

    test "passes a request for a page of an unknown module on" do
      module_name = "Unknown#{System.unique_integer([:positive])}"

      assert_passed_on(request_bundle("page-#{module_name}-33333333.js"))
    end

    test "passes a request for a source map on" do
      assert_passed_on(request_bundle("runtime-33333333.js.map"))
    end

    test "passes a request that is no GET on" do
      assert_passed_on(request_bundle("runtime-33333333.js", :post))
    end

    test "passes a request on outside dev" do
      System.put_env("HOLOGRAM_ENV", "test")

      assert_passed_on(request_bundle("runtime-33333333.js"))
    end
  end

  describe "root static files" do
    defp write_static_file(relative_path, content) do
      AssetPathRegistryStub.static_dir()
      |> Path.join(relative_path)
      |> File.write!(content)
    end

    setup do
      write_static_file("my_file.css", "new content")
      write_static_file("my_file-96c15c2bb2921193bf290df8cd85e2ba.css", "new content")
      write_static_file("my_file-96c15c2bb2921193bf290df8cd85e2ba.css.gz", "my_gzip_copy_content")
      write_static_file("my_file-0f5f13cf0b14c88bd431ef163b63d68d.css", "old content")

      AssetPathRegistry.update([""])

      [copy_path: "/my_file-96c15c2bb2921193bf290df8cd85e2ba.css"]
    end

    test "serves the copy of a root file", %{copy_path: copy_path} do
      assert AssetPathRegistry.lookup("my_file.css") == {:ok, copy_path}

      conn =
        :get
        |> Plug.Test.conn(copy_path)
        |> call([])

      assert conn.halted == true
      assert conn.status == 200
      assert conn.resp_body == "new content"
      assert Plug.Conn.get_resp_header(conn, "cache-control") == ["public"]
      assert Plug.Conn.get_resp_header(conn, "content-type") == ["text/css"]
      assert [_etag] = Plug.Conn.get_resp_header(conn, "etag")
      assert Plug.Conn.get_resp_header(conn, "vary") == ["Accept-Encoding"]
    end

    test "sends the default headers of Plug.Static for a query starting with vsn", %{
      copy_path: copy_path
    } do
      opts = Plug.Static.init(at: "/", from: AssetPathRegistryStub.static_dir(), gzip: true)

      default_conn =
        :get
        |> Plug.Test.conn(copy_path <> "?vsn=d")
        |> Plug.Static.call(opts)

      conn =
        :get
        |> Plug.Test.conn(copy_path <> "?vsn=d")
        |> call([])

      assert conn.status == 200
      assert conn.resp_headers == default_conn.resp_headers
    end

    test "serves the gzip copy to a client that accepts gzip", %{copy_path: copy_path} do
      conn =
        :get
        |> Plug.Test.conn(copy_path)
        |> Plug.Conn.put_req_header("accept-encoding", "gzip")
        |> call([])

      assert conn.status == 200
      assert conn.resp_body == "my_gzip_copy_content"
      assert Plug.Conn.get_resp_header(conn, "content-encoding") == ["gzip"]
      assert Plug.Conn.get_resp_header(conn, "content-type") == ["text/css"]
    end

    test "answers HEAD", %{copy_path: copy_path} do
      conn =
        :head
        |> Plug.Test.conn(copy_path)
        |> call([])

      assert conn.halted == true
      assert conn.status == 200
      assert conn.resp_body == ""
    end

    test "serves a copy whose name needs percent-encoding" do
      write_static_file("my file.css", "new content")
      write_static_file("my file-96c15c2bb2921193bf290df8cd85e2ba.css", "new content")
      AssetPathRegistry.update([""])

      conn =
        :get
        |> Plug.Test.conn("/my%20file-96c15c2bb2921193bf290df8cd85e2ba.css")
        |> call([])

      assert conn.status == 200
      assert conn.resp_body == "new content"
    end

    test "passes a request for the plain root file on" do
      :get
      |> Plug.Test.conn("/my_file.css")
      |> call([])
      |> assert_passed_on()
    end

    test "passes a request for a copy that no longer holds the content of its file on" do
      :get
      |> Plug.Test.conn("/my_file-0f5f13cf0b14c88bd431ef163b63d68d.css")
      |> call([])
      |> assert_passed_on()
    end

    test "passes a request for a copy in a folder on" do
      :get
      |> Plug.Test.conn("/test_dir_1/test_dir_2/test_file_1-d41d8cd98f00b204e9800998ecf8427e.css")
      |> call([])
      |> assert_passed_on()
    end

    test "passes a request for a copy in a folder on when its slashes are percent-encoded" do
      :get
      |> Plug.Test.conn(
        "/test_dir_1%2Ftest_dir_2%2Ftest_file_1-d41d8cd98f00b204e9800998ecf8427e.css"
      )
      |> call([])
      |> assert_passed_on()
    end

    test "passes a POST to the path of a copy on", %{copy_path: copy_path} do
      :post
      |> Plug.Test.conn(copy_path, "")
      |> call([])
      |> assert_passed_on()
    end

    test "passes a request for a copy gone from the disk on", %{copy_path: copy_path} do
      static_dir = AssetPathRegistryStub.static_dir()
      File.rm!(static_dir <> copy_path)

      :get
      |> Plug.Test.conn(copy_path)
      |> call([])
      |> assert_passed_on()
    end

    test "renders the page at the path of a copy gone from the disk", %{copy_path: copy_path} do
      static_dir = AssetPathRegistryStub.static_dir()
      File.rm!(static_dir <> copy_path)

      ETS.put(PageDigestRegistryStub.ets_table_name(), Page1, :dummy_page_1_digest)
      ETS.put(ChunkRegistryStub.ets_table_name(), {:page, Page1}, [])

      search_tree = SearchTree.add_route(%SearchTree.Node{}, "/:file_name", Page1)
      :persistent_term.put(PageModuleResolverStub.persistent_term_key(), {search_tree, %{}})

      conn =
        :get
        |> Plug.Test.conn(copy_path)
        |> Plug.Test.init_test_session(%{})
        |> call([])

      assert conn.status == 200
      assert conn.resp_body =~ "Page1, file_name = #{String.trim_leading(copy_path, "/")}"
    end
  end

  describe "test of a request" do
    # The process that answers a request belongs to no test: its starter has ended, and it prints
    # through the node's own group leader.
    defp ping(headers) do
      test_pid = self()

      starter =
        spawn(fn ->
          Process.group_leader(self(), Process.whereis(:user))

          answerer =
            spawn(fn ->
              receive do
                :go ->
                  conn =
                    :get
                    |> Plug.Test.conn("/hologram/ping")
                    |> Map.put(:req_headers, headers)
                    |> call([])

                  send(test_pid, {:answer, conn, Instance.current()})
              end
            end)

          send(test_pid, {:answerer, answerer})
        end)

      ref = Process.monitor(starter)
      assert_receive {:DOWN, ^ref, :process, ^starter, _reason}
      assert_receive {:answerer, answerer}
      send(answerer, :go)
      assert_receive {:answer, conn, instance}

      {conn, instance}
    end

    setup do
      start_supervised!(Store)

      instance = Instance.new("my_db")
      Store.put_owner(self(), instance)

      [headers: [{"user-agent", "Chrome HologramTest (#{instance.id})"}], instance: instance]
    end

    test "answers under the instance of the test", %{headers: headers, instance: instance} do
      assert {%{resp_body: "pong"}, ^instance} = ping(headers)
    end

    test "answers a request of no test under the default instance" do
      assert {%{resp_body: "pong"}, %Instance{id: nil}} = ping([])
    end

    test "refuses a request of a test that has ended", %{headers: headers, instance: instance} do
      Store.end_lease(instance)

      assert {conn, %Instance{id: nil}} = ping(headers)

      assert conn.halted == true
      assert conn.status == 503
      assert conn.resp_body == "The test this request was made for has ended"
    end

    test "looks at no token while no store runs", %{headers: headers} do
      stop_supervised!(Store)

      assert {%{resp_body: "pong"}, %Instance{id: nil}} = ping(headers)
    end
  end

  describe "connection of a request in a test run" do
    # Serves an app's endpoint with Hologram's router on Bandit, and returns its port.
    defp start_server! do
      test_pid = self()
      tasks = start_supervised!({Task.Supervisor, []})

      plug = fn conn, _opts ->
        conn = call(conn, [])

        if conn.halted, do: conn, else: answer(conn, conn.request_path, test_pid, tasks)
      end

      server = start_supervised!({Bandit, ip: :loopback, plug: plug, port: 0, startup_log: false})
      {:ok, {_ip, port}} = ThousandIsland.listener_info(server)

      port
    end

    # As the routes of an app do, after Hologram's router.
    defp answer(conn, "/stream", _test_pid, _tasks) do
      conn
      |> Plug.Test.init_test_session(%{hologram_session_id: "test-session"})
      |> SSE.stream()
    end

    defp answer(conn, "/task", test_pid, tasks) do
      {:ok, task} =
        Task.Supervisor.start_child(tasks, fn ->
          receive do
            :go -> send(test_pid, {:found, Instance.current()})
          end
        end)

      send(test_pid, {:task, task, self()})
      Plug.Conn.send_resp(conn, 200, "")
    end

    defp answer(conn, "/raise", _test_pid, _tasks), do: raise(conn.request_path)

    defp answer(conn, _path, _test_pid, _tasks) do
      Plug.Conn.send_resp(conn, 200, inspect({self(), Instance.current().id}))
    end

    defp connect!(port) do
      {:ok, socket} = :gen_tcp.connect(~c"localhost", port, [:binary, active: false])

      socket
    end

    defp request(socket, path, headers) do
      lines = for {name, value} <- [{"host", "localhost"} | headers], do: "#{name}: #{value}\r\n"
      :ok = :gen_tcp.send(socket, ["GET #{path} HTTP/1.1\r\n", lines, "\r\n"])
    end

    # Reads what the server sends until it closes the connection, or sends nothing for a while.
    defp read_until_closed(socket, read \\ "") do
      case :gen_tcp.recv(socket, 0, 2_000) do
        {:ok, data} -> read_until_closed(socket, read <> data)
        {:error, :closed} -> {:closed, read}
        {:error, :timeout} -> {:open, read}
      end
    end

    # Sends a request through a client that keeps its connections, and returns what answered it.
    defp request_pooled(profile, port, headers) do
      headers = for {name, value} <- headers, do: {to_charlist(name), to_charlist(value)}
      request = {~c"http://localhost:#{port}/", headers}
      opts = [body_format: :binary]

      {:ok, {{_version, 200, _reason}, _headers, body}} =
        :httpc.request(:get, request, [], opts, profile)

      body
    end

    defp start_client! do
      {:ok, _apps} = Application.ensure_all_started(:inets)
      {:ok, profile} = :inets.start(:httpc, profile: :router_test)
      on_exit(fn -> :inets.stop(:httpc, :router_test) end)

      profile
    end

    defp lease! do
      instance = Instance.new("my_db")
      owner = spawn(fn -> :ok end)
      Store.put_owner(owner, instance)
      Store.start_relay(instance)

      {instance, [{"user-agent", "Chrome HologramTest (#{instance.id})"}]}
    end

    setup context do
      if context[:store] != false, do: start_supervised!(Store)

      :ok
    end

    test "is closed after the response" do
      {_instance, headers} = lease!()
      socket = connect!(start_server!())
      request(socket, "/", headers)

      assert {:closed, response} = read_until_closed(socket)
      assert response =~ "200 OK"
      assert response =~ "connection: close"
    end

    test "is closed after the response to a request of no test" do
      socket = connect!(start_server!())
      request(socket, "/hologram/ping", [])

      assert {:closed, response} = read_until_closed(socket)
      assert response =~ "pong"
    end

    test "is closed after a request the app failed on" do
      {_instance, headers} = lease!()
      socket = connect!(start_server!())

      capture_log(fn ->
        request(socket, "/raise", headers)

        assert {:closed, response} = read_until_closed(socket)
        assert response =~ "500 Internal Server Error"
      end)
    end

    test "is closed after a stream" do
      {instance, headers} = lease!()
      expires_at = System.system_time(:millisecond) + Handshake.stash_ttl_ms()
      Handshake.insert("h1", [], {"i1", "test-session", nil}, expires_at)

      socket = connect!(start_server!())
      request(socket, "/stream?instance_id=i1&handshake_id=h1", headers)

      wait_until(fn ->
        Registry.lookup(Hologram.PubSub, Realtime.streams_topic(instance)) != []
      end)

      Realtime.close_streams(instance)

      assert {:closed, response} = read_until_closed(socket)
      assert response =~ "text/event-stream"
    end

    test "gives two requests of a client that keeps its connections processes of their own" do
      {instance_1, headers_1} = lease!()
      {instance_2, headers_2} = lease!()
      port = start_server!()
      client = start_client!()

      answered_1 = request_pooled(client, port, headers_1)
      answered_2 = request_pooled(client, port, headers_2)

      assert answered_1 =~ instance_1.id
      assert answered_2 =~ instance_2.id

      [pid_1, pid_2] =
        for answered <- [answered_1, answered_2], do: hd(Regex.run(~r/<[0-9.]+>/, answered))

      assert pid_1 != pid_2
    end

    test "leaves a task of the request to its own test once its process is gone" do
      {instance_1, headers_1} = lease!()
      {_instance_2, headers_2} = lease!()
      port = start_server!()

      socket_1 = connect!(port)
      request(socket_1, "/task", headers_1)
      assert_receive {:task, task, server_process}, 5_000
      ref = Process.monitor(server_process)
      assert_receive {:DOWN, ^ref, :process, ^server_process, _reason}, 5_000

      socket_2 = connect!(port)
      request(socket_2, "/", headers_2)
      assert {:closed, _response} = read_until_closed(socket_2)

      send(task, :go)
      assert_receive {:found, ^instance_1}, 5_000
    end

    test "stays open when it's upgraded to a WebSocket" do
      {_instance, headers} = lease!()
      socket = connect!(start_server!())

      upgrade_headers = [
        {"connection", "Upgrade"},
        {"sec-websocket-key", "dGhlIHNhbXBsZSBub25jZQ=="},
        {"sec-websocket-version", "13"},
        {"upgrade", "websocket"}
      ]

      request(socket, "/hologram/websocket", headers ++ upgrade_headers)

      assert {:open, response} = read_until_closed(socket)
      assert response =~ "101 Switching Protocols"
      refute response =~ "connection: close"
    end

    @tag store: false
    test "stays open while no store runs" do
      socket = connect!(start_server!())
      request(socket, "/", [])
      request(socket, "/", [{"connection", "close"}])

      # The second request asks for the close, so both are answered only when the first left the
      # connection open.
      assert {:closed, response} = read_until_closed(socket)
      assert [_answer_1, _answer_2] = Regex.scan(~r/200 OK/, response)
    end
  end

  describe "when Hologram is disabled" do
    setup do
      System.delete_env("HOLOGRAM_START")
      :ok
    end

    test "passes the connection through for a path that would match a Hologram page" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module1, :dummy_module_1_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-router-module1/123/xyz")
        |> Plug.Test.init_test_session(%{})
        |> call([])

      assert conn.halted == false
      assert conn.resp_body == nil
      assert conn.state == :unset
      assert conn.status == nil
    end

    test "passes the connection through for a framework route the router would otherwise handle" do
      # POST /hologram/command is a real Hologram route. Sent without a valid
      # CSRF token it is rejected with 403, which proves the route is actually
      # defined and handled by the router. An undefined path would fall through
      # to the catch-all and pass through regardless of whether the connection
      # is short-circuited - so this guards against the route being removed and
      # the assertions below silently becoming meaningless.
      build_conn = fn ->
        :post
        |> Plug.Test.conn("/hologram/command", "")
        |> Plug.Test.init_test_session(%{})
      end

      # Enabled: the router handles the route.
      System.put_env("HOLOGRAM_START", "1")
      {handled_conn, _log} = with_log(fn -> call(build_conn.(), []) end)

      assert handled_conn.halted == true
      assert handled_conn.status == 403

      # Disabled: the router steps aside, leaving the connection untouched for
      # the next plug.
      System.delete_env("HOLOGRAM_START")
      passed_through_conn = call(build_conn.(), [])

      assert passed_through_conn.halted == false
      assert passed_through_conn.resp_body == nil
      assert passed_through_conn.state == :unset
      assert passed_through_conn.status == nil
    end
  end
end
