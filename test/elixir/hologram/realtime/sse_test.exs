defmodule Hologram.Realtime.SSETest do
  use Hologram.Test.BasicCase, async: false

  import ExUnit.CaptureLog
  import Hologram.Realtime.SSE
  import Hologram.Test.Stubs
  import Mox

  alias Hologram.Component.Action
  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.Entity.Model
  alias Hologram.LiveReload
  alias Hologram.Realtime
  alias Hologram.Realtime.Handshake
  alias Hologram.Realtime.Receipt
  alias Hologram.Realtime.SubscriptionRegistry
  alias Hologram.Realtime.Tombstone
  alias Hologram.Runtime.ReplicaIdentity
  alias Hologram.Runtime.Serializer
  alias Hologram.Sync.FinalSeq
  alias Hologram.Sync.Frame
  alias Hologram.Sync.Request
  alias Hologram.Test.Fixtures.Entity.Module15
  alias Hologram.Test.Fixtures.Realtime.SSE.Module1

  use_module_stub :asset_path_registry
  use_module_stub :chunk_registry

  @server_only_token ~s'["atoken",{"t":"m","d":[["a__struct__","aElixir.Hologram.Entity.ServerOnly"],["a__meta__",{"t":"m","d":[["afield","atoken"]]}]]}]'

  setup :set_mox_global

  setup do
    setup_chunk_registry(ChunkRegistryStub)

    wait_for_process_cleanup(Hologram.PubSub)
    start_supervised!({Phoenix.PubSub, name: Hologram.PubSub})

    wait_for_process_cleanup(Handshake)
    start_supervised!(Handshake)

    wait_for_process_cleanup(SubscriptionRegistry)
    start_supervised!(SubscriptionRegistry)

    wait_for_process_cleanup(Tombstone)
    start_supervised!(Tombstone)

    :ok
  end

  # The event name, the id and the decoded JSON data of an SSE event-stream chunk.
  defp decode_envelope(envelope) do
    ["event: " <> event, "id: " <> id, "data: " <> data, "", ""] = String.split(envelope, "\n")

    {event, String.to_integer(id), Jason.decode!(data)}
  end

  defp conn_with_identities(opts) do
    instance_id = Keyword.fetch!(opts, :instance_id)
    session = build_session(opts)

    :get
    |> Plug.Test.conn("/?instance_id=#{instance_id}")
    |> Plug.Test.init_test_session(session)
  end

  # Runs the function in a process of the given instance.
  defp in_instance(instance, fun) do
    fn ->
      Instance.put_current(instance)
      fun.()
    end
    |> Task.async()
    |> Task.await()
  end

  defp conn_with_instance_id(session \\ %{}, extra_query \\ "") do
    instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"

    session_id =
      Map.get(
        session,
        :hologram_session_id,
        "test-session-#{:erlang.unique_integer([:positive])}"
      )

    user_id = Map.get(session, :hologram_user_id)

    handshake_id = "test-handshake-#{:erlang.unique_integer([:positive])}"
    expires_at = System.system_time(:millisecond) + Handshake.stash_ttl_ms()
    Handshake.insert(handshake_id, [], {instance_id, session_id, user_id}, expires_at)

    session = Map.put(session, :hologram_session_id, session_id)

    :get
    |> Plug.Test.conn("/?instance_id=#{instance_id}&handshake_id=#{handshake_id}" <> extra_query)
    |> Plug.Test.init_test_session(session)
  end

  # What a client built with this build's protocol and another model greets a stream with.
  defp greeting_query do
    "data_model_digest=a3f9c2&page=MyApp.BoardPage&protocol_version=#{Frame.protocol_version()}"
  end

  defp build_session(opts) do
    session_id =
      Keyword.get(opts, :session_id, "test-session-#{:erlang.unique_integer([:positive])}")

    session = %{hologram_session_id: session_id}

    case Keyword.fetch(opts, :user_id) do
      {:ok, user_id} -> Map.put(session, :hologram_user_id, user_id)
      :error -> session
    end
  end

  # Plug.Test.Adapter sends `{:plug_conn, :sent}` to the owner on send_chunked.
  # Consume it so tests that drive process_message/2 directly see only the
  # messages they sent themselves.
  defp flush_plug_conn_sent do
    receive do
      {:plug_conn, :sent} -> :ok
    end
  end

  # Pulls the signed token out of a serialized add_sub_receipts chunk, which carries it as
  # the third element of each {channel, cid, token} tuple, a string marked with "s".
  defp extract_receipt_token(resp_body) do
    [_full_match, token] = Regex.run(~r/"s(SFMyNTY\.[^"]+)"/, resp_body)

    token
  end

  # Grants a subscription on the connection the way Hologram.Realtime.subscribe/3 asks for it, and
  # returns the conn with the id of the event that told the client.
  defp grant_subscription(conn, channel, user_id) do
    send(self(), {:add_subscription, channel, "page"})
    {:cont, updated_conn} = process_message(conn, "test-session-id", user_id)

    # The pump's {:sub, channel} clause would match it ahead of the next message under test.
    assert_receive {:sub, ^channel}

    {updated_conn, last_event_id(updated_conn.resp_body)}
  end

  defp last_event_id(resp_body) do
    [id] =
      ~r/^id: (\d+)$/m
      |> Regex.scan(resp_body, capture: :all_but_first)
      |> List.last()

    String.to_integer(id)
  end

  defp live_reload_subscriber?(pid), do: subscriber?("hologram_live_reload", pid)

  defp subscriber?(topic, pid) do
    Hologram.PubSub
    |> Registry.lookup(topic)
    |> Enum.any?(fn {subscriber_pid, _value} -> subscriber_pid == pid end)
  end

  # A stream whose client greeted it with this build's protocol and another model.
  defp prepared_greeting_conn do
    conn =
      :get
      |> Plug.Test.conn("/?" <> greeting_query())
      |> Plug.Conn.fetch_query_params()
      |> prepare()

    flush_plug_conn_sent()
    conn
  end

  defp prepared_test_conn do
    conn =
      :get
      |> Plug.Test.conn("/")
      |> prepare()

    flush_plug_conn_sent()
    conn
  end

  defp prepared_test_conn_with_identities(opts) do
    instance_id = Keyword.fetch!(opts, :instance_id)
    session = build_session(opts)

    conn =
      :get
      |> Plug.Test.conn("/?instance_id=#{instance_id}")
      |> Plug.Test.init_test_session(session)
      |> Plug.Conn.fetch_query_params()
      |> prepare()

    flush_plug_conn_sent()

    conn
  end

  defp replaced_at_of(instance_id) do
    [{^instance_id, entry}] = :ets.lookup(SubscriptionRegistry.ets_table_name(), instance_id)
    entry.replaced_at
  end

  defp switch_number_of(instance_id) do
    [{^instance_id, entry}] = :ets.lookup(SubscriptionRegistry.ets_table_name(), instance_id)
    entry.switch_number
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

  # Stands in for a sync session as far as a stream sees one: it is linked, as the session a stream
  # starts is, and stops when asked.
  defp sync_session_stub do
    spawn_link(fn ->
      receive do
        :sync_stop -> :ok
      end
    end)
  end

  # A sync session that tells the test it was asked to stop, then waits for `:go` before it does,
  # so the test can look at the stream's links while it is still alive.
  defp held_sync_session_stub do
    test_pid = self()

    spawn_link(fn ->
      receive do
        :sync_stop -> send(test_pid, {:sync_stop_received, self()})
      end

      receive do
        :go -> :ok
      end
    end)
  end

  # Opens a stream whose handshake checked its receipts at the given time, lets it handle what is in
  # its mailbox and closes it. Returns the bindings it had by then, and what it wrote.
  defp open_stream(bindings, {instance_id, session_id, user_id} = identity, checked_at) do
    handshake_id = "test-handshake-#{:erlang.unique_integer([:positive])}"
    expires_at = checked_at + Handshake.stash_ttl_ms()

    Handshake.insert(handshake_id, bindings, identity, expires_at)

    session = %{hologram_session_id: session_id, hologram_user_id: user_id}

    conn =
      :get
      |> Plug.Test.conn("/?instance_id=#{instance_id}&handshake_id=#{handshake_id}")
      |> Plug.Test.init_test_session(session)

    task = Task.async(fn -> stream(conn, server_wait_ms: 200) end)

    wait_until(fn ->
      match?(
        [{^instance_id, %{sse_pid: pid}}] when pid == task.pid,
        :ets.lookup(SubscriptionRegistry.ets_table_name(), instance_id)
      )
    end)

    stream_bindings = SubscriptionRegistry.bindings_of(instance_id)

    # Closed only once the pump runs, since the stream sends itself what it has to tell the client just
    # before that.
    wait_until_pump_idle(task.pid)

    send(task.pid, {:close, :superseded})

    {stream_bindings, Task.await(task).resp_body}
  end

  defp stream_with_identities(stash_identity, claimed_identity) do
    handshake_id = "test-handshake-#{:erlang.unique_integer([:positive])}"

    Handshake.insert(
      handshake_id,
      [],
      stash_identity,
      System.system_time(:millisecond) + Handshake.stash_ttl_ms()
    )

    {instance_id, session_id, user_id} = claimed_identity

    session =
      if user_id do
        %{hologram_session_id: session_id, hologram_user_id: user_id}
      else
        %{hologram_session_id: session_id}
      end

    :get
    |> Plug.Test.conn("/?instance_id=#{instance_id}&handshake_id=#{handshake_id}")
    |> Plug.Test.init_test_session(session)
    |> stream(server_wait_ms: 50)
  end

  # Waits until the stream has handled everything in its mailbox and waits for more.
  defp wait_until_pump_idle(pid) do
    wait_until(fn ->
      Process.info(pid, [:current_function, :message_queue_len]) == [
        current_function: {Hologram.Realtime.SSE, :process_message, 4},
        message_queue_len: 0
      ]
    end)
  end

  describe "encode_action_envelope/2" do
    test "names the chunks the struct types in the action need" do
      action = %Action{name: :my_action, params: %{date: ~D[2026-10-05]}, target: "c1"}
      serialized = Serializer.serialize!(action)
      expected = Jason.decode!(serialized)

      assert 42
             |> encode_action_envelope(action)
             |> decode_envelope() ==
               {"action", 42,
                %{
                  "action" => expected,
                  "chunks" => ["BBBBBBBB", "CCCCCCCC"]
                }}
    end

    test "wraps a serialized action in the SSE event envelope" do
      action = %Action{name: :my_action, target: "c1"}
      serialized = Serializer.serialize!(action)
      expected = Jason.decode!(serialized)

      assert 42
             |> encode_action_envelope(action)
             |> decode_envelope() == {"action", 42, %{"action" => expected, "chunks" => []}}
    end

    test "replaces server-only attribute values in the action params with the sentinel" do
      row = %Module15{
        id: "test-id-sse-1",
        label: "Report",
        secret_note: "note_secret_v1",
        token: "tok_K3xR"
      }

      action = %Action{name: :my_action, params: %{row: row}, target: "c1"}

      envelope = encode_action_envelope(42, action)

      assert String.contains?(envelope, @server_only_token)
      refute String.contains?(envelope, "note_secret_v1")
      refute String.contains?(envelope, "tok_K3xR")
    end
  end

  describe "encode_add_sub_receipts_envelope/2" do
    test "wraps the receipts list in an add_sub_receipts SSE event envelope" do
      receipts = [{:notifications, "c1", "token-a"}]
      serialized = Serializer.serialize!(receipts)

      assert encode_add_sub_receipts_envelope(42, receipts) ==
               "event: add_sub_receipts\nid: 42\ndata: #{serialized}\n\n"
    end
  end

  describe "encode_broadcast_envelope/4" do
    test "names the chunks the struct types in the params need" do
      params = %{time: ~T[12:34:56]}
      serialized = Serializer.serialize!({:append, params, ["chat"]})
      expected = Jason.decode!(serialized)

      assert 42
             |> encode_broadcast_envelope(:append, params, ["chat"])
             |> decode_envelope() ==
               {"broadcast", 42,
                %{
                  "chunks" => ["AAAAAAAA", "CCCCCCCC"],
                  "data" => expected
                }}
    end

    test "wraps a single-cid payload in a broadcast SSE event envelope" do
      serialized = Serializer.serialize!({:append, %{text: "hi"}, ["chat"]})
      expected = Jason.decode!(serialized)

      assert 42
             |> encode_broadcast_envelope(:append, %{text: "hi"}, ["chat"])
             |> decode_envelope() == {"broadcast", 42, %{"chunks" => [], "data" => expected}}
    end

    test "wraps a multi-cid payload in a broadcast SSE event envelope" do
      cids = ["chat", "sidebar", "minimap"]
      serialized = Serializer.serialize!({:append, %{text: "hi"}, cids})
      expected = Jason.decode!(serialized)

      assert 42
             |> encode_broadcast_envelope(:append, %{text: "hi"}, cids)
             |> decode_envelope() == {"broadcast", 42, %{"chunks" => [], "data" => expected}}
    end

    test "handles empty params" do
      serialized = Serializer.serialize!({:ping, %{}, ["page"]})
      expected = Jason.decode!(serialized)

      assert 1
             |> encode_broadcast_envelope(:ping, %{}, ["page"])
             |> decode_envelope() == {"broadcast", 1, %{"chunks" => [], "data" => expected}}
    end

    test "replaces server-only attribute values in the broadcast params with the sentinel" do
      row = %Module15{
        id: "test-id-sse-2",
        label: "Report",
        secret_note: "note_secret_v2",
        token: "tok_M6zY"
      }

      envelope = encode_broadcast_envelope(42, :append, %{row: row}, ["chat"])

      assert String.contains?(envelope, @server_only_token)
      refute String.contains?(envelope, "note_secret_v2")
      refute String.contains?(envelope, "tok_M6zY")
    end
  end

  describe "encode_compilation_error_envelope/2" do
    test "wraps the JSON-encoded lines in a compilation_error SSE event envelope" do
      lines = [[%{text: "** (CompileError) boom", tone: :banner}]]

      assert encode_compilation_error_envelope(42, lines) ==
               ~s|event: compilation_error\nid: 42\ndata: [[{"text":"** (CompileError) boom","tone":"banner"}]]\n\n|
    end
  end

  describe "encode_compiled_envelope/1" do
    test "wraps the id in a compiled SSE event envelope with no data" do
      assert encode_compiled_envelope(42) == "event: compiled\nid: 42\ndata:\n\n"
    end
  end

  describe "encode_css_changed_envelope/2" do
    test "wraps the id and the app's asset paths as JSON in a css_changed SSE event envelope" do
      app_asset_paths = %{"assets/app.css" => "/assets/app-abc.css"}

      assert encode_css_changed_envelope(42, app_asset_paths) ==
               ~s(event: css_changed\nid: 42\ndata: {"assets/app.css":"/assets/app-abc.css"}\n\n)
    end
  end

  describe "encode_database_mismatch_envelope/1" do
    test "wraps the id in a database_mismatch SSE event envelope with no data" do
      assert encode_database_mismatch_envelope(42) ==
               "event: database_mismatch\nid: 42\ndata:\n\n"
    end
  end

  describe "encode_drop_sub_receipts_envelope/2" do
    test "wraps the keys list in a drop_sub_receipts SSE event envelope" do
      keys = [{:notifications, "c1"}]
      serialized = Serializer.serialize!(keys)

      assert encode_drop_sub_receipts_envelope(42, keys) ==
               "event: drop_sub_receipts\nid: 42\ndata: #{serialized}\n\n"
    end
  end

  describe "encode_heartbeat_envelope/0" do
    test "builds a heartbeat event with an empty data line" do
      assert encode_heartbeat_envelope() == "event: heartbeat\ndata:\n\n"
    end
  end

  describe "encode_refresh_sub_receipts_envelope/2" do
    test "wraps the receipts list in a refresh_sub_receipts SSE event envelope" do
      receipts = [{:notifications, "c1", "token-a"}]
      serialized = Serializer.serialize!(receipts)

      assert encode_refresh_sub_receipts_envelope(42, receipts) ==
               "event: refresh_sub_receipts\nid: 42\ndata: #{serialized}\n\n"
    end
  end

  describe "greeting/1" do
    defp sync_query_string(extra \\ "") do
      "/?data_model_digest=a3f9c2&page=MyApp.BoardPage&protocol_version=1" <> extra
    end

    test "reads what a client said about sync" do
      conn = Plug.Test.conn(:get, sync_query_string())

      assert greeting(conn) == %{
               cursor: nil,
               data_model_digest: "a3f9c2",
               lazy_types: nil,
               page: MyApp.BoardPage,
               policy_digest: nil,
               protocol_version: 1,
               replica_id: nil,
               replica_token: nil,
               synced_types: nil
             }
    end

    test "reads the entity types a bundle names" do
      conn = Plug.Test.conn(:get, sync_query_string("&synced_types=MyApp.Card,MyApp.List"))

      assert greeting(conn).synced_types == ["MyApp.Card", "MyApp.List"]
    end

    test "reads entity types sent as anything but one string as not said" do
      conn = Plug.Test.conn(:get, sync_query_string("&synced_types[]=MyApp.Card"))

      assert greeting(conn).synced_types == nil
    end

    test "reads an empty list of entity types as a bundle reading rows of no type" do
      conn = Plug.Test.conn(:get, sync_query_string("&synced_types="))

      assert greeting(conn).synced_types == []
    end

    test "reads the entity types a bundle syncs lazily" do
      conn = Plug.Test.conn(:get, sync_query_string("&lazy_types=MyApp.Card,MyApp.List"))

      assert greeting(conn).lazy_types == ["MyApp.Card", "MyApp.List"]
    end

    test "reads lazy types sent as anything but one string as not said" do
      conn = Plug.Test.conn(:get, sync_query_string("&lazy_types[]=MyApp.Card"))

      assert greeting(conn).lazy_types == nil
    end

    test "reads an empty list of lazy types as a bundle syncing no type lazily" do
      conn = Plug.Test.conn(:get, sync_query_string("&lazy_types="))

      assert greeting(conn).lazy_types == []
    end

    test "reads the rules a bundle checking permissions was built with" do
      conn = Plug.Test.conn(:get, sync_query_string("&policy_digest=0123456789abcdef"))

      assert greeting(conn).policy_digest == "0123456789abcdef"
    end

    # A change of identity starts syncing again from the same request, and a client this stream
    # already handed the current rules is not handed them twice.
    test "reads the rules this stream handed the client over the ones its bundle greeted with" do
      conn =
        :get
        |> Plug.Test.conn(sync_query_string("&policy_digest=0123456789abcdef"))
        |> Plug.Conn.assign(:hologram_sync_policy_digest, "fedcba9876543210")

      assert greeting(conn).policy_digest == "fedcba9876543210"
    end

    test "reads the replica a client presents" do
      conn =
        Plug.Test.conn(
          :get,
          sync_query_string("&replica_id=r1&replica_token=SFMyNTY.stated")
        )

      assert greeting(conn).replica_id == "r1"
      assert greeting(conn).replica_token == "SFMyNTY.stated"
    end

    test "reads the place a returning client names" do
      conn = Plug.Test.conn(:get, sync_query_string("&cursor=g8uxAAAAZQ"))

      assert greeting(conn).cursor == "g8uxAAAAZQ"
    end

    test "reads nothing from a client that said nothing about sync" do
      conn = Plug.Test.conn(:get, "/?instance_id=whatever")

      assert greeting(conn) == %{}
    end
  end

  # What a stream is willing to say about a client's own writes rests on this: a frame naming how
  # far a replica's batches are applied is only safe to send to a session that is really that
  # replica's, and the statement is checked the same way a batch's is.
  describe "verified_replica_id/3" do
    @replica_id "0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e0f"

    defp greeting_with(replica_id, token) do
      %{replica_id: replica_id, replica_token: token}
    end

    test "answers the replica a genuine statement vouches for" do
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      token = ReplicaIdentity.issue(@replica_id, session_id, nil)

      conn = conn_with_identities(instance_id: "i1", session_id: session_id)

      assert verified_replica_id(greeting_with(@replica_id, token), conn, nil) == @replica_id
    end

    # The statement names a session, and a stream opened by another one is not the replica's own -
    # so the frames it gets say nothing about anybody's writes.
    test "answers nothing for a statement minted for another session" do
      token = ReplicaIdentity.issue(@replica_id, "some-other-session", nil)

      conn = conn_with_identities(instance_id: "i1", session_id: "this-session")

      assert verified_replica_id(greeting_with(@replica_id, token), conn, nil) == nil
    end

    test "answers nothing for a statement that is not genuine" do
      conn = conn_with_identities(instance_id: "i1", session_id: "this-session")

      assert verified_replica_id(greeting_with(@replica_id, "SFMyNTY.forged"), conn, nil) == nil
    end

    # A client built before any of this, or one whose page minted no identity. It syncs like any
    # other - what it loses is only the ability to be told about its own batches.
    test "answers nothing for a client presenting no replica" do
      conn = conn_with_identities(instance_id: "i1", session_id: "this-session")

      assert verified_replica_id(greeting_with(nil, nil), conn, nil) == nil
    end
  end

  describe "sync_session_opts/4" do
    @cursor_digest "0123456789abcdef0123456789abcdef"
    @types_digest "00112233445566778899aabbccddeeff"

    defp sync_start(cursor) do
      %{
        cursor: cursor,
        cursor_digest: @cursor_digest,
        rebuild_seq: 4,
        rules: nil,
        types_digest: @types_digest
      }
    end

    defp connection do
      %{applied_seq: 3, replica_id: nil}
    end

    # What the places the session hands over are stamped with: the rules by the cursor digest.
    test "hands the session the cursor and types digests the start read decided" do
      opts = sync_session_opts(nil, MyApp.Page, sync_start(nil), connection())

      assert opts[:types_digest] == @types_digest
      assert opts[:policy_digest] == @cursor_digest
    end

    test "hands the session the rebuild the start read decided" do
      opts = sync_session_opts(nil, MyApp.Page, sync_start(nil), connection())

      assert opts[:rebuild_seq] == 4
    end

    test "hands no gap reader to a client arriving with nothing" do
      opts = sync_session_opts(nil, MyApp.Page, sync_start(nil), connection())

      assert opts[:read_gap] == nil
    end

    test "hands the session what was read beside the connection's identity" do
      opts = sync_session_opts(nil, MyApp.Page, sync_start(nil), connection())

      assert opts[:applied_seq] == 3
      assert opts[:replica_id] == nil
    end

    test "hands the session how an old client is served" do
      start =
        nil
        |> sync_start()
        |> Map.merge(%{lens: :a_lens, synced_types: [MyApp.Card]})

      opts = sync_session_opts(nil, MyApp.Page, start, connection())

      assert opts[:lens] == :a_lens
      assert opts[:synced_types] == [MyApp.Card]
    end

    test "hands a client of this model no lens and the build's types" do
      opts = sync_session_opts(nil, MyApp.Page, sync_start(nil), connection())

      assert opts[:lens] == nil
      assert opts[:synced_types] == nil
    end
  end

  describe "encode_reload_envelope/2" do
    test "wraps the JSON list of page module names in a reload SSE event envelope" do
      assert encode_reload_envelope(42, [Module2, Module3]) ==
               ~s|event: reload\nid: 42\ndata: ["Elixir.Module2","Elixir.Module3"]\n\n|
    end

    test "names every tab with all" do
      assert encode_reload_envelope(42, :all) == ~s|event: reload\nid: 42\ndata: "all"\n\n|
    end
  end

  describe "heartbeat_interval_ms/1" do
    test "returns the default when the seams are not enabled" do
      conn =
        :get
        |> Plug.Test.conn("/")
        |> Plug.Test.put_req_cookie(heartbeat_interval_cookie(), "1000")

      interval_ms = heartbeat_interval_ms(conn)

      assert is_integer(interval_ms)
      assert interval_ms > 1000
    end

    test "returns the cookie value when the seams are enabled" do
      Application.put_env(:hologram, :__sse_test_seams_enabled__, true)
      on_exit(fn -> Application.delete_env(:hologram, :__sse_test_seams_enabled__) end)

      conn =
        :get
        |> Plug.Test.conn("/")
        |> Plug.Test.put_req_cookie(heartbeat_interval_cookie(), "1000")

      assert heartbeat_interval_ms(conn) == 1000
    end

    test "returns the default when the seams are enabled and the cookie is absent" do
      Application.put_env(:hologram, :__sse_test_seams_enabled__, true)
      on_exit(fn -> Application.delete_env(:hologram, :__sse_test_seams_enabled__) end)

      conn = Plug.Test.conn(:get, "/")
      interval_ms = heartbeat_interval_ms(conn)

      assert is_integer(interval_ms)
      assert interval_ms > 1000
    end

    test "returns the default when the seams are enabled and the cookie is not a positive integer" do
      Application.put_env(:hologram, :__sse_test_seams_enabled__, true)
      on_exit(fn -> Application.delete_env(:hologram, :__sse_test_seams_enabled__) end)

      conn =
        :get
        |> Plug.Test.conn("/")
        |> Plug.Test.put_req_cookie(heartbeat_interval_cookie(), "0")

      interval_ms = heartbeat_interval_ms(conn)

      assert is_integer(interval_ms)
      assert interval_ms > 1000
    end
  end

  describe "prepare/1" do
    test "sets SSE response headers" do
      conn = Plug.Test.conn(:get, "/")
      result = prepare(conn)

      assert result.resp_headers == [
               {"cache-control", "no-cache"},
               {"content-type", "text/event-stream"},
               {"connection", "close"}
             ]
    end

    # HTTP/2 forbids connection-specific header fields, and WebKit drops a stream carrying one.
    test "sends no connection header over HTTP/2" do
      %{adapter: {adapter, payload}} = conn = Plug.Test.conn(:get, "/")
      conn = %{conn | adapter: {adapter, %{payload | http_protocol: :"HTTP/2"}}}

      result = prepare(conn)

      refute List.keymember?(result.resp_headers, "connection", 0)
    end

    test "opens a chunked response with status 200" do
      conn = Plug.Test.conn(:get, "/")
      result = prepare(conn)

      assert result.state == :chunked
      assert result.status == 200
    end
  end

  describe "process_message/4 on {:sync_frame, ...}" do
    test "writes a chunk from the stream's sync session as it came" do
      conn = prepared_test_conn()
      session = spawn(fn -> :ok end)

      send(self(), {:sync_frame, session, "event: synced\nid: 1\ndata: {}\n\n"})

      assert {:cont, updated_conn} = process_message(conn, nil, nil, sync_session: session)
      assert updated_conn.resp_body == "event: synced\nid: 1\ndata: {}\n\n"
    end

    # This process stands in for the session, so the answer arrives here.
    test "tells the session it wrote the chunk" do
      conn = prepared_test_conn()

      send(self(), {:sync_frame, self(), "event: synced\nid: 1\ndata: {}\n\n"})

      process_message(conn, nil, nil, sync_session: self())

      assert_received :sync_written
    end

    test "tells a session it replaced nothing of a chunk it dropped" do
      conn = prepared_test_conn()
      session = spawn(fn -> :ok end)

      send(self(), {:sync_frame, self(), "event: synced\nid: 1\ndata: {}\n\n"})

      process_message(conn, nil, nil, sync_session: session)

      refute_received :sync_written
    end

    # A session the stream replaced on a change of identity may still have frames on their way,
    # some sent after the stream told the client to drop what it holds.
    test "drops a chunk from a session other than the stream's" do
      conn = prepared_test_conn()
      session = spawn(fn -> :ok end)
      replaced = spawn(fn -> :ok end)

      send(self(), {:sync_frame, replaced, "event: synced\nid: 1\ndata: {}\n\n"})

      assert {:cont, updated_conn} = process_message(conn, nil, nil, sync_session: session)
      assert updated_conn.resp_body == ""
    end

    test "drops a chunk while the stream has no sync session" do
      conn = prepared_test_conn()
      replaced = spawn(fn -> :ok end)

      send(self(), {:sync_frame, replaced, "event: synced\nid: 1\ndata: {}\n\n"})

      assert {:cont, updated_conn} = process_message(conn, nil, nil, sync_session: nil)
      assert updated_conn.resp_body == ""
    end

    test "drops a chunk while the stream waits for a held data model" do
      conn = prepared_test_conn()
      replaced = spawn(fn -> :ok end)

      send(self(), {:sync_frame, replaced, "event: synced\nid: 1\ndata: {}\n\n"})

      assert {:cont, updated_conn} = process_message(conn, nil, nil, sync_session: {:held, true})
      assert updated_conn.resp_body == ""
    end
  end

  describe "process_message/4 on {:sync_reload, ...}" do
    test "pushes a sync_reload SSE event naming what disagreed" do
      conn = prepared_test_conn()
      send(self(), {:sync_reload, :data_model_digest})

      {:cont, updated_conn} = process_message(conn, nil, nil)

      assert updated_conn.resp_body =~ "event: sync_reload\nid: "
      assert updated_conn.resp_body =~ ~s["reason":"data_model_digest"]
    end
  end

  describe "process_message/4 on {:sync_request, token, request}" do
    # This process stands in for the session, so what is forwarded arrives here, where the next
    # message is read from too. Each test takes it out before that.
    defp ask(conn, request) do
      send(self(), {:sync_request, "my_token", request})

      process_message(conn, nil, nil, sync_session: self())
    end

    defp run(conn, session, request) do
      send(self(), {:sync_requests_run, session, Request.size(request)})

      process_message(conn, nil, nil, sync_session: self())
    end

    defp big_request, do: String.duplicate("a", 6_000_000)

    test "hands the request to the stream's sync session, writing nothing" do
      assert {:cont, conn} = ask(prepared_test_conn(), "my_request")

      assert conn.resp_body == ""
      assert_received {:sync_request, "my_token", "my_request"}
    end

    test "drops it while the stream has no sync session" do
      conn = prepared_test_conn()
      send(self(), {:sync_request, "my_token", "my_request"})

      assert {:cont, ^conn} = process_message(conn, nil, nil, sync_session: nil)
      refute_received {:sync_request, _token, _request}
    end

    test "drops it while the stream waits for a held data model" do
      conn = prepared_test_conn()
      send(self(), {:sync_request, "my_token", "my_request"})

      assert {:cont, ^conn} = process_message(conn, nil, nil, sync_session: {:held, true})
      refute_received {:sync_request, _token, _request}
    end

    test "ends the stream when its session has too much to run" do
      {:cont, conn_1} = ask(prepared_test_conn(), big_request())
      assert_received {:sync_request, _token, _request}

      {:cont, conn_2} = ask(conn_1, big_request())
      assert_received {:sync_request, _token, _request}

      assert {:halt, ^conn_2} = ask(conn_2, big_request())
      refute_received {:sync_request, _token, _request}
    end

    test "takes more once the session ran what it had" do
      {:cont, conn_1} = ask(prepared_test_conn(), big_request())
      assert_received {:sync_request, _token, _request}

      {:cont, conn_2} = ask(conn_1, big_request())
      assert_received {:sync_request, _token, _request}

      {:cont, conn_3} = run(conn_2, self(), big_request())

      assert {:cont, _conn} = ask(conn_3, big_request())
      assert_received {:sync_request, _token, _request}
    end

    test "takes no account of what a session it replaced ran" do
      replaced = spawn(fn -> :ok end)

      {:cont, conn_1} = ask(prepared_test_conn(), big_request())
      assert_received {:sync_request, _token, _request}

      {:cont, conn_2} = ask(conn_1, big_request())
      assert_received {:sync_request, _token, _request}

      {:cont, conn_3} = run(conn_2, replaced, big_request())

      assert {:halt, ^conn_3} = ask(conn_3, big_request())
    end

    test "counts from nothing for a session that replaced another" do
      replaced = sync_session_stub()
      conn = prepared_test_conn()

      send(self(), {:sync_request, "my_token", big_request()})
      {:cont, conn_1} = process_message(conn, nil, nil, sync_session: replaced)

      {:cont, conn_2} = ask(conn_1, big_request())
      assert_received {:sync_request, _token, _request}

      assert {:cont, _conn} = ask(conn_2, big_request())
    end
  end

  describe "process_message/4 on {:sync_resync, reason}" do
    test "pushes a sync_resync SSE event" do
      conn = prepared_test_conn()
      send(self(), {:sync_resync, :retention})

      {:cont, updated_conn} = process_message(conn, nil, nil)

      assert updated_conn.resp_body =~ "event: sync_resync\nid: "
      assert updated_conn.resp_body =~ ~s["reason":"retention"]
    end
  end

  describe "process_message/4 on {:sync_resync, reason, identity_tag}" do
    test "pushes a sync_resync SSE event naming the identity's tag" do
      conn = prepared_test_conn()
      send(self(), {:sync_resync, :identity, "1.tag"})

      {:cont, updated_conn} = process_message(conn, nil, nil)

      assert updated_conn.resp_body =~ "event: sync_resync\nid: "
      assert updated_conn.resp_body =~ ~s["identity_tag":"1.tag"]
    end
  end

  describe "process_message/4 on {:sync_rules, policy_digest, rules}" do
    test "pushes a sync_rules SSE event" do
      conn = prepared_test_conn()
      send(self(), {:sync_rules, "0123456789abcdef", ~s({"policies":{}})})

      {:cont, updated_conn} = process_message(conn, nil, nil)

      assert updated_conn.resp_body =~ "event: sync_rules\nid: "
      assert updated_conn.resp_body =~ ~s("rules":{"policies":{}})
    end
  end

  describe "process_message/4 on {:add_subscription, ...}" do
    test "registers the binding under the connection's current user_id" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      send(self(), {:add_subscription, :room_a, "page"})

      process_message(conn, "test-session-id", "test-user-id")

      assert SubscriptionRegistry.bindings_of(instance_id) == %{
               {:room_a, "page"} => "test-user-id"
             }
    end

    test "pushes an add_sub_receipts SSE event for the granted binding" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      send(self(), {:add_subscription, :room_a, "page"})

      {:cont, updated_conn} = process_message(conn, "test-session-id", "test-user-id")

      assert updated_conn.resp_body =~ "event: add_sub_receipts\nid: "
      assert updated_conn.resp_body =~ "\ndata: "
    end

    test "records the pushed event's id as the binding's grant id" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      send(self(), {:add_subscription, :room_a, "page"})

      {:cont, updated_conn} = process_message(conn, "test-session-id", "test-user-id")

      [{^instance_id, entry}] = :ets.lookup(SubscriptionRegistry.ets_table_name(), instance_id)

      assert entry.grants == %{{:room_a, "page"} => last_event_id(updated_conn.resp_body)}
    end

    test "signs the pushed receipt for this connection and its current identity" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      send(self(), {:add_subscription, :room_a, "page"})

      {:cont, updated_conn} = process_message(conn, "test-session-id", "test-user-id")

      {:ok, receipt} =
        updated_conn.resp_body
        |> extract_receipt_token()
        |> Receipt.verify()

      assert receipt.channel == :room_a
      assert receipt.cid == "page"
      assert receipt.instance_id == instance_id
      assert receipt.user_id == "test-user-id"
    end

    test "signs the receipt for an anonymous connection with a nil user_id" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      send(self(), {:add_subscription, :room_a, "page"})

      {:cont, updated_conn} = process_message(conn, "test-session-id", nil)

      {:ok, receipt} =
        updated_conn.resp_body
        |> extract_receipt_token()
        |> Receipt.verify()

      assert receipt.user_id == nil
      assert SubscriptionRegistry.bindings_of(instance_id) == %{{:room_a, "page"} => nil}
    end

    test "emits the zero-crossing for the granted channel" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      send(self(), {:add_subscription, :room_a, "page"})

      process_message(conn, "test-session-id", "test-user-id")

      assert_receive {:sub, :room_a}
    end
  end

  describe "process_message/4 on {:apply_deltas_remote, ...}" do
    test "applies the deltas to the addressed instance's bindings" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      conn = prepared_test_conn()

      send(
        self(),
        {:apply_deltas_remote, instance_id, [{:room_a, "page"}], [], "test-user-id", self(),
         {make_ref(), nil}}
      )

      process_message(conn, nil, nil)

      assert SubscriptionRegistry.bindings_of(instance_id) == %{
               {:room_a, "page"} => "test-user-id"
             }
    end

    test "replies to the requesting process with the applied deltas" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      conn = prepared_test_conn()
      waiter_ref = make_ref()

      send(
        self(),
        {:apply_deltas_remote, instance_id, [{:room_a, "page"}], [], "test-user-id", self(),
         {waiter_ref, nil}}
      )

      process_message(conn, nil, nil)

      assert_receive {:apply_deltas_remote_reply, ^instance_id, {^waiter_ref, nil},
                      {[{:room_a, "page"}], []}}
    end

    test "replies with the idempotence-filtered deltas, not the requested ones" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      SubscriptionRegistry.apply_deltas(instance_id, [{:room_a, "page"}], [], "test-user-id")

      # Seeding the binding emits a zero-crossing to this process. Consume it, or the
      # pump's {:sub, channel} clause matches it ahead of the message under test.
      assert_receive {:sub, :room_a}

      conn = prepared_test_conn()
      waiter_ref = make_ref()

      # Re-adds a binding that is already present and drops one that is absent, so both
      # requested deltas filter out.
      send(
        self(),
        {:apply_deltas_remote, instance_id, [{:room_a, "page"}], [{:room_b, "page"}],
         "test-user-id", self(), {waiter_ref, nil}}
      )

      process_message(conn, nil, nil)

      assert_receive {:apply_deltas_remote_reply, ^instance_id, {^waiter_ref, nil}, {[], []}}
    end

    test "registers the binding once when the same request is delivered twice" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      conn = prepared_test_conn()
      waiter_ref = make_ref()

      request =
        {:apply_deltas_remote, instance_id, [{:room_a, "page"}], [], "test-user-id", self(),
         {waiter_ref, nil}}

      send(self(), request)
      send(self(), request)

      process_message(conn, nil, nil)
      assert_receive {:sub, :room_a}
      process_message(conn, nil, nil)

      assert SubscriptionRegistry.bindings_of(instance_id) == %{
               {:room_a, "page"} => "test-user-id"
             }

      # The first answer carries the applied deltas, the duplicate answers filtered-empty
      # - and the requester drops whichever arrives after its waiter is gone.
      assert_receive {:apply_deltas_remote_reply, ^instance_id, {^waiter_ref, nil},
                      {[{:room_a, "page"}], []}}

      assert_receive {:apply_deltas_remote_reply, ^instance_id, {^waiter_ref, nil}, {[], []}}

      refute_receive {:sub, :room_a}
    end

    test "emits the zero-crossing for a channel the deltas newly bind" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      conn = prepared_test_conn()

      send(
        self(),
        {:apply_deltas_remote, instance_id, [{:room_a, "page"}], [], "test-user-id", self(),
         {make_ref(), nil}}
      )

      process_message(conn, nil, nil)

      assert_receive {:sub, :room_a}
    end

    test "continues the message pump with the conn untouched" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      conn = prepared_test_conn()

      send(
        self(),
        {:apply_deltas_remote, instance_id, [{:room_a, "page"}], [], "test-user-id", self(),
         {make_ref(), nil}}
      )

      assert process_message(conn, nil, nil) == {:cont, conn}
    end

    test "stays silent when this node does not hold the connection" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"

      conn = prepared_test_conn()
      waiter_ref = make_ref()

      send(
        self(),
        {:apply_deltas_remote, instance_id, [{:room_a, "page"}], [], "test-user-id", self(),
         {waiter_ref, nil}}
      )

      assert process_message(conn, nil, nil) == {:cont, conn}

      assert SubscriptionRegistry.bindings_of(instance_id) == nil
      refute_receive {:apply_deltas_remote_reply, ^instance_id, {^waiter_ref, nil}, _result}
    end

    test "replies :stale and applies nothing when the command started before the bindings were replaced" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())
      SubscriptionRegistry.replace_bindings(instance_id, [], "test-user-id")

      started_at = replaced_at_of(instance_id) - 1

      conn = prepared_test_conn()
      waiter_ref = make_ref()

      send(
        self(),
        {:apply_deltas_remote, instance_id, [{:room_a, "page"}], [], "test-user-id", self(),
         {waiter_ref, started_at}}
      )

      capture_log(fn -> process_message(conn, nil, nil) end)

      assert_receive {:apply_deltas_remote_reply, ^instance_id, {^waiter_ref, ^started_at},
                      :stale}

      assert SubscriptionRegistry.bindings_of(instance_id) == %{}
    end

    test "applies a command that started after the bindings were replaced" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())
      SubscriptionRegistry.replace_bindings(instance_id, [], "test-user-id")

      started_at = replaced_at_of(instance_id) + 1

      conn = prepared_test_conn()
      waiter_ref = make_ref()

      send(
        self(),
        {:apply_deltas_remote, instance_id, [{:room_a, "page"}], [], "test-user-id", self(),
         {waiter_ref, started_at}}
      )

      process_message(conn, nil, nil)

      assert_receive {:apply_deltas_remote_reply, ^instance_id, {^waiter_ref, ^started_at},
                      {[{:room_a, "page"}], []}}
    end
  end

  # The slot a node on an earlier release sends, a bare ref with no start time.
  describe "process_message/4 on {:apply_deltas_remote, ...} with a bare waiter ref" do
    test "applies the deltas ungated, even when the bindings were replaced since" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())
      SubscriptionRegistry.replace_bindings(instance_id, [], "test-user-id")

      conn = prepared_test_conn()
      waiter_ref = make_ref()

      send(
        self(),
        {:apply_deltas_remote, instance_id, [{:room_a, "page"}], [], "test-user-id", self(),
         waiter_ref}
      )

      process_message(conn, nil, nil)

      assert_receive {:apply_deltas_remote_reply, ^instance_id, ^waiter_ref,
                      {[{:room_a, "page"}], []}}

      assert SubscriptionRegistry.bindings_of(instance_id) == %{
               {:room_a, "page"} => "test-user-id"
             }
    end

    test "stays silent when this node does not hold the connection" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"

      conn = prepared_test_conn()
      waiter_ref = make_ref()

      send(
        self(),
        {:apply_deltas_remote, instance_id, [{:room_a, "page"}], [], "test-user-id", self(),
         waiter_ref}
      )

      assert process_message(conn, nil, nil) == {:cont, conn}

      refute_receive {:apply_deltas_remote_reply, ^instance_id, ^waiter_ref, _result}
    end
  end

  describe "process_message/4 on {:broadcast_action, ...}" do
    test "emits one bundled event: broadcast chunk carrying all matching cids" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      channel = {:room, 1}

      SubscriptionRegistry.attach_connection(
        instance_id,
        nil,
        nil,
        self(),
        [{{channel, "chat"}, nil}, {{channel, "sidebar"}, nil}]
      )

      send(self(), {:broadcast_action, channel, :my_action, %{}, []})

      {:cont, updated_conn} = process_message(conn, nil, nil)

      assert updated_conn.resp_body =~ "event: broadcast\n"

      # Only one event chunk total (the bundled one), not one per cid.
      assert length(String.split(updated_conn.resp_body, "event: broadcast\n", trim: true)) == 1

      serialized = Serializer.serialize!({:my_action, %{}, ["chat", "sidebar"]})
      expected = Jason.decode!(serialized)

      assert {"broadcast", _id, %{"chunks" => [], "data" => ^expected}} =
               decode_envelope(updated_conn.resp_body)
    end

    test "emits nothing when no binding matches the broadcast's channel" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      conn = prepared_test_conn_with_identities(instance_id: instance_id)

      SubscriptionRegistry.attach_connection(
        instance_id,
        nil,
        nil,
        self(),
        [{{{:room, 2}, "chat"}, nil}]
      )

      send(self(), {:broadcast_action, {:room, 1}, :my_action, %{}, []})

      {:cont, updated_conn} = process_message(conn, nil, nil)

      assert updated_conn.resp_body == ""
    end

    test "emits nothing when no registry entry exists for the instance" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      conn = prepared_test_conn_with_identities(instance_id: instance_id)

      send(self(), {:broadcast_action, {:room, 1}, :my_action, %{}, []})

      {:cont, updated_conn} = process_message(conn, nil, nil)

      assert updated_conn.resp_body == ""
    end

    test "drops the broadcast when the conn's instance identity is in excluded_identities" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      conn = prepared_test_conn_with_identities(instance_id: instance_id)

      SubscriptionRegistry.attach_connection(
        instance_id,
        nil,
        nil,
        self(),
        [{{{:room, 1}, "chat"}, nil}]
      )

      send(self(), {:broadcast_action, {:room, 1}, :my_action, %{}, [{:instance, instance_id}]})

      {:cont, updated_conn} = process_message(conn, nil, nil)

      assert updated_conn.resp_body == ""
    end

    test "drops the broadcast when the connection's session identity is in excluded_identities" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      conn = prepared_test_conn_with_identities(instance_id: instance_id, session_id: session_id)

      SubscriptionRegistry.attach_connection(
        instance_id,
        session_id,
        nil,
        self(),
        [{{{:room, 1}, "chat"}, nil}]
      )

      send(self(), {:broadcast_action, {:room, 1}, :my_action, %{}, [{:session, session_id}]})

      {:cont, updated_conn} = process_message(conn, session_id, nil)

      assert updated_conn.resp_body == ""
    end

    test "drops the broadcast when the connection's user identity is in excluded_identities" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      user_id = "test-user-#{:erlang.unique_integer([:positive])}"
      conn = prepared_test_conn_with_identities(instance_id: instance_id, user_id: user_id)

      SubscriptionRegistry.attach_connection(
        instance_id,
        nil,
        user_id,
        self(),
        [{{{:room, 1}, "chat"}, nil}]
      )

      send(self(), {:broadcast_action, {:room, 1}, :my_action, %{}, [{:user, user_id}]})

      {:cont, updated_conn} = process_message(conn, nil, user_id)

      assert updated_conn.resp_body == ""
    end

    test "excludes against the reconciled loop-state identity, not the conn's attach-time identity" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      conn = prepared_test_conn_with_identities(instance_id: instance_id, user_id: "stale-user")

      SubscriptionRegistry.attach_connection(
        instance_id,
        nil,
        "fresh-user",
        self(),
        [{{{:room, 1}, "chat"}, nil}]
      )

      # The connection logged in mid-stream: the conn still carries the
      # attach-time user ("stale-user"), but the loop state holds "fresh-user".
      # Excluding the reconciled user drops the broadcast.
      send(self(), {:broadcast_action, {:room, 1}, :my_action, %{}, [{:user, "fresh-user"}]})

      {:cont, updated_conn} = process_message(conn, nil, "fresh-user")

      assert updated_conn.resp_body == ""
    end

    test "does not exclude against the conn's stale attach-time identity" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      conn = prepared_test_conn_with_identities(instance_id: instance_id, user_id: "stale-user")

      SubscriptionRegistry.attach_connection(
        instance_id,
        nil,
        "fresh-user",
        self(),
        [{{{:room, 1}, "chat"}, nil}]
      )

      # Excluding the conn's stale attach-time user must NOT drop the broadcast:
      # the reconciled loop-state identity is "fresh-user".
      send(self(), {:broadcast_action, {:room, 1}, :my_action, %{}, [{:user, "stale-user"}]})

      {:cont, updated_conn} = process_message(conn, nil, "fresh-user")

      assert updated_conn.resp_body =~ "event: broadcast\n"
    end

    test "dispatches when excluded_identities contains identities that don't match the conn" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      conn = prepared_test_conn_with_identities(instance_id: instance_id)

      SubscriptionRegistry.attach_connection(
        instance_id,
        nil,
        nil,
        self(),
        [{{{:room, 1}, "chat"}, nil}]
      )

      send(
        self(),
        {:broadcast_action, {:room, 1}, :my_action, %{}, [{:instance, "other-instance"}]}
      )

      {:cont, updated_conn} = process_message(conn, nil, nil)

      assert updated_conn.resp_body =~ "event: broadcast\n"
    end
  end

  describe "process_message/4 on {:close, ...}" do
    test "halts" do
      conn = prepared_test_conn()
      send(self(), {:close, :superseded})

      assert {:halt, ^conn} = process_message(conn, nil, nil)
    end
  end

  describe "process_message/4 on {:EXIT, ...}" do
    # A cut session's client can only be caught up by coming back, which it does once the stream
    # ends - left open, it would wait on a stream nothing writes to again.
    test "halts when the sync session ended" do
      conn = prepared_test_conn()
      session = spawn(fn -> :ok end)
      send(self(), {:EXIT, session, {:shutdown, :client_stalled}})

      assert {:halt, ^conn} = process_message(conn, nil, nil, sync_session: session)
    end

    test "continues when a session the stream replaced ended" do
      conn = prepared_test_conn()
      replaced_session = spawn(fn -> :ok end)
      session = spawn(fn -> :ok end)
      send(self(), {:EXIT, replaced_session, :normal})

      assert {:cont, ^conn} = process_message(conn, nil, nil, sync_session: session)
    end
  end

  describe "process_message/4 on {:sync_refill, ...}" do
    # Started as a stream connecting now would be: this greeting names another model, so starting
    # it tells the client to reload, which is how the test sees it started without a database.
    test "tells the client to resync and starts a session in place of the one that asked" do
      conn = prepared_greeting_conn()
      old_session = held_sync_session_stub()
      ref = Process.monitor(old_session)

      send(self(), {:sync_refill, old_session, :gap_too_large})

      assert {:cont, _conn, "session-1", 7, nil} =
               process_message(conn, "session-1", 7, sync_session: old_session)

      assert_received {:sync_resync, :gap_too_large}
      assert_received {:sync_reload, :data_model_digest}
      assert_receive {:sync_stop_received, ^old_session}
      {:links, links} = Process.info(self(), :links)
      refute old_session in links

      send(old_session, :go)
      assert_receive {:DOWN, ^ref, :process, ^old_session, :normal}
    end

    test "passes over one from a session the stream replaced" do
      conn = prepared_greeting_conn()
      replaced_session = spawn(fn -> :ok end)
      session = sync_session_stub()

      send(self(), {:sync_refill, replaced_session, :gap_too_large})

      assert {:cont, ^conn} = process_message(conn, "session-1", 7, sync_session: session)

      refute_received {:sync_resync, _reason}
      refute_received {:sync_reload, _reason}
    end
  end

  describe "process_message/4 on {:compilation_error, ...}" do
    test "pushes a compilation_error SSE event" do
      conn = prepared_test_conn()
      send(self(), {:compilation_error, [[%{text: "boom", tone: :banner}]]})

      {:cont, updated_conn} = process_message(conn, nil, nil)

      assert updated_conn.resp_body =~ "event: compilation_error\nid: "
      assert updated_conn.resp_body =~ ~s|\ndata: [[{"text":"boom","tone":"banner"}]]\n\n|
    end
  end

  describe "process_message/4 on :compiled" do
    test "pushes a compiled SSE event" do
      conn = prepared_test_conn()
      send(self(), :compiled)

      {:cont, updated_conn} = process_message(conn, nil, nil)

      assert updated_conn.resp_body =~ ~r/\Aevent: compiled\nid: \d+\ndata:\n\n\z/
    end

    # Started as a stream connecting now would be: this greeting names another model, so starting
    # it tells the client to reload, which is how the test sees it started without a database.
    test "starts syncing a stream that connected while the data model was held" do
      conn = prepared_greeting_conn()
      send(self(), :compiled)

      assert {:cont, _conn, "session-1", 7, nil} =
               process_message(conn, "session-1", 7, sync_session: {:held, true})

      assert_received {:sync_reload, :data_model_digest}
    end

    test "keeps a stream waiting while the data model is still held" do
      on_exit(&Model.release/0)

      conn = prepared_greeting_conn()
      Model.hold()
      send(self(), :compiled)

      assert {:cont, _conn, "session-1", 7, {:held, false}} =
               process_message(conn, "session-1", 7, sync_session: {:held, false})

      refute_received {:sync_reload, _reason}
    end

    test "starts no syncing in a stream that belongs to no test, with one warning" do
      start_supervised!(Store)
      Store.refuse_unowned()

      conn = prepared_greeting_conn()
      send(self(), :compiled)

      {result, log} =
        with_log(fn -> process_message(conn, "session-1", 7, sync_session: {:held, true}) end)

      assert {:cont, _conn, "session-1", 7, nil} = result

      expected_msg =
        "Hologram: a live stream that belongs to no test doesn't sync, since it has no database to use. In an async test only the Chrome browsers that `use Wallaby.Feature` starts use the test's database, with `use Hologram.Test.E2ECase` before it. A test that uses any other browser or client needs async: false"

      assert [_before, _after] = String.split(log, expected_msg)

      refute_received {:sync_reload, _reason}
    end

    test "starts syncing a stream of a test while those of no test are refused" do
      start_supervised!(Store)
      Store.refuse_unowned()

      instance = Instance.new("my_db")
      Instance.put_current(instance)

      conn = prepared_greeting_conn()
      send(self(), :compiled)

      assert {:cont, _conn, "session-1", 7, nil} =
               process_message(conn, "session-1", 7, sync_session: {:held, true})

      assert_received {:sync_reload, :data_model_digest}
    end

    test "starts no syncing in a stream of a sandbox, with no warning" do
      start_supervised!(Store)
      Store.refuse_unowned()

      sandbox = Instance.new_sandbox("my_db", :my_pool, self())
      Instance.put_current(sandbox)

      conn = prepared_greeting_conn()
      send(self(), :compiled)

      {result, log} =
        with_log(fn -> process_message(conn, "session-1", 7, sync_session: {:held, true}) end)

      assert {:cont, _conn, "session-1", 7, nil} = result
      refute log =~ "doesn't sync"

      refute_received {:sync_reload, _reason}
    end

    test "warns of nothing in a stream of no test that doesn't greet" do
      start_supervised!(Store)
      Store.refuse_unowned()

      conn = Plug.Conn.fetch_query_params(prepared_test_conn())
      send(self(), :compiled)

      {result, log} =
        with_log(fn -> process_message(conn, "session-1", 7, sync_session: {:held, true}) end)

      assert {:cont, _conn, "session-1", 7, nil} = result
      refute log =~ "a live stream that belongs to no test"
    end
  end

  describe "process_message/4 on :css_changed" do
    setup do
      setup_asset_path_registry(AssetPathRegistryStub)
    end

    test "pushes a css_changed SSE event with the app's asset paths, leaving out Hologram's bundles",
         %{mapping: mapping} do
      conn = prepared_test_conn()
      send(self(), :css_changed)

      {:cont, updated_conn} = process_message(conn, nil, nil)

      app_asset_paths = Map.drop(mapping, ["hologram/runtime.js"])

      envelope_regex = ~r/\Aevent: css_changed\nid: \d+\ndata: (.+)\n\n\z/
      assert [_chunk, data] = Regex.run(envelope_regex, updated_conn.resp_body)

      assert JSON.decode!(data) == app_asset_paths
    end
  end

  describe "process_message/4 on :database_mismatch" do
    test "pushes a database_mismatch SSE event" do
      conn = prepared_test_conn()
      send(self(), :database_mismatch)

      {:cont, updated_conn} = process_message(conn, nil, nil)

      assert updated_conn.resp_body =~ ~r/\Aevent: database_mismatch\nid: \d+\ndata:\n\n\z/
    end

    test "starts no syncing in a stream that connected while the data model was held" do
      conn = prepared_greeting_conn()
      send(self(), :database_mismatch)

      assert {:cont, _conn} =
               process_message(conn, "session-1", 7, sync_session: {:held, true})

      refute_received {:sync_reload, _reason}
    end
  end

  describe "process_message/4 on {:drop_channel, ...}" do
    test "drops every cid bound to the channel and pushes a drop_sub_receipts SSE event" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"

      SubscriptionRegistry.attach_connection(
        instance_id,
        nil,
        nil,
        self(),
        [
          {{:notifications, "c1"}, nil},
          {{:notifications, "c2"}, nil},
          {{:other_channel, "c3"}, nil}
        ]
      )

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      send(self(), {:drop_channel, :notifications})

      {:cont, updated_conn} = process_message(conn, nil, nil)

      assert updated_conn.resp_body =~ "event: drop_sub_receipts\nid: "
      assert SubscriptionRegistry.bindings_of(instance_id) == %{{:other_channel, "c3"} => nil}
    end

    test "unsubscribes from the channel's PubSub topic" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      topic = Realtime.channel_topic(:notifications)

      SubscriptionRegistry.attach_connection(
        instance_id,
        nil,
        nil,
        self(),
        [{{:notifications, "c1"}, nil}]
      )

      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      send(self(), {:drop_channel, :notifications})

      process_message(conn, nil, nil)

      Phoenix.PubSub.broadcast(Hologram.PubSub, topic, :hello)

      refute_receive :hello
    end

    test "is a no-op when no bindings exist for the channel" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"

      SubscriptionRegistry.attach_connection(
        instance_id,
        nil,
        nil,
        self(),
        [{{:other_channel, "c1"}, nil}]
      )

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      send(self(), {:drop_channel, :notifications})

      {:cont, updated_conn} = process_message(conn, nil, nil)

      refute updated_conn.resp_body =~ "event: drop_sub_receipts"
      assert SubscriptionRegistry.bindings_of(instance_id) == %{{:other_channel, "c1"} => nil}
    end
  end

  describe "process_message/4 on {:drop_sub_receipts, ...}" do
    test "drops the binding and pushes a drop_sub_receipts SSE event" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"

      SubscriptionRegistry.attach_connection(
        instance_id,
        nil,
        nil,
        self(),
        [{{:notifications, "c1"}, nil}]
      )

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      send(self(), {:drop_sub_receipts, [{:notifications, "c1"}]})

      {:cont, updated_conn} = process_message(conn, nil, nil)

      assert updated_conn.resp_body =~ "event: drop_sub_receipts\nid: "
      assert SubscriptionRegistry.bindings_of(instance_id) == %{}
    end

    test "unsubscribes from the zero-crossing channel's PubSub topic" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      topic = Realtime.channel_topic(:notifications)

      SubscriptionRegistry.attach_connection(
        instance_id,
        nil,
        nil,
        self(),
        [{{:notifications, "c1"}, nil}]
      )

      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      send(self(), {:drop_sub_receipts, [{:notifications, "c1"}]})

      process_message(conn, nil, nil)

      Phoenix.PubSub.broadcast(Hologram.PubSub, topic, :hello)

      refute_receive :hello
    end
  end

  describe "process_message/4 on {:emit_removed_while_opening, ...}" do
    test "tells the client of the keys that aren't bound" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      SubscriptionRegistry.attach_connection(instance_id, nil, nil, self(), [{{:b, "page"}, nil}])

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      send(self(), {:emit_removed_while_opening, [{:a, "page"}, {:b, "page"}]})

      assert {:cont, updated_conn} = process_message(conn, nil, nil)

      id = last_event_id(updated_conn.resp_body)

      assert updated_conn.resp_body == encode_drop_sub_receipts_envelope(id, [{:a, "page"}])
      assert SubscriptionRegistry.bindings_of(instance_id) == %{{:b, "page"} => nil}
    end

    test "writes nothing when all the keys are bound" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      SubscriptionRegistry.attach_connection(instance_id, nil, nil, self(), [{{:a, "page"}, nil}])

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      send(self(), {:emit_removed_while_opening, [{:a, "page"}]})

      assert {:cont, updated_conn} = process_message(conn, nil, nil)
      assert updated_conn.resp_body == conn.resp_body
    end
  end

  describe "process_message/4 on :heartbeat" do
    test "writes a heartbeat event" do
      conn = prepared_test_conn()
      send(self(), :heartbeat)

      {:cont, updated_conn} = process_message(conn, nil, nil)

      assert updated_conn.resp_body == "event: heartbeat\ndata:\n\n"
    end

    test "schedules the next heartbeat after handling one" do
      conn = prepared_test_conn()
      send(self(), :heartbeat)

      process_message(conn, nil, nil, heartbeat_interval_ms: 30)

      assert_receive :heartbeat
    end
  end

  describe "process_message/4 on {:identity_changed, ...}" do
    # Every tab hears it from its own stream, whichever tab of its group leads.
    test "tells the client who its session is now, though it isn't syncing" do
      conn = Plug.Conn.fetch_query_params(prepared_test_conn())
      send(self(), {:identity_changed, "session-1", 8, "1.tag"})

      {:cont, updated_conn, _session_id, _user_id, nil} = process_message(conn, "session-1", 7)

      assert "event: sync_identity\nid: " <> rest = updated_conn.resp_body
      [_match, data] = Regex.run(~r/\A\d+\ndata: (.*)\n\n\z/, rest)

      assert Jason.decode!(data) == %{
               "actor_entity_id" => nil,
               "actor_key" => "i8",
               "identity_tag" => "1.tag",
               "protocol_version" => 1,
               "sync_tokens_digest" => nil
             }
    end

    # The client follows the change from it, and then knows the resync for its tag.
    test "tells the client ahead of the resync" do
      conn = Plug.Conn.fetch_query_params(prepared_test_conn())
      send(self(), {:identity_changed, "session-1", 8, "1.tag"})

      {:cont, followed_conn, _session_id, _user_id, _sync_session} =
        process_message(conn, "session-1", 7, sync_session: sync_session_stub())

      {:cont, resynced_conn} = process_message(followed_conn, "session-1", 8)

      assert Regex.scan(~r/^event: (\w+)$/m, resynced_conn.resp_body, capture: :all_but_first) ==
               [["sync_identity"], ["sync_resync"]]
    end

    # A raise would end the stream, and the tab would never hear of the change. This suite stands
    # up no query cache, so the read of a user's row raises.
    test "tells the client without the user's row or a digest of the sync tokens when reading it fails" do
      user_id = "3rrX7lDxWDEFgiyP0LHGP9"
      conn = Plug.Conn.fetch_query_params(prepared_test_conn())
      send(self(), {:identity_changed, "session-1", user_id, "1.tag"})

      log =
        capture_log(fn ->
          assert {:cont, updated_conn, _session_id, _user_id, nil} =
                   FinalSeq.with_pinned(4_216, "0123456789abcdef0123456789abcdef", fn ->
                     process_message(conn, "session-1", 7)
                   end)

          send(self(), {:updated_conn, updated_conn})
        end)

      assert_received {:updated_conn, updated_conn}

      assert "event: sync_identity\nid: " <> rest = updated_conn.resp_body
      [_match, data] = Regex.run(~r/\A\d+\ndata: (.*)\n\n\z/, rest)

      assert %{"actor_entity_id" => ^user_id, "identity_tag" => "1.tag"} =
               payload = Jason.decode!(data)

      assert Map.fetch!(payload, "sync_tokens_digest") == nil
      refute Map.has_key?(payload, "user_row")

      assert log =~ "reading the session user's row failed"
    end

    # The stream's fill after the hold brings the row, for a type the tab syncs.
    test "tells the client without the user's row while the data model is held" do
      on_exit(&Model.release/0)

      user_id = "3rrX7lDxWDEFgiyP0LHGP9"
      conn = Plug.Conn.fetch_query_params(prepared_test_conn())
      Model.hold()
      send(self(), {:identity_changed, "session-1", user_id, "1.tag"})

      log =
        capture_log(fn ->
          assert {:cont, updated_conn, _session_id, _user_id, nil} =
                   process_message(conn, "session-1", 7)

          send(self(), {:updated_conn, updated_conn})
        end)

      assert_received {:updated_conn, updated_conn}

      assert "event: sync_identity\nid: " <> rest = updated_conn.resp_body
      [_match, data] = Regex.run(~r/\A\d+\ndata: (.*)\n\n\z/, rest)

      payload = Jason.decode!(data)

      refute Map.has_key?(payload, "user_row")
      assert log == ""
    end

    test "carries the new identity in the return tuple" do
      conn = Plug.Conn.fetch_query_params(prepared_test_conn())
      send(self(), {:identity_changed, "new-session-id", 7, "1.tag"})

      assert {:cont, _conn, "new-session-id", 7, _sync_session} =
               process_message(conn, "old-session-id", nil)
    end

    # Who the client is decides what its session lets through, and that is fixed when the session
    # starts. A stream that stays open across a login, a logout or a switch would otherwise go on
    # filtering rows as whoever was there before, and the client would go on holding them.
    test "sends the client through the resync door when its identity changes" do
      conn = Plug.Conn.fetch_query_params(prepared_test_conn())
      old_session = sync_session_stub()

      send(self(), {:identity_changed, "session-1", 8, "1.tag"})

      {:cont, _conn, _session_id, _user_id, _sync_session} =
        process_message(conn, "session-1", 7, sync_session: old_session)

      assert_received {:sync_resync, :identity, "1.tag"}
    end

    # The rows are still this user's, so the client keeps them readable through the refill.
    test "refills in place when only the session id changes" do
      conn = Plug.Conn.fetch_query_params(prepared_test_conn())
      old_session = sync_session_stub()

      send(self(), {:identity_changed, "session-2", 7, "1.tag"})

      {:cont, _conn, "session-2", 7, _sync_session} =
        process_message(conn, "session-1", 7, sync_session: old_session)

      assert_received {:sync_resync, :session, "1.tag"}
      refute_received {:sync_resync, :identity, _tag}
    end

    test "refills in place when a visitor gets a new session id" do
      conn = Plug.Conn.fetch_query_params(prepared_test_conn())
      old_session = sync_session_stub()

      send(self(), {:identity_changed, "session-2", nil, "1.tag"})

      {:cont, _conn, "session-2", nil, _sync_session} =
        process_message(conn, "session-1", nil, sync_session: old_session)

      assert_received {:sync_resync, :session, "1.tag"}
      refute_received {:sync_resync, :identity, _tag}
    end

    test "refills in place a stream waiting for a held data model when only the session id changes" do
      on_exit(&Model.release/0)

      conn = prepared_greeting_conn()
      Model.hold()
      send(self(), {:identity_changed, "session-2", 7, "1.tag"})

      assert {:cont, _conn, "session-2", 7, {:held, false}} =
               process_message(conn, "session-1", 7, sync_session: {:held, true})

      assert_received {:sync_resync, :session, "1.tag"}
      refute_received {:sync_resync, :identity, _tag}
    end

    test "stops the session that was serving the identity it replaced" do
      conn = Plug.Conn.fetch_query_params(prepared_test_conn())
      old_session = held_sync_session_stub()
      ref = Process.monitor(old_session)

      send(self(), {:identity_changed, "session-1", 8, "1.tag"})

      process_message(conn, "session-1", 7, sync_session: old_session)

      # Unlinked while it is still alive: whatever it ends with is not this stream's business.
      assert_receive {:sync_stop_received, ^old_session}
      {:links, links} = Process.info(self(), :links)
      refute old_session in links

      send(old_session, :go)
      assert_receive {:DOWN, ^ref, :process, ^old_session, :normal}
    end

    # A session waiting for this stream to say it wrote a chunk never answers a stop it is waited
    # on for, so the stream asks and goes on.
    @tag timeout: 5_000
    test "goes on without waiting for the session it replaced to stop" do
      conn = Plug.Conn.fetch_query_params(prepared_test_conn())

      old_session =
        spawn_link(fn ->
          receive do
            :never -> :ok
          end
        end)

      on_exit(fn -> Process.exit(old_session, :kill) end)

      send(self(), {:identity_changed, "session-1", 8, "1.tag"})

      assert {:cont, _conn, _session_id, _user_id, _sync_session} =
               process_message(conn, "session-1", 7, sync_session: old_session)

      # Unlinked as well: whatever it ends with is no longer this stream's to go down with.
      {:links, links} = Process.info(self(), :links)
      refute old_session in links
    end

    # The client may hold rows from before the hold, as who it was, and the session that starts
    # once the hold is released fills it afresh rather than resuming.
    test "sends a stream waiting for a held data model through the resync door" do
      on_exit(&Model.release/0)

      conn = prepared_greeting_conn()
      Model.hold()
      send(self(), {:identity_changed, "session-1", 8, "1.tag"})

      assert {:cont, _conn, "session-1", 8, {:held, false}} =
               process_message(conn, "session-1", 7, sync_session: {:held, true})

      assert_received {:sync_resync, :identity, "1.tag"}
    end

    # A stream carrying no sync at all - a client built before any of it, or one whose build has
    # no data model - has nothing to rescope, and must not be disturbed for it.
    test "leaves a connection that is not syncing alone" do
      conn = Plug.Conn.fetch_query_params(prepared_test_conn())
      send(self(), {:identity_changed, "session-1", 8, "1.tag"})

      assert {:cont, _conn, _session_id, _user_id, nil} =
               process_message(conn, "session-1", 7)

      refute_received {:sync_resync, _reason, _tag}
    end

    test "subscribes to the user identity topic on login (nil -> 7)" do
      conn = prepared_test_conn()
      send(self(), {:identity_changed, "session-1", 7, "1.tag"})

      process_message(conn, "session-1", nil)

      user_topic = Realtime.identity_topic(:user, 7)
      Phoenix.PubSub.broadcast(Hologram.PubSub, user_topic, :hello)

      assert_receive :hello
    end

    test "unsubscribes from the user identity topic on logout (7 -> nil)" do
      conn = prepared_test_conn()
      user_topic = Realtime.identity_topic(:user, 7)
      Phoenix.PubSub.subscribe(Hologram.PubSub, user_topic)

      send(self(), {:identity_changed, "session-1", nil, "1.tag"})

      process_message(conn, "session-1", 7)

      Phoenix.PubSub.broadcast(Hologram.PubSub, user_topic, :hello)

      refute_receive :hello
    end

    test "swaps the user identity topic on account switch (7 -> 8)" do
      conn = prepared_test_conn()
      old_topic = Realtime.identity_topic(:user, 7)
      new_topic = Realtime.identity_topic(:user, 8)

      Phoenix.PubSub.subscribe(Hologram.PubSub, old_topic)

      send(self(), {:identity_changed, "session-1", 8, "1.tag"})

      process_message(conn, "session-1", 7)

      Phoenix.PubSub.broadcast(Hologram.PubSub, old_topic, :hello_old)
      Phoenix.PubSub.broadcast(Hologram.PubSub, new_topic, :hello_new)

      refute_receive :hello_old
      assert_receive :hello_new
    end

    test "swaps the session identity topic on session rotation (S -> S' with user_id unchanged)" do
      conn = prepared_test_conn()
      old_topic = Realtime.identity_topic(:session, "session-old")
      new_topic = Realtime.identity_topic(:session, "session-new")

      Phoenix.PubSub.subscribe(Hologram.PubSub, old_topic)

      send(self(), {:identity_changed, "session-new", 7, "1.tag"})

      process_message(conn, "session-old", 7)

      Phoenix.PubSub.broadcast(Hologram.PubSub, old_topic, :hello_old)
      Phoenix.PubSub.broadcast(Hologram.PubSub, new_topic, :hello_new)

      refute_receive :hello_old
      assert_receive :hello_new
    end

    test "updates the registry's identity record" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"

      SubscriptionRegistry.attach_connection(instance_id, "old-session", 7, self(), [])

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      send(self(), {:identity_changed, "new-session", 8, "1.tag"})

      process_message(conn, "old-session", 7)

      assert SubscriptionRegistry.identity_of(instance_id) == {"new-session", 8}
    end

    test "pushes a drop_sub_receipts SSE event when user_id change drops bindings" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"

      SubscriptionRegistry.attach_connection(
        instance_id,
        "session-1",
        7,
        self(),
        [{{:notifications, "c1"}, 7}]
      )

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      send(self(), {:identity_changed, "session-1", 8, "1.tag"})

      {:cont, updated_conn, _session, _user, _sync_session} =
        process_message(conn, "session-1", 7)

      assert updated_conn.resp_body =~ "event: drop_sub_receipts\nid: "
      assert SubscriptionRegistry.bindings_of(instance_id) == %{}
    end

    test "does not push a drop_sub_receipts SSE event on session rotation alone" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"

      SubscriptionRegistry.attach_connection(
        instance_id,
        "session-old",
        7,
        self(),
        [{{:notifications, "c1"}, 7}]
      )

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      send(self(), {:identity_changed, "session-new", 7, "1.tag"})

      {:cont, updated_conn, _session, _user, _sync_session} =
        process_message(conn, "session-old", 7)

      refute updated_conn.resp_body =~ "event: drop_sub_receipts"
      assert SubscriptionRegistry.bindings_of(instance_id) == %{{:notifications, "c1"} => 7}
    end

    test "unsubscribes from the zero-crossing channel's PubSub topic on identity drop" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      topic = Realtime.channel_topic(:notifications)

      SubscriptionRegistry.attach_connection(
        instance_id,
        "session-1",
        7,
        self(),
        [{{:notifications, "c1"}, 7}]
      )

      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      send(self(), {:identity_changed, "session-1", 8, "1.tag"})

      process_message(conn, "session-1", 7)

      Phoenix.PubSub.broadcast(Hologram.PubSub, topic, :hello)

      refute_receive :hello
    end
  end

  describe "process_message/4 on :refresh_receipts" do
    test "pushes a refresh_sub_receipts SSE event when the instance has bindings" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"

      SubscriptionRegistry.attach_connection(
        instance_id,
        nil,
        nil,
        self(),
        [{{:notifications, "c1"}, nil}]
      )

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      send(self(), :refresh_receipts)

      {:cont, updated_conn} = process_message(conn, nil, nil)

      assert updated_conn.resp_body =~ "event: refresh_sub_receipts\nid: "
      assert updated_conn.resp_body =~ "\ndata: "
    end

    test "writes nothing when the instance has no bindings" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      send(self(), :refresh_receipts)

      {:cont, updated_conn} = process_message(conn, nil, nil)

      assert updated_conn.resp_body == ""
    end

    test "schedules the next refresh after handling one" do
      conn = prepared_test_conn()
      send(self(), :refresh_receipts)

      process_message(conn, nil, nil, receipts_refresh_interval_ms: 30)

      assert_receive :refresh_receipts
    end
  end

  describe "process_message/4 on {:reload, ...}" do
    test "pushes a reload SSE event naming the rebuilt pages" do
      conn = prepared_test_conn()
      send(self(), {:reload, [Module2]})

      {:cont, updated_conn} = process_message(conn, nil, nil)

      assert updated_conn.resp_body =~ "event: reload\nid: "
      assert updated_conn.resp_body =~ ~s|\ndata: ["Elixir.Module2"]\n\n|
    end

    test "pushes a reload SSE event naming every tab" do
      conn = prepared_test_conn()
      send(self(), {:reload, :all})

      {:cont, updated_conn} = process_message(conn, nil, nil)

      assert updated_conn.resp_body =~ ~s|\ndata: "all"\n\n|
    end
  end

  describe "process_message/4 on {:replace_subscriptions, ...}" do
    test "replaces the bindings of the conn's instance" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      SubscriptionRegistry.apply_deltas(instance_id, [{:room_a, "page"}], [], "test-user-id")

      # Seeding the binding emits a zero-crossing to this process. Consume it, or the
      # pump's {:sub, channel} clause matches it ahead of the message under test.
      assert_receive {:sub, :room_a}

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      send(self(), {:replace_subscriptions, [{:room_b, "page"}], "test-user-id"})

      process_message(conn, nil, nil)

      assert SubscriptionRegistry.bindings_of(instance_id) == %{
               {:room_b, "page"} => "test-user-id"
             }
    end

    test "emits the zero-crossings the replacement implies" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      send(self(), {:replace_subscriptions, [{:room_a, "page"}], "test-user-id"})

      process_message(conn, nil, nil)

      assert_receive {:sub, :room_a}
    end

    test "continues the message pump" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      send(self(), {:replace_subscriptions, [{:room_a, "page"}], "test-user-id"})

      assert {:cont, _updated_conn} = process_message(conn, nil, nil)
    end

    test "keeps the newer page's bindings when the switch of the page left arrives late" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      conn = prepared_test_conn_with_identities(instance_id: instance_id)

      send(self(), {:replace_subscriptions, [{{:room_b, "page"}, 0}], "test-user-id", 20, nil})
      assert {:cont, conn} = process_message(conn, nil, nil)

      assert_receive {:sub, :room_b}

      send(self(), {:replace_subscriptions, [{{:room_a, "page"}, 0}], "test-user-id", 10, nil})
      assert {:cont, _updated_conn} = process_message(conn, nil, nil)

      assert SubscriptionRegistry.bindings_of(instance_id) == %{
               {:room_b, "page"} => "test-user-id"
             }
    end

    test "ignores the copies sent for connections on an earlier release" do
      copied_sub_keys = MapSet.new([{:room_a, "page"}])

      for copy <- [
            {:replace_subscriptions, copied_sub_keys, "test-user-id"},
            {:replace_subscriptions, copied_sub_keys, "test-user-id", 20}
          ] do
        instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
        :ok = SubscriptionRegistry.register_connection(instance_id, self())

        conn = prepared_test_conn_with_identities(instance_id: instance_id)
        send(self(), copy)

        assert {:cont, _updated_conn} = process_message(conn, nil, nil)

        assert SubscriptionRegistry.bindings_of(instance_id) == %{}
      end
    end

    test "applies a numbered switch sent by a node on v0.13.4" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      conn = prepared_test_conn_with_identities(instance_id: instance_id)

      send(self(), {:replace_subscriptions, [{:room_b, "page"}], "test-user-id", 20})
      assert {:cont, conn} = process_message(conn, nil, nil)

      assert_receive {:sub, :room_b}

      send(self(), {:replace_subscriptions, [{:room_a, "page"}], "test-user-id", 10})
      assert {:cont, _updated_conn} = process_message(conn, nil, nil)

      assert SubscriptionRegistry.bindings_of(instance_id) == %{
               {:room_b, "page"} => "test-user-id"
             }
    end

    test "applies a switch with no number after a numbered one" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      conn = prepared_test_conn_with_identities(instance_id: instance_id)

      send(self(), {:replace_subscriptions, [{{:room_b, "page"}, 0}], "test-user-id", 20, nil})
      assert {:cont, conn} = process_message(conn, nil, nil)

      assert_receive {:sub, :room_b}

      send(self(), {:replace_subscriptions, [{:room_a, "page"}], "test-user-id"})
      assert {:cont, _updated_conn} = process_message(conn, nil, nil)

      assert SubscriptionRegistry.bindings_of(instance_id) == %{
               {:room_a, "page"} => "test-user-id"
             }
    end

    test "keeps a subscription granted after the last one the client had heard of" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      initial_conn = prepared_test_conn_with_identities(instance_id: instance_id)
      handshake_id = Plug.Conn.fetch_query_params(initial_conn).query_params["handshake_id"]

      {conn, _grant_id} = grant_subscription(initial_conn, :room_a, "test-user-id")

      send(self(), {:replace_subscriptions, [], "test-user-id", 20, {handshake_id, 0}})
      assert {:cont, updated_conn} = process_message(conn, nil, "test-user-id")

      assert SubscriptionRegistry.bindings_of(instance_id) == %{
               {:room_a, "page"} => "test-user-id"
             }

      refute_receive {:unsub, :room_a}
      assert updated_conn.resp_body == conn.resp_body
    end

    test "drops a granted subscription the client had heard of" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      initial_conn = prepared_test_conn_with_identities(instance_id: instance_id)
      handshake_id = Plug.Conn.fetch_query_params(initial_conn).query_params["handshake_id"]

      {conn, grant_id} = grant_subscription(initial_conn, :room_a, "test-user-id")

      send(self(), {:replace_subscriptions, [], "test-user-id", 20, {handshake_id, grant_id}})
      assert {:cont, updated_conn} = process_message(conn, nil, "test-user-id")

      assert SubscriptionRegistry.bindings_of(instance_id) == %{}
      assert updated_conn.resp_body == conn.resp_body
    end

    test "keeps a granted subscription when the client had heard of nothing on this stream" do
      Enum.each([{"other-handshake-id", 1_000_000_000_000}, {"", 0}], fn last_grant ->
        instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
        :ok = SubscriptionRegistry.register_connection(instance_id, self())

        initial_conn = prepared_test_conn_with_identities(instance_id: instance_id)
        {conn, _grant_id} = grant_subscription(initial_conn, :room_a, "test-user-id")

        send(self(), {:replace_subscriptions, [], "test-user-id", 20, last_grant})
        assert {:cont, _updated_conn} = process_message(conn, nil, "test-user-id")

        assert SubscriptionRegistry.bindings_of(instance_id) == %{
                 {:room_a, "page"} => "test-user-id"
               }
      end)
    end

    test "keeps no granted subscription when the request names no last grant" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      initial_conn = prepared_test_conn_with_identities(instance_id: instance_id)
      {conn, _grant_id} = grant_subscription(initial_conn, :room_a, "test-user-id")

      send(self(), {:replace_subscriptions, [], "test-user-id", 20, nil})
      assert {:cont, _updated_conn} = process_message(conn, nil, "test-user-id")

      assert SubscriptionRegistry.bindings_of(instance_id) == %{}
    end

    test "leaves the grants of the stream that superseded this one alone" do
      Enum.each([:own, :newer], fn named_stream ->
        instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
        conn = prepared_test_conn_with_identities(instance_id: instance_id)

        own_handshake_id = Plug.Conn.fetch_query_params(conn).query_params["handshake_id"]
        handshake_id = if named_stream == :own, do: own_handshake_id, else: "newer-handshake-id"

        heard_grant_id = System.unique_integer([:positive, :monotonic])
        grant_id = System.unique_integer([:positive, :monotonic])

        newer_pid = spawn(fn -> Process.sleep(:infinity) end)
        SubscriptionRegistry.attach_connection(instance_id, nil, "test-user-id", newer_pid, [])

        :ok =
          SubscriptionRegistry.grant_binding(
            instance_id,
            {:room_a, "page"},
            "test-user-id",
            grant_id,
            newer_pid
          )

        send(
          self(),
          {:replace_subscriptions, [], "test-user-id", 20, {handshake_id, heard_grant_id}}
        )

        assert {:cont, _updated_conn} = process_message(conn, nil, "test-user-id")

        assert SubscriptionRegistry.bindings_of(instance_id) == %{
                 {:room_a, "page"} => "test-user-id"
               }
      end)
    end

    test "tells the client of a later granted subscription dropped for its user" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      initial_conn = prepared_test_conn_with_identities(instance_id: instance_id)
      handshake_id = Plug.Conn.fetch_query_params(initial_conn).query_params["handshake_id"]

      {conn, _grant_id} = grant_subscription(initial_conn, :room_a, "test-user-id")

      send(self(), {:replace_subscriptions, [], "other-user-id", 20, {handshake_id, 0}})
      assert {:cont, updated_conn} = process_message(conn, nil, "test-user-id")

      assert SubscriptionRegistry.bindings_of(instance_id) == %{}

      event_id = last_event_id(updated_conn.resp_body)

      assert String.ends_with?(
               updated_conn.resp_body,
               encode_drop_sub_receipts_envelope(event_id, [{:room_a, "page"}])
             )
    end

    test "leaves out a subscription removed since the page's request and tells the client" do
      removals = [
        &Realtime.unsubscribe({:instance, &1}, :room_a, "page"),
        &Realtime.unsubscribe_all({:instance, &1}, :room_a),
        fn _instance_id ->
          Realtime.unsubscribe({:session, "test-session-id"}, :room_a, "page")
        end,
        fn _instance_id -> Realtime.unsubscribe_all({:session, "test-session-id"}, :room_a) end,
        fn _instance_id -> Realtime.unsubscribe({:user, "test-user-id"}, :room_a, "page") end,
        fn _instance_id -> Realtime.unsubscribe_all({:user, "test-user-id"}, :room_a) end
      ]

      for removal <- removals do
        instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
        :ok = SubscriptionRegistry.register_connection(instance_id, self())

        conn = prepared_test_conn_with_identities(instance_id: instance_id)
        valid_from = System.system_time(:millisecond)

        removal.(instance_id)

        subscriptions = [{{:room_a, "page"}, valid_from}, {{:room_b, "page"}, valid_from}]
        send(self(), {:replace_subscriptions, subscriptions, "test-user-id", 20, nil})

        # The user of the message counts, not the one the stream knows, which can lag.
        assert {:cont, updated_conn} = process_message(conn, "test-session-id", nil)

        assert SubscriptionRegistry.bindings_of(instance_id) == %{
                 {:room_b, "page"} => "test-user-id"
               }

        event_id = last_event_id(updated_conn.resp_body)

        assert updated_conn.resp_body ==
                 conn.resp_body <>
                   encode_drop_sub_receipts_envelope(event_id, [{:room_a, "page"}])

        assert_receive {:sub, :room_b}
        :ets.delete_all_objects(Tombstone.ets_table_name())
      end
    end

    test "keeps out a subscription whose drop was handled before the switch" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())
      SubscriptionRegistry.apply_deltas(instance_id, [{:room_a, "page"}], [], "test-user-id")
      assert_receive {:sub, :room_a}

      initial_conn = prepared_test_conn_with_identities(instance_id: instance_id)
      subscribe_to_announce_topics(initial_conn)

      valid_from = System.system_time(:millisecond)
      Realtime.unsubscribe_all({:instance, instance_id}, :room_a)
      assert {:cont, conn} = process_message(initial_conn, nil, "test-user-id")

      assert SubscriptionRegistry.bindings_of(instance_id) == %{}

      subscriptions = [{{:room_a, "page"}, valid_from}]
      send(self(), {:replace_subscriptions, subscriptions, "test-user-id", 20, nil})
      assert {:cont, _updated_conn} = process_message(conn, nil, "test-user-id")

      assert SubscriptionRegistry.bindings_of(instance_id) == %{}
    end

    test "keeps a subscription removed before the time it's valid from" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      valid_from = System.system_time(:millisecond)

      Tombstone.insert({{:user, "test-user-id"}, :room_a, "page"}, valid_from - 1)

      subscriptions = [{{:room_a, "page"}, valid_from}]
      send(self(), {:replace_subscriptions, subscriptions, "test-user-id", 20, nil})
      assert {:cont, updated_conn} = process_message(conn, nil, "test-user-id")

      assert SubscriptionRegistry.bindings_of(instance_id) == %{
               {:room_a, "page"} => "test-user-id"
             }

      assert updated_conn.resp_body == conn.resp_body
    end

    # A command's delete_subscription leaves only the plain tombstone.
    test "keeps a subscription a command deleted since the page's request" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      valid_from = System.system_time(:millisecond)

      Tombstone.insert({{:instance, instance_id}, :room_a, "page"}, valid_from + 1)

      subscriptions = [{{:room_a, "page"}, valid_from}]
      send(self(), {:replace_subscriptions, subscriptions, "test-user-id", 20, nil})
      assert {:cont, updated_conn} = process_message(conn, nil, "test-user-id")

      assert SubscriptionRegistry.bindings_of(instance_id) == %{
               {:room_a, "page"} => "test-user-id"
             }

      assert updated_conn.resp_body == conn.resp_body
    end

    test "tells the client once of a removed subscription granted later to another user" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      initial_conn = prepared_test_conn_with_identities(instance_id: instance_id)
      handshake_id = Plug.Conn.fetch_query_params(initial_conn).query_params["handshake_id"]

      valid_from = System.system_time(:millisecond)
      Tombstone.insert({{:user, "other-user-id"}, :room_a, "page"}, valid_from)

      {conn, _grant_id} = grant_subscription(initial_conn, :room_a, "test-user-id")

      subscriptions = [{{:room_a, "page"}, valid_from}]

      send(
        self(),
        {:replace_subscriptions, subscriptions, "other-user-id", 20, {handshake_id, 0}}
      )

      assert {:cont, updated_conn} = process_message(conn, nil, "test-user-id")

      assert SubscriptionRegistry.bindings_of(instance_id) == %{}

      event_id = last_event_id(updated_conn.resp_body)

      assert updated_conn.resp_body ==
               conn.resp_body <> encode_drop_sub_receipts_envelope(event_id, [{:room_a, "page"}])
    end

    test "tells the client of a removed subscription when the switch comes after a newer one" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      initial_conn = prepared_test_conn_with_identities(instance_id: instance_id)
      valid_from = System.system_time(:millisecond)
      Tombstone.insert({{:user, "test-user-id"}, :room_a, "page"}, valid_from)

      send(self(), {:replace_subscriptions, [], "test-user-id", 20, nil})
      assert {:cont, conn} = process_message(initial_conn, nil, "test-user-id")

      subscriptions = [{{:room_a, "page"}, valid_from}]
      send(self(), {:replace_subscriptions, subscriptions, "test-user-id", 10, nil})
      assert {:cont, updated_conn} = process_message(conn, nil, "test-user-id")

      assert SubscriptionRegistry.bindings_of(instance_id) == %{}

      event_id = last_event_id(updated_conn.resp_body)

      assert updated_conn.resp_body ==
               conn.resp_body <> encode_drop_sub_receipts_envelope(event_id, [{:room_a, "page"}])
    end

    test "leaves out a subscription refused before the switch and tells the client" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      conn = prepared_test_conn_with_identities(instance_id: instance_id)

      subscriptions = [{{:room_a, "page"}, nil}, {{:room_b, "page"}, 0}]
      send(self(), {:replace_subscriptions, subscriptions, "test-user-id", 20, nil})
      assert {:cont, updated_conn} = process_message(conn, nil, "test-user-id")

      assert SubscriptionRegistry.bindings_of(instance_id) == %{
               {:room_b, "page"} => "test-user-id"
             }

      event_id = last_event_id(updated_conn.resp_body)

      assert updated_conn.resp_body ==
               conn.resp_body <> encode_drop_sub_receipts_envelope(event_id, [{:room_a, "page"}])
    end

    test "doesn't tell the client to drop a refused subscription granted again later" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      initial_conn = prepared_test_conn_with_identities(instance_id: instance_id)
      handshake_id = Plug.Conn.fetch_query_params(initial_conn).query_params["handshake_id"]

      {conn, _grant_id} = grant_subscription(initial_conn, :room_a, "test-user-id")

      subscriptions = [{{:room_a, "page"}, nil}]

      send(
        self(),
        {:replace_subscriptions, subscriptions, "test-user-id", 20, {handshake_id, 0}}
      )

      assert {:cont, updated_conn} = process_message(conn, nil, "test-user-id")

      assert SubscriptionRegistry.bindings_of(instance_id) == %{
               {:room_a, "page"} => "test-user-id"
             }

      assert updated_conn.resp_body == conn.resp_body
    end

    test "doesn't tell the client to drop a refused subscription the newer page has" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      initial_conn = prepared_test_conn_with_identities(instance_id: instance_id)

      send(self(), {:replace_subscriptions, [{{:room_a, "page"}, 0}], "test-user-id", 20, nil})
      assert {:cont, conn} = process_message(initial_conn, nil, "test-user-id")
      assert_receive {:sub, :room_a}

      send(self(), {:replace_subscriptions, [{{:room_a, "page"}, nil}], "test-user-id", 10, nil})
      assert {:cont, updated_conn} = process_message(conn, nil, "test-user-id")

      assert SubscriptionRegistry.bindings_of(instance_id) == %{
               {:room_a, "page"} => "test-user-id"
             }

      assert updated_conn.resp_body == conn.resp_body
    end

    test "doesn't tell the client to drop a removed subscription granted again later" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      initial_conn = prepared_test_conn_with_identities(instance_id: instance_id)
      handshake_id = Plug.Conn.fetch_query_params(initial_conn).query_params["handshake_id"]

      valid_from = System.system_time(:millisecond)
      Realtime.unsubscribe({:session, "test-session-id"}, :room_a, "page")

      {conn, _grant_id} = grant_subscription(initial_conn, :room_a, "test-user-id")

      subscriptions = [{{:room_a, "page"}, valid_from}]

      send(
        self(),
        {:replace_subscriptions, subscriptions, "test-user-id", 20, {handshake_id, 0}}
      )

      assert {:cont, updated_conn} = process_message(conn, "test-session-id", "test-user-id")

      assert SubscriptionRegistry.bindings_of(instance_id) == %{
               {:room_a, "page"} => "test-user-id"
             }

      assert updated_conn.resp_body == conn.resp_body
    end

    test "doesn't tell the client to drop a removed subscription the newer page has" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      initial_conn = prepared_test_conn_with_identities(instance_id: instance_id)
      removed_at = System.system_time(:millisecond)
      Tombstone.insert({{:user, "test-user-id"}, :room_a, "page"}, removed_at)

      newer_subscriptions = [{{:room_a, "page"}, removed_at + 1}]
      send(self(), {:replace_subscriptions, newer_subscriptions, "test-user-id", 20, nil})
      assert {:cont, conn} = process_message(initial_conn, nil, "test-user-id")
      assert_receive {:sub, :room_a}

      older_subscriptions = [{{:room_a, "page"}, removed_at - 1}]
      send(self(), {:replace_subscriptions, older_subscriptions, "test-user-id", 10, nil})
      assert {:cont, updated_conn} = process_message(conn, nil, "test-user-id")

      assert SubscriptionRegistry.bindings_of(instance_id) == %{
               {:room_a, "page"} => "test-user-id"
             }

      assert updated_conn.resp_body == conn.resp_body
    end
  end

  describe "process_message/4 on {:sub, ...}" do
    test "subscribes to the channel's PubSub topic" do
      conn = prepared_test_conn()
      send(self(), {:sub, :notifications})

      {:cont, _updated_conn} = process_message(conn, nil, nil)

      topic = Realtime.channel_topic(:notifications)
      Phoenix.PubSub.broadcast(Hologram.PubSub, topic, :hello)

      assert_receive :hello
    end
  end

  describe "process_message/4 on {:unsub, ...}" do
    test "unsubscribes from the channel's PubSub topic" do
      conn = prepared_test_conn()
      topic = Realtime.channel_topic(:notifications)

      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)
      send(self(), {:unsub, :notifications})

      {:cont, _updated_conn} = process_message(conn, nil, nil)

      Phoenix.PubSub.broadcast(Hologram.PubSub, topic, :hello)

      refute_receive :hello
    end
  end

  describe "process_message/4 on a message the adapter closes on" do
    test "halts" do
      conn = prepared_test_conn()
      send(self(), :goodbye)

      assert {:halt, ^conn} = process_message(conn, nil, nil, adapter: Module1)
    end
  end

  describe "process_message/4 on unknown messages" do
    test "continues without writing" do
      conn = prepared_test_conn()
      send(self(), :some_unknown_message)

      {:cont, updated_conn} = process_message(conn, nil, nil)

      assert updated_conn.resp_body == ""
    end
  end

  describe "attach_validated_subscriptions/2" do
    test "round-trips the validated bindings into the registry" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      conn = conn_with_identities(instance_id: instance_id)

      bindings = [{{:notifications, "c1"}, nil}]

      attach_validated_subscriptions(conn, bindings)

      assert SubscriptionRegistry.bindings_of(instance_id) == %{{:notifications, "c1"} => nil}
    end

    test "subscribes to every distinct validated channel" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      conn = conn_with_identities(instance_id: instance_id)

      bindings = [
        {{:notifications, "c1"}, nil},
        {{{:room, "lobby"}, "c2"}, nil}
      ]

      attach_validated_subscriptions(conn, bindings)

      topic_1 = Realtime.channel_topic(:notifications)
      Phoenix.PubSub.broadcast(Hologram.PubSub, topic_1, :hello_atom)

      topic_2 = Realtime.channel_topic({:room, :lobby})
      Phoenix.PubSub.broadcast(Hologram.PubSub, topic_2, :hello_tuple)

      assert_receive :hello_atom
      assert_receive :hello_tuple
    end

    test "subscribes once per channel even when multiple cids bind to the same channel" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      conn = conn_with_identities(instance_id: instance_id)

      bindings = [
        {{:notifications, "c1"}, nil},
        {{:notifications, "c2"}, nil},
        {{:notifications, "c3"}, nil}
      ]

      attach_validated_subscriptions(conn, bindings)

      topic = Realtime.channel_topic(:notifications)
      Phoenix.PubSub.broadcast(Hologram.PubSub, topic, :hello)

      assert_receive :hello
      refute_receive :hello
    end

    test "creates a registry entry but does not subscribe when validated_bindings is empty" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      conn = conn_with_identities(instance_id: instance_id)

      attach_validated_subscriptions(conn, [])

      assert SubscriptionRegistry.bindings_of(instance_id) == %{}

      topic = Realtime.channel_topic(:notifications)
      Phoenix.PubSub.broadcast(Hologram.PubSub, topic, :hello)

      refute_receive :hello
    end

    test "attaches with nil session_id and user_id when the conn has none" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"

      conn =
        :get
        |> Plug.Test.conn("/?instance_id=#{instance_id}")
        |> Plug.Test.init_test_session(%{})

      attach_validated_subscriptions(conn, [{{:notifications, "c1"}, nil}])

      assert SubscriptionRegistry.identity_of(instance_id) == {nil, nil}

      topic = Realtime.channel_topic(:notifications)
      Phoenix.PubSub.broadcast(Hologram.PubSub, topic, :hello)

      assert_receive :hello
    end

    test "records the switch number the client gave" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"

      :get
      |> Plug.Test.conn("/?instance_id=#{instance_id}&switch_number=1766437200000")
      |> Plug.Test.init_test_session(%{})
      |> attach_validated_subscriptions([])

      assert switch_number_of(instance_id) == 1_766_437_200_000
    end

    test "records no switch number when the client gave none" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      conn = conn_with_identities(instance_id: instance_id)

      attach_validated_subscriptions(conn, [])

      assert switch_number_of(instance_id) == nil
    end

    test "records no switch number when the given one isn't an integer" do
      Enum.each(
        ["switch_number=", "switch_number=abc", "switch_number=12abc", "switch_number[]=12"],
        fn param ->
          instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"

          :get
          |> Plug.Test.conn("/?instance_id=#{instance_id}&#{param}")
          |> Plug.Test.init_test_session(%{})
          |> attach_validated_subscriptions([])

          assert switch_number_of(instance_id) == nil
        end
      )
    end
  end

  describe "build_refresh_receipts/2" do
    test "returns an empty list when bindings is empty" do
      assert build_refresh_receipts("test-instance-id", %{}) == []
    end

    test "produces one {channel, cid, token} triple per binding" do
      bindings = %{
        {:notifications, "c1"} => nil,
        {{:room, "lobby"}, "c2"} => "user-7"
      }

      result = build_refresh_receipts("test-instance-id", bindings)

      assert length(result) == 2

      Enum.each(result, fn triple ->
        assert {channel, cid, token} = triple
        assert channel in [:notifications, {:room, "lobby"}]
        assert cid in ["c1", "c2"]
        assert is_binary(token)
      end)
    end

    test "each token round-trips channel, cid, instance_id, and the binding's authorizing_user_id" do
      bindings = %{
        {:notifications, "c1"} => nil,
        {{:room, "lobby"}, "c2"} => "user-7"
      }

      result = build_refresh_receipts("test-instance-id", bindings)

      receipts =
        Enum.map(result, fn {_channel, _cid, token} ->
          {:ok, receipt} = Receipt.verify(token)
          receipt
        end)

      anonymous = Enum.find(receipts, &(&1.channel == :notifications))
      assert anonymous.cid == "c1"
      assert anonymous.instance_id == "test-instance-id"
      assert anonymous.user_id == nil

      authenticated = Enum.find(receipts, &(&1.channel == {:room, "lobby"}))
      assert authenticated.cid == "c2"
      assert authenticated.instance_id == "test-instance-id"
      assert authenticated.user_id == "user-7"
    end
  end

  describe "maybe_reconcile_identity_subs/3" do
    test "is a no-op when both old and new are nil" do
      :ok = maybe_reconcile_identity_subs(:user, nil, nil)

      Phoenix.PubSub.broadcast(
        Hologram.PubSub,
        Realtime.identity_topic(:user, "anything"),
        :hello
      )

      refute_receive :hello
    end

    test "is a no-op when old and new are the same value" do
      :ok = maybe_reconcile_identity_subs(:session, "session-a", "session-a")

      Phoenix.PubSub.broadcast(
        Hologram.PubSub,
        Realtime.identity_topic(:session, "session-a"),
        :hello
      )

      refute_receive :hello
    end

    test "subscribes to the new topic when old is nil and new is non-nil" do
      maybe_reconcile_identity_subs(:user, nil, 7)

      Phoenix.PubSub.broadcast(Hologram.PubSub, Realtime.identity_topic(:user, 7), :hello)

      assert_receive :hello
    end

    test "unsubscribes from the old topic when old is non-nil and new is nil" do
      old_topic = Realtime.identity_topic(:user, 7)
      Phoenix.PubSub.subscribe(Hologram.PubSub, old_topic)

      maybe_reconcile_identity_subs(:user, 7, nil)

      Phoenix.PubSub.broadcast(Hologram.PubSub, old_topic, :hello)

      refute_receive :hello
    end

    test "unsubscribes from the old topic and subscribes to the new topic when both differ" do
      old_topic = Realtime.identity_topic(:user, 7)
      new_topic = Realtime.identity_topic(:user, 8)

      Phoenix.PubSub.subscribe(Hologram.PubSub, old_topic)

      maybe_reconcile_identity_subs(:user, 7, 8)

      Phoenix.PubSub.broadcast(Hologram.PubSub, old_topic, :hello_old)
      Phoenix.PubSub.broadcast(Hologram.PubSub, new_topic, :hello_new)

      refute_receive :hello_old
      assert_receive :hello_new
    end
  end

  describe "maybe_reconcile_session_announce_sub/2" do
    test "unsubscribes from the old announce topic and subscribes to the new one on session change" do
      old_topic = Realtime.session_announce_topic("s-old")
      new_topic = Realtime.session_announce_topic("s-new")

      Phoenix.PubSub.subscribe(Hologram.PubSub, old_topic)

      maybe_reconcile_session_announce_sub("s-old", "s-new")

      Phoenix.PubSub.broadcast(Hologram.PubSub, old_topic, :hello_old)
      Phoenix.PubSub.broadcast(Hologram.PubSub, new_topic, :hello_new)

      refute_receive :hello_old
      assert_receive :hello_new
    end
  end

  describe "maybe_reconcile_user_announce_sub/2" do
    test "unsubscribes from the old user announce topic and subscribes to the new one on user change" do
      old_topic = Realtime.user_announce_topic("u-old")
      new_topic = Realtime.user_announce_topic("u-new")

      Phoenix.PubSub.subscribe(Hologram.PubSub, old_topic)

      maybe_reconcile_user_announce_sub("u-old", "u-new")

      Phoenix.PubSub.broadcast(Hologram.PubSub, old_topic, :hello_old)
      Phoenix.PubSub.broadcast(Hologram.PubSub, new_topic, :hello_new)

      refute_receive :hello_old
      assert_receive :hello_new
    end

    test "subscribes to the new user announce topic on login (nil -> user)" do
      new_topic = Realtime.user_announce_topic("u-new")

      maybe_reconcile_user_announce_sub(nil, "u-new")

      Phoenix.PubSub.broadcast(Hologram.PubSub, new_topic, :hello)

      assert_receive :hello
    end

    test "unsubscribes from the old user announce topic on logout (user -> nil)" do
      old_topic = Realtime.user_announce_topic("u-old")
      Phoenix.PubSub.subscribe(Hologram.PubSub, old_topic)

      maybe_reconcile_user_announce_sub("u-old", nil)

      Phoenix.PubSub.broadcast(Hologram.PubSub, old_topic, :hello)

      refute_receive :hello
    end
  end

  describe "streams of several instances" do
    setup do
      start_supervised!(Store)

      own = Instance.new("my_db_1")
      Instance.put_current(own)

      [own: own, other: Instance.new("my_db_2")]
    end

    test "a stream hears its own instance on a channel and an announce topic", %{own: own} do
      [
        instance_id: "test-instance-id",
        session_id: "test-session-id",
        user_id: 7
      ]
      |> conn_with_identities()
      |> attach_validated_subscriptions([{{:notifications, "c1"}, nil}])
      |> subscribe_to_announce_topics()

      in_instance(own, fn ->
        Realtime.broadcast_action(:notifications, :ping)
        Realtime.subscribe({:user, 7}, :notifications, "c2")
      end)

      assert_receive {:broadcast_action, :notifications, :ping, %{}, []}
      assert_receive {:add_subscription, :notifications, "c2"}
    end

    test "a stream doesn't hear another instance on the same channel and user", %{other: other} do
      [
        instance_id: "test-instance-id",
        session_id: "test-session-id",
        user_id: 7
      ]
      |> conn_with_identities()
      |> attach_validated_subscriptions([{{:notifications, "c1"}, nil}])
      |> subscribe_to_announce_topics()

      maybe_reconcile_identity_subs(:user, nil, 7)

      in_instance(other, fn ->
        Realtime.broadcast_action(:notifications, :ping)
        Realtime.broadcast_action({:user, 7}, :ping)
        Realtime.subscribe({:user, 7}, :notifications, "c2")
      end)

      refute_receive {:broadcast_action, _channel, :ping, _params, _excluded}
      refute_receive {:add_subscription, _channel, _cid}
    end

    test "a stream unsubscribes from its own instance's channel" do
      conn = prepared_test_conn()
      Phoenix.PubSub.subscribe(Hologram.PubSub, Realtime.channel_topic(:notifications))

      send(self(), {:unsub, :notifications})
      process_message(conn, "session-1", nil)

      Realtime.broadcast_action(:notifications, :ping)

      refute_receive {:broadcast_action, _channel, :ping, _params, _excluded}
    end
  end

  describe "stream/2" do
    test "returns 4xx when no handshake matches within the wait budget" do
      conn =
        :get
        |> Plug.Test.conn("/?instance_id=test-instance-id&handshake_id=unknown-handshake-id")
        |> Plug.Test.init_test_session(%{hologram_session_id: "test-session-id"})

      result = stream(conn, server_wait_ms: 50)

      assert result.halted == true
      assert result.status == 400
    end

    test "returns 4xx when the claimed instance_id differs from the stashed identity" do
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"

      result =
        stream_with_identities(
          {"stashed-instance", session_id, nil},
          {"different-instance", session_id, nil}
        )

      assert result.halted == true
      assert result.status == 400
      assert result.resp_body == "Handshake identity mismatch"
    end

    test "returns 4xx and closes the connection when the handshake is older than the last page switch" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      handshake_id = "test-handshake-#{:erlang.unique_integer([:positive])}"

      SubscriptionRegistry.attach_connection(instance_id, "old-session", nil, self(), [], 20)

      Handshake.insert(
        handshake_id,
        [{{:notifications, "c1"}, nil}],
        {instance_id, "new-session", nil},
        System.system_time(:millisecond) + Handshake.stash_ttl_ms()
      )

      # In a process of its own, since opening a stream caps the heap of the process it runs in.
      result =
        fn ->
          :get
          |> Plug.Test.conn(
            "/?instance_id=#{instance_id}&handshake_id=#{handshake_id}&switch_number=10"
          )
          |> Plug.Test.init_test_session(%{hologram_session_id: "new-session"})
          |> stream(server_wait_ms: 50)
        end
        |> Task.async()
        |> Task.await()

      assert result.halted == true
      assert result.status == 400
      assert result.resp_body == "Handshake older than the last page switch"
      assert Plug.Conn.get_resp_header(result, "connection") == ["close"]
      assert SubscriptionRegistry.identity_of(instance_id) == {"old-session", nil}
      assert SubscriptionRegistry.bindings_of(instance_id) == %{}
    end

    test "returns 4xx when the claimed session_id differs from the stashed identity (same user_id)" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      user_id = "test-user-#{:erlang.unique_integer([:positive])}"

      result =
        stream_with_identities(
          {instance_id, "stashed-session", user_id},
          {instance_id, "different-session", user_id}
        )

      assert result.halted == true
      assert result.status == 400
      assert result.resp_body == "Handshake identity mismatch"
    end

    test "returns 4xx when the claimed user_id differs from the stashed identity" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"

      result =
        stream_with_identities(
          {instance_id, session_id, "stashed-user"},
          {instance_id, session_id, "different-user"}
        )

      assert result.halted == true
      assert result.status == 400
      assert result.resp_body == "Handshake identity mismatch"
    end

    test "returns 4xx when the claimed identity is anonymous but the stash was authenticated" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"

      result =
        stream_with_identities(
          {instance_id, session_id, "stashed-user"},
          {instance_id, session_id, nil}
        )

      assert result.halted == true
      assert result.status == 400
      assert result.resp_body == "Handshake identity mismatch"
    end

    test "returns 4xx when the claimed identity is authenticated but the stash was anonymous" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"

      result =
        stream_with_identities(
          {instance_id, session_id, nil},
          {instance_id, session_id, "claimed-user"}
        )

      assert result.halted == true
      assert result.status == 400
      assert result.resp_body == "Handshake identity mismatch"
    end

    test "applies an announce message published before the connection attaches" do
      Application.put_env(:hologram, :__sse_test_seams_enabled__, true)
      on_exit(fn -> Application.delete_env(:hologram, :__sse_test_seams_enabled__) end)

      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      handshake_id = "test-handshake-#{:erlang.unique_integer([:positive])}"
      expires_at = System.system_time(:millisecond) + Handshake.stash_ttl_ms()

      Handshake.insert(handshake_id, [], {instance_id, session_id, nil}, expires_at)

      conn =
        :get
        |> Plug.Test.conn("/?instance_id=#{instance_id}&handshake_id=#{handshake_id}")
        |> Plug.Test.init_test_session(%{hologram_session_id: session_id})
        # The window under test is the attach delay, and both the assertion and the
        # publish below have to land inside it. A second is long enough that a stall
        # able to close it early would be breaking most of this suite too, and it is
        # paid once, by this test alone.
        |> Plug.Test.put_req_cookie(attach_delay_cookie(), "1000")

      pid = spawn(fn -> stream(conn, server_wait_ms: 200) end)
      on_exit(fn -> Process.exit(pid, :kill) end)

      topic = Realtime.instance_announce_topic(instance_id)
      wait_until(fn -> Registry.lookup(Hologram.PubSub, topic) != [] end)

      # Listening already, attached not yet. Without this the test would still pass with
      # the publish landing after the attach, proving nothing about the window.
      assert SubscriptionRegistry.bindings_of(instance_id) == nil

      Phoenix.PubSub.broadcast(
        Hologram.PubSub,
        topic,
        {:replace_subscriptions, [{:room_a, "page"}], "test-user-id"}
      )

      wait_until(fn ->
        SubscriptionRegistry.bindings_of(instance_id) == %{{:room_a, "page"} => "test-user-id"}
      end)
    end

    test "leaves out the subscriptions removed since the handshake checked them" do
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      user_id = "test-user-#{:erlang.unique_integer([:positive])}"

      Enum.each(
        [
          fn instance_id -> Realtime.unsubscribe({:instance, instance_id}, :room_a, "page") end,
          fn _instance_id -> Realtime.unsubscribe({:session, session_id}, :room_a, "page") end,
          fn _instance_id -> Realtime.unsubscribe({:user, user_id}, :room_a, "page") end,
          fn instance_id -> Realtime.unsubscribe_all({:instance, instance_id}, :room_a) end,
          fn _instance_id -> Realtime.unsubscribe_all({:session, session_id}, :room_a) end,
          fn _instance_id -> Realtime.unsubscribe_all({:user, user_id}, :room_a) end
        ],
        fn remove ->
          instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
          checked_at = System.system_time(:millisecond)

          remove.(instance_id)

          {bindings, resp_body} =
            open_stream(
              [{{:room_a, "page"}, user_id}, {{:room_b, "page"}, user_id}],
              {instance_id, session_id, user_id},
              checked_at
            )

          assert bindings == %{{:room_b, "page"} => user_id}

          id = last_event_id(resp_body)
          assert resp_body == encode_drop_sub_receipts_envelope(id, [{:room_a, "page"}])

          :ets.delete_all_objects(Tombstone.ets_table_name())
        end
      )
    end

    test "leaves out a subscription a command deleted since the handshake checked it" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      checked_at = System.system_time(:millisecond)

      Tombstone.insert({{:instance, instance_id}, :room_a, "page"}, checked_at)

      {bindings, resp_body} =
        open_stream(
          [{{:room_a, "page"}, nil}],
          {instance_id, "test-session-id", nil},
          checked_at
        )

      assert bindings == %{}
      assert resp_body =~ "event: drop_sub_receipts"
    end

    test "leaves out a subscription authorized with no user when the stream's user was removed" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      checked_at = System.system_time(:millisecond)

      Realtime.unsubscribe_all({:user, "test-user-id"}, :room_a)

      {bindings, _resp_body} =
        open_stream(
          [{{:room_a, "page"}, nil}],
          {instance_id, "test-session-id", "test-user-id"},
          checked_at
        )

      assert bindings == %{}
    end

    test "attaches a subscription removed before the handshake checked it" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      checked_at = System.system_time(:millisecond)

      Tombstone.insert({{:user, "test-user-id"}, :room_a}, checked_at - 1)

      {bindings, resp_body} =
        open_stream(
          [{{:room_a, "page"}, "test-user-id"}],
          {instance_id, "test-session-id", "test-user-id"},
          checked_at
        )

      assert bindings == %{{:room_a, "page"} => "test-user-id"}
      assert resp_body == ""
    end

    test "keeps a removed subscription the stream it takes over from holds" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      checked_at = System.system_time(:millisecond)
      sub_key = {:room_a, "page"}

      SubscriptionRegistry.attach_connection(instance_id, "test-session-id", nil, self(), [
        {sub_key, nil}
      ])

      Tombstone.insert({{:instance, instance_id}, :room_a}, checked_at)

      {bindings, resp_body} =
        open_stream([{sub_key, nil}], {instance_id, "test-session-id", nil}, checked_at)

      assert bindings == %{sub_key => nil}
      assert resp_body == ""
    end

    test "leaves out a subscription removed just before the stream listens for removals" do
      Application.put_env(:hologram, :__sse_test_seams_enabled__, true)
      on_exit(fn -> Application.delete_env(:hologram, :__sse_test_seams_enabled__) end)

      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      handshake_id = "test-handshake-#{:erlang.unique_integer([:positive])}"
      expires_at = System.system_time(:millisecond) + Handshake.stash_ttl_ms()

      Handshake.insert(
        handshake_id,
        [{{:room_a, "page"}, nil}],
        {instance_id, session_id, nil},
        expires_at
      )

      conn =
        :get
        |> Plug.Test.conn("/?instance_id=#{instance_id}&handshake_id=#{handshake_id}")
        |> Plug.Test.init_test_session(%{hologram_session_id: session_id})
        # Long enough for the removal below to land inside the delay.
        |> Plug.Test.put_req_cookie(subscribe_delay_cookie(), "1000")

      pid = spawn(fn -> stream(conn, server_wait_ms: 200) end)
      on_exit(fn -> Process.exit(pid, :kill) end)

      wait_until(fn -> live_reload_subscriber?(pid) end)

      Realtime.unsubscribe_all({:session, session_id}, :room_a)
      refute subscriber?(Realtime.session_announce_topic(session_id), pid)

      wait_until(fn -> SubscriptionRegistry.bindings_of(instance_id) != nil end, 3_000)

      assert SubscriptionRegistry.bindings_of(instance_id) == %{}
    end

    test "doesn't tell the client of a removed key that a switch queued while the stream opened binds" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      handshake_id = "test-handshake-#{:erlang.unique_integer([:positive])}"
      checked_at = System.system_time(:millisecond)
      sub_key = {:room_a, "page"}

      Handshake.insert(
        handshake_id,
        [{sub_key, nil}],
        {instance_id, "test-session-id", nil},
        checked_at + Handshake.stash_ttl_ms()
      )

      Tombstone.insert({{:instance, instance_id}, :room_a}, checked_at)

      conn =
        :get
        |> Plug.Test.conn("/?instance_id=#{instance_id}&handshake_id=#{handshake_id}")
        |> Plug.Test.init_test_session(%{hologram_session_id: "test-session-id"})

      # Holds the stream at its attach, which comes after it looked the removals up.
      registry_pid = Process.whereis(SubscriptionRegistry)
      :sys.suspend(registry_pid)

      task = Task.async(fn -> stream(conn, server_wait_ms: 200) end)

      wait_until(fn ->
        Process.info(registry_pid, :message_queue_len) == {:message_queue_len, 1}
      end)

      send(task.pid, {:replace_subscriptions, [{sub_key, checked_at + 1}], nil, 20, nil})
      :sys.resume(registry_pid)

      wait_until(fn -> SubscriptionRegistry.bindings_of(instance_id) == %{sub_key => nil} end)

      wait_until_pump_idle(task.pid)

      send(task.pid, {:close, :superseded})

      refute Task.await(task).resp_body =~ "event: drop_sub_receipts"
    end

    test "holds the announce subscriptions back for the subscribe delay" do
      Application.put_env(:hologram, :__sse_test_seams_enabled__, true)
      on_exit(fn -> Application.delete_env(:hologram, :__sse_test_seams_enabled__) end)

      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      handshake_id = "test-handshake-#{:erlang.unique_integer([:positive])}"
      expires_at = System.system_time(:millisecond) + Handshake.stash_ttl_ms()

      Handshake.insert(handshake_id, [], {instance_id, session_id, nil}, expires_at)

      conn =
        :get
        |> Plug.Test.conn("/?instance_id=#{instance_id}&handshake_id=#{handshake_id}")
        |> Plug.Test.init_test_session(%{hologram_session_id: session_id})
        # Long enough for the assertion below to land inside the delay.
        |> Plug.Test.put_req_cookie(subscribe_delay_cookie(), "1000")

      pid = spawn(fn -> stream(conn, server_wait_ms: 200) end)
      on_exit(fn -> Process.exit(pid, :kill) end)

      # The live reload subscription is made just before the delay, so it marks the
      # stream as past the handshake and inside the window.
      wait_until(fn -> live_reload_subscriber?(pid) end)

      topic = Realtime.session_announce_topic(session_id)
      refute subscriber?(topic, pid)

      wait_until(fn -> subscriber?(topic, pid) end, 3_000)
    end

    test "ignores the subscribe delay when the test seams are off" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      handshake_id = "test-handshake-#{:erlang.unique_integer([:positive])}"
      expires_at = System.system_time(:millisecond) + Handshake.stash_ttl_ms()

      Handshake.insert(handshake_id, [], {instance_id, session_id, nil}, expires_at)

      conn =
        :get
        |> Plug.Test.conn("/?instance_id=#{instance_id}&handshake_id=#{handshake_id}")
        |> Plug.Test.init_test_session(%{hologram_session_id: session_id})
        |> Plug.Test.put_req_cookie(subscribe_delay_cookie(), "60000")

      pid = spawn(fn -> stream(conn, server_wait_ms: 200) end)
      on_exit(fn -> Process.exit(pid, :kill) end)

      topic = Realtime.session_announce_topic(session_id)
      wait_until(fn -> subscriber?(topic, pid) end)
    end

    test "redeems a handshake whose gossip arrives within the wait budget" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      handshake_id = "test-handshake-#{:erlang.unique_integer([:positive])}"

      conn =
        :get
        |> Plug.Test.conn("/?instance_id=#{instance_id}&handshake_id=#{handshake_id}")
        |> Plug.Test.init_test_session(%{hologram_session_id: session_id})

      pid = spawn(fn -> stream(conn, server_wait_ms: 200) end)

      Process.sleep(50)

      Handshake.insert(
        handshake_id,
        [],
        {instance_id, session_id, nil},
        System.system_time(:millisecond) + Handshake.stash_ttl_ms()
      )

      Process.sleep(50)

      assert Process.alive?(pid)

      Process.exit(pid, :kill)
    end

    # It forwards the outcome of the last live reload then, which is how a tab connecting after a
    # failed compile shows the error.
    test "keeps the stream of a client greeting it while the data model is held" do
      on_exit(&Model.release/0)

      conn = conn_with_instance_id(%{}, "&" <> greeting_query())
      Model.hold()

      pid = spawn(fn -> stream(conn) end)
      ref = Process.monitor(pid)

      refute_receive {:DOWN, ^ref, :process, ^pid, _reason}, 100

      Process.exit(pid, :kill)
    end

    test "blocks on receive after preparing the stream" do
      conn = conn_with_instance_id()
      pid = spawn(fn -> stream(conn) end)

      Process.sleep(50)

      assert Process.alive?(pid)

      Process.exit(pid, :kill)
    end

    test "ignores unknown messages without exiting" do
      conn = conn_with_instance_id()
      pid = spawn(fn -> stream(conn) end)

      Process.sleep(50)
      send(pid, :some_unknown_message)
      send(pid, {:another, "message"})
      Process.sleep(50)

      assert Process.alive?(pid)

      Process.exit(pid, :kill)
    end

    test "exits cleanly on {:close, reason}" do
      conn = conn_with_instance_id()
      pid = spawn(fn -> stream(conn) end)

      Process.sleep(50)
      send(pid, {:close, :superseded})
      Process.sleep(50)

      refute Process.alive?(pid)
    end

    test "configures the SSE process's max_heap_size flag" do
      conn = conn_with_instance_id()
      pid = spawn(fn -> stream(conn) end)
      Process.sleep(50)

      {:max_heap_size, settings} = Process.info(pid, :max_heap_size)
      assert settings.size == 1_000_000
      assert settings.kill == true
      assert settings.error_logger == true

      Process.exit(pid, :kill)
    end

    test "listens for live reload in the dev and test envs" do
      for env <- ["dev", "test"] do
        put_hologram_env(env)

        conn = conn_with_instance_id()
        pid = spawn(fn -> stream(conn) end)
        on_exit(fn -> Process.exit(pid, :kill) end)

        wait_until(fn -> live_reload_subscriber?(pid) end)
      end
    end

    test "does not listen for live reload in other envs" do
      put_hologram_env("prod")

      conn = Plug.Conn.fetch_query_params(conn_with_instance_id())
      pid = spawn(fn -> stream(conn) end)
      on_exit(fn -> Process.exit(pid, :kill) end)

      # The announce topics are joined right after, so once the instance topic has this
      # process, the live reload subscription would have happened already.
      topic = Realtime.instance_announce_topic(conn.query_params["instance_id"])
      wait_until(fn -> Registry.lookup(Hologram.PubSub, topic) != [] end)

      refute live_reload_subscriber?(pid)
    end

    test "asks live reload for the outcome of its last pass once listening" do
      # Stands in for live reload, which does not run in the test env.
      Process.register(self(), LiveReload)

      conn = conn_with_instance_id()
      pid = spawn(fn -> stream(conn) end)
      on_exit(fn -> Process.exit(pid, :kill) end)

      assert_receive {:"$gen_cast", {:replay_outcome, ^pid}}
      assert live_reload_subscriber?(pid)
    end

    test "asks live reload for an asset change its tab missed once listening" do
      # Stands in for live reload, which does not run in the test env.
      Process.register(self(), LiveReload)

      conn = Plug.Conn.fetch_query_params(conn_with_instance_id())
      instance_id = conn.query_params["instance_id"]
      pid = spawn(fn -> stream(conn) end)
      on_exit(fn -> Process.exit(pid, :kill) end)

      assert_receive {:"$gen_cast", {:replay_asset_change, ^pid, ^instance_id}}
      assert live_reload_subscriber?(pid)
    end
  end

  describe "subscribe_to_announce_topics/1" do
    test "subscribes to all three identity-level announce topics for an authenticated connection" do
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      user_id = "test-user-#{:erlang.unique_integer([:positive])}"

      conn =
        %{hologram_session_id: session_id, hologram_user_id: user_id}
        |> conn_with_instance_id()
        |> subscribe_to_announce_topics()

      instance_id = conn.query_params["instance_id"]

      Phoenix.PubSub.broadcast(
        Hologram.PubSub,
        Realtime.instance_announce_topic(instance_id),
        :hi_instance
      )

      Phoenix.PubSub.broadcast(
        Hologram.PubSub,
        Realtime.session_announce_topic(session_id),
        :hi_session
      )

      Phoenix.PubSub.broadcast(
        Hologram.PubSub,
        Realtime.user_announce_topic(user_id),
        :hi_user
      )

      assert_receive :hi_instance
      assert_receive :hi_session
      assert_receive :hi_user
    end

    test "skips the user announce topic for an anonymous connection" do
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"

      %{hologram_session_id: session_id}
      |> conn_with_instance_id()
      |> subscribe_to_announce_topics()

      user_id = "any-user"

      Phoenix.PubSub.broadcast(
        Hologram.PubSub,
        Realtime.user_announce_topic(user_id),
        :hi_user
      )

      refute_receive :hi_user
    end

    test "does not subscribe to user-addressable identity topics" do
      session_id = "test-session-#{:erlang.unique_integer([:positive])}"
      user_id = "test-user-#{:erlang.unique_integer([:positive])}"

      conn =
        %{hologram_session_id: session_id, hologram_user_id: user_id}
        |> conn_with_instance_id()
        |> subscribe_to_announce_topics()

      instance_id = conn.query_params["instance_id"]

      Phoenix.PubSub.broadcast(
        Hologram.PubSub,
        Realtime.identity_topic(:instance, instance_id),
        :hi_instance
      )

      Phoenix.PubSub.broadcast(
        Hologram.PubSub,
        Realtime.identity_topic(:session, session_id),
        :hi_session
      )

      Phoenix.PubSub.broadcast(
        Hologram.PubSub,
        Realtime.identity_topic(:user, user_id),
        :hi_user
      )

      refute_receive :hi_instance
      refute_receive :hi_session
      refute_receive :hi_user
    end

    test "has the connection told when the lease of its database ends" do
      start_supervised!(Store)
      own = Instance.new("my_db_1")
      other = Instance.new("my_db_2")
      Instance.put_current(own)

      %{hologram_session_id: "test-session-#{:erlang.unique_integer([:positive])}"}
      |> conn_with_instance_id()
      |> subscribe_to_announce_topics()

      Phoenix.PubSub.broadcast(Hologram.PubSub, Realtime.streams_topic(own), :hi_own)
      Phoenix.PubSub.broadcast(Hologram.PubSub, Realtime.streams_topic(other), :hi_other)

      assert_receive :hi_own
      refute_receive :hi_other
    end
  end
end
