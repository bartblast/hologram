defmodule Hologram.ControllerCommandIdentityTest do
  # async: false - each test starts the subscription registry, Hologram.PubSub and the tombstone
  # server under their registered names, which one test on the node can hold at a time, and one
  # holds the data model, which is node-wide.
  use Hologram.Test.FixtureDatabaseCase, async: false

  import ExUnit.CaptureLog
  import Hologram.Controller
  import Hologram.Test.Stubs

  alias Hologram.Auth
  alias Hologram.DB
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Migration.History
  alias Hologram.Realtime.InstanceToken
  alias Hologram.Realtime.SubscriptionRegistry
  alias Hologram.Realtime.Tombstone
  alias Hologram.Runtime.CSRFProtection
  alias Hologram.Runtime.Session
  alias Hologram.Sync.FinalSeq
  alias Hologram.Sync.Frame
  alias Hologram.Sync.Inverses
  alias Hologram.Test.Fixtures.Controller.Module109
  alias Hologram.Test.Fixtures.Controller.Module114
  alias Hologram.Test.Fixtures.Entity.Module14

  use_module_stub :query_cache

  @sync_tokens_digest "0123456789abcdef0123456789abcdef"

  @unmasked_csrf_token CSRFProtection.generate_unmasked_token()
  @masked_csrf_token CSRFProtection.get_masked_token(@unmasked_csrf_token)

  @anonymous_session %{
    CSRFProtection.session_key() => @unmasked_csrf_token,
    hologram_session_id: "test-session-id"
  }

  setup do
    wait_for_process_cleanup(SubscriptionRegistry)
    start_supervised!(SubscriptionRegistry)

    wait_for_process_cleanup(Hologram.PubSub)
    start_supervised!({Phoenix.PubSub, name: Hologram.PubSub})

    wait_for_process_cleanup(Tombstone)
    start_supervised!({Tombstone, boot_sync_timeout_ms: 0})

    setup_query_cache(QueryCacheStub, false)

    :persistent_term.put(QueryCacheStub.persistent_term_key(), %{
      permission_checking?: false,
      synced_types: []
    })

    :ok
  end

  defp create_user(email) do
    %{email: email, password_hash: "hash_3kVn"}
    |> Module14.new()
    |> DB.create!()
  end

  defp execute_command(module \\ Module109, name, params, session, client_identity) do
    parsed_json =
      module
      |> serialize_payload(name, params, client_identity)
      |> Jason.decode!()

    :post
    |> Plug.Test.conn("/hologram/command", "")
    |> Plug.Test.init_test_session(session)
    |> Map.put(:body_params, %{"_json" => parsed_json})
    |> Plug.Conn.put_req_header("x-csrf-token", @masked_csrf_token)
    |> handle_command_request()
  end

  defp identity_tag_header(conn) do
    [identity_tag] = Plug.Conn.get_resp_header(conn, "hologram-identity-tag")

    identity_tag
  end

  defp reply(conn) do
    assert conn.status == 200

    Jason.decode!(conn.resp_body)
  end

  defp serialize_binary(binary), do: "b0#{Base.encode16(binary, case: :lower)}"

  defp serialize_payload(module, name, params, client_identity) do
    serialized_params = serialize_pairs(params)
    serialized_client_identity = serialize_pairs(client_identity)

    serialized_map_data = [
      ["ainstance_id", serialize_binary("test-instance-id")],
      [
        serialize_binary("instance_token"),
        serialize_binary(InstanceToken.issue("test-instance-id"))
      ],
      ["amodule", "a#{module}"],
      ["aname", "a#{name}"],
      ["aparams", %{"t" => "m", "d" => serialized_params}],
      ["asub_receipts", %{"t" => "l", "d" => []}],
      ["atarget", serialize_binary("my_target_1")]
    ]

    Jason.encode!([
      2,
      %{"t" => "m", "d" => serialized_map_data ++ serialized_client_identity}
    ])
  end

  defp serialize_pairs(pairs) do
    Enum.map(pairs, fn {key, value} -> ["a#{key}", serialize_value(value)] end)
  end

  defp serialize_value(value) when is_integer(value), do: "i#{value}"

  defp serialize_value(value), do: serialize_binary(value)

  defp session_of(user_id) do
    Map.put(@anonymous_session, :hologram_user_id, user_id)
  end

  # The tag a tab of the given session follows.
  defp tag_of(session) do
    :get
    |> Plug.Test.conn("/")
    |> Plug.Test.init_test_session(session)
    |> Session.identity_tag()
  end

  # The user entity of the fixtures declares no inverse of a to-many, so one of its attributes is
  # taken for one.
  defp stub_user_inverse do
    on_exit(&Inverses.reset_cache/0)

    :persistent_term.put({Inverses, nil}, %{
      "Hologram.Test.Fixtures.Entity.Module14" => %{email: ["MyApp.Team", "members"]}
    })
  end

  test "names the user a login leaves, with the user's row" do
    user = create_user("command_identity_1@example.com")

    conn =
      execute_command(:my_command_logging_in, %{user_id: user.id}, @anonymous_session, %{
        data_model_digest: Model.digest(),
        protocol_version: Frame.protocol_version(),
        identity_tag: tag_of(@anonymous_session)
      })

    assert %{
             "actorEntityId" => actor_entity_id,
             "actorKey" => actor_key,
             "identityTag" => identity_tag,
             "userRow" => %{"put_entity" => %{"Hologram.Test.Fixtures.Entity.Module14" => [row]}}
           } = reply(conn)["identity"]

    assert actor_entity_id == user.id
    assert actor_key == Auth.actor_key(user.id)
    assert identity_tag == identity_tag_header(conn)
    assert identity_tag != tag_of(@anonymous_session)

    assert row["id"] == user.id
    assert row["email"] == "command_identity_1@example.com"
    assert reply(conn)["identity"]["inverses"] == %{}
  end

  test "names the user a login as another user leaves, with that user's row alone" do
    previous_user = create_user("command_identity_11@example.com")
    user = create_user("command_identity_12@example.com")
    session = session_of(previous_user.id)

    conn =
      execute_command(:my_command_logging_in, %{user_id: user.id}, session, %{
        data_model_digest: Model.digest(),
        protocol_version: Frame.protocol_version(),
        identity_tag: tag_of(session)
      })

    assert %{
             "actorEntityId" => actor_entity_id,
             "userRow" => %{"put_entity" => %{"Hologram.Test.Fixtures.Entity.Module14" => [row]}}
           } = reply(conn)["identity"]

    assert actor_entity_id == user.id
    assert row["id"] == user.id
    refute conn.resp_body =~ "command_identity_11@example.com"
  end

  test "names the digest of the sync tokens the numbers of the user's row were taken under" do
    user = create_user("command_identity_13@example.com")

    conn =
      FinalSeq.with_pinned(4_216, @sync_tokens_digest, fn ->
        execute_command(:my_command_logging_in, %{user_id: user.id}, @anonymous_session, %{
          data_model_digest: Model.digest(),
          protocol_version: Frame.protocol_version(),
          identity_tag: tag_of(@anonymous_session)
        })
      end)

    assert %{"syncTokensDigest" => @sync_tokens_digest, "userRow" => _user_row} =
             reply(conn)["identity"]
  end

  test "says what the inverse sets the user's row states reverse" do
    stub_user_inverse()

    user = create_user("command_identity_19@example.com")

    conn =
      execute_command(:my_command_logging_in, %{user_id: user.id}, @anonymous_session, %{
        data_model_digest: Model.digest(),
        protocol_version: Frame.protocol_version(),
        identity_tag: tag_of(@anonymous_session)
      })

    assert reply(conn)["identity"]["inverses"] == %{
             "Hologram.Test.Fixtures.Entity.Module14" => %{"email" => ["MyApp.Team", "members"]}
           }
  end

  test "keeps the server-only fields out of the user's row" do
    user = create_user("command_identity_2@example.com")

    conn =
      execute_command(:my_command_logging_in, %{user_id: user.id}, @anonymous_session, %{
        data_model_digest: Model.digest(),
        protocol_version: Frame.protocol_version(),
        identity_tag: tag_of(@anonymous_session)
      })

    assert %{"userRow" => %{"put_entity" => %{"Hologram.Test.Fixtures.Entity.Module14" => [row]}}} =
             reply(conn)["identity"]

    refute Map.has_key?(row, "password_hash")
    refute conn.resp_body =~ "hash_3kVn"
  end

  test "names the user that middleware logs in when it redirects the command" do
    user = create_user("command_identity_18@example.com")

    conn =
      execute_command(Module114, :my_command, %{user_id: user.id}, @anonymous_session, %{
        data_model_digest: Model.digest(),
        protocol_version: Frame.protocol_version(),
        identity_tag: tag_of(@anonymous_session)
      })

    assert %{
             "identity" => %{
               "actorEntityId" => actor_entity_id,
               "identityTag" => identity_tag,
               "userRow" => _user_row
             },
             "redirect" => %{"to" => "https://example.com/x"}
           } = reply(conn)

    assert actor_entity_id == user.id
    assert identity_tag == identity_tag_header(conn)
  end

  test "names nobody after a logout, with no row" do
    user = create_user("command_identity_3@example.com")
    session = session_of(user.id)

    conn =
      execute_command(:my_command_logging_out, %{}, session, %{
        data_model_digest: Model.digest(),
        protocol_version: Frame.protocol_version(),
        identity_tag: tag_of(session)
      })

    assert reply(conn)["identity"] == %{
             "actorEntityId" => nil,
             "actorKey" => nil,
             "identityTag" => identity_tag_header(conn)
           }
  end

  test "names nothing to a tab that follows the identity the reply leaves" do
    user = create_user("command_identity_4@example.com")
    session = session_of(user.id)

    conn =
      execute_command(:my_command_changing_nothing, %{}, session, %{
        data_model_digest: Model.digest(),
        protocol_version: Frame.protocol_version(),
        identity_tag: tag_of(session)
      })

    reply = reply(conn)

    refute Map.has_key?(reply, "identity")
  end

  test "names the identity to a tab that missed an earlier change" do
    user = create_user("command_identity_5@example.com")

    conn =
      execute_command(:my_command_changing_nothing, %{}, session_of(user.id), %{
        data_model_digest: Model.digest(),
        protocol_version: Frame.protocol_version(),
        identity_tag: tag_of(@anonymous_session)
      })

    assert %{"identityTag" => identity_tag, "userRow" => _user_row} =
             identity = reply(conn)["identity"]

    assert identity["actorEntityId"] == user.id
    assert identity_tag == identity_tag_header(conn)
    assert identity_tag == tag_of(session_of(user.id))
  end

  test "names nothing to a tab that sends no tag" do
    user = create_user("command_identity_6@example.com")

    conn =
      execute_command(:my_command_logging_in, %{user_id: user.id}, @anonymous_session, %{
        data_model_digest: Model.digest(),
        protocol_version: Frame.protocol_version()
      })

    reply = reply(conn)

    refute Map.has_key?(reply, "identity")
  end

  # Its bundle names the user entity by its old name, which only its sync translates to.
  test "names no row to a tab of another model" do
    user = create_user("command_identity_7@example.com")

    conn =
      execute_command(:my_command_logging_in, %{user_id: user.id}, @anonymous_session, %{
        data_model_digest: "a3f9c2",
        protocol_version: Frame.protocol_version(),
        identity_tag: tag_of(@anonymous_session)
      })

    identity = reply(conn)["identity"]

    assert identity["actorEntityId"] == user.id
    refute Map.has_key?(identity, "syncTokensDigest")
    refute Map.has_key?(identity, "userRow")
  end

  # A migration that ends at the same model can still change what its rows mean, so a tab of the
  # same model built from other migration files files the row under other names.
  test "names no row to a tab of the server's data model built from other migration files" do
    on_exit(&History.reset_cache/0)

    :persistent_term.put(
      {History, :client_digest, Model.digest()},
      History.client_digest(Model.digest(), ["20260101000000000"])
    )

    user = create_user("command_identity_17@example.com")

    conn =
      execute_command(:my_command_logging_in, %{user_id: user.id}, @anonymous_session, %{
        data_model_digest: Model.digest(),
        protocol_version: Frame.protocol_version(),
        identity_tag: tag_of(@anonymous_session)
      })

    identity = reply(conn)["identity"]

    assert identity["actorEntityId"] == user.id
    refute Map.has_key?(identity, "syncTokensDigest")
    refute Map.has_key?(identity, "userRow")
  end

  # Its bundle's sync code files the row, which another protocol's can't be trusted to.
  test "names no row to a tab of another protocol version" do
    user = create_user("command_identity_14@example.com")

    conn =
      execute_command(:my_command_logging_in, %{user_id: user.id}, @anonymous_session, %{
        data_model_digest: Model.digest(),
        identity_tag: tag_of(@anonymous_session),
        protocol_version: Frame.protocol_version() + 1
      })

    identity = reply(conn)["identity"]

    assert identity["actorEntityId"] == user.id
    refute Map.has_key?(identity, "syncTokensDigest")
    refute Map.has_key?(identity, "userRow")
  end

  test "names no row to a tab that sends no protocol version" do
    user = create_user("command_identity_15@example.com")

    conn =
      execute_command(:my_command_logging_in, %{user_id: user.id}, @anonymous_session, %{
        data_model_digest: Model.digest(),
        identity_tag: tag_of(@anonymous_session)
      })

    identity = reply(conn)["identity"]

    assert identity["actorEntityId"] == user.id
    refute Map.has_key?(identity, "syncTokensDigest")
    refute Map.has_key?(identity, "userRow")
  end

  test "names no row to a tab that sends no model" do
    user = create_user("command_identity_8@example.com")

    conn =
      execute_command(:my_command_logging_in, %{user_id: user.id}, @anonymous_session, %{
        identity_tag: tag_of(@anonymous_session)
      })

    identity = reply(conn)["identity"]

    assert identity["actorEntityId"] == user.id
    refute Map.has_key?(identity, "syncTokensDigest")
    refute Map.has_key?(identity, "userRow")
  end

  test "names no row when the user has none" do
    user_id = Entity.generate_id()

    conn =
      execute_command(:my_command_logging_in, %{user_id: user_id}, @anonymous_session, %{
        data_model_digest: Model.digest(),
        protocol_version: Frame.protocol_version(),
        identity_tag: tag_of(@anonymous_session)
      })

    assert reply(conn)["identity"] == %{
             "actorEntityId" => user_id,
             "actorKey" => Auth.actor_key(user_id),
             "identityTag" => identity_tag_header(conn)
           }
  end

  test "names a user whose id is no entity id by its exact text alone" do
    conn =
      execute_command(:my_command_logging_in, %{user_id: 7}, @anonymous_session, %{
        data_model_digest: Model.digest(),
        protocol_version: Frame.protocol_version(),
        identity_tag: tag_of(@anonymous_session)
      })

    assert reply(conn)["identity"] == %{
             "actorEntityId" => nil,
             "actorKey" => "i7",
             "identityTag" => identity_tag_header(conn)
           }
  end

  test "names a user whose text id is no entity id by its exact text alone" do
    conn =
      execute_command(:my_command_logging_in, %{user_id: "legacy-7"}, @anonymous_session, %{
        data_model_digest: Model.digest(),
        protocol_version: Frame.protocol_version(),
        identity_tag: tag_of(@anonymous_session)
      })

    assert reply(conn)["identity"] == %{
             "actorEntityId" => nil,
             "actorKey" => Auth.actor_key("legacy-7"),
             "identityTag" => identity_tag_header(conn)
           }
  end

  # With no query cache, the read of a user's row raises.
  test "replies without the user's row when reading it fails" do
    user = create_user("command_identity_9@example.com")
    data_model_digest = Model.digest()

    :persistent_term.erase(QueryCacheStub.persistent_term_key())

    log =
      capture_log(fn ->
        conn =
          execute_command(:my_command_logging_in, %{user_id: user.id}, @anonymous_session, %{
            data_model_digest: data_model_digest,
            protocol_version: Frame.protocol_version(),
            identity_tag: tag_of(@anonymous_session)
          })

        send(self(), {:conn, conn})
      end)

    assert_received {:conn, conn}

    identity = reply(conn)["identity"]

    assert identity["actorEntityId"] == user.id
    refute Map.has_key?(identity, "syncTokensDigest")
    refute Map.has_key?(identity, "userRow")

    assert log =~ "reading the session user's row failed"
  end

  test "replies without the user's row while the data model is held" do
    on_exit(&Model.release/0)

    user = create_user("command_identity_10@example.com")
    data_model_digest = Model.digest()

    Model.hold()

    log =
      capture_log(fn ->
        conn =
          execute_command(:my_command_logging_in, %{user_id: user.id}, @anonymous_session, %{
            data_model_digest: data_model_digest,
            protocol_version: Frame.protocol_version(),
            identity_tag: tag_of(@anonymous_session)
          })

        send(self(), {:conn, conn})
      end)

    assert_received {:conn, conn}

    identity = reply(conn)["identity"]

    assert identity["actorEntityId"] == user.id
    refute Map.has_key?(identity, "syncTokensDigest")
    refute Map.has_key?(identity, "userRow")

    refute log =~ "reading the session user's row failed"
  end
end
