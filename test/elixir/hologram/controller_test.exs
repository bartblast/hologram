# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.ControllerTest do
  use Hologram.Test.BasicCase, async: false

  import ExUnit.CaptureLog
  import Hologram.Component, only: [put_broadcast: 3, put_subscription: 2]
  import Hologram.Controller
  import Hologram.Server, only: [delete_user_id: 1, put_status: 2, put_user_id: 2]
  import Hologram.Test.Stubs
  import Mox

  alias Hologram.Assets.PathRegistry, as: AssetPathRegistry
  alias Hologram.Commons.ETS
  alias Hologram.Component
  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.DB.QueryCache
  alias Hologram.Entity.Model
  alias Hologram.LiveReload
  alias Hologram.LiveReload.Diagnostic
  alias Hologram.Migration.History
  alias Hologram.Migrator.Dev
  alias Hologram.Realtime
  alias Hologram.Realtime.Handshake
  alias Hologram.Realtime.InstanceToken
  alias Hologram.Realtime.Receipt
  alias Hologram.Realtime.RemovalNotes
  alias Hologram.Realtime.SSE
  alias Hologram.Realtime.SubscriptionRegistry
  alias Hologram.Realtime.Tombstone
  alias Hologram.Reflection
  alias Hologram.Router.SearchTree
  alias Hologram.Runtime.CappedProcess
  alias Hologram.Runtime.Cookie
  alias Hologram.Runtime.CSRFProtection
  alias Hologram.Runtime.Deserializer
  alias Hologram.Runtime.ReplicaIdentity
  alias Hologram.Runtime.Serializer
  alias Hologram.Runtime.Session
  alias Hologram.Server
  alias Hologram.Sync.Frame
  alias Hologram.Sync.Request, as: SyncRequest
  alias Hologram.Template.Renderer
  alias Hologram.Test.Fixtures.Controller.Module1
  alias Hologram.Test.Fixtures.Controller.Module10
  alias Hologram.Test.Fixtures.Controller.Module100
  alias Hologram.Test.Fixtures.Controller.Module101
  alias Hologram.Test.Fixtures.Controller.Module102
  alias Hologram.Test.Fixtures.Controller.Module103
  alias Hologram.Test.Fixtures.Controller.Module104
  alias Hologram.Test.Fixtures.Controller.Module105
  alias Hologram.Test.Fixtures.Controller.Module106
  alias Hologram.Test.Fixtures.Controller.Module107
  alias Hologram.Test.Fixtures.Controller.Module108
  alias Hologram.Test.Fixtures.Controller.Module11
  alias Hologram.Test.Fixtures.Controller.Module110
  alias Hologram.Test.Fixtures.Controller.Module111
  alias Hologram.Test.Fixtures.Controller.Module112
  alias Hologram.Test.Fixtures.Controller.Module113
  alias Hologram.Test.Fixtures.Controller.Module115
  alias Hologram.Test.Fixtures.Controller.Module116
  alias Hologram.Test.Fixtures.Controller.Module117
  alias Hologram.Test.Fixtures.Controller.Module118
  alias Hologram.Test.Fixtures.Controller.Module119
  alias Hologram.Test.Fixtures.Controller.Module12
  alias Hologram.Test.Fixtures.Controller.Module120
  alias Hologram.Test.Fixtures.Controller.Module13
  alias Hologram.Test.Fixtures.Controller.Module14
  alias Hologram.Test.Fixtures.Controller.Module15
  alias Hologram.Test.Fixtures.Controller.Module18
  alias Hologram.Test.Fixtures.Controller.Module19
  alias Hologram.Test.Fixtures.Controller.Module2
  alias Hologram.Test.Fixtures.Controller.Module20
  alias Hologram.Test.Fixtures.Controller.Module21
  alias Hologram.Test.Fixtures.Controller.Module22
  alias Hologram.Test.Fixtures.Controller.Module23
  alias Hologram.Test.Fixtures.Controller.Module24
  alias Hologram.Test.Fixtures.Controller.Module25
  alias Hologram.Test.Fixtures.Controller.Module26
  alias Hologram.Test.Fixtures.Controller.Module27
  alias Hologram.Test.Fixtures.Controller.Module28
  alias Hologram.Test.Fixtures.Controller.Module29
  alias Hologram.Test.Fixtures.Controller.Module3
  alias Hologram.Test.Fixtures.Controller.Module30
  alias Hologram.Test.Fixtures.Controller.Module31
  alias Hologram.Test.Fixtures.Controller.Module32
  alias Hologram.Test.Fixtures.Controller.Module33
  alias Hologram.Test.Fixtures.Controller.Module34
  alias Hologram.Test.Fixtures.Controller.Module35
  alias Hologram.Test.Fixtures.Controller.Module36
  alias Hologram.Test.Fixtures.Controller.Module37
  alias Hologram.Test.Fixtures.Controller.Module38
  alias Hologram.Test.Fixtures.Controller.Module39
  alias Hologram.Test.Fixtures.Controller.Module4
  alias Hologram.Test.Fixtures.Controller.Module41
  alias Hologram.Test.Fixtures.Controller.Module42
  alias Hologram.Test.Fixtures.Controller.Module43
  alias Hologram.Test.Fixtures.Controller.Module44
  alias Hologram.Test.Fixtures.Controller.Module45
  alias Hologram.Test.Fixtures.Controller.Module46
  alias Hologram.Test.Fixtures.Controller.Module47
  alias Hologram.Test.Fixtures.Controller.Module48
  alias Hologram.Test.Fixtures.Controller.Module5
  alias Hologram.Test.Fixtures.Controller.Module50
  alias Hologram.Test.Fixtures.Controller.Module51
  alias Hologram.Test.Fixtures.Controller.Module53
  alias Hologram.Test.Fixtures.Controller.Module54
  alias Hologram.Test.Fixtures.Controller.Module55
  alias Hologram.Test.Fixtures.Controller.Module56
  alias Hologram.Test.Fixtures.Controller.Module57
  alias Hologram.Test.Fixtures.Controller.Module58
  alias Hologram.Test.Fixtures.Controller.Module59
  alias Hologram.Test.Fixtures.Controller.Module6
  alias Hologram.Test.Fixtures.Controller.Module60
  alias Hologram.Test.Fixtures.Controller.Module61
  alias Hologram.Test.Fixtures.Controller.Module62
  alias Hologram.Test.Fixtures.Controller.Module63
  alias Hologram.Test.Fixtures.Controller.Module64
  alias Hologram.Test.Fixtures.Controller.Module65
  alias Hologram.Test.Fixtures.Controller.Module66
  alias Hologram.Test.Fixtures.Controller.Module67
  alias Hologram.Test.Fixtures.Controller.Module68
  alias Hologram.Test.Fixtures.Controller.Module69
  alias Hologram.Test.Fixtures.Controller.Module70
  alias Hologram.Test.Fixtures.Controller.Module71
  alias Hologram.Test.Fixtures.Controller.Module72
  alias Hologram.Test.Fixtures.Controller.Module74
  alias Hologram.Test.Fixtures.Controller.Module76
  alias Hologram.Test.Fixtures.Controller.Module77
  alias Hologram.Test.Fixtures.Controller.Module78
  alias Hologram.Test.Fixtures.Controller.Module79
  alias Hologram.Test.Fixtures.Controller.Module8
  alias Hologram.Test.Fixtures.Controller.Module80
  alias Hologram.Test.Fixtures.Controller.Module81
  alias Hologram.Test.Fixtures.Controller.Module82
  alias Hologram.Test.Fixtures.Controller.Module83
  alias Hologram.Test.Fixtures.Controller.Module84
  alias Hologram.Test.Fixtures.Controller.Module86
  alias Hologram.Test.Fixtures.Controller.Module87
  alias Hologram.Test.Fixtures.Controller.Module88
  alias Hologram.Test.Fixtures.Controller.Module89
  alias Hologram.Test.Fixtures.Controller.Module9
  alias Hologram.Test.Fixtures.Controller.Module90
  alias Hologram.Test.Fixtures.Controller.Module91
  alias Hologram.Test.Fixtures.Controller.Module92
  alias Hologram.Test.Fixtures.Controller.Module93
  alias Hologram.Test.Fixtures.Controller.Module94
  alias Hologram.Test.Fixtures.Controller.Module95
  alias Hologram.Test.Fixtures.Controller.Module96
  alias Hologram.Test.Fixtures.Controller.Module97
  alias Hologram.Test.Fixtures.Controller.Module98
  alias Hologram.Test.Fixtures.Controller.Module99
  alias Plug.Conn.WrapperError

  defmodule LiveReloadStub do
    use GenServer

    @impl GenServer
    def init(test_pid), do: {:ok, test_pid}

    # Takes a while, so that a time read before the wait is told from one read after it.
    @impl GenServer
    def handle_call(:await_model, _from, test_pid) do
      Process.sleep(5)
      send(test_pid, {:model_awaited, System.system_time(:millisecond)})

      {:reply, :ok, test_pid}
    end
  end

  # A connection whose body stops arriving after its first byte.
  defmodule StalledAdapter do
    @spec read_req_body(any, keyword) :: {:more, binary, any}
    def read_req_body(state, _opts) do
      send(self(), :body_read)

      {:more, "[", state}
    end

    @spec send_resp(any, Plug.Conn.status(), Plug.Conn.headers(), iodata) :: {:ok, iodata, any}
    def send_resp(state, _status, _headers, body), do: {:ok, body, state}
  end

  @max_command_size 8_000_000

  @page_modules Reflection.list_pages()

  @unmasked_csrf_token CSRFProtection.generate_unmasked_token()
  @masked_csrf_token CSRFProtection.get_masked_token(@unmasked_csrf_token)

  @csp_nonce "test-csp-nonce"
  @csp_nonced_elements ["link", "script", "style"]
  @csrf_token_session_key CSRFProtection.session_key()
  @hologram_session_id "test-session-id"
  @replica_id "test-replica-id"

  @session %{
    @csrf_token_session_key => @unmasked_csrf_token,
    hologram_session_id: @hologram_session_id
  }

  use_module_stub :asset_manifest_cache
  use_module_stub :asset_path_registry
  use_module_stub :chunk_registry
  use_module_stub :page_digest_registry
  use_module_stub :page_module_resolver
  use_module_stub :query_cache

  # Error pages are defined inline rather than in file fixtures, because file fixtures would be error
  # pages of the app the compile.hologram Mix task tests compile.
  defmodule ErrorPage1 do
    use Hologram.ErrorPage

    status [403, 404]

    layout Hologram.Test.Fixtures.LayoutWithRuntime

    state :init_status, :integer
    state :middleware_status, :integer
    state :path, :string
    state :server_status, :any

    middleware :put_middleware_stash

    def put_middleware_stash(server, _opts) do
      server
      |> put_stash(:middleware_status, server.params.status)
      |> put_stash(:server_status, server.status)
    end

    @impl Page
    def init(params, component, server) do
      put_state(component,
        init_status: params.status,
        middleware_status: server.stash.middleware_status,
        path: server.path,
        server_status: {server.stash.server_status, server.status}
      )
    end

    @impl Page
    def template do
      ~HOLO"""
      ErrorPage1
      status = {@status}
      init_status = {@init_status}
      middleware_status = {@middleware_status}
      path = {@path}
      server_status = {inspect(@server_status)}
      """
    end
  end

  defmodule ErrorPage2 do
    use Hologram.ErrorPage

    status :any

    layout Hologram.Test.Fixtures.LayoutFixture

    @impl Page
    def template do
      ~HOLO"ErrorPage2, status = {@status}"
    end
  end

  # Sets a status in middleware.
  defmodule ErrorPage3 do
    use Hologram.ErrorPage

    status 403

    layout Hologram.Test.Fixtures.LayoutFixture

    middleware :deny

    def deny(server, _opts) do
      put_status(server, :unauthorized)
    end

    @impl Page
    def template do
      ~HOLO"ErrorPage3"
    end
  end

  # Redirects in init/3.
  defmodule ErrorPage4 do
    use Hologram.ErrorPage

    status 403

    layout Hologram.Test.Fixtures.LayoutFixture

    @impl Page
    def init(_params, _component, server) do
      put_redirect(server, "/my-path")
    end

    @impl Page
    def template do
      ~HOLO"ErrorPage4"
    end
  end

  # Reports the server structs its run gets.
  defmodule ErrorPage5 do
    use Hologram.ErrorPage

    status 403

    layout Hologram.Test.Fixtures.LayoutWithRuntime

    middleware :report

    def report(server, _opts) do
      send(self(), {:error_page_5_middleware_run, server})

      server
    end

    @impl Page
    def init(_params, component, server) do
      send(self(), {:error_page_5_init_run, server})

      new_server =
        server
        |> put_broadcast({:instance, server.instance_id}, :error_page_action, text: "error page")
        |> put_subscription(:room_error_page)

      {component, new_server}
    end

    @impl Page
    def template do
      ~HOLO"ErrorPage5"
    end
  end

  # Changes what the requested page's run put on the server struct.
  defmodule ErrorPage6 do
    use Hologram.ErrorPage

    status 403

    layout Hologram.Test.Fixtures.LayoutFixture

    @impl Page
    def init(_params, _component, server) do
      server
      |> put_cookie("my_cookie_name", 124)
      |> put_response_header("content-disposition", "inline")
      |> put_response_header("x-my-header", "my_error_page_value")
      |> put_session("my_session_key", 457)
      |> put_user_id(8)
    end

    @impl Page
    def template do
      ~HOLO"ErrorPage6"
    end
  end

  # Shown for an exception, reports the server struct its run gets.
  defmodule ErrorPage7 do
    use Hologram.ErrorPage

    status 500

    layout Hologram.Test.Fixtures.LayoutWithRuntime

    middleware :report

    def report(server, _opts) do
      send(self(), {:error_page_7_middleware_run, server})

      server
    end

    @impl Page
    def template do
      ~HOLO"ErrorPage7, status = {@status}"
    end
  end

  # Raises in init/3.
  defmodule ErrorPage8 do
    use Hologram.ErrorPage

    status :any

    layout Hologram.Test.Fixtures.LayoutFixture

    @impl Page
    def init(_params, _component, _server) do
      raise "expected error page init error"
    end

    @impl Page
    def template do
      ~HOLO"ErrorPage8"
    end
  end

  # Raises in the template.
  defmodule ErrorPage9 do
    use Hologram.ErrorPage

    status :any

    layout Hologram.Test.Fixtures.LayoutFixture

    @impl Page
    def template do
      ~HOLO"""
      {raise("expected error page template error")}
      """
    end
  end

  # Throws in init/3.
  defmodule ErrorPage10 do
    use Hologram.ErrorPage

    status :any

    layout Hologram.Test.Fixtures.LayoutFixture

    @impl Page
    def init(_params, _component, _server) do
      throw(:expected_error_page_throw)
    end

    @impl Page
    def template do
      ~HOLO"ErrorPage10"
    end
  end

  # Exits in init/3.
  defmodule ErrorPage11 do
    use Hologram.ErrorPage

    status :any

    layout Hologram.Test.Fixtures.LayoutFixture

    @impl Page
    def init(_params, _component, _server) do
      exit(:expected_error_page_exit)
    end

    @impl Page
    def template do
      ~HOLO"ErrorPage11"
    end
  end

  # Its state can't be serialized into the response.
  defmodule ErrorPage12 do
    use Hologram.ErrorPage

    status :any

    layout Hologram.Test.Fixtures.LayoutFixture

    state :callback, :any

    @impl Page
    def init(_params, component, _server) do
      put_state(component, :callback, fn -> :ok end)
    end

    @impl Page
    def template do
      ~HOLO"ErrorPage12"
    end
  end

  # Raises an exception whose message can't be read.
  defmodule ErrorPage13 do
    use Hologram.ErrorPage

    status :any

    layout Hologram.Test.Fixtures.LayoutFixture

    @impl Page
    def init(_params, _component, _server) do
      raise %Module93{}
    end

    @impl Page
    def template do
      ~HOLO"ErrorPage13"
    end
  end

  # Raises through a stack frame holding an argument that can't be inspected.
  defmodule ErrorPage14 do
    use Hologram.ErrorPage

    status :any

    layout Hologram.Test.Fixtures.LayoutFixture

    @impl Page
    def init(_params, _component, _server) do
      :erlang.raise(:error, :function_clause, [{Module97, :my_fun, [%Module97{}], []}])
    end

    @impl Page
    def template do
      ~HOLO"ErrorPage14"
    end
  end

  @exception_log_opts [
    colors: [enabled: false],
    format: {__MODULE__, :format_log},
    metadata: [:crash_reason]
  ]

  # Public, since Logger calls it. Prints the crash reason, which Logger's own format leaves out.
  def format_log(level, message, _timestamp, metadata) do
    "#{level}: #{message}\n#{inspect(metadata[:crash_reason])}\n"
  end

  setup :set_mox_global

  setup do
    # Both the page-render and command paths address the connection over PubSub, so it
    # must be up first - the same order Hologram.Application starts them in.
    wait_for_process_cleanup(Hologram.PubSub)
    start_supervised!({Phoenix.PubSub, name: Hologram.PubSub})

    wait_for_process_cleanup(SubscriptionRegistry)
    start_supervised!(SubscriptionRegistry)

    wait_for_process_cleanup(Tombstone)
    start_supervised!(Tombstone)

    :ok
  end

  # Replaces the bindings of the given instance the way its connection does, for each replacement this
  # process was asked for, and returns the subscription keys of each, in order. Skips the copies of a
  # numbered replacement, as the connection does.
  defp apply_subscription_replacements(instance_id) do
    receive do
      {:replace_subscriptions, subscriptions, user_id, switch_number, _last_grant} ->
        sub_keys = for {sub_key, valid_from} <- subscriptions, valid_from != nil, do: sub_key
        SubscriptionRegistry.replace_bindings(instance_id, sub_keys, user_id, switch_number)
        [sub_keys | apply_subscription_replacements(instance_id)]

      {:replace_subscriptions, %MapSet{}, _user_id, _switch_number} ->
        apply_subscription_replacements(instance_id)

      {:replace_subscriptions, %MapSet{}, _user_id} ->
        apply_subscription_replacements(instance_id)

      {:replace_subscriptions, sub_keys, user_id} ->
        SubscriptionRegistry.replace_bindings(instance_id, sub_keys, user_id)
        [sub_keys | apply_subscription_replacements(instance_id)]
    after
      0 -> []
    end
  end

  defp binary_to_hex(binary) do
    binary
    |> :binary.bin_to_list()
    |> Enum.map(&Integer.to_string(&1, 16))
    |> Enum.map(&String.downcase/1)
    |> Enum.map_join(&String.pad_leading(&1, 2, "0"))
  end

  # The boot data a first page's markup carries, parsed: the JSON of its boot data block.
  defp boot_data(resp_body) do
    [_full_match, boot_data_json] =
      Regex.run(~r'<script[^>]* id="hologram-boot-data"[^>]*>(.*?)</script>'s, resp_body)

    Jason.decode!(boot_data_json)
  end

  # A term field of a first page's boot data, read back as the term.
  defp boot_data_term(resp_body, field) do
    resp_body
    |> boot_data()
    |> Map.fetch!(field)
    |> Jason.encode!()
    |> Deserializer.deserialize()
  end

  # Runs the function, which must raise a wrapped exception, and returns what it logged, formatted by
  # format_log/4, along with the exception.
  defp capture_exception_log(fun) do
    {error, log} = with_log(@exception_log_opts, fn -> assert_raise WrapperError, fun end)

    {log, error}
  end

  # The JSON of a command as the browser spells it, with the given JSON as its only param.
  defp command_json(param_json, name \\ :my_command_reporting_run) do
    ~s([4,{"t":"m","d":[["ainstance_id","stest-instance-id"],#{instance_token_json("test-instance-id")},["amodule","a#{Module6}"],) <>
      ~s(["aname","a#{name}"],["aparams",{"t":"m","d":[["avalue",#{param_json}]]}],) <>
      ~s(["asub_receipts",{"t":"l","d":[]}],["atarget","smy_target_1"]]}])
  end

  # The JSON of a command whose only param is a string, taking the given number of bytes.
  defp command_json_of_size(size) do
    padding_size = size - byte_size(command_json(~s("s")))

    command_json(~s("s) <> String.duplicate("a", padding_size) <> ~s("))
  end

  # A command as the browser sends it: its body unread, with no content type.
  defp command_conn(body, csrf_token \\ @masked_csrf_token) do
    :post
    |> Plug.Test.conn("/hologram/command", body)
    |> Plug.Test.init_test_session(@session)
    |> Plug.Conn.put_req_header("x-csrf-token", csrf_token)
  end

  defp compressed_cookie_value do
    encoded =
      "a"
      |> String.duplicate(1_000)
      |> :erlang.term_to_binary(compressed: 9)
      |> Base.encode64(padding: false)

    "%H" <> encoded
  end

  defp stalled_command_conn do
    ""
    |> command_conn()
    |> stall_body()
  end

  # Makes the conn's body stop arriving, and reports when it is read and when the session is fetched.
  defp stall_body(conn) do
    test_pid = self()

    fetch_session = fn conn ->
      send(test_pid, :session_fetched)

      conn
    end

    conn
    |> Plug.Conn.put_private(:plug_session_fetch, fetch_session)
    |> Map.put(:adapter, {StalledAdapter, nil})
  end

  # What Plug.Parsers of an app makes of the conn, with the given limit on the body.
  defp parse_body(conn, max_length) do
    opts =
      Plug.Parsers.init(parsers: [:json], pass: ["*/*"], json_decoder: Jason, length: max_length)

    Plug.Parsers.call(conn, opts)
  end

  defp assert_command_too_large(conn, message) do
    {refused_conn, log} = with_log(fn -> handle_command_request(conn) end)

    assert refused_conn.halted == true
    assert refused_conn.state == :sent
    assert refused_conn.status == 413
    assert refused_conn.resp_body == message
    assert Plug.Conn.get_resp_header(refused_conn, "hologram-command-too-large") == ["true"]
    assert ["text/plain" <> _charset] = Plug.Conn.get_resp_header(refused_conn, "content-type")

    assert log =~ "Command refused: #{message}"
    refute_received :my_command_reporting_run_ran
  end

  # Create a test connection with parsed JSON body_params (simulating what Plug.Parsers does)
  defp conn_with_parsed_json(method, path, parsed_json, session \\ @session) do
    method
    |> Plug.Test.conn(path, "")
    |> Plug.Test.init_test_session(session)
    |> Map.put(:body_params, %{"_json" => parsed_json})
  end

  # What format_log/4 makes of the given exception, logged with its crash reason.
  defp exception_log(exception, stacktrace) do
    message = Exception.format(:error, exception, stacktrace)

    format_log(:error, message, nil, crash_reason: {exception, stacktrace})
  end

  defp execute_command_request(payload) do
    parsed_json =
      payload
      |> serialize_payload()
      |> Jason.decode!()

    :post
    |> conn_with_parsed_json("/hologram/command", parsed_json)
    |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
    |> handle_command_request()
  end

  # A command that the middleware of Module113 ends with the given response.
  defp execute_ended_command_request(
         response,
         instance_id \\ "test-instance-id",
         sub_receipts \\ []
       ) do
    execute_command_request(%{
      instance_id: instance_id,
      module: Module113,
      name: :my_command,
      params: %{response: response},
      sub_receipts: sub_receipts,
      target: "my_target_1"
    })
  end

  # A command that the middleware of Module113 ends with the given response, after it subscribes the
  # target to :room_b and broadcasts there. The test process gets the broadcast.
  defp execute_ended_command_request_broadcasting(response) do
    :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

    :ok =
      SubscriptionRegistry.update_identity("my-instance-id", self(), @hologram_session_id, nil)

    Phoenix.PubSub.subscribe(Hologram.PubSub, Realtime.channel_topic(:room_b))

    execute_ended_command_request(response, "my-instance-id")
  end

  # A command that the middleware of Module113 ends with the given response, after it subscribes the
  # target to :room_b and unsubscribes it from :room_a, which the connection holds.
  defp execute_ended_command_request_changing_subscriptions(response) do
    :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

    :ok =
      SubscriptionRegistry.update_identity("my-instance-id", self(), @hologram_session_id, nil)

    SubscriptionRegistry.apply_deltas("my-instance-id", [{:room_a, "my_target_1"}], [], nil)

    execute_ended_command_request(response, "my-instance-id")
  end

  # A command whose token is for another session than the one it comes with, sent with the given
  # seal header, or none for nil.
  defp execute_refused_command_request(session, seal, name \\ :my_command_a) do
    {another_masked_token, _another_unmasked_token} = CSRFProtection.generate_tokens()

    parsed_json =
      %{module: Module6, name: name, params: %{}, target: "my_target_1"}
      |> serialize_payload()
      |> Jason.decode!()

    seal_headers = if seal, do: [{"x-hologram-user-seal", seal}], else: []

    :post
    |> conn_with_parsed_json("/hologram/command", parsed_json, session)
    |> Plug.Conn.put_req_header("x-csrf-token", another_masked_token)
    |> Map.update!(:req_headers, &(seal_headers ++ &1))
    |> handle_command_request()
  end

  # The sender gets its copy of the broadcast on :room_b in the reply alone.
  defp assert_broadcast_echoed(conn) do
    response = Jason.decode!(conn.resp_body)

    assert response["selfEchoChannels"] == serialized_term([:room_b])

    assert response["selfEchoes"] ==
             serialized_term([
               %Component.Action{
                 name: :my_broadcast_action,
                 params: %{text: "hi"},
                 target: "my_target_1"
               }
             ])

    assert_receive {:broadcast_action, :room_b, :my_broadcast_action, %{text: "hi"},
                    [{:broadcast, _id}, {:instance, "my-instance-id"}]}
  end

  defp assert_subscription_changes_applied(conn) do
    assert SubscriptionRegistry.bindings_of("my-instance-id") == %{
             {:room_b, "my_target_1"} => nil
           }

    response = Jason.decode!(conn.resp_body)

    assert [
             4,
             %{"t" => "l", "d" => [%{"t" => "t", "d" => ["aroom_b", "smy_target_1", _token]}]}
           ] = response["subReceiptAdds"]

    assert response["subReceiptDrops"] == serialized_term([{:room_a, "my_target_1"}])
    assert response["subReceiptDropsRefused"] == false
  end

  # A command that runs the given function on the server struct, as a user the test's removals name.
  defp execute_subscribing_command_request(command, sub_receipts \\ []) do
    Process.put(Module116, command)

    parsed_json =
      %{
        instance_id: "my-instance-id",
        module: Module116,
        name: :my_command,
        params: %{},
        sub_receipts: sub_receipts,
        target: "my_target_1"
      }
      |> serialize_payload()
      |> Jason.decode!()

    :post
    |> conn_with_parsed_json(
      "/hologram/command",
      parsed_json,
      Map.put(@session, :hologram_user_id, 7)
    )
    |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
    |> handle_command_request()
    |> Map.fetch!(:resp_body)
    |> Jason.decode!()
  end

  defp execute_successful_command_request do
    execute_command_request(%{
      module: Module6,
      name: :my_command_a,
      params: %{},
      target: "my_target_1"
    })
  end

  defp extract_instance_id(resp_body) do
    boot_data(resp_body)["instanceId"]
  end

  # The JSON a fragment writes into a response, since a fragment holds a function and compares equal
  # to nothing.
  defp fragment_json(fragment) do
    Jason.encode!(fragment)
  end

  defp extract_replica_identity(resp_body) do
    boot_data = boot_data(resp_body)

    {boot_data["replicaId"], boot_data["replicaToken"]}
  end

  defp handshake_request_body(instance_id, receipts, extra_entries \\ []) do
    serialized_receipts =
      Enum.map(receipts, fn token -> "b0#{binary_to_hex(token)}" end)

    [
      2,
      %{
        "t" => "m",
        "d" =>
          [
            ["ainstance_id", "b0#{binary_to_hex(instance_id)}"],
            instance_token_entry(instance_id),
            ["areceipts", %{"t" => "l", "d" => serialized_receipts}]
          ] ++ extra_entries
      }
    ]
  end

  # The payload entry of the token the server gives a tab with its instance id.
  defp instance_token_entry(instance_id) do
    token = InstanceToken.issue(instance_id)

    string_key_entry({:instance_token, "b0#{binary_to_hex(token)}"})
  end

  # The given payload with the instance token replaced, or left out for nil.
  defp replace_instance_token([version, %{"d" => entries} = map], token) do
    [token_key, _token] = instance_token_entry("test-instance-id")
    other_entries = Enum.reject(entries, &match?([^token_key, _value], &1))

    token_entries =
      if token, do: [[token_key, "b0#{binary_to_hex(token)}"]], else: []

    [version, %{map | "d" => other_entries ++ token_entries}]
  end

  # The given payload with an entry that makes it decode to a struct. It keeps its instance token.
  defp struct_payload([version, %{"d" => entries} = map]) do
    struct_entry = ["a__struct__", "aElixir.Hologram.Component"]

    [version, %{map | "d" => [struct_entry | entries]}]
  end

  # What a request naming "test-instance-id" can carry in place of the instance's token.
  defp wrong_instance_tokens do
    [nil, "", "test-instance-id", InstanceToken.issue("other-instance-id")]
  end

  defp instance_token_json(instance_id) do
    instance_id
    |> instance_token_entry()
    |> Jason.encode!()
  end

  defp identity_tag_of(session) do
    :get
    |> Plug.Test.conn("/")
    |> Plug.Test.init_test_session(session)
    |> Session.identity_tag()
  end

  # Compares the seal against a conn holding the given session.
  defp compare_seal(seal, session) do
    :get
    |> Plug.Test.conn("/")
    |> Plug.Test.init_test_session(session)
    |> Session.compare_user_seal(seal)
  end

  defp seal_of(session) do
    :get
    |> Plug.Test.conn("/")
    |> Plug.Test.init_test_session(session)
    |> Session.seal_user()
  end

  # The tag of the identity a response left, the stamp its session holds included.
  defp identity_tag_left_by(conn, session \\ %{}) do
    identity_tag_of(
      Map.merge(
        %{
          hologram_identity_stamp: Plug.Conn.get_session(conn, :hologram_identity_stamp),
          hologram_session_id: Session.get_session_id(conn)
        },
        session
      )
    )
  end

  # What a client sends of the last grant it heard of, with the id given as the serialized term.
  defp last_grant_entries(serialized_grant_id) do
    [
      last_grant_id: serialized_grant_id,
      stream_handshake_id: "b0#{binary_to_hex("test-handshake-id")}"
    ]
  end

  # Sets when the registry entry's bindings were last replaced, so a test can place a command's
  # start before or after it without depending on the clock.
  defp mark_replaced_at(instance_id, replaced_at) do
    table = SubscriptionRegistry.ets_table_name()
    [{^instance_id, entry}] = :ets.lookup(table, instance_id)
    :ets.insert(table, {instance_id, Map.put(entry, :replaced_at, replaced_at)})
  end

  # The extra entries are the tab's data model digest and protocol version, which a tab with no data
  # layer doesn't send, the prefetch flag, which only a prefetch sends, and the number of the
  # subscription switch and the last grant, given as serialized terms.
  defp page_request_body(instance_id, client_claimed_sub_keys, extra_entries \\ []) do
    serialized_keys =
      Enum.map(client_claimed_sub_keys, fn {channel, cid} ->
        %{"t" => "t", "d" => ["a#{channel}", "b0#{binary_to_hex(cid)}"]}
      end)

    serialized_extra_entries =
      Enum.map(extra_entries, fn
        {:data_model_digest, digest} -> ["adata_model_digest", "b0#{binary_to_hex(digest)}"]
        {:prefetch?, prefetch?} -> ["b0#{binary_to_hex("prefetch?")}", "a#{prefetch?}"]
        {:protocol_version, version} -> ["aprotocol_version", "i#{version}"]
        {_key, _serialized_term} = entry -> string_key_entry(entry)
      end)

    [
      2,
      %{
        "t" => "m",
        "d" =>
          [
            ["aclient_claimed_sub_keys", %{"t" => "l", "d" => serialized_keys}],
            ["ainstance_id", "b0#{binary_to_hex(instance_id)}"],
            instance_token_entry(instance_id)
          ] ++ serialized_extra_entries
      }
    ]
  end

  defp post_handshake(instance_id, session_data, receipts \\ [], cookies \\ []) do
    parsed_json =
      instance_id
      |> handshake_request_body(receipts)
      |> Jason.encode!()
      |> Jason.decode!()

    :post
    |> Plug.Test.conn("/hologram/sse/handshake", "")
    |> Plug.Test.init_test_session(session_data)
    |> put_req_cookies(cookies)
    |> Map.put(:body_params, %{"_json" => parsed_json})
    |> handle_sse_handshake_request()
  end

  defp handshake_conn_with_seal(instance_id, seal) do
    parsed_json =
      instance_id
      |> handshake_request_body([])
      |> Jason.encode!()
      |> Jason.decode!()

    seal_headers = if seal, do: [{"x-hologram-user-seal", seal}], else: []

    :post
    |> Plug.Test.conn("/hologram/sse/handshake", "")
    |> Map.put(:body_params, %{"_json" => parsed_json})
    |> Map.update!(:req_headers, &(seal_headers ++ &1))
  end

  defp post_handshake_with_seal(session_data, seal) do
    "test-instance-id"
    |> handshake_conn_with_seal(seal)
    |> Plug.Test.init_test_session(session_data)
    |> handle_sse_handshake_request()
  end

  defp post_handshake_wanting_replica(session_data, {replica_id, token}) do
    parsed_json =
      "test-instance-id"
      |> handshake_request_body([], [
        ["areplica_id", "b0#{binary_to_hex(replica_id)}"],
        ["areplica_token", "b0#{binary_to_hex(token)}"]
      ])
      |> Jason.encode!()
      |> Jason.decode!()

    :post
    |> Plug.Test.conn("/hologram/sse/handshake", "")
    |> Plug.Test.init_test_session(session_data)
    |> Map.put(:body_params, %{"_json" => parsed_json})
    |> handle_sse_handshake_request()
  end

  defp post_subscriptions(instance_id, session_data, receipts, extra_entries \\ []) do
    parsed_json =
      instance_id
      |> handshake_request_body(receipts, extra_entries)
      |> Jason.encode!()
      |> Jason.decode!()

    :post
    |> conn_with_parsed_json("/hologram/subscriptions", parsed_json, session_data)
    |> handle_subscriptions_request()
  end

  # Puts the env var back as it was before the test, set or not.
  defp put_hologram_env(env) do
    previous = System.get_env("HOLOGRAM_ENV")

    on_exit(fn ->
      if previous do
        System.put_env("HOLOGRAM_ENV", previous)
      else
        System.delete_env("HOLOGRAM_ENV")
      end
    end)

    System.put_env("HOLOGRAM_ENV", env)
  end

  # Keeps the session in a cookie, as an app's endpoint does, so that a session written is answered
  # with one.
  defp put_cookie_session(conn) do
    opts = Plug.Session.init(store: :cookie, key: "my_session", signing_salt: "my_salt")

    conn
    |> Map.put(:secret_key_base, String.duplicate("a", 64))
    |> Plug.Session.call(opts)
  end

  defp put_req_cookies(conn, cookies) do
    Enum.reduce(cookies, conn, fn {name, value}, acc ->
      Plug.Test.put_req_cookie(acc, name, value)
    end)
  end

  # Answers the requests waiting for the given page's bundle, as a pass that built it does.
  defp release_waiters(pid, page_module) do
    state = :sys.get_state(pid)
    {froms, waiters} = Map.pop!(state.waiters, page_module)

    :sys.replace_state(pid, fn state ->
      %{state | pending: MapSet.delete(state.pending, page_module), waiters: waiters}
    end)

    Enum.each(froms, &GenServer.reply(&1, :ok))
  end

  defp render_page_with_instance(
         page_module,
         instance_id,
         client_claimed_sub_keys \\ [],
         session \\ %{}
       ) do
    :get
    |> Plug.Test.conn("/")
    |> Plug.Test.init_test_session(session)
    |> Plug.Conn.fetch_cookies()
    |> handle_page_request(page_module, %{}, client_claimed_sub_keys,
      csp_nonce: @csp_nonce,
      csp_nonced_elements: @csp_nonced_elements,
      initial_page?: true,
      instance_id: instance_id,
      csrf_token: @masked_csrf_token,
      replica_id: @replica_id
    )
  end

  defp request_page(page_module, path, session \\ %{}) do
    :get
    |> Plug.Test.conn(path)
    |> Plug.Test.init_test_session(session)
    |> handle_initial_page_request(page_module)
  end

  defp request_page_data(page_module, path, session \\ %{}) do
    path
    |> subsequent_page_request_conn(session)
    |> handle_subsequent_page_request(page_module)
  end

  # Asks for Module115 as a navigation does, with the given function as its init/3 and the given keys
  # as the ones the client claims.
  defp request_subscribing_page(init, client_claimed_sub_keys \\ [], extra_entries \\ []) do
    ETS.put(PageDigestRegistryStub.ets_table_name(), Module115, :dummy_module_115_digest)
    Process.put(Module115, init)

    body = page_request_body("test-instance-id", client_claimed_sub_keys, extra_entries)

    :post
    |> Plug.Test.conn("/hologram-test-fixtures-controller-module115", "")
    |> Plug.Test.init_test_session(%{
      hologram_session_id: @hologram_session_id,
      hologram_user_id: 7
    })
    |> Map.put(:body_params, %{"_json" => body})
    |> handle_subsequent_page_request(Module115)
    |> Map.fetch!(:resp_body)
    |> Jason.decode!()
  end

  # The receipts a page's response carries, as the term.
  defp sub_receipt_adds(response) do
    response["subReceiptAdds"]
    |> Jason.encode!()
    |> Deserializer.deserialize()
  end

  defp start_live_reload do
    wait_for_process_cleanup(LiveReload)
    start_supervised!({LiveReload, watch?: false})
  end

  # Has live reload run a pass that builds the given pages: pending, with a pass running, so a request
  # for one waits rather than starting a pass. Sending {ref, :ok} to live reload, with the ref
  # returned, ends the pass, which answers the requests still waiting.
  defp start_pass(pid, page_modules) do
    pass_ref = make_ref()

    :sys.replace_state(pid, fn state ->
      %{
        state
        | pass: %{
            cursor_digest_checked?: false,
            cursor_digest_moved?: false,
            hold: nil,
            ref: pass_ref,
            registries_reloaded?: true
          },
          pending: MapSet.new(page_modules)
      }
    end)

    pass_ref
  end

  defp serialize_params(params) when params == %{} do
    %{"t" => "m", "d" => []}
  end

  defp serialize_params(params) do
    serialized_params =
      Enum.map(params, fn {key, value} ->
        ["a#{key}", serialize_param_value(value)]
      end)

    %{"t" => "m", "d" => serialized_params}
  end

  defp serialize_param_value(value) when is_atom(value), do: "a#{value}"

  defp serialize_param_value(value), do: "i#{value}"

  # Serialize payload in the format expected by Deserializer.deserialize/1
  # Version 2 format: [version, serialized_data]
  defp serialize_payload(payload) do
    instance_id = Map.get(payload, :instance_id, "test-instance-id")

    serialized_sub_receipts =
      payload
      |> Map.get(:sub_receipts, [])
      |> Enum.map(fn token -> "b0#{binary_to_hex(token)}" end)

    serialized_map_data = [
      ["ainstance_id", "b0#{binary_to_hex(instance_id)}"],
      instance_token_entry(instance_id),
      ["amodule", "a#{payload.module}"],
      ["aname", "a#{payload.name}"],
      ["aparams", serialize_params(payload.params)],
      ["asub_receipts", %{"t" => "l", "d" => serialized_sub_receipts}],
      ["atarget", "b0#{binary_to_hex(payload.target)}"]
    ]

    Jason.encode!([2, %{"t" => "m", "d" => serialized_map_data}])
  end

  # Whether the given function, given the parsed JSON body of a request, answers it with a 400 and
  # logs why the body can't be decoded.
  defp assert_undecodable_body_refused(valid_entries, fun) do
    capture = "cString\x7Flength\x7F1"
    unknown_atom = "amy_unknown_atom_of_controller_test_#{System.unique_integer([:positive])}"

    build_body = fn value ->
      [4, %{"t" => "m", "d" => [["aextra", value] | valid_entries]}]
    end

    bodies = [
      {build_body.(capture), "a function can't be sent to the server"},
      {build_body.(unknown_atom), "not an already existing atom"},
      {nil, "no function clause matching"}
    ]

    Enum.each(bodies, fn {body, expected_reason} ->
      {conn, log} = with_log(fn -> fun.(body) end)

      assert conn.halted == true
      assert conn.status == 400
      assert conn.resp_body == "Bad Request"

      assert log =~ "[error]"
      assert log =~ "request body can't be decoded"
      assert log =~ expected_reason
    end)
  end

  # Entries of a payload whose list under the given key isn't a proper list of valid items, or whose
  # instance ID isn't a string.
  defp malformed_payload_entries(list_key, valid_item) do
    range = %{
      "t" => "m",
      "d" => [
        ["a__struct__", "aElixir.Range"],
        ["afirst", "i1"],
        ["alast", "i3"],
        ["astep", "i1"]
      ]
    }

    malformed_lists = [
      "anil",
      range,
      %{"t" => "m", "d" => []},
      %{"t" => "il", "d" => [valid_item, valid_item]},
      %{"t" => "l", "d" => ["i1"]}
    ]

    valid_instance_id = "b0#{binary_to_hex("test-instance-id")}"
    valid_list = %{"t" => "l", "d" => [valid_item]}

    Enum.map(malformed_lists, &[["ainstance_id", valid_instance_id], ["a#{list_key}", &1]]) ++
      [
        [["ainstance_id", "i1"], ["a#{list_key}", valid_list]],
        [["a#{list_key}", valid_list]],
        [["ainstance_id", valid_instance_id]]
      ]
  end

  # A term the way it reads in a decoded response: serialized, then read back as plain JSON.
  defp serialized_term(term) do
    serialized = Serializer.serialize!(term)
    Jason.decode!(serialized)
  end

  # The exception's text the way it reads in a decoded response.
  defp server_error(kind, reason, stacktrace) do
    kind
    |> Diagnostic.exception_to_lines(reason, stacktrace)
    |> Jason.encode!()
    |> Jason.decode!()
  end

  # Registers the pages whose renders raise, and error pages for the statuses 404 and 500.
  defp setup_exception_pages(_context) do
    error_pages = [
      ErrorPage1,
      ErrorPage2,
      ErrorPage7,
      ErrorPage8,
      ErrorPage9,
      ErrorPage10,
      ErrorPage11,
      ErrorPage12,
      ErrorPage13,
      ErrorPage14
    ]

    Enum.each(error_pages, fn error_page ->
      ETS.put(ChunkRegistryStub.ets_table_name(), {:page, error_page}, [])
      ETS.put(PageDigestRegistryStub.ets_table_name(), error_page, "digest-#{error_page}")
    end)

    Enum.each([Module42, Module72, Module74, Module76, Module81, Module89], fn page_module ->
      ETS.put(PageDigestRegistryStub.ets_table_name(), page_module, "digest-#{page_module}")
    end)

    stub_page_module_resolver([], %{404 => ErrorPage1, 500 => ErrorPage7})
  end

  # The subscription replacements this process was asked for, in order, left in its mailbox.
  defp subscription_replacements do
    {:messages, messages} = Process.info(self(), :messages)

    Enum.filter(messages, &(is_tuple(&1) and elem(&1, 0) == :replace_subscriptions))
  end

  defp subsequent_page_request_conn(path, session_data \\ %{}, build \\ []) do
    :post
    |> Plug.Test.conn(path, "")
    |> Plug.Test.init_test_session(session_data)
    |> Map.put(:body_params, %{"_json" => page_request_body("test-instance-id", [], build)})
  end

  # Gives the resolver a search tree holding just the given pages, and the given error pages by the
  # status they are shown for, rather than standing up the registry process over whatever pages happen
  # to be compiled.
  defp stub_page_module_resolver(page_modules, error_pages \\ %{}) do
    persistent_term_key = :controller_test_search_tree

    stub(PageModuleResolverMock, :persistent_term_key, fn -> persistent_term_key end)

    search_tree =
      Enum.reduce(page_modules, %SearchTree.Node{}, fn page_module, acc ->
        SearchTree.add_route(acc, page_module.__route__(), page_module)
      end)

    :persistent_term.put(persistent_term_key, {search_tree, error_pages})

    on_exit(fn -> :persistent_term.erase(persistent_term_key) end)

    :ok
  end

  # A payload entry under a string key, with its value given as the serialized term.
  defp string_key_entry({key, serialized_term}) do
    key_hex =
      key
      |> to_string()
      |> binary_to_hex()

    ["b0#{key_hex}", serialized_term]
  end

  # The payload entry of the subscription switch's number, given as the serialized term.
  defp switch_number_entry(serialized_number) do
    string_key_entry({:switch_number, serialized_number})
  end

  setup do
    setup_asset_path_registry(AssetPathRegistryStub)
    AssetPathRegistry.register("hologram/runtime.js", "/hologram/runtime-1234567890abcdef.js")

    setup_asset_manifest_cache(AssetManifestCacheStub)

    setup_chunk_registry(ChunkRegistryStub)

    # Every page of the test build preloads no chunk, unless a test gives it some.
    Enum.each(@page_modules, &ETS.put(ChunkRegistryStub.ets_table_name(), {:page, &1}, []))

    setup_page_digest_registry(PageDigestRegistryStub)

    # The app has no error pages, unless a test gives it some.
    stub_page_module_resolver([])
  end

  describe "extract_params/2" do
    test "extracts params from URL path" do
      url_path = "/hologram-test-fixtures-runtime-controller-module1/111/ccc/222"

      assert extract_params(url_path, Module1) == %{"aaa" => "111", "bbb" => "222"}
    end

    test "decodes URL-encoded params" do
      url_path = "/hologram-test-fixtures-runtime-controller-module1/hello%20world/ccc/foo%2Fbar"

      assert extract_params(url_path, Module1) == %{"aaa" => "hello world", "bbb" => "foo/bar"}
    end

    test "decodes escaped dot segments" do
      url_path = "/hologram-test-fixtures-runtime-controller-module1/~../ccc/~."

      assert extract_params(url_path, Module1) == %{"aaa" => "..", "bbb" => "."}
    end

    test "ignores a trailing slash" do
      url_path = "/hologram-test-fixtures-runtime-controller-module1/111/ccc/222/"

      assert extract_params(url_path, Module1) == %{"aaa" => "111", "bbb" => "222"}
    end

    test "extracts params from URL path without a leading slash" do
      url_path = "hologram-test-fixtures-runtime-controller-module1/111/ccc/222"

      assert extract_params(url_path, Module1) == %{"aaa" => "111", "bbb" => "222"}
    end
  end

  describe "apply_cookie_ops/2" do
    setup do
      [conn: Plug.Test.conn(:get, "/")]
    end

    test "applies put operation with default cookie opts", %{conn: conn} do
      cookie_struct = %Cookie{value: "test_value"}
      cookie_ops = %{"test_cookie" => cookie_struct}

      result = apply_cookie_ops(conn, cookie_ops)

      assert result.resp_cookies == %{
               "test_cookie" => %{
                 value: "%Hg20AAAAKdGVzdF92YWx1ZQ",
                 http_only: true,
                 same_site: "Lax",
                 secure: true
               }
             }
    end

    test "applies put operation with custom cookie opts", %{conn: conn} do
      cookie_struct = %Cookie{
        value: "test_value",
        domain: "example.com",
        http_only: false,
        max_age: 3_600,
        path: "/admin",
        same_site: :strict,
        secure: false
      }

      cookie_ops = %{"test_cookie" => cookie_struct}

      result = apply_cookie_ops(conn, cookie_ops)

      assert result.resp_cookies == %{
               "test_cookie" => %{
                 value: "%Hg20AAAAKdGVzdF92YWx1ZQ",
                 domain: "example.com",
                 http_only: false,
                 path: "/admin",
                 same_site: "Strict",
                 secure: false,
                 max_age: 3_600
               }
             }
    end

    test "applies delete operation", %{conn: conn} do
      cookie_ops = %{"existing_cookie" => :delete}

      result = apply_cookie_ops(conn, cookie_ops)

      assert result.resp_cookies == %{
               "existing_cookie" => %{universal_time: {{1970, 1, 1}, {0, 0, 0}}, max_age: 0}
             }
    end

    test "applies multiple operations", %{conn: conn} do
      cookie_struct_1 = %Cookie{value: "new_value_1", path: "/path-1"}
      cookie_struct_2 = %Cookie{value: "new_value_2", path: "/path-2"}

      cookie_ops = %{
        "new_cookie_1" => cookie_struct_1,
        "new_cookie_2" => cookie_struct_2,
        "old_cookie" => :delete
      }

      result = apply_cookie_ops(conn, cookie_ops)

      # Check new cookies are set
      assert result.resp_cookies["new_cookie_1"][:value]
      assert result.resp_cookies["new_cookie_2"][:value]

      # Check old cookie is deleted
      assert result.resp_cookies["old_cookie"] == %{
               universal_time: {{1970, 1, 1}, {0, 0, 0}},
               max_age: 0
             }
    end

    test "handles empty cookie operations", %{conn: conn} do
      cookie_ops = %{}

      result = apply_cookie_ops(conn, cookie_ops)

      assert result.resp_cookies == %{}
    end

    test "filters out nil cookie opts", %{conn: conn} do
      cookie_struct = %Cookie{
        value: "test_value",
        domain: nil,
        http_only: true,
        max_age: nil,
        path: "/test-path",
        same_site: :strict,
        secure: nil
      }

      cookie_ops = %{"test_cookie" => cookie_struct}

      result = apply_cookie_ops(conn, cookie_ops)

      cookie_data = result.resp_cookies["test_cookie"]

      # Should include non-nil opts
      assert cookie_data.http_only == true
      assert cookie_data.path == "/test-path"
      assert cookie_data.same_site == "Strict"

      # Should not include nil opts
      refute Map.has_key?(cookie_data, :domain)
      refute Map.has_key?(cookie_data, :max_age)
      refute Map.has_key?(cookie_data, :secure)
    end
  end

  describe "apply_session_ops/2" do
    setup do
      conn =
        :get
        |> Plug.Test.conn("/")
        |> Plug.Test.init_test_session(%{"existing_key" => "existing_value"})

      [conn: conn]
    end

    test "applies put operation", %{conn: conn} do
      session_ops = %{"new_key" => {:put, "new_value"}}

      result = apply_session_ops(conn, session_ops)

      assert result.private == %{
               plug_session_fetch: :done,
               plug_session: %{"existing_key" => "existing_value", "new_key" => "new_value"},
               plug_session_info: :write
             }
    end

    test "applies delete operation", %{conn: conn} do
      session_ops = %{"existing_key" => :delete}

      result = apply_session_ops(conn, session_ops)

      assert result.private == %{
               plug_session_fetch: :done,
               plug_session: %{},
               plug_session_info: :write
             }
    end

    test "applies multiple operations", %{conn: conn} do
      session_ops = %{
        "new_key_1" => {:put, "new_value_1"},
        "new_key_2" => {:put, "new_value_2"},
        "existing_key" => :delete
      }

      result = apply_session_ops(conn, session_ops)

      assert result.private == %{
               plug_session_fetch: :done,
               plug_session: %{"new_key_1" => "new_value_1", "new_key_2" => "new_value_2"},
               plug_session_info: :write
             }
    end

    test "handles empty cookie operations", %{conn: conn} do
      session_ops = %{}

      result = apply_session_ops(conn, session_ops)

      assert result.private == %{
               plug_session_fetch: :done,
               plug_session: %{"existing_key" => "existing_value"},
               plug_session_info: :write
             }
    end
  end

  describe "build_boot_data/1" do
    setup do
      fields = %{
        chunk_digests: ["AAAAAAAA"],
        csrf_token: "my_csrf_token",
        identity_tag: "my_identity_tag",
        instance_id: "my_instance_id",
        instance_token: "my_instance_token",
        mount_data: %{
          actor_user_id: "02x9QDX4pOzriCIlt0xKjn",
          component_registry: %{"page" => %{module: Module1, struct: %Component{}}},
          page_module: Module1,
          page_params: %{key: "value"},
          sync_answers: %{"{\"entity\":\"MyApp.Tag\"}" => ["t1"]},
          sync_applied: %{replica_id: "0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e0f", seq: 3},
          sync_count_types: %{"posts" => ["MyApp.Post"]},
          sync_counts: %{"posts" => 2},
          sync_inverses: %{"MyApp.Tag" => %{posts: ["MyApp.Post", "tags"]}},
          sync_lazy_keys: %{"{\"entity\":\"MyApp.Post\"}" => ["p1"]},
          sync_log_seq: "9007199254740995",
          sync_point: "9007199254740993",
          sync_policy_digest: "fedcba9876543210fedcba9876543210",
          sync_rebuild_seq: 3,
          sync_rows: %{"posts" => []},
          sync_tokens_digest: "0123456789abcdef0123456789abcdef"
        },
        page_digest: "abcdef1234567890",
        replica_id: "my_replica_id",
        replica_token: "my_replica_token",
        requested_page: nil,
        self_echoes: [%Component.Action{name: :refresh, params: %{}, target: "page"}],
        server_error: nil,
        sub_receipt_adds: [{:room, "page", "token"}],
        sub_receipt_drops: [{:lobby, "page"}],
        user_seal: "my_user_seal"
      }

      [fields: fields]
    end

    # The first page and a navigation describe a page by the same fields, built the same way, so
    # the two cannot drift apart. The markup is the first page's tree, and the document-wide values
    # a navigation already has join the page's.
    test "carries a navigation's page fields without the tree, and the document-wide values", %{
      fields: fields
    } do
      assert fields
             |> build_boot_data()
             |> Map.keys()
             |> Enum.sort() == [
               :actorEntityId,
               :actorKey,
               :assetManifest,
               :buildDigest,
               :chunks,
               :chunksDigest,
               :componentRegistry,
               :csrfToken,
               :identityTag,
               :instanceId,
               :instanceToken,
               :pageDigest,
               :pageModule,
               :pageParams,
               :replicaId,
               :replicaToken,
               :selfEchoes,
               :subReceiptAdds,
               :subReceiptDrops,
               :syncAnswers,
               :syncApplied,
               :syncCountTypes,
               :syncCounts,
               :syncInverses,
               :syncLazyKeys,
               :syncLogSeq,
               :syncPoint,
               :syncPolicyDigest,
               :syncRebuildSeq,
               :syncRows,
               :syncTokensDigest,
               :userSeal
             ]
    end

    test "sends a user id no user entity can have with no entity id", %{fields: fields} do
      boot_data = build_boot_data(put_in(fields.mount_data.actor_user_id, 7))

      assert boot_data.actorEntityId == nil
      assert boot_data.actorKey == "i7"
    end

    test "sends no applied batches as null", %{fields: fields} do
      boot_data = build_boot_data(put_in(fields.mount_data.sync_applied, nil))

      assert Map.fetch!(boot_data, :syncApplied) == nil
    end

    test "sends no digest of the sync tokens as null", %{fields: fields} do
      decoded =
        fields
        |> put_in([:mount_data, :sync_tokens_digest], nil)
        |> build_boot_data()
        |> Jason.encode!()
        |> Jason.decode!()

      assert Map.fetch!(decoded, "syncTokensDigest") == nil
    end

    test "carries the requested page of an error page as a navigation's payload does", %{
      fields: fields
    } do
      requested_page = %{module: Module2, params: %{my_key: "my_value"}}
      error_page_fields = %{fields | requested_page: requested_page}

      boot_data = build_boot_data(error_page_fields)

      payload =
        build_page_data_payload(Map.merge(error_page_fields, %{ported_functions: nil, tree: []}))

      assert fragment_json(boot_data.requestedPage.pageModule) == Serializer.serialize!(Module2)
      assert Jason.encode!(boot_data.requestedPage) == Jason.encode!(payload.requestedPage)
    end

    test "carries the text of the exception an error page is shown for as a navigation's payload does",
         %{fields: fields} do
      lines = [[%{tone: :banner, text: "** (RuntimeError) my message"}]]
      error_page_fields = %{fields | server_error: lines}

      assert build_boot_data(error_page_fields).serverError == lines

      assert build_page_data_payload(
               Map.merge(error_page_fields, %{ported_functions: nil, tree: []})
             ).serverError == lines
    end

    test "builds the page fields as a navigation's payload does", %{fields: fields} do
      boot_data = build_boot_data(fields)
      payload = build_page_data_payload(Map.merge(fields, %{ported_functions: nil, tree: []}))

      for key <- Map.keys(payload) -- [:tree, :type] do
        assert Jason.encode!(boot_data[key]) == Jason.encode!(payload[key])
      end
    end

    test "survives the JSON encoding it is sent over", %{fields: fields} do
      decoded =
        fields
        |> build_boot_data()
        |> Jason.encode!()
        |> Jason.decode!()

      assert decoded["assetManifest"]["hologram/runtime.js"] ==
               "/hologram/runtime-1234567890abcdef.js"

      assert decoded["actorEntityId"] == "02x9QDX4pOzriCIlt0xKjn"

      assert decoded["actorKey"] == "u02x9QDX4pOzriCIlt0xKjn"

      assert decoded["buildDigest"] == "89abcdef0123456789abcdef01234567"
      assert decoded["chunks"] == ["AAAAAAAA"]
      assert decoded["chunksDigest"] == "fedcba9876543210fedcba9876543210"
      assert decoded["csrfToken"] == "my_csrf_token"
      assert decoded["identityTag"] == "my_identity_tag"
      assert decoded["userSeal"] == "my_user_seal"
      assert decoded["instanceId"] == "my_instance_id"
      assert decoded["pageDigest"] == "abcdef1234567890"
      assert decoded["pageParams"] == serialized_term(%{key: "value"})
      assert decoded["replicaId"] == "my_replica_id"
      assert decoded["replicaToken"] == "my_replica_token"

      assert decoded["syncAnswers"] == %{~S|{"entity":"MyApp.Tag"}| => ["t1"]}

      assert decoded["syncApplied"] == %{
               "replicaId" => "0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e0f",
               "seq" => 3
             }

      assert decoded["syncCountTypes"] == %{"posts" => ["MyApp.Post"]}
      assert decoded["syncCounts"] == %{"posts" => 2}
      assert decoded["syncInverses"] == %{"MyApp.Tag" => %{"posts" => ["MyApp.Post", "tags"]}}
      assert decoded["syncLazyKeys"] == %{~S|{"entity":"MyApp.Post"}| => ["p1"]}
      assert decoded["syncLogSeq"] == "9007199254740995"
      assert decoded["syncPoint"] == "9007199254740993"
      assert decoded["syncPolicyDigest"] == "fedcba9876543210fedcba9876543210"
      assert decoded["syncRebuildSeq"] == 3
      assert decoded["syncRows"] == %{"posts" => []}
      assert decoded["syncTokensDigest"] == "0123456789abcdef0123456789abcdef"
    end
  end

  describe "build_page_data_payload/1" do
    setup do
      fields = %{
        chunk_digests: ["AAAAAAAA", "BBBBBBBB"],
        mount_data: %{
          actor_user_id: "02x9QDX4pOzriCIlt0xKjn",
          component_registry: %{"page" => %{module: Module1, struct: %Component{}}},
          page_module: Module1,
          page_params: %{},
          sync_answers: %{"{\"entity\":\"MyApp.Tag\"}" => ["t1"]},
          sync_applied: %{replica_id: "0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e0f", seq: 3},
          sync_count_types: %{"posts" => ["MyApp.Post"]},
          sync_counts: %{"posts" => 2},
          sync_inverses: %{"MyApp.Tag" => %{posts: ["MyApp.Post", "tags"]}},
          sync_lazy_keys: %{"{\"entity\":\"MyApp.Post\"}" => ["p1"]},
          sync_log_seq: "9007199254740995",
          sync_point: "9007199254740993",
          sync_policy_digest: "fedcba9876543210fedcba9876543210",
          sync_rebuild_seq: 3,
          sync_rows: %{"posts" => []},
          sync_tokens_digest: "0123456789abcdef0123456789abcdef"
        },
        page_digest: "abcdef1234567890",
        ported_functions: nil,
        requested_page: nil,
        self_echoes: [%Component.Action{name: :refresh, params: %{}, target: "page"}],
        server_error: nil,
        sub_receipt_adds: [{:room, "page", "token"}],
        sub_receipt_drops: [{:lobby, "page"}],
        tree: [{:element, "div", [{"$key", [text: "a1b2c3:0"]}], [{:text, "abc"}]}]
      }

      [fields: fields]
    end

    test "carries the chunks the page needs before it mounts", %{fields: fields} do
      assert build_page_data_payload(fields).chunks == [
               "AAAAAAAA",
               "BBBBBBBB"
             ]
    end

    test "carries the digest naming the page's bundle", %{fields: fields} do
      assert %{pageDigest: "abcdef1234567890", type: "page"} = build_page_data_payload(fields)
    end

    # Each value lands under its own key, and they are encoded differently: everything but the tree
    # as a serialized term the client's reader walks, nested in the response as it is, the tree as
    # plain JSON.
    test "serializes each value under its own key", %{fields: fields} do
      payload = build_page_data_payload(fields)

      assert fragment_json(payload.componentRegistry) ==
               Serializer.serialize!(fields.mount_data.component_registry)

      assert fragment_json(payload.pageModule) == Serializer.serialize!(Module1)
      assert fragment_json(payload.pageParams) == Serializer.serialize!(%{})
      assert fragment_json(payload.selfEchoes) == Serializer.serialize!(fields.self_echoes)

      assert fragment_json(payload.subReceiptAdds) ==
               Serializer.serialize!(fields.sub_receipt_adds)

      assert fragment_json(payload.subReceiptDrops) ==
               Serializer.serialize!(fields.sub_receipt_drops)

      assert payload.tree == Renderer.encode_tree(fields.tree)
    end

    # Everything a mount reads travels beside the tree rather than inside it, so it is readable
    # before the render is patched in and never pays the escaping round trip the tree would cost.
    # The data layer reads the acting user and the rows as plain JSON, so they are nested as they
    # are rather than serialized as terms.
    test "carries the acting user, the rows the render read, its point and digest of the sync tokens as plain JSON",
         %{
           fields: fields
         } do
      decoded =
        fields
        |> build_page_data_payload()
        |> Jason.encode!()
        |> Jason.decode!()

      assert decoded["actorEntityId"] == "02x9QDX4pOzriCIlt0xKjn"

      assert decoded["actorKey"] == "u02x9QDX4pOzriCIlt0xKjn"

      assert decoded["syncAnswers"] == %{~S|{"entity":"MyApp.Tag"}| => ["t1"]}

      assert decoded["syncApplied"] == %{
               "replicaId" => "0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e0f",
               "seq" => 3
             }

      assert decoded["syncCountTypes"] == %{"posts" => ["MyApp.Post"]}
      assert decoded["syncCounts"] == %{"posts" => 2}
      assert decoded["syncInverses"] == %{"MyApp.Tag" => %{"posts" => ["MyApp.Post", "tags"]}}
      assert decoded["syncLazyKeys"] == %{~S|{"entity":"MyApp.Post"}| => ["p1"]}
      assert decoded["syncLogSeq"] == "9007199254740995"
      assert decoded["syncPoint"] == "9007199254740993"
      assert decoded["syncPolicyDigest"] == "fedcba9876543210fedcba9876543210"
      assert decoded["syncRebuildSeq"] == 3
      assert decoded["syncRows"] == %{"posts" => []}
      assert decoded["syncTokensDigest"] == "0123456789abcdef0123456789abcdef"
    end

    # The browser's rules read the acting user as the server's data layer does, so a user id no user
    # entity can have goes as no entity id, while the id's exact text still says whose rows and
    # writes they are.
    test "sends a user id no user entity can have as text, with no entity id", %{fields: fields} do
      for {user_id, actor_key} <- [{7, "i7"}, {"abc", "sabc"}] do
        payload = build_page_data_payload(put_in(fields.mount_data.actor_user_id, user_id))

        assert payload.actorEntityId == nil
        assert payload.actorKey == actor_key
      end
    end

    # A browser reads a JSON number as a double, so these two would arrive as one owner.
    test "keeps two integer user ids past 2^53 apart in JSON", %{fields: fields} do
      [first, second] =
        for user_id <- [9_007_199_254_740_992, 9_007_199_254_740_993] do
          fields
          |> put_in([:mount_data, :actor_user_id], user_id)
          |> build_page_data_payload()
          |> Jason.encode!()
          |> Jason.decode!()
          |> Map.fetch!("actorKey")
        end

      assert first == "i9007199254740992"
      assert second == "i9007199254740993"
    end

    test "sends no acting user as none", %{fields: fields} do
      payload = build_page_data_payload(put_in(fields.mount_data.actor_user_id, nil))

      assert payload.actorEntityId == nil
      assert payload.actorKey == nil
    end

    test "sends no digest of the sync tokens as null", %{fields: fields} do
      decoded =
        fields
        |> put_in([:mount_data, :sync_tokens_digest], nil)
        |> build_page_data_payload()
        |> Jason.encode!()
        |> Jason.decode!()

      assert Map.fetch!(decoded, "syncTokensDigest") == nil
    end

    test "carries what a mount reads beside the tree", %{fields: fields} do
      assert fields
             |> build_page_data_payload()
             |> Map.keys()
             |> Enum.sort() == [
               :actorEntityId,
               :actorKey,
               :buildDigest,
               :chunks,
               :chunksDigest,
               :componentRegistry,
               :pageDigest,
               :pageModule,
               :pageParams,
               :selfEchoes,
               :subReceiptAdds,
               :subReceiptDrops,
               :syncAnswers,
               :syncApplied,
               :syncCountTypes,
               :syncCounts,
               :syncInverses,
               :syncLazyKeys,
               :syncLogSeq,
               :syncPoint,
               :syncPolicyDigest,
               :syncRebuildSeq,
               :syncRows,
               :syncTokensDigest,
               :tree,
               :type
             ]
    end

    test "carries the names of the ported functions when they are given", %{fields: fields} do
      payload = build_page_data_payload(%{fields | ported_functions: ["String.trim/1"]})

      assert payload.portedFunctions == ["String.trim/1"]
    end

    test "carries the requested page of an error page", %{fields: fields} do
      requested_page = %{module: Module2, params: %{my_key: "my_value"}}
      payload = build_page_data_payload(%{fields | requested_page: requested_page})

      assert %{pageModule: page_module, pageParams: page_params} = payload.requestedPage

      assert fragment_json(page_module) == Serializer.serialize!(Module2)
      assert fragment_json(page_params) == Serializer.serialize!(%{my_key: "my_value"})

      # The error page itself is still described by the fields of its own.
      assert fragment_json(payload.pageModule) == Serializer.serialize!(Module1)
      assert fragment_json(payload.pageParams) == Serializer.serialize!(%{})
    end

    # A serialized term is nested in the response as a value, not as a string holding one, so the
    # client parses the response once and nothing inside the term is escaped on the way.
    test "survives the JSON encoding it is sent over", %{fields: fields} do
      payload = build_page_data_payload(fields)

      decoded =
        payload
        |> Jason.encode!()
        |> Jason.decode!()

      assert decoded["type"] == "page"
      assert decoded["buildDigest"] == "89abcdef0123456789abcdef01234567"
      assert decoded["chunks"] == payload.chunks
      assert decoded["chunksDigest"] == "fedcba9876543210fedcba9876543210"
      assert decoded["pageDigest"] == "abcdef1234567890"
      assert decoded["tree"] == payload.tree

      assert decoded["pageModule"] == [
               4,
               "aElixir.Hologram.Test.Fixtures.Controller.Module1"
             ]

      serialized_component_registry = Serializer.serialize!(fields.mount_data.component_registry)
      assert decoded["componentRegistry"] == Jason.decode!(serialized_component_registry)
    end

    test "describes a redirect to a page the client can ask for itself" do
      payload = build_page_data_payload({:redirect, "/my-target", Module1, %{key: "value"}})

      assert payload.type == "redirect"
      assert payload.to == "/my-target"
      assert fragment_json(payload.pageModule) == Serializer.serialize!(Module1)
      assert fragment_json(payload.pageParams) == Serializer.serialize!(%{key: "value"})
    end

    # The page clause matches a map and the redirect clauses match tuples, so nothing a page
    # payload gained can leak into a redirect one.
    test "a redirect carries none of the page fields" do
      payload = build_page_data_payload({:redirect, "/my-target", Module1, %{key: "value"}})

      keys =
        payload
        |> Map.keys()
        |> Enum.sort()

      assert keys == [:pageModule, :pageParams, :to, :type]
    end

    # A target no page owns is the client's cue to hand it to the browser, so it carries nothing to
    # ask for.
    test "describes a redirect to a target no page owns" do
      assert build_page_data_payload({:redirect, "https://example.com/x", nil, nil}) == %{
               to: "https://example.com/x",
               type: "redirect"
             }
    end

    test "redirect survives the JSON encoding it is sent over" do
      payload = build_page_data_payload({:redirect, "/my-target", Module1, %{key: "value"}})

      decoded =
        payload
        |> Jason.encode!()
        |> Jason.decode!()

      assert decoded["type"] == "redirect"
      assert decoded["to"] == "/my-target"

      assert decoded["pageModule"] == [
               4,
               "aElixir.Hologram.Test.Fixtures.Controller.Module1"
             ]
    end
  end

  describe "resolve_redirect_target/3" do
    setup do
      stub_page_module_resolver([Module1, Module111, Module11, Module32, Module4])
    end

    test "resolves a path to the page that owns it" do
      to = Module4.__route__()

      assert resolve_redirect_target(to, "/", "") == {:redirect, to, Module4, %{}}
    end

    test "casts params carried by the path" do
      assert {:redirect, _to, Module1, %{aaa: 111, bbb: 222}} =
               resolve_redirect_target(
                 "/hologram-test-fixtures-runtime-controller-module1/111/ccc/222",
                 "/",
                 ""
               )
    end

    test "decodes params carried by the path" do
      assert {:redirect, _to, Module11, %{param_a: "hello world", param_b: "x"}} =
               resolve_redirect_target(
                 "/hologram-test-fixtures-controller-module11/hello%20world/x",
                 "/",
                 ""
               )
    end

    # Module32 declares params its route does not name, so these can only have come from the query
    # string, and param_b being an integer shows they are cast rather than passed through.
    test "casts params carried by the query string" do
      assert {:redirect, _to, Module32, %{param_a: "hello world", param_b: 42}} =
               resolve_redirect_target(
                 "/hologram-test-fixtures-controller-module32?param_a=hello+world&param_b=42",
                 "/",
                 ""
               )
    end

    # A redirect target is a URL someone wrote, and it can carry params meant for something other
    # than the page. Casting those raises, which would turn the redirect into a 500.
    test "leaves out a query param the page does not declare" do
      to = Module4.__route__() <> "?utm_source=x"

      assert resolve_redirect_target(to, "/", "") == {:redirect, to, Module4, %{}}
    end

    test "keeps the params the page declares when undeclared ones travel with them" do
      to =
        "/hologram-test-fixtures-controller-module11/hello%20world/x?utm_source=y"

      assert {:redirect, ^to, Module11, %{param_a: "hello world", param_b: "x"}} =
               resolve_redirect_target(to, "/", "")
    end

    test "gives a query param with an empty value its default" do
      assert {:redirect, _to, Module111, %{param_a: "x", category: nil, page: 1}} =
               resolve_redirect_target(
                 "/hologram-test-fixtures-controller-module111/x?category=&page=",
                 "/",
                 ""
               )
    end

    test "keeps the path value of a route param the query string names too" do
      assert {:redirect, _to, Module11, %{param_a: "hello", param_b: "x"}} =
               resolve_redirect_target(
                 "/hologram-test-fixtures-controller-module11/hello/x?param_a=other",
                 "/",
                 ""
               )
    end

    test "resolves a target no page owns to no module" do
      assert resolve_redirect_target("https://example.com/x", "/", "") ==
               {:redirect, "https://example.com/x", nil, nil}
    end

    # The same path can exist here and elsewhere, so a target naming another origin has to stay
    # the browser's business even when this app happens to own a route spelled the same way.
    test "resolves a target on another origin to no module, path collision or not" do
      to = "https://example.com" <> Module4.__route__()

      assert resolve_redirect_target(to, "/", "") == {:redirect, to, nil, nil}
    end

    test "resolves a protocol-relative target to no module" do
      to = "//example.com" <> Module4.__route__()

      assert resolve_redirect_target(to, "/", "") == {:redirect, to, nil, nil}
    end

    # A scheme with no authority still names something other than a path within this app.
    test "resolves a target carrying a scheme to no module" do
      to = "https://" <> Module4.__route__()

      assert resolve_redirect_target(to, "/", "") == {:redirect, to, nil, nil}
    end

    test "resolves a path with an empty segment to no module" do
      to = "/hologram-test-fixtures-runtime-controller-module1//111/ccc/222"

      assert resolve_redirect_target(to, "/", "") == {:redirect, to, nil, nil}
    end

    test "resolves a path the framework itself serves to no module" do
      assert resolve_redirect_target("/hologram/ping", "/", "") ==
               {:redirect, "/hologram/ping", nil, nil}
    end

    test "resolves a relative target against a path one level deep" do
      to = Module4.__route__()
      "/" <> target = to

      assert resolve_redirect_target(target, "/settings", "") == {:redirect, to, Module4, %{}}
    end

    test "resolves a relative target against a path two levels deep" do
      assert {:redirect, "/hologram-test-fixtures-controller-module11/hello/y", Module11,
              %{param_a: "hello", param_b: "y"}} =
               resolve_redirect_target(
                 "y",
                 "/hologram-test-fixtures-controller-module11/hello/x",
                 "a=1"
               )
    end

    test "resolves a relative target with dot segments" do
      to = Module4.__route__()

      assert resolve_redirect_target("../.." <> to, "/a/b/c", "") ==
               {:redirect, to, Module4, %{}}
    end

    test "reads a backslash in the path of a relative target as a slash, as a browser does" do
      assert resolve_redirect_target("a\\b/../done", "/projects/5", "") ==
               {:redirect, "/projects/a/done", nil, nil}

      assert resolve_redirect_target("a\\b?x=\\c#\\d", "/projects/5", "") ==
               {:redirect, "/projects/a/b?x=\\c#\\d", nil, nil}
    end

    test "resolves a target that is only a query string against the path, dropping its own query string" do
      path = "/hologram-test-fixtures-controller-module32"
      to = path <> "?param_a=x&param_b=42"

      assert resolve_redirect_target("?param_a=x&param_b=42", path, "param_a=y&param_b=1") ==
               {:redirect, to, Module32, %{param_a: "x", param_b: 42}}
    end

    test "keeps the fragment and the query string of a relative target" do
      "/" <> target = Module4.__route__() <> "?a=1#my-fragment"

      assert resolve_redirect_target(target, "/settings", "") ==
               {:redirect, "/" <> target, Module4, %{}}
    end

    test "keeps the path and the query string when the target is only a fragment" do
      path = Module4.__route__()

      assert resolve_redirect_target("#my-fragment", path, "a=1") ==
               {:redirect, path <> "?a=1#my-fragment", Module4, %{}}

      assert resolve_redirect_target("#my-fragment", path, "") ==
               {:redirect, path <> "#my-fragment", Module4, %{}}
    end

    test "resolves a relative target no page owns to no module" do
      assert resolve_redirect_target("no-such-page", "/projects/5", "") ==
               {:redirect, "/projects/no-such-page", nil, nil}
    end

    test "returns a target that isn't relative as given, whatever path it comes from" do
      path = Module4.__route__() <> "?a=1#my-fragment"

      assert resolve_redirect_target(path, "/projects/5", "b=2") ==
               {:redirect, path, Module4, %{}}

      for to <- ["https://example.com/x", "//example.com/x", "mailto:me@example.com", "\\\\login"] do
        assert resolve_redirect_target(to, "/projects/5", "b=2") == {:redirect, to, nil, nil}
      end
    end

    # Two slashes at the start would send the client to another site, and a browser reads a backslash
    # as a slash.
    test "keeps a relative target whose path resolves to one with two slashes at the start on this site" do
      assert resolve_redirect_target(".//example.com/x", "/settings", "") ==
               {:redirect, "/.//example.com/x", nil, nil}

      assert resolve_redirect_target("./\\example.com/x", "/settings", "") ==
               {:redirect, "/.//example.com/x", nil, nil}

      assert resolve_redirect_target("?a=1", "/\\example.com", "") ==
               {:redirect, "/./\\example.com?a=1", nil, nil}
    end
  end

  describe "handle_command_request/1" do
    test "returns 403 when CSRF token is missing from header" do
      payload = %{
        module: Module6,
        name: :my_command_a,
        params: %{},
        target: "my_target_1"
      }

      parsed_json =
        payload
        |> serialize_payload()
        |> Jason.decode!()

      conn =
        :post
        |> conn_with_parsed_json("/hologram/command", parsed_json)
        # No X-Csrf-Token header provided
        |> handle_command_request()

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 403
      assert conn.resp_body == "Forbidden"
    end

    test "returns 403 when CSRF token header is empty" do
      payload = %{
        module: Module6,
        name: :my_command_a,
        params: %{},
        target: "my_target_1"
      }

      parsed_json =
        payload
        |> serialize_payload()
        |> Jason.decode!()

      conn =
        :post
        |> conn_with_parsed_json("/hologram/command", parsed_json)
        |> Plug.Conn.put_req_header("x-csrf-token", "")
        |> handle_command_request()

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 403
      assert conn.resp_body == "Forbidden"
    end

    test "returns 403 when session CSRF token is missing" do
      payload = %{
        module: Module6,
        name: :my_command_a,
        params: %{},
        target: "my_target_1"
      }

      parsed_json =
        payload
        |> serialize_payload()
        |> Jason.decode!()

      conn =
        :post
        |> conn_with_parsed_json("/hologram/command", parsed_json, %{})
        # No session token, but provide header token
        |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
        |> handle_command_request()

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 403
      assert conn.resp_body == "Forbidden"
    end

    test "returns 403 when CSRF token validation fails" do
      payload = %{
        module: Module6,
        name: :my_command_a,
        params: %{},
        target: "my_target_1"
      }

      {another_masked_token, _another_unmasked_token} = CSRFProtection.generate_tokens()

      parsed_json =
        payload
        |> serialize_payload()
        |> Jason.decode!()

      conn =
        :post
        |> conn_with_parsed_json("/hologram/command", parsed_json)
        # Use a different masked token that won't validate against the session token
        |> Plug.Conn.put_req_header("x-csrf-token", another_masked_token)
        |> handle_command_request()

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 403
      assert conn.resp_body == "Forbidden"
    end

    test "logs warning when CSRF token validation fails" do
      payload = %{
        module: Module6,
        name: :my_command_a,
        params: %{},
        target: "my_target_1"
      }

      parsed_json =
        payload
        |> serialize_payload()
        |> Jason.decode!()

      log =
        capture_log(fn ->
          :post
          |> conn_with_parsed_json("/hologram/command", parsed_json)
          # No X-Csrf-Token header provided
          |> handle_command_request()
        end)

      assert log =~ "CSRF token validation failed"
    end

    test "processes command successfully when CSRF token validation succeeds" do
      conn = execute_successful_command_request()
      response = Jason.decode!(conn.resp_body)

      assert response == %{
               "action" => serialized_term(nil),
               "chunks" => [],
               "selfEchoChannels" => serialized_term([]),
               "selfEchoes" => serialized_term([]),
               "status" => 1,
               "subReceiptAdds" => serialized_term([]),
               "subReceiptDrops" => serialized_term([]),
               "subReceiptDropsRefused" => false
             }
    end

    test "skips the command and sends the terminal response when middleware terminates" do
      conn =
        execute_command_request(%{
          module: Module23,
          name: :my_command,
          params: %{},
          target: "my_target_1"
        })

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 403
    end

    test "runs middleware before the command and passes the enriched server" do
      conn =
        execute_command_request(%{
          module: Module24,
          name: :my_command,
          params: %{},
          target: "my_target_1"
        })

      response = Jason.decode!(conn.resp_body)

      assert response["action"] ==
               serialized_term(%Component.Action{
                 name: :my_action,
                 params: %{marker: :injected_by_middleware},
                 target: "my_target_1"
               })
    end

    test "runs middleware as the session user" do
      session = Map.put(@session, :hologram_user_id, "0345qHnCxCNtMoI98fgkFd")

      parsed_json =
        %{
          module: Module100,
          name: :my_command_reporting_middleware_actor,
          params: %{},
          target: "my_target_1"
        }
        |> serialize_payload()
        |> Jason.decode!()

      conn =
        :post
        |> conn_with_parsed_json("/hologram/command", parsed_json, session)
        |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
        |> handle_command_request()

      response = Jason.decode!(conn.resp_body)

      assert response["action"] ==
               serialized_term(%Component.Action{
                 name: :my_action,
                 params: %{actor: "0345qHnCxCNtMoI98fgkFd"},
                 target: "my_target_1"
               })
    end

    test "runs a signed-out visitor's middleware in a session" do
      conn =
        execute_command_request(%{
          module: Module100,
          name: :my_command_reporting_middleware_session,
          params: %{},
          target: "my_target_1"
        })

      response = Jason.decode!(conn.resp_body)

      assert response["action"] ==
               serialized_term(%Component.Action{
                 name: :my_action,
                 params: %{in_session: true},
                 target: "my_target_1"
               })
    end

    test "passes the params of a page's command to middleware" do
      conn =
        execute_command_request(%{
          module: Module53,
          name: :my_command,
          params: %{a: 1, b: 2},
          target: "page"
        })

      response = Jason.decode!(conn.resp_body)

      assert response["action"] ==
               serialized_term(%Component.Action{
                 name: :my_action,
                 params: %{middleware_params: %{a: 1, b: 2}},
                 target: "page"
               })
    end

    test "passes the params of a component's command to middleware" do
      conn =
        execute_command_request(%{
          module: Module54,
          name: :my_command_a,
          params: %{a: 3, b: 4},
          target: "my_target_1"
        })

      response = Jason.decode!(conn.resp_body)

      assert response["action"] ==
               serialized_term(%Component.Action{
                 name: :my_action_a,
                 params: %{middleware_params: %{a: 3, b: 4}},
                 target: "my_target_1"
               })
    end

    test "exposes the command's params as server.params for the command handler" do
      conn =
        execute_command_request(%{
          module: Module54,
          name: :my_command_b,
          params: %{a: 5, b: 6},
          target: "my_target_1"
        })

      response = Jason.decode!(conn.resp_body)

      assert response["action"] ==
               serialized_term(%Component.Action{
                 name: :my_action_b,
                 params: %{params: %{a: 5, b: 6}, server_params: %{a: 5, b: 6}},
                 target: "my_target_1"
               })
    end

    test "establishes a Hologram session ID when absent" do
      payload = %{
        module: Module6,
        name: :my_command_a,
        params: %{},
        target: "my_target_1"
      }

      parsed_json =
        payload
        |> serialize_payload()
        |> Jason.decode!()

      session_without_hologram_id = %{@csrf_token_session_key => @unmasked_csrf_token}

      conn =
        :post
        |> conn_with_parsed_json("/hologram/command", parsed_json, session_without_hologram_id)
        |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
        |> handle_command_request()

      session_id = Session.get_session_id(conn)

      assert {:ok, _info} = UUID.info(session_id)
    end

    test "exposes the target as server.cid for the command handler" do
      payload = %{
        module: Module6,
        name: :my_command_accessing_cid,
        params: %{},
        target: "my_target_1"
      }

      conn = execute_command_request(payload)
      response = Jason.decode!(conn.resp_body)

      assert response["action"] ==
               serialized_term(%Component.Action{
                 name: :my_action_echoing_cid,
                 params: %{cid: "my_target_1"},
                 target: "my_target_1"
               })
    end

    test "encodes next action params with server-only attribute values replaced by the sentinel" do
      payload = %{
        module: Module6,
        name: :my_command_returning_entity_row,
        params: %{},
        target: "my_target_1"
      }

      conn = execute_command_request(payload)

      expected_sentinel =
        ~s'["atoken",{"t":"m","d":[["a__struct__","aElixir.Hologram.Entity.ServerOnly"],["a__meta__",{"t":"m","d":[["afield","atoken"]]}]]}]'

      assert String.contains?(conn.resp_body, expected_sentinel)
      refute String.contains?(conn.resp_body, "note_secret_v5")
      refute String.contains?(conn.resp_body, "tok_H2sB")
    end

    test "extracts instance_id from payload and exposes it via server.instance_id" do
      payload = %{
        instance_id: "my-instance-id",
        module: Module6,
        name: :my_command_accessing_instance_id,
        params: %{},
        target: "my_target_1"
      }

      conn = execute_command_request(payload)
      response = Jason.decode!(conn.resp_body)

      assert response["action"] ==
               serialized_term(%Component.Action{
                 name: :my_action_echoing_instance_id,
                 params: %{instance_id: "my-instance-id"},
                 target: "my_target_1"
               })
    end

    test "pre-populates server.subscriptions with only the target component's receipts" do
      # No registry entry is registered anywhere - the subscriptions come entirely from
      # the tab's own signed receipts, which is what makes this work when the command
      # lands on a node that does not hold the connection.
      payload = %{
        instance_id: "my-instance-id",
        module: Module6,
        name: :my_command_accessing_subscriptions,
        params: %{},
        sub_receipts: [
          Receipt.issue(:room_a, "my_target_1", "my-instance-id", nil),
          Receipt.issue(:room_b, "other_target", "my-instance-id", nil)
        ],
        target: "my_target_1"
      }

      conn = execute_command_request(payload)
      response = Jason.decode!(conn.resp_body)

      assert response["action"] ==
               serialized_term(%Component.Action{
                 name: :my_action_echoing_subscriptions,
                 params: %{subscriptions: [{:room_a, "my_target_1"}]},
                 target: "my_target_1"
               })
    end

    test "ignores a receipt whose binding has been tombstoned" do
      token = Receipt.issue(:room_a, "my_target_1", "my-instance-id", nil)
      {:ok, %Receipt{created_at: receipt_created_at}} = Receipt.verify(token)

      # Anchored to the receipt rather than to the clock, since a tombstone stamped in an
      # earlier millisecond than the receipt legitimately does not reject it.
      Tombstone.insert(
        {{:instance, "my-instance-id"}, :room_a, "my_target_1"},
        receipt_created_at + 1
      )

      payload = %{
        instance_id: "my-instance-id",
        module: Module6,
        name: :my_command_accessing_subscriptions,
        params: %{},
        sub_receipts: [token],
        target: "my_target_1"
      }

      conn = execute_command_request(payload)
      response = Jason.decode!(conn.resp_body)

      assert response["action"] ==
               serialized_term(%Component.Action{
                 name: :my_action_echoing_subscriptions,
                 params: %{subscriptions: []},
                 target: "my_target_1"
               })
    end

    test "pre-populates server.subscriptions to an empty list when no registry entry exists" do
      payload = %{
        instance_id: "test-unknown-instance-id",
        module: Module6,
        name: :my_command_accessing_subscriptions,
        params: %{},
        target: "my_target_1"
      }

      conn = execute_command_request(payload)
      response = Jason.decode!(conn.resp_body)

      assert response["action"] ==
               serialized_term(%Component.Action{
                 name: :my_action_echoing_subscriptions,
                 params: %{subscriptions: []},
                 target: "my_target_1"
               })
    end

    test "drives SubscriptionRegistry.apply_deltas after a command calls put_subscription" do
      :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity("my-instance-id", self(), @hologram_session_id, nil)

      execute_command_request(%{
        instance_id: "my-instance-id",
        module: Module6,
        name: :my_command_putting_subscription,
        params: %{},
        target: "my_target_1"
      })

      assert SubscriptionRegistry.bindings_of("my-instance-id") == %{
               {:room_a, "my_target_1"} => nil
             }
    end

    test "drives SubscriptionRegistry.apply_deltas after a command calls delete_subscription" do
      :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity("my-instance-id", self(), @hologram_session_id, nil)

      SubscriptionRegistry.apply_deltas(
        "my-instance-id",
        [{:room_a, "my_target_1"}],
        [],
        "seed-user-id"
      )

      execute_command_request(%{
        instance_id: "my-instance-id",
        module: Module6,
        name: :my_command_deleting_subscription,
        params: %{},
        target: "my_target_1"
      })

      assert SubscriptionRegistry.bindings_of("my-instance-id") == %{}
    end

    test "applies adds and drops together when a command calls put_subscription and delete_subscription" do
      :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity("my-instance-id", self(), @hologram_session_id, nil)

      SubscriptionRegistry.apply_deltas(
        "my-instance-id",
        [{:room_a, "my_target_1"}],
        [],
        "seed-user-id"
      )

      execute_command_request(%{
        instance_id: "my-instance-id",
        module: Module6,
        name: :my_command_putting_and_deleting_subscriptions,
        params: %{},
        target: "my_target_1"
      })

      assert SubscriptionRegistry.bindings_of("my-instance-id") == %{
               {:room_b, "my_target_1"} => nil
             }
    end

    test "writes an instance-level binding-shape tombstone for each dropped key" do
      :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity("my-instance-id", self(), @hologram_session_id, nil)

      SubscriptionRegistry.apply_deltas(
        "my-instance-id",
        [{:room_a, "my_target_1"}],
        [],
        "seed-user-id"
      )

      execute_command_request(%{
        instance_id: "my-instance-id",
        module: Module6,
        name: :my_command_deleting_subscription,
        params: %{},
        target: "my_target_1"
      })

      tombstone_key = {{:instance, "my-instance-id"}, :room_a, "my_target_1"}

      assert [{^tombstone_key, _created_at}] =
               :ets.lookup(Tombstone.ets_table_name(), tombstone_key)
    end

    test "writes the tombstone of a dropped key for the request's instance" do
      start_supervised!(Store)

      instance = Instance.new("my_db")
      Instance.put_current(instance)

      :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity("my-instance-id", self(), @hologram_session_id, nil)

      SubscriptionRegistry.apply_deltas(
        "my-instance-id",
        [{:room_a, "my_target_1"}],
        [],
        "seed-user-id"
      )

      execute_command_request(%{
        instance_id: "my-instance-id",
        module: Module6,
        name: :my_command_deleting_subscription,
        params: %{},
        target: "my_target_1"
      })

      tombstone_key = {instance.id, {{:instance, "my-instance-id"}, :room_a, "my_target_1"}}

      assert [{^tombstone_key, _created_at}] = :ets.tab2list(Tombstone.ets_table_name())
    end

    test "writes no tombstones when the command handler raises before subscription_ops flushes" do
      :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity("my-instance-id", self(), @hologram_session_id, nil)

      SubscriptionRegistry.apply_deltas(
        "my-instance-id",
        [{:room_a, "my_target_1"}],
        [],
        "seed-user-id"
      )

      payload = %{
        instance_id: "my-instance-id",
        module: Module6,
        name: :my_command_deleting_subscription_then_raising,
        params: %{},
        target: "my_target_1"
      }

      assert_raise RuntimeError, "boom", fn -> execute_command_request(payload) end

      assert :ets.tab2list(Tombstone.ets_table_name()) == []
    end

    test "leaves SubscriptionRegistry bindings unchanged when subscription_ops is empty" do
      :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity("my-instance-id", self(), @hologram_session_id, nil)

      SubscriptionRegistry.apply_deltas(
        "my-instance-id",
        [{:pre_existing, "page"}],
        [],
        "seed-user-id"
      )

      execute_command_request(%{
        instance_id: "my-instance-id",
        module: Module6,
        name: :my_command_a,
        params: %{},
        target: "my_target_1"
      })

      assert SubscriptionRegistry.bindings_of("my-instance-id") == %{
               {:pre_existing, "page"} => "seed-user-id"
             }
    end

    test "starts with no notes of the removals an earlier request made" do
      :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

      RemovalNotes.start()
      RemovalNotes.put({{:user, 7}, :room_a, "page"}, 1_700_000_000_000)

      execute_command_request(%{
        instance_id: "my-instance-id",
        module: Module6,
        name: :my_command_a,
        params: %{},
        target: "my_target_1"
      })

      assert RemovalNotes.get({:room_a, "page"}) == %{}
    end

    test "does not flush subscription_ops when the command raises" do
      :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity("my-instance-id", self(), @hologram_session_id, nil)

      payload = %{
        instance_id: "my-instance-id",
        module: Module6,
        name: :my_command_putting_subscription_then_raising,
        params: %{},
        target: "my_target_1"
      }

      assert_raise RuntimeError, "boom", fn -> execute_command_request(payload) end

      assert SubscriptionRegistry.bindings_of("my-instance-id") == %{}
    end

    test "embeds a receipt entry in the response for each newly-added subscription" do
      :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity("my-instance-id", self(), @hologram_session_id, nil)

      conn =
        execute_command_request(%{
          instance_id: "my-instance-id",
          module: Module6,
          name: :my_command_putting_subscription,
          params: %{},
          target: "my_target_1"
        })

      %{"subReceiptAdds" => sub_receipt_adds} = Jason.decode!(conn.resp_body)

      # One receipt: its token is signed, so the channel and the cid are what can be asserted.
      assert [
               4,
               %{"t" => "l", "d" => [%{"t" => "t", "d" => ["aroom_a", "smy_target_1", _token]}]}
             ] =
               sub_receipt_adds
    end

    # The binding keeps the authorization it was made with, so a receipt signed for the current
    # user could fail to restore it.
    test "embeds no receipt entry in the response for a bound subscription the page holds a receipt for" do
      :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity("my-instance-id", self(), @hologram_session_id, nil)

      SubscriptionRegistry.apply_deltas("my-instance-id", [{:room_a, "my_target_1"}], [], nil)

      conn =
        execute_command_request(%{
          instance_id: "my-instance-id",
          module: Module6,
          name: :my_command_putting_subscription,
          params: %{},
          sub_receipts: [Receipt.issue(:room_a, "my_target_1", "my-instance-id", nil)],
          target: "my_target_1"
        })

      %{"subReceiptAdds" => sub_receipt_adds} = Jason.decode!(conn.resp_body)

      assert sub_receipt_adds == serialized_term([])
    end

    test "embeds a drop entry in the response for each newly-dropped subscription" do
      :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity("my-instance-id", self(), @hologram_session_id, nil)

      SubscriptionRegistry.apply_deltas(
        "my-instance-id",
        [{:room_a, "my_target_1"}],
        [],
        "seed-user-id"
      )

      conn =
        execute_command_request(%{
          instance_id: "my-instance-id",
          module: Module6,
          name: :my_command_deleting_subscription,
          params: %{},
          target: "my_target_1"
        })

      %{"subReceiptDrops" => sub_receipt_drops} = Jason.decode!(conn.resp_body)

      assert sub_receipt_drops == serialized_term([{:room_a, "my_target_1"}])
    end

    test "embeds adds and drops together when a command both puts and deletes subscriptions" do
      :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity("my-instance-id", self(), @hologram_session_id, nil)

      SubscriptionRegistry.apply_deltas(
        "my-instance-id",
        [{:room_a, "my_target_1"}],
        [],
        "seed-user-id"
      )

      conn =
        execute_command_request(%{
          instance_id: "my-instance-id",
          module: Module6,
          name: :my_command_putting_and_deleting_subscriptions,
          params: %{},
          target: "my_target_1"
        })

      %{
        "subReceiptAdds" => sub_receipt_adds,
        "subReceiptDrops" => sub_receipt_drops
      } =
        Jason.decode!(conn.resp_body)

      assert [
               4,
               %{"t" => "l", "d" => [%{"t" => "t", "d" => ["aroom_b", "smy_target_1", _token]}]}
             ] =
               sub_receipt_adds

      assert sub_receipt_drops == serialized_term([{:room_a, "my_target_1"}])
    end

    test "keeps a command's subscription changes off the bindings once the tab's page moved on" do
      :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity("my-instance-id", self(), @hologram_session_id, nil)

      SubscriptionRegistry.replace_bindings("my-instance-id", [{:room_a, "my_target_1"}], nil)

      mark_replaced_at("my-instance-id", System.system_time(:millisecond) + 60_000)

      capture_log(fn ->
        execute_command_request(%{
          instance_id: "my-instance-id",
          module: Module6,
          name: :my_command_putting_and_deleting_subscriptions,
          params: %{},
          target: "my_target_1"
        })
      end)

      assert SubscriptionRegistry.bindings_of("my-instance-id") == %{
               {:room_a, "my_target_1"} => nil
             }
    end

    test "writes no tombstone for a drop refused because the tab's page moved on" do
      :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity("my-instance-id", self(), @hologram_session_id, nil)

      SubscriptionRegistry.replace_bindings("my-instance-id", [{:room_a, "my_target_1"}], nil)

      mark_replaced_at("my-instance-id", System.system_time(:millisecond) + 60_000)

      capture_log(fn ->
        execute_command_request(%{
          instance_id: "my-instance-id",
          module: Module6,
          name: :my_command_deleting_subscription,
          params: %{},
          target: "my_target_1"
        })
      end)

      tombstone_key = {{:instance, "my-instance-id"}, :room_a, "my_target_1"}

      assert :ets.lookup(Tombstone.ets_table_name(), tombstone_key) == []
    end

    test "still answers a command refused because the tab's page moved on with receipts for its adds and its drops" do
      :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity("my-instance-id", self(), @hologram_session_id, nil)

      SubscriptionRegistry.replace_bindings("my-instance-id", [{:room_a, "my_target_1"}], nil)

      mark_replaced_at("my-instance-id", System.system_time(:millisecond) + 60_000)

      {conn, _log} =
        with_log(fn ->
          execute_command_request(%{
            instance_id: "my-instance-id",
            module: Module6,
            name: :my_command_putting_and_deleting_subscriptions,
            params: %{},
            target: "my_target_1"
          })
        end)

      %{
        "subReceiptAdds" => sub_receipt_adds,
        "subReceiptDrops" => sub_receipt_drops
      } =
        Jason.decode!(conn.resp_body)

      assert [
               4,
               %{"t" => "l", "d" => [%{"t" => "t", "d" => ["aroom_b", "smy_target_1", _token]}]}
             ] =
               sub_receipt_adds

      assert sub_receipt_drops == serialized_term([{:room_a, "my_target_1"}])
    end

    test "keeps the self echo for a drop refused because the tab's page moved on" do
      :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity("my-instance-id", self(), @hologram_session_id, nil)

      SubscriptionRegistry.replace_bindings("my-instance-id", [{:room_a, "my_target_1"}], nil)

      mark_replaced_at("my-instance-id", System.system_time(:millisecond) + 60_000)

      {conn, _log} =
        with_log(fn ->
          execute_command_request(%{
            instance_id: "my-instance-id",
            module: Module6,
            name: :my_command_deleting_subscription_and_broadcasting,
            params: %{},
            sub_receipts: [Receipt.issue(:room_a, "my_target_1", "my-instance-id", nil)],
            target: "my_target_1"
          })
        end)

      %{"selfEchoChannels" => self_echo_channels, "selfEchoes" => self_echoes} =
        Jason.decode!(conn.resp_body)

      assert self_echo_channels == serialized_term([:room_a])

      assert self_echoes ==
               serialized_term([
                 %Component.Action{name: :test_action, params: %{}, target: "my_target_1"}
               ])
    end

    test "marks the drops refused when the tab's page moved on" do
      :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity("my-instance-id", self(), @hologram_session_id, nil)

      SubscriptionRegistry.replace_bindings("my-instance-id", [{:room_a, "my_target_1"}], nil)

      mark_replaced_at("my-instance-id", System.system_time(:millisecond) + 60_000)

      {conn, _log} =
        with_log(fn ->
          execute_command_request(%{
            instance_id: "my-instance-id",
            module: Module6,
            name: :my_command_deleting_subscription,
            params: %{},
            sub_receipts: [Receipt.issue(:room_a, "my_target_1", "my-instance-id", nil)],
            target: "my_target_1"
          })
        end)

      assert %{
               "subReceiptDrops" => sub_receipt_drops,
               "subReceiptDropsRefused" => true
             } = Jason.decode!(conn.resp_body)

      assert sub_receipt_drops == serialized_term([{:room_a, "my_target_1"}])
    end

    test "marks the drops applied when the registry applies them" do
      :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity("my-instance-id", self(), @hologram_session_id, nil)

      SubscriptionRegistry.apply_deltas("my-instance-id", [{:room_a, "my_target_1"}], [], nil)

      conn =
        execute_command_request(%{
          instance_id: "my-instance-id",
          module: Module6,
          name: :my_command_deleting_subscription,
          params: %{},
          target: "my_target_1"
        })

      assert %{"subReceiptDropsRefused" => false} = Jason.decode!(conn.resp_body)
    end

    test "keeps the self echo for an add refused because the tab's page moved on" do
      :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity("my-instance-id", self(), @hologram_session_id, nil)

      SubscriptionRegistry.replace_bindings("my-instance-id", [], nil)

      mark_replaced_at("my-instance-id", System.system_time(:millisecond) + 60_000)

      {conn, _log} =
        with_log(fn ->
          execute_command_request(%{
            instance_id: "my-instance-id",
            module: Module6,
            name: :my_command_putting_subscription_and_broadcasting,
            params: %{},
            target: "my_target_1"
          })
        end)

      %{"selfEchoChannels" => self_echo_channels, "selfEchoes" => self_echoes} =
        Jason.decode!(conn.resp_body)

      assert self_echo_channels == serialized_term([:room_a])

      assert self_echoes ==
               serialized_term([
                 %Component.Action{name: :test_action, params: %{}, target: "my_target_1"}
               ])
    end

    # The page holds an anonymous receipt for the key, which a receipt signed for the current user
    # would replace.
    test "embeds no receipt entry for an add the page already held when the tab's page moved on" do
      :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity("my-instance-id", self(), @hologram_session_id, nil)

      SubscriptionRegistry.replace_bindings("my-instance-id", [], nil)

      mark_replaced_at("my-instance-id", System.system_time(:millisecond) + 60_000)

      {conn, _log} =
        with_log(fn ->
          execute_command_request(%{
            instance_id: "my-instance-id",
            module: Module6,
            name: :my_command_putting_subscription,
            params: %{},
            sub_receipts: [Receipt.issue(:room_a, "my_target_1", "my-instance-id", nil)],
            target: "my_target_1"
          })
        end)

      %{"subReceiptAdds" => sub_receipt_adds} = Jason.decode!(conn.resp_body)

      assert sub_receipt_adds == serialized_term([])
    end

    test "applies a command's subscription changes when the tab's page moved on before the command started" do
      :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity("my-instance-id", self(), @hologram_session_id, nil)

      SubscriptionRegistry.replace_bindings("my-instance-id", [{:room_a, "my_target_1"}], nil)

      mark_replaced_at("my-instance-id", System.system_time(:millisecond) - 60_000)

      execute_command_request(%{
        instance_id: "my-instance-id",
        module: Module6,
        name: :my_command_putting_and_deleting_subscriptions,
        params: %{},
        target: "my_target_1"
      })

      assert SubscriptionRegistry.bindings_of("my-instance-id") == %{
               {:room_b, "my_target_1"} => nil
             }
    end

    test "updates Plug.Conn fields related to HTTP response and halts the pipeline when CSRF token validation succeeds" do
      payload = %{
        module: Module6,
        name: :my_command_a,
        params: %{},
        target: "my_target_1"
      }

      conn = execute_command_request(payload)

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 200
    end

    # TODO: uncomment when standalone Hologram is supported
    # test "initializes Hologram session" do
    #   payload = %{
    #     module: Module6,
    #     name: :my_command_a,
    #     params: %{},
    #     target: "my_target_1"
    #   }

    #   parsed_json =
    #     payload
    #     |> serialize_payload()
    #     |> Jason.decode!()

    #   conn =
    #     :post
    #     |> conn_with_parsed_json("/hologram/command", parsed_json)
    #     |> handle_command_request()

    #   assert Map.has_key?(conn.resp_cookies, "hologram_session")
    # end

    test "command with next action nil" do
      conn = execute_successful_command_request()
      response = Jason.decode!(conn.resp_body)

      assert response["action"] == serialized_term(nil)
    end

    test "command with next action target not specified" do
      payload = %{
        module: Module6,
        name: :my_command_b,
        params: %{a: 1, b: 2},
        target: "my_target_1"
      }

      conn = execute_command_request(payload)
      response = Jason.decode!(conn.resp_body)

      assert response["action"] ==
               serialized_term(%Component.Action{
                 name: :my_action_b,
                 params: %{c: 3},
                 target: "my_target_1"
               })
    end

    test "command with next action target specified" do
      payload = %{
        module: Module6,
        name: :my_command_c,
        params: %{a: 1, b: 2},
        target: "my_target_1"
      }

      conn = execute_command_request(payload)
      response = Jason.decode!(conn.resp_body)

      assert response["action"] ==
               serialized_term(%Component.Action{
                 name: :my_action_c,
                 params: %{c: 3},
                 target: "my_target_2"
               })
    end

    test "command with a next action the format cannot carry" do
      payload = %{
        module: Module8,
        name: :my_command_8,
        params: %{},
        target: "my_target_1"
      }

      conn = execute_command_request(payload)
      response = Jason.decode!(conn.resp_body)

      assert response["status"] == 0
      assert response["action"] == "term contains a function that is not a named function capture"
    end

    test "command handler can read from session" do
      payload = %{
        module: Module6,
        name: :my_command_accessing_session,
        params: %{},
        target: "my_target_1"
      }

      parsed_json =
        payload
        |> serialize_payload()
        |> Jason.decode!()

      conn =
        :post
        |> conn_with_parsed_json("/hologram/command", parsed_json, %{
          "my_session_key" => :action_from_session,
          @csrf_token_session_key => @unmasked_csrf_token
        })
        |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
        |> handle_command_request()

      response = Jason.decode!(conn.resp_body)

      assert response["action"] ==
               serialized_term(%Component.Action{
                 name: :action_from_session,
                 params: %{},
                 target: "my_target_1"
               })
    end

    test "command handler can read from cookies" do
      payload = %{
        module: Module6,
        name: :my_command_accessing_cookie,
        params: %{},
        target: "my_target_1"
      }

      parsed_json =
        payload
        |> serialize_payload()
        |> Jason.decode!()

      encoded_cookie_value = Cookie.encode(:action_from_cookie)

      conn =
        :post
        |> conn_with_parsed_json("/hologram/command", parsed_json)
        |> Map.put(:req_headers, [
          {"cookie", "my_cookie_name=#{encoded_cookie_value}"},
          {"x-csrf-token", @masked_csrf_token}
        ])
        |> handle_command_request()

      response = Jason.decode!(conn.resp_body)

      assert response["action"] ==
               serialized_term(%Component.Action{
                 name: :action_from_cookie,
                 params: %{},
                 target: "my_target_1"
               })
    end

    test "leaves out a cookie holding a compressed term" do
      parsed_json =
        %{
          module: Module6,
          name: :my_command_without_session,
          params: %{},
          target: "my_target_1"
        }
        |> serialize_payload()
        |> Jason.decode!()

      {conn, log} =
        with_log(fn ->
          :post
          |> conn_with_parsed_json("/hologram/command", parsed_json)
          |> Map.put(:req_headers, [
            {"cookie", "my_cookie_name=#{compressed_cookie_value()}"},
            {"x-csrf-token", @masked_csrf_token}
          ])
          |> handle_command_request()
        end)

      assert conn.status == 200
      assert log =~ ~s(cookie "my_cookie_name" was left out)
    end

    test "command handler can write to session" do
      payload = %{
        module: Module6,
        name: :my_command_with_session,
        params: %{},
        target: "my_target_1"
      }

      conn = execute_command_request(payload)

      assert Map.has_key?(conn.private.plug_session, "my_session_key")
    end

    test "command handler can write cookies" do
      payload = %{
        module: Module6,
        name: :my_command_with_cookies,
        params: %{},
        target: "my_target_1"
      }

      conn = execute_command_request(payload)

      assert Map.has_key?(conn.resp_cookies, "my_cookie_name")
    end

    test "sends the response headers the command set" do
      conn =
        execute_command_request(%{
          module: Module6,
          name: :my_command_with_response_header,
          params: %{},
          target: "my_target_1"
        })

      assert Plug.Conn.get_resp_header(conn, "x-my-header") == ["my_value"]
    end

    test "sends the response headers a non-terminal middleware set" do
      conn =
        execute_command_request(%{
          module: Module36,
          name: :my_command,
          params: %{},
          target: "my_target_1"
        })

      assert Plug.Conn.get_resp_header(conn, "x-my-header") == ["my_value"]
    end

    test "sends the response headers a terminating middleware set" do
      conn =
        execute_command_request(%{
          module: Module41,
          name: :my_command,
          params: %{},
          target: "my_target_1"
        })

      assert conn.status == 403
      assert Plug.Conn.get_resp_header(conn, "x-my-header") == ["my_value"]
    end

    test "sends a content type a terminating middleware set" do
      conn =
        execute_command_request(%{
          module: Module43,
          name: :my_command,
          params: %{},
          target: "my_target_1"
        })

      assert conn.status == 403
      assert conn.resp_body == "denied"
      assert Plug.Conn.get_resp_header(conn, "content-type") == ["text/plain"]
    end

    test "sends a content security policy a terminating middleware set" do
      conn =
        execute_command_request(%{
          module: Module48,
          name: :my_command,
          params: %{},
          target: "my_target_1"
        })

      assert conn.status == 403
      assert Plug.Conn.get_resp_header(conn, "content-security-policy") == ["default-src 'none'"]
    end

    test "describes the page that middleware redirected the command to in an ordinary reply" do
      stub_page_module_resolver([Module1])

      conn = execute_ended_command_request(:redirect_to_page)

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 200
      assert Plug.Conn.get_resp_header(conn, "location") == []

      assert Jason.decode!(conn.resp_body) == %{
               "action" => serialized_term(nil),
               "chunks" => [],
               "redirect" => %{
                 "pageModule" => serialized_term(Module1),
                 "pageParams" => serialized_term(%{aaa: 111, bbb: 222}),
                 "to" => "/hologram-test-fixtures-runtime-controller-module1/111/ccc/222",
                 "type" => "redirect"
               },
               "selfEchoChannels" => serialized_term([]),
               "selfEchoes" => serialized_term([]),
               "status" => 1,
               "subReceiptAdds" => serialized_term([]),
               "subReceiptDrops" => serialized_term([]),
               "subReceiptDropsRefused" => false
             }
    end

    test "resolves the relative target of a command's redirect against the root" do
      stub_page_module_resolver([Module4])

      conn = execute_ended_command_request(:redirect_to_relative_path)

      assert %{"pageModule" => page_module, "to" => to} =
               Jason.decode!(conn.resp_body)["redirect"]

      assert page_module == serialized_term(Module4)
      assert to == Module4.__route__()
    end

    test "names no page for a command's redirect to a path no page owns" do
      stub_page_module_resolver([Module4])

      conn = execute_ended_command_request(:redirect_to_unowned_path)

      assert conn.status == 200

      assert Jason.decode!(conn.resp_body)["redirect"] == %{
               "to" => "/no-such-page",
               "type" => "redirect"
             }
    end

    test "names no page for a command's redirect to another site, whose path a page here owns" do
      stub_page_module_resolver([Module4])

      conn = execute_ended_command_request(:redirect_to_other_site)

      assert conn.status == 200

      assert Jason.decode!(conn.resp_body)["redirect"] == %{
               "to" => "https://example.com" <> Module4.__route__(),
               "type" => "redirect"
             }
    end

    test "sends a command's redirect with the status 200 whatever redirect status middleware set" do
      conn = execute_ended_command_request(:redirect_with_status)

      assert conn.status == 200
      assert Jason.decode!(conn.resp_body)["redirect"]["to"] == Module4.__route__()
    end

    test "keeps what middleware set along with a command's redirect, except the headers of its body" do
      conn = execute_ended_command_request(:redirect_with_decorations)

      assert Plug.Conn.get_resp_header(conn, "x-my-header") == ["my_value"]
      assert Map.has_key?(conn.resp_cookies, "my_cookie_name")
      assert Plug.Conn.get_session(conn, "my_session_key") == 456

      assert Plug.Conn.get_resp_header(conn, "content-encoding") == []

      assert Plug.Conn.get_resp_header(conn, "content-type") == [
               "application/json; charset=utf-8"
             ]
    end

    test "answers a command that middleware ended with a 204 with an ordinary reply" do
      conn = execute_ended_command_request(:no_content)

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 200

      assert Jason.decode!(conn.resp_body) == %{
               "action" => serialized_term(nil),
               "chunks" => [],
               "selfEchoChannels" => serialized_term([]),
               "selfEchoes" => serialized_term([]),
               "status" => 1,
               "subReceiptAdds" => serialized_term([]),
               "subReceiptDrops" => serialized_term([]),
               "subReceiptDropsRefused" => false
             }
    end

    test "answers a command that middleware ended with a 200 and a body with an ordinary reply" do
      conn = execute_ended_command_request(:ok_with_body)

      assert conn.status == 200

      assert Plug.Conn.get_resp_header(conn, "content-type") == [
               "application/json; charset=utf-8"
             ]

      response = Jason.decode!(conn.resp_body)

      assert response["action"] == serialized_term(nil)
      refute Map.has_key?(response, "redirect")
    end

    test "sends a 3xx with no location that middleware ended the command with as it stands" do
      conn = execute_ended_command_request(:not_modified)

      assert conn.halted == true
      assert conn.status == 304
      assert conn.resp_body == ""
    end

    test "sends an error status and the body that middleware ended the command with as they stand" do
      conn = execute_ended_command_request(:forbidden_with_body)

      assert conn.halted == true
      assert conn.status == 403
      assert conn.resp_body == "answered by middleware"
      assert Plug.Conn.get_resp_header(conn, "content-type") == ["text/plain"]
      assert Plug.Conn.get_resp_header(conn, "hologram-command-reply") == []
    end

    test "applies the subscription changes of middleware that redirects the command" do
      conn =
        execute_ended_command_request_changing_subscriptions(:redirect_with_subscription_changes)

      assert conn.status == 200
      assert Plug.Conn.get_resp_header(conn, "hologram-command-reply") == []
      assert Jason.decode!(conn.resp_body)["redirect"]["to"] == Module4.__route__()

      assert_subscription_changes_applied(conn)
    end

    test "applies the subscription changes of middleware that ends the command with a 204" do
      conn =
        execute_ended_command_request_changing_subscriptions(
          :no_content_with_subscription_changes
        )

      assert conn.status == 200
      assert Plug.Conn.get_resp_header(conn, "hologram-command-reply") == []

      assert_subscription_changes_applied(conn)
    end

    test "applies the subscription changes of middleware that ends the command with an error status" do
      conn =
        execute_ended_command_request_changing_subscriptions(:forbidden_with_subscription_changes)

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 403
      assert Plug.Conn.get_resp_header(conn, "hologram-command-reply") == ["true"]
      assert Plug.Conn.get_resp_header(conn, "x-my-header") == ["my_value"]

      assert Plug.Conn.get_resp_header(conn, "content-type") == [
               "application/json; charset=utf-8"
             ]

      assert_subscription_changes_applied(conn)
    end

    test "applies the subscription changes of middleware that ends the command with a 3xx and no location" do
      conn =
        execute_ended_command_request_changing_subscriptions(:moved_with_subscription_changes)

      assert conn.status == 301
      assert Plug.Conn.get_resp_header(conn, "hologram-command-reply") == ["true"]

      response = Jason.decode!(conn.resp_body)
      refute Map.has_key?(response, "redirect")

      assert_subscription_changes_applied(conn)
    end

    test "drops the subscription changes of middleware that ends the command with a 304" do
      conn =
        execute_ended_command_request_changing_subscriptions(
          :not_modified_with_subscription_changes
        )

      assert conn.status == 304
      assert conn.resp_body == ""
      assert Plug.Conn.get_resp_header(conn, "hologram-command-reply") == []

      assert SubscriptionRegistry.bindings_of("my-instance-id") == %{
               {:room_a, "my_target_1"} => nil
             }
    end

    test "changes no subscription when the target of a command's redirect can't be resolved" do
      stub_page_module_resolver([Module1])

      assert_raise Hologram.ParamError, fn ->
        execute_ended_command_request_changing_subscriptions(:redirect_with_uncastable_param)
      end

      assert SubscriptionRegistry.bindings_of("my-instance-id") == %{
               {:room_a, "my_target_1"} => nil
             }
    end

    test "command handler works correctly when no session changes are made" do
      payload = %{
        module: Module6,
        name: :my_command_without_session,
        params: %{},
        target: "my_target_1"
      }

      conn = execute_command_request(payload)
      response = Jason.decode!(conn.resp_body)

      assert %{"status" => 1} = response

      # Only framework-managed entries should be in the session
      # (no app-level session entries since the command made no changes).
      assert conn.private.plug_session
             |> Map.keys()
             |> Enum.sort() == Enum.sort([@csrf_token_session_key, "hologram_session_id"])
    end

    test "command handler works correctly when no cookie changes are made" do
      payload = %{
        module: Module6,
        name: :my_command_without_cookies,
        params: %{},
        target: "my_target_1"
      }

      parsed_json =
        payload
        |> serialize_payload()
        |> Jason.decode!()

      conn =
        :post
        |> conn_with_parsed_json("/hologram/command", parsed_json)
        |> Map.put(:req_headers, [
          {"cookie", "my_cookie=cookie_value"},
          {"x-csrf-token", @masked_csrf_token}
        ])
        |> handle_command_request()

      response = Jason.decode!(conn.resp_body)

      assert %{"status" => 1} = response

      # TODO: uncomment when standalone Hologram is supported
      # Only the session cookie should be set, no additional cookies from the command
      cookie_keys = Map.keys(conn.resp_cookies)

      assert Enum.empty?(cookie_keys)
      # assert length(cookie_keys) == 1
      # assert "hologram_session" in cookie_keys
    end

    test "fires broadcasts queued during command after successful return" do
      instance_id = subscribe_to_identity_channel(:instance)

      payload = %{
        instance_id: instance_id,
        module: Module6,
        name: :my_command_queueing_broadcast,
        params: %{},
        target: "my_target_1"
      }

      execute_command_request(payload)

      assert_receive {:broadcast_action, _channel, :my_broadcast_action, %{text: "hi"},
                      [{:broadcast, _id}, {:instance, ^instance_id}]}
    end

    test "does not fire broadcasts when command raises" do
      instance_id = subscribe_to_identity_channel(:instance)

      payload = %{
        instance_id: instance_id,
        module: Module6,
        name: :my_command_queueing_broadcast_then_raising,
        params: %{},
        target: "my_target_1"
      }

      parsed_json =
        payload
        |> serialize_payload()
        |> Jason.decode!()

      conn =
        :post
        |> conn_with_parsed_json("/hologram/command", parsed_json)
        |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)

      assert_raise RuntimeError, "boom", fn ->
        handle_command_request(conn)
      end

      refute_receive {:broadcast_action, _channel, _action_name, _params, _excluded_identities}
    end

    test "fires broadcasts queued by middleware that ends the request" do
      instance_id = subscribe_to_identity_channel(:instance)

      conn =
        execute_command_request(%{
          instance_id: instance_id,
          module: Module61,
          name: :my_command,
          params: %{},
          target: "my_target_1"
        })

      assert conn.status == 403

      assert_receive {:broadcast_action, {:instance, ^instance_id}, :my_broadcast_action,
                      %{text: "hi"}, [{:broadcast, _id}]}
    end

    test "fires broadcasts queued by middleware that redirects the command, with no self-echoes" do
      instance_id = subscribe_to_identity_channel(:instance)

      # The tab holds the broadcast's channel, so an ordinary command would echo it.
      receipt = Receipt.issue({:instance, instance_id}, "my_target_1", instance_id, nil)

      conn = execute_ended_command_request(:redirect_with_broadcast, instance_id, [receipt])

      assert Jason.decode!(conn.resp_body)["selfEchoes"] == serialized_term([])

      assert_receive {:broadcast_action, {:instance, ^instance_id}, :my_broadcast_action,
                      %{text: "hi"}, [{:broadcast, _id}]}
    end

    test "fires a broadcast on a channel subscribed by the middleware that redirects the command, with no self-echoes" do
      conn = execute_ended_command_request_broadcasting(:redirect_with_subscription_and_broadcast)

      response = Jason.decode!(conn.resp_body)

      assert response["selfEchoChannels"] == serialized_term([])
      assert response["selfEchoes"] == serialized_term([])

      assert_receive {:broadcast_action, :room_b, :my_broadcast_action, %{text: "hi"},
                      [{:broadcast, _id}]}
    end

    test "echoes a broadcast of middleware that ends the command with a 204, and skips the sender" do
      conn =
        execute_ended_command_request_broadcasting(:no_content_with_subscription_and_broadcast)

      assert conn.status == 200
      assert_broadcast_echoed(conn)
    end

    test "echoes a broadcast of middleware that ends the command with an error status, and skips the sender" do
      conn =
        execute_ended_command_request_broadcasting(:forbidden_with_subscription_and_broadcast)

      assert conn.status == 403
      assert Plug.Conn.get_resp_header(conn, "hologram-command-reply") == ["true"]
      assert_broadcast_echoed(conn)
    end

    test "publishes nothing when the target of a command's redirect can't be resolved" do
      stub_page_module_resolver([Module1])

      instance_id = subscribe_to_identity_channel(:instance)

      session_topic = Realtime.session_announce_topic(@hologram_session_id)
      Phoenix.PubSub.subscribe(Hologram.PubSub, session_topic)

      assert_raise Hologram.ParamError, fn ->
        execute_ended_command_request(:redirect_with_uncastable_param, instance_id)
      end

      refute_receive {:broadcast_action, _channel, _action_name, _params, _excluded_identities}
      refute_received {:identity_changed, _session_id, _user_id, _identity_tag}
    end

    test "publishes nothing when the target of a command's redirect isn't valid UTF-8" do
      instance_id = subscribe_to_identity_channel(:instance)

      session_topic = Realtime.session_announce_topic(@hologram_session_id)
      Phoenix.PubSub.subscribe(Hologram.PubSub, session_topic)

      assert_raise Jason.EncodeError, fn ->
        execute_ended_command_request(:redirect_to_invalid_text, instance_id)
      end

      refute_receive {:broadcast_action, _channel, _action_name, _params, _excluded_identities}
      refute_received {:identity_changed, _session_id, _user_id, _identity_tag}
    end

    test "names the chunks the struct types in the next action need" do
      payload = %{
        module: Module6,
        name: :my_command_with_action_holding_struct,
        params: %{},
        target: "my_target_1"
      }

      conn = execute_command_request(payload)

      assert Jason.decode!(conn.resp_body)["chunks"] == [
               "BBBBBBBB",
               "CCCCCCCC"
             ]
    end

    test "names the chunks the struct types in the self-echoes need" do
      # The command subscribes, so the instance has a connection to apply the subscription to.
      :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity("my-instance-id", self(), @hologram_session_id, nil)

      payload = %{
        instance_id: "my-instance-id",
        module: Module6,
        name: :my_command_self_echo_holding_struct,
        params: %{},
        target: "my_target_1"
      }

      conn = execute_command_request(payload)

      assert Jason.decode!(conn.resp_body)["chunks"] == [
               "AAAAAAAA",
               "CCCCCCCC"
             ]
    end

    test "sets the selfEchoes field to the serialized actions when any self-echoes were queued" do
      payload = %{
        module: Module6,
        name: :my_command_self_echo_put_broadcast_subscribed,
        params: %{},
        target: "my_target_1"
      }

      conn = execute_command_request(payload)

      %{"selfEchoes" => self_echoes} = Jason.decode!(conn.resp_body)

      assert self_echoes ==
               serialized_term([
                 %Component.Action{
                   name: :test_action,
                   params: %{text: "hi"},
                   target: "my_target_1"
                 }
               ])
    end

    test "sets the selfEchoChannels field to the self-echoes' channels, aligned by index" do
      # Two broadcasts on two channels, each subscribed under the target cid.
      payload = %{
        instance_id: "my-instance-id",
        module: Module6,
        name: :my_command_self_echo_two_channels,
        params: %{},
        sub_receipts: [
          Receipt.issue(:room_a, "my_target_1", "my-instance-id", nil),
          Receipt.issue(:room_b, "my_target_1", "my-instance-id", nil)
        ],
        target: "my_target_1"
      }

      conn = execute_command_request(payload)

      %{"selfEchoChannels" => self_echo_channels, "selfEchoes" => self_echoes} =
        Jason.decode!(conn.resp_body)

      assert self_echo_channels == serialized_term([:room_b, :room_a])

      assert self_echoes ==
               serialized_term([
                 %Component.Action{name: :second, params: %{}, target: "my_target_1"},
                 %Component.Action{name: :first, params: %{}, target: "my_target_1"}
               ])
    end

    test "sets the selfEchoes field to an empty list when no self-echoes were queued" do
      payload = %{
        module: Module6,
        name: :my_command_self_echo_put_broadcast_unsubscribed,
        params: %{},
        target: "my_target_1"
      }

      conn = execute_command_request(payload)

      %{"selfEchoes" => self_echoes} = Jason.decode!(conn.resp_body)

      assert self_echoes == serialized_term([])
    end

    test "self-echoes reach every cid on the originating instance subscribed to the channel, not just the target" do
      # Again with no registry entry - the instance-wide echo set is derived from the
      # receipts the tab presented.
      payload = %{
        instance_id: "my-instance-id",
        module: Module6,
        name: :my_command_self_echo_broadcast_only,
        params: %{},
        sub_receipts: [
          Receipt.issue(:room_a, "my_target_1", "my-instance-id", nil),
          Receipt.issue(:room_a, "sibling", "my-instance-id", nil)
        ],
        target: "my_target_1"
      }

      conn = execute_command_request(payload)
      %{"selfEchoes" => self_echoes} = Jason.decode!(conn.resp_body)

      # The broadcast self-echoes to the target cid and the sibling cid on the
      # same instance (order is not guaranteed).
      assert [4, %{"t" => "l", "d" => echoed_actions}] = self_echoes

      targets =
        Enum.map(echoed_actions, fn %{"t" => "m", "d" => entries} ->
          Enum.find_value(entries, fn [key, value] -> key == "atarget" && value end)
        end)

      assert Enum.sort(targets) == ["smy_target_1", "ssibling"]
    end

    test "broadcasts {:identity_changed, ...} on the pre session's announce topic when the handler changes identity" do
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      topic = Realtime.session_announce_topic(session_id)
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      session = Map.put(@session, :hologram_session_id, session_id)

      parsed_json =
        %{
          instance_id: "my-instance-id",
          module: Module6,
          name: :my_command_changing_user_id,
          params: %{},
          target: "my_target_1"
        }
        |> serialize_payload()
        |> Jason.decode!()

      :post
      |> conn_with_parsed_json("/hologram/command", parsed_json, session)
      |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
      |> handle_command_request()

      assert_receive {:identity_changed, ^session_id, 7, _identity_tag}
    end

    # A client hearing the announcement and the response both, in either order, follows one change.
    test "announces the tag the response names" do
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      topic = Realtime.session_announce_topic(session_id)
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      session = Map.put(@session, :hologram_session_id, session_id)

      parsed_json =
        %{
          instance_id: "my-instance-id",
          module: Module6,
          name: :my_command_changing_user_id,
          params: %{},
          target: "my_target_1"
        }
        |> serialize_payload()
        |> Jason.decode!()

      conn =
        :post
        |> conn_with_parsed_json("/hologram/command", parsed_json, session)
        |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
        |> handle_command_request()

      assert_receive {:identity_changed, ^session_id, 7, identity_tag}
      assert Plug.Conn.get_resp_header(conn, "hologram-identity-tag") == [identity_tag]
    end

    test "does not broadcast {:identity_changed, ...} when the handler leaves identity unchanged" do
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      topic = Realtime.session_announce_topic(session_id)
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      session = Map.put(@session, :hologram_session_id, session_id)

      parsed_json =
        %{
          instance_id: "my-instance-id",
          module: Module6,
          name: :my_command_a,
          params: %{},
          target: "my_target_1"
        }
        |> serialize_payload()
        |> Jason.decode!()

      :post
      |> conn_with_parsed_json("/hologram/command", parsed_json, session)
      |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
      |> handle_command_request()

      refute_receive {:identity_changed, _session_id, _user_id, _identity_tag}
    end

    test "does not broadcast {:identity_changed, ...} when the handler changes identity but raises" do
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      topic = Realtime.session_announce_topic(session_id)
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      session = Map.put(@session, :hologram_session_id, session_id)

      parsed_json =
        %{
          instance_id: "my-instance-id",
          module: Module6,
          name: :my_command_changing_user_id_then_raising,
          params: %{},
          target: "my_target_1"
        }
        |> serialize_payload()
        |> Jason.decode!()

      assert_raise RuntimeError, "boom", fn ->
        :post
        |> conn_with_parsed_json("/hologram/command", parsed_json, session)
        |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
        |> handle_command_request()
      end

      refute_receive {:identity_changed, _session_id, _user_id, _identity_tag}
    end

    test "raises Hologram.MisuseError without broadcasting {:identity_changed, ...} when the handler sets the user id to false directly" do
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      topic = Realtime.session_announce_topic(session_id)
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      session = Map.put(@session, :hologram_session_id, session_id)

      parsed_json =
        %{
          instance_id: "my-instance-id",
          module: Module6,
          name: :my_command_setting_false_user_id,
          params: %{},
          target: "my_target_1"
        }
        |> serialize_payload()
        |> Jason.decode!()

      assert_error Hologram.MisuseError,
                   "User ID must be a UTF-8 string or an integer, but received false",
                   fn ->
                     :post
                     |> conn_with_parsed_json("/hologram/command", parsed_json, session)
                     |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
                     |> handle_command_request()
                   end

      refute_receive {:identity_changed, _session_id, _user_id, _identity_tag}
    end

    test "broadcasts {:identity_changed, ...} on the pre session's announce topic when middleware changes identity and terminates" do
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      topic = Realtime.session_announce_topic(session_id)
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      session = Map.put(@session, :hologram_session_id, session_id)

      parsed_json =
        %{
          instance_id: "my-instance-id",
          module: Module27,
          name: :my_command,
          params: %{},
          target: "my_target_1"
        }
        |> serialize_payload()
        |> Jason.decode!()

      :post
      |> conn_with_parsed_json("/hologram/command", parsed_json, session)
      |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
      |> handle_command_request()

      assert_receive {:identity_changed, ^session_id, 7, _identity_tag}
    end

    test "raises Hologram.MisuseError without broadcasting {:identity_changed, ...} when middleware sets the user id to false directly and terminates" do
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      topic = Realtime.session_announce_topic(session_id)
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      session = Map.put(@session, :hologram_session_id, session_id)

      parsed_json =
        %{
          instance_id: "my-instance-id",
          module: Module105,
          name: :my_command,
          params: %{},
          target: "my_target_1"
        }
        |> serialize_payload()
        |> Jason.decode!()

      assert_error Hologram.MisuseError,
                   "User ID must be a UTF-8 string or an integer, but received false",
                   fn ->
                     :post
                     |> conn_with_parsed_json("/hologram/command", parsed_json, session)
                     |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
                     |> handle_command_request()
                   end

      refute_receive {:identity_changed, _session_id, _user_id, _identity_tag}
    end

    test "does not broadcast {:identity_changed, ...} when middleware terminates without changing identity" do
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      topic = Realtime.session_announce_topic(session_id)
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      session = Map.put(@session, :hologram_session_id, session_id)

      parsed_json =
        %{
          instance_id: "my-instance-id",
          module: Module23,
          name: :my_command,
          params: %{},
          target: "my_target_1"
        }
        |> serialize_payload()
        |> Jason.decode!()

      :post
      |> conn_with_parsed_json("/hologram/command", parsed_json, session)
      |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
      |> handle_command_request()

      refute_receive {:identity_changed, _session_id, _user_id, _identity_tag}
    end

    test "persists the changed user_id into the session when the handler changes identity" do
      parsed_json =
        %{
          instance_id: "my-instance-id",
          module: Module6,
          name: :my_command_changing_user_id,
          params: %{},
          target: "my_target_1"
        }
        |> serialize_payload()
        |> Jason.decode!()

      conn =
        :post
        |> conn_with_parsed_json("/hologram/command", parsed_json)
        |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
        |> handle_command_request()

      assert Plug.Conn.get_session(conn, :hologram_user_id) == 7
    end

    test "leaves the session user_id untouched when the handler does not change identity" do
      session = Map.put(@session, :hologram_user_id, 7)

      parsed_json =
        %{
          instance_id: "my-instance-id",
          module: Module6,
          name: :my_command_a,
          params: %{},
          target: "my_target_1"
        }
        |> serialize_payload()
        |> Jason.decode!()

      conn =
        :post
        |> conn_with_parsed_json("/hologram/command", parsed_json, session)
        |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
        |> handle_command_request()

      assert Plug.Conn.get_session(conn, :hologram_user_id) == 7
    end

    test "tags the response with the identity the command left" do
      parsed_json =
        %{
          instance_id: "my-instance-id",
          module: Module6,
          name: :my_command_changing_user_id,
          params: %{},
          target: "my_target_1"
        }
        |> serialize_payload()
        |> Jason.decode!()

      conn =
        :post
        |> conn_with_parsed_json("/hologram/command", parsed_json)
        |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
        |> handle_command_request()

      expected_tag = identity_tag_left_by(conn, %{hologram_user_id: 7})

      assert Plug.Conn.get_resp_header(conn, "hologram-identity-tag") == [expected_tag]
    end

    test "seals the user the command left into the response" do
      parsed_json =
        %{
          instance_id: "my-instance-id",
          module: Module6,
          name: :my_command_changing_user_id,
          params: %{},
          target: "my_target_1"
        }
        |> serialize_payload()
        |> Jason.decode!()

      conn =
        :post
        |> conn_with_parsed_json("/hologram/command", parsed_json)
        |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
        |> handle_command_request()

      assert [seal] = Plug.Conn.get_resp_header(conn, "hologram-user-seal")

      assert compare_seal(seal, %{hologram_user_id: 7}) == :same_user
      assert compare_seal(seal, %{}) == :other_user
    end

    # The stream hears of the change first, so it has to be stamped by then.
    test "stamps the identity a command changed" do
      parsed_json =
        %{
          instance_id: "my-instance-id",
          module: Module6,
          name: :my_command_changing_user_id,
          params: %{},
          target: "my_target_1"
        }
        |> serialize_payload()
        |> Jason.decode!()

      conn =
        :post
        |> conn_with_parsed_json("/hologram/command", parsed_json)
        |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
        |> handle_command_request()

      assert is_integer(Plug.Conn.get_session(conn, :hologram_identity_stamp))
    end

    test "leaves the stamp alone when the command leaves the identity alone" do
      conn = execute_successful_command_request()

      assert Plug.Conn.get_session(conn, :hologram_identity_stamp) == nil
    end

    test "stamps the identity that middleware answering a command changed" do
      parsed_json =
        %{
          instance_id: "my-instance-id",
          module: Module27,
          name: :my_command,
          params: %{},
          target: "my_target_1"
        }
        |> serialize_payload()
        |> Jason.decode!()

      conn =
        :post
        |> conn_with_parsed_json("/hologram/command", parsed_json)
        |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
        |> handle_command_request()

      assert is_integer(Plug.Conn.get_session(conn, :hologram_identity_stamp))
    end

    test "tells the browser to store nothing of the response of a command that logs the user in" do
      parsed_json =
        %{
          instance_id: "my-instance-id",
          module: Module6,
          name: :my_command_changing_user_id,
          params: %{},
          target: "my_target_1"
        }
        |> serialize_payload()
        |> Jason.decode!()

      conn =
        :post
        |> conn_with_parsed_json("/hologram/command", parsed_json)
        |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
        |> handle_command_request()

      assert Plug.Conn.get_resp_header(conn, "cache-control") == ["no-store"]
    end

    test "tags the response with the identity the request came with when the command leaves it alone" do
      conn = execute_successful_command_request()

      assert Plug.Conn.get_resp_header(conn, "hologram-identity-tag") == [
               identity_tag_of(@session)
             ]
    end

    test "tags a response that middleware answered with the identity the middleware left" do
      parsed_json =
        %{
          instance_id: "my-instance-id",
          module: Module27,
          name: :my_command,
          params: %{},
          target: "my_target_1"
        }
        |> serialize_payload()
        |> Jason.decode!()

      conn =
        :post
        |> conn_with_parsed_json("/hologram/command", parsed_json)
        |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
        |> handle_command_request()

      expected_tag = identity_tag_left_by(conn, %{hologram_user_id: 7})

      assert Plug.Conn.get_resp_header(conn, "hologram-identity-tag") == [expected_tag]
    end

    test "passes through when the SubscriptionRegistry has no entry for the instance_id" do
      conn = execute_successful_command_request()

      assert conn.status == 200
    end

    test "passes through when the SubscriptionRegistry's identity matches the caller" do
      :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity("my-instance-id", self(), @hologram_session_id, nil)

      conn =
        execute_command_request(%{
          instance_id: "my-instance-id",
          module: Module6,
          name: :my_command_a,
          params: %{},
          target: "my_target_1"
        })

      assert conn.status == 200
    end

    test "returns 403 when the SubscriptionRegistry's session_id does not match the caller" do
      :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity("my-instance-id", self(), "other-session-id", nil)

      conn =
        execute_command_request(%{
          instance_id: "my-instance-id",
          module: Module6,
          name: :my_command_a,
          params: %{},
          target: "my_target_1"
        })

      assert conn.halted == true
      assert conn.status == 403
      assert conn.resp_body == "Forbidden"
    end

    test "returns 403 when the SubscriptionRegistry's user_id does not match the caller" do
      :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity(
          "my-instance-id",
          self(),
          @hologram_session_id,
          "some-user-id"
        )

      conn =
        execute_command_request(%{
          instance_id: "my-instance-id",
          module: Module6,
          name: :my_command_a,
          params: %{},
          target: "my_target_1"
        })

      assert conn.halted == true
      assert conn.status == 403
      assert conn.resp_body == "Forbidden"
    end

    test "raises when the command set a content security policy without a status" do
      assert_error RuntimeError,
                   "Response header content-security-policy was set to \"script-src 'self'\", but a page's policy is set under config :hologram, :content_security_policy, which Hologram sends with the page's nonce on every page a visit starts on. Set content-security-policy only on a response that middleware or a page's init/3 ends with put_status, which an error page's can't.",
                   fn ->
                     execute_command_request(%{
                       module: Module6,
                       name: :my_command_with_content_security_policy,
                       params: %{},
                       target: "my_target_1"
                     })
                   end
    end

    test "sends no content security policy with a command reply" do
      conn = execute_successful_command_request()

      assert Plug.Conn.get_resp_header(conn, "content-security-policy") == []
    end

    test "tags an instance ownership rejection with the caller's identity" do
      :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity(
          "my-instance-id",
          self(),
          @hologram_session_id,
          "some-user-id"
        )

      conn =
        execute_command_request(%{
          instance_id: "my-instance-id",
          module: Module6,
          name: :my_command_a,
          params: %{},
          target: "my_target_1"
        })

      assert Plug.Conn.get_resp_header(conn, "hologram-identity-tag") == [
               identity_tag_of(@session)
             ]
    end

    # A reset session has no CSRF token, and the request mints a new session ID before the check.
    test "tags a CSRF rejection with the identity the request leaves" do
      parsed_json =
        %{module: Module6, name: :my_command_a, params: %{}, target: "my_target_1"}
        |> serialize_payload()
        |> Jason.decode!()

      conn =
        :post
        |> conn_with_parsed_json("/hologram/command", parsed_json, %{})
        |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
        |> handle_command_request()

      expected_tag = identity_tag_left_by(conn)

      assert conn.status == 403
      assert Plug.Conn.get_resp_header(conn, "hologram-identity-tag") == [expected_tag]
    end

    test "gives a CSRF rejection sealed for the current user a token for the session it leaves" do
      conn = execute_refused_command_request(@session, seal_of(@session))

      assert conn.status == 403
      assert conn.resp_body == "Forbidden"

      assert [csrf_token] = Plug.Conn.get_resp_header(conn, "hologram-csrf-token")
      session_csrf_token = Plug.Conn.get_session(conn, @csrf_token_session_key)

      assert CSRFProtection.validate_token(session_csrf_token, csrf_token)
      assert Plug.Conn.get_resp_header(conn, "hologram-user-changed") == []
    end

    test "gives a CSRF rejection sealed for the current user a token when its session had none" do
      session = %{hologram_session_id: @hologram_session_id, hologram_user_id: 7}

      conn = execute_refused_command_request(session, seal_of(session))

      assert [csrf_token] = Plug.Conn.get_resp_header(conn, "hologram-csrf-token")
      session_csrf_token = Plug.Conn.get_session(conn, @csrf_token_session_key)

      assert is_binary(session_csrf_token)
      assert CSRFProtection.validate_token(session_csrf_token, csrf_token)
    end

    test "keeps the identity tag and the seal on a CSRF rejection that recovers" do
      conn = execute_refused_command_request(@session, seal_of(@session))

      assert Plug.Conn.get_resp_header(conn, "hologram-identity-tag") == [
               identity_tag_of(@session)
             ]

      assert [seal] = Plug.Conn.get_resp_header(conn, "hologram-user-seal")
      assert compare_seal(seal, @session) == :same_user
    end

    test "tells a CSRF rejection sealed for another user that the user changed" do
      seal = seal_of(Map.put(@session, :hologram_user_id, 7))

      conn = execute_refused_command_request(@session, seal)

      assert conn.status == 403
      assert Plug.Conn.get_resp_header(conn, "hologram-user-changed") == ["true"]
      assert Plug.Conn.get_resp_header(conn, "hologram-csrf-token") == []
    end

    test "gives a CSRF rejection with no seal neither a token nor a user change" do
      conn = execute_refused_command_request(@session, nil)

      assert conn.status == 403
      assert Plug.Conn.get_resp_header(conn, "hologram-csrf-token") == []
      assert Plug.Conn.get_resp_header(conn, "hologram-user-changed") == []
    end

    test "gives a CSRF rejection with an invalid seal neither a token nor a user change" do
      conn = execute_refused_command_request(@session, "my_invalid_seal")

      assert conn.status == 403
      assert Plug.Conn.get_resp_header(conn, "hologram-csrf-token") == []
      assert Plug.Conn.get_resp_header(conn, "hologram-user-changed") == []
    end

    # A browser that keeps no cookie would otherwise recover or reload on every command.
    test "gives a CSRF rejection of a request with no session neither a token nor a user change" do
      conn = execute_refused_command_request(%{}, seal_of(%{}))

      assert conn.status == 403
      assert Plug.Conn.get_resp_header(conn, "hologram-csrf-token") == []
      assert Plug.Conn.get_resp_header(conn, "hologram-user-changed") == []
    end

    test "gives an instance ownership rejection neither a token nor a user change" do
      :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity("my-instance-id", self(), "other-session-id", nil)

      parsed_json =
        %{
          instance_id: "my-instance-id",
          module: Module6,
          name: :my_command_a,
          params: %{},
          target: "my_target_1"
        }
        |> serialize_payload()
        |> Jason.decode!()

      conn =
        :post
        |> conn_with_parsed_json("/hologram/command", parsed_json)
        |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
        |> Plug.Conn.put_req_header("x-hologram-user-seal", seal_of(@session))
        |> handle_command_request()

      assert conn.status == 403
      assert Plug.Conn.get_resp_header(conn, "hologram-csrf-token") == []
      assert Plug.Conn.get_resp_header(conn, "hologram-user-changed") == []
    end

    test "doesn't run a command the CSRF check refused" do
      conn =
        execute_refused_command_request(@session, seal_of(@session), :my_command_reporting_run)

      assert conn.status == 403
      refute_received :my_command_reporting_run_ran
    end

    # #1801's recovery relies on it: a tab whose browser moved to another session of the same user
    # reattaches its stream under the session the browser holds now, then sends the refused command
    # again, which has to pass the instance check.
    test "runs a command of an instance whose stream attached again under the caller's session" do
      payload = %{
        instance_id: "my-instance-id",
        module: Module6,
        name: :my_command_reporting_run,
        params: %{},
        target: "my_target_1"
      }

      SubscriptionRegistry.attach_connection(
        "my-instance-id",
        "my-dropped-session-id",
        nil,
        self(),
        []
      )

      {refused_conn, _log} = with_log(fn -> execute_command_request(payload) end)

      assert refused_conn.status == 403
      refute_received :my_command_reporting_run_ran

      SubscriptionRegistry.attach_connection(
        "my-instance-id",
        @hologram_session_id,
        nil,
        self(),
        []
      )

      conn = execute_command_request(payload)

      assert conn.status == 200
      assert_received :my_command_reporting_run_ran
    end

    test "raises when the command set a content type without a status" do
      assert_error RuntimeError,
                   "Response header content-type was set to \"text/plain\", but Hologram writes this response's body, so it sets the content type itself. Set content-type only on a response that middleware or a page's init/3 ends with put_status, which an error page's can't.",
                   fn ->
                     execute_command_request(%{
                       module: Module6,
                       name: :my_command_with_content_type,
                       params: %{},
                       target: "my_target_1"
                     })
                   end
    end

    test "raises when the command set a status" do
      assert_error RuntimeError,
                   "Hologram.Test.Fixtures.Controller.Module58 set the response status to 403 in command/3, but a command's reply is Hologram's own. Put an action that shows the denial or navigates, or set the status in middleware for a check that covers all of the module's commands.",
                   fn ->
                     execute_command_request(%{
                       module: Module58,
                       name: :my_command_with_status,
                       params: %{},
                       target: "my_target_1"
                     })
                   end
    end

    test "raises when the command set a redirect" do
      assert_error RuntimeError,
                   "Hologram.Test.Fixtures.Controller.Module58 redirected in command/3, but a command can't redirect. To open another page, put an action that calls put_page. To open a URL, put an action that sends the browser there. For a check that covers all of the module's commands, redirect in middleware.",
                   fn ->
                     execute_command_request(%{
                       module: Module58,
                       name: :my_command_with_redirect,
                       params: %{},
                       target: "my_target_1"
                     })
                   end
    end

    test "raises about the status when the command set a content type with it" do
      assert_error RuntimeError,
                   "Hologram.Test.Fixtures.Controller.Module58 set the response status to 403 in command/3, but a command's reply is Hologram's own. Put an action that shows the denial or navigates, or set the status in middleware for a check that covers all of the module's commands.",
                   fn ->
                     execute_command_request(%{
                       module: Module58,
                       name: :my_command_with_content_type,
                       params: %{},
                       target: "my_target_1"
                     })
                   end
    end

    test "does not fire broadcasts when the command set a status" do
      instance_id = subscribe_to_identity_channel(:instance)

      assert_error RuntimeError,
                   "Hologram.Test.Fixtures.Controller.Module58 set the response status to 403 in command/3, but a command's reply is Hologram's own. Put an action that shows the denial or navigates, or set the status in middleware for a check that covers all of the module's commands.",
                   fn ->
                     execute_command_request(%{
                       instance_id: instance_id,
                       module: Module58,
                       name: :my_command_with_broadcast,
                       params: %{},
                       target: "my_target_1"
                     })
                   end

      refute_receive {:broadcast_action, _channel, _action_name, _params, _excluded_identities}
    end

    test "returns 400 when the payload is malformed" do
      "sub_receipts"
      |> malformed_payload_entries("b0#{binary_to_hex("receipt")}")
      |> Enum.each(fn entries ->
        command_entries = [
          ["amodule", "a#{Module6}"],
          ["aname", "amy_command_a"],
          ["aparams", %{"t" => "m", "d" => []}],
          ["atarget", "b0#{binary_to_hex("my_target_1")}"]
        ]

        conn =
          :post
          |> conn_with_parsed_json("/hologram/command", [
            4,
            %{"t" => "m", "d" => entries ++ command_entries}
          ])
          |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
          |> handle_command_request()

        assert conn.halted == true
        assert conn.status == 400
        assert conn.resp_body == "Bad Request"
      end)
    end

    test "returns 400 when a command field is missing or has a wrong type" do
      range = %{
        "t" => "m",
        "d" => [
          ["a__struct__", "aElixir.Range"],
          ["afirst", "i1"],
          ["alast", "i3"],
          ["astep", "i1"]
        ]
      }

      valid_fields = %{
        "amodule" => "a#{Module6}",
        "aname" => "amy_command_a",
        "aparams" => %{"t" => "m", "d" => []},
        "atarget" => "b0#{binary_to_hex("my_target_1")}"
      }

      wrong_values = [
        {"amodule", "i1"},
        {"amodule", "amy_command_a"},
        {"amodule", "aElixir.String"},
        {"aname", "i1"},
        {"aname", "b0#{binary_to_hex("my_command_a")}"},
        {"aparams", "i1"},
        {"aparams", %{"t" => "l", "d" => []}},
        {"aparams", range},
        {"atarget", "i1"},
        {"atarget", "anil"}
      ]

      missing =
        valid_fields
        |> Map.keys()
        |> Enum.map(&Map.delete(valid_fields, &1))

      wrong = Enum.map(wrong_values, fn {key, value} -> Map.put(valid_fields, key, value) end)

      common_entries = [
        ["ainstance_id", "b0#{binary_to_hex("test-instance-id")}"],
        instance_token_entry("test-instance-id"),
        ["asub_receipts", %{"t" => "l", "d" => []}]
      ]

      Enum.each(missing ++ wrong, fn fields ->
        entries = common_entries ++ Enum.map(fields, &Tuple.to_list/1)

        conn =
          :post
          |> conn_with_parsed_json("/hologram/command", [4, %{"t" => "m", "d" => entries}])
          |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
          |> handle_command_request()

        assert conn.halted == true
        assert conn.status == 400
        assert conn.resp_body == "Bad Request"
      end)
    end

    test "returns 400 and logs the reason when the body can't be decoded" do
      entries = [
        ["ainstance_id", "b0#{binary_to_hex("test-instance-id")}"],
        instance_token_entry("test-instance-id"),
        ["amodule", "a#{Module6}"],
        ["aname", "amy_command_a"],
        ["aparams", %{"t" => "m", "d" => []}],
        ["asub_receipts", %{"t" => "l", "d" => []}],
        ["atarget", "b0#{binary_to_hex("my_target_1")}"]
      ]

      assert_undecodable_body_refused(entries, fn body ->
        :post
        |> conn_with_parsed_json("/hologram/command", body)
        |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
        |> handle_command_request()
      end)
    end

    test "returns 400 to a payload that reads as a struct" do
      parsed_json =
        %{module: Module6, name: :my_command_a, params: %{}, target: "my_target_1"}
        |> serialize_payload()
        |> Jason.decode!()
        |> struct_payload()

      {conn, log} =
        with_log(fn ->
          :post
          |> conn_with_parsed_json("/hologram/command", parsed_json)
          |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
          |> handle_command_request()
        end)

      assert conn.status == 400
      assert log =~ "request payload is a struct"
    end

    test "returns 403 without the token of the instance and doesn't run the command" do
      payload = %{
        module: Module6,
        name: :my_command_reporting_run,
        params: %{},
        target: "my_target_1"
      }

      for token <- wrong_instance_tokens() do
        parsed_json =
          payload
          |> serialize_payload()
          |> Jason.decode!()
          |> replace_instance_token(token)

        {conn, _log} =
          with_log(fn ->
            :post
            |> conn_with_parsed_json("/hologram/command", parsed_json)
            |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
            |> handle_command_request()
          end)

        assert conn.status == 403
        refute_received :my_command_reporting_run_ran
      end
    end
  end

  describe "handle_command_request/1 subscriptions made before login" do
    setup do
      [key: {:room_a, "my_target_1"}]
    end

    defp attach_tab(user_id, bindings) do
      SubscriptionRegistry.attach_connection(
        "my-instance-id",
        @hologram_session_id,
        user_id,
        self(),
        bindings
      )
    end

    test "are the user's once a command makes them again, with a new receipt", %{key: key} do
      attach_tab(7, [{key, nil}])
      held_receipt = Receipt.issue(:room_a, "my_target_1", "my-instance-id", nil)

      response =
        execute_subscribing_command_request(&put_subscription(&1, :room_a), [held_receipt])

      assert [{:room_a, "my_target_1", token}] = sub_receipt_adds(response)
      assert {:ok, %Receipt{user_id: 7}} = Receipt.verify(token)
      assert SubscriptionRegistry.bindings_of("my-instance-id") == %{key => 7}
    end

    test "are the new user's when the command that makes them again changes the user", %{key: key} do
      attach_tab(7, [{key, nil}])
      held_receipt = Receipt.issue(:room_a, "my_target_1", "my-instance-id", nil)

      response =
        execute_subscribing_command_request(
          fn server ->
            server
            |> put_user_id(8)
            |> put_subscription(:room_a)
          end,
          [held_receipt]
        )

      assert [{:room_a, "my_target_1", token}] = sub_receipt_adds(response)
      assert {:ok, %Receipt{user_id: 8}} = Receipt.verify(token)
      assert SubscriptionRegistry.bindings_of("my-instance-id") == %{key => 8}
    end

    test "get no receipt from a late command of a user who logged out", %{key: key} do
      attach_tab(7, [{key, nil}])

      response =
        execute_subscribing_command_request(fn server ->
          # Lets the clock move on, so that the logout is later than the command's start.
          Process.sleep(2)

          SubscriptionRegistry.update_identity(
            "my-instance-id",
            self(),
            @hologram_session_id,
            nil
          )

          put_subscription(server, :room_a)
        end)

      assert sub_receipt_adds(response) == []
      assert SubscriptionRegistry.bindings_of("my-instance-id") == %{key => nil}
    end

    test "keep the user's receipt when nobody's command makes them again", %{key: key} do
      attach_tab(7, [{key, 7}])

      # Stands in for a command that started before the login.
      response =
        execute_subscribing_command_request(fn server ->
          server
          |> delete_user_id()
          |> put_subscription(:room_a)
        end)

      assert sub_receipt_adds(response) == []
      assert SubscriptionRegistry.bindings_of("my-instance-id") == %{key => 7}
    end
  end

  describe "handle_command_request/1 removed subscriptions" do
    setup do
      :ok = SubscriptionRegistry.register_connection("my-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity("my-instance-id", self(), @hologram_session_id, 7)

      :ok =
        Phoenix.PubSub.subscribe(
          Hologram.PubSub,
          Realtime.instance_announce_topic("my-instance-id")
        )

      identities = [instance: "my-instance-id", session: @hologram_session_id, user: 7]

      [
        removals:
          for identity <- identities,
              removal <- [
                fn -> Realtime.unsubscribe(identity, :room_a, "my_target_1") end,
                fn -> Realtime.unsubscribe_all(identity, :room_a) end
              ] do
            removal
          end
      ]
    end

    # Forgets what a removal in a loop left, the binding and the messages included.
    defp reset_removals do
      :ets.delete_all_objects(Tombstone.ets_table_name())
      SubscriptionRegistry.replace_bindings("my-instance-id", [], 7)
      flush_drops()
    end

    defp flush_drops do
      receive do
        {:drop_sub_receipts, _sub_keys} -> flush_drops()
      after
        0 -> :ok
      end
    end

    defp run_in_another_process(fun) do
      fun
      |> Task.async()
      |> Task.await()
    end

    test "lets go of a subscription another process removes after the command started", %{
      removals: removals
    } do
      for removal <- removals do
        response =
          execute_subscribing_command_request(fn server ->
            run_in_another_process(removal)
            # The removal's own drop, which the connection handles before the command ends.
            flush_drops()

            put_subscription(server, :room_a)
          end)

        assert sub_receipt_adds(response) == []
        assert_received {:drop_sub_receipts, [{:room_a, "my_target_1"}]}

        reset_removals()
      end
    end

    test "lets go of a subscription the command removes after subscribing", %{removals: removals} do
      for removal <- removals do
        response =
          execute_subscribing_command_request(fn server ->
            new_server = put_subscription(server, :room_a)
            removal.()
            flush_drops()

            new_server
          end)

        assert sub_receipt_adds(response) == []
        assert_received {:drop_sub_receipts, [{:room_a, "my_target_1"}]}

        reset_removals()
      end
    end

    test "keeps a subscription the command removes before subscribing", %{removals: removals} do
      for removal <- removals do
        response =
          execute_subscribing_command_request(fn server ->
            removal.()
            flush_drops()

            put_subscription(server, :room_a)
          end)

        assert [{:room_a, "my_target_1", token}] = sub_receipt_adds(response)

        assert {[_binding], [_receipt]} =
                 verify_and_refresh_receipts([token], "my-instance-id", @hologram_session_id, 7)

        refute_received {:drop_sub_receipts, _sub_keys}

        reset_removals()
      end
    end

    test "makes a subscription the command removed before subscribing past the removal" do
      removed_at = System.system_time(:millisecond) + 60_000

      for identity <- [instance: "my-instance-id", session: @hologram_session_id, user: 7] do
        execute_subscribing_command_request(fn server ->
          # Stands in for a removal by the command itself, in the millisecond its changes are applied in.
          Tombstone.insert({identity, :room_a, "my_target_1"}, removed_at)

          put_subscription(server, :room_a)
        end)

        assert %{{:room_a, "my_target_1"} => {7, made_at, _silent_from}} =
                 SubscriptionRegistry.timed_bindings_of("my-instance-id")

        assert made_at == removed_at + 1

        reset_removals()
      end
    end

    test "keeps a subscription removed before the command started" do
      removed_at = System.system_time(:millisecond) - 1
      Tombstone.insert({{:user, 7}, :room_a, "my_target_1"}, removed_at)

      response = execute_subscribing_command_request(&put_subscription(&1, :room_a))

      assert [{:room_a, "my_target_1", _token}] = sub_receipt_adds(response)
      refute_received {:drop_sub_receipts, _sub_keys}
    end

    # A command's delete_subscription leaves only the plain tombstone.
    test "keeps a subscription another command deleted while the command ran" do
      response =
        execute_subscribing_command_request(fn server ->
          Tombstone.insert(
            {{:instance, "my-instance-id"}, :room_a, "my_target_1"},
            System.system_time(:millisecond)
          )

          # Lets the clock move on, so that the changes are applied later than the delete.
          Process.sleep(2)

          put_subscription(server, :room_a)
        end)

      assert [{:room_a, "my_target_1", token}] = sub_receipt_adds(response)

      assert {[_binding], [_receipt]} =
               verify_and_refresh_receipts([token], "my-instance-id", @hologram_session_id, 7)

      refute_received {:drop_sub_receipts, _sub_keys}
    end

    test "signs a receipt that a delete made after the command's changes were applied refuses" do
      response =
        execute_subscribing_command_request(fn server ->
          # Stands in for a delete that lands between the changes and the check.
          Tombstone.insert(
            {{:instance, "my-instance-id"}, :room_a, "my_target_1"},
            System.system_time(:millisecond) + 60_000
          )

          put_subscription(server, :room_a)
        end)

      assert [{:room_a, "my_target_1", token}] = sub_receipt_adds(response)

      assert verify_and_refresh_receipts([token], "my-instance-id", @hologram_session_id, 7) ==
               {[], []}
    end

    test "signs the receipt as of the start of the command" do
      test_pid = self()
      time_before = System.system_time(:millisecond)

      response =
        execute_subscribing_command_request(fn server ->
          send(test_pid, {:command_run_at, System.system_time(:millisecond)})
          Process.sleep(5)

          put_subscription(server, :room_a)
        end)

      assert_received {:command_run_at, command_run_at}

      assert [{:room_a, "my_target_1", token}] = sub_receipt_adds(response)
      assert {:ok, %Receipt{created_at: created_at}} = Receipt.verify(token)
      assert created_at in time_before..command_run_at
    end

    test "keeps the other subscriptions" do
      response =
        execute_subscribing_command_request(fn server ->
          Realtime.unsubscribe({:user, 8}, :room_b, "my_target_1")

          new_server =
            server
            |> put_subscription(:room_a)
            |> put_subscription(:room_b)

          Realtime.unsubscribe({:user, 7}, :room_a, "my_target_1")

          new_server
        end)

      assert [{:room_b, "my_target_1", _token}] = sub_receipt_adds(response)
      assert_received {:drop_sub_receipts, [{:room_a, "my_target_1"}]}
    end

    test "tells the connection of the subscriptions it made, with their times and the user" do
      test_pid = self()
      time_before = System.system_time(:millisecond)

      execute_subscribing_command_request(fn server ->
        send(test_pid, {:command_run_at, System.system_time(:millisecond)})
        Process.sleep(5)

        server
        |> put_user_id(8)
        |> put_subscription(:room_a)
        |> put_subscription(:room_b)
      end)

      assert_received {:command_run_at, command_run_at}
      assert_received {:subscriptions_added, subscriptions, 8}

      assert [{{:room_a, "my_target_1"}, valid_from}, {{:room_b, "my_target_1"}, valid_from}] =
               Enum.sort(subscriptions)

      assert valid_from in time_before..command_run_at
    end

    test "tells the connection of a subscription the command removed before subscribing, as of then",
         %{removals: removals} do
      key = {:room_a, "my_target_1"}
      identities = [instance: "my-instance-id", session: @hologram_session_id, user: 7]

      for removal <- removals do
        execute_subscribing_command_request(fn server ->
          # Lets the clock move on, so that the removal is later than the command's start.
          Process.sleep(2)
          removal.()

          put_subscription(server, :room_a)
        end)

        assert_received {:subscriptions_added, [{^key, valid_from}], 7}
        assert valid_from == Tombstone.newest(key, identities) + 1

        reset_removals()
      end
    end

    test "doesn't tell the connection of a subscription removed since the command started" do
      execute_subscribing_command_request(fn server ->
        new_server =
          server
          |> put_subscription(:room_a)
          |> put_subscription(:room_b)

        Realtime.unsubscribe({:user, 7}, :room_a, "my_target_1")

        new_server
      end)

      assert_received {:subscriptions_added, [{{:room_b, "my_target_1"}, _valid_from}], 7}

      execute_subscribing_command_request(fn server ->
        new_server = put_subscription(server, :room_c)
        Realtime.unsubscribe({:user, 7}, :room_c, "my_target_1")

        new_server
      end)

      refute_received {:subscriptions_added, _subscriptions, _user_id}
    end

    test "tells the connection of a subscription made before login that it took over" do
      SubscriptionRegistry.apply_deltas("my-instance-id", [{:room_a, "my_target_1"}], [], nil)

      execute_subscribing_command_request(&put_subscription(&1, :room_a))

      assert_received {:subscriptions_added, [{{:room_a, "my_target_1"}, _valid_from}], 7}
    end

    test "tells the connection of no subscription that was bound already" do
      SubscriptionRegistry.apply_deltas("my-instance-id", [{:room_a, "my_target_1"}], [], 7)

      execute_subscribing_command_request(&put_subscription(&1, :room_a))

      refute_received {:subscriptions_added, _subscriptions, _user_id}
    end

    test "tells the connection of no subscription when the tab's page moved on" do
      mark_replaced_at("my-instance-id", System.system_time(:millisecond) + 60_000)

      {response, _log} =
        with_log(fn ->
          execute_subscribing_command_request(&put_subscription(&1, :room_a))
        end)

      assert [{:room_a, "my_target_1", _token}] = sub_receipt_adds(response)
      refute_received {:subscriptions_added, _subscriptions, _user_id}
    end

    # It may have been bound after the removal, by a command that started later.
    test "leaves a removed subscription that was bound already to the connection, and echoes to it" do
      response =
        execute_subscribing_command_request(fn server ->
          run_in_another_process(fn ->
            Realtime.unsubscribe({:user, 7}, :room_a, "my_target_1")
          end)

          SubscriptionRegistry.apply_deltas("my-instance-id", [{:room_a, "my_target_1"}], [], 7)

          server
          |> put_subscription(:room_a)
          |> put_broadcast(:room_a, :test_action)
        end)

      assert sub_receipt_adds(response) == []

      assert response["selfEchoes"] ==
               serialized_term([
                 %Component.Action{name: :test_action, params: %{}, target: "my_target_1"}
               ])

      refute_received {:drop_sub_receipts, _sub_keys}
    end

    # The tombstone alone stands in for a removal whose message the connection missed.
    test "gives a new receipt for a bound subscription whose own receipt a missed removal refuses" do
      now = System.system_time(:millisecond)

      receipts =
        for channel <- [:room_a, :room_b] do
          Receipt.issue(channel, "my_target_1", "my-instance-id", 7, now - 10)
        end

      adds = [{:room_a, "my_target_1"}, {:room_b, "my_target_1"}]
      SubscriptionRegistry.apply_deltas("my-instance-id", adds, [], 7)

      Tombstone.insert({{:user, 7}, :room_a, "my_target_1"}, now - 5)

      response =
        execute_subscribing_command_request(
          fn server ->
            server
            |> put_subscription(:room_a)
            |> put_subscription(:room_b)
          end,
          receipts
        )

      assert [{:room_a, "my_target_1", token}] = sub_receipt_adds(response)

      assert {[{{:room_a, "my_target_1"}, 7}], [_receipt]} =
               verify_and_refresh_receipts([token], "my-instance-id", @hologram_session_id, 7)

      refute_received {:drop_sub_receipts, _sub_keys}
    end

    test "gives no receipt for a bound subscription removed again while the command ran" do
      now = System.system_time(:millisecond)

      receipts =
        for channel <- [:room_a, :room_b] do
          Receipt.issue(channel, "my_target_1", "my-instance-id", 7, now - 10)
        end

      adds = [{:room_a, "my_target_1"}, {:room_b, "my_target_1"}]
      SubscriptionRegistry.apply_deltas("my-instance-id", adds, [], 7)

      Tombstone.insert({{:user, 7}, :room_a, "my_target_1"}, now - 5)
      Tombstone.insert({{:user, 7}, :room_b, "my_target_1"}, now - 5)

      response =
        execute_subscribing_command_request(
          fn server ->
            Tombstone.insert(
              {{:user, 7}, :room_a, "my_target_1"},
              System.system_time(:millisecond)
            )

            server
            |> put_subscription(:room_a)
            |> put_subscription(:room_b)
          end,
          receipts
        )

      assert [{:room_b, "my_target_1", _token}] = sub_receipt_adds(response)
      refute_received {:drop_sub_receipts, _sub_keys}
    end

    test "doesn't echo a broadcast to a removed subscription" do
      response =
        execute_subscribing_command_request(fn server ->
          new_server =
            server
            |> put_subscription(:room_a)
            |> put_broadcast(:room_a, :test_action)

          Realtime.unsubscribe({:user, 7}, :room_a, "my_target_1")

          new_server
        end)

      assert response["selfEchoes"] == serialized_term([])
    end

    test "doesn't echo a broadcast to a removed subscription the page held when it sent the command" do
      receipt = Receipt.issue(:room_a, "my_target_1", "my-instance-id", 7)

      response =
        execute_subscribing_command_request(
          fn server ->
            run_in_another_process(fn ->
              Realtime.unsubscribe({:user, 7}, :room_a, "my_target_1")
            end)

            server
            |> put_subscription(:room_a)
            |> put_broadcast(:room_a, :test_action)
          end,
          [receipt]
        )

      assert response["selfEchoes"] == serialized_term([])
    end

    test "gives no receipt for a removed subscription when the tab's page moved on" do
      mark_replaced_at("my-instance-id", System.system_time(:millisecond) + 60_000)

      {response, _log} =
        with_log(fn ->
          execute_subscribing_command_request(fn server ->
            new_server =
              server
              |> put_subscription(:room_a)
              |> put_subscription(:room_b)

            Realtime.unsubscribe({:session, @hologram_session_id}, :room_a, "my_target_1")

            new_server
          end)
        end)

      assert [{:room_b, "my_target_1", _token}] = sub_receipt_adds(response)
      refute_received {:drop_sub_receipts, _sub_keys}
    end
  end

  describe "handle_command_request/1 body" do
    @memory_limit_message "decoding the command takes more than the limit of 128 MB of memory"
    @too_large_message "the command takes more than the limit of 8000000 bytes"
    @too_many_regex_bytes_message "the command holds more than the limit of 1000000 bytes of regexes"
    @too_many_regexes_message "the command holds more than the limit of 500 regexes"

    test "runs a command whose body is unread" do
      body = command_json(~s({"t":"m","d":[["aa","i1"],["ab","i2"]]}))
      conn = handle_command_request(command_conn(body))

      assert conn.halted == true
      assert conn.status == 200
      assert_received :my_command_reporting_run_ran
    end

    test "gives the command the params its body holds" do
      body =
        ~s([4,{"t":"m","d":[["ainstance_id","stest-instance-id"],#{instance_token_json("test-instance-id")},["amodule","a#{Module6}"],) <>
          ~s(["aname","amy_command_b"],["aparams",{"t":"m","d":[["aa","i1"],["ab","i2"]]}],) <>
          ~s(["asub_receipts",{"t":"l","d":[]}],["atarget","smy_target_1"]]}])

      response =
        body
        |> command_conn()
        |> handle_command_request()
        |> Map.fetch!(:resp_body)
        |> Jason.decode!()

      assert Deserializer.deserialize(response["action"]) == %Component.Action{
               name: :my_action_b,
               params: %{c: 3},
               target: "my_target_1"
             }
    end

    test "runs a big command behind a Plug.Parsers with a smaller limit" do
      conn =
        7_900_000
        |> command_json_of_size()
        |> command_conn()
        |> parse_body(10)
        |> handle_command_request()

      assert conn.status == 200
      assert_received :my_command_reporting_run_ran
    end

    # A tab opened before a deploy that brought the unread bodies sends a content type.
    test "runs a command whose body Plug.Parsers parsed" do
      conn =
        ~s("sabc")
        |> command_json()
        |> command_conn()
        |> Plug.Conn.put_req_header("content-type", "application/json")
        |> parse_body(1_000_000)

      assert %{"_json" => [4, _data]} = conn.body_params

      assert handle_command_request(conn).status == 200
      assert_received :my_command_reporting_run_ran
    end

    test "runs a command of exactly the size limit" do
      body = command_json_of_size(@max_command_size)
      assert byte_size(body) == @max_command_size

      assert handle_command_request(command_conn(body)).status == 200
      assert_received :my_command_reporting_run_ran
    end

    test "refuses a command one byte over the size limit" do
      (@max_command_size + 1)
      |> command_json_of_size()
      |> command_conn()
      |> assert_command_too_large(@too_large_message)
    end

    test "refuses a command that takes too much memory to decode" do
      items = String.duplicate(~s("i1",), 1_400_000)

      ~s({"t":"l","d":[#{items}"i1"]})
      |> command_json()
      |> command_conn()
      |> assert_command_too_large(@memory_limit_message)
    end

    test "refuses a command Plug.Parsers parsed that takes too much memory to deserialize" do
      [version, %{"d" => pairs} = data] =
        ~s("s")
        |> command_json()
        |> Jason.decode!()

      items = %{"t" => "l", "d" => List.duplicate("i1", 4_000_000)}
      params = %{"t" => "m", "d" => [["avalue", items]]}

      new_pairs =
        Enum.map(pairs, fn [key, value] ->
          [key, if(key == "aparams", do: params, else: value)]
        end)

      :post
      |> conn_with_parsed_json("/hologram/command", [version, %{data | "d" => new_pairs}])
      |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
      |> assert_command_too_large(@memory_limit_message)
    end

    test "refuses a command with too many regexes, small or big" do
      regex =
        ~s({"t":"m","d":[["a__struct__","aElixir.Regex"],["asource","sab"],["aopts",{"t":"l","d":[]}]]})

      regexes = String.duplicate(regex <> ",", 500) <> regex

      small_body = command_json(~s({"t":"l","d":[#{regexes}]}))
      big_body = command_json(~s({"t":"l","d":["s#{String.duplicate("a", 100_000)}",#{regexes}]}))

      assert byte_size(small_body) < 100_000

      assert_command_too_large(command_conn(small_body), @too_many_regexes_message)
      assert_command_too_large(command_conn(big_body), @too_many_regexes_message)
    end

    test "refuses a command with too many bytes of regexes" do
      source = String.duplicate("a", 20_000)

      regex =
        ~s({"t":"m","d":[["a__struct__","aElixir.Regex"],["asource","s#{source}"],["aopts",{"t":"l","d":[]}]]})

      regexes = String.duplicate(regex <> ",", 50) <> regex

      ~s({"t":"l","d":[#{regexes}]})
      |> command_json()
      |> command_conn()
      |> assert_command_too_large(@too_many_regex_bytes_message)
    end

    test "decodes a big command in a process with a memory cap, and a small one in place" do
      # Only the calls of a loaded module are counted.
      Code.ensure_loaded!(CappedProcess)

      mfa = {CappedProcess, :run, 2}

      assert count_calls(mfa, fn ->
               99_999
               |> command_json_of_size()
               |> command_conn()
               |> handle_command_request()
             end) == 0

      assert count_calls(mfa, fn ->
               100_000
               |> command_json_of_size()
               |> command_conn()
               |> handle_command_request()
             end) == 1
    end

    test "answers a body that is no JSON as a bad request" do
      for body <- ["", ~s([4,), String.duplicate("a", 100_000)] do
        conn = handle_command_request(command_conn(body))

        assert conn.halted == true
        assert conn.state == :sent
        assert conn.status == 400
        assert conn.resp_body == "body must be JSON"
        assert Plug.Conn.get_resp_header(conn, "hologram-command-too-large") == []
      end
    end

    test "answers 400 and logs the reason for an unread body that holds a value the client can't send" do
      capture = ~s("cString\\u007Flength\\u007F1")
      padding = ~s("s) <> String.duplicate("a", 200_000) <> ~s(")

      # The second body is big enough to be decoded in a process of its own.
      param_jsons = [capture, ~s({"t":"l","d":[#{padding},#{capture}]})]

      Enum.each(param_jsons, fn param_json ->
        {conn, log} =
          with_log(fn ->
            param_json
            |> command_json()
            |> command_conn()
            |> handle_command_request()
          end)

        assert conn.halted == true
        assert conn.status == 400
        assert conn.resp_body == "Bad Request"
        assert Plug.Conn.get_resp_header(conn, "hologram-command-too-large") == []

        assert log =~ "request body can't be decoded"
        assert log =~ "a function can't be sent to the server"
      end)
    end

    test "answers 400 to an unread body that spells no command" do
      Enum.each(["null", "[4,\"anil\"]"], fn body ->
        {conn, _log} =
          with_log(fn ->
            body
            |> command_conn()
            |> handle_command_request()
          end)

        assert conn.halted == true
        assert conn.status == 400
        assert conn.resp_body == "Bad Request"
      end)
    end

    test "answers a body that stopped arriving as a timeout" do
      conn = handle_command_request(stalled_command_conn())

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 408
      assert conn.resp_body == "Request Timeout"
      assert Plug.Conn.get_resp_header(conn, "hologram-command-too-large") == []
    end

    test "refuses a body over the limit with no valid CSRF token as forbidden" do
      conn =
        (@max_command_size + 1)
        |> command_json_of_size()
        |> command_conn("")
        |> handle_command_request()

      assert conn.halted == true
      assert conn.status == 403
      assert conn.resp_body == "Forbidden"
    end

    test "decodes no body without a valid CSRF token" do
      # Only the calls of a loaded module are counted.
      Code.ensure_loaded!(Deserializer)

      body = command_json(~s("sabc"))
      mfa = {Deserializer, :deserialize, 1}

      assert count_calls(mfa, fn -> handle_command_request(command_conn(body)) end) == 1

      assert count_calls(mfa, fn ->
               assert handle_command_request(command_conn(body, "")).status == 403
             end) == 0
    end

    # The upload can take minutes, and the session may change meanwhile.
    test "reads the body before it fetches the session" do
      handle_command_request(stalled_command_conn())

      assert {:messages, [:body_read, :session_fetched | _rest]} = Process.info(self(), :messages)
    end

    # A save can hold the model during the upload, and the session may change during the wait.
    test "waits on the data model in dev after it reads the body and before it fetches the session" do
      put_hologram_env("dev")

      start_supervised!(%{
        id: LiveReloadStub,
        start: {GenServer, :start_link, [LiveReloadStub, self(), [name: LiveReload]]}
      })

      conn = handle_command_request(stalled_command_conn())

      assert {:messages, [:body_read, {:model_awaited, awaited_at}, :session_fetched | _rest]} =
               Process.info(self(), :messages)

      # The command counts as started once the wait is over.
      assert conn.private.hologram_command_started_at >= awaited_at
    end

    test "refuses a command in dev while the database is behind, whatever its token and its body" do
      put_hologram_env("dev")

      start_supervised!(%{
        id: LiveReloadStub,
        start: {GenServer, :start_link, [LiveReloadStub, self(), [name: LiveReload]]}
      })

      on_exit(fn -> :persistent_term.erase({Dev, :status}) end)
      :persistent_term.put({Dev, :status}, :mismatch)

      for conn <- [
            command_conn(command_json(~s("sabc"))),
            command_conn("", ""),
            stalled_command_conn()
          ] do
        refused_conn = handle_command_request(conn)

        assert refused_conn.halted == true
        assert refused_conn.status == 503
        assert %{"error" => _error} = Jason.decode!(refused_conn.resp_body)
      end

      refute_received :my_command_reporting_run_ran
    end
  end

  describe "dev_database_run_reply/2" do
    test "done, with the database in step" do
      assert dev_database_run_reply(:done, :in_step) == %{result: "done"}
    end

    # The notice shows both alike.
    test "nothing to do answers done, with the database in step" do
      assert dev_database_run_reply(:nothing_to_do, :in_step) == %{result: "done"}
    end

    # A live reload pass beside the run stored a mismatch for a newer data model, and done would
    # reload the page into the notice again.
    test "done or nothing to do answers changed while a mismatch is stored" do
      assert dev_database_run_reply(:done, :mismatch) == %{result: "changed"}
      assert dev_database_run_reply(:nothing_to_do, :mismatch) == %{result: "changed"}
    end

    test "done or nothing to do answers the stored status when it is out of step" do
      assert dev_database_run_reply(:done, :out_of_step) == %{result: "out_of_step"}
      assert dev_database_run_reply(:nothing_to_do, :out_of_step) == %{result: "out_of_step"}
    end

    test "done or nothing to do answers the stored status when it says a rebuild is needed" do
      assert dev_database_run_reply(:done, :rebuild_needed) == %{result: "rebuild_needed"}

      assert dev_database_run_reply(:nothing_to_do, :rebuild_needed) == %{
               result: "rebuild_needed"
             }
    end

    test "question, with its path relative to the working directory, and its line" do
      path = Path.join([File.cwd!(), "app", "migrations", "draft.ex"])

      assert dev_database_run_reply({:question, path, 12}, :mismatch) == %{
               result: "question",
               path: "app/migrations/draft.ex",
               line: 12
             }
    end

    test "failed, with the first line of its reason" do
      reason = "applying the draft failed: boom\n\n    more detail"

      assert dev_database_run_reply({:failed, reason}, :mismatch) == %{
               result: "failed",
               reason: "applying the draft failed: boom"
             }
    end

    test "failed, with a one-line reason" do
      assert dev_database_run_reply({:failed, "boom"}, :in_step) == %{
               result: "failed",
               reason: "boom"
             }
    end

    test "out of step" do
      assert dev_database_run_reply(:out_of_step, :out_of_step) == %{result: "out_of_step"}
    end

    test "rebuild needed" do
      assert dev_database_run_reply(:rebuild_needed, :rebuild_needed) == %{
               result: "rebuild_needed"
             }
    end
  end

  describe "handle_dev_database_run_request/1" do
    setup do
      # Loaded, so its calls can be counted.
      Code.ensure_loaded!(Dev)

      :ok
    end

    test "refuses a request without a valid CSRF token, running nothing" do
      {conn, runs} =
        capture_log_and_count(fn ->
          :post
          |> Plug.Test.conn("/hologram/dev/database", "")
          |> Plug.Test.init_test_session(%{})
          |> handle_dev_database_run_request()
        end)

      assert conn.status == 403
      assert conn.halted == true
      assert runs == 0
    end

    test "gives a CSRF rejection sealed for the current user a token for its session, running nothing" do
      {conn, runs} = post_refused_run(@session, seal_of(@session))

      assert conn.status == 403
      assert conn.resp_body == "Forbidden"
      assert runs == 0

      assert [csrf_token] = Plug.Conn.get_resp_header(conn, "hologram-csrf-token")
      session_csrf_token = Plug.Conn.get_session(conn, @csrf_token_session_key)

      assert CSRFProtection.validate_token(session_csrf_token, csrf_token)
      assert Plug.Conn.get_resp_header(conn, "hologram-user-changed") == []
    end

    test "gives a CSRF rejection sealed for the current user a token when its session had none" do
      session = %{hologram_session_id: @hologram_session_id, hologram_user_id: 7}

      {conn, _runs} = post_refused_run(session, seal_of(session))

      assert [csrf_token] = Plug.Conn.get_resp_header(conn, "hologram-csrf-token")
      session_csrf_token = Plug.Conn.get_session(conn, @csrf_token_session_key)

      assert is_binary(session_csrf_token)
      assert CSRFProtection.validate_token(session_csrf_token, csrf_token)
    end

    test "tags a CSRF rejection with the identity and the seal of its session" do
      {conn, _runs} = post_refused_run(@session, seal_of(@session))

      assert Plug.Conn.get_resp_header(conn, "hologram-identity-tag") == [
               identity_tag_of(@session)
             ]

      assert [seal] = Plug.Conn.get_resp_header(conn, "hologram-user-seal")
      assert compare_seal(seal, @session) == :same_user
    end

    test "tells a CSRF rejection sealed for another user that the user changed" do
      seal = seal_of(Map.put(@session, :hologram_user_id, 7))

      {conn, runs} = post_refused_run(@session, seal)

      assert conn.status == 403
      assert runs == 0
      assert Plug.Conn.get_resp_header(conn, "hologram-user-changed") == ["true"]
      assert Plug.Conn.get_resp_header(conn, "hologram-csrf-token") == []
    end

    test "gives a CSRF rejection with no seal neither a token nor a user change" do
      {conn, _runs} = post_refused_run(@session, nil)

      assert conn.status == 403
      assert Plug.Conn.get_resp_header(conn, "hologram-csrf-token") == []
      assert Plug.Conn.get_resp_header(conn, "hologram-user-changed") == []
    end

    # A browser that keeps no cookie would otherwise recover or reload on every run.
    test "gives a CSRF rejection of a request with no session neither a token nor a user change" do
      {conn, _runs} = post_refused_run(%{}, seal_of(%{}))

      assert conn.status == 403
      assert Plug.Conn.get_resp_header(conn, "hologram-csrf-token") == []
      assert Plug.Conn.get_resp_header(conn, "hologram-user-changed") == []
    end

    # A failed run can store a mismatch, as when its index repair raises, so the tabs are told the
    # stored status after it too.
    test "runs, answering with what happened, and tells the tabs the status after a failed run" do
      {masked_csrf_token, unmasked_csrf_token} = CSRFProtection.generate_tokens()

      told =
        count_calls({LiveReload, :database_status_changed, 0}, fn ->
          {conn, runs} =
            capture_log_and_count(fn ->
              :post
              |> Plug.Test.conn("/hologram/dev/database", "")
              |> Plug.Test.init_test_session(%{
                CSRFProtection.session_key() => unmasked_csrf_token
              })
              |> Plug.Conn.put_req_header("x-csrf-token", masked_csrf_token)
              |> handle_dev_database_run_request()
            end)

          assert runs == 1
          assert conn.status == 200
          assert conn.halted == true
          assert Plug.Conn.get_resp_header(conn, "cache-control") == ["no-store"]

          # The suite's project compiles no app/migrations/, so the run fails reading it.
          assert %{"result" => "failed", "reason" => reason} = Jason.decode!(conn.resp_body)
          assert reason =~ "app/migrations/"
        end)

      assert told == 1
    end

    defp post_refused_run(session, seal) do
      {another_masked_token, _another_unmasked_token} = CSRFProtection.generate_tokens()

      seal_headers = if seal, do: [{"x-hologram-user-seal", seal}], else: []

      capture_log_and_count(fn ->
        :post
        |> Plug.Test.conn("/hologram/dev/database", "")
        |> Plug.Test.init_test_session(session)
        |> Plug.Conn.put_req_header("x-csrf-token", another_masked_token)
        |> Map.update!(:req_headers, &(seal_headers ++ &1))
        |> handle_dev_database_run_request()
      end)
    end

    defp capture_log_and_count(fun) do
      parent = self()

      runs =
        count_calls({Dev, :run, 0}, fn ->
          capture_log(fn -> send(parent, {:conn, fun.()}) end)
        end)

      assert_received {:conn, conn}

      {conn, runs}
    end
  end

  describe "handle_dev_database_status_request/1" do
    setup do
      on_exit(fn -> :persistent_term.erase({Dev, :status}) end)
    end

    test "answers in step" do
      :persistent_term.put({Dev, :status}, :in_step)

      conn =
        :get
        |> Plug.Test.conn("/hologram/dev/database")
        |> handle_dev_database_status_request()

      assert conn.status == 200
      assert conn.halted == true
      assert Jason.decode!(conn.resp_body) == %{"in_step" => true}
    end

    test "answers not in step for any other status" do
      for status <- [:mismatch, :out_of_step, :rebuild_needed] do
        :persistent_term.put({Dev, :status}, status)

        conn =
          :get
          |> Plug.Test.conn("/hologram/dev/database")
          |> handle_dev_database_status_request()

        assert Jason.decode!(conn.resp_body) == %{"in_step" => false}
      end
    end

    # The answer is only true at the moment it is sent.
    test "keeps the answer out of caches" do
      conn =
        :get
        |> Plug.Test.conn("/hologram/dev/database")
        |> handle_dev_database_status_request()

      assert Plug.Conn.get_resp_header(conn, "cache-control") == ["no-store"]
    end
  end

  describe "handle_identity_tag_request/1" do
    test "answers with no body and the tag of the identity the request's session holds" do
      session = %{hologram_session_id: "test-session-id", hologram_user_id: 7}

      conn =
        :get
        |> Plug.Test.conn("/hologram/identity-tag")
        |> Plug.Test.init_test_session(session)
        |> handle_identity_tag_request()

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 204
      assert conn.resp_body == ""

      assert Plug.Conn.get_resp_header(conn, "hologram-identity-tag") == [
               identity_tag_of(session)
             ]
    end

    test "seals the user the request's session holds into the answer" do
      session = %{hologram_session_id: "test-session-id", hologram_user_id: 7}

      conn =
        :get
        |> Plug.Test.conn("/hologram/identity-tag")
        |> Plug.Test.init_test_session(session)
        |> handle_identity_tag_request()

      assert [seal] = Plug.Conn.get_resp_header(conn, "hologram-user-seal")

      assert compare_seal(seal, session) == :same_user
      assert compare_seal(seal, %{hologram_user_id: 8}) == :other_user
    end

    # The answer is only true at the moment it is sent.
    test "keeps the answer out of caches" do
      conn =
        :get
        |> Plug.Test.conn("/hologram/identity-tag")
        |> Plug.Test.init_test_session(%{hologram_session_id: "test-session-id"})
        |> handle_identity_tag_request()

      assert Plug.Conn.get_resp_header(conn, "cache-control") == ["no-store"]
    end

    # A check must not create what it checks: a request with no session gets the tag of no
    # identity, which matches no page's.
    test "starts no session" do
      conn =
        :get
        |> Plug.Test.conn("/hologram/identity-tag")
        |> Plug.Test.init_test_session(%{})
        |> handle_identity_tag_request()

      assert Session.get_session_id(conn) == nil
      assert Plug.Conn.get_resp_header(conn, "hologram-identity-tag") == [identity_tag_of(%{})]
    end
  end

  describe "handle_initial_page_request/2" do
    test "updates Plug.Conn fields related to HTTP response and halts the pipeline" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module4, :dummy_module_4_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-runtime-controller-module4")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module4)

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 200
    end

    # TODO: uncomment when standalone Hologram is supported
    # test "initializes Hologram session" do
    #   ETS.put(PageDigestRegistryStub.ets_table_name(), Module4, :dummy_module_4_digest)

    #   conn =
    #     :get
    #     |> Plug.Test.conn("/hologram-test-fixtures-runtime-controller-module4")
    #     |> handle_initial_page_request(Module4)

    #   assert Map.has_key?(conn.resp_cookies, "hologram_session")
    # end

    test "names the chunks the struct types in the page state need" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module33, :dummy_module_33_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module33")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module33)

      assert boot_data(conn.resp_body)["chunks"] == ["BBBBBBBB", "CCCCCCCC"]

      assert conn.resp_body =~
               ~r'<script nonce="[^"]+" async src="/hologram/chunk-BBBBBBBB\.js"></script><script nonce="[^"]+" async src="/hologram/chunk-CCCCCCCC\.js"></script>'
    end

    test "names the chunks the struct types in the self-echoes need" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module35, :dummy_module_35_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module35")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module35)

      assert boot_data(conn.resp_body)["chunks"] == ["AAAAAAAA", "CCCCCCCC"]
    end

    test "names the chunks the struct types in the page params need" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module120, :dummy_module_120_digest)

      conn = request_page(Module120, "/hologram-test-fixtures-controller-module120/Elixir.Date")

      assert boot_data_term(conn.resp_body, "pageParams") == %{my_param: Date}
      assert boot_data(conn.resp_body)["chunks"] == ["BBBBBBBB", "CCCCCCCC"]
    end

    test "names the chunks the page preloads" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module34, :dummy_module_34_digest)

      ETS.put(ChunkRegistryStub.ets_table_name(), {:page, Module34}, [
        "DDDDDDDD"
      ])

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module34")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module34)

      assert boot_data(conn.resp_body)["chunks"] == ["DDDDDDDD"]

      assert conn.resp_body =~
               ~r'<script nonce="[^"]+" async src="/hologram/chunk-DDDDDDDD\.js"></script>'
    end

    test "loads the data model bundle, before the runtime, when the build has one" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module34, :dummy_module_34_digest)
      AssetPathRegistry.register("hologram/data-model.js", "/hologram/data-model-AAAAAAAA.js")

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module34")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module34)

      data_model_tag =
        ~r'<script nonce="[^"]+" async src="/hologram/data-model-AAAAAAAA\.js"></script>'

      assert [{data_model_tag_index, _length}] =
               Regex.run(data_model_tag, conn.resp_body, return: :index)

      [{runtime_tag_index, _length}] =
        Regex.run(~r'<script[^>]* src="/hologram/runtime-', conn.resp_body, return: :index)

      assert data_model_tag_index < runtime_tag_index
    end

    test "loads no data model bundle when the build has none" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module34, :dummy_module_34_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module34")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module34)

      refute conn.resp_body =~ "data-model"
    end

    test "stamps the nonce the client is given on every script tag, chunk tags included" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module34, :dummy_module_34_digest)

      ETS.put(ChunkRegistryStub.ets_table_name(), {:page, Module34}, [
        "DDDDDDDD"
      ])

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module34")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module34)

      [_full_match, csp_nonce] =
        Regex.run(~r'globalThis\.Hologram\.cspNonce = "([^"]+)";', conn.resp_body)

      script_tags = Regex.scan(~r/<script[ >][^>]*>/, conn.resp_body)

      nonced_script_tags =
        Regex.scan(~r/<script nonce="#{Regex.escape(csp_nonce)}"[ >]/, conn.resp_body)

      assert byte_size(Base.decode64!(csp_nonce)) == 16
      assert length(script_tags) == 5
      assert length(nonced_script_tags) == length(script_tags)
      assert conn.resp_body =~ "/hologram/chunk-DDDDDDDD.js"
    end

    test "gives the chunk script tags no nonce when scripts are not among the stamped kinds" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module34, :dummy_module_34_digest)

      ETS.put(ChunkRegistryStub.ets_table_name(), {:page, Module34}, [
        "DDDDDDDD"
      ])

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module34")
        |> Plug.Test.init_test_session(%{})
        |> Plug.Conn.fetch_cookies()
        |> handle_page_request(Module34, %{}, [],
          csp_nonce: @csp_nonce,
          csp_nonced_elements: ["link", "style"],
          csrf_token: @masked_csrf_token,
          initial_page?: true,
          instance_id: "test-instance-id"
        )

      assert conn.resp_body =~ ~s'<script async src="/hologram/chunk-DDDDDDDD.js"></script>'

      # The boot data block keeps it: its nonce is no policy stamp, but what the client tells the
      # real block from an injected one by.
      assert conn.resp_body =~ ~s'<script nonce="#{@csp_nonce}" type="application/json"'
      assert length(Regex.scan(~r/nonce=/, conn.resp_body)) == 1
    end

    test "gives the data model script tag no nonce when scripts are not among the stamped kinds" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module34, :dummy_module_34_digest)
      AssetPathRegistry.register("hologram/data-model.js", "/hologram/data-model-AAAAAAAA.js")

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module34")
        |> Plug.Test.init_test_session(%{})
        |> Plug.Conn.fetch_cookies()
        |> handle_page_request(Module34, %{}, [],
          csp_nonce: @csp_nonce,
          csp_nonced_elements: ["link", "style"],
          csrf_token: @masked_csrf_token,
          initial_page?: true,
          instance_id: "test-instance-id"
        )

      assert conn.resp_body =~
               ~s'<script async src="/hologram/data-model-AAAAAAAA.js"></script>'
    end

    test "carries the boot data in a block with the nonce the client is given" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module34, :dummy_module_34_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module34")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module34)

      [_full_match, csp_nonce] =
        Regex.run(~r'globalThis\.Hologram\.cspNonce = "([^"]+)";', conn.resp_body)

      assert conn.resp_body =~
               ~s'<script nonce="#{csp_nonce}" type="application/json" id="hologram-boot-data">'

      boot_data = boot_data(conn.resp_body)

      assert boot_data["assetManifest"]["hologram/runtime.js"] ==
               "/hologram/runtime-1234567890abcdef.js"

      assert is_binary(boot_data["csrfToken"])
      assert boot_data["pageDigest"] == "dummy_module_34_digest"
      assert boot_data_term(conn.resp_body, "pageModule") == Module34
      assert boot_data_term(conn.resp_body, "pageParams") == %{}

      assert %{"page" => %{module: Module34}} =
               boot_data_term(conn.resp_body, "componentRegistry")
    end

    # The page's own values travel only in the block, which the browser never runs, so the one
    # inline script left holds nothing built from app data.
    test "writes no app data into an inline script" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module34, :dummy_module_34_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module34")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module34)

      inline_scripts =
        ~r'<script nonce="[^"]+">(.*?)</script>'s
        |> Regex.scan(conn.resp_body, capture: :all_but_first)
        |> List.flatten()

      assert length(inline_scripts) == 1
      refute Enum.any?(inline_scripts, &String.contains?(&1, "Module34"))
      refute Enum.any?(inline_scripts, &String.contains?(&1, "Type."))
    end

    # The values a first page is filled with are written where the Runtime component's markers sit,
    # not substituted for a token over the printed page, so text spelling a token gets nothing.
    test "fills nothing into a user's text that spells a placeholder token" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module45, :dummy_module_45_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module45/$BOOT_DATA_PLACEHOLDER")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module45)

      assert conn.resp_body =~ ~s(<input value="$BOOT_DATA_PLACEHOLDER" />)
      assert conn.resp_body =~ "<p>$BOOT_DATA_PLACEHOLDER</p>"
      assert length(Regex.scan(~r/id="hologram-boot-data"/, conn.resp_body)) == 1
    end

    test "carries no nonce anywhere when the policy is off" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module34, :dummy_module_34_digest)

      ETS.put(ChunkRegistryStub.ets_table_name(), {:page, Module34}, [
        "DDDDDDDD"
      ])

      put_hologram_config(:content_security_policy, false)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module34")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module34)

      refute conn.resp_body =~ "nonce"
      assert conn.resp_body =~ ~s'<script type="application/json" id="hologram-boot-data">'
      assert conn.resp_body =~ ~s'<script async src="/hologram/chunk-DDDDDDDD.js"></script>'
      assert boot_data(conn.resp_body)["chunks"] == ["DDDDDDDD"]
    end

    # The block's nonce is Hologram's guard against an injected block, which the client compares
    # with the shell's, so a page under a policy carries both whatever the policy stamps.
    test "carries the nonce on the boot data block and in the shell under a policy that stamps nothing" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module34, :dummy_module_34_digest)

      put_hologram_config(:content_security_policy, script_src: [:self, :unsafe_inline])

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module34")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module34)

      [_full_match, csp_nonce] =
        Regex.run(~r'globalThis\.Hologram\.cspNonce = "([^"]+)";', conn.resp_body)

      assert conn.resp_body =~
               ~s'<script nonce="#{csp_nonce}" type="application/json" id="hologram-boot-data">'

      assert length(Regex.scan(~r/nonce=/, conn.resp_body)) == 1
    end

    test "sends the default policy with the nonce the page carries" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module34, :dummy_module_34_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module34")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module34)

      [_full_match, csp_nonce] =
        Regex.run(~r'globalThis\.Hologram\.cspNonce = "([^"]+)";', conn.resp_body)

      assert Plug.Conn.get_resp_header(conn, "content-security-policy") == [
               "base-uri 'none'; form-action 'self'; frame-ancestors 'self'; object-src 'none'; " <>
                 "script-src 'nonce-#{csp_nonce}' 'strict-dynamic' 'unsafe-inline' https:"
             ]
    end

    test "sends the policy the config gives" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module34, :dummy_module_34_digest)

      put_hologram_config(:content_security_policy,
        frame_ancestors: false,
        img_src: [:self, "data:"]
      )

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module34")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module34)

      [_full_match, csp_nonce] =
        Regex.run(~r'globalThis\.Hologram\.cspNonce = "([^"]+)";', conn.resp_body)

      assert Plug.Conn.get_resp_header(conn, "content-security-policy") == [
               "base-uri 'none'; form-action 'self'; img-src 'self' data:; object-src 'none'; " <>
                 "script-src 'nonce-#{csp_nonce}' 'strict-dynamic' 'unsafe-inline' https:"
             ]
    end

    test "sends no policy when the config turns it off" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module34, :dummy_module_34_digest)

      put_hologram_config(:content_security_policy, false)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module34")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module34)

      assert Plug.Conn.get_resp_header(conn, "content-security-policy") == []
    end

    # A plug ahead of Hologram may set policies of its own, which could never carry the page's
    # nonce, and a browser enforces every policy a response carries, so the page goes out with
    # exactly the one the config describes.
    test "replaces every policy the connection already carries" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module34, :dummy_module_34_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module34")
        |> Plug.Conn.prepend_resp_headers([
          {"content-security-policy", "default-src 'self'"},
          {"content-security-policy", "img-src 'self'"}
        ])
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module34)

      [_full_match, csp_nonce] =
        Regex.run(~r'globalThis\.Hologram\.cspNonce = "([^"]+)";', conn.resp_body)

      assert Plug.Conn.get_resp_header(conn, "content-security-policy") == [
               "base-uri 'none'; form-action 'self'; frame-ancestors 'self'; object-src 'none'; " <>
                 "script-src 'nonce-#{csp_nonce}' 'strict-dynamic' 'unsafe-inline' https:"
             ]
    end

    test "raises when init/3 set a content security policy, also when the policy is off" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module46, :dummy_module_46_digest)

      put_hologram_config(:content_security_policy, false)

      assert_error RuntimeError,
                   "Response header content-security-policy was set to \"script-src 'self'\", but a page's policy is set under config :hologram, :content_security_policy, which Hologram sends with the page's nonce on every page a visit starts on. Set content-security-policy only on a response that middleware or a page's init/3 ends with put_status, which an error page's can't.",
                   fn ->
                     :get
                     |> Plug.Test.conn("/hologram-test-fixtures-controller-module46")
                     |> Plug.Test.init_test_session(%{})
                     |> handle_initial_page_request(Module46)
                   end
    end

    test "raises when init/3 set a content security policy without a status" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module46, :dummy_module_46_digest)

      assert_error RuntimeError,
                   "Response header content-security-policy was set to \"script-src 'self'\", but a page's policy is set under config :hologram, :content_security_policy, which Hologram sends with the page's nonce on every page a visit starts on. Set content-security-policy only on a response that middleware or a page's init/3 ends with put_status, which an error page's can't.",
                   fn ->
                     :get
                     |> Plug.Test.conn("/hologram-test-fixtures-controller-module46")
                     |> Plug.Test.init_test_session(%{})
                     |> handle_initial_page_request(Module46)
                   end
    end

    test "sends the policy a terminating middleware sets" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module47, :dummy_module_47_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module47")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module47)

      assert conn.status == 403
      assert Plug.Conn.get_resp_header(conn, "content-security-policy") == ["default-src 'none'"]
    end

    test "generates a new nonce for each initial page request" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module34, :dummy_module_34_digest)

      csp_nonces =
        Enum.map(1..2, fn _index ->
          conn =
            :get
            |> Plug.Test.conn("/hologram-test-fixtures-controller-module34")
            |> Plug.Test.init_test_session(%{})
            |> handle_initial_page_request(Module34)

          [_full_match, csp_nonce] =
            Regex.run(~r'globalThis\.Hologram\.cspNonce = "([^"]+)";', conn.resp_body)

          csp_nonce
        end)

      assert Enum.uniq(csp_nonces) == csp_nonces
    end

    test "names no chunk for a page that needs none" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module34, :dummy_module_34_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module34")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module34)

      assert boot_data(conn.resp_body)["chunks"] == []
      refute conn.resp_body =~ "/hologram/chunk-"
      refute conn.resp_body =~ "hologram-fill"
    end

    test "extracts and casts page params and passes them to page renderer" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module1, :dummy_module_1_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-runtime-controller-module1/111/ccc/222")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module1)

      assert conn.resp_body == "param_aaa = 111, param_bbb = 222"
    end

    test "reads and casts the params the route doesn't name from the query string" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module111, :dummy_module_111_digest)

      conn =
        :get
        |> Plug.Test.conn(
          "/hologram-test-fixtures-controller-module111/x?category=hello%20world&page=2"
        )
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module111)

      # The template inspects the category, and the render escapes the quotes of the string.
      assert conn.resp_body == "param_a = x, category = &quot;hello world&quot;, page = 2"
    end

    test "gives the params missing from the query string their defaults" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module111, :dummy_module_111_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module111/x")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module111)

      assert conn.resp_body == "param_a = x, category = nil, page = 1"
    end

    test "ignores query params the page doesn't declare" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module111, :dummy_module_111_digest)

      conn =
        :get
        |> Plug.Test.conn(
          "/hologram-test-fixtures-controller-module111/x?utm_source=y&a[]=z&page=3"
        )
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module111)

      assert conn.resp_body == "param_a = x, category = nil, page = 3"
    end

    test "raises for a query param whose value isn't valid UTF-8" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module111, :dummy_module_111_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module111/x?category=%E0%A4")
        |> Plug.Test.init_test_session(%{})

      assert_raise Hologram.ParamError,
                   ~s/can't cast param "category" with value <<224, 164>> to string / <>
                     ~s/in page "Hologram.Test.Fixtures.Controller.Module111", / <>
                     "because it's not valid UTF-8",
                   fn ->
                     handle_initial_page_request(conn, Module111)
                   end
    end

    test "keeps the path value of a route param the query string names too" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module111, :dummy_module_111_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module111/x?param_a=y")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module111)

      assert conn.resp_body == "param_a = x, category = nil, page = 1"
    end

    test "decodes URL-encoded params" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module11, :dummy_module_11_digest)

      # URL encoded: "hello world" -> "hello%20world", "foo/bar" -> "foo%2Fbar"
      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module11/hello%20world/foo%2Fbar")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module11)

      assert conn.resp_body == "param_a = hello world, param_b = foo/bar"
    end

    test "passes the cast page params to middleware" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module50, :dummy_module_50_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module50/111/abc")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module50)

      assert conn.resp_body == inspect(%{aaa: 111, bbb: "abc"})
    end

    test "passes server struct with the cast page params to the init/3 of the page and of a component" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module51, :dummy_module_51_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module51/111/222")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module51)

      expected_params = inspect(%{aaa: 111, bbb: 222})

      assert conn.resp_body == "page = #{expected_params}, component = #{expected_params}"
    end

    test "passes server struct with session to page init/3" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module9, :dummy_module_9_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module9")
        |> Plug.Test.init_test_session(%{"my_session_key" => "my_session_value"})
        |> handle_initial_page_request(Module9)

      assert conn.resp_body == "session = my_session_value"
    end

    test "passes server struct with empty subscriptions to page init/3" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module13, :dummy_module_13_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module13")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module13)

      assert conn.resp_body == "subscription_count = 0"
    end

    test "passes server struct with cookies to page init/3" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module2, :dummy_module_2_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module2")
        |> Plug.Test.init_test_session(%{})
        |> Map.put(:req_headers, [{"cookie", "my_cookie_name=my_cookie_value"}])
        |> handle_initial_page_request(Module2)

      assert conn.resp_body == "cookie = my_cookie_value"
    end

    test "leaves out a cookie holding a compressed term" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module2, :dummy_module_2_digest)

      {conn, log} =
        with_log(fn ->
          :get
          |> Plug.Test.conn("/hologram-test-fixtures-controller-module2")
          |> Plug.Test.init_test_session(%{})
          |> Map.put(:req_headers, [{"cookie", "my_cookie_name=#{compressed_cookie_value()}"}])
          |> handle_initial_page_request(Module2)
        end)

      assert conn.status == 200
      assert conn.resp_body == "cookie = "
      assert log =~ ~s(cookie "my_cookie_name" was left out)
    end

    test "passes to renderer the initial_page? opt set to true" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module5, :dummy_module_5_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-runtime-controller-module5")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module5)

      # Initial pages include runtime script
      assert String.contains?(conn.resp_body, "hologram/runtime")
    end

    test "generates and includes CSRF token for initial page requests" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module4, :dummy_module_4_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-runtime-controller-module4")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module4)

      # Should have a CSRF token in the session
      csrf_token = Plug.Conn.get_session(conn, @csrf_token_session_key)
      assert is_binary(csrf_token)
      assert byte_size(csrf_token) == 24
    end

    test "generates and embeds instance_id for initial page requests" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module5, :dummy_module_5_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-runtime-controller-module5")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module5)

      assert {:ok, _info} =
               conn.resp_body
               |> extract_instance_id()
               |> UUID.info()
    end

    test "generates a fresh instance_id on each initial page request" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module5, :dummy_module_5_digest)

      conn_1 =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-runtime-controller-module5")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module5)

      conn_2 =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-runtime-controller-module5")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module5)

      assert extract_instance_id(conn_1.resp_body) != extract_instance_id(conn_2.resp_body)
    end

    # The tag is of the identity the whole request leaves, so it names the session ID the request
    # minted, which the session it came with did not hold.
    test "writes the tag of the identity the request leaves into the document" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module5, :dummy_module_5_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-runtime-controller-module5")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module5)

      expected_tag = identity_tag_left_by(conn)

      assert boot_data(conn.resp_body)["identityTag"] == expected_tag
    end

    test "writes the sealed user the request leaves into the document" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module5, :dummy_module_5_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-runtime-controller-module5")
        |> Plug.Test.init_test_session(%{"cart" => ["book"]})
        |> handle_initial_page_request(Module5)

      seal = boot_data(conn.resp_body)["userSeal"]

      assert Session.compare_user_seal(conn, seal) == :same_user
      assert compare_seal(seal, %{"cart" => []}) == :other_user
    end

    test "mints a replica identity bound to the session that rendered the page" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module5, :dummy_module_5_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-runtime-controller-module5")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module5)

      {replica_id, replica_token} = extract_replica_identity(conn.resp_body)

      # Read from the RESPONSE conn: the request carried no session, so this is the id
      # Session.init/1 minted while the page was being rendered.
      session_id = Plug.Conn.get_session(conn, :hologram_session_id)

      assert ReplicaIdentity.verify(replica_token, replica_id, session_id, nil) == :ok
    end

    test "mints a replica identity bound to the signed-in user" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module5, :dummy_module_5_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-runtime-controller-module5")
        |> Plug.Test.init_test_session(%{
          hologram_session_id: @hologram_session_id,
          hologram_user_id: "test-user-id"
        })
        |> handle_initial_page_request(Module5)

      {replica_id, replica_token} = extract_replica_identity(conn.resp_body)

      assert ReplicaIdentity.verify(replica_token, replica_id, "another-session", "test-user-id") ==
               :ok
    end

    # A token for the identity before the init would be refused for good once it changed.
    test "mints a replica identity bound to the user an init/3 signed in" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module108, :dummy_module_108_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module108")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module108)

      {replica_id, replica_token} = extract_replica_identity(conn.resp_body)

      assert ReplicaIdentity.verify(replica_token, replica_id, "another-session", 7) == :ok
    end

    test "names the user an init/3 signed in as the page's owner" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module108, :dummy_module_108_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module108")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module108)

      assert boot_data(conn.resp_body)["actorKey"] == "i7"
    end

    test "mints a fresh replica id on each initial page request" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module5, :dummy_module_5_digest)

      conn_1 =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-runtime-controller-module5")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module5)

      conn_2 =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-runtime-controller-module5")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module5)

      assert extract_replica_identity(conn_1.resp_body) !=
               extract_replica_identity(conn_2.resp_body)
    end

    test "sends the page's state with server-only attribute values replaced by the sentinel" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module102, :dummy_module_102_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module102")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module102)

      expected_sentinel =
        ~s'["atoken",{"t":"m","d":[["a__struct__","aElixir.Hologram.Entity.ServerOnly"],["a__meta__",{"t":"m","d":[["afield","atoken"]]}]]}]'

      assert String.contains?(conn.resp_body, expected_sentinel)
      refute String.contains?(conn.resp_body, "note_secret_v7")
      refute String.contains?(conn.resp_body, "tok_P4qW")
    end

    test "updates Plug.Conn session" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module10, :dummy_module_10_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module10")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module10)

      assert Map.has_key?(conn.private.plug_session, "my_session_key")
    end

    test "establishes a Hologram session ID" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module4, :dummy_module_4_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-runtime-controller-module4")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module4)

      session_id = Session.get_session_id(conn)

      assert {:ok, _info} = UUID.info(session_id)
    end

    test "updates Plug.Conn cookies" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module3, :dummy_module_3_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module3")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module3)

      assert Map.has_key?(conn.resp_cookies, "my_cookie_name")
    end

    # Plug puts a cache-control header on every connection, and the run's headers merge by key, so
    # the page's own value is the only one that goes out.
    test "sends the response headers set during init/3, replacing a default" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module37, :dummy_module_37_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module37")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module37)

      assert Plug.Conn.get_resp_header(conn, "cache-control") == ["no-store"]
    end

    # The browser's back/forward cache could otherwise keep the page past a logout.
    test "tells the browser to store nothing of a page rendered for a logged-in user" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module5, :dummy_module_5_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-runtime-controller-module5")
        |> Plug.Test.init_test_session(%{hologram_user_id: 7})
        |> handle_initial_page_request(Module5)

      assert Plug.Conn.get_resp_header(conn, "cache-control") == ["no-store"]
    end

    test "tells the browser to store nothing of a page whose init/3 logs the user in" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module21, :dummy_module_21_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module21")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module21)

      assert Plug.Conn.get_resp_header(conn, "cache-control") == ["no-store"]
    end

    # Middleware answers before init/3 runs, and the answer goes out with the same decorations.
    test "tells the browser to store nothing of a middleware's answer for a logged-in user" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module28, :dummy_module_28_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module28")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module28)

      assert Plug.Conn.get_resp_header(conn, "cache-control") == ["no-store"]
    end

    test "leaves the caching of a page rendered for no logged-in user as it is" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module5, :dummy_module_5_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-runtime-controller-module5")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module5)

      assert Plug.Conn.get_resp_header(conn, "cache-control") == [
               "max-age=0, private, must-revalidate"
             ]
    end

    test "keeps the caching a page rendered for a logged-in user sets itself" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module103, :dummy_module_103_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module103")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module103)

      assert Plug.Conn.get_resp_header(conn, "cache-control") == ["private, max-age=60"]
    end

    test "sends the response headers a non-terminal middleware set" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module38, :dummy_module_38_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module38")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module38)

      assert Plug.Conn.get_resp_header(conn, "x-my-header") == ["my_value"]
    end

    test "runs a signed-out visitor's middleware in a session" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module107, :dummy_module_107_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module107")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module107)

      assert Plug.Conn.get_resp_header(conn, "x-in-session") == ["true"]
    end

    test "runs the page's init/3 once, as the user its middleware signed in" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module112, :dummy_module_112_digest)
      Process.delete(:module_112_runs)

      log =
        capture_log(fn ->
          :get
          |> Plug.Test.conn("/hologram-test-fixtures-controller-module112")
          |> Plug.Test.init_test_session(%{})
          |> handle_initial_page_request(Module112)
        end)

      assert Process.get(:module_112_runs) == [{7, 7}]
      assert log == ""
    end

    test "sends the response headers a layout's init/3 set" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module39, :dummy_module_39_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module39")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module39)

      assert Plug.Conn.get_resp_header(conn, "x-layout-header") == ["my_value"]
    end

    test "fires broadcasts queued during page init after successful render" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module12, :dummy_module_12_digest)

      topic = Realtime.identity_topic(:user, "test-broadcast-user")
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      :get
      |> Plug.Test.conn("/hologram-test-fixtures-runtime-controller-module12")
      |> Plug.Test.init_test_session(%{})
      |> handle_initial_page_request(Module12)

      assert_receive {:broadcast_action, _channel, :page_init_broadcast, %{text: "hi"},
                      [{:broadcast, _id}, {:instance, _instance_id}]}
    end

    test "keeps a content type a plug ahead of Hologram set" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module4, :dummy_module_4_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-runtime-controller-module4")
        |> Plug.Test.init_test_session(%{})
        |> Plug.Conn.put_resp_header("content-type", "application/xhtml+xml")
        |> handle_initial_page_request(Module4)

      assert Plug.Conn.get_resp_header(conn, "content-type") == ["application/xhtml+xml"]
    end

    test "raises when init/3 set a content type without a status" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module42, :dummy_module_42_digest)

      assert_error RuntimeError,
                   "Response header content-type was set to \"text/csv\", but Hologram writes this response's body, so it sets the content type itself. Set content-type only on a response that middleware or a page's init/3 ends with put_status, which an error page's can't.",
                   fn ->
                     :get
                     |> Plug.Test.conn("/hologram-test-fixtures-controller-module42")
                     |> Plug.Test.init_test_session(%{})
                     |> handle_initial_page_request(Module42)
                   end
    end

    test "sends the response of an init/3 that set a status as it stands" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module55, :dummy_module_55_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module55")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module55)

      assert conn.status == 403
      assert conn.resp_body == "denied,by,init"
      assert Plug.Conn.get_resp_header(conn, "content-security-policy") == ["default-src 'none'"]
      assert Plug.Conn.get_resp_header(conn, "content-type") == ["text/csv"]
    end

    test "sends the redirect of an init/3" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module56, :dummy_module_56_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module56")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module56)

      assert conn.status == 302
      assert Plug.Conn.get_resp_header(conn, "location") == [Module4.__route__()]
    end

    # The browser resolves it.
    test "sends a redirect's relative target as given" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module118, :dummy_module_118_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module118/start")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module118)

      assert conn.status == 302
      assert Plug.Conn.get_resp_header(conn, "location") == ["done?from=start"]
    end

    test "applies what an init/3 that set a status put on the server struct" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module56, :dummy_module_56_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module56")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module56)

      assert conn.resp_cookies["my_cookie_name"].value == Cookie.encode(123)
      assert Plug.Conn.get_resp_header(conn, "x-my-header") == ["my_value"]
      assert Plug.Conn.get_session(conn, "my_session_key") == 456
      assert Plug.Conn.get_session(conn, :hologram_user_id) == 7
    end

    test "gives the page the token of the instance id it created" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module5, :dummy_module_5_digest)

      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-runtime-controller-module5")
        |> Plug.Test.init_test_session(%{})
        |> handle_initial_page_request(Module5)

      boot_data = boot_data(conn.resp_body)

      assert InstanceToken.valid?(boot_data["instanceToken"], boot_data["instanceId"])
    end
  end

  describe "handle_initial_page_request/2 error pages" do
    setup do
      Enum.each([ErrorPage1, ErrorPage2, ErrorPage3, ErrorPage4], fn error_page ->
        ETS.put(ChunkRegistryStub.ets_table_name(), {:page, error_page}, [])
        ETS.put(PageDigestRegistryStub.ets_table_name(), error_page, "digest-#{error_page}")
      end)

      stub_page_module_resolver([], %{
        403 => ErrorPage1,
        404 => ErrorPage1,
        :any => ErrorPage2
      })
    end

    test "renders the error page for the status the page's middleware set" do
      conn = request_page(Module63, "/hologram-test-fixtures-controller-module63/403")

      assert conn.halted
      assert conn.state == :sent
      assert conn.status == 403
      assert normalize_newlines(conn.resp_body) =~ "ErrorPage1\nstatus = 403"

      # The boot data names the requested page, so only the rendered body is checked.
      [_head, body] = String.split(conn.resp_body, "<body>")
      refute body =~ "Module63"

      assert Plug.Conn.get_resp_header(conn, "content-type") == ["text/html; charset=utf-8"]
    end

    test "renders the error page for the status the page's init/3 set" do
      conn = request_page(Module64, "/hologram-test-fixtures-controller-module64/404")

      assert conn.halted
      assert conn.state == :sent
      assert conn.status == 404
      assert normalize_newlines(conn.resp_body) =~ "ErrorPage1\nstatus = 404"

      # The boot data names the requested page, so only the rendered body is checked.
      [_head, body] = String.split(conn.resp_body, "<body>")
      refute body =~ "Module64"
    end

    test "renders the error page for any status when no other one names the status" do
      conn = request_page(Module63, "/hologram-test-fixtures-controller-module63/500")

      assert conn.status == 500
      assert conn.resp_body == "ErrorPage2, status = 500"
    end

    test "renders the error page for the first and the last error status" do
      conn_1 = request_page(Module63, "/hologram-test-fixtures-controller-module63/400")

      assert conn_1.status == 400
      assert conn_1.resp_body == "ErrorPage2, status = 400"

      conn_2 = request_page(Module63, "/hologram-test-fixtures-controller-module63/599")

      assert conn_2.status == 599
      assert conn_2.resp_body == "ErrorPage2, status = 599"
    end

    test "renders the error page for an error status set along with a redirect's location" do
      conn = request_page(Module66, "/hologram-test-fixtures-controller-module66")

      assert conn.status == 403
      assert normalize_newlines(conn.resp_body) =~ "ErrorPage1\nstatus = 403"
      assert Plug.Conn.get_resp_header(conn, "location") == [Module4.__route__()]
    end

    test "passes the status to the error page's template, init/3 and middleware" do
      conn = request_page(Module63, "/hologram-test-fixtures-controller-module63/404")

      assert normalize_newlines(conn.resp_body) =~ "\nstatus = 404\n"
      assert normalize_newlines(conn.resp_body) =~ "\ninit_status = 404\n"
      assert normalize_newlines(conn.resp_body) =~ "\nmiddleware_status = 404\n"
    end

    test "gives the error page's run a server struct with no status" do
      conn = request_page(Module63, "/hologram-test-fixtures-controller-module63/404")

      assert conn.resp_body =~ "server_status = {nil, nil}"
    end

    test "gives the error page's run the requested path" do
      conn = request_page(Module63, "/hologram-test-fixtures-controller-module63/404")

      assert conn.resp_body =~ "path = /hologram-test-fixtures-controller-module63/404"
    end

    test "runs the requested page's middleware once" do
      request_page(Module63, "/hologram-test-fixtures-controller-module63/404")

      assert_received :module_63_middleware_run
      refute_received :module_63_middleware_run
    end

    test "carries the error page in the boot data" do
      ETS.put(ChunkRegistryStub.ets_table_name(), {:page, ErrorPage1}, ["DDDDDDDD"])

      conn = request_page(Module63, "/hologram-test-fixtures-controller-module63/404")

      assert boot_data_term(conn.resp_body, "pageModule") == ErrorPage1
      assert boot_data_term(conn.resp_body, "pageParams") == %{status: 404}

      assert %{"chunks" => ["DDDDDDDD"], "pageDigest" => page_digest} =
               boot_data(conn.resp_body)

      assert page_digest == "digest-#{ErrorPage1}"
    end

    test "carries the requested page in the boot data, apart from the error page" do
      conn = request_page(Module67, "/hologram-test-fixtures-controller-module67/abc")

      assert boot_data_term(conn.resp_body, "pageParams") == %{status: 403}

      assert boot_data(conn.resp_body)["requestedPage"] == %{
               "pageModule" => serialized_term(Module67),
               "pageParams" => serialized_term(%{my_param: "abc"})
             }
    end

    test "carries no requested page in the boot data of a page that is not an error page" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module5, :dummy_module_5_digest)

      conn = request_page(Module5, "/hologram-test-fixtures-controller-module5")

      assert %{"pageModule" => _page_module} = boot_data = boot_data(conn.resp_body)
      refute Map.has_key?(boot_data, "requestedPage")
    end

    test "carries no exception's text in the boot data of an error page shown for a response" do
      conn = request_page(Module63, "/hologram-test-fixtures-controller-module63/404")

      assert %{"requestedPage" => _requested_page} = boot_data = boot_data(conn.resp_body)
      refute Map.has_key?(boot_data, "serverError")
    end

    test "carries no exception's text in the boot data of a page that is not an error page" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module5, :dummy_module_5_digest)

      conn = request_page(Module5, "/hologram-test-fixtures-controller-module5")

      assert %{"pageModule" => _page_module} = boot_data = boot_data(conn.resp_body)
      refute Map.has_key?(boot_data, "serverError")
    end

    test "in dev, tells live reload the tab rendered the error page" do
      put_hologram_env("dev")
      start_live_reload()

      conn = request_page(Module63, "/hologram-test-fixtures-controller-module63/404")

      instance_id = extract_instance_id(conn.resp_body)
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      assert LiveReload.open_pages() == %{instance_id => ErrorPage1}
    end

    test "in dev, tells live reload the page the error page was rendered in place of" do
      put_hologram_env("dev")
      pid = start_live_reload()

      conn = request_page(Module63, "/hologram-test-fixtures-controller-module63/404")

      instance_id = extract_instance_id(conn.resp_body)

      assert :sys.get_state(pid).open_page_versions == %{
               instance_id => %{ErrorPage1 => 0, Module63 => 0}
             }
    end

    test "in dev, renders an error page whose bundle a live reload is building once it is built" do
      put_hologram_env("dev")
      pid = start_live_reload()

      pass_ref = start_pass(pid, [ErrorPage1])

      request =
        Task.async(fn ->
          request_page(Module63, "/hologram-test-fixtures-controller-module63/404")
        end)

      wait_until(fn -> Map.has_key?(:sys.get_state(pid).waiters, ErrorPage1) end)
      assert Task.yield(request, 50) == nil

      # The pass ends, which answers the requests still waiting.
      send(pid, {pass_ref, :ok})

      conn = Task.await(request)

      assert conn.status == 404
      assert conn.resp_body =~ "ErrorPage1"
    end

    test "in dev, renders the error page a live reload moved the status to while it built the one before" do
      put_hologram_env("dev")
      pid = start_live_reload()
      pass_ref = start_pass(pid, [ErrorPage1])

      request =
        Task.async(fn ->
          request_page(Module63, "/hologram-test-fixtures-controller-module63/404")
        end)

      wait_until(fn -> Map.has_key?(:sys.get_state(pid).waiters, ErrorPage1) end)

      stub_page_module_resolver([], %{404 => ErrorPage2})
      send(pid, {pass_ref, :ok})

      assert %Plug.Conn{resp_body: "ErrorPage2, status = 404", status: 404} = Task.await(request)
    end

    test "in dev, answers with the notice document when the database falls behind during the error page's bundle wait" do
      put_hologram_env("dev")
      on_exit(fn -> :persistent_term.erase({Dev, :status}) end)

      pid = start_live_reload()
      pass_ref = start_pass(pid, [ErrorPage1])

      request =
        Task.async(fn ->
          request_page(Module63, "/hologram-test-fixtures-controller-module63/404")
        end)

      wait_until(fn -> Map.has_key?(:sys.get_state(pid).waiters, ErrorPage1) end)

      # The pass leaves the dev database out of step with the code.
      :persistent_term.put({Dev, :status}, :mismatch)
      send(pid, {pass_ref, :ok})

      conn = Task.await(request)

      assert conn.status == 503
      assert conn.resp_body =~ ~s(id="hologram-database-notice")
      refute conn.resp_body =~ "ErrorPage1"
    end

    test "in dev, waits for the bundle of the error page a live reload moved the status to" do
      put_hologram_env("dev")
      pid = start_live_reload()
      pass_ref = start_pass(pid, [ErrorPage1, ErrorPage2])

      request =
        Task.async(fn ->
          request_page(Module63, "/hologram-test-fixtures-controller-module63/404")
        end)

      wait_until(fn -> Map.has_key?(:sys.get_state(pid).waiters, ErrorPage1) end)

      # The pass builds the first error page, which answers the request.
      stub_page_module_resolver([], %{404 => ErrorPage2})
      release_waiters(pid, ErrorPage1)

      wait_until(fn -> Map.has_key?(:sys.get_state(pid).waiters, ErrorPage2) end)
      assert Task.yield(request, 50) == nil

      send(pid, {pass_ref, :ok})

      assert %Plug.Conn{resp_body: "ErrorPage2, status = 404", status: 404} = Task.await(request)
    end

    test "in dev, sends the response as it stands when a live reload left no error page for its status" do
      put_hologram_env("dev")
      pid = start_live_reload()
      pass_ref = start_pass(pid, [ErrorPage1])

      request =
        Task.async(fn ->
          request_page(Module63, "/hologram-test-fixtures-controller-module63/404")
        end)

      wait_until(fn -> Map.has_key?(:sys.get_state(pid).waiters, ErrorPage1) end)

      stub_page_module_resolver([])
      send(pid, {pass_ref, :ok})

      assert %Plug.Conn{resp_body: "", status: 404} = Task.await(request)
    end

    test "sends the response as it stands when it has a body" do
      conn = request_page(Module55, "/hologram-test-fixtures-controller-module55")

      assert conn.status == 403
      assert conn.resp_body == "denied,by,init"
    end

    test "sends the response as it stands when its body is empty" do
      conn = request_page(Module65, "/hologram-test-fixtures-controller-module65")

      assert conn.status == 403
      assert conn.resp_body == ""
    end

    test "sends the response as it stands when there is no error page for its status" do
      stub_page_module_resolver([], %{404 => ErrorPage1})

      conn = request_page(Module63, "/hologram-test-fixtures-controller-module63/403")

      assert conn.status == 403
      assert conn.resp_body == ""
    end

    test "sends the response as it stands when its status is a success" do
      conn = request_page(Module63, "/hologram-test-fixtures-controller-module63/204")

      assert conn.status == 204
      assert conn.resp_body == ""
    end

    test "sends the response as it stands when its status is a redirect" do
      conn = request_page(Module31, "/hologram-test-fixtures-controller-module31")

      assert conn.status == 302
      assert conn.resp_body == ""
      assert Plug.Conn.get_resp_header(conn, "location") == [Module4.__route__()]
    end

    test "raises when the error page's middleware sets a status" do
      stub_page_module_resolver([], %{403 => ErrorPage3})

      expected_msg =
        "error page Hologram.ControllerTest.ErrorPage3 set the response status to 401, but it's shown for a response that already has the status 403. Render what the error page should show, or have the requested page's middleware or init/3 end the request with put_redirect or with a body (put_response_body), which is sent without an error page."

      assert_error Hologram.MisuseError, expected_msg, fn ->
        request_page(Module63, "/hologram-test-fixtures-controller-module63/403")
      end
    end

    test "raises when the error page's init/3 redirects" do
      stub_page_module_resolver([], %{403 => ErrorPage4})

      expected_msg =
        "error page Hologram.ControllerTest.ErrorPage4 set the response status to 302, but it's shown for a response that already has the status 403. Render what the error page should show, or have the requested page's middleware or init/3 end the request with put_redirect or with a body (put_response_body), which is sent without an error page."

      assert_error Hologram.MisuseError, expected_msg, fn ->
        request_page(Module63, "/hologram-test-fixtures-controller-module63/403")
      end
    end
  end

  describe "handle_initial_page_request/2 exceptions" do
    setup :setup_exception_pages

    test "shows the error page for an exception raised in the page's middleware, then raises it again" do
      error =
        assert_raise WrapperError, fn ->
          request_page(Module70, "/hologram-test-fixtures-controller-module70/abc")
        end

      assert %WrapperError{
               conn: %Plug.Conn{halted: true, state: :sent, status: 500},
               kind: :error,
               reason: %RuntimeError{message: "expected middleware error"}
             } = error

      assert_received {_ref, {500, _headers, body}}
      assert body =~ "ErrorPage7, status = 500"
    end

    test "in dev, answers an exception with the notice document when the database falls behind during the error page's bundle wait" do
      put_hologram_env("dev")
      on_exit(fn -> :persistent_term.erase({Dev, :status}) end)

      pid = start_live_reload()
      pass_ref = start_pass(pid, [ErrorPage7])

      request =
        Task.async(fn ->
          assert_raise WrapperError, fn ->
            request_page(Module70, "/hologram-test-fixtures-controller-module70/abc")
          end
        end)

      wait_until(fn -> Map.has_key?(:sys.get_state(pid).waiters, ErrorPage7) end)

      # The pass leaves the dev database out of step with the code.
      :persistent_term.put({Dev, :status}, :mismatch)
      send(pid, {pass_ref, :ok})

      assert %WrapperError{
               conn: %Plug.Conn{halted: true, state: :sent, status: 503} = conn,
               reason: %RuntimeError{message: "expected middleware error"}
             } = Task.await(request)

      assert conn.resp_body =~ ~s(id="hologram-database-notice")
      refute conn.resp_body =~ "ErrorPage7"
    end

    test "shows the error page for an exception raised in the page's init/3, then raises it again" do
      error =
        assert_raise WrapperError, fn ->
          request_page(Module71, "/hologram-test-fixtures-controller-module71")
        end

      assert %WrapperError{
               conn: %Plug.Conn{halted: true, state: :sent, status: 500},
               kind: :error,
               reason: %RuntimeError{message: "expected init error"}
             } = error

      assert_received {_ref, {500, _headers, body}}
      assert body =~ "ErrorPage7, status = 500"
    end

    test "shows the error page for an exception raised in the page's template, then raises it again" do
      error =
        assert_raise WrapperError, fn ->
          request_page(Module72, "/hologram-test-fixtures-controller-module72")
        end

      assert %WrapperError{
               conn: %Plug.Conn{halted: true, state: :sent, status: 500},
               kind: :error,
               reason: %RuntimeError{message: "expected template error"}
             } = error

      assert_received {_ref, {500, _headers, body}}
      assert body =~ "ErrorPage7, status = 500"
    end

    test "shows the error page for an exception raised in the layout, then raises it again" do
      error =
        assert_raise WrapperError, fn ->
          request_page(Module74, "/hologram-test-fixtures-controller-module74")
        end

      assert %WrapperError{
               conn: %Plug.Conn{halted: true, state: :sent, status: 500},
               kind: :error,
               reason: %RuntimeError{message: "expected layout error"}
             } = error

      assert_received {_ref, {500, _headers, body}}
      assert body =~ "ErrorPage7, status = 500"
    end

    test "shows the error page for an exception raised in a component, then raises it again" do
      error =
        assert_raise WrapperError, fn ->
          request_page(Module76, "/hologram-test-fixtures-controller-module76")
        end

      assert %WrapperError{
               conn: %Plug.Conn{halted: true, state: :sent, status: 500},
               kind: :error,
               reason: %RuntimeError{message: "expected component error"}
             } = error

      assert_received {_ref, {500, _headers, body}}
      assert body =~ "ErrorPage7, status = 500"
    end

    test "shows the error page for an exception raised by the checks that follow the render" do
      error =
        assert_raise WrapperError, fn ->
          request_page(Module42, "/hologram-test-fixtures-controller-module42")
        end

      assert %WrapperError{reason: %RuntimeError{message: message}} = error
      assert message =~ "Response header content-type was set to \"text/csv\""

      assert_received {_ref, {500, _headers, body}}
      assert body =~ "ErrorPage7, status = 500"
    end

    test "shows the error page for state that can't be serialized into the boot data" do
      error =
        assert_raise WrapperError, fn ->
          request_page(Module89, "/hologram-test-fixtures-controller-module89")
        end

      assert %WrapperError{
               conn: %Plug.Conn{halted: true, state: :sent, status: 500},
               kind: :error,
               reason: %ArgumentError{
                 message: "term contains a function that is not a named function capture"
               }
             } = error

      assert_received {_ref, {500, _headers, body}}
      assert body =~ "ErrorPage7, status = 500"
    end

    test "shows the error page for a throw, then throws again" do
      assert catch_throw(request_page(Module77, "/hologram-test-fixtures-controller-module77")) ==
               :expected_throw

      assert_received {_ref, {500, _headers, body}}
      assert body =~ "ErrorPage7, status = 500"
    end

    test "shows the error page for an exit, then exits again" do
      assert catch_exit(request_page(Module78, "/hologram-test-fixtures-controller-module78")) ==
               :expected_exit

      assert_received {_ref, {500, _headers, body}}
      assert body =~ "ErrorPage7, status = 500"
    end

    test "shows the error page for any status when no other one names 500" do
      stub_page_module_resolver([], %{404 => ErrorPage1, :any => ErrorPage2})

      assert_raise WrapperError, fn ->
        request_page(Module72, "/hologram-test-fixtures-controller-module72")
      end

      assert_received {_ref, {500, _headers, body}}
      assert body == "ErrorPage2, status = 500"
    end

    test "shows the error page for 500 when the exception declares another status" do
      capture_log(fn ->
        error =
          assert_raise WrapperError, fn ->
            request_page(Module80, "/hologram-test-fixtures-controller-module80")
          end

        assert %WrapperError{reason: %Module79{plug_status: 404}} = error
      end)

      assert_received {_ref, {500, _headers, body}}
      assert body =~ "ErrorPage7, status = 500"
    end

    test "logs an exception that declares a status other than a 5xx" do
      {log, %WrapperError{reason: reason, stack: stacktrace}} =
        capture_exception_log(fn ->
          request_page(Module80, "/hologram-test-fixtures-controller-module80")
        end)

      assert %Module79{} = reason
      assert log == exception_log(reason, stacktrace)
    end

    test "logs an exception whose declared status is a name" do
      {log, %WrapperError{reason: reason, stack: stacktrace}} =
        capture_exception_log(fn ->
          request_page(Module88, "/hologram-test-fixtures-controller-module88")
        end)

      assert %Module87{} = reason
      assert log == exception_log(reason, stacktrace)
    end

    test "logs an exception whose declared status is not valid, then raises it again" do
      {log, %WrapperError{reason: reason, stack: stacktrace}} =
        capture_exception_log(fn ->
          request_page(Module83, "/hologram-test-fixtures-controller-module83")
        end)

      assert %Module82{} = reason
      assert log == exception_log(reason, stacktrace)
    end

    test "logs an exception whose declared status can't be read, then raises it again" do
      {log, %WrapperError{reason: reason, stack: stacktrace}} =
        capture_exception_log(fn ->
          request_page(Module99, "/hologram-test-fixtures-controller-module99")
        end)

      assert %Module98{} = reason
      assert log == exception_log(reason, stacktrace)
    end

    test "logs the original exception when the one raised wraps it already" do
      {log, %WrapperError{reason: reason, stack: stacktrace}} =
        capture_exception_log(fn ->
          request_page(Module84, "/hologram-test-fixtures-controller-module84")
        end)

      assert %Module79{} = reason
      assert log == exception_log(reason, stacktrace)
    end

    test "leaves an exception that declares no status to the web server's log" do
      log =
        capture_log(fn ->
          assert_raise WrapperError, fn ->
            request_page(Module72, "/hologram-test-fixtures-controller-module72")
          end
        end)

      assert log == ""
    end

    test "leaves an exception that declares a 5xx to the web server's log" do
      log =
        capture_log(fn ->
          assert_raise WrapperError, fn ->
            request_page(Module86, "/hologram-test-fixtures-controller-module86")
          end
        end)

      assert log == ""
    end

    test "carries the requested page with its params, apart from the error page" do
      assert_raise WrapperError, fn ->
        request_page(Module70, "/hologram-test-fixtures-controller-module70/abc")
      end

      assert_received {_ref, {500, _headers, body}}
      page_data = boot_data(body)

      assert page_data["pageParams"] == serialized_term(%{status: 500})

      assert page_data["requestedPage"] == %{
               "pageModule" => serialized_term(Module70),
               "pageParams" => serialized_term(%{my_param: "abc"})
             }
    end

    test "carries the exception's text in the boot data" do
      %WrapperError{reason: reason, stack: stacktrace} =
        assert_raise WrapperError, fn ->
          request_page(Module72, "/hologram-test-fixtures-controller-module72")
        end

      assert_received {_ref, {500, _headers, body}}
      server_error = boot_data(body)["serverError"]

      assert hd(server_error) == [
               %{"tone" => "banner", "text" => "** (RuntimeError) expected template error"}
             ]

      assert server_error == server_error(:error, reason, stacktrace)
    end

    test "carries the text of the original exception when the one raised wraps it already" do
      {_log, %WrapperError{reason: reason, stack: stacktrace}} =
        capture_exception_log(fn ->
          request_page(Module84, "/hologram-test-fixtures-controller-module84")
        end)

      assert_received {_ref, {500, _headers, body}}
      server_error = boot_data(body)["serverError"]

      assert hd(server_error) == [
               %{
                 "tone" => "banner",
                 "text" =>
                   "** (Hologram.Test.Fixtures.Controller.Module79) expected not found error"
               }
             ]

      assert server_error == server_error(:error, reason, stacktrace)
    end

    test "carries the text of a throw in the boot data" do
      catch_throw(request_page(Module77, "/hologram-test-fixtures-controller-module77"))

      assert_received {_ref, {500, _headers, body}}

      assert [[banner], [_frame_segment | _frame_segments] | _frames] =
               boot_data(body)["serverError"]

      assert banner == %{"tone" => "banner", "text" => "** (throw) :expected_throw"}
    end

    test "carries the text of an exit in the boot data" do
      catch_exit(request_page(Module78, "/hologram-test-fixtures-controller-module78"))

      assert_received {_ref, {500, _headers, body}}

      assert [[banner], [_frame_segment | _frame_segments] | _frames] =
               boot_data(body)["serverError"]

      assert banner == %{"tone" => "banner", "text" => "** (exit) :expected_exit"}
    end

    test "carries the text of an exception whose message holds a closing script tag" do
      assert_raise WrapperError, fn ->
        request_page(Module91, "/hologram-test-fixtures-controller-module91")
      end

      assert_received {_ref, {500, _headers, body}}

      assert [first_line | _frames] = boot_data(body)["serverError"]

      assert first_line == [
               %{
                 "tone" => "banner",
                 "text" => "** (RuntimeError) expected </script><script>alert(1)</script> error"
               }
             ]
    end

    test "carries the text of an exception whose message isn't valid UTF-8" do
      assert_raise WrapperError, fn ->
        request_page(Module92, "/hologram-test-fixtures-controller-module92")
      end

      assert_received {_ref, {500, _headers, body}}

      assert [first_line | _frames] = boot_data(body)["serverError"]

      assert first_line == [
               %{"tone" => "banner", "text" => "** (RuntimeError) expected invalid � error"}
             ]
    end

    test "shows the error page without the exception's text when the text can't be read" do
      # Not assert_raise, which reads the message itself.
      error = catch_error(request_page(Module94, "/hologram-test-fixtures-controller-module94"))

      assert %WrapperError{reason: %Module93{}} = error

      assert_received {_ref, {500, _headers, body}}
      page_data = boot_data(body)

      assert page_data["pageModule"] == serialized_term(ErrorPage7)
      refute Map.has_key?(page_data, "serverError")
    end

    test "carries no exception's text when the client shows no errors in the page" do
      put_hologram_config(:client_error_overlay, false)

      assert_raise WrapperError, fn ->
        request_page(Module72, "/hologram-test-fixtures-controller-module72")
      end

      assert_received {_ref, {500, _headers, body}}
      page_data = boot_data(body)

      refute Map.has_key?(page_data, "serverError")
      refute body =~ "expected template error"
    end

    test "carries no exception's text in production, even when the client shows errors in the page" do
      put_hologram_config(:client_error_overlay, true)
      put_hologram_env("prod")

      assert_raise WrapperError, fn ->
        request_page(Module72, "/hologram-test-fixtures-controller-module72")
      end

      assert_received {_ref, {500, _headers, body}}
      page_data = boot_data(body)

      refute Map.has_key?(page_data, "serverError")
      refute body =~ "expected template error"
    end

    test "keeps the exception's text out of the error page's params, state and markup" do
      assert_raise WrapperError, fn ->
        request_page(Module72, "/hologram-test-fixtures-controller-module72")
      end

      assert_received {_ref, {500, _headers, body}}
      page_data = boot_data(body)

      assert page_data["pageParams"] == serialized_term(%{status: 500})

      component_registry =
        page_data["componentRegistry"]
        |> Jason.encode!()
        |> Deserializer.deserialize()

      assert component_registry["page"].struct.state == %{}
      refute inspect(component_registry) =~ "expected template error"

      [_head, markup] = String.split(body, "<body>")
      refute markup =~ "expected template error"
    end

    test "gives the error page's run nothing the failed run put on the server struct" do
      assert_raise WrapperError, fn ->
        request_page(Module81, "/hologram-test-fixtures-controller-module81", %{
          hologram_user_id: 5
        })
      end

      assert_received {:error_page_7_middleware_run, server}

      assert server.cookies == %{}
      assert server.next_action == nil
      assert server.params == %{status: 500}
      assert server.response_headers == %{}
      refute Map.has_key?(server.session, "my_session_key")
      assert server.stash == %{}
      assert server.status == nil
      assert server.subscriptions == []
      assert server.user_id == 5
      assert server.__meta__ == %Server{}.__meta__
    end

    test "applies nothing the failed run put on the server struct to the response" do
      error =
        assert_raise WrapperError, fn ->
          request_page(Module81, "/hologram-test-fixtures-controller-module81", %{
            hologram_user_id: 5
          })
        end

      refute Map.has_key?(error.conn.resp_cookies, "my_cookie_name")
      assert Plug.Conn.get_resp_header(error.conn, "x-my-header") == []
      assert Plug.Conn.get_session(error.conn, "my_session_key") == nil
      assert Plug.Conn.get_session(error.conn, :hologram_user_id) == 5
    end

    test "fires no broadcast, subscription or identity change of the failed run" do
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      instance_id = subscribe_to_identity_channel(:instance)

      Enum.each(
        [
          Realtime.instance_announce_topic(instance_id),
          Realtime.session_announce_topic(session_id)
        ],
        &Phoenix.PubSub.subscribe(Hologram.PubSub, &1)
      )

      assert_raise WrapperError, fn ->
        render_page_with_instance(Module81, instance_id, [], %{hologram_session_id: session_id})
      end

      assert_receive {:replace_subscriptions, [], nil}
      refute_receive {:replace_subscriptions, _new_sub_keys, _authorizing_user_id}
      refute_received {:broadcast_action, _channel, _action_name, _params, _excluded_identities}
      refute_received {:identity_changed, _session_id, _user_id, _identity_tag}
    end

    test "fires no broadcast or identity change of a run whose response can't be built" do
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      instance_id = subscribe_to_identity_channel(:instance)
      Phoenix.PubSub.subscribe(Hologram.PubSub, Realtime.session_announce_topic(session_id))

      assert_raise WrapperError, fn ->
        render_page_with_instance(Module89, instance_id, [], %{hologram_session_id: session_id})
      end

      refute_receive {:broadcast_action, _channel, _action_name, _params, _excluded_identities}
      refute_received {:identity_changed, _session_id, _user_id, _identity_tag}
    end

    test "leaves no subscription of a run whose response can't be built" do
      :ok = SubscriptionRegistry.register_connection("test-instance-id", self())

      topic = Realtime.instance_announce_topic("test-instance-id")
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      assert_raise WrapperError, fn ->
        render_page_with_instance(Module89, "test-instance-id")
      end

      assert apply_subscription_replacements("test-instance-id") == [[]]
      assert SubscriptionRegistry.bindings_of("test-instance-id") == %{}

      assert_received {_ref, {500, _headers, body}}
      assert boot_data_term(body, "subReceiptAdds") == []
    end

    test "sends nothing and raises the exception as it is when there is no error page for 500" do
      stub_page_module_resolver([], %{404 => ErrorPage1})

      assert_error RuntimeError, "expected template error", fn ->
        request_page(Module72, "/hologram-test-fixtures-controller-module72")
      end

      refute_received {:plug_conn, :sent}
    end

    test "logs the exception the error page raises in init/3, sends nothing and raises the original one" do
      stub_page_module_resolver([], %{500 => ErrorPage8})

      log =
        capture_log(@exception_log_opts, fn ->
          assert_error RuntimeError, "expected template error", fn ->
            request_page(Module72, "/hologram-test-fixtures-controller-module72")
          end
        end)

      assert String.starts_with?(
               log,
               "error: Hologram.ControllerTest.ErrorPage8 raised while rendering the error page for an exception:\n\n** (RuntimeError) expected error page init error\n"
             )

      assert log =~ "\n{%RuntimeError{message: \"expected error page init error\"}, [{"
      refute_received {:plug_conn, :sent}
    end

    test "logs the exception the error page raises in its template, sends nothing and raises the original one" do
      stub_page_module_resolver([], %{500 => ErrorPage9})

      log =
        capture_log(@exception_log_opts, fn ->
          assert_error RuntimeError, "expected template error", fn ->
            request_page(Module72, "/hologram-test-fixtures-controller-module72")
          end
        end)

      assert String.starts_with?(
               log,
               "error: Hologram.ControllerTest.ErrorPage9 raised while rendering the error page for an exception:\n\n** (RuntimeError) expected error page template error\n"
             )

      assert log =~ "\n{%RuntimeError{message: \"expected error page template error\"}, [{"
      refute_received {:plug_conn, :sent}
    end

    test "logs the exception raised when the error page's response can't be built, sends nothing and raises the original one" do
      stub_page_module_resolver([], %{500 => ErrorPage12})

      log =
        capture_log(@exception_log_opts, fn ->
          assert_error RuntimeError, "expected template error", fn ->
            request_page(Module72, "/hologram-test-fixtures-controller-module72")
          end
        end)

      assert String.starts_with?(
               log,
               "error: Hologram.ControllerTest.ErrorPage12 raised while rendering the error page for an exception:\n\n** (ArgumentError) term contains a function that is not a named function capture\n"
             )

      assert log =~
               "\n{%ArgumentError{message: \"term contains a function that is not a named function capture\"}, [{"

      refute_received {:plug_conn, :sent}
    end

    test "logs what the error page throws, sends nothing and raises the original exception" do
      stub_page_module_resolver([], %{500 => ErrorPage10})

      log =
        capture_log(@exception_log_opts, fn ->
          assert_error RuntimeError, "expected template error", fn ->
            request_page(Module72, "/hologram-test-fixtures-controller-module72")
          end
        end)

      assert String.starts_with?(
               log,
               "error: Hologram.ControllerTest.ErrorPage10 raised while rendering the error page for an exception:\n\n** (throw) :expected_error_page_throw\n"
             )

      assert log =~ "\n{{:nocatch, :expected_error_page_throw}, [{"
      refute_received {:plug_conn, :sent}
    end

    test "logs what the error page exits with, sends nothing and raises the original exception" do
      stub_page_module_resolver([], %{500 => ErrorPage11})

      log =
        capture_log(@exception_log_opts, fn ->
          assert_error RuntimeError, "expected template error", fn ->
            request_page(Module72, "/hologram-test-fixtures-controller-module72")
          end
        end)

      assert String.starts_with?(
               log,
               "error: Hologram.ControllerTest.ErrorPage11 raised while rendering the error page for an exception:\n\n** (exit) :expected_error_page_exit\n"
             )

      assert log =~ "\n{:expected_error_page_exit, [{"
      refute_received {:plug_conn, :sent}
    end

    test "logs the exception the error page lookup raises, sends nothing and raises the original one" do
      stub(PageModuleResolverMock, :persistent_term_key, fn -> raise "expected lookup error" end)

      log =
        capture_log(@exception_log_opts, fn ->
          assert_error RuntimeError, "expected template error", fn ->
            request_page(Module72, "/hologram-test-fixtures-controller-module72")
          end
        end)

      assert String.starts_with?(
               log,
               "error: Looking up the error page for an exception raised:\n\n** (RuntimeError) expected lookup error\n"
             )

      assert log =~ "\n{%RuntimeError{message: \"expected lookup error\"}, [{"
      refute_received {:plug_conn, :sent}
    end

    test "logs the exception raised when the error page is sent, and raises the original one" do
      conn =
        :get
        |> Plug.Test.conn("/hologram-test-fixtures-controller-module72")
        |> Plug.Test.init_test_session(%{})
        |> Plug.Conn.register_before_send(fn _conn -> raise "expected send error" end)

      log =
        capture_log(@exception_log_opts, fn ->
          assert_error RuntimeError, "expected template error", fn ->
            handle_initial_page_request(conn, Module72)
          end
        end)

      assert String.starts_with?(
               log,
               "error: Sending the error page for an exception failed:\n\n** (RuntimeError) expected send error\n"
             )

      assert log =~ "\n{%RuntimeError{message: \"expected send error\"}, [{"
      refute_received {:plug_conn, :sent}
    end

    test "logs an exception whose message can't be read, then raises it again" do
      # Not assert_raise, which reads the message itself.
      {error, log} =
        with_log(@exception_log_opts, fn ->
          catch_error(request_page(Module96, "/hologram-test-fixtures-controller-module96"))
        end)

      assert %WrapperError{reason: %Module95{} = reason, stack: stacktrace} = error

      assert log ==
               "error: ** (error) the message can't be read\n" <>
                 Exception.format_stacktrace(stacktrace) <>
                 "\n#{inspect({reason, stacktrace})}\n"

      assert_received {_ref, {500, _headers, _body}}
    end

    test "logs an error page's exception whose message can't be read, and raises the original one" do
      stub_page_module_resolver([], %{500 => ErrorPage13})

      log =
        capture_log(@exception_log_opts, fn ->
          assert_error RuntimeError, "expected template error", fn ->
            request_page(Module72, "/hologram-test-fixtures-controller-module72")
          end
        end)

      assert String.starts_with?(
               log,
               "error: Hologram.ControllerTest.ErrorPage13 raised while rendering the error page for an exception:\n\n** (error) the message can't be read\n"
             )

      refute log =~ "Looking up the error page"
      refute_received {:plug_conn, :sent}
    end

    test "logs an error page's exception whose stack frame holds an argument that can't be inspected" do
      stub_page_module_resolver([], %{500 => ErrorPage14})

      # Without the crash reason, since format_log/4 would inspect the argument.
      log =
        capture_log([colors: [enabled: false], format: "$message"], fn ->
          assert_error RuntimeError, "expected template error", fn ->
            request_page(Module72, "/hologram-test-fixtures-controller-module72")
          end
        end)

      assert String.starts_with?(
               log,
               "Hologram.ControllerTest.ErrorPage14 raised while rendering the error page for an exception:\n\n** (error) the message can't be read\n"
             )

      assert log =~ "Hologram.Test.Fixtures.Controller.Module97.my_fun/1"
      refute_received {:plug_conn, :sent}
    end

    test "raises the exception of an error page shown for a response, without showing another one" do
      stub_page_module_resolver([], %{500 => ErrorPage7, :any => ErrorPage8})

      log =
        capture_log(fn ->
          assert_error RuntimeError, "expected error page init error", fn ->
            request_page(Module63, "/hologram-test-fixtures-controller-module63/403")
          end
        end)

      assert log == ""
      refute_received {:error_page_7_middleware_run, _server}
      refute_received {:plug_conn, :sent}
    end
  end

  describe "handle_page_request/5" do
    # handle_page_request/5 is exposed as `@doc false` public solely as a test
    # seam: tests can drive a render with a known instance_id without going
    # through the auto-generating handle_initial_page_request/2 wrapper. Its
    # behavior is otherwise covered implicitly through the public wrappers'
    # tests (handle_initial_page_request/2, handle_subsequent_page_request/2).
    # The tests below assert the subscription-wiring and cid-binding slices.

    setup do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module14, :dummy_module_14_digest)
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module15, :dummy_module_15_digest)
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module18, :dummy_module_18_digest)
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module19, :dummy_module_19_digest)
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module20, :dummy_module_20_digest)
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module21, :dummy_module_21_digest)
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module22, :dummy_module_22_digest)
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module26, :dummy_module_26_digest)
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module104, :dummy_module_104_digest)
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module55, :dummy_module_55_digest)
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module56, :dummy_module_56_digest)

      :ok
    end

    test "in dev, tells live reload which page the tab rendered" do
      put_hologram_env("dev")
      start_live_reload()
      :ok = SubscriptionRegistry.register_connection("test-instance-id", self())

      render_page_with_instance(Module14, "test-instance-id")

      assert LiveReload.open_pages() == %{"test-instance-id" => Module14}
    end

    test "outside dev, tells live reload nothing" do
      put_hologram_env("test")
      pid = start_live_reload()
      :ok = SubscriptionRegistry.register_connection("test-instance-id", self())

      render_page_with_instance(Module14, "test-instance-id")

      assert LiveReload.open_pages() == %{}
      assert :sys.get_state(pid).document_versions == %{}
    end

    test "in dev, tells live reload the tab rendered its document on a first page" do
      put_hologram_env("dev")
      pid = start_live_reload()

      render_page_with_instance(Module14, "test-instance-id")

      assert :sys.get_state(pid).document_versions == %{"test-instance-id" => {1, 0}}
    end

    test "in dev, has a tab whose page rendered during a live reload batch sent the reload it missed" do
      put_hologram_env("dev")
      pid = start_live_reload()

      ETS.put(PageDigestRegistryStub.ets_table_name(), Module115, :dummy_module_115_digest)
      pass_ref = start_pass(pid, [])

      Process.put(Module115, fn server ->
        :ok = GenServer.call(LiveReload, {:bundles_built, [:runtime]})

        # The batch reloads the registries from their dumps, which hold no test page.
        ETS.put(PageDigestRegistryStub.ets_table_name(), Module115, :dummy_module_115_digest)
        ETS.put(ChunkRegistryStub.ets_table_name(), {:page, Module115}, [])

        server
      end)

      render_page_with_instance(Module115, "test-instance-id")
      send(pid, {pass_ref, :ok})

      LiveReload.replay_asset_change(self(), "test-instance-id")

      assert_receive {:reload, :all}
    end

    test "in dev, has a tab whose navigation rendered during a live reload batch sent the reload it missed" do
      put_hologram_env("dev")
      pid = start_live_reload()
      pass_ref = start_pass(pid, [])

      request_subscribing_page(fn server ->
        :ok = GenServer.call(LiveReload, {:bundles_built, [Module115]})

        # The batch reloads the registries from their dumps, which hold no test page.
        ETS.put(PageDigestRegistryStub.ets_table_name(), Module115, :dummy_module_115_digest)
        ETS.put(ChunkRegistryStub.ets_table_name(), {:page, Module115}, [])

        server
      end)

      send(pid, {pass_ref, :ok})

      LiveReload.replay_asset_change(self(), "test-instance-id")

      assert_receive {:reload, [Module115]}
    end

    test "in dev, does not tell live reload of a document on a later page" do
      put_hologram_env("dev")
      pid = start_live_reload()

      :get
      |> Plug.Test.conn("/")
      |> Plug.Test.init_test_session(%{})
      |> Plug.Conn.fetch_cookies()
      |> handle_page_request(Module14, %{}, [],
        initial_page?: false,
        instance_id: "test-instance-id",
        csrf_token: @masked_csrf_token
      )

      state = :sys.get_state(pid)

      assert Map.keys(state.open_pages) == ["test-instance-id"]
      assert state.document_versions == %{}
    end

    test "in dev, renders a page whose bundle a live reload is building once it is built" do
      put_hologram_env("dev")
      pid = start_live_reload()

      # A pass is building the page: pending, with a pass running, so the request waits rather
      # than starting one.
      pass_ref = make_ref()

      :sys.replace_state(pid, fn state ->
        %{
          state
          | pass: %{
              cursor_digest_checked?: false,
              cursor_digest_moved?: false,
              hold: nil,
              ref: pass_ref,
              registries_reloaded?: true
            },
            pending: MapSet.new([Module14])
        }
      end)

      request = Task.async(fn -> render_page_with_instance(Module14, "test-instance-id") end)

      wait_until(fn -> Map.has_key?(:sys.get_state(pid).waiters, Module14) end)
      assert Task.yield(request, 50) == nil

      # The pass ends, which answers the requests still waiting.
      send(pid, {pass_ref, :ok})

      assert %Plug.Conn{status: 200} = Task.await(request)

      # The pass ended and answered the request, rather than live reload going away.
      assert :sys.get_state(pid).pass == nil
    end

    test "skips the render and sends the terminal response when page middleware terminates" do
      conn = render_page_with_instance(Module25, "test-instance-id")

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 403
    end

    test "sends the response headers a terminating middleware set" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module31, :dummy_module_31_digest)

      conn = render_page_with_instance(Module31, "test-instance-id")

      assert conn.status == 302
      assert Plug.Conn.get_resp_header(conn, "x-my-header") == ["my_value"]
      assert Plug.Conn.get_resp_header(conn, "location") == [Module4.__route__()]
    end

    test "sends the terminal response when init/3 sets a status" do
      conn = render_page_with_instance(Module55, "test-instance-id")

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 403
      assert conn.resp_body == "denied,by,init"
    end

    test "runs middleware before the render and passes the enriched server" do
      conn = render_page_with_instance(Module26, "test-instance-id")

      assert String.contains?(conn.resp_body, "marker=injected_by_middleware")
    end

    # The page reads its session user through the query runner, so this one needs the server, and
    # the read asks the query cache whether the build checks permissions on the client.
    @tag :database
    test "runs page middleware as the session user" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module101, :dummy_module_101_digest)

      setup_query_cache(QueryCacheStub, false)
      QueryCache.init(nil)

      conn =
        :get
        |> Plug.Test.conn("/")
        |> Plug.Test.init_test_session(%{
          hologram_user_id: "0345qHnCxCNtMoI98fgkFe"
        })
        |> Plug.Conn.fetch_cookies()
        |> handle_page_request(Module101, %{}, [],
          initial_page?: true,
          instance_id: "test-instance-id",
          csrf_token: @masked_csrf_token,
          replica_id: @replica_id
        )

      assert String.contains?(conn.resp_body, "actor=0345qHnCxCNtMoI98fgkFe")
    end

    test "asks the connection to replace its bindings with the page's accumulated subscriptions" do
      topic = Realtime.instance_announce_topic("test-instance-id")
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      render_page_with_instance(Module14, "test-instance-id")

      assert_receive {:replace_subscriptions, new_sub_keys, nil}

      assert {:room_page, "page"} in new_sub_keys
      assert {:room_layout, "layout"} in new_sub_keys
      assert {:room_component, "my_component"} in new_sub_keys
    end

    test "asks for no replacement when init/3 raises" do
      topic = Realtime.instance_announce_topic("raising-instance-id")
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      assert_raise RuntimeError, "boom", fn ->
        render_page_with_instance(Module15, "raising-instance-id")
      end

      refute_receive {:replace_subscriptions, _new_sub_keys, _authorizing_user_id}
    end

    test "asks for no replacement when init/3 sets a status" do
      topic = Realtime.instance_announce_topic("test-instance-id")
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      render_page_with_instance(Module55, "test-instance-id")

      refute_receive {:replace_subscriptions, _new_sub_keys, _authorizing_user_id}
    end

    test "carries the self-echoes in the boot data" do
      :ok = SubscriptionRegistry.register_connection("test-instance-id", self())

      conn = render_page_with_instance(Module14, "test-instance-id")

      assert boot_data_term(conn.resp_body, "selfEchoes") == []
    end

    test "carries a receipt drop in the boot data for each client-claimed key the new page no longer puts" do
      :ok = SubscriptionRegistry.register_connection("test-instance-id", self())

      # Module14 puts {:room_page, "page"}, {:room_layout, "layout"},
      # {:room_component, "my_component"}. The client claims two stale bindings
      # that aren't in the new set, so transition's drop_keys contains both.
      conn =
        render_page_with_instance(Module14, "test-instance-id", [
          {:room_dropped_a, "page"},
          {:room_dropped_b, "layout"}
        ])

      sub_receipt_drops = boot_data_term(conn.resp_body, "subReceiptDrops")

      assert Enum.sort(sub_receipt_drops) == [
               {:room_dropped_a, "page"},
               {:room_dropped_b, "layout"}
             ]
    end

    test "carries a receipt add in the boot data for each binding put during init/3" do
      :ok = SubscriptionRegistry.register_connection("test-instance-id", self())

      conn = render_page_with_instance(Module14, "test-instance-id")

      channels =
        conn.resp_body
        |> boot_data_term("subReceiptAdds")
        |> Enum.map(fn {channel, cid, _receipt_token} -> {channel, cid} end)
        |> Enum.sort()

      assert channels == [
               {:room_component, "my_component"},
               {:room_layout, "layout"},
               {:room_page, "page"}
             ]
    end

    test "framework sets server.cid to \"page\" during page init/3" do
      conn = render_page_with_instance(Module18, "test-instance-id")

      assert String.contains?(conn.resp_body, "observed_cid=page")
    end

    test "delete_subscription during page init/3 cancels a prior put_subscription before transition" do
      :ok = SubscriptionRegistry.register_connection("test-instance-id", self())

      render_page_with_instance(Module19, "test-instance-id")

      bindings = SubscriptionRegistry.bindings_of("test-instance-id")

      refute Map.has_key?(bindings, {:room_a, "page"})
    end

    test "keeps a shared layout binding in both envelopes across a same-layout navigation" do
      topic = Realtime.instance_announce_topic("test-instance-id")
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      # Page 1 (Module14) - its layout Module16 puts :room_layout.
      render_page_with_instance(Module14, "test-instance-id")

      assert_receive {:replace_subscriptions, first_keys, nil}
      assert {:room_layout, "layout"} in first_keys

      # Page 2 (Module20) reuses that same layout, so the layout's binding is declared
      # again rather than dropped. Asking for it on both sides is what lets the holder
      # skip the zero-crossing - see replace_bindings/6 for that half.
      render_page_with_instance(Module20, "test-instance-id")

      assert_receive {:replace_subscriptions, second_keys, nil}
      assert {:room_layout, "layout"} in second_keys
    end

    test "treats client-claimed keys as advisory so a lying client cannot manufacture subscriptions" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module4, :dummy_module_4_digest)

      topic = Realtime.instance_announce_topic("test-instance-id")
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      # Client claims a fake key that the server never issued. Module4's
      # init/3 puts no subscriptions.
      render_page_with_instance(Module4, "test-instance-id", [
        {:fake_room, "page"}
      ])

      # The fake key never reaches the connection - the declared set comes from init/3
      # only, not from the client's claimed list.
      assert_receive {:replace_subscriptions, [], nil}
    end

    test "broadcasts {:identity_changed, ...} on the pre session's announce topic when init/3 changes identity" do
      :ok = SubscriptionRegistry.register_connection("test-instance-id", self())

      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      topic = Realtime.session_announce_topic(session_id)
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      :get
      |> Plug.Test.conn("/")
      |> Plug.Test.init_test_session(%{hologram_session_id: session_id})
      |> Plug.Conn.fetch_cookies()
      |> handle_page_request(Module21, %{}, [],
        csp_nonce: @csp_nonce,
        csp_nonced_elements: @csp_nonced_elements,
        initial_page?: true,
        instance_id: "test-instance-id",
        csrf_token: @masked_csrf_token,
        replica_id: @replica_id
      )

      assert_receive {:identity_changed, ^session_id, 7, _identity_tag}
    end

    test "announces the tag the page's response names" do
      :ok = SubscriptionRegistry.register_connection("test-instance-id", self())

      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      topic = Realtime.session_announce_topic(session_id)
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      conn =
        :get
        |> Plug.Test.conn("/")
        |> Plug.Test.init_test_session(%{hologram_session_id: session_id})
        |> Plug.Conn.fetch_cookies()
        |> handle_page_request(Module21, %{}, [],
          csp_nonce: @csp_nonce,
          csp_nonced_elements: @csp_nonced_elements,
          initial_page?: true,
          instance_id: "test-instance-id",
          csrf_token: @masked_csrf_token,
          replica_id: @replica_id
        )

      assert_receive {:identity_changed, ^session_id, 7, identity_tag}
      assert Plug.Conn.get_resp_header(conn, "hologram-identity-tag") == [identity_tag]
    end

    test "does not broadcast {:identity_changed, ...} when init/3 leaves identity unchanged" do
      :ok = SubscriptionRegistry.register_connection("test-instance-id", self())

      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      topic = Realtime.session_announce_topic(session_id)
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      :get
      |> Plug.Test.conn("/")
      |> Plug.Test.init_test_session(%{hologram_session_id: session_id})
      |> Plug.Conn.fetch_cookies()
      |> handle_page_request(Module14, %{}, [],
        csp_nonce: @csp_nonce,
        csp_nonced_elements: @csp_nonced_elements,
        initial_page?: true,
        instance_id: "test-instance-id",
        csrf_token: @masked_csrf_token,
        replica_id: @replica_id
      )

      refute_receive {:identity_changed, _session_id, _user_id, _identity_tag}
    end

    test "does not broadcast {:identity_changed, ...} when init/3 changes identity but raises" do
      :ok = SubscriptionRegistry.register_connection("test-instance-id", self())

      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      topic = Realtime.session_announce_topic(session_id)
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      assert_raise RuntimeError, "boom", fn ->
        :get
        |> Plug.Test.conn("/")
        |> Plug.Test.init_test_session(%{hologram_session_id: session_id})
        |> Plug.Conn.fetch_cookies()
        |> handle_page_request(Module22, %{}, [],
          csp_nonce: @csp_nonce,
          csp_nonced_elements: @csp_nonced_elements,
          initial_page?: true,
          instance_id: "test-instance-id",
          csrf_token: @masked_csrf_token,
          replica_id: @replica_id
        )
      end

      refute_receive {:identity_changed, _session_id, _user_id, _identity_tag}
    end

    test "raises Hologram.MisuseError without broadcasting {:identity_changed, ...} when init/3 sets the user id to false directly" do
      :ok = SubscriptionRegistry.register_connection("test-instance-id", self())

      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      topic = Realtime.session_announce_topic(session_id)
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      assert_error Hologram.MisuseError,
                   "User ID must be a UTF-8 string or an integer, but received false",
                   fn ->
                     :get
                     |> Plug.Test.conn("/")
                     |> Plug.Test.init_test_session(%{hologram_session_id: session_id})
                     |> Plug.Conn.fetch_cookies()
                     |> handle_page_request(Module104, %{}, [],
                       csp_nonce: @csp_nonce,
                       csp_nonced_elements: @csp_nonced_elements,
                       initial_page?: true,
                       instance_id: "test-instance-id",
                       csrf_token: @masked_csrf_token,
                       replica_id: @replica_id
                     )
                   end

      refute_receive {:identity_changed, _session_id, _user_id, _identity_tag}
    end

    test "raises Hologram.MisuseError without broadcasting {:identity_changed, ...} when page middleware sets the user id to false directly and terminates" do
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      topic = Realtime.session_announce_topic(session_id)
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      assert_error Hologram.MisuseError,
                   "User ID must be a UTF-8 string or an integer, but received false",
                   fn ->
                     :get
                     |> Plug.Test.conn("/")
                     |> Plug.Test.init_test_session(%{hologram_session_id: session_id})
                     |> Plug.Conn.fetch_cookies()
                     |> handle_page_request(Module106, %{}, [],
                       csp_nonce: @csp_nonce,
                       csp_nonced_elements: @csp_nonced_elements,
                       initial_page?: true,
                       instance_id: "test-instance-id",
                       csrf_token: @masked_csrf_token,
                       replica_id: @replica_id
                     )
                   end

      refute_receive {:identity_changed, _session_id, _user_id, _identity_tag}
    end

    test "broadcasts {:identity_changed, ...} on the pre session's announce topic when init/3 changes identity and sets a status" do
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      topic = Realtime.session_announce_topic(session_id)
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      :get
      |> Plug.Test.conn("/")
      |> Plug.Test.init_test_session(%{hologram_session_id: session_id})
      |> Plug.Conn.fetch_cookies()
      |> handle_page_request(Module56, %{}, [],
        csp_nonce: @csp_nonce,
        csp_nonced_elements: @csp_nonced_elements,
        initial_page?: true,
        instance_id: "test-instance-id",
        csrf_token: @masked_csrf_token
      )

      assert_receive {:identity_changed, ^session_id, 7, _identity_tag}
    end

    test "does not broadcast {:identity_changed, ...} when init/3 sets a status without changing identity" do
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      topic = Realtime.session_announce_topic(session_id)
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      :get
      |> Plug.Test.conn("/")
      |> Plug.Test.init_test_session(%{hologram_session_id: session_id})
      |> Plug.Conn.fetch_cookies()
      |> handle_page_request(Module55, %{}, [],
        csp_nonce: @csp_nonce,
        csp_nonced_elements: @csp_nonced_elements,
        initial_page?: true,
        instance_id: "test-instance-id",
        csrf_token: @masked_csrf_token
      )

      refute_receive {:identity_changed, _session_id, _user_id, _identity_tag}
    end

    test "broadcasts {:identity_changed, ...} on the pre session's announce topic when page middleware changes identity and terminates" do
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      topic = Realtime.session_announce_topic(session_id)
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      :get
      |> Plug.Test.conn("/")
      |> Plug.Test.init_test_session(%{hologram_session_id: session_id})
      |> Plug.Conn.fetch_cookies()
      |> handle_page_request(Module28, %{}, [],
        csp_nonce: @csp_nonce,
        csp_nonced_elements: @csp_nonced_elements,
        initial_page?: true,
        instance_id: "test-instance-id",
        csrf_token: @masked_csrf_token,
        replica_id: @replica_id
      )

      assert_receive {:identity_changed, ^session_id, 7, _identity_tag}
    end

    test "does not broadcast {:identity_changed, ...} when page middleware terminates without changing identity" do
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      topic = Realtime.session_announce_topic(session_id)
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      :get
      |> Plug.Test.conn("/")
      |> Plug.Test.init_test_session(%{hologram_session_id: session_id})
      |> Plug.Conn.fetch_cookies()
      |> handle_page_request(Module25, %{}, [],
        csp_nonce: @csp_nonce,
        csp_nonced_elements: @csp_nonced_elements,
        initial_page?: true,
        instance_id: "test-instance-id",
        csrf_token: @masked_csrf_token,
        replica_id: @replica_id
      )

      refute_receive {:identity_changed, _session_id, _user_id, _identity_tag}
    end

    test "fires broadcasts queued by init/3 that ends the request" do
      instance_id = subscribe_to_identity_channel(:instance)

      conn = render_page_with_instance(Module59, instance_id)

      assert conn.status == 403

      assert_receive {:broadcast_action, {:instance, ^instance_id}, :my_broadcast_action,
                      %{text: "hi"}, [{:broadcast, _id}]}
    end

    test "fires broadcasts queued by page middleware that ends the request" do
      instance_id = subscribe_to_identity_channel(:instance)

      conn = render_page_with_instance(Module60, instance_id)

      assert conn.status == 403

      assert_receive {:broadcast_action, {:instance, ^instance_id}, :terminal_action,
                      %{text: "terminal"}, [{:broadcast, _id}]}
    end

    test "fires broadcasts queued by earlier page middleware when a later one ends the request" do
      instance_id = subscribe_to_identity_channel(:instance)

      conn = render_page_with_instance(Module60, instance_id)

      assert conn.status == 403

      assert_receive {:broadcast_action, {:instance, ^instance_id}, :earlier_action,
                      %{text: "earlier"}, [{:broadcast, _id}]}
    end

    test "does not fire broadcasts when init/3 raises" do
      instance_id = subscribe_to_identity_channel(:instance)

      assert_error RuntimeError, "boom", fn ->
        render_page_with_instance(Module62, instance_id)
      end

      refute_receive {:broadcast_action, _channel, _action_name, _params, _excluded_identities}
    end

    test "persists the changed user_id into the session when init/3 changes identity" do
      :ok = SubscriptionRegistry.register_connection("test-instance-id", self())

      conn =
        :get
        |> Plug.Test.conn("/")
        |> Plug.Test.init_test_session(%{hologram_session_id: "test-session-id"})
        |> Plug.Conn.fetch_cookies()
        |> handle_page_request(Module21, %{}, [],
          csp_nonce: @csp_nonce,
          csp_nonced_elements: @csp_nonced_elements,
          initial_page?: true,
          instance_id: "test-instance-id",
          csrf_token: @masked_csrf_token,
          replica_id: @replica_id
        )

      assert Plug.Conn.get_session(conn, :hologram_user_id) == 7
    end

    test "leaves the session user_id untouched when init/3 does not change identity" do
      :ok = SubscriptionRegistry.register_connection("test-instance-id", self())

      conn =
        :get
        |> Plug.Test.conn("/")
        |> Plug.Test.init_test_session(%{
          hologram_session_id: "test-session-id",
          hologram_user_id: 7
        })
        |> Plug.Conn.fetch_cookies()
        |> handle_page_request(Module14, %{}, [],
          csp_nonce: @csp_nonce,
          csp_nonced_elements: @csp_nonced_elements,
          initial_page?: true,
          instance_id: "test-instance-id",
          csrf_token: @masked_csrf_token,
          replica_id: @replica_id
        )

      assert Plug.Conn.get_session(conn, :hologram_user_id) == 7
    end
  end

  describe "handle_page_request/5 error pages" do
    setup do
      Enum.each([ErrorPage3, ErrorPage5, ErrorPage6], fn error_page ->
        ETS.put(ChunkRegistryStub.ets_table_name(), {:page, error_page}, [])
        ETS.put(PageDigestRegistryStub.ets_table_name(), error_page, "digest-#{error_page}")
      end)

      stub_page_module_resolver([], %{403 => ErrorPage5})
    end

    test "gives the error page's run what the requested page's run left on the server struct" do
      request_page(Module67, "/hologram-test-fixtures-controller-module67/abc")

      assert_received {:error_page_5_middleware_run, server}

      assert server.cookies == %{"my_cookie_name" => 123}
      assert server.response_headers == %{"x-my-header" => "my_value"}
      assert server.session["my_session_key"] == 456
      assert server.stash == %{my_stash_key: "my_stash_value"}
      assert server.user_id == 7
    end

    test "gives the error page's run the request and the instance of the requested page" do
      request_page(Module67, "/hologram-test-fixtures-controller-module67/abc?my_key=my_value")

      assert_received {:error_page_5_middleware_run, server}

      assert server.host == "www.example.com"
      assert server.method == :get
      assert server.path == "/hologram-test-fixtures-controller-module67/abc"
      assert server.query == %{"my_key" => "my_value"}

      render_page_with_instance(Module67, "test-instance-id")

      assert_received {:error_page_5_middleware_run, %Server{instance_id: "test-instance-id"}}
    end

    test "gives the error page's run nothing of what belonged to the requested page" do
      request_page(Module67, "/hologram-test-fixtures-controller-module67/abc")

      assert_received {:error_page_5_middleware_run, server}

      assert server.next_action == nil
      assert server.params == %{status: 403}
      assert server.subscriptions == []
      assert server.__meta__.subscription_ops == %{}
    end

    test "sets server.cid to \"page\" in the error page's middleware and init/3" do
      request_page(Module67, "/hologram-test-fixtures-controller-module67/abc")

      assert_received {:error_page_5_middleware_run, %Server{cid: "page"}}
      assert_received {:error_page_5_init_run, %Server{cid: "page"}}
    end

    test "applies what the requested page's run put on the server struct" do
      conn = request_page(Module67, "/hologram-test-fixtures-controller-module67/abc")

      assert conn.status == 403
      assert conn.resp_cookies["my_cookie_name"].value == Cookie.encode(123)
      assert Plug.Conn.get_resp_header(conn, "x-my-header") == ["my_value"]
      assert Plug.Conn.get_session(conn, "my_session_key") == 456
      assert Plug.Conn.get_session(conn, :hologram_user_id) == 7
      assert Plug.Conn.get_resp_header(conn, "cache-control") == ["no-store"]

      assert Plug.Conn.get_resp_header(conn, "hologram-identity-tag") == [
               Session.identity_tag(conn)
             ]
    end

    test "drops the headers that describe the body the requested page meant to send" do
      conn = request_page(Module68, "/hologram-test-fixtures-controller-module68")

      assert_received {:error_page_5_middleware_run, server}

      assert server.response_headers == %{
               "cache-control" => "max-age=60",
               "content-language" => "pl",
               "content-security-policy-report-only" => "default-src 'self'",
               "location" => "/my-path",
               "x-my-header" => "my_value"
             }

      assert Plug.Conn.get_resp_header(conn, "content-disposition") == []
      assert Plug.Conn.get_resp_header(conn, "content-encoding") == []
      assert Plug.Conn.get_resp_header(conn, "content-language") == ["pl"]
      assert Plug.Conn.get_resp_header(conn, "location") == ["/my-path"]
    end

    test "keeps the content-range header of a 416, which names the size of the requested resource" do
      stub_page_module_resolver([], %{416 => ErrorPage5})

      conn = request_page(Module69, "/hologram-test-fixtures-controller-module69")

      assert_received {:error_page_5_middleware_run, server}

      assert server.response_headers == %{"content-range" => "bytes */123"}

      assert conn.status == 416
      assert Plug.Conn.get_resp_header(conn, "content-range") == ["bytes */123"]
    end

    test "keeps a header the error page's run sets that is dropped from the requested page's run" do
      stub_page_module_resolver([], %{403 => ErrorPage6})

      conn = request_page(Module68, "/hologram-test-fixtures-controller-module68")

      assert Plug.Conn.get_resp_header(conn, "content-disposition") == ["inline"]
    end

    test "applies what the error page's run put over it" do
      stub_page_module_resolver([], %{403 => ErrorPage6})

      conn = request_page(Module67, "/hologram-test-fixtures-controller-module67/abc")

      assert conn.status == 403
      assert conn.resp_cookies["my_cookie_name"].value == Cookie.encode(124)
      assert Plug.Conn.get_resp_header(conn, "x-my-header") == ["my_error_page_value"]
      assert Plug.Conn.get_session(conn, "my_session_key") == 457
      assert Plug.Conn.get_session(conn, :hologram_user_id) == 8
    end

    test "sends the error page with its own content type" do
      conn = request_page(Module67, "/hologram-test-fixtures-controller-module67/abc")

      assert Plug.Conn.get_resp_header(conn, "content-type") == ["text/html; charset=utf-8"]
    end

    test "sends the error page with the configured content security policy and its nonce" do
      conn = request_page(Module67, "/hologram-test-fixtures-controller-module67/abc")

      [_full_match, csp_nonce] =
        Regex.run(~r'globalThis\.Hologram\.cspNonce = "([^"]+)";', conn.resp_body)

      assert Plug.Conn.get_resp_header(conn, "content-security-policy") == [
               "base-uri 'none'; form-action 'self'; frame-ancestors 'self'; object-src 'none'; " <>
                 "script-src 'nonce-#{csp_nonce}' 'strict-dynamic' 'unsafe-inline' https:"
             ]
    end

    test "sends the error page with no content security policy when the policy is off" do
      put_hologram_config(:content_security_policy, false)

      conn = request_page(Module67, "/hologram-test-fixtures-controller-module67/abc")

      assert Plug.Conn.get_resp_header(conn, "content-security-policy") == []
    end

    test "asks the connection to replace its bindings with the error page's subscriptions only" do
      topic = Realtime.instance_announce_topic("test-instance-id")
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      render_page_with_instance(Module67, "test-instance-id")

      assert_receive {:replace_subscriptions, [{:room_error_page, "page"}], 7}
      refute_receive {:replace_subscriptions, _new_sub_keys, _authorizing_user_id}
    end

    test "carries receipt changes of the error page's subscriptions only in the boot data" do
      conn =
        render_page_with_instance(Module67, "test-instance-id", [
          {:room_middleware, "page"},
          {:room_page, "page"}
        ])

      assert [{:room_error_page, "page", _receipt_token}] =
               boot_data_term(conn.resp_body, "subReceiptAdds")

      sub_receipt_drops = boot_data_term(conn.resp_body, "subReceiptDrops")

      assert Enum.sort(sub_receipt_drops) == [
               {:room_middleware, "page"},
               {:room_page, "page"}
             ]
    end

    test "fires the broadcasts of both runs once, in the order they were queued" do
      instance_id = subscribe_to_identity_channel(:instance)

      render_page_with_instance(Module67, instance_id)

      assert {:messages, messages} = Process.info(self(), :messages)

      broadcasts =
        for {:broadcast_action, _channel, _action_name, _params, _excluded_identities} = message <-
              messages,
            do: message

      channel = {:instance, instance_id}

      assert [
               {:broadcast_action, ^channel, :middleware_action, %{text: "middleware"},
                [{:broadcast, _id_1}, ^channel]},
               {:broadcast_action, ^channel, :init_action, %{text: "init"},
                [{:broadcast, _id_2}, ^channel]},
               {:broadcast_action, ^channel, :error_page_action, %{text: "error page"},
                [{:broadcast, _id_3}, ^channel]}
             ] = broadcasts
    end

    test "carries self-echoes of the requested page's broadcasts for the error page's subscriptions" do
      conn = render_page_with_instance(Module67, "test-instance-id")

      assert boot_data_term(conn.resp_body, "selfEchoes") == [
               %Component.Action{
                 name: :echoed_action,
                 params: %{text: "echoed"},
                 target: "page"
               }
             ]
    end

    test "does not fire broadcasts when the error page's run raises" do
      stub_page_module_resolver([], %{403 => ErrorPage3})

      expected_msg =
        "error page Hologram.ControllerTest.ErrorPage3 set the response status to 401, but it's shown for a response that already has the status 403. Render what the error page should show, or have the requested page's middleware or init/3 end the request with put_redirect or with a body (put_response_body), which is sent without an error page."

      instance_id = subscribe_to_identity_channel(:instance)

      assert_error Hologram.MisuseError, expected_msg, fn ->
        render_page_with_instance(Module67, instance_id)
      end

      refute_receive {:broadcast_action, _channel, _action_name, _params, _excluded_identities}
    end

    test "broadcasts {:identity_changed, ...} once when the requested page's run changes identity" do
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      topic = Realtime.session_announce_topic(session_id)
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      request_page(Module67, "/hologram-test-fixtures-controller-module67/abc", %{
        hologram_session_id: session_id
      })

      assert_receive {:identity_changed, ^session_id, 7, _identity_tag}
      refute_receive {:identity_changed, _session_id, _user_id, _identity_tag}
    end

    test "broadcasts {:identity_changed, ...} once, with the final identity, when both runs change it" do
      stub_page_module_resolver([], %{403 => ErrorPage6})

      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      topic = Realtime.session_announce_topic(session_id)
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      request_page(Module67, "/hologram-test-fixtures-controller-module67/abc", %{
        hologram_session_id: session_id
      })

      assert_receive {:identity_changed, ^session_id, 8, _identity_tag}
      refute_receive {:identity_changed, _session_id, _user_id, _identity_tag}
    end

    test "does not broadcast {:identity_changed, ...} when the error page's run raises" do
      stub_page_module_resolver([], %{403 => ErrorPage3})

      expected_msg =
        "error page Hologram.ControllerTest.ErrorPage3 set the response status to 401, but it's shown for a response that already has the status 403. Render what the error page should show, or have the requested page's middleware or init/3 end the request with put_redirect or with a body (put_response_body), which is sent without an error page."

      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      topic = Realtime.session_announce_topic(session_id)
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      assert_error Hologram.MisuseError, expected_msg, fn ->
        request_page(Module67, "/hologram-test-fixtures-controller-module67/abc", %{
          hologram_session_id: session_id
        })
      end

      refute_receive {:identity_changed, _session_id, _user_id, _identity_tag}
    end
  end

  describe "handle_ping_request/1" do
    test "returns pong" do
      conn =
        :get
        |> Plug.Test.conn("/hologram/ping")
        |> handle_ping_request()

      assert conn.halted == true
      assert conn.resp_body == "pong"
      assert conn.state == :sent
      assert conn.status == 200

      assert {"content-type", "text/plain; charset=utf-8"} in conn.resp_headers
    end
  end

  describe "handle_sse_handshake_request/1" do
    setup do
      wait_for_process_cleanup(Handshake)
      start_supervised!(Handshake)

      :ok
    end

    test "accepts the POST and returns a freshly minted handshake_id" do
      conn = post_handshake("test-instance-id", %{hologram_session_id: "test-session-id"})

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 200

      assert {:ok, %{"handshakeId" => handshake_id}} = Jason.decode(conn.resp_body)
      assert {:ok, _info} = UUID.info(handshake_id)
    end

    test "mints an identity for the session when the one it shows belongs to the session" do
      shown = {"shown-id", ReplicaIdentity.issue("shown-id", "test-session-id", nil)}

      conn = post_handshake_wanting_replica(%{hologram_session_id: "test-session-id"}, shown)

      assert %{"replica" => %{"id" => id, "token" => token}} = Jason.decode!(conn.resp_body)
      assert {:ok, _info} = UUID.info(id)
      assert ReplicaIdentity.verify(token, id, "test-session-id", nil) == :ok
      assert ReplicaIdentity.verify(token, id, "another-session", nil) == {:error, :mismatch}
    end

    test "mints an identity for the user when the one it shows belongs to the user" do
      shown = {"shown-id", ReplicaIdentity.issue("shown-id", "test-session-id", "test-user-id")}

      conn =
        post_handshake_wanting_replica(
          %{hologram_session_id: "test-session-id", hologram_user_id: "test-user-id"},
          shown
        )

      assert %{"replica" => %{"id" => id, "token" => token}} = Jason.decode!(conn.resp_body)
      assert ReplicaIdentity.verify(token, id, "another-session", "test-user-id") == :ok
      assert ReplicaIdentity.verify(token, id, "test-session-id", nil) == {:error, :mismatch}

      assert ReplicaIdentity.verify(token, id, "test-session-id", "another-user") ==
               {:error, :mismatch}
    end

    # A page opened before the sign-in holds a session's identity, which goes on working after it.
    test "keeps the new identity with the session when somebody has signed in on it" do
      shown = {"shown-id", ReplicaIdentity.issue("shown-id", "test-session-id", nil)}

      conn =
        post_handshake_wanting_replica(
          %{hologram_session_id: "test-session-id", hologram_user_id: "test-user-id"},
          shown
        )

      assert %{"replica" => %{"id" => id, "token" => token}} = Jason.decode!(conn.resp_body)
      assert ReplicaIdentity.verify(token, id, "test-session-id", nil) == :ok
    end

    # Minted for the session, the writes this tab has queued would be applied as the new user.
    test "refuses a new identity when another user holds the session now" do
      shown = {"shown-id", ReplicaIdentity.issue("shown-id", "test-session-id", "alice")}

      conn =
        post_handshake_wanting_replica(
          %{hologram_session_id: "test-session-id", hologram_user_id: "bob"},
          shown
        )

      response = Jason.decode!(conn.resp_body)

      assert response["replicaRefused"] == true
      refute Map.has_key?(response, "replica")
    end

    test "refuses a new identity for a statement that isn't genuine" do
      conn =
        post_handshake_wanting_replica(
          %{hologram_session_id: "test-session-id"},
          {"shown-id", "not-a-statement"}
        )

      response = Jason.decode!(conn.resp_body)

      assert response["replicaRefused"] == true
      refute Map.has_key?(response, "replica")
    end

    test "mints a different replica identity each time it is asked" do
      session_data = %{hologram_session_id: "test-session-id"}
      shown = {"shown-id", ReplicaIdentity.issue("shown-id", "test-session-id", nil)}

      first = Jason.decode!(post_handshake_wanting_replica(session_data, shown).resp_body)
      second = Jason.decode!(post_handshake_wanting_replica(session_data, shown).resp_body)

      assert first["replica"]["id"] != second["replica"]["id"]
    end

    test "says nothing about an identity unless asked" do
      conn = post_handshake("test-instance-id", %{hologram_session_id: "test-session-id"})

      response = Jason.decode!(conn.resp_body)

      refute Map.has_key?(response, "replica")
      refute Map.has_key?(response, "replicaRefused")
    end

    test "returns the heartbeat interval the stream will use" do
      conn = post_handshake("test-instance-id", %{hologram_session_id: "test-session-id"})

      assert {:ok, %{"heartbeatIntervalMs" => interval_ms}} = Jason.decode(conn.resp_body)
      assert is_integer(interval_ms)
      assert interval_ms > 0
    end

    test "returns the seam's heartbeat interval when the cookie is set" do
      Application.put_env(:hologram, :__sse_test_seams_enabled__, true)
      on_exit(fn -> Application.delete_env(:hologram, :__sse_test_seams_enabled__) end)

      session_data = %{hologram_session_id: "test-session-id"}
      cookies = [{SSE.heartbeat_interval_cookie(), "1000"}]
      conn = post_handshake("test-instance-id", session_data, [], cookies)

      assert {:ok, %{"heartbeatIntervalMs" => 1000}} = Jason.decode(conn.resp_body)
    end

    test "names the identity tag and the user the cookie signs in" do
      session_data = %{
        hologram_identity_stamp: 5,
        hologram_session_id: "test-session-id",
        hologram_user_id: 7
      }

      conn = post_handshake("test-instance-id", session_data)

      expected_tag =
        :post
        |> Plug.Test.conn("/", "")
        |> Plug.Test.init_test_session(session_data)
        |> Session.identity_tag()

      assert {:ok,
              %{
                "actorEntityId" => nil,
                "actorKey" => "i7",
                "identityTag" => ^expected_tag
              }} = Jason.decode(conn.resp_body)

      assert String.starts_with?(expected_tag, "5.")
    end

    test "names a user entity's id as the actor's entity id" do
      user_id = Hologram.Entity.generate_id()

      conn =
        post_handshake("test-instance-id", %{
          hologram_session_id: "test-session-id",
          hologram_user_id: user_id
        })

      assert {:ok, %{"actorEntityId" => ^user_id, "actorKey" => "u" <> _base62}} =
               Jason.decode(conn.resp_body)
    end

    test "names no actor for a visitor" do
      conn = post_handshake("test-instance-id", %{hologram_session_id: "test-session-id"})

      assert {:ok, %{"actorEntityId" => nil, "actorKey" => nil}} =
               Jason.decode(conn.resp_body)
    end

    test "mints a replica pair for the signed-in user" do
      conn =
        post_handshake("test-instance-id", %{
          hologram_session_id: "test-session-id",
          hologram_user_id: 7
        })

      assert {:ok, %{"sessionReplica" => %{"id" => replica_id, "token" => token}}} =
               Jason.decode(conn.resp_body)

      assert {:ok, _info} = UUID.info(replica_id)
      assert ReplicaIdentity.verify(token, replica_id, "other-session-id", 7) == :ok
    end

    test "mints a replica pair for a visitor's session" do
      conn = post_handshake("test-instance-id", %{hologram_session_id: "test-session-id"})

      assert {:ok, %{"sessionReplica" => %{"id" => replica_id, "token" => token}}} =
               Jason.decode(conn.resp_body)

      assert ReplicaIdentity.verify(token, replica_id, "test-session-id", nil) == :ok
      assert ReplicaIdentity.verify(token, replica_id, "other-session-id", nil) != :ok
    end

    test "mints a new replica pair on every handshake" do
      session_data = %{hologram_session_id: "test-session-id"}

      {:ok, %{"sessionReplica" => %{"id" => first_id}}} =
        "test-instance-id"
        |> post_handshake(session_data)
        |> Map.fetch!(:resp_body)
        |> Jason.decode()

      {:ok, %{"sessionReplica" => %{"id" => second_id}}} =
        "test-instance-id"
        |> post_handshake(session_data)
        |> Map.fetch!(:resp_body)
        |> Jason.decode()

      assert first_id != second_id
    end

    test "returns 401 when the session has no Hologram session_id" do
      conn = post_handshake("test-instance-id", %{})

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 401
      assert conn.resp_body == "Unauthorized"
    end

    test "starts a session for a visitor's tab that came with none" do
      conn = post_handshake_with_seal(%{}, seal_of(%{}))

      assert conn.status == 200

      session_id = Session.get_session_id(conn)
      assert {:ok, _info} = UUID.info(session_id)

      assert is_binary(Plug.Conn.get_session(conn, CSRFProtection.session_key()))
      assert Session.get_session(conn) == %{}

      response = Jason.decode!(conn.resp_body)
      %{"id" => replica_id, "token" => token} = response["sessionReplica"]

      assert response["actorKey"] == nil
      assert response["identityTag"] == Session.identity_tag(conn)
      assert response["sessionStarted"] == true
      assert ReplicaIdentity.verify(token, replica_id, session_id, nil) == :ok
      assert ReplicaIdentity.verify(token, replica_id, "other-session-id", nil) != :ok

      assert [{_handshake_id, [], "test-instance-id", ^session_id, nil, _expires_at}] =
               :ets.tab2list(Handshake.ets_table_name())
    end

    test "leaves the next refused write no session to start" do
      handshake_conn =
        "test-instance-id"
        |> handshake_conn_with_seal(seal_of(%{}))
        |> put_cookie_session()
        |> handle_sse_handshake_request()

      assert [_session_cookie] = Plug.Conn.get_resp_header(handshake_conn, "set-cookie")

      {lost_session_token, _unmasked_token} = CSRFProtection.generate_tokens()

      {write_conn, _log} =
        with_log(fn ->
          :post
          |> Plug.Test.conn("/hologram/write", "{}")
          |> Plug.Test.recycle_cookies(handshake_conn)
          |> put_cookie_session()
          |> Plug.Conn.put_req_header("x-csrf-token", lost_session_token)
          |> Plug.Conn.put_req_header("x-hologram-user-seal", seal_of(%{}))
          |> handle_write_request()
        end)

      assert write_conn.status == 403
      assert Plug.Conn.get_resp_header(write_conn, "set-cookie") == []

      assert [masked_token] = Plug.Conn.get_resp_header(write_conn, "hologram-csrf-token")

      assert write_conn
             |> Plug.Conn.get_session(CSRFProtection.session_key())
             |> CSRFProtection.validate_token(masked_token)
    end

    test "returns 401 and starts no session unless the seal is a visitor's with no session entries" do
      seals = [
        nil,
        "my_invalid_seal",
        seal_of(%{hologram_user_id: 7}),
        seal_of(%{"cart" => [1]})
      ]

      for seal <- seals do
        conn = post_handshake_with_seal(%{}, seal)

        assert conn.halted == true
        assert conn.status == 401
        assert conn.resp_body == "Unauthorized"
        assert Plug.Conn.get_session(conn) == %{}
        assert :ets.tab2list(Handshake.ets_table_name()) == []
      end
    end

    test "returns 401 and starts no session when the session holds anything" do
      sessions = [
        %{"cart" => [1]},
        %{"hologram_user_id" => 7},
        %{"_csrf_token" => "my_token"}
      ]

      for session <- sessions, seal <- [seal_of(%{}), seal_of(session)] do
        conn = post_handshake_with_seal(session, seal)

        assert conn.status == 401
        assert Plug.Conn.get_session(conn) == session
      end
    end

    test "starts no session for a visitor's tab when the payload is malformed" do
      conn =
        "test-instance-id"
        |> handshake_conn_with_seal(seal_of(%{}))
        |> Plug.Test.init_test_session(%{})
        |> Map.put(:body_params, %{"_json" => [4, %{"t" => "m", "d" => []}]})
        |> handle_sse_handshake_request()

      assert conn.status == 400
      assert Plug.Conn.get_session(conn) == %{}
    end

    test "starts no session for a visitor's tab without the token of the instance" do
      for token <- wrong_instance_tokens() do
        parsed_json =
          "test-instance-id"
          |> handshake_request_body([])
          |> replace_instance_token(token)

        {conn, _log} =
          with_log(fn ->
            "test-instance-id"
            |> handshake_conn_with_seal(seal_of(%{}))
            |> Plug.Test.init_test_session(%{})
            |> Map.put(:body_params, %{"_json" => parsed_json})
            |> handle_sse_handshake_request()
          end)

        assert conn.status == 403
        assert Plug.Conn.get_session(conn) == %{}
        assert :ets.tab2list(Handshake.ets_table_name()) == []
      end
    end

    test "leaves a session the request came with as it was, whatever the seal" do
      session = %{"hologram_session_id" => "test-session-id", "hologram_user_id" => 7}

      for seal <- [nil, "my_invalid_seal", seal_of(%{}), seal_of(session)] do
        conn = post_handshake_with_seal(session, seal)

        assert conn.status == 200
        assert Plug.Conn.get_session(conn) == session

        assert %{"actorKey" => "i7", "sessionStarted" => false} = Jason.decode!(conn.resp_body)
      end
    end

    test "stashes the handshake with empty bindings under the minted id and the identity tuple" do
      conn =
        post_handshake("test-instance-id", %{
          hologram_session_id: "test-session-id",
          hologram_user_id: "test-user-id"
        })

      {:ok, %{"handshakeId" => handshake_id}} = Jason.decode(conn.resp_body)

      assert [
               {^handshake_id, [], "test-instance-id", "test-session-id", "test-user-id",
                _expires_at}
             ] = :ets.lookup(Handshake.ets_table_name(), handshake_id)
    end

    test "stashes the time the check of the receipts began" do
      # Many receipts, so that checking them takes longer than the clock's millisecond.
      receipt_token = Receipt.issue(:room_a, "page", "test-instance-id", "test-user-id")

      conn =
        post_handshake(
          "test-instance-id",
          %{hologram_session_id: "test-session-id", hologram_user_id: "test-user-id"},
          List.duplicate(receipt_token, 1_000)
        )

      {:ok, %{"handshakeId" => handshake_id}} = Jason.decode(conn.resp_body)
      {:ok, _bindings, _identity, checked_at} = Handshake.redeem(handshake_id, 50)

      # Each receipt is signed again right after its own check.
      [first_refreshed_token] = Regex.run(~r/SFMyNTY\.[^"]+/, conn.resp_body)
      {:ok, %Receipt{created_at: first_checked_at}} = Receipt.verify(first_refreshed_token)

      assert checked_at <= first_checked_at
    end

    test "collects the binding from a receipt with a valid signature" do
      receipt_token = Receipt.issue(:room_a, "page", "test-instance-id", "test-user-id")

      conn =
        post_handshake(
          "test-instance-id",
          %{hologram_session_id: "test-session-id", hologram_user_id: "test-user-id"},
          [receipt_token]
        )

      {:ok, %{"handshakeId" => handshake_id}} = Jason.decode(conn.resp_body)

      assert [
               {^handshake_id, [{{:room_a, "page"}, "test-user-id"}], _instance_id, _session_id,
                _user_id, _expires_at}
             ] = :ets.lookup(Handshake.ets_table_name(), handshake_id)
    end

    test "drops a receipt with a forged signature while keeping a valid one" do
      valid_token = Receipt.issue(:room_a, "page", "test-instance-id", "test-user-id")
      forged_token = "forged-token-not-a-valid-signature"

      conn =
        post_handshake(
          "test-instance-id",
          %{hologram_session_id: "test-session-id", hologram_user_id: "test-user-id"},
          [forged_token, valid_token]
        )

      {:ok, %{"handshakeId" => handshake_id}} = Jason.decode(conn.resp_body)

      assert [
               {^handshake_id, [{{:room_a, "page"}, "test-user-id"}], _instance_id, _session_id,
                _user_id, _expires_at}
             ] = :ets.lookup(Handshake.ets_table_name(), handshake_id)
    end

    test "stashes empty bindings when every receipt has an invalid signature" do
      conn =
        post_handshake(
          "test-instance-id",
          %{hologram_session_id: "test-session-id"},
          ["forged-1", "forged-2"]
        )

      {:ok, %{"handshakeId" => handshake_id}} = Jason.decode(conn.resp_body)

      assert [{^handshake_id, [], _instance_id, _session_id, _user_id, _expires_at}] =
               :ets.lookup(Handshake.ets_table_name(), handshake_id)
    end

    test "drops a receipt whose signed instance_id does not match the request's" do
      receipt_token = Receipt.issue(:room_a, "page", "other-instance-id", "test-user-id")

      conn =
        post_handshake(
          "test-instance-id",
          %{hologram_session_id: "test-session-id", hologram_user_id: "test-user-id"},
          [receipt_token]
        )

      {:ok, %{"handshakeId" => handshake_id}} = Jason.decode(conn.resp_body)

      assert [{^handshake_id, [], _instance_id, _session_id, _user_id, _expires_at}] =
               :ets.lookup(Handshake.ets_table_name(), handshake_id)
    end

    test "accepts an anonymous-signed receipt for an anonymous connection" do
      receipt_token = Receipt.issue(:room_a, "page", "test-instance-id", nil)

      conn =
        post_handshake(
          "test-instance-id",
          %{hologram_session_id: "test-session-id"},
          [receipt_token]
        )

      {:ok, %{"handshakeId" => handshake_id}} = Jason.decode(conn.resp_body)

      assert [
               {^handshake_id, [{{:room_a, "page"}, nil}], _instance_id, _session_id, _user_id,
                _expires_at}
             ] = :ets.lookup(Handshake.ets_table_name(), handshake_id)
    end

    test "accepts an anonymous-signed receipt for an authenticated connection (elevation)" do
      receipt_token = Receipt.issue(:room_a, "page", "test-instance-id", nil)

      conn =
        post_handshake(
          "test-instance-id",
          %{hologram_session_id: "test-session-id", hologram_user_id: "test-user-id"},
          [receipt_token]
        )

      {:ok, %{"handshakeId" => handshake_id}} = Jason.decode(conn.resp_body)

      assert [
               {^handshake_id, [{{:room_a, "page"}, nil}], _instance_id, _session_id, _user_id,
                _expires_at}
             ] = :ets.lookup(Handshake.ets_table_name(), handshake_id)
    end

    test "drops a receipt signed for a different user_id than the connection's" do
      receipt_token = Receipt.issue(:room_a, "page", "test-instance-id", "other-user-id")

      conn =
        post_handshake(
          "test-instance-id",
          %{hologram_session_id: "test-session-id", hologram_user_id: "test-user-id"},
          [receipt_token]
        )

      {:ok, %{"handshakeId" => handshake_id}} = Jason.decode(conn.resp_body)

      assert [{^handshake_id, [], _instance_id, _session_id, _user_id, _expires_at}] =
               :ets.lookup(Handshake.ets_table_name(), handshake_id)
    end

    test "drops a user-signed receipt when the connection is anonymous (de-elevation)" do
      receipt_token = Receipt.issue(:room_a, "page", "test-instance-id", "test-user-id")

      conn =
        post_handshake(
          "test-instance-id",
          %{hologram_session_id: "test-session-id"},
          [receipt_token]
        )

      {:ok, %{"handshakeId" => handshake_id}} = Jason.decode(conn.resp_body)

      assert [{^handshake_id, [], _instance_id, _session_id, _user_id, _expires_at}] =
               :ets.lookup(Handshake.ets_table_name(), handshake_id)
    end

    test "wires refreshedReceipts into the response body" do
      receipt_token = Receipt.issue(:room_a, "page", "test-instance-id", "test-user-id")

      conn =
        post_handshake(
          "test-instance-id",
          %{hologram_session_id: "test-session-id", hologram_user_id: "test-user-id"},
          [receipt_token]
        )

      %{"refreshedReceipts" => refreshed_receipts} = Jason.decode!(conn.resp_body)

      # One receipt: its token is signed, so the channel and the cid are what can be asserted.
      assert [4, %{"t" => "l", "d" => [%{"t" => "t", "d" => ["aroom_a", "spage", _token]}]}] =
               refreshed_receipts
    end

    test "returns 400 when the payload is malformed" do
      "receipts"
      |> malformed_payload_entries("b0#{binary_to_hex("receipt")}")
      |> Enum.each(fn entries ->
        conn =
          :post
          |> conn_with_parsed_json(
            "/hologram/sse/handshake",
            [4, %{"t" => "m", "d" => entries}],
            %{hologram_session_id: "test-session-id"}
          )
          |> handle_sse_handshake_request()

        assert conn.halted == true
        assert conn.status == 400
        assert conn.resp_body == "Bad Request"
      end)
    end

    test "returns 400 and logs the reason when the body can't be decoded" do
      entries = [
        ["ainstance_id", "b0#{binary_to_hex("test-instance-id")}"],
        instance_token_entry("test-instance-id"),
        ["areceipts", %{"t" => "l", "d" => []}]
      ]

      assert_undecodable_body_refused(entries, fn body ->
        :post
        |> conn_with_parsed_json("/hologram/sse/handshake", body, %{
          hologram_session_id: "test-session-id"
        })
        |> handle_sse_handshake_request()
      end)
    end

    test "returns 400 to a payload that reads as a struct" do
      parsed_json =
        "test-instance-id"
        |> handshake_request_body([])
        |> struct_payload()

      {conn, log} =
        with_log(fn ->
          :post
          |> conn_with_parsed_json("/hologram/sse/handshake", parsed_json)
          |> handle_sse_handshake_request()
        end)

      assert conn.status == 400
      assert log =~ "request payload is a struct"
    end

    test "returns 403 without the token of the instance and stashes no handshake" do
      for token <- wrong_instance_tokens() do
        parsed_json =
          "test-instance-id"
          |> handshake_request_body([])
          |> replace_instance_token(token)

        {conn, log} =
          with_log(fn ->
            :post
            |> conn_with_parsed_json("/hologram/sse/handshake", parsed_json)
            |> handle_sse_handshake_request()
          end)

        assert conn.halted == true
        assert conn.status == 403
        assert conn.resp_body == "Forbidden"
        assert log =~ "SSE handshake instance token check failed"
        assert :ets.tab2list(Handshake.ets_table_name()) == []
      end
    end
  end

  describe "handle_subsequent_page_request/2" do
    setup do
      stub_page_module_resolver([Module4])
    end

    test "answers with the page described as data and halts the pipeline" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module4, :dummy_module_4_digest)

      conn =
        "/hologram-test-fixtures-runtime-controller-module4"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module4)

      response = Jason.decode!(conn.resp_body)

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 200

      assert response["type"] == "page"
      assert response["pageDigest"] == "dummy_module_4_digest"

      # The terms travel serialized, nested in the response as values the client's reader walks.
      assert response["pageModule"] == [4, "aElixir.Hologram.Test.Fixtures.Controller.Module4"]
      assert response["pageParams"] == [4, %{"t" => "m", "d" => []}]

      # The fixture's template is empty and its layout is a bare slot, so the render is empty too.
      # That the tree arrives as data rather than as source is what matters here; the tests that
      # follow cover what a non-empty one carries.
      assert response["tree"] == []
    end

    test "leaves out a cookie holding a compressed term" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module2, :dummy_module_2_digest)

      {conn, log} =
        with_log(fn ->
          "/hologram-test-fixtures-controller-module2"
          |> subsequent_page_request_conn()
          |> Plug.Conn.put_req_header("cookie", "my_cookie_name=#{compressed_cookie_value()}")
          |> handle_subsequent_page_request(Module2)
        end)

      assert conn.status == 200
      refute conn.resp_body =~ "aaaaaaaaaa"
      assert log =~ ~s(cookie "my_cookie_name" was left out)
    end

    test "carries the chunks the page needs before it mounts" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module33, :dummy_module_33_digest)

      ETS.put(ChunkRegistryStub.ets_table_name(), {:page, Module33}, [
        "DDDDDDDD"
      ])

      conn =
        "/hologram-test-fixtures-controller-module33"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module33)

      assert Jason.decode!(conn.resp_body)["chunks"] == [
               "BBBBBBBB",
               "CCCCCCCC",
               "DDDDDDDD"
             ]
    end

    test "carries the chunks the struct types in the page params need" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module120, :dummy_module_120_digest)

      conn =
        "/hologram-test-fixtures-controller-module120/Elixir.Date"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module120)

      response = Jason.decode!(conn.resp_body)

      assert response["pageParams"] == serialized_term(%{my_param: Date})
      assert response["chunks"] == ["BBBBBBBB", "CCCCCCCC"]
    end

    test "casts page params and carries them in the payload" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module1, :dummy_module_1_digest)

      conn =
        "/hologram-test-fixtures-runtime-controller-module1/111/ccc/222"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module1)

      response = Jason.decode!(conn.resp_body)

      # The page renders its params, so the tree carrying the render shows them cast: an uncast
      # param would be inspected as a string.
      tree_json = Jason.encode!(response["tree"])

      assert tree_json =~ "param_aaa = 111"
      assert tree_json =~ "param_bbb = 222"

      serialized_params = Serializer.serialize!(%{aaa: 111, bbb: 222})
      assert response["pageParams"] == Jason.decode!(serialized_params)
    end

    test "gives the params missing from the query string their defaults" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module111, :dummy_module_111_digest)

      conn =
        "/hologram-test-fixtures-controller-module111/x?category="
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module111)

      response = Jason.decode!(conn.resp_body)

      serialized_params = Serializer.serialize!(%{param_a: "x", category: nil, page: 1})
      assert response["pageParams"] == Jason.decode!(serialized_params)
    end

    test "ignores query params the page doesn't declare" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module111, :dummy_module_111_digest)

      conn =
        "/hologram-test-fixtures-controller-module111/x?utm_source=y&page=2"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module111)

      response = Jason.decode!(conn.resp_body)

      serialized_params = Serializer.serialize!(%{param_a: "x", category: nil, page: 2})
      assert response["pageParams"] == Jason.decode!(serialized_params)
    end

    test "raises for a query param whose value isn't valid UTF-8" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module111, :dummy_module_111_digest)

      conn =
        subsequent_page_request_conn(
          "/hologram-test-fixtures-controller-module111/x?category=%E0%A4"
        )

      assert_raise Hologram.ParamError,
                   ~s/can't cast param "category" with value <<224, 164>> to string / <>
                     ~s/in page "Hologram.Test.Fixtures.Controller.Module111", / <>
                     "because it's not valid UTF-8",
                   fn ->
                     handle_subsequent_page_request(conn, Module111)
                   end
    end

    test "passes the cast page params to middleware" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module50, :dummy_module_50_digest)

      conn =
        "/hologram-test-fixtures-controller-module50/333/def"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module50)

      assert conn.resp_body == inspect(%{aaa: 333, bbb: "def"})
    end

    test "carries the render as a tree holding no mount data script" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module5, :dummy_module_5_digest)

      conn =
        "/hologram-test-fixtures-runtime-controller-module5"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module5)

      response = Jason.decode!(conn.resp_body)

      tree_json = Jason.encode!(response["tree"])

      assert tree_json =~ "Module5 page"

      # The state travels beside the tree, so the block that would have carried it is not
      # rendered on this path at all - nor the markers its values would be written at.
      refute tree_json =~ "hologram-boot-data"
      refute tree_json =~ "hologram-fill"
    end

    test "carries a render of a binary that isn't valid UTF-8" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module119, :dummy_module_119_digest)

      conn =
        "/hologram/page/Hologram.Test.Fixtures.Controller.Module119"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module119)

      assert conn.status == 200

      response = Jason.decode!(conn.resp_body)

      assert [["div", ["title", "a\uFFFDb", "$key", _key], ["a\uFFFDb"]]] = response["tree"]

      # The state keeps the bytes, only the tree replaces them.
      assert conn.resp_body =~ ~s(["avalue","b0ff"])
    end

    test "marks a page payload as page data" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module4, :dummy_module_4_digest)

      conn =
        "/hologram-test-fixtures-runtime-controller-module4"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module4)

      assert Plug.Conn.get_resp_header(conn, "hologram-page-data") == ["true"]
    end

    # A redirect cannot survive the trip: the fetch this answers either follows it out of sight or
    # is refused its Location. So it travels as data, naming the page the client should ask for.
    test "describes a redirecting middleware's target as data" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module29, :dummy_module_29_digest)

      conn =
        "/hologram-test-fixtures-controller-module29"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module29)

      response = Jason.decode!(conn.resp_body)

      assert conn.status == 200
      assert Plug.Conn.get_resp_header(conn, "hologram-page-data") == ["true"]

      assert response["type"] == "redirect"
      assert response["to"] == Module4.__route__()

      assert response["pageModule"] == [
               4,
               "aElixir.Hologram.Test.Fixtures.Controller.Module4"
             ]
    end

    test "resolves a redirect's relative target against the path of the request" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module118, :dummy_module_118_digest)
      stub_page_module_resolver([Module118])

      conn =
        "/hologram-test-fixtures-controller-module118/start"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module118)

      response = Jason.decode!(conn.resp_body)

      assert response["to"] == "/hologram-test-fixtures-controller-module118/done?from=start"
      assert response["pageModule"] == serialized_term(Module118)
      assert response["pageParams"] == serialized_term(%{step: "done"})
    end

    test "tells the browser to store nothing of a page described for a logged-in user" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module4, :dummy_module_4_digest)

      conn =
        "/hologram-test-fixtures-runtime-controller-module4"
        |> subsequent_page_request_conn(%{hologram_user_id: 7})
        |> handle_subsequent_page_request(Module4)

      assert Plug.Conn.get_resp_header(conn, "cache-control") == ["no-store"]
    end

    test "tags a page response with the identity the request leaves" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module4, :dummy_module_4_digest)

      conn =
        "/hologram-test-fixtures-runtime-controller-module4"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module4)

      expected_tag = identity_tag_left_by(conn)

      assert Plug.Conn.get_resp_header(conn, "hologram-identity-tag") == [expected_tag]
    end

    test "tags a redirect response with the identity the request leaves" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module29, :dummy_module_29_digest)

      conn =
        "/hologram-test-fixtures-controller-module29"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module29)

      expected_tag = identity_tag_left_by(conn)

      assert Plug.Conn.get_resp_header(conn, "hologram-identity-tag") == [expected_tag]
    end

    # The redirect itself cannot survive the trip, but a header set alongside it was meant for the
    # response, and the HTML path keeps it.
    test "keeps a header the redirecting middleware set" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module31, :dummy_module_31_digest)

      conn =
        "/hologram-test-fixtures-controller-module31"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module31)

      assert Plug.Conn.get_resp_header(conn, "x-my-header") == ["my_value"]
      assert Jason.decode!(conn.resp_body)["type"] == "redirect"
    end

    # The payload names where the client is going, so a location header on this 200 would name
    # somewhere it is not.
    test "does not send the redirect's location header" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module29, :dummy_module_29_digest)

      conn =
        "/hologram-test-fixtures-controller-module29"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module29)

      assert Plug.Conn.get_resp_header(conn, "location") == []
    end

    # The redirect's body does not travel, so neither does the label describing it. The payload is
    # JSON, and carries the content type JSON gets.
    test "does not send the redirect's content type" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module44, :dummy_module_44_digest)

      conn =
        "/hologram-test-fixtures-controller-module44"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module44)

      assert Plug.Conn.get_resp_header(conn, "content-type") == [
               "application/json; charset=utf-8"
             ]

      assert Jason.decode!(conn.resp_body)["type"] == "redirect"
    end

    # A dead end rather than a navigation: sent as it stands, so the client can hand the path to the
    # browser and get what a typed-in URL would have given, and so logs and proxies see the denial.
    test "sends a denying middleware's response as it stands" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module25, :dummy_module_25_digest)

      conn =
        "/hologram-test-fixtures-controller-module25"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module25)

      assert conn.status == 403
      assert Plug.Conn.get_resp_header(conn, "hologram-page-data") == []
    end

    # Status alone cannot tell a page payload from a page's own answer, which is what the marker
    # header is for.
    test "sends a terminal 200 from middleware without marking it as page data" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module30, :dummy_module_30_digest)

      conn =
        "/hologram-test-fixtures-controller-module30"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module30)

      assert conn.status == 200
      assert conn.resp_body == "answered by middleware"
      assert Plug.Conn.get_resp_header(conn, "hologram-page-data") == []
    end

    test "describes the target of an init/3's redirect as data" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module56, :dummy_module_56_digest)

      conn =
        "/hologram-test-fixtures-controller-module56"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module56)

      response = Jason.decode!(conn.resp_body)

      assert conn.status == 200
      assert Plug.Conn.get_resp_header(conn, "hologram-page-data") == ["true"]
      assert Plug.Conn.get_resp_header(conn, "location") == []

      assert response["type"] == "redirect"
      assert response["to"] == Module4.__route__()

      assert response["pageModule"] == [
               4,
               "aElixir.Hologram.Test.Fixtures.Controller.Module4"
             ]
    end

    test "sends a denying init/3's response as it stands" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module55, :dummy_module_55_digest)

      conn =
        "/hologram-test-fixtures-controller-module55"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module55)

      assert conn.status == 403
      assert conn.resp_body == "denied,by,init"
      assert Plug.Conn.get_resp_header(conn, "content-security-policy") == ["default-src 'none'"]
      assert Plug.Conn.get_resp_header(conn, "content-type") == ["text/csv"]
      assert Plug.Conn.get_resp_header(conn, "hologram-page-data") == []
    end

    test "sends a terminal 200 from init/3 without marking it as page data" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module57, :dummy_module_57_digest)

      conn =
        "/hologram-test-fixtures-controller-module57"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module57)

      assert conn.status == 200
      assert conn.resp_body == "answered by init/3"
      assert Plug.Conn.get_resp_header(conn, "hologram-page-data") == []
    end

    test "applies the cookie operations the run accumulated" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module3, :dummy_module_3_digest)

      conn =
        "/hologram-test-fixtures-controller-module3"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module3)

      assert Map.has_key?(conn.resp_cookies, "my_cookie_name")
    end

    test "sends the response headers set during the render" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module37, :dummy_module_37_digest)

      conn =
        "/hologram-test-fixtures-controller-module37"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module37)

      assert Plug.Conn.get_resp_header(conn, "cache-control") == ["no-store"]
      assert Plug.Conn.get_resp_header(conn, "hologram-page-data") == ["true"]
    end

    test "establishes a Hologram session ID" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module4, :dummy_module_4_digest)

      conn =
        "/hologram-test-fixtures-runtime-controller-module4"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module4)

      session_id = Session.get_session_id(conn)

      assert {:ok, _info} = UUID.info(session_id)
    end

    test "decodes URL-encoded query params" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module11, :dummy_module_11_digest)

      # URL encoded: "hello world" -> "hello%20world", "foo/bar" -> "foo%2Fbar"
      conn =
        "/hologram-test-fixtures-controller-module11/hello%20world/foo%2Fbar"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module11)

      response = Jason.decode!(conn.resp_body)

      tree_json = Jason.encode!(response["tree"])

      assert tree_json =~ "hello world"
      assert tree_json =~ "foo/bar"
    end

    test "updates Plug.Conn session" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module10, :dummy_module_10_digest)

      conn =
        "/hologram-test-fixtures-controller-module10"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module10)

      assert Map.has_key?(conn.private.plug_session, "my_session_key")
    end

    # A navigation is not where a CSRF token is minted: the page it navigates from already carries
    # one.
    test "does not generate a CSRF token" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module4, :dummy_module_4_digest)

      conn =
        "/hologram-test-fixtures-runtime-controller-module4"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module4)

      assert is_nil(Plug.Conn.get_session(conn, @csrf_token_session_key))
    end

    test "addresses the replacement to the instance named in the request body" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module4, :dummy_module_4_digest)

      topic = Realtime.instance_announce_topic("test-instance-id")
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      # Client claims it currently holds {:room_a, "page"}. Module4 declares none, so the
      # replacement empties the set.
      body = page_request_body("test-instance-id", [{:room_a, "page"}])

      :post
      |> Plug.Test.conn(
        "/hologram-test-fixtures-runtime-controller-module4",
        ""
      )
      |> Plug.Test.init_test_session(%{})
      |> Map.put(:body_params, %{"_json" => body})
      |> handle_subsequent_page_request(Module4)

      assert_receive {:replace_subscriptions, [], nil}
    end

    test "sends no content security policy with a page payload" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module4, :dummy_module_4_digest)

      conn =
        "/hologram-test-fixtures-runtime-controller-module4"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module4)

      assert Plug.Conn.get_resp_header(conn, "content-security-policy") == []
    end

    test "raises when init/3 set a content security policy without a status" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module46, :dummy_module_46_digest)

      assert_error RuntimeError,
                   "Response header content-security-policy was set to \"script-src 'self'\", but a page's policy is set under config :hologram, :content_security_policy, which Hologram sends with the page's nonce on every page a visit starts on. Set content-security-policy only on a response that middleware or a page's init/3 ends with put_status, which an error page's can't.",
                   fn ->
                     "/hologram-test-fixtures-controller-module46"
                     |> subsequent_page_request_conn()
                     |> handle_subsequent_page_request(Module46)
                   end
    end

    test "raises when init/3 set a content type without a status" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module42, :dummy_module_42_digest)

      assert_error RuntimeError,
                   "Response header content-type was set to \"text/csv\", but Hologram writes this response's body, so it sets the content type itself. Set content-type only on a response that middleware or a page's init/3 ends with put_status, which an error page's can't.",
                   fn ->
                     "/hologram-test-fixtures-controller-module42"
                     |> subsequent_page_request_conn()
                     |> handle_subsequent_page_request(Module42)
                   end
    end

    test "returns 400 when the payload is malformed" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module4, :dummy_module_4_digest)

      "client_claimed_sub_keys"
      |> malformed_payload_entries(%{"t" => "t", "d" => ["aroom", "b0#{binary_to_hex("page")}"]})
      |> Enum.each(fn entries ->
        conn =
          :post
          |> conn_with_parsed_json(
            "/hologram-test-fixtures-runtime-controller-module4",
            [4, %{"t" => "m", "d" => entries}],
            %{}
          )
          |> handle_subsequent_page_request(Module4)

        assert conn.halted == true
        assert conn.status == 400
        assert conn.resp_body == "Bad Request"
      end)
    end

    test "returns 400 and logs the reason when the body can't be decoded" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module4, :dummy_module_4_digest)

      entries = [
        ["ainstance_id", "b0#{binary_to_hex("test-instance-id")}"],
        instance_token_entry("test-instance-id"),
        ["aclient_claimed_sub_keys", %{"t" => "l", "d" => []}]
      ]

      assert_undecodable_body_refused(entries, fn body ->
        :post
        |> conn_with_parsed_json(
          "/hologram-test-fixtures-runtime-controller-module4",
          body,
          %{}
        )
        |> handle_subsequent_page_request(Module4)
      end)
    end

    test "takes a claimed subscription key whose cid isn't a string" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module4, :dummy_module_4_digest)

      sub_keys = %{"t" => "l", "d" => [%{"t" => "t", "d" => ["aroom", "i1"]}]}

      entries = [
        ["ainstance_id", "b0#{binary_to_hex("test-instance-id")}"],
        instance_token_entry("test-instance-id"),
        ["aclient_claimed_sub_keys", sub_keys]
      ]

      conn =
        :post
        |> conn_with_parsed_json(
          "/hologram-test-fixtures-runtime-controller-module4",
          [4, %{"t" => "m", "d" => entries}],
          %{}
        )
        |> handle_subsequent_page_request(Module4)

      assert conn.status == 200
    end

    test "returns 400 to a payload that reads as a struct" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module4, :dummy_module_4_digest)

      parsed_json =
        "test-instance-id"
        |> page_request_body([])
        |> struct_payload()

      {conn, log} =
        with_log(fn ->
          :post
          |> conn_with_parsed_json(
            "/hologram-test-fixtures-runtime-controller-module4",
            parsed_json
          )
          |> handle_subsequent_page_request(Module4)
        end)

      assert conn.status == 400
      assert log =~ "request payload is a struct"
    end

    test "returns 403 without the token of the instance and asks for no replacement" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module4, :dummy_module_4_digest)

      topic = Realtime.instance_announce_topic("test-instance-id")
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      for token <- wrong_instance_tokens() do
        body =
          "test-instance-id"
          |> page_request_body([])
          |> replace_instance_token(token)

        {conn, log} =
          with_log(fn ->
            :post
            |> conn_with_parsed_json(
              "/hologram-test-fixtures-runtime-controller-module4",
              body
            )
            |> handle_subsequent_page_request(Module4)
          end)

        assert conn.halted == true
        assert conn.status == 403
        assert conn.resp_body == "Forbidden"
        assert log =~ "page request instance token check failed"
        refute_received {:replace_subscriptions, _sub_keys, _user_id}
      end
    end

    test "doesn't answer with an instance token" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module4, :dummy_module_4_digest)

      conn =
        "/hologram-test-fixtures-runtime-controller-module4"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module4)

      assert conn.status == 200
      refute conn.resp_body =~ "nstanceToken"
    end
  end

  describe "handle_subsequent_page_request/2 build check" do
    setup do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module110, :dummy_module_110_digest)

      stub_page_module_resolver([Module110])
    end

    defp request_page_from_build(build) do
      "/hologram-test-fixtures-controller-module110"
      |> subsequent_page_request_conn(%{}, build)
      |> handle_subsequent_page_request(Module110)
    end

    defp assert_refused(conn) do
      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 409
      assert conn.resp_body == ""
      assert Plug.Conn.get_resp_header(conn, "cache-control") == ["no-store"]
      assert Plug.Conn.get_resp_header(conn, "hologram-page-data") == []
    end

    defp assert_page(conn) do
      assert conn.status == 200
      assert Plug.Conn.get_resp_header(conn, "hologram-page-data") == ["true"]
    end

    test "refuses a tab of another data model, before the page runs" do
      conn =
        request_page_from_build(
          data_model_digest: "a3f9c2",
          protocol_version: Frame.protocol_version()
        )

      assert_refused(conn)
      refute_received :page_init_ran
    end

    test "refuses a tab of another protocol version, before the page runs" do
      conn =
        request_page_from_build(
          data_model_digest: Model.digest(),
          protocol_version: Frame.protocol_version() + 1
        )

      assert_refused(conn)
      refute_received :page_init_ran
    end

    test "refuses a tab that names its data model but no protocol version" do
      conn = request_page_from_build(data_model_digest: Model.digest())

      assert_refused(conn)
      refute_received :page_init_ran
    end

    test "answers a tab of the server's build with the page" do
      conn =
        request_page_from_build(
          data_model_digest: Model.digest(),
          protocol_version: Frame.protocol_version()
        )

      assert_page(conn)
      assert_received :page_init_ran
    end

    # A migration that ends at the same model can still change what its rows mean, so a tab of the
    # same model built from fewer migration files runs another build.
    test "refuses a tab of the server's data model built from other migration files" do
      on_exit(&History.reset_cache/0)

      :persistent_term.put(
        {History, :client_digest, Model.digest()},
        History.client_digest(Model.digest(), ["20260101000000000"])
      )

      conn =
        request_page_from_build(
          data_model_digest: Model.digest(),
          protocol_version: Frame.protocol_version()
        )

      assert_refused(conn)
      refute_received :page_init_ran
    end

    test "answers a tab with no data layer with the page" do
      conn = request_page_from_build([])

      assert_page(conn)
      assert_received :page_init_ran
    end
  end

  describe "handle_subsequent_page_request/2 error pages" do
    setup do
      ETS.put(PageDigestRegistryStub.ets_table_name(), ErrorPage1, "digest-#{ErrorPage1}")
      ETS.put(ChunkRegistryStub.ets_table_name(), {:page, ErrorPage1}, ["DDDDDDDD"])

      stub_page_module_resolver([], %{403 => ErrorPage1, 404 => ErrorPage1})
    end

    test "describes the error page as data, with the status the page's middleware set" do
      conn =
        "/hologram-test-fixtures-controller-module63/403"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module63)

      response = Jason.decode!(conn.resp_body)

      assert conn.halted
      assert conn.state == :sent
      assert conn.status == 403

      assert Plug.Conn.get_resp_header(conn, "content-type") == [
               "application/json; charset=utf-8"
             ]

      assert Plug.Conn.get_resp_header(conn, "hologram-page-data") == ["true"]

      assert response["type"] == "page"
      assert response["pageModule"] == serialized_term(ErrorPage1)
      assert response["pageParams"] == serialized_term(%{status: 403})

      assert Jason.encode!(response["tree"]) =~ "\\nstatus = 403"
    end

    test "describes the error page as data, with the status the page's init/3 set" do
      conn =
        "/hologram-test-fixtures-controller-module64/404"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module64)

      response = Jason.decode!(conn.resp_body)

      assert conn.status == 404
      assert Plug.Conn.get_resp_header(conn, "hologram-page-data") == ["true"]

      assert response["type"] == "page"
      assert response["pageModule"] == serialized_term(ErrorPage1)
      assert response["pageParams"] == serialized_term(%{status: 404})

      assert Jason.encode!(response["tree"]) =~ "\\nstatus = 404"
    end

    test "carries the digest and the chunks of the error page" do
      conn =
        "/hologram-test-fixtures-controller-module63/404"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module63)

      assert %{"chunks" => ["DDDDDDDD"], "pageDigest" => page_digest} =
               Jason.decode!(conn.resp_body)

      assert page_digest == "digest-#{ErrorPage1}"
    end

    test "carries the requested page, apart from the error page" do
      conn =
        "/hologram-test-fixtures-controller-module67/abc"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module67)

      payload = Jason.decode!(conn.resp_body)

      assert payload["pageParams"] == serialized_term(%{status: 403})

      assert payload["requestedPage"] == %{
               "pageModule" => serialized_term(Module67),
               "pageParams" => serialized_term(%{my_param: "abc"})
             }
    end

    test "carries no requested page for a page that is not an error page" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module4, :dummy_module_4_digest)

      conn =
        "/hologram-test-fixtures-runtime-controller-module4"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module4)

      assert %{"type" => "page"} = response = Jason.decode!(conn.resp_body)
      refute Map.has_key?(response, "requestedPage")
    end

    test "carries no exception's text for an error page shown for a response" do
      conn =
        request_page_data(
          Module63,
          "/hologram-test-fixtures-controller-module63/404"
        )

      assert %{"requestedPage" => _requested_page} = response = Jason.decode!(conn.resp_body)
      refute Map.has_key?(response, "serverError")
    end

    test "carries no exception's text for a page that is not an error page" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module4, :dummy_module_4_digest)

      conn =
        request_page_data(Module4, "/hologram-test-fixtures-runtime-controller-module4")

      assert %{"type" => "page"} = response = Jason.decode!(conn.resp_body)
      refute Map.has_key?(response, "serverError")
    end

    test "describes the error page for an error status set along with a redirect's location" do
      conn =
        "/hologram-test-fixtures-controller-module66"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module66)

      response = Jason.decode!(conn.resp_body)

      assert conn.status == 403
      assert response["type"] == "page"
      assert response["pageModule"] == serialized_term(ErrorPage1)
    end

    test "sends the response as it stands when there is no error page for its status" do
      stub_page_module_resolver([])

      conn =
        "/hologram-test-fixtures-controller-module63/404"
        |> subsequent_page_request_conn()
        |> handle_subsequent_page_request(Module63)

      assert conn.status == 404
      assert conn.resp_body == ""
      assert Plug.Conn.get_resp_header(conn, "hologram-page-data") == []
    end
  end

  describe "handle_subsequent_page_request/2 exceptions" do
    setup :setup_exception_pages

    test "shows the error page for an exception raised in the page's middleware, then raises it again" do
      error =
        assert_raise WrapperError, fn ->
          request_page_data(
            Module70,
            "/hologram-test-fixtures-controller-module70/abc"
          )
        end

      assert %WrapperError{
               conn: %Plug.Conn{halted: true, state: :sent, status: 500},
               kind: :error,
               reason: %RuntimeError{message: "expected middleware error"}
             } = error

      assert_received {_ref, {500, _headers, body}}
      assert Jason.decode!(body)["pageModule"] == serialized_term(ErrorPage7)
    end

    test "shows the error page for an exception raised in the page's init/3, then raises it again" do
      error =
        assert_raise WrapperError, fn ->
          request_page_data(Module71, "/hologram-test-fixtures-controller-module71")
        end

      assert %WrapperError{
               conn: %Plug.Conn{halted: true, state: :sent, status: 500},
               kind: :error,
               reason: %RuntimeError{message: "expected init error"}
             } = error

      assert_received {_ref, {500, _headers, body}}
      assert Jason.decode!(body)["pageModule"] == serialized_term(ErrorPage7)
    end

    test "shows the error page for an exception raised in the page's template, then raises it again" do
      error =
        assert_raise WrapperError, fn ->
          request_page_data(Module72, "/hologram-test-fixtures-controller-module72")
        end

      assert %WrapperError{
               conn: %Plug.Conn{halted: true, state: :sent, status: 500},
               kind: :error,
               reason: %RuntimeError{message: "expected template error"}
             } = error

      assert_received {_ref, {500, _headers, body}}
      assert Jason.decode!(body)["pageModule"] == serialized_term(ErrorPage7)
    end

    test "shows the error page for an exception raised in the layout, then raises it again" do
      error =
        assert_raise WrapperError, fn ->
          request_page_data(Module74, "/hologram-test-fixtures-controller-module74")
        end

      assert %WrapperError{
               conn: %Plug.Conn{halted: true, state: :sent, status: 500},
               kind: :error,
               reason: %RuntimeError{message: "expected layout error"}
             } = error

      assert_received {_ref, {500, _headers, body}}
      assert Jason.decode!(body)["pageModule"] == serialized_term(ErrorPage7)
    end

    test "shows the error page for an exception raised in a component, then raises it again" do
      error =
        assert_raise WrapperError, fn ->
          request_page_data(Module76, "/hologram-test-fixtures-controller-module76")
        end

      assert %WrapperError{
               conn: %Plug.Conn{halted: true, state: :sent, status: 500},
               kind: :error,
               reason: %RuntimeError{message: "expected component error"}
             } = error

      assert_received {_ref, {500, _headers, body}}
      assert Jason.decode!(body)["pageModule"] == serialized_term(ErrorPage7)
    end

    test "shows the error page for an exception raised by the checks that follow the render" do
      error =
        assert_raise WrapperError, fn ->
          request_page_data(Module42, "/hologram-test-fixtures-controller-module42")
        end

      assert %WrapperError{reason: %RuntimeError{message: message}} = error
      assert message =~ "Response header content-type was set to \"text/csv\""

      assert_received {_ref, {500, _headers, body}}
      assert Jason.decode!(body)["pageModule"] == serialized_term(ErrorPage7)
    end

    test "shows the error page for state that can't be serialized into the payload" do
      error =
        assert_raise WrapperError, fn ->
          request_page_data(Module89, "/hologram-test-fixtures-controller-module89")
        end

      assert %WrapperError{
               conn: %Plug.Conn{halted: true, state: :sent, status: 500},
               kind: :error,
               reason: %ArgumentError{
                 message: "term contains a function that is not a named function capture"
               }
             } = error

      assert_received {_ref, {500, _headers, body}}
      assert Jason.decode!(body)["pageModule"] == serialized_term(ErrorPage7)
    end

    test "shows the error page for a redirect whose target can't be resolved" do
      stub_page_module_resolver([Module1], %{500 => ErrorPage7})

      error =
        assert_raise WrapperError, fn ->
          request_page_data(Module90, "/hologram-test-fixtures-controller-module90")
        end

      assert %WrapperError{
               conn: %Plug.Conn{halted: true, state: :sent, status: 500} = conn,
               kind: :error,
               reason: %Hologram.ParamError{message: message}
             } = error

      assert message ==
               ~s/can't cast param "aaa" with value "abc" to integer in page "Hologram.Test.Fixtures.Controller.Module1"/

      assert Plug.Conn.get_resp_header(conn, "location") == []

      assert_received {_ref, {500, _headers, body}}
      assert Jason.decode!(body)["pageModule"] == serialized_term(ErrorPage7)
    end

    test "shows the error page for any status when no other one names 500" do
      stub_page_module_resolver([], %{404 => ErrorPage1, :any => ErrorPage2})

      assert_raise WrapperError, fn ->
        request_page_data(Module72, "/hologram-test-fixtures-controller-module72")
      end

      assert_received {_ref, {500, _headers, body}}
      assert Jason.decode!(body)["pageModule"] == serialized_term(ErrorPage2)
    end

    test "shows the error page for 500 when the exception declares another status" do
      capture_log(fn ->
        error =
          assert_raise WrapperError, fn ->
            request_page_data(
              Module80,
              "/hologram-test-fixtures-controller-module80"
            )
          end

        assert %WrapperError{reason: %Module79{plug_status: 404}} = error
      end)

      assert_received {_ref, {500, _headers, body}}
      assert Jason.decode!(body)["pageModule"] == serialized_term(ErrorPage7)
    end

    test "marks the response as page data" do
      assert_raise WrapperError, fn ->
        request_page_data(Module72, "/hologram-test-fixtures-controller-module72")
      end

      assert_received {_ref, {500, headers, body}}

      assert {"content-type", "application/json; charset=utf-8"} in headers
      assert {"hologram-page-data", "true"} in headers
      assert Jason.decode!(body)["type"] == "page"
    end

    test "carries the requested page with its params, apart from the error page" do
      assert_raise WrapperError, fn ->
        request_page_data(
          Module70,
          "/hologram-test-fixtures-controller-module70/abc"
        )
      end

      assert_received {_ref, {500, _headers, body}}
      page_data = Jason.decode!(body)

      assert page_data["pageParams"] == serialized_term(%{status: 500})

      assert page_data["requestedPage"] == %{
               "pageModule" => serialized_term(Module70),
               "pageParams" => serialized_term(%{my_param: "abc"})
             }
    end

    test "carries the exception's text in the payload" do
      %WrapperError{reason: reason, stack: stacktrace} =
        assert_raise WrapperError, fn ->
          request_page_data(Module72, "/hologram-test-fixtures-controller-module72")
        end

      assert_received {_ref, {500, _headers, body}}
      server_error = Jason.decode!(body)["serverError"]

      assert hd(server_error) == [
               %{"tone" => "banner", "text" => "** (RuntimeError) expected template error"}
             ]

      assert server_error == server_error(:error, reason, stacktrace)
    end

    test "carries the text of the original exception when the one raised wraps it already" do
      {_log, %WrapperError{reason: reason, stack: stacktrace}} =
        capture_exception_log(fn ->
          request_page_data(Module84, "/hologram-test-fixtures-controller-module84")
        end)

      assert_received {_ref, {500, _headers, body}}
      server_error = Jason.decode!(body)["serverError"]

      assert hd(server_error) == [
               %{
                 "tone" => "banner",
                 "text" =>
                   "** (Hologram.Test.Fixtures.Controller.Module79) expected not found error"
               }
             ]

      assert server_error == server_error(:error, reason, stacktrace)
    end

    test "carries the text of a throw in the payload" do
      catch_throw(request_page_data(Module77, "/hologram-test-fixtures-controller-module77"))

      assert_received {_ref, {500, _headers, body}}

      assert [[banner], [_frame_segment | _frame_segments] | _frames] =
               Jason.decode!(body)["serverError"]

      assert banner == %{"tone" => "banner", "text" => "** (throw) :expected_throw"}
    end

    test "carries the text of an exit in the payload" do
      catch_exit(request_page_data(Module78, "/hologram-test-fixtures-controller-module78"))

      assert_received {_ref, {500, _headers, body}}

      assert [[banner], [_frame_segment | _frame_segments] | _frames] =
               Jason.decode!(body)["serverError"]

      assert banner == %{"tone" => "banner", "text" => "** (exit) :expected_exit"}
    end

    test "carries the text of an exception whose message holds a closing script tag" do
      assert_raise WrapperError, fn ->
        request_page_data(Module91, "/hologram-test-fixtures-controller-module91")
      end

      assert_received {_ref, {500, _headers, body}}

      assert [first_line | _frames] = Jason.decode!(body)["serverError"]

      assert first_line == [
               %{
                 "tone" => "banner",
                 "text" => "** (RuntimeError) expected </script><script>alert(1)</script> error"
               }
             ]
    end

    test "carries the text of an exception whose message isn't valid UTF-8" do
      assert_raise WrapperError, fn ->
        request_page_data(Module92, "/hologram-test-fixtures-controller-module92")
      end

      assert_received {_ref, {500, _headers, body}}

      assert [first_line | _frames] = Jason.decode!(body)["serverError"]

      assert first_line == [
               %{"tone" => "banner", "text" => "** (RuntimeError) expected invalid � error"}
             ]
    end

    test "shows the error page without the exception's text when the text can't be read" do
      # Not assert_raise, which reads the message itself.
      error =
        catch_error(request_page_data(Module94, "/hologram-test-fixtures-controller-module94"))

      assert %WrapperError{reason: %Module93{}} = error

      assert_received {_ref, {500, _headers, body}}
      page_data = Jason.decode!(body)

      assert page_data["pageModule"] == serialized_term(ErrorPage7)
      refute Map.has_key?(page_data, "serverError")
    end

    test "carries no exception's text when the client shows no errors in the page" do
      put_hologram_config(:client_error_overlay, false)

      assert_raise WrapperError, fn ->
        request_page_data(Module72, "/hologram-test-fixtures-controller-module72")
      end

      assert_received {_ref, {500, _headers, body}}
      page_data = Jason.decode!(body)

      refute Map.has_key?(page_data, "serverError")
      refute body =~ "expected template error"
    end

    test "carries no exception's text in production, even when the client shows errors in the page" do
      put_hologram_config(:client_error_overlay, true)
      put_hologram_env("prod")

      assert_raise WrapperError, fn ->
        request_page_data(Module72, "/hologram-test-fixtures-controller-module72")
      end

      assert_received {_ref, {500, _headers, body}}
      page_data = Jason.decode!(body)

      refute Map.has_key?(page_data, "serverError")
      refute body =~ "expected template error"
    end

    test "keeps the exception's text out of the error page's params, state and markup" do
      assert_raise WrapperError, fn ->
        request_page_data(Module72, "/hologram-test-fixtures-controller-module72")
      end

      assert_received {_ref, {500, _headers, body}}
      page_data = Jason.decode!(body)

      assert page_data["pageParams"] == serialized_term(%{status: 500})

      component_registry =
        page_data["componentRegistry"]
        |> Jason.encode!()
        |> Deserializer.deserialize()

      assert component_registry["page"].struct.state == %{}
      refute inspect(component_registry) =~ "expected template error"
      refute inspect(page_data["tree"]) =~ "expected template error"
    end

    test "gives the error page's run nothing the failed run put on the server struct" do
      assert_raise WrapperError, fn ->
        request_page_data(
          Module81,
          "/hologram-test-fixtures-controller-module81",
          %{hologram_user_id: 5}
        )
      end

      assert_received {:error_page_7_middleware_run, server}

      assert server.cookies == %{}
      assert server.next_action == nil
      assert server.params == %{status: 500}
      assert server.response_headers == %{}
      refute Map.has_key?(server.session, "my_session_key")
      assert server.stash == %{}
      assert server.status == nil
      assert server.subscriptions == []
      assert server.user_id == 5
      assert server.__meta__ == %Server{}.__meta__
    end

    test "applies nothing the failed run put on the server struct to the response" do
      error =
        assert_raise WrapperError, fn ->
          request_page_data(
            Module81,
            "/hologram-test-fixtures-controller-module81",
            %{hologram_user_id: 5}
          )
        end

      refute Map.has_key?(error.conn.resp_cookies, "my_cookie_name")
      assert Plug.Conn.get_resp_header(error.conn, "x-my-header") == []
      assert Plug.Conn.get_session(error.conn, "my_session_key") == nil
      assert Plug.Conn.get_session(error.conn, :hologram_user_id) == 5
    end

    test "fires no broadcast, subscription or identity change of the failed run" do
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"

      Enum.each(
        [
          Realtime.identity_topic(:instance, "test-instance-id"),
          Realtime.instance_announce_topic("test-instance-id"),
          Realtime.session_announce_topic(session_id)
        ],
        &Phoenix.PubSub.subscribe(Hologram.PubSub, &1)
      )

      assert_raise WrapperError, fn ->
        request_page_data(
          Module81,
          "/hologram-test-fixtures-controller-module81",
          %{hologram_session_id: session_id}
        )
      end

      assert_receive {:replace_subscriptions, [], nil}
      refute_receive {:replace_subscriptions, _new_sub_keys, _authorizing_user_id}
      refute_received {:broadcast_action, _channel, _action_name, _params, _excluded_identities}
      refute_received {:identity_changed, _session_id, _user_id, _identity_tag}
    end

    test "asks for a numbered replacement for the error page when the request has a number" do
      Phoenix.PubSub.subscribe(
        Hologram.PubSub,
        Realtime.instance_announce_topic("test-instance-id")
      )

      assert_raise WrapperError, fn ->
        "/hologram-test-fixtures-controller-module81"
        |> subsequent_page_request_conn(%{}, switch_number: "i20")
        |> handle_subsequent_page_request(Module81)
      end

      assert subscription_replacements() == [
               {:replace_subscriptions, [], nil, 20, nil},
               {:replace_subscriptions, MapSet.new(), nil, 20},
               {:replace_subscriptions, MapSet.new(), nil}
             ]
    end

    test "fires no broadcast or identity change of a run whose payload can't be built" do
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"

      Enum.each(
        [
          Realtime.identity_topic(:instance, "test-instance-id"),
          Realtime.session_announce_topic(session_id)
        ],
        &Phoenix.PubSub.subscribe(Hologram.PubSub, &1)
      )

      assert_raise WrapperError, fn ->
        request_page_data(
          Module89,
          "/hologram-test-fixtures-controller-module89",
          %{hologram_session_id: session_id}
        )
      end

      refute_receive {:broadcast_action, _channel, _action_name, _params, _excluded_identities}
      refute_received {:identity_changed, _session_id, _user_id, _identity_tag}
    end

    test "fires no broadcast or identity change of a run whose redirect target can't be resolved" do
      stub_page_module_resolver([Module1], %{500 => ErrorPage7})

      session_id = "test-session-#{:erlang.unique_integer([:positive])}"

      Enum.each(
        [
          Realtime.identity_topic(:instance, "test-instance-id"),
          Realtime.session_announce_topic(session_id)
        ],
        &Phoenix.PubSub.subscribe(Hologram.PubSub, &1)
      )

      assert_raise WrapperError, fn ->
        request_page_data(
          Module90,
          "/hologram-test-fixtures-controller-module90",
          %{hologram_session_id: session_id}
        )
      end

      refute_receive {:broadcast_action, _channel, _action_name, _params, _excluded_identities}
      refute_received {:identity_changed, _session_id, _user_id, _identity_tag}
    end

    test "leaves no subscription of a run whose payload can't be built" do
      :ok = SubscriptionRegistry.register_connection("test-instance-id", self())

      topic = Realtime.instance_announce_topic("test-instance-id")
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      assert_raise WrapperError, fn ->
        request_page_data(Module89, "/hologram-test-fixtures-controller-module89")
      end

      assert apply_subscription_replacements("test-instance-id") == [[]]
      assert SubscriptionRegistry.bindings_of("test-instance-id") == %{}

      assert_received {_ref, {500, _headers, body}}
      assert Jason.decode!(body)["subReceiptAdds"] == serialized_term([])
    end

    test "sends nothing and raises the exception as it is when there is no error page for 500" do
      stub_page_module_resolver([], %{404 => ErrorPage1})

      assert_error RuntimeError, "expected template error", fn ->
        request_page_data(Module72, "/hologram-test-fixtures-controller-module72")
      end

      refute_received {:plug_conn, :sent}
    end

    test "logs the exception the error page raises in init/3, sends nothing and raises the original one" do
      stub_page_module_resolver([], %{500 => ErrorPage8})

      log =
        capture_log(@exception_log_opts, fn ->
          assert_error RuntimeError, "expected template error", fn ->
            request_page_data(
              Module72,
              "/hologram-test-fixtures-controller-module72"
            )
          end
        end)

      assert String.starts_with?(
               log,
               "error: Hologram.ControllerTest.ErrorPage8 raised while rendering the error page for an exception:\n\n** (RuntimeError) expected error page init error\n"
             )

      assert log =~ "\n{%RuntimeError{message: \"expected error page init error\"}, [{"
      refute_received {:plug_conn, :sent}
    end

    test "logs the exception the error page raises in its template, sends nothing and raises the original one" do
      stub_page_module_resolver([], %{500 => ErrorPage9})

      log =
        capture_log(@exception_log_opts, fn ->
          assert_error RuntimeError, "expected template error", fn ->
            request_page_data(
              Module72,
              "/hologram-test-fixtures-controller-module72"
            )
          end
        end)

      assert String.starts_with?(
               log,
               "error: Hologram.ControllerTest.ErrorPage9 raised while rendering the error page for an exception:\n\n** (RuntimeError) expected error page template error\n"
             )

      assert log =~ "\n{%RuntimeError{message: \"expected error page template error\"}, [{"
      refute_received {:plug_conn, :sent}
    end

    test "keeps the subscriptions of the page the tab shows when the error page's response can't be built" do
      stub_page_module_resolver([], %{500 => ErrorPage12})

      topic = Realtime.instance_announce_topic("test-instance-id")
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      capture_log(@exception_log_opts, fn ->
        assert_error RuntimeError, "expected template error", fn ->
          request_page_data(
            Module72,
            "/hologram-test-fixtures-controller-module72"
          )
        end
      end)

      refute_receive {:replace_subscriptions, _new_sub_keys, _authorizing_user_id}
    end

    test "logs the exception raised when the error page's response can't be built, sends nothing and raises the original one" do
      stub_page_module_resolver([], %{500 => ErrorPage12})

      log =
        capture_log(@exception_log_opts, fn ->
          assert_error RuntimeError, "expected template error", fn ->
            request_page_data(
              Module72,
              "/hologram-test-fixtures-controller-module72"
            )
          end
        end)

      assert String.starts_with?(
               log,
               "error: Hologram.ControllerTest.ErrorPage12 raised while rendering the error page for an exception:\n\n** (ArgumentError) term contains a function that is not a named function capture\n"
             )

      assert log =~
               "\n{%ArgumentError{message: \"term contains a function that is not a named function capture\"}, [{"

      refute_received {:plug_conn, :sent}
    end

    test "logs the exception raised when the error page is sent, and raises the original one" do
      conn =
        "/hologram-test-fixtures-controller-module72"
        |> subsequent_page_request_conn()
        |> Plug.Conn.register_before_send(fn _conn -> raise "expected send error" end)

      log =
        capture_log(@exception_log_opts, fn ->
          assert_error RuntimeError, "expected template error", fn ->
            handle_subsequent_page_request(conn, Module72)
          end
        end)

      assert String.starts_with?(
               log,
               "error: Sending the error page for an exception failed:\n\n** (RuntimeError) expected send error\n"
             )

      assert log =~ "\n{%RuntimeError{message: \"expected send error\"}, [{"
      refute_received {:plug_conn, :sent}
    end

    test "logs an exception whose message can't be read, then raises it again" do
      # Not assert_raise, which reads the message itself.
      {error, log} =
        with_log(@exception_log_opts, fn ->
          catch_error(
            request_page_data(
              Module96,
              "/hologram-test-fixtures-controller-module96"
            )
          )
        end)

      assert %WrapperError{reason: %Module95{} = reason, stack: stacktrace} = error

      assert log ==
               "error: ** (error) the message can't be read\n" <>
                 Exception.format_stacktrace(stacktrace) <>
                 "\n#{inspect({reason, stacktrace})}\n"

      assert_received {_ref, {500, _headers, _body}}
    end

    test "logs an error page's exception whose message can't be read, and raises the original one" do
      stub_page_module_resolver([], %{500 => ErrorPage13})

      log =
        capture_log(@exception_log_opts, fn ->
          assert_error RuntimeError, "expected template error", fn ->
            request_page_data(
              Module72,
              "/hologram-test-fixtures-controller-module72"
            )
          end
        end)

      assert String.starts_with?(
               log,
               "error: Hologram.ControllerTest.ErrorPage13 raised while rendering the error page for an exception:\n\n** (error) the message can't be read\n"
             )

      refute log =~ "Looking up the error page"
      refute_received {:plug_conn, :sent}
    end

    test "raises the exception of an error page shown for a response, without showing another one" do
      stub_page_module_resolver([], %{500 => ErrorPage7, :any => ErrorPage8})

      log =
        capture_log(fn ->
          assert_error RuntimeError, "expected error page init error", fn ->
            request_page_data(
              Module63,
              "/hologram-test-fixtures-controller-module63/403"
            )
          end
        end)

      assert log == ""
      refute_received {:error_page_7_middleware_run, _server}
      refute_received {:plug_conn, :sent}
    end
  end

  describe "handle_subsequent_page_request/2 page URL" do
    setup do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module117, :dummy_module_117_digest)

      :ok
    end

    defp url_fields(server) do
      server
      |> Map.take([:method, :path, :query, :raw_query])
      |> Map.put(:request_url, Server.request_url(server))
    end

    test "gives middleware and init/3 the page's URL, as a full page load does" do
      page_path = "/hologram-test-fixtures-controller-module117/5?utm_source=x&tab=files"

      request_page(Module117, page_path)

      assert_received {:middleware_run, initial_middleware_server}
      assert_received {:init_run, initial_init_server}

      conn = request_page_data(Module117, page_path)

      assert conn.status == 200

      assert_received {:middleware_run, middleware_server}
      assert_received {:init_run, init_server}

      assert url_fields(init_server) == %{
               method: :get,
               path: "/hologram-test-fixtures-controller-module117/5",
               query: %{"tab" => "files", "utm_source" => "x"},
               raw_query: "utm_source=x&tab=files",
               request_url: "http://www.example.com#{page_path}"
             }

      assert url_fields(middleware_server) == url_fields(init_server)
      assert url_fields(middleware_server) == url_fields(initial_middleware_server)
      assert url_fields(init_server) == url_fields(initial_init_server)
    end

    test "gives an error page the URL of the requested page" do
      ETS.put(ChunkRegistryStub.ets_table_name(), {:page, ErrorPage1}, [])
      ETS.put(PageDigestRegistryStub.ets_table_name(), ErrorPage1, :dummy_error_page_1_digest)

      stub_page_module_resolver([Module67], %{403 => ErrorPage1})

      conn =
        request_page_data(Module67, "/hologram-test-fixtures-controller-module67/abc")

      assert conn.status == 403

      assert conn.resp_body =~ "path = /hologram-test-fixtures-controller-module67/abc"
    end
  end

  describe "handle_subsequent_page_request/2 ported functions" do
    setup do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module4, :dummy_module_4_digest)

      stub_page_module_resolver([Module4])
    end

    defp request_page_with_ported_functions_digest(extra_entries) do
      "/hologram-test-fixtures-runtime-controller-module4"
      |> subsequent_page_request_conn(%{}, extra_entries)
      |> handle_subsequent_page_request(Module4)
      |> Map.fetch!(:resp_body)
      |> Jason.decode!()
    end

    test "names the build's to a tab whose runtime defines others" do
      digest_term = "b0#{binary_to_hex("7766554433221100")}"
      response = request_page_with_ported_functions_digest(ported_functions_digest: digest_term)

      assert response["type"] == "page"
      assert response["portedFunctions"] == ["Kernel.inspect/2", "String.trim/1"]
    end

    test "names none to a tab whose runtime defines the same" do
      digest_term = "b0#{binary_to_hex("0011223344556677")}"
      response = request_page_with_ported_functions_digest(ported_functions_digest: digest_term)

      assert response["type"] == "page"
      refute Map.has_key?(response, "portedFunctions")
    end

    # A tab of an earlier release.
    test "names none to a tab that sends no digest" do
      response = request_page_with_ported_functions_digest([])

      assert response["type"] == "page"
      refute Map.has_key?(response, "portedFunctions")
    end
  end

  describe "handle_subsequent_page_request/2 prefetch" do
    setup do
      ETS.put(PageDigestRegistryStub.ets_table_name(), ErrorPage5, "digest-#{ErrorPage5}")
      ETS.put(ChunkRegistryStub.ets_table_name(), {:page, ErrorPage5}, [])
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module14, :dummy_module_14_digest)
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module20, :dummy_module_20_digest)

      stub_page_module_resolver([Module14], %{403 => ErrorPage5})

      Phoenix.PubSub.subscribe(
        Hologram.PubSub,
        Realtime.instance_announce_topic("test-instance-id")
      )

      :ok
    end

    defp request_module_14(client_claimed_sub_keys, extra_entries) do
      body = page_request_body("test-instance-id", client_claimed_sub_keys, extra_entries)

      :post
      |> conn_with_parsed_json(
        "/hologram-test-fixtures-controller-module14",
        body,
        %{}
      )
      |> handle_subsequent_page_request(Module14)
    end

    defp request_module_20(extra_entries) do
      "/hologram-test-fixtures-controller-module20"
      |> subsequent_page_request_conn(%{}, extra_entries)
      |> handle_subsequent_page_request(Module20)
    end

    defp request_module_67(extra_entries) do
      "/hologram-test-fixtures-controller-module67/abc"
      |> subsequent_page_request_conn(%{}, extra_entries)
      |> handle_subsequent_page_request(Module67)
    end

    test "asks for no replacement for a prefetched page" do
      conn = request_module_14([], prefetch?: true)

      assert conn.status == 200
      refute_received {:replace_subscriptions, _new_sub_keys, _authorizing_user_id}
    end

    test "carries the receipt adds and drops of a prefetched page" do
      conn = request_module_14([{:room_dropped, "page"}], prefetch?: true)

      response = Jason.decode!(conn.resp_body)

      channels =
        response["subReceiptAdds"]
        |> Jason.encode!()
        |> Deserializer.deserialize()
        |> Enum.map(fn {channel, cid, _receipt_token} -> {channel, cid} end)
        |> Enum.sort()

      assert channels == [
               {:room_component, "my_component"},
               {:room_layout, "layout"},
               {:room_page, "page"}
             ]

      assert response["subReceiptDrops"] == serialized_term([{:room_dropped, "page"}])
    end

    test "carries a receipt for a claimed key too when the run changed the user" do
      body =
        page_request_body("test-instance-id", [{:room_error_page, "page"}], prefetch?: true)

      conn =
        :post
        |> conn_with_parsed_json(
          "/hologram-test-fixtures-controller-module67/abc",
          body,
          %{}
        )
        |> handle_subsequent_page_request(Module67)

      assert [{:room_error_page, "page", receipt_token}] =
               conn.resp_body
               |> Jason.decode!()
               |> Map.fetch!("subReceiptAdds")
               |> Jason.encode!()
               |> Deserializer.deserialize()

      assert {:ok, %Receipt{user_id: 7}} = Receipt.verify(receipt_token)
    end

    test "carries no receipt for a claimed key when the run left the user alone" do
      conn = request_module_14([{:room_page, "page"}], prefetch?: true)

      channels =
        conn.resp_body
        |> Jason.decode!()
        |> Map.fetch!("subReceiptAdds")
        |> Jason.encode!()
        |> Deserializer.deserialize()
        |> Enum.map(fn {channel, _cid, _receipt_token} -> channel end)
        |> Enum.sort()

      assert channels == [:room_component, :room_layout]
    end

    test "asks for no replacement for an error page rendered for a prefetch" do
      conn = request_module_67(prefetch?: true)

      assert conn.status == 403
      refute_received {:replace_subscriptions, _new_sub_keys, _authorizing_user_id}
    end

    test "still fires the broadcasts of a prefetched run" do
      Phoenix.PubSub.subscribe(
        Hologram.PubSub,
        Realtime.identity_topic(:instance, "test-instance-id")
      )

      request_module_67(prefetch?: true)

      assert_received {:broadcast_action, _channel, :init_action, _params, _excluded_identities}
    end

    test "asks for a replacement without the flag" do
      request_module_14([], [])

      assert_received {:replace_subscriptions, new_sub_keys, nil}

      assert Enum.sort(new_sub_keys) == [
               {:room_component, "my_component"},
               {:room_layout, "layout"},
               {:room_page, "page"}
             ]
    end

    test "asks for a replacement for an error page without the flag" do
      request_module_67([])

      assert_received {:replace_subscriptions, [{:room_error_page, "page"}], 7}
    end

    test "asks for a numbered replacement, then its copies, when the request has a number" do
      time_before = System.system_time(:millisecond)
      request_module_20(switch_number: "i20")
      time_after = System.system_time(:millisecond)

      assert [
               {:replace_subscriptions, subscriptions, nil, 20, nil},
               {:replace_subscriptions, %MapSet{} = copied_sub_keys, nil, 20},
               {:replace_subscriptions, %MapSet{} = copied_sub_keys, nil}
             ] = subscription_replacements()

      assert [{{:room_layout, "layout"}, valid_from}, {{:room_page2, "page"}, valid_from}] =
               Enum.sort(subscriptions)

      assert valid_from in time_before..time_after
      assert copied_sub_keys == MapSet.new([{:room_layout, "layout"}, {:room_page2, "page"}])
    end

    test "asks for a numbered replacement for an error page when the request has a number" do
      request_module_67(switch_number: "i20")

      assert_received {:replace_subscriptions, [{{:room_error_page, "page"}, _valid_from}], 7, 20,
                       nil}
    end

    test "passes on the last grant the client had heard of" do
      request_module_20([switch_number: "i20"] ++ last_grant_entries("i15"))

      assert [
               {:replace_subscriptions, _subscriptions, nil, 20, {"test-handshake-id", 15}},
               {:replace_subscriptions, %MapSet{}, nil, 20},
               {:replace_subscriptions, %MapSet{}, nil}
             ] = subscription_replacements()
    end

    test "takes a last grant with a missing or malformed part for none" do
      handshake_id = "b0#{binary_to_hex("test-handshake-id")}"

      Enum.each(
        [
          [last_grant_id: "i15"],
          [stream_handshake_id: handshake_id],
          [last_grant_id: "f15.5", stream_handshake_id: handshake_id],
          [last_grant_id: "b0#{binary_to_hex("15")}", stream_handshake_id: handshake_id],
          [last_grant_id: "i15", stream_handshake_id: "i1"]
        ],
        fn entries ->
          request_module_20([switch_number: "i20"] ++ entries)

          assert_received {:replace_subscriptions, _subscriptions, nil, 20, nil}
        end
      )
    end

    # The first stream of the tab hasn't opened yet.
    test "hands on a last grant that names no stream" do
      request_module_20(switch_number: "i20", last_grant_id: "i0", stream_handshake_id: "b")

      assert_received {:replace_subscriptions, _subscriptions, nil, 20, {"", 0}}
    end

    test "asks for a replacement with no number when the request has none" do
      request_module_20([])

      assert_received {:replace_subscriptions, sub_keys, nil}
      assert is_list(sub_keys)

      refute_received {:replace_subscriptions, _sub_keys, _user_id, _switch_number, _last_grant}
      refute_received {:replace_subscriptions, _sub_keys, _user_id, _switch_number}
      refute_received {:replace_subscriptions, _sub_keys, _user_id}
    end

    test "takes a number that isn't an integer for none" do
      Enum.each(["f20.5", "b0#{binary_to_hex("20")}", "anil"], fn serialized_number ->
        request_module_20(switch_number: serialized_number)

        assert_received {:replace_subscriptions, sub_keys, nil}
        assert is_list(sub_keys)

        refute_received {:replace_subscriptions, _sub_keys, _user_id, _switch_number, _last_grant}
        refute_received {:replace_subscriptions, _sub_keys, _user_id, _switch_number}
        refute_received {:replace_subscriptions, _sub_keys, _user_id}
      end)
    end

    test "asks for no replacement for a prefetched page with a number" do
      request_module_14([], prefetch?: true, switch_number: "i20")

      refute_received {:replace_subscriptions, _sub_keys, _user_id, _switch_number, _last_grant}
      refute_received {:replace_subscriptions, _sub_keys, _user_id, _switch_number}
      refute_received {:replace_subscriptions, _sub_keys, _user_id}
    end

    test "leaves the bindings of the page requested last when its request is handled first" do
      :ok = SubscriptionRegistry.register_connection("test-instance-id", self())

      request_module_20(switch_number: "i20")
      request_module_14([], switch_number: "i10")

      assert [_newer_sub_keys, _older_sub_keys] =
               apply_subscription_replacements("test-instance-id")

      assert SubscriptionRegistry.bindings_of("test-instance-id") == %{
               {:room_layout, "layout"} => nil,
               {:room_page2, "page"} => nil
             }
    end

    test "keeps applying the changes of a command that started before the prefetch" do
      :ok = SubscriptionRegistry.register_connection("test-instance-id", self())

      SubscriptionRegistry.replace_bindings("test-instance-id", [{:room_a, "page"}], nil)
      mark_replaced_at("test-instance-id", System.system_time(:millisecond) - 60_000)

      started_at = System.system_time(:millisecond) - 1_000

      request_module_14([{:room_a, "page"}], prefetch?: true)
      apply_subscription_replacements("test-instance-id")

      assert SubscriptionRegistry.apply_deltas(
               "test-instance-id",
               [{:room_b, "page"}],
               [{:room_a, "page"}],
               nil,
               started_at
             ) == {[{:room_b, "page"}], [{:room_a, "page"}]}

      assert SubscriptionRegistry.bindings_of("test-instance-id") == %{{:room_b, "page"} => nil}
    end
  end

  describe "handle_subsequent_page_request/2 removed subscriptions" do
    setup do
      :ok =
        Phoenix.PubSub.subscribe(
          Hologram.PubSub,
          Realtime.instance_announce_topic("test-instance-id")
        )

      [
        removals:
          for identity <- [
                instance: "test-instance-id",
                session: @hologram_session_id,
                user: 7
              ],
              removal <- [
                fn -> Realtime.unsubscribe(identity, :room_a, "page") end,
                fn -> Realtime.unsubscribe_all(identity, :room_a) end
              ] do
            removal
          end
      ]
    end

    test "leaves out a subscription init/3 removes after subscribing", %{removals: removals} do
      for removal <- removals do
        response =
          request_subscribing_page(fn server ->
            new_server = put_subscription(server, :room_a)
            removal.()

            new_server
          end)

        assert sub_receipt_adds(response) == []
        assert_receive {:replace_subscriptions, [], 7}

        :ets.delete_all_objects(Tombstone.ets_table_name())
      end
    end

    test "leaves out a subscription another process removed before init/3 subscribes", %{
      removals: removals
    } do
      for removal <- removals do
        response =
          request_subscribing_page(fn server ->
            removal
            |> Task.async()
            |> Task.await()

            put_subscription(server, :room_a)
          end)

        assert sub_receipt_adds(response) == []
        assert_receive {:replace_subscriptions, [], 7}

        :ets.delete_all_objects(Tombstone.ets_table_name())
      end
    end

    test "keeps a subscription init/3 removes before subscribing", %{removals: removals} do
      for removal <- removals do
        response =
          request_subscribing_page(fn server ->
            removal.()
            put_subscription(server, :room_a)
          end)

        assert [{:room_a, "page", token}] = sub_receipt_adds(response)

        assert {[_binding], [_receipt]} =
                 verify_and_refresh_receipts([token], "test-instance-id", @hologram_session_id, 7)

        assert_receive {:replace_subscriptions, [{:room_a, "page"}], 7}

        :ets.delete_all_objects(Tombstone.ets_table_name())
      end
    end

    test "leaves out a subscription init/3 removes again after subscribing anew", %{
      removals: removals
    } do
      for removal <- removals do
        response =
          request_subscribing_page(fn server ->
            removal.()
            new_server = put_subscription(server, :room_a)
            removal.()

            new_server
          end)

        assert sub_receipt_adds(response) == []

        :ets.delete_all_objects(Tombstone.ets_table_name())
      end
    end

    test "keeps the other subscriptions" do
      response =
        request_subscribing_page(fn server ->
          new_server =
            server
            |> put_subscription(:room_a)
            |> put_subscription(:room_b)

          Realtime.unsubscribe({:user, 7}, :room_a, "page")

          new_server
        end)

      assert [{:room_b, "page", _token}] = sub_receipt_adds(response)
      assert_receive {:replace_subscriptions, [{:room_b, "page"}], 7}
    end

    test "keeps a subscription removed before the request started" do
      removed_at = System.system_time(:millisecond) - 1

      Tombstone.insert({{:user, 7}, :room_a, "page"}, removed_at)
      Tombstone.insert({{:session, @hologram_session_id}, :room_a}, removed_at)

      response = request_subscribing_page(&put_subscription(&1, :room_a))

      assert [{:room_a, "page", _token}] = sub_receipt_adds(response)
      assert_receive {:replace_subscriptions, [{:room_a, "page"}], 7}
    end

    test "gives a removed subscription the client claims as a drop" do
      response =
        request_subscribing_page(
          fn server ->
            new_server = put_subscription(server, :room_a)
            Realtime.unsubscribe({:user, 7}, :room_a, "page")

            new_server
          end,
          [{:room_a, "page"}]
        )

      assert sub_receipt_adds(response) == []
      assert response["subReceiptDrops"] == serialized_term([{:room_a, "page"}])
    end

    test "gives a claimed subscription with a tombstone a fresh receipt that verifies" do
      response =
        request_subscribing_page(
          fn server ->
            Realtime.unsubscribe({:user, 7}, :room_a, "page")
            put_subscription(server, :room_a)
          end,
          [{:room_a, "page"}]
        )

      assert [{:room_a, "page", token}] = sub_receipt_adds(response)
      assert response["subReceiptDrops"] == serialized_term([])

      assert {[_binding], [_receipt]} =
               verify_and_refresh_receipts([token], "test-instance-id", @hologram_session_id, 7)
    end

    test "gives a claimed subscription without a tombstone no receipt" do
      response = request_subscribing_page(&put_subscription(&1, :room_a), [{:room_a, "page"}])

      assert sub_receipt_adds(response) == []
      assert response["subReceiptDrops"] == serialized_term([])
    end

    # A command's delete_subscription leaves only the plain tombstone.
    test "keeps a subscription a command deleted during the request" do
      key = {{:instance, "test-instance-id"}, :room_a, "page"}

      response =
        request_subscribing_page(fn server ->
          Tombstone.insert(key, System.system_time(:millisecond) + 5)
          put_subscription(server, :room_a)
        end)

      assert [{:room_a, "page", token}] = sub_receipt_adds(response)

      assert {[_binding], [_receipt]} =
               verify_and_refresh_receipts([token], "test-instance-id", @hologram_session_id, 7)
    end

    test "doesn't echo a broadcast to a removed subscription" do
      response =
        request_subscribing_page(fn server ->
          new_server =
            server
            |> put_subscription(:room_a)
            |> put_broadcast(:room_a, :test_action)

          Realtime.unsubscribe({:user, 7}, :room_a, "page")

          new_server
        end)

      refute Jason.encode!(response) =~ "test_action"
    end

    test "leaves out a subscription another process removed between init/3's own removal and subscribe" do
      response =
        request_subscribing_page(fn server ->
          Realtime.unsubscribe({:user, 7}, :room_a, "page")

          # Lets the clock move on, so that the second removal is the later one.
          Process.sleep(2)

          fn -> Realtime.unsubscribe_all({:session, @hologram_session_id}, :room_a) end
          |> Task.async()
          |> Task.await()

          put_subscription(server, :room_a)
        end)

      assert sub_receipt_adds(response) == []
    end

    test "leaves out a subscription another process removed before init/3's own removal", %{
      removals: removals
    } do
      for removal <- removals, own_removal <- removals, removal != own_removal do
        response =
          request_subscribing_page(fn server ->
            removal
            |> Task.async()
            |> Task.await()

            # Lets the clock move on, so that the own removal is the later one.
            Process.sleep(2)

            own_removal.()
            put_subscription(server, :room_a)
          end)

        assert sub_receipt_adds(response) == []
        assert_receive {:replace_subscriptions, [], 7}

        :ets.delete_all_objects(Tombstone.ets_table_name())
      end
    end

    test "keeps a subscription init/3 removes for a user before it subscribes and logs them in" do
      response =
        request_subscribing_page(fn server ->
          Realtime.unsubscribe({:user, 8}, :room_a, "page")

          server
          |> put_subscription(:room_a)
          |> put_user_id(8)
        end)

      assert [{:room_a, "page", token}] = sub_receipt_adds(response)

      assert {[_binding], [_receipt]} =
               verify_and_refresh_receipts([token], "test-instance-id", @hologram_session_id, 8)
    end

    test "signs the receipt as of the start of the request" do
      test_pid = self()

      time_before = System.system_time(:millisecond)

      response =
        request_subscribing_page(fn server ->
          send(test_pid, {:init_run_at, System.system_time(:millisecond)})
          Process.sleep(5)

          put_subscription(server, :room_a)
        end)

      assert_received {:init_run_at, init_run_at}

      assert [{:room_a, "page", token}] = sub_receipt_adds(response)
      assert {:ok, %Receipt{created_at: created_at}} = Receipt.verify(token)
      assert created_at in time_before..init_run_at

      Realtime.unsubscribe({:user, 7}, :room_a, "page")

      assert verify_and_refresh_receipts([token], "test-instance-id", @hologram_session_id, 7) ==
               {[], []}
    end

    test "doesn't sign the receipt past init/3's removal of another user's subscription" do
      test_pid = self()

      response =
        request_subscribing_page(fn server ->
          send(test_pid, {:init_run_at, System.system_time(:millisecond)})
          Process.sleep(5)

          Realtime.unsubscribe({:user, 8}, :room_a, "page")
          put_subscription(server, :room_a)
        end)

      assert_received {:init_run_at, init_run_at}

      assert [{:room_a, "page", token}] = sub_receipt_adds(response)
      assert {:ok, %Receipt{created_at: created_at}} = Receipt.verify(token)
      assert created_at <= init_run_at
    end

    test "starts with no notes of the removals an earlier request made" do
      request_subscribing_page(fn server ->
        Realtime.unsubscribe({:user, 7}, :room_a, "page")
        server
      end)

      assert map_size(RemovalNotes.get({:room_a, "page"})) == 1

      request_subscribing_page(& &1)

      assert RemovalNotes.get({:room_a, "page"}) == %{}
    end

    test "sends the time a subscription is valid from, past init/3's own removal" do
      test_pid = self()

      request_subscribing_page(
        fn server ->
          Process.sleep(5)
          Realtime.unsubscribe({:user, 7}, :room_a, "page")
          send(test_pid, {:notes, RemovalNotes.get({:room_a, "page"})})

          server
          |> put_subscription(:room_a)
          |> put_subscription(:room_b)
        end,
        [],
        switch_number: "i20"
      )

      assert_received {:notes, notes}
      assert [removed_at] = Map.values(notes)

      assert_received {:replace_subscriptions, subscriptions, 7, 20, nil}

      assert %{{:room_a, "page"} => room_a_valid_from, {:room_b, "page"} => room_b_valid_from} =
               Map.new(subscriptions)

      assert room_a_valid_from == removed_at + 1
      assert room_b_valid_from < removed_at
    end

    test "leaves out a removed subscription of an error page" do
      stub_page_module_resolver([Module115], %{403 => ErrorPage5})
      ETS.put(ChunkRegistryStub.ets_table_name(), {:page, ErrorPage5}, [])
      ETS.put(PageDigestRegistryStub.ets_table_name(), ErrorPage5, "digest-#{ErrorPage5}")

      deny = &put_status(&1, :forbidden)

      assert [{:room_error_page, "page", _token}] =
               sub_receipt_adds(request_subscribing_page(deny))

      response =
        request_subscribing_page(fn server ->
          fn -> Realtime.unsubscribe({:user, 7}, :room_error_page, "page") end
          |> Task.async()
          |> Task.await()

          deny.(server)
        end)

      assert sub_receipt_adds(response) == []
    end

    test "leaves out a removed subscription on a first page load too" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module115, :dummy_module_115_digest)

      session = Map.merge(@session, %{hologram_user_id: 7})

      for {identity, room} <- [
            {{:session, @hologram_session_id}, :room_a},
            {{:user, 7}, :room_b}
          ] do
        Process.put(Module115, fn server ->
          new_server =
            server
            |> put_subscription(room)
            |> put_subscription(:room_kept)

          Realtime.unsubscribe(identity, room, "page")

          new_server
        end)

        conn =
          :get
          |> Plug.Test.conn("/hologram-test-fixtures-controller-module115")
          |> Plug.Test.init_test_session(session)
          |> handle_initial_page_request(Module115)

        assert [{:room_kept, "page", _token}] = boot_data_term(conn.resp_body, "subReceiptAdds")
      end
    end
  end

  describe "handle_subscriptions_request/1" do
    setup do
      Phoenix.PubSub.subscribe(
        Hologram.PubSub,
        Realtime.instance_announce_topic("test-instance-id")
      )

      [session: %{hologram_session_id: "test-session-id", hologram_user_id: "test-user-id"}]
    end

    defp register_bound_connection(session_id, user_id) do
      :ok = SubscriptionRegistry.register_connection("test-instance-id", self())
      :ok = SubscriptionRegistry.update_identity("test-instance-id", self(), session_id, user_id)

      SubscriptionRegistry.replace_bindings("test-instance-id", [{:room_left, "page"}], user_id)
    end

    test "asks the connection to replace its bindings with the ones the receipts name", %{
      session: session
    } do
      receipt = Receipt.issue(:room_a, "page", "test-instance-id", "test-user-id")
      conn = post_subscriptions("test-instance-id", session, [receipt])

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 204
      assert conn.resp_body == ""

      assert_received {:replace_subscriptions, [{:room_a, "page"}], "test-user-id"}
      refute_received {:replace_subscriptions, _new_sub_keys, _authorizing_user_id}
    end

    test "leaves the replacement to the connection when it is on this node", %{session: session} do
      register_bound_connection("test-session-id", "test-user-id")

      receipt = Receipt.issue(:room_a, "page", "test-instance-id", "test-user-id")
      conn = post_subscriptions("test-instance-id", session, [receipt])

      assert conn.status == 204

      assert SubscriptionRegistry.bindings_of("test-instance-id") == %{
               {:room_left, "page"} => "test-user-id"
             }

      assert_received {:replace_subscriptions, [{:room_a, "page"}], "test-user-id"}
      refute_received {:replace_subscriptions, _new_sub_keys, _authorizing_user_id}
    end

    test "asks for a numbered replacement, then its copies, when the request has a number", %{
      session: session
    } do
      receipt = Receipt.issue(:room_a, "page", "test-instance-id", "test-user-id", 123)
      post_subscriptions("test-instance-id", session, [receipt], [switch_number_entry("i20")])

      assert subscription_replacements() == [
               {:replace_subscriptions, [{{:room_a, "page"}, 123}], "test-user-id", 20, nil},
               {:replace_subscriptions, MapSet.new([{:room_a, "page"}]), "test-user-id", 20},
               {:replace_subscriptions, MapSet.new([{:room_a, "page"}]), "test-user-id"}
             ]
    end

    test "passes on the last grant the client had heard of", %{session: session} do
      extra_entries =
        Enum.map([switch_number: "i20"] ++ last_grant_entries("i15"), &string_key_entry/1)

      post_subscriptions("test-instance-id", session, [], extra_entries)

      assert_received {:replace_subscriptions, [], "test-user-id", 20, {"test-handshake-id", 15}}
    end

    test "takes a number that isn't an integer for none", %{session: session} do
      receipt = Receipt.issue(:room_a, "page", "test-instance-id", "test-user-id")

      Enum.each(["f20.5", "b0#{binary_to_hex("20")}", "anil"], fn serialized_number ->
        post_subscriptions("test-instance-id", session, [receipt], [
          switch_number_entry(serialized_number)
        ])

        assert_received {:replace_subscriptions, [{:room_a, "page"}], "test-user-id"}
        refute_received {:replace_subscriptions, _sub_keys, _user_id, _switch_number, _last_grant}
        refute_received {:replace_subscriptions, _sub_keys, _user_id, _switch_number}
        refute_received {:replace_subscriptions, _sub_keys, _user_id}
      end)
    end

    test "leaves the bindings it asked for when an older page request is handled after it", %{
      session: session
    } do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module14, :dummy_module_14_digest)
      register_bound_connection("test-session-id", "test-user-id")

      receipt = Receipt.issue(:room_a, "page", "test-instance-id", "test-user-id")
      post_subscriptions("test-instance-id", session, [receipt], [switch_number_entry("i20")])

      "/hologram-test-fixtures-controller-module14"
      |> subsequent_page_request_conn(session, switch_number: "i10")
      |> handle_subsequent_page_request(Module14)

      assert [[{:room_a, "page"}], _older_sub_keys] =
               apply_subscription_replacements("test-instance-id")

      assert SubscriptionRegistry.bindings_of("test-instance-id") == %{
               {:room_a, "page"} => "test-user-id"
             }
    end

    test "tags the binding of an anonymous receipt with the current user", %{session: session} do
      receipt = Receipt.issue(:room_a, "page", "test-instance-id", nil)
      post_subscriptions("test-instance-id", session, [receipt])

      assert_received {:replace_subscriptions, [{:room_a, "page"}], "test-user-id"}
    end

    test "leaves out tampered, other-instance, other-user and tombstoned receipts", %{
      session: session
    } do
      tombstoned = Receipt.issue(:room_tombstoned, "page", "test-instance-id", "test-user-id")
      {:ok, %Receipt{created_at: created_at}} = Receipt.verify(tombstoned)

      Tombstone.insert(
        {{:instance, "test-instance-id"}, :room_tombstoned, "page"},
        created_at + 1
      )

      receipts = [
        "forged-token-not-a-valid-signature",
        Receipt.issue(:room_other_instance, "page", "other-instance-id", "test-user-id"),
        Receipt.issue(:room_other_user, "page", "test-instance-id", "other-user-id"),
        tombstoned,
        Receipt.issue(:room_a, "page", "test-instance-id", "test-user-id")
      ]

      conn = post_subscriptions("test-instance-id", session, receipts)

      assert conn.status == 204
      assert_received {:replace_subscriptions, [{:room_a, "page"}], "test-user-id"}
    end

    test "names the keys refused for a tombstone in a numbered replacement only", %{
      session: session
    } do
      tombstoned =
        Receipt.issue(:room_tombstoned, "page", "test-instance-id", "test-user-id", 123)

      Tombstone.insert({{:user, "test-user-id"}, :room_tombstoned}, 123)

      # The other refused ones aren't the tab's own, so it isn't told of them.
      receipts = [
        "forged-token-not-a-valid-signature",
        Receipt.issue(:room_other_instance, "page", "other-instance-id", "test-user-id"),
        Receipt.issue(:room_other_user, "page", "test-instance-id", "other-user-id"),
        tombstoned,
        Receipt.issue(:room_a, "page", "test-instance-id", "test-user-id", 123)
      ]

      post_subscriptions("test-instance-id", session, receipts, [switch_number_entry("i20")])

      assert subscription_replacements() == [
               {:replace_subscriptions,
                [{{:room_tombstoned, "page"}, nil}, {{:room_a, "page"}, 123}], "test-user-id", 20,
                nil},
               {:replace_subscriptions, MapSet.new([{:room_a, "page"}]), "test-user-id", 20},
               {:replace_subscriptions, MapSet.new([{:room_a, "page"}]), "test-user-id"}
             ]

      refute_received {:drop_sub_receipts, _sub_keys}
    end

    test "asks for an empty set when there are no receipts", %{session: session} do
      conn = post_subscriptions("test-instance-id", session, [])

      assert conn.status == 204
      assert_received {:replace_subscriptions, [], "test-user-id"}
    end

    test "returns 401 when the session has no Hologram session_id" do
      conn = post_subscriptions("test-instance-id", %{}, [])

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 401
      assert conn.resp_body == "Unauthorized"
      refute_received {:replace_subscriptions, _new_sub_keys, _authorizing_user_id}
    end

    test "returns 403 for an instance of another session and asks for no replacement", %{
      session: session
    } do
      register_bound_connection("other-session-id", "test-user-id")

      {conn, log} =
        with_log(fn -> post_subscriptions("test-instance-id", session, []) end)

      assert conn.halted == true
      assert conn.status == 403
      assert conn.resp_body == "Forbidden"
      assert log =~ "Subscriptions request instance_id mismatch"

      refute_received {:replace_subscriptions, _new_sub_keys, _authorizing_user_id}
    end

    test "lets through a change of user the stream hasn't recorded yet", %{session: session} do
      register_bound_connection("test-session-id", nil)

      receipt = Receipt.issue(:room_a, "page", "test-instance-id", "test-user-id")
      conn = post_subscriptions("test-instance-id", session, [receipt])

      assert conn.status == 204

      assert_received {:replace_subscriptions, [{:room_a, "page"}], "test-user-id"}
    end

    test "returns 400 when the payload is malformed" do
      "receipts"
      |> malformed_payload_entries("b0#{binary_to_hex("receipt")}")
      |> Enum.each(fn entries ->
        conn =
          :post
          |> conn_with_parsed_json(
            "/hologram/subscriptions",
            [4, %{"t" => "m", "d" => entries}],
            %{hologram_session_id: "test-session-id"}
          )
          |> handle_subscriptions_request()

        assert conn.halted == true
        assert conn.status == 400
        assert conn.resp_body == "Bad Request"
      end)
    end

    test "returns 400 and logs the reason when the body can't be decoded" do
      entries = [
        ["ainstance_id", "b0#{binary_to_hex("test-instance-id")}"],
        instance_token_entry("test-instance-id"),
        ["areceipts", %{"t" => "l", "d" => []}]
      ]

      assert_undecodable_body_refused(entries, fn body ->
        :post
        |> conn_with_parsed_json("/hologram/subscriptions", body, %{
          hologram_session_id: "test-session-id"
        })
        |> handle_subscriptions_request()
      end)
    end

    test "returns 400 to a payload that reads as a struct", %{
      session: session
    } do
      parsed_json =
        "test-instance-id"
        |> handshake_request_body([])
        |> struct_payload()

      {conn, log} =
        with_log(fn ->
          :post
          |> conn_with_parsed_json("/hologram/subscriptions", parsed_json, session)
          |> handle_subscriptions_request()
        end)

      assert conn.status == 400
      assert log =~ "request payload is a struct"
    end

    test "returns 403 without the token of the instance and asks for no replacement", %{
      session: session
    } do
      for token <- wrong_instance_tokens() do
        parsed_json =
          "test-instance-id"
          |> handshake_request_body([])
          |> replace_instance_token(token)

        {conn, log} =
          with_log(fn ->
            :post
            |> conn_with_parsed_json("/hologram/subscriptions", parsed_json, session)
            |> handle_subscriptions_request()
          end)

        assert conn.status == 403
        assert log =~ "Subscriptions request instance_id mismatch"
        refute_received {:replace_subscriptions, _sub_keys, _user_id}
      end
    end
  end

  describe "handle_sync_request/1" do
    setup do
      Phoenix.PubSub.subscribe(
        Hologram.PubSub,
        Realtime.instance_announce_topic("test-instance-id")
      )

      :ok
    end

    defp post_sync(body, opts \\ []) do
      body
      |> Jason.encode!()
      |> sync_conn(opts)
      |> handle_sync_request()
    end

    # A sync request as the browser sends it: its body unread, with no content type.
    defp sync_conn(json, opts \\ []) do
      session = Keyword.get(opts, :session, @session)
      csrf_token = Keyword.get(opts, :csrf_token, @masked_csrf_token)
      seal = Keyword.get(opts, :seal)

      seal_headers = if seal, do: [{"x-hologram-user-seal", seal}], else: []

      :post
      |> Plug.Test.conn("/hologram/sync", json)
      |> Plug.Test.init_test_session(session)
      |> Plug.Conn.put_req_header("x-csrf-token", csrf_token)
      |> Map.update!(:req_headers, &(seal_headers ++ &1))
    end

    # The JSON of a sync request, padded with spaces to take the given number of bytes.
    defp sync_json_of_size(size) do
      sync_body()
      |> Jason.encode!()
      |> String.pad_trailing(size)
    end

    # A sync request whose token is for another session than the one it comes with.
    defp post_refused_sync(session, seal) do
      {another_masked_token, _another_unmasked_token} = CSRFProtection.generate_tokens()

      {conn, _log} =
        with_log(fn ->
          post_sync(sync_body(), session: session, csrf_token: another_masked_token, seal: seal)
        end)

      conn
    end

    defp sync_body(overrides \\ %{}) do
      Map.merge(
        %{
          "instance_id" => "test-instance-id",
          "instance_token" => InstanceToken.issue("test-instance-id"),
          "number" => 3,
          "ops" => [["release", "my_key"]],
          "replaces" => [1, 2],
          "token" => "my_token"
        },
        overrides
      )
    end

    test "passes the ops on to the stream of the instance" do
      args = serialized_term(["shoes"])

      ops = [
        ["release", "key_1"],
        ["subscribe", "key_2", "MyApp.Page", "products", args]
      ]

      conn = post_sync(sync_body(%{"ops" => ops}))

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 204
      assert conn.resp_body == ""

      {:ok, request} = SyncRequest.encode(3, [1, 2], ops)
      assert_received {:sync_request, "my_token", ^request}
    end

    test "names the identity" do
      conn = post_sync(sync_body())

      assert Plug.Conn.get_resp_header(conn, "hologram-identity-tag") == [
               Session.identity_tag(conn)
             ]
    end

    test "passes the ops on when the caller owns the instance" do
      :ok = SubscriptionRegistry.register_connection("test-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity(
          "test-instance-id",
          self(),
          @session[:hologram_session_id],
          nil
        )

      assert post_sync(sync_body()).status == 204
      assert_received {:sync_request, "my_token", _request}
    end

    test "returns 403 when the CSRF token validation fails" do
      {another_masked_token, _another_unmasked_token} = CSRFProtection.generate_tokens()

      {conn, log} =
        with_log(fn -> post_sync(sync_body(), csrf_token: another_masked_token) end)

      assert conn.halted == true
      assert conn.status == 403
      assert conn.resp_body == "Forbidden"
      assert log =~ "CSRF token validation failed"
      refute_received {:sync_request, _token, _request}
    end

    test "gives a CSRF rejection sealed for the current user a token for the session it leaves" do
      conn = post_refused_sync(@session, seal_of(@session))

      assert conn.status == 403
      assert conn.resp_body == "Forbidden"

      assert [csrf_token] = Plug.Conn.get_resp_header(conn, "hologram-csrf-token")
      session_csrf_token = Plug.Conn.get_session(conn, @csrf_token_session_key)

      assert CSRFProtection.validate_token(session_csrf_token, csrf_token)
      assert Plug.Conn.get_resp_header(conn, "hologram-user-changed") == []
      refute_received {:sync_request, _token, _request}
    end

    test "gives a CSRF rejection sealed for the current user a token when its session had none" do
      session = %{hologram_session_id: @hologram_session_id, hologram_user_id: 7}

      conn = post_refused_sync(session, seal_of(session))

      assert [csrf_token] = Plug.Conn.get_resp_header(conn, "hologram-csrf-token")
      session_csrf_token = Plug.Conn.get_session(conn, @csrf_token_session_key)

      assert is_binary(session_csrf_token)
      assert CSRFProtection.validate_token(session_csrf_token, csrf_token)
    end

    test "keeps the identity tag and the seal on a CSRF rejection that recovers" do
      conn = post_refused_sync(@session, seal_of(@session))

      assert Plug.Conn.get_resp_header(conn, "hologram-identity-tag") == [
               identity_tag_of(@session)
             ]

      assert [seal] = Plug.Conn.get_resp_header(conn, "hologram-user-seal")
      assert compare_seal(seal, @session) == :same_user
    end

    test "tells a CSRF rejection sealed for another user that the user changed" do
      seal = seal_of(Map.put(@session, :hologram_user_id, 7))

      conn = post_refused_sync(@session, seal)

      assert conn.status == 403
      assert Plug.Conn.get_resp_header(conn, "hologram-user-changed") == ["true"]
      assert Plug.Conn.get_resp_header(conn, "hologram-csrf-token") == []
    end

    test "gives a CSRF rejection with no seal neither a token nor a user change" do
      conn = post_refused_sync(@session, nil)

      assert conn.status == 403
      assert Plug.Conn.get_resp_header(conn, "hologram-csrf-token") == []
      assert Plug.Conn.get_resp_header(conn, "hologram-user-changed") == []
    end

    test "gives a CSRF rejection with an invalid seal neither a token nor a user change" do
      conn = post_refused_sync(@session, "my_invalid_seal")

      assert conn.status == 403
      assert Plug.Conn.get_resp_header(conn, "hologram-csrf-token") == []
      assert Plug.Conn.get_resp_header(conn, "hologram-user-changed") == []
    end

    test "gives a CSRF rejection of a request with no session neither a token nor a user change" do
      conn = post_refused_sync(%{}, seal_of(%{}))

      assert conn.status == 403
      assert Plug.Conn.get_resp_header(conn, "hologram-csrf-token") == []
      assert Plug.Conn.get_resp_header(conn, "hologram-user-changed") == []
    end

    test "gives an instance ownership rejection neither a token nor a user change" do
      :ok = SubscriptionRegistry.register_connection("test-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity("test-instance-id", self(), "other-session-id", nil)

      {conn, _log} = with_log(fn -> post_sync(sync_body(), seal: seal_of(@session)) end)

      assert conn.status == 403
      assert Plug.Conn.get_resp_header(conn, "hologram-csrf-token") == []
      assert Plug.Conn.get_resp_header(conn, "hologram-user-changed") == []
    end

    test "returns 403 when another session established the instance" do
      :ok = SubscriptionRegistry.register_connection("test-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity("test-instance-id", self(), "other-session-id", nil)

      {conn, log} = with_log(fn -> post_sync(sync_body()) end)

      assert conn.halted == true
      assert conn.status == 403
      assert conn.resp_body == "Forbidden"
      assert log =~ "instance_id cross-check failed"
      refute_received {:sync_request, _token, _request}
    end

    test "returns 403 naming the identity when the instance serves another user" do
      :ok = SubscriptionRegistry.register_connection("test-instance-id", self())

      :ok =
        SubscriptionRegistry.update_identity(
          "test-instance-id",
          self(),
          @session[:hologram_session_id],
          "other-user-id"
        )

      {conn, _log} = with_log(fn -> post_sync(sync_body()) end)

      assert conn.status == 403

      assert Plug.Conn.get_resp_header(conn, "hologram-identity-tag") == [
               Session.identity_tag(conn)
             ]

      refute_received {:sync_request, _token, _request}
    end

    # Newlines take twice the bytes in JSON that they take in the external format.
    test "passes on ops of over a megabyte of JSON behind a Plug.Parsers with a smaller limit" do
      ops = [["release", String.duplicate("\n", 600_000)]]

      json =
        %{"ops" => ops}
        |> sync_body()
        |> Jason.encode!()

      assert byte_size(json) > 1_200_000

      conn =
        json
        |> sync_conn()
        |> parse_body(10)
        |> handle_sync_request()

      assert conn.status == 204

      {:ok, request} = SyncRequest.encode(3, [1, 2], ops)
      assert_received {:sync_request, "my_token", ^request}
    end

    # A tab opened before a deploy that brought the unread bodies sends a content type.
    test "passes on the ops of a body Plug.Parsers parsed" do
      body = sync_body()

      conn =
        body
        |> Jason.encode!()
        |> sync_conn()
        |> Plug.Conn.put_req_header("content-type", "application/json")
        |> parse_body(1_000_000)

      assert conn.body_params == body

      assert handle_sync_request(conn).status == 204
      assert_received {:sync_request, "my_token", _request}
    end

    test "passes on the ops of a body of exactly the size limit" do
      conn =
        SyncRequest.max_body_size()
        |> sync_json_of_size()
        |> sync_conn()
        |> handle_sync_request()

      assert conn.status == 204
      assert_received {:sync_request, "my_token", _request}
    end

    test "returns 413 when the body is one byte over the size limit" do
      conn =
        (SyncRequest.max_body_size() + 1)
        |> sync_json_of_size()
        |> sync_conn()
        |> handle_sync_request()

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 413
      assert conn.resp_body == "Content Too Large"
      refute_received {:sync_request, _token, _request}
    end

    test "returns 413 when decoding the body takes too much memory" do
      # Only the calls of a loaded module are counted.
      Code.ensure_loaded!(SyncRequest)

      json = ~s({"ops":[) <> String.duplicate("{},", 2_600_000) <> "{}]}"
      assert byte_size(json) < SyncRequest.max_body_size()

      # Refused by the memory cap, before the size of the decoded body is checked.
      assert count_calls({SyncRequest, :too_big?, 1}, fn ->
               conn = handle_sync_request(sync_conn(json))

               assert conn.halted == true
               assert conn.status == 413
               assert conn.resp_body == "Content Too Large"
             end) == 0
    end

    test "decodes a big body in a process with a memory cap, and a small one in place" do
      # Only the calls of a loaded module are counted.
      Code.ensure_loaded!(CappedProcess)

      mfa = {CappedProcess, :run, 2}

      assert count_calls(mfa, fn ->
               handle_sync_request(sync_conn(sync_json_of_size(99_999)))
             end) == 0

      assert count_calls(mfa, fn ->
               handle_sync_request(sync_conn(sync_json_of_size(100_000)))
             end) == 1
    end

    test "returns 408 when the body stopped arriving" do
      conn =
        ""
        |> sync_conn()
        |> stall_body()
        |> handle_sync_request()

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 408
      assert conn.resp_body == "Request Timeout"
    end

    # The upload can take minutes, and the session may change meanwhile.
    test "reads the body before it fetches the session" do
      ""
      |> sync_conn()
      |> stall_body()
      |> handle_sync_request()

      assert {:messages, [:body_read, :session_fetched | _rest]} = Process.info(self(), :messages)
    end

    test "returns 403 when a body over the size limit comes with no valid CSRF token" do
      conn =
        (SyncRequest.max_body_size() + 1)
        |> sync_json_of_size()
        |> sync_conn(csrf_token: "")
        |> handle_sync_request()

      assert conn.status == 403
      assert conn.resp_body == "Forbidden"
    end

    test "decodes no body without a valid CSRF token" do
      # Only the calls of a loaded module are counted.
      Code.ensure_loaded!(CappedProcess)

      json = sync_json_of_size(100_000)

      assert count_calls({CappedProcess, :run, 2}, fn ->
               assert handle_sync_request(sync_conn(json, csrf_token: "")).status == 403
             end) == 0
    end

    test "returns 400 when the body isn't a JSON object" do
      for json <- ["", ~s({"ops":), "[]", "1", String.duplicate("a", 100_000)] do
        conn = handle_sync_request(sync_conn(json))

        assert conn.halted == true
        assert conn.state == :sent
        assert conn.status == 400
        assert conn.resp_body == "Bad Request"
      end

      refute_received {:sync_request, _token, _request}
    end

    test "returns 413 when the body is over the cap" do
      conn = post_sync(sync_body(%{"ops" => [["release", String.duplicate("a", 1_000_001)]]}))

      assert conn.halted == true
      assert conn.status == 413
      assert conn.resp_body == "Content Too Large"
      refute_received {:sync_request, _token, _request}
    end

    test "returns 413 when a body Plug.Parsers parsed is over the cap" do
      conn =
        %{"ops" => [["release", String.duplicate("a", 1_000_001)]]}
        |> sync_body()
        |> Jason.encode!()
        |> sync_conn()
        |> Plug.Conn.put_req_header("content-type", "application/json")
        |> parse_body(8_000_000)
        |> handle_sync_request()

      assert conn.halted == true
      assert conn.status == 413
      assert conn.resp_body == "Content Too Large"
      refute_received {:sync_request, _token, _request}
    end

    test "returns 400 when an op is one the session doesn't know" do
      conn = post_sync(sync_body(%{"ops" => [["release", "my_key"], ["my_op"]]}))

      assert conn.halted == true
      assert conn.status == 400
      assert conn.resp_body == "Bad Request"
      refute_received {:sync_request, _token, _request}
    end

    test "returns 400 when the body isn't a sync request" do
      bodies = [
        %{},
        %{"_json" => []},
        sync_body(%{"instance_id" => nil}),
        sync_body(%{"token" => 1}),
        sync_body(%{"token" => String.duplicate("a", 65)}),
        sync_body(%{"number" => "3"}),
        Map.delete(sync_body(), "number"),
        sync_body(%{"replaces" => ["1"]}),
        Map.delete(sync_body(), "ops"),
        Map.delete(sync_body(), "replaces")
      ]

      Enum.each(bodies, fn body -> assert post_sync(body).status == 400 end)

      refute_received {:sync_request, _token, _request}
    end

    test "returns 403 without the token of the instance and passes nothing on" do
      for token <- wrong_instance_tokens() do
        {conn, log} = with_log(fn -> post_sync(sync_body(%{"instance_token" => token})) end)

        assert conn.status == 403
        assert log =~ "instance_id cross-check failed"
        refute_received {:sync_request, _token, _request}
      end
    end
  end

  describe "send_response/2" do
    setup do
      [conn: Plug.Test.conn(:get, "/")]
    end

    test "sends the status and body", %{conn: conn} do
      server = %Server{status: 201, response_body: "created"}
      result = send_response(conn, server)

      assert result.status == 201
      assert result.resp_body == "created"
      assert result.state == :sent
    end

    test "sends an empty body when the response body is nil", %{conn: conn} do
      server = %Server{status: 204}
      result = send_response(conn, server)

      assert result.status == 204
      assert result.resp_body == ""
    end
  end

  describe "verify_and_refresh_receipts/4" do
    test "refreshes the created_at on a passing receipt" do
      original_token = Receipt.issue(:room_a, "page", "test-instance-id", "test-user-id")
      {:ok, %Receipt{created_at: original_created_at}} = Receipt.verify(original_token)

      Process.sleep(1)

      {_bindings, refreshed} =
        verify_and_refresh_receipts(
          [original_token],
          "test-instance-id",
          "test-session-id",
          "test-user-id"
        )

      assert [{:room_a, "page", fresh_token}] = refreshed

      {:ok, %Receipt{created_at: refreshed_created_at}} = Receipt.verify(fresh_token)

      assert refreshed_created_at > original_created_at
    end

    test "omits failed receipts from the refreshed list" do
      valid_token = Receipt.issue(:room_a, "page", "test-instance-id", "test-user-id")
      forged_token = "forged-token-not-a-valid-signature"

      {_bindings, refreshed} =
        verify_and_refresh_receipts(
          [forged_token, valid_token],
          "test-instance-id",
          "test-session-id",
          "test-user-id"
        )

      assert [{:room_a, "page", _fresh_token}] = refreshed
    end

    test "rejects a receipt when a binding-level user tombstone exists at or after the receipt's created_at" do
      token = Receipt.issue(:room_a, "page", "test-instance-id", "test-user-id")
      {:ok, %Receipt{created_at: receipt_created_at}} = Receipt.verify(token)

      Tombstone.insert({{:user, "test-user-id"}, :room_a, "page"}, receipt_created_at + 1)

      {bindings, refreshed} =
        verify_and_refresh_receipts(
          [token],
          "test-instance-id",
          "test-session-id",
          "test-user-id"
        )

      assert bindings == []
      assert refreshed == []
    end

    test "rejects a receipt when a channel-wide session tombstone exists at or after the receipt's created_at" do
      token = Receipt.issue(:room_a, "page", "test-instance-id", "test-user-id")
      {:ok, %Receipt{created_at: receipt_created_at}} = Receipt.verify(token)

      Tombstone.insert({{:session, "test-session-id"}, :room_a}, receipt_created_at + 1)

      {bindings, refreshed} =
        verify_and_refresh_receipts(
          [token],
          "test-instance-id",
          "test-session-id",
          "test-user-id"
        )

      assert bindings == []
      assert refreshed == []
    end

    test "tells apart users whose ids differ only in type" do
      token = Receipt.issue(:room_a, "page", "test-instance-id", 7)

      verify = fn ->
        {_bindings, refreshed} =
          verify_and_refresh_receipts([token], "test-instance-id", "test-session-id", 7)

        refreshed
      end

      for remove <- [
            fn user_id -> Realtime.unsubscribe({:user, user_id}, :room_a, "page") end,
            fn user_id -> Realtime.unsubscribe_all({:user, user_id}, :room_a) end
          ] do
        remove.("7")
        assert [{:room_a, "page", _fresh_token}] = verify.()

        remove.(7)
        assert verify.() == []

        :ets.delete_all_objects(Tombstone.ets_table_name())
      end
    end

    test "checks the tombstones of the request's instance only" do
      start_supervised!(Store)

      token = Receipt.issue(:room_a, "page", "test-instance-id", "test-user-id")
      {:ok, %Receipt{created_at: receipt_created_at}} = Receipt.verify(token)

      verify = fn ->
        {_bindings, refreshed} =
          verify_and_refresh_receipts(
            [token],
            "test-instance-id",
            "test-session-id",
            "test-user-id"
          )

        refreshed
      end

      own = Instance.new("my_db_1")
      Instance.put_current(own)

      [binding_key, channel_key] =
        Enum.map(
          [{{:user, "test-user-id"}, :room_a, "page"}, {{:user, "test-user-id"}, :room_a}],
          &Tombstone.key/1
        )

      other = Instance.new("my_db_2")

      for key <- [binding_key, channel_key] do
        Tombstone.insert(key, receipt_created_at + 1)
        assert verify.() == []

        Instance.put_current(other)
        assert [{:room_a, "page", _fresh_token}] = verify.()

        Instance.put_current(own)
        :ets.delete(Tombstone.ets_table_name(), key)
      end
    end

    test "skips nil identity levels when checking tombstones" do
      token = Receipt.issue(:room_a, "page", "test-instance-id", "test-user-id")

      {_bindings, refreshed} =
        verify_and_refresh_receipts([token], "test-instance-id", nil, "test-user-id")

      assert [{:room_a, "page", _fresh_token}] = refreshed
    end

    test "passes a post-unsub receipt whose created_at is greater than the tombstone's" do
      token = Receipt.issue(:room_a, "page", "test-instance-id", "test-user-id")
      {:ok, %Receipt{created_at: receipt_created_at}} = Receipt.verify(token)

      Tombstone.insert({{:user, "test-user-id"}, :room_a, "page"}, receipt_created_at - 1)

      {_bindings, refreshed} =
        verify_and_refresh_receipts(
          [token],
          "test-instance-id",
          "test-session-id",
          "test-user-id"
        )

      assert [{:room_a, "page", _fresh_token}] = refreshed
    end

    test "applies tombstone check to elevated (anonymous-authorized) receipts" do
      token = Receipt.issue(:room_a, "page", "test-instance-id", nil)
      {:ok, %Receipt{created_at: receipt_created_at}} = Receipt.verify(token)

      Tombstone.insert({{:instance, "test-instance-id"}, :room_a, "page"}, receipt_created_at + 1)

      {bindings, refreshed} =
        verify_and_refresh_receipts(
          [token],
          "test-instance-id",
          "test-session-id",
          "test-user-id"
        )

      assert bindings == []
      assert refreshed == []
    end
  end
end
