defmodule Hologram.Realtime.SSETest do
  use Hologram.Test.BasicCase, async: false

  import ExUnit.CaptureLog
  import Hologram.Realtime.SSE
  import Hologram.Test.Stubs
  import Mox

  alias Hologram.Component.Action
  alias Hologram.Controller
  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.Entity.Model
  alias Hologram.LiveReload
  alias Hologram.Migration.History
  alias Hologram.Policy
  alias Hologram.Realtime
  alias Hologram.Realtime.Handshake
  alias Hologram.Realtime.Receipt
  alias Hologram.Realtime.SSE.Adapters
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
  use_module_stub :query_cache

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

  defp assert_refused_ended(ended) do
    assert %{log: "", reason: :normal, result: %{halted: true, status: 503}} = ended
    assert ended.result.resp_body == "The test this request was made for has ended"
    assert Plug.Conn.get_resp_header(ended.result, "connection") == ["close"]
  end

  # Has a command add the key, unbound until then, on the stream of the test process, and leaves only
  # the message about it in the mailbox.
  defp add_by_command(instance_id, {channel, _cid} = key, user_id) do
    valid_from = System.system_time(:millisecond)
    SubscriptionRegistry.apply_deltas(instance_id, [key], [], user_id)
    assert_receive {:sub, ^channel}

    send(self(), {:subscriptions_added, [{key, valid_from}], user_id})
  end

  # Asserts that all the stream wrote between the two conns is a new receipt for the key, with the
  # given owner and the time of the binding.
  defp assert_renewed(conn_before, conn_after, instance_id, {channel, cid} = key, owner_id) do
    written = String.replace_prefix(conn_after.resp_body, conn_before.resp_body, "")
    token = extract_receipt_token(written)

    assert written ==
             encode_refresh_sub_receipts_envelope(last_event_id(written), [{channel, cid, token}])

    assert %{^key => {^owner_id, made_at, _silent_from}} =
             SubscriptionRegistry.timed_bindings_of(instance_id)

    assert {:ok,
            %Receipt{
              channel: ^channel,
              cid: ^cid,
              created_at: ^made_at,
              instance_id: ^instance_id,
              user_id: ^owner_id
            }} = Receipt.verify(token)
  end

  # Attaches a stream of the given user, in a process of its own unless one is given.
  defp attach_stream(instance_id, user_id, pid \\ nil, session_id \\ nil) do
    stream_pid = pid || idle_process()
    SubscriptionRegistry.attach_connection(instance_id, session_id, user_id, stream_pid, [])
  end

  # Attaches the test process as a stream, with bindings made at the given time.
  defp attach_stream_at(instance_id, session_id, user_id, made_at, bindings) do
    SubscriptionRegistry.attach_connection(
      instance_id,
      session_id,
      user_id,
      self(),
      bindings,
      nil,
      nil,
      made_at
    )
  end

  # Gives the binding the time it was made at once the registry is asked for the next change, before
  # it makes it.
  defp put_since_before_next_change(instance_id, key, time) do
    registry_pid = Process.whereis(SubscriptionRegistry)
    :sys.suspend(registry_pid)

    Task.async(fn ->
      wait_until_asked(registry_pid)
      put_since(instance_id, key, time)
      :sys.resume(registry_pid)
    end)
  end

  defp wait_until_asked(pid) do
    case Process.info(pid, :message_queue_len) do
      {:message_queue_len, 0} ->
        Process.sleep(1)
        wait_until_asked(pid)

      _asked ->
        :ok
    end
  end

  # A process that stays alive until the test ends.
  defp idle_process do
    pid = spawn(fn -> Process.sleep(:infinity) end)
    on_exit(fn -> Process.exit(pid, :kill) end)

    pid
  end

  # Stands in for the tab's previous stream on another node: tells the test what it was asked, and
  # answers with the given entry, a moment later.
  defp stream_on_other_node_stub(instance_id, handed_over) do
    test_pid = self()

    pid =
      spawn(fn ->
        topic = Realtime.instance_announce_topic(instance_id)
        Phoenix.PubSub.subscribe(Hologram.PubSub, topic)
        send(test_pid, :subscribed)

        receive do
          {:hand_over, reply_to, ref, _session_id, _user_id} = message ->
            send(test_pid, {:asked, message})
            send(test_pid, {:asked_by, System.system_time(:millisecond)})
            Process.sleep(5)
            send(reply_to, {:handed_over, ref, handed_over})
        end
      end)

    on_exit(fn -> Process.exit(pid, :kill) end)
    assert_receive :subscribed

    pid
  end

  # Plug.Test.Adapter sends `{:plug_conn, :sent}` to the owner on send_chunked.
  # Consume it so tests that drive process_message/2 directly see only the
  # messages they sent themselves.
  defp flush_plug_conn_sent do
    receive do
      {:plug_conn, :sent} -> :ok
    end
  end

  # The filter a draining stream goes on with after the message.
  defp drain_filter_after(context, message) do
    send(self(), message)

    assert {:cont, _conn, _session_id, _user_id, filter} =
             process_drain_message(context.conn, "my-session", "new-user", drain_opts(context))

    filter
  end

  defp drain_delivers?(context, filter, channel) do
    send(self(), {:broadcast_action, channel, :my_action, %{}, []})
    opts = [{:drain_filter, filter} | drain_opts(context)]

    assert {:cont, conn} = process_drain_message(context.conn, "my-session", "new-user", opts)

    conn.resp_body != ""
  end

  # With the same bindings and switch number as the entry of the describe's setup.
  defp drain_opts(%{source: :handed_over}) do
    handed_over = %{
      bindings: %{{{:room, 1}, "chat"} => nil, {{:room, 2}, "chat"} => "new-user"},
      session_id: "my-session",
      switch_number: 10,
      user_id: "new-user"
    }

    [handed_over: handed_over]
  end

  defp drain_opts(%{source: :entry}), do: []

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

  # Has the stream refresh the receipts, and returns the cids the client was told to drop and the
  # tokens it was sent by cid. The cids have to start with "cid-".
  defp refresh_receipts(conn, session_id, user_id) do
    send(self(), :refresh_receipts)
    {:cont, updated_conn} = process_message(conn, session_id, user_id)

    dropped_cids =
      ~r/^event: drop_sub_receipts\n.*\n(data: .*)$/m
      |> Regex.scan(updated_conn.resp_body, capture: :all_but_first)
      |> Enum.flat_map(fn [data] -> Regex.scan(~r/cid-[\w-]+/, data) end)
      |> List.flatten()
      |> Enum.sort()

    tokens =
      ~r/"s(SFMyNTY\.[^"]+)"/
      |> Regex.scan(updated_conn.resp_body, capture: :all_but_first)
      |> Map.new(fn [token] ->
        {:ok, %Receipt{cid: cid}} = Receipt.verify(token)
        {cid, token}
      end)

    {dropped_cids, tokens}
  end

  # Leaves the tombstones Hologram.Realtime.unsubscribe/3 leaves, without its message.
  defp remove({kind, _id} = identity, channel, cid, removed_at) do
    binding_key = {identity, channel, cid}

    if kind == :instance do
      binding_key
      |> Tombstone.revoked_key()
      |> Tombstone.insert(removed_at)
    end

    Tombstone.insert(binding_key, removed_at)
  end

  # Has a client of this build's model synced, up to the first read of its data.
  defp put_synced_model do
    on_exit(&Policy.reset_model_facts_cache/0)

    digest = "0123456789abcdef0123456789abcdef"
    :persistent_term.put({Policy, :digest}, digest)
    :persistent_term.put({Policy, :cursor_digest}, digest)

    setup_query_cache(QueryCacheStub, false)

    :persistent_term.put(QueryCacheStub.persistent_term_key(), %{
      lazy_types: [],
      permission_checking?: false,
      synced_types: [Module15]
    })
  end

  defp replaced_at_of(instance_id) do
    [{^instance_id, entry}] = :ets.lookup(SubscriptionRegistry.ets_table_name(), instance_id)
    entry.replaced_at
  end

  # Marks the subscription as revoked for the user at the given time, without the message of a kick,
  # which a stream that doesn't know of the user doesn't get.
  defp revoke(user_id, channel, revoked_at) do
    {{:user, user_id}, channel}
    |> Tombstone.key()
    |> Tombstone.insert(revoked_at)
  end

  # Gives the binding the time it was made at.
  defp put_since(instance_id, key, time) do
    [{^instance_id, entry}] = :ets.lookup(SubscriptionRegistry.ets_table_name(), instance_id)
    new_entry = %{entry | since: Map.replace!(entry.since, key, time)}

    :ets.insert(SubscriptionRegistry.ets_table_name(), {instance_id, new_entry})
  end

  defp since_of(instance_id) do
    [{^instance_id, entry}] = :ets.lookup(SubscriptionRegistry.ets_table_name(), instance_id)
    entry.since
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

  # A conn of an HTTP/2 stream on Bandit, with the given room left to send. The test process stands
  # in for the connection's.
  defp put_bandit_http2_stream(conn, send_window_size) do
    stream = %Bandit.HTTP2.Stream{
      connection_pid: self(),
      send_window_size: send_window_size,
      state: :remote_closed,
      stream_id: 1
    }

    %{conn | adapter: {Bandit.Adapter, %{transport: stream}}}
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

  # Opens a stream on an instance leased to a test, in a process of its own, and calls the given function
  # with the instance and that process. Returns the reason the process ended with, the conn the stream
  # returned, nil when it returned none, and what was logged.
  defp open_leased_stream(conn, fun) do
    start_supervised!(Store)
    instance = Instance.new("my_db")
    test_pid = self()

    {{reason, result}, log} =
      with_log(fn ->
        {pid, ref} =
          spawn_monitor(fn ->
            Instance.put_current(instance)

            receive do
              :go -> send(test_pid, {:streamed, self(), stream(conn, server_wait_ms: 5_000)})
            end
          end)

        on_exit(fn -> Process.exit(pid, :kill) end)
        fun.(instance, pid)

        assert_receive {:DOWN, ^ref, :process, ^pid, reason}, 5_000

        receive do
          {:streamed, ^pid, result} -> {reason, result}
        after
          0 -> {reason, nil}
        end
      end)

    %{log: log, reason: reason, result: result}
  end

  # Opens a stream whose handshake checked its receipts at the given time, lets it handle what is in
  # its mailbox and closes it. Returns the bindings it had by then, and what it wrote. The given function
  # runs before the close.
  defp open_stream(
         bindings,
         {instance_id, session_id, user_id} = identity,
         checked_at,
         before_close \\ fn -> :ok end
       ) do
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

    before_close.()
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

  # A conn of a logged-in client whose handshake isn't stashed yet, and the function that stashes it.
  defp unstashed_conn do
    handshake_id = "test-handshake-#{:erlang.unique_integer([:positive])}"
    expires_at = System.system_time(:millisecond) + Handshake.stash_ttl_ms()

    conn =
      :get
      |> Plug.Test.conn("/?instance_id=my-instance&handshake_id=#{handshake_id}")
      |> Plug.Test.init_test_session(%{
        hologram_session_id: "my-session",
        hologram_user_id: "my-user"
      })

    stash = fn ->
      Handshake.insert(handshake_id, [], {"my-instance", "my-session", "my-user"}, expires_at)
    end

    {conn, stash}
  end

  defp wait_until_handshake_awaited do
    wait_until(fn -> :sys.get_state(Handshake).waiters != %{} end)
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

  describe "encode_broadcast_envelope/6" do
    test "names the chunks the struct types in the params need" do
      params = %{time: ~T[12:34:56]}
      serialized = Serializer.serialize!({:append, params, ["chat"]})
      expected = Jason.decode!(serialized)

      assert 42
             |> encode_broadcast_envelope(nil, nil, :append, params, ["chat"])
             |> decode_envelope() ==
               {"broadcast", 42,
                %{
                  "chunks" => ["AAAAAAAA", "CCCCCCCC"],
                  "data" => expected,
                  "id" => nil,
                  "owner" => nil
                }}
    end

    test "wraps a single-cid payload in a broadcast SSE event envelope" do
      serialized = Serializer.serialize!({:append, %{text: "hi"}, ["chat"]})
      expected = Jason.decode!(serialized)

      assert 42
             |> encode_broadcast_envelope(nil, nil, :append, %{text: "hi"}, ["chat"])
             |> decode_envelope() ==
               {"broadcast", 42,
                %{"chunks" => [], "data" => expected, "id" => nil, "owner" => nil}}
    end

    test "wraps a multi-cid payload in a broadcast SSE event envelope" do
      cids = ["chat", "sidebar", "minimap"]
      serialized = Serializer.serialize!({:append, %{text: "hi"}, cids})
      expected = Jason.decode!(serialized)

      assert 42
             |> encode_broadcast_envelope(nil, nil, :append, %{text: "hi"}, cids)
             |> decode_envelope() ==
               {"broadcast", 42,
                %{"chunks" => [], "data" => expected, "id" => nil, "owner" => nil}}
    end

    test "handles empty params" do
      serialized = Serializer.serialize!({:ping, %{}, ["page"]})
      expected = Jason.decode!(serialized)

      assert 1
             |> encode_broadcast_envelope(nil, nil, :ping, %{}, ["page"])
             |> decode_envelope() ==
               {"broadcast", 1,
                %{"chunks" => [], "data" => expected, "id" => nil, "owner" => nil}}
    end

    test "carries the broadcast's id and the key of the user who authorized the subscriptions" do
      envelope = encode_broadcast_envelope(42, "my-broadcast-id", 7, :ping, %{}, ["page"])

      assert {"broadcast", 42, %{"id" => "my-broadcast-id", "owner" => "i7"}} =
               decode_envelope(envelope)
    end

    test "replaces server-only attribute values in the broadcast params with the sentinel" do
      row = %Module15{
        id: "test-id-sse-2",
        label: "Report",
        secret_note: "note_secret_v2",
        token: "tok_M6zY"
      }

      envelope = encode_broadcast_envelope(42, nil, nil, :append, %{row: row}, ["chat"])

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

  describe "process_drain_message/4" do
    setup do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      conn = prepared_test_conn_with_identities(instance_id: instance_id)

      # The entry is the new stream's.
      new_pid = idle_process()

      SubscriptionRegistry.attach_connection(
        instance_id,
        "my-session",
        "new-user",
        new_pid,
        [{{{:room, 1}, "chat"}, nil}, {{{:room, 2}, "chat"}, "new-user"}],
        10
      )

      [conn: conn, instance_id: instance_id]
    end

    test "delivers a broadcast on the bindings the entry holds", %{conn: conn} do
      send(self(), {:broadcast_action, {:room, 1}, :my_action, %{}, [{:broadcast, "my-id"}]})

      assert {:cont, updated_conn} = process_drain_message(conn, "my-session", nil)

      assert {"broadcast", _id, %{"id" => "my-id", "owner" => nil}} =
               decode_envelope(updated_conn.resp_body)
    end

    test "doesn't deliver on a binding dropped since", %{conn: conn, instance_id: instance_id} do
      SubscriptionRegistry.drop_keys(instance_id, [{{:room, 1}, "chat"}])
      send(self(), {:broadcast_action, {:room, 1}, :my_action, %{}, []})

      assert {:cont, updated_conn} = process_drain_message(conn, "my-session", nil)
      assert updated_conn.resp_body == ""
    end

    test "doesn't deliver once the entry is gone", %{conn: conn, instance_id: instance_id} do
      :ets.delete(SubscriptionRegistry.ets_table_name(), instance_id)
      send(self(), {:broadcast_action, {:room, 1}, :my_action, %{}, []})

      assert {:cont, updated_conn} = process_drain_message(conn, "my-session", nil)
      assert updated_conn.resp_body == ""
    end

    test "doesn't deliver on a withheld binding", %{conn: conn, instance_id: instance_id} do
      attach_stream(instance_id, nil, nil, "my-session")

      send(self(), {:broadcast_action, {:room, 2}, :my_action, %{}, []})

      assert {:cont, updated_conn} = process_drain_message(conn, "my-session", "new-user")
      assert updated_conn.resp_body == ""
    end

    test "delivers nothing by the entry of another session's stream", %{
      conn: conn,
      instance_id: instance_id
    } do
      send(self(), {:broadcast_action, {:room, 1}, :my_action, %{}, []})

      assert {:cont, updated_conn} = process_drain_message(conn, "other-session", "new-user")
      assert updated_conn.resp_body == ""

      SubscriptionRegistry.apply_deltas(instance_id, [{{:room, 3}, "chat"}], [], "third-user")
      bindings = SubscriptionRegistry.bindings_of(instance_id)
      send(self(), {:drop_channel, {:room, 3}})

      assert {:cont, updated_conn, "other-session", "new-user", _filter} =
               process_drain_message(conn, "other-session", "new-user")

      assert updated_conn.resp_body == ""
      assert SubscriptionRegistry.bindings_of(instance_id) == bindings
    end

    test "honors an exclusion of either stream's identities", %{conn: conn} do
      for excluded_identity <- [
            {:session, "my-session"},
            {:user, "old-user"},
            {:user, "new-user"}
          ] do
        send(self(), {:broadcast_action, {:room, 1}, :my_action, %{}, [excluded_identity]})

        assert {:cont, updated_conn} = process_drain_message(conn, "my-session", "old-user")
        assert updated_conn.resp_body == ""
      end
    end

    test "leaves the entry alone on messages that change it", %{
      conn: conn,
      instance_id: instance_id
    } do
      [{^instance_id, entry}] = :ets.lookup(SubscriptionRegistry.ets_table_name(), instance_id)

      for message <- [
            {:identity_changed, "other-session", "other-user", "my-tag"},
            {:add_subscription, {:room, 2}, "chat"},
            {:drop_channel, {:room, 1}},
            {:replace_subscriptions, [], "other-user"}
          ] do
        send(self(), message)

        result = process_drain_message(conn, "my-session", nil)
        assert elem(result, 0) == :cont
        assert elem(result, 1).resp_body == ""
      end

      assert :ets.lookup(SubscriptionRegistry.ets_table_name(), instance_id) ==
               [{instance_id, entry}]
    end

    test "delivers on the bindings handed over, whatever the entry holds", %{conn: conn} do
      handed_over = %{
        bindings: %{{{:room, 2}, "chat"} => nil},
        session_id: "taker-session",
        user_id: nil
      }

      opts = [handed_over: handed_over]

      send(self(), {:broadcast_action, {:room, 1}, :my_action, %{}, []})
      assert {:cont, updated_conn_1} = process_drain_message(conn, "my-session", nil, opts)
      assert updated_conn_1.resp_body == ""

      send(self(), {:broadcast_action, {:room, 2}, :my_action, %{}, []})
      assert {:cont, updated_conn_2} = process_drain_message(conn, "my-session", nil, opts)
      assert updated_conn_2.resp_body =~ "event: broadcast\n"
    end

    test "honors an exclusion of its identities and of those it handed over to", %{conn: conn} do
      handed_over = %{
        bindings: %{{{:room, 1}, "chat"} => nil},
        session_id: "taker-session",
        user_id: "taker-user"
      }

      for excluded_identity <- [
            {:session, "my-session"},
            {:user, "old-user"},
            {:session, "taker-session"},
            {:user, "taker-user"}
          ] do
        send(self(), {:broadcast_action, {:room, 1}, :my_action, %{}, [excluded_identity]})

        assert {:cont, updated_conn} =
                 process_drain_message(conn, "my-session", "old-user", handed_over: handed_over)

        assert updated_conn.resp_body == ""
      end
    end

    # Each runs once on the entry here and once on bindings handed over to another node.
    for {name, source} <- [{"the entry here", :entry}, {"bindings handed over", :handed_over}] do
      describe_bindings = "on #{name}"

      @tag source: source
      test "delivers no more to a kicked channel, #{describe_bindings}", context do
        filter = drain_filter_after(context, {:drop_channel, {:room, 1}})

        refute drain_delivers?(context, filter, {:room, 1})
        assert drain_delivers?(context, filter, {:room, 2})
      end

      @tag source: source
      test "delivers no more to a kicked component, #{describe_bindings}", context do
        filter = drain_filter_after(context, {:drop_sub_receipts, [{{:room, 1}, "chat"}]})

        refute drain_delivers?(context, filter, {:room, 1})
        assert drain_delivers?(context, filter, {:room, 2})
      end

      @tag source: source
      test "delivers no more on another user's binding once the user changed, " <>
             describe_bindings,
           context do
        filter = drain_filter_after(context, {:identity_changed, "s2", "other-user", "my-tag"})

        assert drain_delivers?(context, filter, {:room, 1})
        refute drain_delivers?(context, filter, {:room, 2})
      end

      # The old stream ran as nobody all along, and the new one attached as the user who then left.
      @tag source: source
      test "delivers no more on the new stream's user's binding once that user logged out, " <>
             describe_bindings,
           context do
        send(self(), {:identity_changed, "my-session", nil, "my-tag"})

        assert {:cont, _conn, "my-session", nil, filter} =
                 process_drain_message(context.conn, "my-session", nil, drain_opts(context))

        assert drain_delivers?(context, filter, {:room, 1})
        refute drain_delivers?(context, filter, {:room, 2})
      end

      @tag source: source
      test "goes on delivering when only the session changed, #{describe_bindings}", context do
        filter = drain_filter_after(context, {:identity_changed, "s2", "new-user", "my-tag"})

        assert drain_delivers?(context, filter, {:room, 2})
      end

      @tag source: source
      test "delivers only on the bindings of the page switched to, #{describe_bindings}",
           context do
        for message <- [
              {:replace_subscriptions, [{{{:room, 1}, "chat"}, 0}], "new-user", 10, nil},
              {:replace_subscriptions, [{{:room, 1}, "chat"}], "new-user"}
            ] do
          filter = drain_filter_after(context, message)

          assert drain_delivers?(context, filter, {:room, 1})
          refute drain_delivers?(context, filter, {:room, 2})
        end
      end

      @tag source: source
      test "delivers no more on a binding the page switch refused, #{describe_bindings}",
           context do
        subscriptions = [{{{:room, 1}, "chat"}, 0}, {{{:room, 2}, "chat"}, nil}]

        filter =
          drain_filter_after(
            context,
            {:replace_subscriptions, subscriptions, "new-user", 10, nil}
          )

        assert drain_delivers?(context, filter, {:room, 1})
        refute drain_delivers?(context, filter, {:room, 2})
      end

      @tag source: source
      test "passes over a page switch older than the last one, #{describe_bindings}", context do
        send(self(), {:replace_subscriptions, [], "new-user", 9, nil})

        assert {:cont, _conn} =
                 process_drain_message(
                   context.conn,
                   "my-session",
                   "new-user",
                   drain_opts(context)
                 )

        filter = drain_filter_after(context, {:replace_subscriptions, [], "new-user", 20, nil})
        send(self(), {:replace_subscriptions, [{{{:room, 1}, "chat"}, 0}], "new-user", 15, nil})

        assert {:cont, _conn} =
                 process_drain_message(context.conn, "my-session", "new-user", [
                   {:drain_filter, filter} | drain_opts(context)
                 ])
      end
    end

    test "passes over the copy of a numbered page switch", %{conn: conn} do
      send(self(), {:replace_subscriptions, MapSet.new(), "new-user"})

      assert {:cont, ^conn} = process_drain_message(conn, "my-session", "new-user")
    end

    test "goes on as the new user, on that user's topics, once the user changed", %{conn: conn} do
      send(self(), {:identity_changed, "s2", "other-user", "my-tag"})

      assert {:cont, ^conn, "s2", "other-user", filter} =
               process_drain_message(conn, "my-session", nil)

      assert subscriber?(Realtime.user_announce_topic("other-user"), self())
      assert subscriber?(Realtime.session_announce_topic("s2"), self())

      send(
        self(),
        {:broadcast_action, {:room, 1}, :my_action, %{}, [{:user, "other-user"}]}
      )

      assert {:cont, updated_conn} =
               process_drain_message(conn, "s2", "other-user", drain_filter: filter)

      assert updated_conn.resp_body == ""
    end

    test "leaves the registry alone on a kick", %{conn: conn, instance_id: instance_id} do
      bindings = SubscriptionRegistry.bindings_of(instance_id)

      for message <- [
            {:drop_channel, {:room, 1}},
            {:drop_sub_receipts, [{{:room, 1}, "chat"}]}
          ] do
        send(self(), message)

        assert {:cont, ^conn, "my-session", nil, _filter} =
                 process_drain_message(conn, "my-session", nil)

        assert SubscriptionRegistry.bindings_of(instance_id) == bindings
      end
    end

    test "drops a kicked binding that is withheld, and tells the client", %{
      conn: conn,
      instance_id: instance_id
    } do
      key = {{:room, 2}, "chat"}

      for message <- [{:drop_channel, {:room, 2}}, {:drop_sub_receipts, [key]}] do
        SubscriptionRegistry.replace_bindings(
          instance_id,
          [key, {{:room, 3}, "chat"}],
          "new-user"
        )

        attach_stream(instance_id, nil, nil, "my-session")
        send(self(), message)

        assert {:cont, updated_conn, "my-session", "new-user", _filter} =
                 process_drain_message(conn, "my-session", "new-user")

        assert updated_conn.resp_body =~ "event: drop_sub_receipts\n"

        assert SubscriptionRegistry.bindings_of(instance_id) == %{
                 {{:room, 3}, "chat"} => "new-user"
               }
      end
    end

    test "leaves a kicked binding that was withheld and is subscribed again", %{
      conn: conn,
      instance_id: instance_id
    } do
      key = {{:room, 2}, "chat"}
      attach_stream(instance_id, nil, nil, "my-session")
      SubscriptionRegistry.apply_deltas(instance_id, [key], [], "new-user")
      send(self(), {:drop_sub_receipts, [key]})

      assert {:cont, ^conn, "my-session", "new-user", _filter} =
               process_drain_message(conn, "my-session", "new-user")

      assert %{^key => "new-user"} = SubscriptionRegistry.bindings_of(instance_id)
    end

    test "halts on a message the adapter closes on", %{conn: conn} do
      send(self(), :goodbye)

      assert {:halt, ^conn} = process_drain_message(conn, "my-session", nil, adapter: Module1)
    end

    test "continues on the conn the adapter returns", %{conn: conn} do
      http2_conn = put_bandit_http2_stream(conn, 100)
      send(self(), {:bandit, {:send_window_update, 50}})

      assert {:cont, updated_conn} =
               process_drain_message(http2_conn, "my-session", nil, adapter: Adapters.Bandit)

      assert {Bandit.Adapter, %{transport: %{send_window_size: 150}}} = updated_conn.adapter
    end

    test "halts when the drain is over", %{conn: conn} do
      send(self(), :superseded_drain_over)

      assert {:halt, ^conn} = process_drain_message(conn, "my-session", nil)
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

    test "hands an anonymous subscription over to the connection's user, with a receipt to match" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"

      SubscriptionRegistry.attach_connection(instance_id, nil, "test-user-id", self(), [
        {{:room_a, "page"}, nil}
      ])

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      send(self(), {:add_subscription, :room_a, "page"})

      {:cont, updated_conn} = process_message(conn, "test-session-id", "test-user-id")

      {:ok, receipt} =
        updated_conn.resp_body
        |> extract_receipt_token()
        |> Receipt.verify()

      assert receipt.user_id == "test-user-id"

      assert SubscriptionRegistry.bindings_of(instance_id) == %{
               {:room_a, "page"} => "test-user-id"
             }
    end

    test "emits the zero-crossing for the granted channel" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      :ok = SubscriptionRegistry.register_connection(instance_id, self())

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      send(self(), {:add_subscription, :room_a, "page"})

      process_message(conn, "test-session-id", "test-user-id")

      assert_receive {:sub, :room_a}
    end

    test "makes the binding past the known removals, one bound already too" do
      key = {:room_a, "page"}
      removed_at = System.system_time(:millisecond) + 60_000

      for identity <- [user: "test-user-id", session: "test-session-id", instance: nil] do
        instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
        attach_stream(instance_id, "test-user-id", self())
        initial_conn = prepared_test_conn_with_identities(instance_id: instance_id)

        {conn, _grant_id} = grant_subscription(initial_conn, :room_a, "test-user-id")
        assert since_of(instance_id)[key] < removed_at

        tombstone_identity =
          if identity == {:instance, nil}, do: {:instance, instance_id}, else: identity

        Tombstone.insert({tombstone_identity, :room_a}, removed_at)

        send(self(), {:add_subscription, :room_a, "page"})
        {:cont, _conn} = process_message(conn, "test-session-id", "test-user-id")

        assert since_of(instance_id) == %{key => removed_at + 1}
        :ets.delete_all_objects(Tombstone.ets_table_name())
      end
    end

    test "signs a receipt the handshake accepts when a known removal is ahead of the clock" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      attach_stream(instance_id, "test-user-id", self(), "test-session-id")

      Tombstone.insert(
        {{:session, "test-session-id"}, :room_a},
        System.system_time(:millisecond) + 60_000
      )

      {conn, _grant_id} =
        [instance_id: instance_id]
        |> prepared_test_conn_with_identities()
        |> grant_subscription(:room_a, "test-user-id")

      token = extract_receipt_token(conn.resp_body)

      assert {[{{:room_a, "page"}, "test-user-id"}], _receipts} =
               Controller.verify_and_refresh_receipts(
                 [token],
                 instance_id,
                 "test-session-id",
                 "test-user-id"
               )
    end
  end

  describe "process_message/4 on {:apply_deltas_remote, ...}" do
    test "makes the added binding past the known removals" do
      key = {:room_a, "page"}
      removed_at = System.system_time(:millisecond) + 60_000

      # Not this process, which would handle the reply in place of the next ask.
      asker_pid = idle_process()

      for identity_type <- [:user, :session, :instance] do
        instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
        attach_stream(instance_id, "test-user-id", self())

        identity_id =
          case identity_type do
            :user -> "test-user-id"
            :session -> "test-session-id"
            :instance -> instance_id
          end

        Tombstone.insert({{identity_type, identity_id}, :room_a, "page"}, removed_at)

        send(
          self(),
          {:apply_deltas_remote, instance_id, [key], [], "test-user-id", asker_pid,
           {make_ref(), nil}}
        )

        # The user of the message counts, not the one the stream knows, which can lag.
        process_message(prepared_test_conn(), "test-session-id", nil)
        assert_receive {:sub, :room_a}

        assert since_of(instance_id) == %{key => removed_at + 1}
        :ets.delete_all_objects(Tombstone.ets_table_name())
      end
    end

    test "makes a bound binding again past the known removals each time it's asked" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      attach_stream(instance_id, "test-user-id", self())

      key = {:room_a, "page"}
      SubscriptionRegistry.apply_deltas(instance_id, [key], [], "test-user-id")
      assert_receive {:sub, :room_a}
      put_since(instance_id, key, 1_000)

      conn = prepared_test_conn()
      now = System.system_time(:millisecond)

      # Not this process, which would handle the reply in place of the repeated ask.
      asker_pid = idle_process()

      request =
        {:apply_deltas_remote, instance_id, [key], [], "test-user-id", asker_pid,
         {make_ref(), 2_000}}

      for removed_at <- [now + 60_000, now + 120_000] do
        revoke("test-user-id", :room_a, removed_at)

        send(self(), request)
        process_message(conn, nil, nil)

        assert since_of(instance_id) == %{key => removed_at + 1}
      end
    end

    test "keeps a bound binding made again after a removal the stream wasn't told of" do
      for known_at_ask? <- [true, false] do
        instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
        now = System.system_time(:millisecond)
        started_at = now - 5_000
        removed_at = now - 1_000

        attach_stream_at(instance_id, "my-session", "bob", now - 10_000, [
          {{:room_again, "cid-again"}, "bob"},
          {{:room_removed, "cid-removed"}, "bob"}
        ])

        conn = prepared_test_conn_with_identities(instance_id: instance_id)

        if known_at_ask?, do: revoke("bob", :room_again, removed_at)

        # Not this process, which would handle the reply in place of the refresh.
        send(
          self(),
          {:apply_deltas_remote, instance_id, [{:room_again, "cid-again"}], [], "bob",
           idle_process(), {make_ref(), started_at}}
        )

        process_message(conn, "my-session", "bob")

        if !known_at_ask?, do: revoke("bob", :room_again, removed_at)
        revoke("bob", :room_removed, removed_at)

        {dropped_cids, tokens} = refresh_receipts(conn, "my-session", "bob")

        assert dropped_cids == ["cid-removed"]
        assert Map.keys(tokens) == ["cid-again"]

        assert SubscriptionRegistry.bindings_of(instance_id) == %{
                 {:room_again, "cid-again"} => "bob"
               }

        assert_received {:unsub, :room_removed}
        :ets.delete_all_objects(Tombstone.ets_table_name())
      end
    end

    test "leaves the time of a new binding alone when a node on an earlier release repeats the ask" do
      key = {:room_a, "page"}
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      attach_stream(instance_id, "test-user-id", self())
      conn = prepared_test_conn()

      # Not this process, which would handle the reply in place of the repeated ask. With no start
      # time it's an ask from a node on an earlier release.
      request =
        {:apply_deltas_remote, instance_id, [key], [], "test-user-id", idle_process(),
         {make_ref(), nil}}

      send(self(), request)
      process_message(conn, nil, nil)
      assert_receive {:sub, :room_a}

      made_at = since_of(instance_id)[key]
      Tombstone.insert({{:user, "test-user-id"}, :room_a, "page"}, made_at + 60_000)

      send(self(), request)
      process_message(conn, nil, nil)

      assert since_of(instance_id) == %{key => made_at}
    end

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

    test "hands an anonymous subscription over by the start time of the ask" do
      key = {:room_a, "page"}
      conn = prepared_test_conn()
      now = System.system_time(:millisecond)

      # Of a command that logs the user in, a late one of a user who logged out, and one from a node on
      # an earlier release, which gives no start time.
      asks = [
        {fn ref -> {ref, now} end, {[key], []}, "test-user-id"},
        {fn ref -> {ref, now - 1} end, {[], []}, nil},
        {fn ref -> ref end, {[], []}, nil}
      ]

      for {build_slot, result, owner_id} <- asks do
        instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
        attach_stream_at(instance_id, "my-session", nil, now, [{key, nil}])
        slot = build_slot.(make_ref())

        send(
          self(),
          {:apply_deltas_remote, instance_id, [key], [], "test-user-id", self(), slot}
        )

        process_message(conn, "my-session", nil)

        assert_receive {:apply_deltas_remote_reply, ^instance_id, ^slot, ^result}
        assert SubscriptionRegistry.bindings_of(instance_id) == %{key => owner_id}
      end
    end

    test "replies with the idempotence-filtered deltas, not the requested ones" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      attach_stream(instance_id, "test-user-id", self())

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
      attach_stream(instance_id, "test-user-id", self())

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

    test "emits one event per authorizing user, all with the broadcast's id" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      conn = prepared_test_conn_with_identities(instance_id: instance_id, user_id: 7)
      channel = {:room, 1}

      SubscriptionRegistry.attach_connection(
        instance_id,
        nil,
        7,
        self(),
        [{{channel, "chat"}, nil}, {{channel, "minimap"}, 7}, {{channel, "sidebar"}, 7}]
      )

      send(
        self(),
        {:broadcast_action, channel, :my_action, %{}, [{:broadcast, "my-broadcast-id"}]}
      )

      {:cont, updated_conn} = process_message(conn, nil, 7)

      events =
        updated_conn.resp_body
        |> String.split(~r/(?<=\n\n)/, trim: true)
        |> Enum.map(fn chunk ->
          {"broadcast", _id, data} = decode_envelope(chunk)
          {data["owner"], data["id"], data["data"]}
        end)
        |> Enum.sort()

      serialized_anonymous_data = Serializer.serialize!({:my_action, %{}, ["chat"]})
      anonymous_data = Jason.decode!(serialized_anonymous_data)

      serialized_user_data = Serializer.serialize!({:my_action, %{}, ["minimap", "sidebar"]})
      user_data = Jason.decode!(serialized_user_data)

      assert events == [
               {nil, "my-broadcast-id", anonymous_data},
               {"i7", "my-broadcast-id", user_data}
             ]
    end

    test "emits a null id for a broadcast sent without one" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      conn = prepared_test_conn_with_identities(instance_id: instance_id)

      SubscriptionRegistry.attach_connection(
        instance_id,
        nil,
        nil,
        self(),
        [{{{:room, 1}, "chat"}, nil}]
      )

      # A node on an earlier release sends only the excluded identities.
      send(
        self(),
        {:broadcast_action, {:room, 1}, :my_action, %{}, [{:instance, "other-instance"}]}
      )

      {:cont, updated_conn} = process_message(conn, nil, nil)

      assert {"broadcast", _id, %{"id" => nil}} = decode_envelope(updated_conn.resp_body)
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

    test "drops the broadcast when an excluded identity follows the broadcast's id" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      conn = prepared_test_conn_with_identities(instance_id: instance_id)

      SubscriptionRegistry.attach_connection(
        instance_id,
        nil,
        nil,
        self(),
        [{{{:room, 1}, "chat"}, nil}]
      )

      excluded = [{:broadcast, "my-broadcast-id"}, {:instance, instance_id}]
      send(self(), {:broadcast_action, {:room, 1}, :my_action, %{}, excluded})

      {:cont, updated_conn} = process_message(conn, nil, nil)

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

    test "excludes the user of the stream that took the entry over" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      conn = prepared_test_conn_with_identities(instance_id: instance_id)

      SubscriptionRegistry.attach_connection(
        instance_id,
        "my-session",
        "new-user",
        idle_process(),
        [{{{:room, 1}, "chat"}, nil}]
      )

      send(self(), {:broadcast_action, {:room, 1}, :my_action, %{}, [{:user, "new-user"}]})

      assert {:cont, updated_conn} = process_message(conn, "my-session", nil)
      assert updated_conn.resp_body == ""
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

  describe "process_message/4 with withheld bindings" do
    # The test process is a stream attached as nobody onto an entry where Bob has a binding.
    setup do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      channel = {:room, 1}
      conn = prepared_test_conn_with_identities(instance_id: instance_id)

      attach_stream(instance_id, nil)
      SubscriptionRegistry.apply_deltas(instance_id, [{channel, "chat"}], [], "bob")
      attach_stream(instance_id, nil, self())

      [channel: channel, conn: conn, instance_id: instance_id]
    end

    test "doesn't deliver a broadcast on them", %{channel: channel, conn: conn} do
      send(self(), {:broadcast_action, channel, :my_action, %{}, []})

      assert {:cont, updated_conn} = process_message(conn, nil, nil)
      assert updated_conn.resp_body == ""
    end

    test "delivers once the stream is told of the login that bound them", %{
      channel: channel,
      conn: conn
    } do
      send(self(), {:identity_changed, "my-session", "bob", "1.tag"})

      assert {:cont, told_conn, "my-session", "bob", nil} = process_message(conn, nil, nil)
      refute told_conn.resp_body =~ "event: drop_sub_receipts"

      send(self(), {:broadcast_action, channel, :my_action, %{}, []})

      assert {:cont, updated_conn} = process_message(told_conn, "my-session", "bob")
      assert updated_conn.resp_body =~ "event: broadcast\n"
    end

    test "still doesn't deliver once the stream is told of a logout", %{
      channel: channel,
      conn: conn
    } do
      send(self(), {:identity_changed, "my-session", nil, "1.tag"})

      assert {:cont, told_conn, "my-session", nil, nil} = process_message(conn, nil, nil)

      send(self(), {:broadcast_action, channel, :my_action, %{}, []})

      assert {:cont, updated_conn} = process_message(told_conn, "my-session", nil)
      refute updated_conn.resp_body =~ "event: broadcast\n"
    end

    test "delivers on one that is subscribed again", %{
      channel: channel,
      conn: conn,
      instance_id: instance_id
    } do
      SubscriptionRegistry.apply_deltas(instance_id, [{channel, "chat"}], [], nil)
      send(self(), {:broadcast_action, channel, :my_action, %{}, []})

      assert {:cont, updated_conn} = process_message(conn, nil, nil)

      assert {"broadcast", _id, %{"owner" => nil}} = decode_envelope(updated_conn.resp_body)
    end

    test "drops them on {:drop_channel, ...}", %{
      channel: channel,
      conn: conn,
      instance_id: instance_id
    } do
      send(self(), {:drop_channel, channel})

      assert {:cont, updated_conn} = process_message(conn, nil, nil)
      assert updated_conn.resp_body =~ "event: drop_sub_receipts\n"

      [{^instance_id, entry}] = :ets.lookup(SubscriptionRegistry.ets_table_name(), instance_id)
      assert entry.bindings == %{}
      assert entry.withheld == %{}
    end

    test "drops one kicked while withheld when the stream is told of the login", %{
      channel: channel,
      conn: conn,
      instance_id: instance_id
    } do
      revoke("bob", channel, System.system_time(:millisecond))
      send(self(), {:identity_changed, "my-session", "bob", "1.tag"})

      assert {:cont, told_conn, "my-session", "bob", nil} = process_message(conn, nil, nil)
      assert told_conn.resp_body =~ "event: drop_sub_receipts\n"
      assert SubscriptionRegistry.bindings_of(instance_id) == %{}

      assert_received {:unsub, ^channel}
    end

    # The stream of the time wasn't told of it, or the binding would be gone.
    test "drops one kicked before it was withheld", %{
      channel: channel,
      conn: conn,
      instance_id: instance_id
    } do
      made_at = System.system_time(:millisecond) - 10_000

      put_since(instance_id, {channel, "chat"}, made_at)
      revoke("bob", channel, made_at)
      send(self(), {:identity_changed, "my-session", "bob", "1.tag"})

      assert {:cont, told_conn, "my-session", "bob", nil} = process_message(conn, nil, nil)
      assert told_conn.resp_body =~ "event: drop_sub_receipts\n"
      assert SubscriptionRegistry.bindings_of(instance_id) == %{}
    end

    test "keeps one kicked before it was made", %{
      channel: channel,
      conn: conn,
      instance_id: instance_id
    } do
      %{{^channel, "chat"} => made_at} = since_of(instance_id)

      revoke("bob", channel, made_at - 1)
      send(self(), {:identity_changed, "my-session", "bob", "1.tag"})

      assert {:cont, told_conn, "my-session", "bob", nil} = process_message(conn, nil, nil)
      refute told_conn.resp_body =~ "event: drop_sub_receipts\n"

      assert SubscriptionRegistry.deliverable_bindings_of(instance_id) == %{
               {channel, "chat"} => "bob"
             }
    end
  end

  describe "process_message/4 with bindings of a user the stream doesn't know yet" do
    # The test process is a stream attached as nobody, and the page switched to was rendered for Bob.
    setup do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      channel = {:room, 1}
      conn = prepared_test_conn_with_identities(instance_id: instance_id)

      attach_stream(instance_id, nil, self())
      SubscriptionRegistry.replace_bindings(instance_id, [{channel, "chat"}], "bob")
      assert_received {:sub, ^channel}

      [channel: channel, conn: conn, instance_id: instance_id]
    end

    test "drops one kicked since when the stream is told of the login", %{
      channel: channel,
      conn: conn,
      instance_id: instance_id
    } do
      revoke("bob", channel, System.system_time(:millisecond))
      send(self(), {:identity_changed, "my-session", "bob", "1.tag"})

      assert {:cont, told_conn, "my-session", "bob", nil} = process_message(conn, nil, nil)
      assert told_conn.resp_body =~ "event: drop_sub_receipts\n"
      assert SubscriptionRegistry.bindings_of(instance_id) == %{}
    end

    test "keeps one a command deleted since when the stream is told of the login", %{
      channel: channel,
      conn: conn,
      instance_id: instance_id
    } do
      SubscriptionRegistry.apply_deltas(instance_id, [{channel, "sidebar"}], [], "bob")

      removed_at = System.system_time(:millisecond)
      Tombstone.insert({{:instance, instance_id}, channel, "chat"}, removed_at)
      remove({:instance, instance_id}, channel, "sidebar", removed_at)

      send(self(), {:identity_changed, "my-session", "bob", "1.tag"})
      assert {:cont, _told_conn, "my-session", "bob", nil} = process_message(conn, nil, nil)

      assert SubscriptionRegistry.bindings_of(instance_id) == %{{channel, "chat"} => "bob"}
    end

    test "delivers throughout on one kicked before it was made", %{
      channel: channel,
      conn: conn,
      instance_id: instance_id
    } do
      %{{^channel, "chat"} => {"bob", made_at, made_at}} =
        SubscriptionRegistry.timed_bindings_of(instance_id)

      revoke("bob", channel, made_at - 1)

      send(self(), {:broadcast_action, channel, :my_action, %{}, []})
      assert {:cont, conn_before} = process_message(conn, nil, nil)
      assert conn_before.resp_body =~ "event: broadcast\n"

      send(self(), {:identity_changed, "my-session", "bob", "1.tag"})
      assert {:cont, told_conn, "my-session", "bob", nil} = process_message(conn, nil, nil)
      refute told_conn.resp_body =~ "event: drop_sub_receipts\n"

      send(self(), {:broadcast_action, channel, :my_action, %{}, []})
      assert {:cont, conn_after} = process_message(told_conn, "my-session", "bob")
      assert conn_after.resp_body =~ "event: broadcast\n"
    end
  end

  describe "process_message/4 on {:missed_kicks, ...}" do
    test "tells the client to drop the receipts, but not of one bound again" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      conn = prepared_test_conn_with_identities(instance_id: instance_id)

      attach_stream(instance_id, nil)
      SubscriptionRegistry.apply_deltas(instance_id, [{:room_b, "page"}], [], nil)

      send(self(), {:missed_kicks, [{:room_a, "page"}, {:room_b, "page"}]})

      assert {:cont, updated_conn} = process_message(conn, nil, nil)
      assert updated_conn.resp_body =~ "event: drop_sub_receipts\n"
      assert updated_conn.resp_body =~ "room_a"
      refute updated_conn.resp_body =~ "room_b"
    end
  end

  describe "process_message/4 on {:close, ...}" do
    test "halts" do
      conn = prepared_test_conn()
      send(self(), {:close, :lease_ended})

      assert {:halt, ^conn} = process_message(conn, nil, nil)
    end

    test "halts only after its sync session has stopped when its test's lease ends" do
      conn = prepared_test_conn()
      test_pid = self()

      task =
        Task.async(fn ->
          session =
            spawn_link(fn ->
              receive do
                :sync_stop -> send(test_pid, {:sync_stop_received, self()})
              end

              receive do
                :go -> :ok
              end
            end)

          send(self(), {:close, :lease_ended})
          result = process_message(conn, nil, nil, sync_session: session)

          {result, Process.alive?(session)}
        end)

      assert_receive {:sync_stop_received, session}
      assert Task.yield(task, 50) == nil

      send(session, :go)

      assert {{:halt, ^conn}, false} = Task.await(task)
    end

    test "halts when its test's lease ends while its sync waits for a held data model" do
      conn = prepared_test_conn()
      send(self(), {:close, :lease_ended})

      assert {:halt, ^conn} = process_message(conn, nil, nil, sync_session: {:held, true})
    end

    test "halts when a stream of another session took the entry over and no close message comes" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      attach_stream(instance_id, nil, nil, "other-session-#{instance_id}")

      conn = prepared_test_conn_with_identities(instance_id: instance_id)

      task =
        Task.async(fn ->
          send(self(), :heartbeat)
          process_message(conn, "my-session", nil, close_message_timeout_ms: 1)
        end)

      assert {:ok, {:halt, ^conn}} = Task.yield(task, 1_000) || Task.shutdown(task, :brutal_kill)
    end

    test "drains when another stream superseded this one" do
      conn = prepared_test_conn()
      send(self(), {:close, :superseded})

      assert {:drain, ^conn} = process_message(conn, nil, nil)
    end

    test "joins the announce topic of the user of the stream that superseded this one" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      user_id = "test-user-#{:erlang.unique_integer([:positive])}"
      new_pid = idle_process()

      SubscriptionRegistry.attach_connection(instance_id, "my-session", user_id, new_pid, [])

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      send(self(), {:close, :superseded})

      assert {:drain, _conn} = process_message(conn, "my-session", nil)
      assert subscriber?(Realtime.user_announce_topic(user_id), self())
    end

    test "joins no announce topic of a stream of another session" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      user_id = "test-user-#{:erlang.unique_integer([:positive])}"

      attach_stream(instance_id, user_id, nil, "other-session-#{instance_id}")

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      send(self(), {:close, :superseded})

      assert {:drain, _conn} = process_message(conn, "my-session", nil)

      refute subscriber?(Realtime.session_announce_topic("other-session-#{instance_id}"), self())
      refute subscriber?(Realtime.user_announce_topic(user_id), self())
    end

    test "stops the sync session of a superseded stream" do
      conn = prepared_test_conn()
      session = held_sync_session_stub()
      send(self(), {:close, :superseded})

      assert {:drain, ^conn} = process_message(conn, nil, nil, sync_session: session)
      assert_receive {:sync_stop_received, ^session}

      {:links, links} = Process.info(self(), :links)
      refute session in links

      send(session, :go)
    end

    test "drains a superseded stream whose sync waits for a held data model" do
      conn = prepared_test_conn()
      send(self(), {:close, :superseded})

      assert {:drain, ^conn} = process_message(conn, nil, nil, sync_session: {:held, true})
    end
  end

  describe "process_message/4 on {:hand_over, ...}" do
    setup do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      conn = prepared_test_conn_with_identities(instance_id: instance_id)

      [conn: conn, instance_id: instance_id]
    end

    test "answers with its entry and drains, leaving out other users' bindings", %{
      conn: conn,
      instance_id: instance_id
    } do
      bindings = %{
        {{:room, 1}, "chat"} => nil,
        {{:room, 2}, "chat"} => "old-user",
        {{:room, 3}, "chat"} => "new-user"
      }

      SubscriptionRegistry.attach_connection(
        instance_id,
        "my-session",
        "old-user",
        self(),
        Map.to_list(bindings),
        10
      )

      ref = make_ref()
      send(self(), {:hand_over, self(), ref, "my-session", "new-user"})

      assert {:drain, _conn, handed_over} = process_message(conn, "my-session", "old-user")

      assert handed_over == %{
               bindings: %{{{:room, 1}, "chat"} => nil, {{:room, 3}, "chat"} => "new-user"},
               session_id: "my-session",
               switch_number: 10,
               user_id: "new-user"
             }

      assert_received {:handed_over, ^ref,
                       %{bindings: ^bindings, replaced_at: nil, switch_number: 10}}

      assert SubscriptionRegistry.bindings_of(instance_id) == nil
    end

    test "joins the new user's announce topics and leaves out what that user was kicked from", %{
      conn: conn,
      instance_id: instance_id
    } do
      # Withheld, as this stream is nobody's.
      SubscriptionRegistry.attach_connection(instance_id, "my-session", nil, self(), [
        {{{:room, 1}, "chat"}, "bob"},
        {{{:room, 2}, "chat"}, "bob"}
      ])

      revoke("bob", {:room, 1}, System.system_time(:millisecond))
      send(self(), {:hand_over, self(), make_ref(), "my-session", "bob"})

      assert {:drain, _conn, handed_over} = process_message(conn, "my-session", nil)

      assert handed_over.bindings == %{{{:room, 2}, "chat"} => "bob"}
      assert subscriber?(Realtime.user_announce_topic("bob"), self())
    end

    test "leaves out what was removed without a message to this stream", %{
      conn: conn,
      instance_id: instance_id
    } do
      now = System.system_time(:millisecond)

      attach_stream_at(instance_id, "my-session", "bob", now - 10_000, [
        {{{:room, 1}, "chat"}, "bob"},
        {{{:room, 2}, "chat"}, "bob"}
      ])

      revoke("bob", {:room, 1}, now - 5_000)
      revoke("bob", {:room, 2}, now - 10_001)
      send(self(), {:hand_over, self(), make_ref(), "my-session", "bob"})

      assert {:drain, _conn, handed_over} = process_message(conn, "my-session", "bob")
      assert handed_over.bindings == %{{{:room, 2}, "chat"} => "bob"}
    end

    test "follows the channel changes that arrived after the ask", %{
      conn: conn,
      instance_id: instance_id
    } do
      attach_stream(instance_id, nil, self(), "my-session")

      topic_1 = Realtime.channel_topic({:room, 1})
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic_1)

      send(self(), {:hand_over, self(), make_ref(), "my-session", nil})

      # The registry tells this process of the added channel, behind the ask.
      SubscriptionRegistry.apply_deltas(instance_id, [{{:room, 2}, "chat"}], [], nil)
      send(self(), {:unsub, {:room, 1}})

      assert {:drain, _conn, handed_over} = process_message(conn, "my-session", nil)

      assert handed_over.bindings == %{{{:room, 2}, "chat"} => nil}
      assert subscriber?(Realtime.channel_topic({:room, 2}), self())
      refute subscriber?(topic_1, self())
    end

    test "stops the sync session", %{conn: conn, instance_id: instance_id} do
      attach_stream(instance_id, nil, self(), "my-session")
      session = held_sync_session_stub()
      send(self(), {:hand_over, self(), make_ref(), "my-session", nil})

      assert {:drain, _conn, _handed_over} =
               process_message(conn, "my-session", nil, sync_session: session)

      assert_receive {:sync_stop_received, ^session}

      send(session, :go)
    end

    test "stays silent and goes on when the entry is another stream's", %{
      conn: conn,
      instance_id: instance_id
    } do
      attach_stream(instance_id, nil, nil, "my-session")
      send(self(), {:hand_over, self(), make_ref(), "my-session", nil})

      assert {:cont, _conn} = process_message(conn, "my-session", nil)

      refute_received {:handed_over, _ref, _handed_over}
      assert SubscriptionRegistry.bindings_of(instance_id) == %{}
    end

    test "stays silent and keeps its entry when the asking stream is of another session", %{
      conn: conn,
      instance_id: instance_id
    } do
      attach_stream(instance_id, "my-user", self(), "my-session")
      SubscriptionRegistry.apply_deltas(instance_id, [{{:room, 1}, "chat"}], [], nil)
      SubscriptionRegistry.apply_deltas(instance_id, [{{:room, 2}, "chat"}], [], "other-user")
      [{^instance_id, entry}] = :ets.lookup(SubscriptionRegistry.ets_table_name(), instance_id)

      for user_id <- ["my-user", "other-user", nil], session_id <- ["other-session", nil] do
        send(self(), {:hand_over, self(), make_ref(), session_id, user_id})

        assert {:cont, updated_conn} = process_message(conn, "my-session", "my-user")
        assert updated_conn.resp_body == ""
      end

      refute_received {:handed_over, _ref, _handed_over}

      assert :ets.lookup(SubscriptionRegistry.ets_table_name(), instance_id) ==
               [{instance_id, entry}]
    end

    test "stays silent and goes on when there is no entry", %{conn: conn} do
      send(self(), {:hand_over, self(), make_ref(), "my-session", nil})

      assert {:cont, _conn} = process_message(conn, "my-session", nil)
      refute_received {:handed_over, _ref, _handed_over}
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
               "protocol_version" => 2,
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

    test "drops the bindings whose removal the stream wasn't told of" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      now = System.system_time(:millisecond)

      attach_stream_at(instance_id, "session-1", nil, now - 10_000, [
        {{:room_a, "cid-removed"}, nil},
        {{:room_b, "cid-made-later"}, nil},
        {{:room_c, "cid-before-login"}, nil}
      ])

      remove({:session, "session-1"}, :room_a, "cid-removed", now - 5_000)
      remove({:session, "session-1"}, :room_b, "cid-made-later", now - 10_001)

      # A removal of the user from before the login isn't about a binding with no user.
      revoke("bob", :room_c, now - 5_000)

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      send(self(), {:identity_changed, "session-1", "bob", "1.tag"})

      assert {:cont, updated_conn, "session-1", "bob", nil} =
               process_message(conn, "session-1", nil)

      assert updated_conn.resp_body =~ "event: drop_sub_receipts\n"
      assert updated_conn.resp_body =~ "cid-removed"
      refute updated_conn.resp_body =~ "cid-made-later"
      refute updated_conn.resp_body =~ "cid-before-login"

      assert SubscriptionRegistry.bindings_of(instance_id) == %{
               {:room_b, "cid-made-later"} => nil,
               {:room_c, "cid-before-login"} => nil
             }

      assert_received {:unsub, :room_a}
      refute_received {:unsub, _channel}
    end

    # Both messages can wait ahead of the {:close, :superseded} the stream has yet to read.
    test "leaves another user's bindings withheld when a superseded stream reads a late login" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      conn = prepared_test_conn_with_identities(instance_id: instance_id)

      attach_stream(instance_id, nil, self(), "session-1")
      SubscriptionRegistry.apply_deltas(instance_id, [{:notifications, "c1"}], [], "bob")
      assert_received {:sub, :notifications}

      send(self(), {:identity_changed, "session-1", "bob", "1.tag"})
      attach_stream(instance_id, nil, nil, "session-1")

      assert {:cont, _conn, "session-1", "bob", nil} = process_message(conn, "session-1", nil)

      assert SubscriptionRegistry.identity_of(instance_id) == {"session-1", nil}
      assert SubscriptionRegistry.bindings_of(instance_id) == %{{:notifications, "c1"} => "bob"}
      assert SubscriptionRegistry.deliverable_bindings_of(instance_id) == %{}
    end

    test "drops nothing when a superseded stream reads a late logout" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      topic = Realtime.channel_topic(:notifications)

      attach_stream(instance_id, "bob", self(), "session-1")
      SubscriptionRegistry.apply_deltas(instance_id, [{:notifications, "c1"}], [], "bob")
      assert_received {:sub, :notifications}
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      send(self(), {:identity_changed, "session-1", nil, "1.tag"})
      attach_stream(instance_id, "bob", nil, "session-1")

      assert {:cont, updated_conn, "session-1", nil, nil} =
               process_message(conn, "session-1", "bob")

      assert SubscriptionRegistry.identity_of(instance_id) == {"session-1", "bob"}

      assert SubscriptionRegistry.deliverable_bindings_of(instance_id) ==
               %{{:notifications, "c1"} => "bob"}

      # Nor does it act as if it had: the client keeps its receipt, and the stream its topic.
      refute updated_conn.resp_body =~ "event: drop_sub_receipts"
      assert subscriber?(topic, self())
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

    test "leaves out the withheld bindings" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"

      SubscriptionRegistry.attach_connection(
        instance_id,
        nil,
        nil,
        self(),
        [{{:notifications, "anonymous-cid"}, nil}, {{:notifications, "withheld-cid"}, "bob"}]
      )

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      send(self(), :refresh_receipts)

      assert {:cont, updated_conn} = process_message(conn, nil, nil)
      assert updated_conn.resp_body =~ "anonymous-cid"
      refute updated_conn.resp_body =~ "withheld-cid"
    end

    test "leaves out the bindings of a user the stream doesn't know yet" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      attach_stream(instance_id, nil, self())
      SubscriptionRegistry.apply_deltas(instance_id, [{:notifications, "nobodys-cid"}], [], nil)
      SubscriptionRegistry.apply_deltas(instance_id, [{:notifications, "bobs-cid"}], [], "bob")

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      send(self(), :refresh_receipts)

      # Past the message about the channel.
      assert_received {:sub, :notifications}

      assert {:cont, updated_conn} = process_message(conn, nil, nil)
      assert updated_conn.resp_body =~ "nobodys-cid"
      refute updated_conn.resp_body =~ "bobs-cid"
    end

    test "drops the bindings whose removal the stream wasn't told of" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      now = System.system_time(:millisecond)
      made_at = now - 10_000

      attach_stream_at(instance_id, "my-session", "bob", made_at, [
        {{:room_commanded, "cid-commanded"}, "bob"},
        {{:room_granted, "cid-granted"}, "bob"},
        {{:room_long_made, "cid-long-made"}, "bob"},
        {{:room_removed, "cid-removed"}, "bob"},
        {{:room_removed_earlier, "cid-removed-earlier"}, "bob"}
      ])

      put_since(
        instance_id,
        {:room_long_made, "cid-long-made"},
        now - Tombstone.tombstone_ttl_ms() - 1_000
      )

      revoke("bob", :room_commanded, now - 5_000)
      revoke("bob", :room_granted, now - 5_000)
      revoke("bob", :room_removed, now - 5_000)
      revoke("bob", :room_removed_earlier, made_at - 1)

      conn = prepared_test_conn_with_identities(instance_id: instance_id)

      send(self(), {:add_subscription, :room_granted, "cid-granted"})
      assert {:cont, _conn} = process_message(conn, "my-session", "bob")

      SubscriptionRegistry.apply_deltas(
        instance_id,
        [{:room_commanded, "cid-commanded"}],
        [],
        "bob",
        now,
        %{{:room_commanded, "cid-commanded"} => now}
      )

      {dropped_cids, tokens} = refresh_receipts(conn, "my-session", "bob")

      kept_cids =
        MapSet.new(["cid-commanded", "cid-granted", "cid-long-made", "cid-removed-earlier"])

      assert dropped_cids == ["cid-removed"]
      assert MapSet.new(tokens, fn {cid, _token} -> cid end) == kept_cids

      bindings = SubscriptionRegistry.bindings_of(instance_id)
      assert MapSet.new(bindings, fn {{_channel, cid}, _owner_id} -> cid end) == kept_cids

      assert_received {:unsub, :room_removed}
      refute_received {:unsub, _channel}
    end

    test "drops the bindings removed under any of the stream's identities" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      now = System.system_time(:millisecond)

      attach_stream_at(instance_id, "my-session", "bob", now - 10_000, [
        {{:room_kept, "cid-kept"}, "bob"},
        {{:room_a, "cid-instance"}, "bob"},
        {{:room_b, "cid-instance-all"}, "bob"},
        {{:room_c, "cid-session"}, "bob"},
        {{:room_d, "cid-session-all"}, "bob"},
        {{:room_e, "cid-user"}, "bob"},
        {{:room_f, "cid-user-all"}, "bob"}
      ])

      remove({:instance, instance_id}, :room_a, "cid-instance", now)
      Tombstone.insert({{:instance, instance_id}, :room_b}, now)
      remove({:session, "my-session"}, :room_c, "cid-session", now)
      Tombstone.insert({{:session, "my-session"}, :room_d}, now)
      remove({:user, "bob"}, :room_e, "cid-user", now)
      Tombstone.insert({{:user, "bob"}, :room_f}, now)

      # Others' removals.
      remove({:session, "other-session"}, :room_kept, "cid-kept", now)
      remove({:user, "alice"}, :room_kept, "cid-kept", now)

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      {dropped_cids, tokens} = refresh_receipts(conn, "my-session", "bob")

      assert dropped_cids == [
               "cid-instance",
               "cid-instance-all",
               "cid-session",
               "cid-session-all",
               "cid-user",
               "cid-user-all"
             ]

      assert Map.keys(tokens) == ["cid-kept"]
      assert SubscriptionRegistry.bindings_of(instance_id) == %{{:room_kept, "cid-kept"} => "bob"}
    end

    test "signs receipts that a removal heard of only after the refresh refuses" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      made_at = System.system_time(:millisecond) - 10_000

      attach_stream_at(instance_id, "my-session", "bob", made_at, [
        {{:room_a, "cid-a"}, "bob"},
        {{:room_b, "cid-b"}, "bob"}
      ])

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      {[], tokens} = refresh_receipts(conn, "my-session", "bob")

      revoke("bob", :room_a, made_at)

      assert {[{{:room_b, "cid-b"}, "bob"}], _receipts} =
               tokens
               |> Map.values()
               |> Controller.verify_and_refresh_receipts(instance_id, "my-session", "bob")
    end

    test "counts a user's removal for a binding with no user only from the login on" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"

      attach_stream_at(
        instance_id,
        "my-session",
        nil,
        System.system_time(:millisecond) - 10_000,
        [
          {{:room_a, "cid-after"}, nil},
          {{:room_b, "cid-before"}, nil}
        ]
      )

      conn = prepared_test_conn_with_identities(instance_id: instance_id)

      send(self(), {:identity_changed, "my-session", "bob", "1.tag"})
      assert {:cont, _conn, "my-session", "bob", nil} = process_message(conn, "my-session", nil)

      logged_in_at = SubscriptionRegistry.user_since_of(instance_id, "bob")
      revoke("bob", :room_a, logged_in_at)
      revoke("bob", :room_b, logged_in_at - 1)

      {dropped_cids, tokens} = refresh_receipts(conn, "my-session", "bob")

      assert dropped_cids == ["cid-after"]
      assert Map.keys(tokens) == ["cid-before"]
      assert SubscriptionRegistry.bindings_of(instance_id) == %{{:room_b, "cid-before"} => nil}
    end

    test "keeps a binding a command deleted, with a receipt the handshake accepts" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      now = System.system_time(:millisecond)
      made_at = now - 10_000

      attach_stream_at(instance_id, "my-session", "bob", made_at, [
        {{:room_a, "cid-deleted"}, "bob"},
        {{:room_b, "cid-unsubscribed"}, "bob"}
      ])

      # A command's delete_subscription leaves only the plain tombstone.
      Tombstone.insert({{:instance, instance_id}, :room_a, "cid-deleted"}, now - 5_000)
      remove({:instance, instance_id}, :room_b, "cid-unsubscribed", now - 5_000)

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      {dropped_cids, tokens} = refresh_receipts(conn, "my-session", "bob")

      assert dropped_cids == ["cid-unsubscribed"]
      assert %{"cid-deleted" => token} = tokens
      assert map_size(tokens) == 1

      # The binding's own time stays, so a removal older than the receipt is still found later.
      assert since_of(instance_id) == %{{:room_a, "cid-deleted"} => made_at}

      assert {[{{:room_a, "cid-deleted"}, "bob"}], _receipts} =
               Controller.verify_and_refresh_receipts([token], instance_id, "my-session", "bob")
    end

    test "keeps a removed binding that is made again while it's checked" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      now = System.system_time(:millisecond)

      attach_stream_at(instance_id, "my-session", "bob", now - 10_000, [
        {{:room_a, "cid-a"}, "bob"}
      ])

      revoke("bob", :room_a, now - 5_000)

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      task = put_since_before_next_change(instance_id, {:room_a, "cid-a"}, now - 1_000)

      {dropped_cids, tokens} = refresh_receipts(conn, "my-session", "bob")
      Task.await(task)

      assert dropped_cids == []
      assert %{"cid-a" => token} = tokens
      assert {:ok, %Receipt{created_at: created_at}} = Receipt.verify(token)
      assert created_at == now - 1_000
      assert SubscriptionRegistry.bindings_of(instance_id) == %{{:room_a, "cid-a"} => "bob"}
    end

    # The time given for one made again can have been worked out before the removal came.
    test "drops a removed binding that gets a time older than the removal while it's checked" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      now = System.system_time(:millisecond)

      attach_stream_at(instance_id, "my-session", "bob", now - 10_000, [
        {{:room_a, "cid-a"}, "bob"}
      ])

      revoke("bob", :room_a, now - 5_000)

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      task = put_since_before_next_change(instance_id, {:room_a, "cid-a"}, now - 6_000)

      {dropped_cids, tokens} = refresh_receipts(conn, "my-session", "bob")
      Task.await(task)

      assert dropped_cids == ["cid-a"]
      assert tokens == %{}
      assert SubscriptionRegistry.bindings_of(instance_id) == %{}
    end

    test "drops nothing when a stream of another session took the entry over" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      now = System.system_time(:millisecond)

      attach_stream(instance_id, "bob", self(), "my-session")

      # Ahead of the message that says the entry was taken over.
      send(self(), :refresh_receipts)

      SubscriptionRegistry.attach_connection(
        instance_id,
        "other-session",
        "bob",
        idle_process(),
        [{{:room_a, "cid-a"}, "bob"}],
        nil,
        nil,
        now - 10_000
      )

      revoke("bob", :room_a, now)

      conn = prepared_test_conn_with_identities(instance_id: instance_id)

      assert {:drain, updated_conn, _own_entry, :refresh_receipts} =
               process_message(conn, "my-session", "bob")

      assert updated_conn.resp_body == ""
      assert SubscriptionRegistry.bindings_of(instance_id) == %{{:room_a, "cid-a"} => "bob"}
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

        newer_pid = idle_process()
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

    test "makes the page's subscriptions past the known removals" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      attach_stream(instance_id, "test-user-id", self())

      conn = prepared_test_conn_with_identities(instance_id: instance_id)
      valid_from = System.system_time(:millisecond)
      removed_at = valid_from + 60_000

      # A command's delete_subscription, which doesn't keep the page's subscription out.
      Tombstone.insert({{:instance, instance_id}, :room_a, "page"}, removed_at)

      subscriptions = [{{:room_a, "page"}, valid_from}, {{:room_b, "page"}, valid_from}]
      send(self(), {:replace_subscriptions, subscriptions, "test-user-id", 20, nil})
      assert {:cont, _updated_conn} = process_message(conn, nil, "test-user-id")

      assert %{{:room_a, "page"} => made_at, {:room_b, "page"} => other_made_at} =
               since_of(instance_id)

      assert made_at == removed_at + 1
      assert other_made_at in valid_from..System.system_time(:millisecond)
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

  describe "process_message/4 on {:replace_subscriptions, ...}, receipts of rebound subscriptions" do
    setup do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"

      [
        conn: prepared_test_conn_with_identities(instance_id: instance_id),
        instance_id: instance_id,
        made_at: System.system_time(:millisecond) - 10_000
      ]
    end

    test "renews the receipt of nobody's subscription the page's user takes over", context do
      %{conn: conn, instance_id: instance_id, made_at: made_at} = context
      attach_stream_at(instance_id, "my-session", "bob", made_at, [{{:room_a, "page"}, nil}])

      send(self(), {:replace_subscriptions, [{{:room_a, "page"}, 0}], "bob", 20, nil})
      assert {:cont, updated_conn} = process_message(conn, "my-session", "bob")

      assert SubscriptionRegistry.bindings_of(instance_id) == %{{:room_a, "page"} => "bob"}

      token = extract_receipt_token(updated_conn.resp_body)
      remade_at = since_of(instance_id)[{:room_a, "page"}]
      assert remade_at > made_at

      assert {:ok,
              %Receipt{
                channel: :room_a,
                cid: "page",
                created_at: ^remade_at,
                instance_id: ^instance_id,
                user_id: "bob"
              }} = Receipt.verify(token)

      event_id = last_event_id(updated_conn.resp_body)

      assert updated_conn.resp_body ==
               conn.resp_body <>
                 encode_refresh_sub_receipts_envelope(event_id, [{:room_a, "page", token}])
    end

    test "renews the receipt for a user the stream doesn't know yet", context do
      %{conn: conn, instance_id: instance_id, made_at: made_at} = context
      attach_stream_at(instance_id, "my-session", nil, made_at, [{{:room_a, "page"}, nil}])

      send(self(), {:replace_subscriptions, [{{:room_a, "page"}, 0}], "bob", 20, nil})
      assert {:cont, updated_conn} = process_message(conn, "my-session", nil)

      assert {:ok, %Receipt{user_id: "bob"}} =
               updated_conn.resp_body
               |> extract_receipt_token()
               |> Receipt.verify()
    end

    test "renews the receipt of a user's subscription a page of nobody has", context do
      %{conn: conn, instance_id: instance_id, made_at: made_at} = context
      attach_stream_at(instance_id, "my-session", "bob", made_at, [{{:room_a, "page"}, "bob"}])

      send(self(), {:replace_subscriptions, [{{:room_a, "page"}, 0}], nil, 20, nil})
      assert {:cont, updated_conn} = process_message(conn, "my-session", "bob")

      assert {:ok, %Receipt{user_id: nil}} =
               updated_conn.resp_body
               |> extract_receipt_token()
               |> Receipt.verify()
    end

    test "signs the renewed receipt past the known removals", context do
      %{conn: conn, instance_id: instance_id, made_at: made_at} = context
      attach_stream_at(instance_id, "my-session", "bob", made_at, [{{:room_a, "page"}, nil}])

      removed_at = System.system_time(:millisecond) + 60_000

      # A command's delete_subscription, which doesn't keep the page's subscription out.
      Tombstone.insert({{:instance, instance_id}, :room_a, "page"}, removed_at)

      send(self(), {:replace_subscriptions, [{{:room_a, "page"}, 0}], "bob", 20, nil})
      assert {:cont, updated_conn} = process_message(conn, "my-session", "bob")

      created_at = removed_at + 1

      assert {:ok, %Receipt{created_at: ^created_at}} =
               updated_conn.resp_body
               |> extract_receipt_token()
               |> Receipt.verify()
    end

    test "renews no receipt of a new subscription or one with the same owner", context do
      %{conn: conn, instance_id: instance_id, made_at: made_at} = context
      attach_stream_at(instance_id, "my-session", "bob", made_at, [{{:room_a, "page"}, "bob"}])

      subscriptions = [{{:room_a, "page"}, 0}, {{:room_b, "page"}, 0}]
      send(self(), {:replace_subscriptions, subscriptions, "bob", 20, nil})
      assert {:cont, updated_conn} = process_message(conn, "my-session", "bob")

      assert updated_conn.resp_body == conn.resp_body
    end

    test "renews no receipt of a subscription granted later that the page doesn't have",
         context do
      %{conn: initial_conn, instance_id: instance_id} = context
      attach_stream(instance_id, nil, self())
      {conn, _grant_id} = grant_subscription(initial_conn, :room_a, nil)

      send(self(), {:replace_subscriptions, [], "bob", 20, {"other-handshake-id", 0}})
      assert {:cont, updated_conn} = process_message(conn, "my-session", nil)

      assert SubscriptionRegistry.bindings_of(instance_id) == %{{:room_a, "page"} => nil}
      assert updated_conn.resp_body == conn.resp_body
    end

    test "renews no receipt when the switch comes after a newer one", context do
      %{conn: initial_conn, instance_id: instance_id} = context
      attach_stream(instance_id, "bob", self())

      send(self(), {:replace_subscriptions, [{{:room_a, "page"}, 0}], nil, 20, nil})
      assert {:cont, conn} = process_message(initial_conn, "my-session", "bob")
      assert_receive {:sub, :room_a}

      send(self(), {:replace_subscriptions, [{{:room_a, "page"}, 0}], "bob", 10, nil})
      assert {:cont, updated_conn} = process_message(conn, "my-session", "bob")

      assert SubscriptionRegistry.bindings_of(instance_id) == %{{:room_a, "page"} => nil}
      assert updated_conn.resp_body == conn.resp_body
    end

    test "tells the client of the removed subscriptions too", context do
      %{conn: conn, instance_id: instance_id, made_at: made_at} = context
      sub_keys = [{{:room_a, "page"}, nil}, {{:room_b, "page"}, nil}]
      attach_stream_at(instance_id, "my-session", "bob", made_at, sub_keys)

      # The second one comes refused already, which a nil time says.
      subscriptions = [{{:room_a, "page"}, 0}, {{:room_b, "page"}, nil}]
      send(self(), {:replace_subscriptions, subscriptions, "bob", 20, nil})
      assert {:cont, updated_conn} = process_message(conn, "my-session", "bob")

      assert [_before, drop_event, refresh_event] =
               String.split(updated_conn.resp_body, ~r/^event: (?=drop|refresh)/m)

      assert drop_event =~ "room_b"
      refute drop_event =~ "room_a"
      assert refresh_event =~ "room_a"
      refute refresh_event =~ "room_b"
    end
  end

  describe "process_message/4, receipts of dropped subscriptions made again" do
    # The test process is a stream that told the client to drop the key's receipt.
    setup do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      key = {:room_a, "page"}
      made_at = System.system_time(:millisecond) - 10_000

      attach_stream_at(instance_id, "my-session", "bob", made_at, [{key, "bob"}])
      initial_conn = prepared_test_conn_with_identities(instance_id: instance_id)

      send(self(), {:drop_sub_receipts, [key]})
      assert {:cont, conn} = process_message(initial_conn, "my-session", "bob")

      [conn: conn, instance_id: instance_id, key: key]
    end

    test "sends a new receipt when a command makes one again", context do
      %{conn: conn, instance_id: instance_id, key: key} = context
      add_by_command(instance_id, key, "bob")

      # An older time than now, which a receipt signed with the current one wouldn't have.
      put_since(instance_id, key, System.system_time(:millisecond) - 5000)

      assert {:cont, updated_conn} = process_message(conn, "my-session", "bob")
      assert_renewed(conn, updated_conn, instance_id, key, "bob")
    end

    test "sends a new receipt when a command on another node makes one again", context do
      %{conn: initial_conn, instance_id: instance_id, key: key} = context

      send(
        self(),
        {:apply_deltas_remote, instance_id, [key], [], "bob", idle_process(),
         {make_ref(), System.system_time(:millisecond)}}
      )

      assert {:cont, conn} = process_message(initial_conn, "my-session", "bob")
      assert conn.resp_body == initial_conn.resp_body
      assert_receive {:sub, :room_a}

      # Sent by that node once it got the answer to its ask.
      send(self(), {:subscriptions_added, [{key, System.system_time(:millisecond)}], "bob"})

      assert {:cont, updated_conn} = process_message(conn, "my-session", "bob")
      assert_renewed(conn, updated_conn, instance_id, key, "bob")
    end

    test "sends a new receipt when a page switch makes one again", context do
      %{conn: conn, instance_id: instance_id, key: key} = context
      subscriptions = [{key, System.system_time(:millisecond)}]
      send(self(), {:replace_subscriptions, subscriptions, "bob", 20, nil})

      assert {:cont, updated_conn} = process_message(conn, "my-session", "bob")
      assert_renewed(conn, updated_conn, instance_id, key, "bob")
    end

    # Nothing tells whether it was removed since the page's run, and the binding is made as of now.
    test "sends nothing when a page switch that names no times makes one again", context do
      %{conn: conn, instance_id: instance_id, key: key} = context

      for message <- [
            {:replace_subscriptions, [key], "bob", 20},
            {:replace_subscriptions, [key], "bob"}
          ] do
        send(self(), message)

        assert {:cont, updated_conn} = process_message(conn, "my-session", "bob")
        assert SubscriptionRegistry.bindings_of(instance_id) == %{key => "bob"}
        assert updated_conn.resp_body == conn.resp_body
        assert_receive {:sub, :room_a}

        SubscriptionRegistry.drop_keys(instance_id, [key])
      end
    end

    test "sends nothing when it's removed while a page switch makes it again", context do
      %{conn: conn, instance_id: instance_id, key: key} = context
      registry_pid = Process.whereis(SubscriptionRegistry)
      :sys.suspend(registry_pid)

      # The switch asks the registry once it checked the subscription.
      removal =
        Task.async(fn ->
          wait_until_asked(registry_pid)
          Realtime.unsubscribe({:user, "bob"}, :room_a, "page")
          :sys.resume(registry_pid)
        end)

      subscriptions = [{key, System.system_time(:millisecond)}]
      send(self(), {:replace_subscriptions, subscriptions, "bob", 20, nil})

      assert {:cont, updated_conn} = process_message(conn, "my-session", "bob")
      Task.await(removal)

      assert SubscriptionRegistry.bindings_of(instance_id) == %{key => "bob"}
      assert updated_conn.resp_body == conn.resp_body
    end

    test "signs the receipt past a command's delete that came before the binding", context do
      %{conn: conn, instance_id: instance_id, key: key} = context
      add_by_command(instance_id, key, "bob")

      # The add's time was worked out before the delete, and it was applied after it.
      %{^key => made_at} = since_of(instance_id)
      Tombstone.insert({{:instance, instance_id}, :room_a, "page"}, made_at + 5)

      assert {:cont, updated_conn} = process_message(conn, "my-session", "bob")

      written = String.replace_prefix(updated_conn.resp_body, conn.resp_body, "")
      token = extract_receipt_token(written)

      assert {:ok, %Receipt{created_at: created_at}} = Receipt.verify(token)
      assert created_at == made_at + 6
    end

    test "sends one each time commands delete and make it again", context do
      %{conn: initial_conn, instance_id: instance_id, key: key} = context

      Enum.reduce(1..2, initial_conn, fn _round, conn ->
        add_by_command(instance_id, key, "bob")

        assert {:cont, updated_conn} = process_message(conn, "my-session", "bob")
        assert_renewed(conn, updated_conn, instance_id, key, "bob")

        SubscriptionRegistry.apply_deltas(instance_id, [], [key], "bob")
        assert_receive {:unsub, :room_a}

        updated_conn
      end)
    end

    test "sends one for the user whose command takes the renewed one over", context do
      %{conn: initial_conn, instance_id: instance_id, key: key} = context
      add_by_command(instance_id, key, nil)

      assert {:cont, conn} = process_message(initial_conn, "my-session", "bob")
      assert_renewed(initial_conn, conn, instance_id, key, nil)

      SubscriptionRegistry.apply_deltas(instance_id, [key], [], "bob")
      send(self(), {:subscriptions_added, [{key, System.system_time(:millisecond)}], "bob"})

      assert {:cont, updated_conn} = process_message(conn, "my-session", "bob")
      assert_renewed(conn, updated_conn, instance_id, key, "bob")
    end

    test "sends one when it was removed before the time it's valid from", context do
      %{conn: conn, instance_id: instance_id, key: key} = context

      # Stands in for a command that removes the subscription and then makes it again.
      removed_at = System.system_time(:millisecond)
      Tombstone.insert({{:user, "bob"}, :room_a, "page"}, removed_at)

      add_times = Tombstone.binding_times([key], user: "bob")
      SubscriptionRegistry.apply_deltas(instance_id, [key], [], "bob", nil, add_times)
      assert_receive {:sub, :room_a}

      send(self(), {:subscriptions_added, [{key, removed_at + 1}], "bob"})

      assert {:cont, updated_conn} = process_message(conn, "my-session", "bob")
      assert_renewed(conn, updated_conn, instance_id, key, "bob")
    end

    # The binding is of a command that started before the removal and wasn't checked yet, and the
    # message of one that was checked before the removal.
    test "sends nothing when a command's one was removed since the time it's valid from",
         context do
      %{conn: conn, instance_id: instance_id, key: key} = context
      identities = [instance: instance_id, session: "my-session", user: "bob"]

      for identity <- identities do
        valid_from = System.system_time(:millisecond)
        Realtime.unsubscribe(identity, :room_a, "page")

        add_times = Tombstone.binding_times([key], identities)
        SubscriptionRegistry.apply_deltas(instance_id, [key], [], "bob", nil, add_times)
        assert_receive {:sub, :room_a}

        send(self(), {:subscriptions_added, [{key, valid_from}], "bob"})

        assert {:cont, updated_conn} = process_message(conn, "my-session", "bob")
        assert updated_conn.resp_body == conn.resp_body

        SubscriptionRegistry.drop_keys(instance_id, [key])
        :ets.delete_all_objects(Tombstone.ets_table_name())
      end
    end

    test "sends nothing when a command's one is bound to another user", context do
      %{conn: conn, instance_id: instance_id, key: key} = context

      for {owner_id, command_user_id} <- [{"alice", "bob"}, {nil, "bob"}, {"bob", nil}] do
        SubscriptionRegistry.apply_deltas(instance_id, [key], [], owner_id)
        assert_receive {:sub, :room_a}

        subscriptions = [{key, System.system_time(:millisecond)}]
        send(self(), {:subscriptions_added, subscriptions, command_user_id})

        assert {:cont, updated_conn} = process_message(conn, "my-session", "bob")
        assert updated_conn.resp_body == conn.resp_body

        SubscriptionRegistry.drop_keys(instance_id, [key])
      end
    end

    test "sends nothing when it isn't bound any more", context do
      %{conn: conn, instance_id: instance_id, key: key} = context
      add_by_command(instance_id, key, "bob")
      SubscriptionRegistry.drop_keys(instance_id, [key])

      assert {:cont, updated_conn} = process_message(conn, "my-session", "bob")
      assert updated_conn.resp_body == conn.resp_body
    end

    test "sends nothing for one that was never dropped", context do
      %{conn: conn, instance_id: instance_id} = context
      add_by_command(instance_id, {:room_b, "page"}, "bob")

      assert {:cont, conn_after_command} = process_message(conn, "my-session", "bob")
      assert conn_after_command.resp_body == conn.resp_body

      subscriptions = [{{:room_c, "page"}, System.system_time(:millisecond)}]
      send(self(), {:replace_subscriptions, subscriptions, "bob", 20, nil})

      assert {:cont, conn_after_switch} = process_message(conn, "my-session", "bob")
      assert conn_after_switch.resp_body == conn.resp_body
    end

    test "sends nothing on a page switch when it was bound already", context do
      %{conn: initial_conn, instance_id: instance_id, key: key} = context
      add_by_command(instance_id, key, "bob")
      assert {:cont, conn} = process_message(initial_conn, "my-session", "bob")

      subscriptions = [{key, System.system_time(:millisecond)}]
      send(self(), {:replace_subscriptions, subscriptions, "bob", 20, nil})

      assert {:cont, updated_conn} = process_message(conn, "my-session", "bob")
      assert updated_conn.resp_body == conn.resp_body
    end

    test "drains when a stream of another session took the entry over", context do
      %{conn: conn, instance_id: instance_id, key: key} = context
      add_by_command(instance_id, key, "bob")
      attach_stream(instance_id, "bob", nil, "other-session")

      assert {:drain, drained_conn, _handed_over, {:subscriptions_added, _subs, "bob"} = message} =
               process_message(conn, "my-session", "bob")

      assert drained_conn.resp_body == conn.resp_body

      assert {:cont, updated_conn} =
               process_drain_message(drained_conn, "my-session", "bob", first_message: message)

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

  describe "process_message/4 on a message the adapter handles" do
    test "continues on the conn the adapter returns" do
      conn = put_bandit_http2_stream(prepared_test_conn(), 100)
      send(self(), {:bandit, {:send_window_update, 50}})

      assert {:cont, updated_conn} = process_message(conn, nil, nil, adapter: Adapters.Bandit)
      assert {Bandit.Adapter, %{transport: %{send_window_size: 150}}} = updated_conn.adapter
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

  describe "attach_validated_subscriptions/3" do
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

  describe "attach_validated_subscriptions/3 on a stream that replaces another one" do
    setup do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      session = %{hologram_session_id: "my-session", hologram_user_id: "new-user"}

      conn =
        :get
        |> Plug.Test.conn("/?instance_id=#{instance_id}&switch_number=20&replaces=1")
        |> Plug.Test.init_test_session(session)

      [conn: conn, instance_id: instance_id]
    end

    test "attaches onto the entry the stream on another node hands over", %{
      conn: conn,
      instance_id: instance_id
    } do
      handed_over = %{
        bindings: %{{:room_a, "page"} => nil, {:room_b, "page"} => "old-user"},
        replaced_at: 1_234,
        session_id: "my-session",
        since: %{{:room_a, "page"} => 1_000, {:room_b, "page"} => 1_000},
        switch_number: 10,
        user_id: "new-user",
        user_since: 1_000
      }

      stream_on_other_node_stub(instance_id, handed_over)

      # Long, so that a slow run still gets the answer.
      attach_validated_subscriptions(conn, [{{:room_c, "page"}, nil}], hand_over_wait_ms: 5_000)

      test_pid = self()
      assert_received {:asked, {:hand_over, ^test_pid, _ref, "my-session", "new-user"}}

      assert SubscriptionRegistry.bindings_of(instance_id) == handed_over.bindings

      assert SubscriptionRegistry.deliverable_bindings_of(instance_id) == %{
               {:room_a, "page"} => nil
             }

      assert replaced_at_of(instance_id) == 1_234
      assert switch_number_of(instance_id) == 10

      assert subscriber?(Realtime.channel_topic(:room_a), self())
      refute subscriber?(Realtime.channel_topic(:room_c), self())
    end

    test "takes nothing from an answer of another session", %{
      conn: conn,
      instance_id: instance_id
    } do
      for other_session_id <- ["other-session", nil] do
        :ets.delete(SubscriptionRegistry.ets_table_name(), instance_id)

        stream_on_other_node_stub(instance_id, %{
          bindings: %{
            {:room_a, "page"} => nil,
            {:room_b, "page"} => "new-user",
            {:room_d, "page"} => "old-user"
          },
          replaced_at: 1_234,
          session_id: other_session_id,
          since: %{
            {:room_a, "page"} => 1_000,
            {:room_b, "page"} => 1_000,
            {:room_d, "page"} => 1_000
          },
          switch_number: 10,
          user_id: "new-user",
          user_since: 1_000,
          withheld: %{{:room_d, "page"} => System.system_time(:millisecond)}
        })

        attach_validated_subscriptions(conn, [{{:room_c, "page"}, nil}], hand_over_wait_ms: 5_000)

        assert_received {:asked, _message}
        assert SubscriptionRegistry.bindings_of(instance_id) == %{{:room_c, "page"} => nil}
        assert SubscriptionRegistry.withheld_bindings_of(instance_id) == %{}
        assert replaced_at_of(instance_id) == nil
        assert switch_number_of(instance_id) == 20

        assert subscriber?(Realtime.channel_topic(:room_c), self())
        refute subscriber?(Realtime.channel_topic(:room_a), self())
        refute subscriber?(Realtime.channel_topic(:room_b), self())
      end
    end

    test "takes nothing from this node's entry of another session", %{
      conn: conn,
      instance_id: instance_id
    } do
      SubscriptionRegistry.attach_connection(
        instance_id,
        "other-session",
        "new-user",
        idle_process(),
        [
          {{:room_a, "page"}, nil},
          {{:room_b, "page"}, "new-user"},
          {{:room_d, "page"}, "old-user"}
        ]
      )

      attach_validated_subscriptions(conn, [{{:room_c, "page"}, nil}])

      assert SubscriptionRegistry.bindings_of(instance_id) == %{{:room_c, "page"} => nil}
      assert SubscriptionRegistry.withheld_bindings_of(instance_id) == %{}

      refute subscriber?(Realtime.channel_topic(:room_a), self())
      refute subscriber?(Realtime.channel_topic(:room_b), self())
    end

    test "drops what its user was kicked from while it was withheld on the other node", %{
      conn: conn,
      instance_id: instance_id
    } do
      withheld_at = System.system_time(:millisecond) - 1_000

      stream_on_other_node_stub(instance_id, %{
        bindings: %{
          {:room_a, "page"} => "new-user",
          {:room_b, "page"} => "new-user",
          {:room_c, "page"} => "new-user"
        },
        replaced_at: nil,
        session_id: "my-session",
        since: %{
          {:room_a, "page"} => withheld_at - 1_000,
          {:room_b, "page"} => withheld_at - 1_000,
          {:room_c, "page"} => withheld_at + 1
        },
        switch_number: nil,
        user_id: nil,
        user_since: 1_000,
        withheld: %{{:room_a, "page"} => withheld_at, {:room_b, "page"} => withheld_at}
      })

      revoke("new-user", :room_a, withheld_at)
      revoke("new-user", :room_b, withheld_at - 1_001)

      # Never withheld, and made after its kick.
      revoke("new-user", :room_c, withheld_at)

      attach_validated_subscriptions(conn, [], hand_over_wait_ms: 5_000)

      assert SubscriptionRegistry.deliverable_bindings_of(instance_id) == %{
               {:room_b, "page"} => "new-user",
               {:room_c, "page"} => "new-user"
             }

      refute subscriber?(Realtime.channel_topic(:room_a), self())
      assert_received {:missed_kicks, [{:room_a, "page"}]}
    end

    test "drops what its user was kicked from while it was withheld on this node", %{
      conn: conn,
      instance_id: instance_id
    } do
      SubscriptionRegistry.attach_connection(
        instance_id,
        "my-session",
        nil,
        idle_process(),
        [{{:room_a, "page"}, "new-user"}, {{:room_b, "page"}, "new-user"}]
      )

      revoke("new-user", :room_a, System.system_time(:millisecond))
      revoke("new-user", :room_b, 1_000)

      attach_validated_subscriptions(conn, [])

      assert SubscriptionRegistry.deliverable_bindings_of(instance_id) == %{
               {:room_b, "page"} => "new-user"
             }

      refute subscriber?(Realtime.channel_topic(:room_a), self())
      assert_received {:missed_kicks, [{:room_a, "page"}]}
    end

    test "drops what its user was kicked from before the other node's stream knew of them", %{
      conn: conn,
      instance_id: instance_id
    } do
      made_at = System.system_time(:millisecond) - 1_000

      stream_on_other_node_stub(instance_id, %{
        bindings: %{{:room_a, "page"} => "new-user", {:room_b, "page"} => "new-user"},
        replaced_at: nil,
        session_id: "my-session",
        since: %{{:room_a, "page"} => made_at, {:room_b, "page"} => made_at},
        switch_number: nil,
        user_id: nil,
        user_since: 1_000,
        withheld: %{}
      })

      revoke("new-user", :room_a, made_at)
      revoke("new-user", :room_b, made_at - 1)

      attach_validated_subscriptions(conn, [], hand_over_wait_ms: 5_000)

      assert SubscriptionRegistry.bindings_of(instance_id) == %{{:room_b, "page"} => "new-user"}
      assert_received {:missed_kicks, [{:room_a, "page"}]}
    end

    test "drops what its user was kicked from before this node's stream knew of them", %{
      conn: conn,
      instance_id: instance_id
    } do
      attach_stream(instance_id, nil, nil, "my-session")

      SubscriptionRegistry.replace_bindings(
        instance_id,
        [{:room_a, "page"}, {:room_b, "page"}],
        "new-user"
      )

      revoke("new-user", :room_a, System.system_time(:millisecond))
      revoke("new-user", :room_b, 1_000)

      attach_validated_subscriptions(conn, [])

      assert SubscriptionRegistry.bindings_of(instance_id) == %{{:room_b, "page"} => "new-user"}
      assert_received {:missed_kicks, [{:room_a, "page"}]}
    end

    test "drops what was removed without a message to the other node's stream", %{
      conn: conn,
      instance_id: instance_id
    } do
      now = System.system_time(:millisecond)

      stream_on_other_node_stub(instance_id, %{
        bindings: %{{:room_a, "page"} => "new-user", {:room_b, "page"} => "new-user"},
        replaced_at: nil,
        session_id: "my-session",
        # The second one was made again after its removal.
        since: %{{:room_a, "page"} => now - 10_000, {:room_b, "page"} => now - 1_000},
        switch_number: nil,
        user_id: "new-user",
        user_since: now - 10_000,
        withheld: %{}
      })

      revoke("new-user", :room_a, now - 5_000)
      revoke("new-user", :room_b, now - 5_000)

      attach_validated_subscriptions(conn, [], hand_over_wait_ms: 5_000)

      assert SubscriptionRegistry.bindings_of(instance_id) == %{{:room_b, "page"} => "new-user"}
      refute subscriber?(Realtime.channel_topic(:room_a), self())
      assert_received {:missed_kicks, [{:room_a, "page"}]}
    end

    test "drops what was removed without a message to this node's stream", %{
      conn: conn,
      instance_id: instance_id
    } do
      now = System.system_time(:millisecond)
      stream_pid = idle_process()

      SubscriptionRegistry.attach_connection(
        instance_id,
        "my-session",
        "new-user",
        stream_pid,
        [{{:room_a, "page"}, "new-user"}, {{:room_b, "page"}, "new-user"}],
        nil,
        nil,
        now - 10_000
      )

      revoke("new-user", :room_a, now - 5_000)
      revoke("new-user", :room_b, now - 5_000)

      SubscriptionRegistry.grant_binding(
        instance_id,
        {:room_b, "page"},
        "new-user",
        1,
        stream_pid
      )

      attach_validated_subscriptions(conn, [])

      assert SubscriptionRegistry.bindings_of(instance_id) == %{{:room_b, "page"} => "new-user"}
      refute subscriber?(Realtime.channel_topic(:room_a), self())
      assert_received {:missed_kicks, [{:room_a, "page"}]}
    end

    # The stream replaced here has learned of another user, but hasn't dropped the bindings of the
    # one before yet. They are withheld from that moment on, which is later than the removal.
    test "drops what its user was kicked from before this node's stream learned of another one",
         %{
           conn: conn,
           instance_id: instance_id
         } do
      now = System.system_time(:millisecond)
      stream_pid = idle_process()

      SubscriptionRegistry.attach_connection(
        instance_id,
        "my-session",
        "new-user",
        stream_pid,
        [{{:room_a, "page"}, "new-user"}, {{:room_b, "page"}, "new-user"}],
        nil,
        nil,
        now - 10_000
      )

      revoke("new-user", :room_a, now - 5_000)
      revoke("new-user", :room_b, now - 10_001)

      SubscriptionRegistry.update_identity(instance_id, stream_pid, "my-session", "next-user")
      attach_validated_subscriptions(conn, [])

      assert SubscriptionRegistry.deliverable_bindings_of(instance_id) == %{
               {:room_b, "page"} => "new-user"
             }

      assert_received {:missed_kicks, [{:room_a, "page"}]}
    end

    test "leaves a removal heard of only after the attach for the refresh to find", %{
      conn: conn,
      instance_id: instance_id
    } do
      checked_at = System.system_time(:millisecond) - 10_000

      attach_validated_subscriptions(
        conn,
        [{{:room_a, "cid-a"}, "new-user"}, {{:room_b, "cid-b"}, "new-user"}],
        checked_at: checked_at,
        hand_over_wait_ms: 10
      )

      revoke("new-user", :room_a, checked_at + 1)
      revoke("new-user", :room_b, checked_at - 1)

      {dropped_cids, tokens} =
        [instance_id: instance_id]
        |> prepared_test_conn_with_identities()
        |> refresh_receipts("my-session", "new-user")

      assert dropped_cids == ["cid-a"]
      assert Map.keys(tokens) == ["cid-b"]
    end

    test "drops what was withheld for longer than a kick is remembered", %{
      conn: conn,
      instance_id: instance_id
    } do
      oldest_kick_at = System.system_time(:millisecond) - Tombstone.tombstone_ttl_ms()

      stream_on_other_node_stub(instance_id, %{
        bindings: %{{:room_a, "page"} => "new-user", {:room_b, "page"} => "new-user"},
        replaced_at: nil,
        session_id: "my-session",
        since: %{{:room_a, "page"} => 1_000, {:room_b, "page"} => 1_000},
        switch_number: nil,
        user_id: nil,
        user_since: 1_000,
        withheld: %{
          {:room_a, "page"} => oldest_kick_at - 1,
          {:room_b, "page"} => oldest_kick_at + 60_000
        }
      })

      attach_validated_subscriptions(conn, [], hand_over_wait_ms: 5_000)

      assert SubscriptionRegistry.bindings_of(instance_id) == %{{:room_b, "page"} => "new-user"}
      assert_received {:missed_kicks, [{:room_a, "page"}]}
    end

    test "withholds what another node handed over from the ask on", %{
      conn: conn,
      instance_id: instance_id
    } do
      stream_on_other_node_stub(instance_id, %{
        bindings: %{{:room_a, "page"} => "old-user"},
        replaced_at: nil,
        session_id: "my-session",
        since: %{{:room_a, "page"} => 1_000},
        switch_number: nil,
        user_id: "old-user",
        user_since: 1_000,
        withheld: %{}
      })

      attach_validated_subscriptions(conn, [], hand_over_wait_ms: 5_000)

      assert_received {:asked_by, asked_by}

      assert %{{:room_a, "page"} => {"old-user", 1_000, withheld_at}} =
               SubscriptionRegistry.withheld_bindings_of(instance_id)

      assert withheld_at <= asked_by
    end

    test "attaches with the validated bindings when no answer comes", %{
      conn: conn,
      instance_id: instance_id
    } do
      attach_validated_subscriptions(conn, [{{:room_c, "page"}, nil}], hand_over_wait_ms: 10)

      assert SubscriptionRegistry.bindings_of(instance_id) == %{{:room_c, "page"} => nil}
      assert switch_number_of(instance_id) == 20
    end

    test "doesn't get its own ask", %{conn: conn, instance_id: instance_id} do
      Phoenix.PubSub.subscribe(Hologram.PubSub, Realtime.instance_announce_topic(instance_id))

      attach_validated_subscriptions(conn, [], hand_over_wait_ms: 10)

      refute_received {:hand_over, _reply_to, _ref, _session_id, _user_id}
    end

    test "doesn't ask when this node has an entry", %{conn: conn, instance_id: instance_id} do
      attach_stream(instance_id, nil, nil, "my-session")

      stream_on_other_node_stub(instance_id, %{
        bindings: %{},
        replaced_at: nil,
        switch_number: nil
      })

      attach_validated_subscriptions(conn, [])

      refute_receive {:asked, _message}
    end

    test "doesn't ask when the client keeps no other stream", %{instance_id: instance_id} do
      stream_on_other_node_stub(instance_id, %{
        bindings: %{},
        replaced_at: nil,
        switch_number: nil
      })

      [instance_id: instance_id]
      |> conn_with_identities()
      |> attach_validated_subscriptions([])

      refute_receive {:asked, _message}
    end
  end

  describe "build_refresh_receipts/2" do
    test "returns an empty list when bindings is empty" do
      assert build_refresh_receipts("test-instance-id", %{}) == []
    end

    test "produces one {channel, cid, token} triple per binding" do
      bindings = %{
        {:notifications, "c1"} => {nil, 1_000},
        {{:room, "lobby"}, "c2"} => {"user-7", 2_000}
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

    test "each token round-trips channel, cid, instance_id, and the binding's authorizing_user_id and time" do
      bindings = %{
        {:notifications, "c1"} => {nil, 1_000},
        {{:room, "lobby"}, "c2"} => {"user-7", 2_000}
      }

      result = build_refresh_receipts("test-instance-id", bindings)

      receipts =
        Enum.map(result, fn {_channel, _cid, token} ->
          {:ok, receipt} = Receipt.verify(token)
          receipt
        end)

      anonymous = Enum.find(receipts, &(&1.channel == :notifications))
      assert anonymous.cid == "c1"
      assert anonymous.created_at == 1_000
      assert anonymous.instance_id == "test-instance-id"
      assert anonymous.user_id == nil

      authenticated = Enum.find(receipts, &(&1.channel == {:room, "lobby"}))
      assert authenticated.cid == "c2"
      assert authenticated.created_at == 2_000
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

    test "swaps the topics when only the type of the user id changes" do
      old_topic = Realtime.user_announce_topic(7)
      new_topic = Realtime.user_announce_topic("7")

      Phoenix.PubSub.subscribe(Hologram.PubSub, old_topic)

      maybe_reconcile_user_announce_sub(7, "7")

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

      assert_receive {:broadcast_action, :notifications, :ping, %{}, [{:broadcast, _id}]}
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

    test "makes the subscriptions as of the handshake's check" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      identity = {instance_id, "my-session", "my-user"}
      key = {:room_a, "page"}
      checked_at = System.system_time(:millisecond) - 5_000

      # The entry goes with the stream, so it's read before the stream closes.
      read_entry = fn ->
        [{^instance_id, entry}] =
          :ets.lookup(SubscriptionRegistry.ets_table_name(), instance_id)

        send(self(), {:times, entry.since, entry.user_since})
      end

      open_stream([{key, "my-user"}], identity, checked_at, read_entry)

      assert_received {:times, %{^key => ^checked_at}, ^checked_at}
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

    test "keeps a removed subscription that was made again on the stream it takes over from" do
      instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"
      checked_at = System.system_time(:millisecond)
      sub_key = {:room_a, "page"}

      attach_stream_at(instance_id, "test-session-id", nil, checked_at + 1, [{sub_key, nil}])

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

    test "ends at once on a close other than a supersede" do
      conn = Plug.Conn.fetch_query_params(conn_with_instance_id())
      instance_id = conn.query_params["instance_id"]
      {pid, ref} = spawn_monitor(fn -> stream(conn, superseded_drain_ms: 60_000) end)
      on_exit(fn -> Process.exit(pid, :kill) end)

      wait_until(fn -> SubscriptionRegistry.bindings_of(instance_id) != nil end)
      send(pid, {:close, :lease_ended})

      assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 1_000
    end

    test "delivers a broadcast sent after another stream superseded it, then ends" do
      conn =
        %{hologram_session_id: "my-session"}
        |> conn_with_instance_id()
        |> Plug.Conn.fetch_query_params()

      instance_id = conn.query_params["instance_id"]
      channel = {:room, 1}
      test_pid = self()

      {pid, ref} =
        spawn_monitor(fn ->
          result = stream(conn, superseded_drain_ms: 500)
          send(test_pid, {:resp_body, result.resp_body})
        end)

      on_exit(fn -> Process.exit(pid, :kill) end)

      wait_until(fn -> SubscriptionRegistry.bindings_of(instance_id) != nil end)
      SubscriptionRegistry.apply_deltas(instance_id, [{channel, "chat"}], [], nil)

      topic = Realtime.channel_topic(channel)
      wait_until(fn -> subscriber?(topic, pid) end)

      # Attached, but subscribed to no channel yet.
      SubscriptionRegistry.attach_connection(instance_id, "my-session", nil, self(), [])

      message = {:broadcast_action, channel, :my_action, %{}, [{:broadcast, "my-id"}]}
      Phoenix.PubSub.broadcast(Hologram.PubSub, topic, message)

      assert_receive {:resp_body, resp_body}, 3_000
      assert resp_body =~ "event: broadcast\n"
      assert resp_body =~ "my-id"

      assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 1_000

      # The new stream's entry outlives it.
      assert SubscriptionRegistry.bindings_of(instance_id) == %{{channel, "chat"} => nil}
    end

    test "asks for the entry of the stream it replaces before it attaches" do
      conn =
        %{hologram_session_id: "my-session"}
        |> conn_with_instance_id("&replaces=1")
        |> Plug.Conn.fetch_query_params()

      instance_id = conn.query_params["instance_id"]

      handed_over = %{
        bindings: %{{:room_a, "page"} => nil},
        replaced_at: nil,
        session_id: "my-session",
        since: %{{:room_a, "page"} => 1_000},
        switch_number: nil,
        user_id: nil,
        user_since: 1_000
      }

      stream_on_other_node_stub(instance_id, handed_over)

      # Long, so that a slow run still gets the answer.
      pid = spawn(fn -> stream(conn, hand_over_wait_ms: 5_000) end)
      on_exit(fn -> Process.exit(pid, :kill) end)

      assert_receive {:asked, {:hand_over, ^pid, _ref, _session_id, nil}}, 1_000

      wait_until(fn ->
        SubscriptionRegistry.bindings_of(instance_id) == handed_over.bindings
      end)
    end

    test "delivers a broadcast sent after it handed its entry over, then ends" do
      conn =
        %{hologram_session_id: "my-session"}
        |> conn_with_instance_id()
        |> Plug.Conn.fetch_query_params()

      instance_id = conn.query_params["instance_id"]
      channel = {:room, 1}
      test_pid = self()

      {pid, ref} =
        spawn_monitor(fn ->
          result = stream(conn, superseded_drain_ms: 500)
          send(test_pid, {:resp_body, result.resp_body})
        end)

      on_exit(fn -> Process.exit(pid, :kill) end)

      wait_until(fn -> SubscriptionRegistry.bindings_of(instance_id) != nil end)
      SubscriptionRegistry.apply_deltas(instance_id, [{channel, "chat"}], [], nil)

      topic = Realtime.channel_topic(channel)
      wait_until(fn -> subscriber?(topic, pid) end)

      hand_over_ref = make_ref()

      Phoenix.PubSub.broadcast(
        Hologram.PubSub,
        Realtime.instance_announce_topic(instance_id),
        {:hand_over, self(), hand_over_ref, "my-session", nil}
      )

      assert_receive {:handed_over, ^hand_over_ref, %{bindings: bindings}}, 1_000
      assert bindings == %{{channel, "chat"} => nil}

      message = {:broadcast_action, channel, :my_action, %{}, [{:broadcast, "my-id"}]}
      Phoenix.PubSub.broadcast(Hologram.PubSub, topic, message)

      assert_receive {:resp_body, resp_body}, 3_000
      assert resp_body =~ "event: broadcast\n"
      assert resp_body =~ "my-id"

      assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 1_000
    end

    test "delivers nothing on a binding kicked after it handed its entry over" do
      conn =
        %{hologram_session_id: "my-session"}
        |> conn_with_instance_id()
        |> Plug.Conn.fetch_query_params()

      instance_id = conn.query_params["instance_id"]
      test_pid = self()

      pid =
        spawn(fn ->
          result = stream(conn, superseded_drain_ms: 500)
          send(test_pid, {:resp_body, result.resp_body})
        end)

      on_exit(fn -> Process.exit(pid, :kill) end)

      wait_until(fn -> SubscriptionRegistry.bindings_of(instance_id) != nil end)

      channels = [{:room, 1}, {:room, 2}, {:room, 3}]
      adds = Enum.map(channels, &{&1, "chat"})
      SubscriptionRegistry.apply_deltas(instance_id, adds, [], nil)

      wait_until(fn ->
        Enum.all?(channels, &subscriber?(Realtime.channel_topic(&1), pid))
      end)

      announce_topic = Realtime.instance_announce_topic(instance_id)
      hand_over_ref = make_ref()

      Phoenix.PubSub.broadcast(
        Hologram.PubSub,
        announce_topic,
        {:hand_over, self(), hand_over_ref, "my-session", nil}
      )

      assert_receive {:handed_over, ^hand_over_ref, _handed_over}, 1_000

      for message <- [{:drop_channel, {:room, 1}}, {:drop_sub_receipts, [{{:room, 2}, "chat"}]}] do
        Phoenix.PubSub.broadcast(Hologram.PubSub, announce_topic, message)
      end

      for {:room, number} = channel <- channels do
        message = {:broadcast_action, channel, :my_action, %{}, [{:broadcast, "my-id-#{number}"}]}
        Phoenix.PubSub.broadcast(Hologram.PubSub, Realtime.channel_topic(channel), message)
      end

      assert_receive {:resp_body, resp_body}, 3_000
      refute resp_body =~ "my-id-1"
      refute resp_body =~ "my-id-2"
      assert resp_body =~ "my-id-3"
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

    test "ends without an error when its test ended before it started" do
      ended =
        open_leased_stream(conn_with_instance_id(), fn instance, pid ->
          Store.end_lease(instance)
          send(pid, :go)
        end)

      assert_refused_ended(ended)
    end

    test "ends without an error when its test ends while it waits for its handshake" do
      {conn, stash} = unstashed_conn()

      ended =
        open_leased_stream(conn, fn instance, pid ->
          send(pid, :go)
          wait_until_handshake_awaited()
          Store.end_lease(instance)
          stash.()
        end)

      assert_refused_ended(ended)
    end

    test "ends without an error when its test ends before it joins the announce topics" do
      Application.put_env(:hologram, :__sse_test_seams_enabled__, true)
      on_exit(fn -> Application.delete_env(:hologram, :__sse_test_seams_enabled__) end)

      # Logged in, as the topic of a user is the one that names the database instance.
      conn =
        %{hologram_user_id: "my-user"}
        |> conn_with_instance_id()
        |> Plug.Test.put_req_cookie(subscribe_delay_cookie(), "2000")

      ended =
        open_leased_stream(conn, fn instance, pid ->
          send(pid, :go)

          # Listened to right before the delay.
          wait_until(fn -> live_reload_subscriber?(pid) end)
          Store.end_lease(instance)
        end)

      assert_refused_ended(ended)
    end

    test "ends without an error when its test ends before its sync starts" do
      put_synced_model()

      query =
        "&data_model_digest=#{History.client_digest()}&page=MyApp.BoardPage" <>
          "&protocol_version=#{Frame.protocol_version()}"

      conn = conn_with_instance_id(%{}, query)
      registry_pid = Process.whereis(SubscriptionRegistry)
      :sys.suspend(registry_pid)

      ended =
        open_leased_stream(conn, fn instance, pid ->
          send(pid, :go)
          wait_until_asked(registry_pid)
          Store.end_lease(instance)
          :sys.resume(registry_pid)
        end)

      assert %{log: "", reason: :normal, result: %{halted: false, status: 200}} = ended

      # A sync session would have started with the rules or a resync.
      assert ended.result.resp_body == ""
    end

    test "starts no sync session when its test ends during the reads its sync starts with" do
      put_synced_model()

      query =
        "&data_model_digest=#{History.client_digest()}&page=MyApp.BoardPage" <>
          "&protocol_version=#{Frame.protocol_version()}"

      ended =
        open_leased_stream(conn_with_instance_id(%{}, query), fn instance, pid ->
          # Read by the start of the sync, past the look at the lease that comes before it.
          stub(QueryCacheMock, :persistent_term_key, fn ->
            Store.put_ending(instance)

            QueryCacheStub.persistent_term_key()
          end)

          send(pid, :go)
        end)

      assert %{log: "", reason: :normal, result: %{status: 200}} = ended
      assert ended.result.resp_body == ""
    end

    test "ends before the messages it got while opening when its test ends as its sync starts" do
      put_synced_model()

      query =
        "&data_model_digest=#{History.client_digest()}&page=MyApp.BoardPage" <>
          "&protocol_version=#{Frame.protocol_version()}"

      ended =
        open_leased_stream(conn_with_instance_id(%{}, query), fn instance, pid ->
          # Read by the start of the sync, past the look at the lease that comes before it.
          stub(QueryCacheMock, :persistent_term_key, fn ->
            Store.end_lease(instance)

            QueryCacheStub.persistent_term_key()
          end)

          # Handling it needs the database instance.
          send(pid, {:add_subscription, :my_channel, "my-component"})
          send(pid, :go)
        end)

      assert %{log: "", reason: :normal, result: %{status: 200}} = ended
      assert ended.result.resp_body == ""
    end

    test "ends without an error when its opening fails while its test's lease is ending" do
      registry_pid = Process.whereis(SubscriptionRegistry)
      :sys.suspend(registry_pid)

      ended =
        open_leased_stream(conn_with_instance_id(), fn instance, pid ->
          send(pid, :go)
          wait_until_asked(registry_pid)
          Store.put_ending(instance)
          Process.exit(registry_pid, :kill)
        end)

      assert_refused_ended(ended)
    end

    test "fails when its opening fails while its test goes on" do
      registry_pid = Process.whereis(SubscriptionRegistry)
      :sys.suspend(registry_pid)

      ended =
        open_leased_stream(conn_with_instance_id(), fn _instance, pid ->
          send(pid, :go)
          wait_until_asked(registry_pid)
          Process.exit(registry_pid, :kill)
        end)

      assert {:killed, {GenServer, :call, [SubscriptionRegistry | _args]}} = ended.reason
      assert ended.result == nil
    end

    test "is told when the lease of its database ends while it still waits for its handshake" do
      {conn, stash} = unstashed_conn()

      ended =
        open_leased_stream(conn, fn instance, pid ->
          send(pid, :go)
          wait_until_handshake_awaited()

          assert subscriber?(Realtime.streams_topic(instance), pid)

          Realtime.close_streams(instance)
          stash.()
        end)

      assert %{log: "", reason: :normal, result: %{status: 200}} = ended
    end

    test "isn't told when the lease of its database ends once it was rejected" do
      start_supervised!(Store)
      instance = Instance.new("my_db")
      Instance.put_current(instance)

      {conn, _stash} = unstashed_conn()

      assert %{status: 400} = stream(conn, server_wait_ms: 10)
      refute subscriber?(Realtime.streams_topic(instance), self())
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
  end
end
