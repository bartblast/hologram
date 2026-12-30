defmodule Hologram.ControllerWriteTest do
  # async: false - the subscription registry and the realtime processes are node-global, and the
  # instance cross-check reads the registry.
  use Hologram.Test.FixtureDatabaseCase, async: false

  import ExUnit.CaptureLog
  import Hologram.Controller

  alias Hologram.Auth
  alias Hologram.DB
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.EntityOperations
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.LiveReload
  alias Hologram.Realtime.InstanceToken
  alias Hologram.Realtime.SubscriptionRegistry
  alias Hologram.Realtime.Tombstone
  alias Hologram.Runtime.CSRFProtection
  alias Hologram.Runtime.ReplicaIdentity
  alias Hologram.Runtime.Serializer
  alias Hologram.Runtime.Session
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Entity.Module19
  alias Hologram.Test.Fixtures.Entity.Module20
  alias Hologram.Test.Fixtures.WriteBatch.Module1, as: WriteBatchModule1
  alias Hologram.Test.Fixtures.WriteBatch.Module2, as: WriteBatchModule2
  alias Hologram.WriteBatch.Body, as: WriteBatchBody

  defmodule LiveReloadStub do
    use GenServer

    @impl GenServer
    def init(test_pid), do: {:ok, test_pid}

    @impl GenServer
    def handle_call(:await_model, _from, test_pid) do
      send(test_pid, :model_awaited)

      {:reply, :ok, test_pid}
    end
  end

  defmodule StalledAdapter do
    @spec read_req_body(any, keyword) :: {:more, binary, any}
    def read_req_body(state, _opts) do
      send(self(), :body_read)

      {:more, "{", state}
    end

    @spec send_resp(any, Plug.Conn.status(), Plug.Conn.headers(), iodata) :: {:ok, iodata, any}
    def send_resp(state, _status, _headers, body), do: {:ok, body, state}
  end

  @unmasked_csrf_token CSRFProtection.generate_unmasked_token()
  @masked_csrf_token CSRFProtection.get_masked_token(@unmasked_csrf_token)

  @hologram_session_id "test-session-id"
  @instance_id "test-instance-id"

  @anonymous_session %{
    CSRFProtection.session_key() => @unmasked_csrf_token,
    hologram_session_id: @hologram_session_id
  }

  setup do
    wait_for_process_cleanup(SubscriptionRegistry)
    start_supervised!(SubscriptionRegistry)

    wait_for_process_cleanup(Hologram.PubSub)
    start_supervised!({Phoenix.PubSub, name: Hologram.PubSub})

    wait_for_process_cleanup(Tombstone)
    start_supervised!({Tombstone, boot_sync_timeout_ms: 0})

    :ok
  end

  # An update WriteBatch.Module1 grants its author - refused with :entity_not_found while the row
  # it names is absent, and landing once it exists.
  # Stamped a minute ahead - inside the clock allowance - so the update is newer than a row created
  # within that minute after it is built, and an evaluation of it lands rather than losing the merge.
  defp authored_write(id) do
    %{
      "op" => "update",
      "entity_type" => inspect(WriteBatchModule1),
      "entity_id" => id,
      "new_data" => %{"priority" => 9},
      "stamp" => (System.os_time(:millisecond) + 60_000) * 1000
    }
  end

  defp compressed_cookie_value do
    encoded =
      "a"
      |> String.duplicate(1_000)
      |> :erlang.term_to_binary(compressed: 9)
      |> Base.encode64(padding: false)

    "%H" <> encoded
  end

  defp create_counter(count) do
    %{count: count}
    |> Module20.new()
    |> DB.create!()
  end

  defp create_user(email) do
    %{email: email}
    |> Module14.new()
    |> DB.create!()
  end

  defp envelope(writes, opts \\ []) do
    replica_id = Keyword.get(opts, :replica_id, UUID.uuid4())

    replica_token =
      Keyword.get(
        opts,
        :replica_token,
        ReplicaIdentity.issue(replica_id, @hologram_session_id, nil)
      )

    raw = %{
      "batch_id" => Entity.generate_id(),
      "data_model_digest" => Keyword.get(opts, :data_model_digest, Model.digest()),
      "instance_id" => @instance_id,
      "instance_token" => InstanceToken.issue(@instance_id),
      "replica_id" => replica_id,
      "seq" => 1,
      "writes" => writes
    }

    # A nil token means the batch carries none at all, which is what a client that was never given
    # an identity would send - not a batch carrying the key with nothing in it.
    if replica_token, do: Map.put(raw, "replica_token", replica_token), else: raw
  end

  defp move_write(counter) do
    %{
      "op" => "update",
      "entity_type" => inspect(Module20),
      "entity_id" => counter.id,
      "attribute_ops" => %{"count" => %{"increment" => 1}},
      "stamp" => System.os_time(:microsecond)
    }
  end

  # Scoped to the batch by its own replica rather than reading the whole table: the oplog is
  # shared, and what this file asks about is the effects of ONE batch.
  defp oplog_actor_ids(replica_id) do
    statement = """
    SELECT "actor_id"
    FROM "hologram_system"."oplog"
    WHERE "replica_id" = $1
    ORDER BY "seq"
    """

    {:ok, %Postgrex.Result{rows: rows}} =
      Connection.query(statement, [Codec.encode(replica_id, :uuid)])

    Enum.map(rows, fn [actor_id] -> Codec.decode(actor_id, :id) end)
  end

  # Names the session's user unless the batch says otherwise, as a tab serving that user does.
  defp post_batch(raw, session \\ @anonymous_session, opts \\ []) do
    raw
    |> Map.put_new("actor_key", Auth.actor_key(session[:hologram_user_id]))
    |> Jason.encode!()
    |> post_body(session, opts)
  end

  defp post_body(body, session \\ @anonymous_session, opts \\ []) do
    :post
    |> Plug.Test.conn("/hologram/write", body)
    |> Plug.Test.init_test_session(session)
    |> put_csrf_header(Keyword.get(opts, :csrf_token, @masked_csrf_token))
    |> put_seal_header(Keyword.get(opts, :seal))
    |> handle_write_request()
  end

  # Posts a batch whose CSRF token is for another session than the one it comes with.
  defp post_refused_batch(session, seal) do
    {another_masked_token, _another_unmasked_token} = CSRFProtection.generate_tokens()

    {conn, _log} =
      with_log(fn ->
        [public_write(Entity.generate_id())]
        |> envelope()
        |> post_batch(session, csrf_token: another_masked_token, seal: seal)
      end)

    conn
  end

  defp identity_tag_of(session) do
    :post
    |> Plug.Test.conn("/hologram/write", "")
    |> Plug.Test.init_test_session(session)
    |> Session.identity_tag()
  end

  defp public_write(id, opts \\ []) do
    %{
      "op" => "create",
      "entity_type" => inspect(WriteBatchModule2),
      "entity_id" => id,
      "new_data" => %{"public" => true},
      "stamp" => Keyword.get(opts, :stamp, System.os_time(:microsecond))
    }
  end

  defp put_csrf_header(conn, nil), do: conn

  defp put_csrf_header(conn, token), do: Plug.Conn.put_req_header(conn, "x-csrf-token", token)

  defp put_seal_header(conn, nil), do: conn

  defp put_seal_header(conn, seal) do
    Plug.Conn.put_req_header(conn, "x-hologram-user-seal", seal)
  end

  defp seal_of(session) do
    :post
    |> Plug.Test.conn("/hologram/write", "")
    |> Plug.Test.init_test_session(session)
    |> Session.seal_user()
  end

  defp session_of(user_id), do: Map.put(@anonymous_session, :hologram_user_id, user_id)

  # The batch as a browser sends it again after a 403: the same batch under the pair it was handed.
  defp under_new_pair(raw, session_id, user_id) do
    replica_id = UUID.uuid4()

    %{
      raw
      | "replica_id" => replica_id,
        "replica_token" => ReplicaIdentity.issue(replica_id, session_id, user_id)
    }
  end

  describe "handle_write_request/1" do
    test "applies a batch and answers confirmed" do
      id = Entity.generate_id()

      conn = post_batch(envelope([public_write(id)]))

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 200

      assert Jason.decode!(conn.resp_body) == %{
               "status" => "confirmed",
               "overridden_values" => %{},
               "replacement_values" => %{}
             }

      assert EntityOperations.get(WriteBatchModule2, id) != nil
    end

    test "leaves out a cookie holding a compressed term" do
      id = Entity.generate_id()

      body =
        [public_write(id)]
        |> envelope()
        |> Map.put("actor_key", Auth.actor_key(nil))
        |> Jason.encode!()

      {conn, log} =
        with_log(fn ->
          :post
          |> Plug.Test.conn("/hologram/write", body)
          |> Plug.Test.init_test_session(@anonymous_session)
          |> Plug.Conn.put_req_header("cookie", "my_cookie_name=#{compressed_cookie_value()}")
          |> put_csrf_header(@masked_csrf_token)
          |> handle_write_request()
        end)

      assert conn.status == 200
      assert EntityOperations.get(WriteBatchModule2, id) != nil
      assert log =~ ~s(cookie "my_cookie_name" was left out)
    end

    test "names the identity on a batch it applies" do
      conn = post_batch(envelope([public_write(Entity.generate_id())]))

      assert conn.status == 200

      assert Plug.Conn.get_resp_header(conn, "hologram-identity-tag") == [
               identity_tag_of(@anonymous_session)
             ]
    end

    # A tab that only saves learns here that its stream serves the previous user.
    test "names the identity on a conflict" do
      user = create_user("conflict-tag@example.com")

      :ok = SubscriptionRegistry.register_connection(@instance_id, self())
      :ok = SubscriptionRegistry.update_identity(@instance_id, self(), @hologram_session_id, nil)

      conn = post_batch(envelope([public_write(Entity.generate_id())]), session_of(user.id))

      assert conn.status == 409

      assert Plug.Conn.get_resp_header(conn, "hologram-identity-tag") == [
               identity_tag_of(session_of(user.id))
             ]
    end

    # The token went with the session, and the session the reply leaves is a new one.
    test "names the identity minted for a browser that lost its session" do
      conn = post_batch(envelope([public_write(Entity.generate_id())]), %{})

      assert conn.status == 403

      assert [tag] = Plug.Conn.get_resp_header(conn, "hologram-identity-tag")
      assert tag == Session.identity_tag(conn)
      refute String.starts_with?(tag, "none.")
    end

    # A 403 here would make the client replace its pair, which isn't what's wrong.
    test "answers a conflict without the token of the instance and applies nothing" do
      for token <- [nil, "", @instance_id, InstanceToken.issue("other-instance-id")] do
        replica_id = UUID.uuid4()

        raw =
          [public_write(Entity.generate_id())]
          |> envelope(replica_id: replica_id)
          |> Map.put("instance_token", token)

        {conn, log} = with_log(fn -> post_batch(raw) end)

        assert conn.halted == true
        assert conn.status == 409
        assert log =~ "write request instance token check failed"
        assert oplog_actor_ids(replica_id) == []
      end
    end

    test "applies the batch under the session's user" do
      user = create_user("publisher@example.com")
      replica_id = UUID.uuid4()

      raw = envelope([public_write(Entity.generate_id())], replica_id: replica_id)

      conn = post_batch(raw, session_of(user.id))

      assert conn.status == 200

      assert oplog_actor_ids(replica_id) == [user.id]
    end

    test "applies a signed-in user's batch under an identity minted before they signed in" do
      user = create_user("signed-in-later@example.com")
      id = Entity.generate_id()
      replica_id = UUID.uuid4()

      # Bound to the session, as an anonymous visitor's identity is. Signing in does not rotate the
      # session id, so the statement keeps working in that session afterwards.
      raw =
        envelope([public_write(id)],
          replica_id: replica_id,
          replica_token: ReplicaIdentity.issue(replica_id, @hologram_session_id, nil)
        )

      conn = post_batch(raw, session_of(user.id))

      assert conn.status == 200

      assert Jason.decode!(conn.resp_body) == %{
               "status" => "confirmed",
               "overridden_values" => %{},
               "replacement_values" => %{}
             }

      assert EntityOperations.get(WriteBatchModule2, id) != nil
    end

    # A visitor's token keeps verifying after they sign in, so a tab that hasn't heard of the login
    # could otherwise get the visitor's write saved as the user's.
    test "leaves a visitor's batch unapplied once the session has signed in" do
      user = create_user("signed-in-meanwhile@example.com")
      id = Entity.generate_id()

      raw =
        [public_write(id)]
        |> envelope()
        |> Map.put("actor_key", nil)

      conn = post_batch(raw, session_of(user.id))

      assert conn.halted == true
      assert conn.status == 409
      assert conn.resp_body == "Conflict"

      assert EntityOperations.get(WriteBatchModule2, id) == nil
    end

    test "leaves a user's batch unapplied once the session has signed out" do
      id = Entity.generate_id()

      raw =
        [public_write(id)]
        |> envelope()
        |> Map.put("actor_key", Auth.actor_key(7))

      conn = post_batch(raw)

      assert conn.status == 409

      assert EntityOperations.get(WriteBatchModule2, id) == nil
    end

    # Before the token: a refused token makes the client replace a pair that's fine.
    test "answers a batch of another user with a conflict even when its token is theirs" do
      user = create_user("next-user@example.com")
      id = Entity.generate_id()
      replica_id = UUID.uuid4()

      raw =
        [public_write(id)]
        |> envelope(
          replica_id: replica_id,
          replica_token: ReplicaIdentity.issue(replica_id, @hologram_session_id, "previous-user")
        )
        |> Map.put("actor_key", Auth.actor_key("previous-user"))

      conn = post_batch(raw, session_of(user.id))

      assert conn.status == 409

      assert EntityOperations.get(WriteBatchModule2, id) == nil
    end

    test "answers a refused batch with the write and the reason" do
      write = %{
        "op" => "create",
        "entity_type" => inspect(Module19),
        "entity_id" => Entity.generate_id(),
        "new_data" => %{"code" => "c"},
        "stamp" => System.os_time(:microsecond)
      }

      conn = post_batch(envelope([write]))

      assert conn.status == 200

      assert Jason.decode!(conn.resp_body) == %{
               "status" => "rejected",
               "rejection_write_index" => 0,
               "rejection_reason" => Serializer.serialize!(%{slug: [:required]})
             }
    end

    test "answers a refused batch posted again with what its first arrival got" do
      user = create_user("resender@example.com")
      replica_id = UUID.uuid4()
      id = Entity.generate_id()
      raw = envelope([authored_write(id)], replica_id: replica_id)

      first = post_batch(raw, session_of(user.id))

      # The world changes between the two posts - a second evaluation would find the row and land
      # the update - so an answer that still refuses is one the record replayed.
      %{id: id, author_id: user.id, priority: 5}
      |> WriteBatchModule1.new()
      |> DB.create!()

      second = post_batch(raw, session_of(user.id))

      assert first.status == 200
      assert second.status == 200

      # The bytes, not the decoded map: a replay that re-encoded the reason could spell it
      # differently and still decode equal.
      assert second.resp_body == first.resp_body

      # Refused for the missing row, not for its clock - a clock refusal is never recorded, and two
      # of them would answer alike with no replay at all.
      assert Jason.decode!(first.resp_body) == %{
               "status" => "rejected",
               "rejection_write_index" => 0,
               "rejection_reason" => Serializer.serialize!(:entity_not_found)
             }

      assert EntityOperations.get(WriteBatchModule1, id).priority == 5
    end

    test "answers a signed-in user's batch from its record once the signing key has changed" do
      user = create_user("key-changed@example.com")
      row = create_counter(10)
      session = session_of(user.id)
      replica_id = UUID.uuid4()
      raw = envelope([move_write(row)], replica_id: replica_id)

      first = post_batch(raw, session)

      # What a stored token reads as after the key changes: genuine once, signed with another key.
      stale_token =
        "z"
        |> String.duplicate(64)
        |> Phoenix.Token.sign("hologram replica identity", {replica_id, {:user, user.id}})

      refused = post_batch(%{raw | "replica_token" => stale_token}, session)
      resent = post_batch(under_new_pair(raw, @hologram_session_id, user.id), session)

      assert first.status == 200
      assert refused.status == 403
      assert resent.status == 200

      first_answer = Jason.decode!(first.resp_body)

      assert Jason.decode!(resent.resp_body) == Map.put(first_answer, "other_replica", true)

      assert EntityOperations.get(Module20, row.id).count == 11
    end

    test "answers a visitor's batch from its record once their session is gone" do
      row = create_counter(10)
      raw = envelope([move_write(row)])
      new_session = %{@anonymous_session | hologram_session_id: "new-session-id"}

      first = post_batch(raw)
      refused = post_batch(raw, new_session)
      resent = post_batch(under_new_pair(raw, "new-session-id", nil), new_session)

      assert first.status == 200
      assert refused.status == 403
      assert resent.status == 200

      first_answer = Jason.decode!(first.resp_body)

      assert Jason.decode!(resent.resp_body) == Map.put(first_answer, "other_replica", true)

      assert EntityOperations.get(Module20, row.id).count == 11
    end

    test "answers a batch built against a model the history can't place with no write" do
      raw =
        envelope([public_write(Entity.generate_id())],
          data_model_digest: "fedcba9876543210fedcba9876543210"
        )

      conn = post_batch(raw)

      assert conn.status == 200

      assert Jason.decode!(conn.resp_body) == %{
               "status" => "rejected",
               "rejection_write_index" => nil,
               "rejection_reason" => Serializer.serialize!(:unknown_data_model)
             }
    end

    test "answers a malformed batch as a bad request" do
      conn = post_batch(%{envelope([]) | "writes" => "nope"})

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 400
      assert conn.resp_body == "writes must be a list"
    end

    test "answers a batch whose data model digest is malformed as a bad request" do
      conn = post_batch(envelope([], data_model_digest: "other"))

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 400
      assert conn.resp_body == "data_model_digest must be 32 lowercase hex characters"
    end

    test "answers a body that is no JSON object as a bad request" do
      conn = post_body("[1]")

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 400
      assert conn.resp_body == "body must be a JSON object"
    end

    test "answers a body over the limit as too large, naming the identity" do
      conn = post_body(String.duplicate("a", Hologram.max_write_batch_size() + 100_000))

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 413
      assert conn.resp_body == "Content Too Large"

      assert Plug.Conn.get_resp_header(conn, "hologram-identity-tag") == [
               identity_tag_of(@anonymous_session)
             ]
    end

    test "names the server's batch limit on a body over it" do
      conn = post_body(String.duplicate("a", Hologram.max_write_batch_size() + 100_000))

      assert Plug.Conn.get_resp_header(conn, "hologram-write-batch-limit") == [
               Integer.to_string(Hologram.max_write_batch_size())
             ]

      assert Plug.Conn.get_resp_header(conn, "hologram-write-batch-memory-limit") == []
    end

    test "answers a body that takes too much memory to decode as too large, naming the memory limit" do
      body = ~s({"writes":[) <> String.duplicate("{},", 2_600_000) <> "{}]}"
      assert byte_size(body) < Hologram.max_write_batch_size()

      conn = post_body(body)

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 413
      assert conn.resp_body == "Content Too Large"
      assert Plug.Conn.get_resp_header(conn, "hologram-write-batch-limit") == []

      assert Plug.Conn.get_resp_header(conn, "hologram-write-batch-memory-limit") == [
               "128000000"
             ]
    end

    test "names the memory limit that a raised batch limit gives" do
      put_app_env(:sync, max_write_batch_size: 8_100_000)

      conn = post_body(~s({"writes":[) <> String.duplicate("{},", 2_600_000) <> "{}]}")

      assert Plug.Conn.get_resp_header(conn, "hologram-write-batch-memory-limit") == [
               "129600000"
             ]
    end

    test "names no limit on a body that is no JSON object" do
      conn = post_body("[1]")

      assert Plug.Conn.get_resp_header(conn, "hologram-write-batch-limit") == []
      assert Plug.Conn.get_resp_header(conn, "hologram-write-batch-memory-limit") == []
    end

    test "answers a body that stopped arriving as a timeout" do
      conn =
        :post
        |> Plug.Test.conn("/hologram/write", "")
        |> Plug.Test.init_test_session(@anonymous_session)
        |> put_csrf_header(@masked_csrf_token)
        |> Map.put(:adapter, {StalledAdapter, nil})
        |> handle_write_request()

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 408
      assert conn.resp_body == "Request Timeout"
    end

    # The upload can take minutes, and the session may change meanwhile.
    test "reads the body before it fetches the session" do
      test_pid = self()

      fetch_session = fn conn ->
        send(test_pid, :session_fetched)

        conn
      end

      :post
      |> Plug.Test.conn("/hologram/write", "")
      |> Plug.Test.init_test_session(@anonymous_session)
      |> put_csrf_header(@masked_csrf_token)
      |> Plug.Conn.put_private(:plug_session_fetch, fetch_session)
      |> Map.put(:adapter, {StalledAdapter, nil})
      |> handle_write_request()

      assert {:messages, [:body_read, :session_fetched | _rest]} = Process.info(self(), :messages)
    end

    # A save can hold the model during the upload, and the session may change during the wait.
    test "waits on the data model in dev after it reads the body and before it fetches the session" do
      System.put_env("HOLOGRAM_ENV", "dev")
      on_exit(fn -> System.delete_env("HOLOGRAM_ENV") end)

      start_supervised!(%{
        id: LiveReloadStub,
        start: {GenServer, :start_link, [LiveReloadStub, self(), [name: LiveReload]]}
      })

      test_pid = self()

      fetch_session = fn conn ->
        send(test_pid, :session_fetched)

        conn
      end

      :post
      |> Plug.Test.conn("/hologram/write", "")
      |> Plug.Test.init_test_session(@anonymous_session)
      |> put_csrf_header(@masked_csrf_token)
      |> Plug.Conn.put_private(:plug_session_fetch, fetch_session)
      |> Map.put(:adapter, {StalledAdapter, nil})
      |> handle_write_request()

      assert {:messages, [:body_read, :model_awaited, :session_fetched | _rest]} =
               Process.info(self(), :messages)
    end

    test "refuses a body over the limit with no CSRF token as forbidden" do
      conn =
        "a"
        |> String.duplicate(Hologram.max_write_batch_size() + 100_000)
        |> post_body(@anonymous_session, csrf_token: nil)

      assert conn.halted == true
      assert conn.state == :sent
      assert conn.status == 403
      assert conn.resp_body == "Forbidden"
    end

    test "decodes no body without a valid CSRF token" do
      # Only the calls of a loaded module are counted.
      Code.ensure_loaded!(WriteBatchBody)

      body =
        [public_write(Entity.generate_id())]
        |> envelope()
        |> Jason.encode!()

      mfa = {WriteBatchBody, :decode, 1}

      assert count_calls(mfa, fn -> post_body(body) end) == 1

      assert count_calls(mfa, fn ->
               conn = post_body(body, @anonymous_session, csrf_token: nil)
               assert conn.status == 403
             end) == 0
    end

    test "refuses a batch with no CSRF token" do
      conn =
        post_batch(envelope([public_write(Entity.generate_id())]), @anonymous_session,
          csrf_token: nil
        )

      assert conn.halted == true
      assert conn.status == 403
      assert conn.resp_body == "Forbidden"
    end

    test "refuses a batch whose CSRF token does not match the session" do
      other_token = CSRFProtection.get_masked_token(CSRFProtection.generate_unmasked_token())

      conn =
        post_batch(envelope([public_write(Entity.generate_id())]), @anonymous_session,
          csrf_token: other_token
        )

      assert conn.halted == true
      assert conn.status == 403
      assert conn.resp_body == "Forbidden"
    end

    test "gives a CSRF rejection sealed for the current user a token that passes the next batch" do
      id = Entity.generate_id()
      refused = post_refused_batch(@anonymous_session, seal_of(@anonymous_session))

      assert refused.halted == true
      assert refused.status == 403
      assert refused.resp_body == "Forbidden"

      assert [csrf_token] = Plug.Conn.get_resp_header(refused, "hologram-csrf-token")
      assert Plug.Conn.get_resp_header(refused, "hologram-user-changed") == []

      conn =
        post_batch(envelope([public_write(id)]), Plug.Conn.get_session(refused),
          csrf_token: csrf_token
        )

      assert conn.status == 200
      assert EntityOperations.get(WriteBatchModule2, id) != nil
    end

    test "gives a CSRF rejection sealed for the current user a token when its session had none" do
      session = %{hologram_session_id: @hologram_session_id}
      conn = post_refused_batch(session, seal_of(session))

      assert [csrf_token] = Plug.Conn.get_resp_header(conn, "hologram-csrf-token")
      session_csrf_token = Plug.Conn.get_session(conn, CSRFProtection.session_key())

      assert is_binary(session_csrf_token)
      assert CSRFProtection.validate_token(session_csrf_token, csrf_token)
    end

    test "tells a CSRF rejection sealed for another user that the user changed" do
      conn = post_refused_batch(@anonymous_session, seal_of(session_of(7)))

      assert conn.status == 403
      assert Plug.Conn.get_resp_header(conn, "hologram-user-changed") == ["true"]
      assert Plug.Conn.get_resp_header(conn, "hologram-csrf-token") == []
    end

    test "gives a CSRF rejection without a valid seal neither a token nor a user change" do
      for seal <- [nil, "my_invalid_seal"] do
        conn = post_refused_batch(@anonymous_session, seal)

        assert conn.status == 403
        assert Plug.Conn.get_resp_header(conn, "hologram-csrf-token") == []
        assert Plug.Conn.get_resp_header(conn, "hologram-user-changed") == []
      end
    end

    test "gives a CSRF rejection of a batch with no session neither a token nor a user change" do
      conn = post_refused_batch(%{}, seal_of(%{}))

      assert conn.status == 403
      assert Plug.Conn.get_resp_header(conn, "hologram-csrf-token") == []
      assert Plug.Conn.get_resp_header(conn, "hologram-user-changed") == []
    end

    test "names the identity on every CSRF rejection" do
      for seal <- [
            seal_of(@anonymous_session),
            seal_of(session_of(7)),
            nil,
            "my_invalid_seal"
          ] do
        conn = post_refused_batch(@anonymous_session, seal)

        assert conn.status == 403

        assert Plug.Conn.get_resp_header(conn, "hologram-identity-tag") == [
                 identity_tag_of(@anonymous_session)
               ]
      end
    end

    test "gives a refused replica pair neither a token nor a user change" do
      raw = envelope([public_write(Entity.generate_id())], replica_token: nil)

      {conn, log} =
        with_log(fn ->
          post_batch(raw, @anonymous_session, seal: seal_of(@anonymous_session))
        end)

      assert conn.status == 403
      assert log =~ "replica identity check failed"
      assert Plug.Conn.get_resp_header(conn, "hologram-csrf-token") == []
      assert Plug.Conn.get_resp_header(conn, "hologram-user-changed") == []
    end

    test "refuses a batch from an instance the session does not own" do
      :ok = SubscriptionRegistry.register_connection(@instance_id, self())
      :ok = SubscriptionRegistry.update_identity(@instance_id, self(), "other-session-id", nil)

      conn = post_batch(envelope([public_write(Entity.generate_id())]))

      assert conn.halted == true
      assert conn.status == 403
      assert conn.resp_body == "Forbidden"
    end

    # The stream records a login when it handles the announcement. A 403 here would make the client
    # replace its pair, and a batch resent under a new pair has no record to be answered from.
    test "answers a conflict while the stream hasn't recorded a login" do
      user = create_user("login-not-recorded@example.com")
      id = Entity.generate_id()

      :ok = SubscriptionRegistry.register_connection(@instance_id, self())
      :ok = SubscriptionRegistry.update_identity(@instance_id, self(), @hologram_session_id, nil)

      conn = post_batch(envelope([public_write(id)]), session_of(user.id))

      assert conn.halted == true
      assert conn.status == 409
      assert EntityOperations.get(WriteBatchModule2, id) == nil
    end

    test "answers a conflict while the stream hasn't recorded a logout" do
      id = Entity.generate_id()

      :ok = SubscriptionRegistry.register_connection(@instance_id, self())
      :ok = SubscriptionRegistry.update_identity(@instance_id, self(), @hologram_session_id, 7)

      conn = post_batch(envelope([public_write(id)]))

      assert conn.status == 409
      assert EntityOperations.get(WriteBatchModule2, id) == nil
    end

    test "refuses a batch carrying no replica token" do
      id = Entity.generate_id()

      conn = post_batch(envelope([public_write(id)], replica_token: nil))

      assert conn.halted == true
      assert conn.status == 403
      assert conn.resp_body == "Forbidden"

      assert EntityOperations.get(WriteBatchModule2, id) == nil
    end

    test "refuses a batch whose replica token is not genuine" do
      id = Entity.generate_id()
      replica_id = UUID.uuid4()

      raw =
        envelope([public_write(id)],
          replica_id: replica_id,
          replica_token: ReplicaIdentity.issue(replica_id, @hologram_session_id, nil) <> "x"
        )

      conn = post_batch(raw)

      assert conn.halted == true
      assert conn.status == 403
      assert conn.resp_body == "Forbidden"

      assert EntityOperations.get(WriteBatchModule2, id) == nil
    end

    test "refuses a batch naming a replica its token does not vouch for" do
      id = Entity.generate_id()

      raw =
        envelope([public_write(id)],
          replica_token: ReplicaIdentity.issue(UUID.uuid4(), @hologram_session_id, nil)
        )

      conn = post_batch(raw)

      assert conn.halted == true
      assert conn.status == 403
      assert conn.resp_body == "Forbidden"

      assert EntityOperations.get(WriteBatchModule2, id) == nil
    end

    test "refuses a batch whose replica belongs to another user" do
      user = create_user("victim@example.com")
      id = Entity.generate_id()
      replica_id = UUID.uuid4()

      raw =
        envelope([public_write(id)],
          replica_id: replica_id,
          replica_token: ReplicaIdentity.issue(replica_id, "another-session", "another-user")
        )

      conn = post_batch(raw, session_of(user.id))

      assert conn.halted == true
      assert conn.status == 403
      assert conn.resp_body == "Forbidden"

      assert EntityOperations.get(WriteBatchModule2, id) == nil
    end

    test "refuses a batch whose replica belongs to another session" do
      id = Entity.generate_id()
      replica_id = UUID.uuid4()

      raw =
        envelope([public_write(id)],
          replica_id: replica_id,
          replica_token: ReplicaIdentity.issue(replica_id, "another-session", nil)
        )

      conn = post_batch(raw)

      assert conn.halted == true
      assert conn.status == 403
      assert conn.resp_body == "Forbidden"

      assert EntityOperations.get(WriteBatchModule2, id) == nil
    end
  end
end
