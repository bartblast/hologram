defmodule Hologram.Realtime.SSE.IdentityUserRowTest do
  use Hologram.Test.FixtureDatabaseCase, async: false

  import Hologram.Realtime.SSE
  import Hologram.Test.Stubs
  import Mox, only: [stub: 3]

  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.DB.Oplog
  alias Hologram.Entity.Model
  alias Hologram.Realtime.SubscriptionRegistry
  alias Hologram.Sync.FinalSeq
  alias Hologram.Sync.Frame
  alias Hologram.Sync.Inverses
  alias Hologram.Test.Fixtures.Entity.Module14

  use_module_stub :query_cache

  @sync_tokens_digest "0123456789abcdef0123456789abcdef"
  @other_sync_tokens_digest "fedcba9876543210fedcba9876543210"

  setup do
    wait_for_process_cleanup(Hologram.PubSub)
    start_supervised!({Phoenix.PubSub, name: Hologram.PubSub})

    wait_for_process_cleanup(SubscriptionRegistry)
    start_supervised!(SubscriptionRegistry)

    setup_query_cache(QueryCacheStub, false)

    :persistent_term.put(QueryCacheStub.persistent_term_key(), %{
      lazy_types: [],
      permission_checking?: false,
      synced_types: []
    })

    :ok
  end

  # Runs the function in a process of its own, which no sandbox keeps from the published pair.
  defp await_in_task(fun) do
    fun
    |> Task.async()
    |> Task.await()
  end

  defp identity_payload(conn) do
    "event: sync_identity\nid: " <> rest = conn.resp_body
    [_match, data] = Regex.run(~r/\A\d+\ndata: (.*)\n\n\z/, rest)

    Jason.decode!(data)
  end

  defp prepared_conn(path \\ "/") do
    :get
    |> Plug.Test.conn(path)
    |> prepare()
    |> Plug.Conn.fetch_query_params()
  end

  # The user entity of the fixtures declares no inverse of a to-many, so one of its attributes is
  # taken for one.
  defp stub_user_inverse do
    on_exit(&Inverses.reset_cache/0)

    :persistent_term.put({Inverses, nil}, %{
      "Hologram.Test.Fixtures.Entity.Module14" => %{email: ["MyApp.Team", "members"]}
    })
  end

  # The tab holds the new user's row before its stream fills it, as a page's first render does.
  test "tells the client the new user's row with who its session is now" do
    user =
      %{email: "sse_identity_1@example.com", password_hash: "hash_7qLr"}
      |> Module14.new()
      |> DB.create!()

    send(self(), {:identity_changed, "session-1", user.id, "1.tag"})

    {:cont, updated_conn, _session_id, _user_id, nil} =
      process_message(prepared_conn(), "session-1", nil)

    assert %{
             "user_row" => %{"put_entity" => %{"Hologram.Test.Fixtures.Entity.Module14" => [row]}}
           } =
             identity_payload(updated_conn)

    assert row["id"] == user.id
    assert row["email"] == "sse_identity_1@example.com"
    refute updated_conn.resp_body =~ "inverses"
    refute Map.has_key?(row, "password_hash")
  end

  test "tells the row to a tab of the current model" do
    user =
      %{email: "sse_identity_2@example.com", password_hash: "hash_8mPw"}
      |> Module14.new()
      |> DB.create!()

    send(self(), {:identity_changed, "session-1", user.id, "1.tag"})

    {:cont, updated_conn, _session_id, _user_id, nil} =
      "/?data_model_digest=#{Model.digest()}&page=MyApp.BoardPage&protocol_version=#{Frame.protocol_version()}"
      |> prepared_conn()
      |> process_message("session-1", nil)

    assert %{
             "user_row" => %{"put_entity" => %{"Hologram.Test.Fixtures.Entity.Module14" => [row]}}
           } =
             identity_payload(updated_conn)

    assert row["id"] == user.id
  end

  test "names the digest of the sync tokens the row's numbers were taken under" do
    user =
      %{email: "sse_identity_4@example.com", password_hash: "hash_4rTz"}
      |> Module14.new()
      |> DB.create!()

    send(self(), {:identity_changed, "session-1", user.id, "1.tag"})

    {:cont, updated_conn, _session_id, _user_id, nil} =
      FinalSeq.with_pinned(4_216, @sync_tokens_digest, fn ->
        process_message(prepared_conn(), "session-1", nil)
      end)

    assert identity_payload(updated_conn)["sync_tokens_digest"] == @sync_tokens_digest
  end

  test "says what the inverse sets the row states reverse" do
    stub_user_inverse()

    user =
      %{email: "sse_identity_6@example.com", password_hash: "hash_6tVb"}
      |> Module14.new()
      |> DB.create!()

    send(self(), {:identity_changed, "session-1", user.id, "1.tag"})

    {:cont, updated_conn, _session_id, _user_id, nil} =
      process_message(prepared_conn(), "session-1", nil)

    assert identity_payload(updated_conn)["inverses"] == %{
             "Hologram.Test.Fixtures.Entity.Module14" => %{"email" => ["MyApp.Team", "members"]}
           }
  end

  # The dispatcher can find the log replaced while the row is read.
  test "reads the row and the digest of the sync tokens under one published pair" do
    # The cell is put back whole, so the run it names and the count it was vouched at stay too.
    published_before = :persistent_term.get({FinalSeq, :published}, nil)

    on_exit(fn ->
      if published_before do
        :persistent_term.put({FinalSeq, :published}, published_before)
      else
        :persistent_term.erase({FinalSeq, :published})
      end
    end)

    user =
      %{email: "sse_identity_5@example.com", password_hash: "hash_5sUa"}
      |> Module14.new()
      |> DB.create!()

    # Vouched for under the server's run, as the dispatcher's round does.
    {:ok, %{rows: [[run]]}} = Connection.query(Oplog.run_statement(), [])
    FinalSeq.publish(FinalSeq.all_final(), @sync_tokens_digest, run)
    FinalSeq.vouch(run, FinalSeq.doubts())

    # The read asks for it before its query binds the limit.
    stub(QueryCacheMock, :persistent_term_key, fn ->
      FinalSeq.publish(0, @other_sync_tokens_digest, nil)

      QueryCacheStub.persistent_term_key()
    end)

    test_pid = self()

    read = fn ->
      :ok = DBConnection.Ownership.ownership_allow(DB.pool_name(), test_pid, self(), [])
      send(self(), {:identity_changed, "session-1", user.id, "1.tag"})

      process_message(prepared_conn(), "session-1", nil)
    end

    {:cont, updated_conn, _session_id, _user_id, nil} = await_in_task(read)

    assert FinalSeq.published() == 0

    assert %{
             "sync_tokens_digest" => @sync_tokens_digest,
             "user_row" => %{"put_entity" => %{"Hologram.Test.Fixtures.Entity.Module14" => [row]}}
           } =
             identity_payload(updated_conn)

    assert row["server_created_seq"] == DB.read(Module14, user.id).server_created_seq
  end

  # Its bundle names the user entity by its old name, which only its sync translates to.
  test "names no row or digest of the sync tokens to a tab of another model" do
    user =
      %{email: "sse_identity_3@example.com", password_hash: "hash_9nQx"}
      |> Module14.new()
      |> DB.create!()

    send(self(), {:identity_changed, "session-1", user.id, "1.tag"})

    {:cont, updated_conn, _session_id, _user_id, nil} =
      FinalSeq.with_pinned(4_216, @sync_tokens_digest, fn ->
        "/?data_model_digest=a3f9c2&page=MyApp.BoardPage&protocol_version=#{Frame.protocol_version()}"
        |> prepared_conn()
        |> process_message("session-1", nil)
      end)

    payload = identity_payload(updated_conn)

    assert Map.fetch!(payload, "sync_tokens_digest") == nil
    refute Map.has_key?(payload, "user_row")
  end

  test "names no row or digest of the sync tokens when the session's user has none" do
    send(self(), {:identity_changed, "session-1", Hologram.Entity.generate_id(), "1.tag"})

    {:cont, updated_conn, _session_id, _user_id, nil} =
      FinalSeq.with_pinned(4_216, @sync_tokens_digest, fn ->
        process_message(prepared_conn(), "session-1", nil)
      end)

    payload = identity_payload(updated_conn)

    assert Map.fetch!(payload, "sync_tokens_digest") == nil
    refute Map.has_key?(payload, "user_row")
  end
end
