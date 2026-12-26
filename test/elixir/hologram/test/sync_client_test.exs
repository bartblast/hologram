defmodule Hologram.Test.SyncClientTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.SyncClient

  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Realtime.InstanceToken
  alias Hologram.Sync.Frame
  alias Hologram.Sync.Request
  alias Hologram.Test.SyncClient
  alias Hologram.WriteBatch.Envelope

  defp client_holding(frames) do
    %SyncClient{frames: frames, request_id: make_ref()}
  end

  defp frame(event_name) do
    %{"data" => "{}", "event" => event_name, "id" => "1"}
  end

  defp session_frame(token) do
    %{"data" => ~s({"token":"#{token}"}), "event" => "sync_session", "id" => "1"}
  end

  # Starts a bare socket that hands the one request it gets to the test and gives the answer, and
  # returns its base URL.
  defp start_answering_server(answer) do
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(listener)
    test_pid = self()

    Task.start_link(fn ->
      {:ok, socket} = :gen_tcp.accept(listener)
      send(test_pid, {:request, receive_request(socket, "")})

      :ok = :gen_tcp.send(socket, answer)
      :gen_tcp.close(socket)
    end)

    "http://127.0.0.1:#{port}"
  end

  describe "await_frame/3" do
    test "hands over a frame the client has already read" do
      client = client_holding([frame("synced"), frame("sync_deltas")])

      assert {%{"event" => "sync_deltas"}, _client} = await_frame(client, "sync_deltas", 0)
    end

    test "raises rather than letting a test wait on a frame that never comes" do
      client = client_holding([])

      assert_raise RuntimeError, ~s(no "sync_deltas" frame arrived within the timeout), fn ->
        await_frame(client, "sync_deltas", 0)
      end
    end
  end

  describe "greeting_params/1" do
    test "claims what is true of this build unless told otherwise" do
      assert greeting_params(page: "MyApp.BoardPage") == [
               data_model_digest: Model.digest(),
               page: "MyApp.BoardPage",
               protocol_version: Frame.protocol_version()
             ]
    end

    test "speaks as a stale client when told to" do
      params = greeting_params(page: "MyApp.BoardPage", data_model_digest: "a3f9c2")

      assert params[:data_model_digest] == "a3f9c2"
    end

    test "speaks another wire format when told to" do
      params = greeting_params(page: "MyApp.BoardPage", protocol_version: 99)

      assert params[:protocol_version] == 99
    end

    test "hands a returning client's place back" do
      params = greeting_params(page: "MyApp.BoardPage", cursor: "g8uxAAAAZQ")

      assert params[:cursor] == "g8uxAAAAZQ"
    end

    test "names the rules a bundle checking permissions was built with" do
      params = greeting_params(page: "MyApp.BoardPage", policy_digest: "0123456789abcdef")

      assert params[:policy_digest] == "0123456789abcdef"
    end

    test "names the entity types a bundle reads rows of, joined as the browser joins them" do
      params =
        greeting_params(page: "MyApp.BoardPage", synced_types: ["MyApp.Card", "MyApp.List"])

      assert params[:synced_types] == "MyApp.Card,MyApp.List"
    end

    test "spells entity types given as modules the way the browser does" do
      params = greeting_params(page: "MyApp.BoardPage", synced_types: [MyApp.Card, "MyApp.List"])

      assert params[:synced_types] == "MyApp.Card,MyApp.List"
    end

    test "names no entity types unless told to" do
      params = greeting_params(page: "MyApp.BoardPage")

      refute Keyword.has_key?(params, :synced_types)
    end

    test "names the entity types a bundle syncs lazily, joined as the browser joins them" do
      params = greeting_params(page: "MyApp.BoardPage", lazy_types: [MyApp.Card, "MyApp.List"])

      assert params[:lazy_types] == "MyApp.Card,MyApp.List"
    end

    test "names no lazy types unless told to" do
      params = greeting_params(page: "MyApp.BoardPage")

      refute Keyword.has_key?(params, :lazy_types)
    end

    test "names no place on a first visit" do
      params = greeting_params(page: "MyApp.BoardPage")

      refute Keyword.has_key?(params, :cursor)
    end

    test "names the replica pair a tab holds" do
      params =
        greeting_params(
          page: "MyApp.BoardPage",
          replica_id: "my_replica_id",
          replica_token: "my_replica_token"
        )

      assert params[:replica_id] == "my_replica_id"
      assert params[:replica_token] == "my_replica_token"
    end

    test "names no replica pair unless told to" do
      params = greeting_params(page: "MyApp.BoardPage")

      refute Keyword.has_key?(params, :replica_id)
      refute Keyword.has_key?(params, :replica_token)
    end
  end

  describe "next_frame/3" do
    test "hands over the next frame of the kind asked for" do
      client = client_holding([frame("sync_deltas")])

      assert {:ok, %{"event" => "sync_deltas"}, _client} = next_frame(client, "sync_deltas", 0)
    end

    test "passes over the frames of other kinds on the way to it" do
      client = client_holding([frame("synced"), frame("sync_resync"), frame("sync_deltas")])

      assert {:ok, %{"event" => "sync_deltas"}, _client} = next_frame(client, "sync_deltas", 0)
    end

    # Nothing arriving is an answer here rather than a failure, which is how a test says a SECOND
    # frame never came.
    test "says so when nothing of the kind is already read" do
      client = client_holding([frame("synced")])

      assert {:timeout, _client} = next_frame(client, "sync_deltas", 0)
    end

    # A real timeout rather than an expired deadline: this waits on the socket and gives up, which
    # is the path a test counting frames actually takes.
    test "says so after waiting for one that never arrives" do
      client = client_holding([])

      assert {:timeout, _client} = next_frame(client, "sync_deltas", 20)
    end

    test "leaves the frames it did not hand over behind it" do
      client = client_holding([frame("sync_deltas"), frame("synced")])

      assert {:ok, _frame, remaining} = next_frame(client, "sync_deltas", 0)
      assert {:ok, %{"event" => "synced"}, _client} = next_frame(remaining, "synced", 0)
    end

    # Handing one over has to CONSUME it, or a test counting frames would see the same one twice
    # and call a single delivery a double.
    test "does not hand the same frame over twice" do
      client = client_holding([frame("sync_deltas")])

      assert {:ok, _frame, remaining} = next_frame(client, "sync_deltas", 0)
      assert {:timeout, _client} = next_frame(remaining, "sync_deltas", 0)
    end

    test "keeps the session's token when passing over the frame naming it" do
      client = client_holding([session_frame("my_token"), frame("synced")])

      assert {:ok, %{"event" => "synced"}, %{session_token: "my_token"}} =
               next_frame(client, "synced", 0)
    end

    test "keeps the session's token when handing over the frame naming it" do
      client = client_holding([session_frame("my_token")])

      assert {:ok, %{"event" => "sync_session"}, %{session_token: "my_token"}} =
               next_frame(client, "sync_session", 0)
    end

    test "keeps the token of the session that started last" do
      client = client_holding([session_frame("token_1"), session_frame("token_2")])

      assert {:timeout, %{session_token: "token_2"}} = next_frame(client, "synced", 0)
    end
  end

  describe "parse_frames/1" do
    test "reads a complete frame into its fields" do
      buffer = "event: synced\nid: 42\ndata: Type.map([])\n\n"

      assert parse_frames(buffer) ==
               {[%{"event" => "synced", "id" => "42", "data" => "Type.map([])"}], ""}
    end

    test "reads every complete frame the buffer holds, in arrival order" do
      buffer = "event: sync_deltas\nid: 1\ndata: a\n\nevent: synced\nid: 2\ndata: b\n\n"

      assert {[first, second], ""} = parse_frames(buffer)
      assert first["event"] == "sync_deltas"
      assert second["event"] == "synced"
    end

    test "keeps a frame the wire has split rather than dropping it" do
      assert parse_frames("event: synced\nid: 4") == {[], "event: synced\nid: 4"}
    end

    test "keeps the partial tail while reading the complete frames before it" do
      buffer = "event: synced\nid: 1\ndata: a\n\nevent: sync_del"

      assert parse_frames(buffer) ==
               {[%{"event" => "synced", "id" => "1", "data" => "a"}], "event: sync_del"}
    end

    test "keeps a data value holding the field separator whole" do
      buffer = "event: synced\ndata: Type.bitstring(\"a: b\")\n\n"

      assert {[frame], ""} = parse_frames(buffer)
      assert frame["data"] == ~s|Type.bitstring("a: b")|
    end

    test "reads nothing from an empty buffer" do
      assert parse_frames("") == {[], ""}
    end
  end

  describe "post_write_batch/4" do
    # A host's JSON parser would read a body sent as JSON before the write route reads it itself,
    # and the route would find none. The browser sends no content type; :httpc always sends one, so
    # it sends one no parser takes.
    test "sends the batch with a content type no host parser reads" do
      base_url =
        start_answering_server(
          "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\n" <>
            "content-length: 2\r\nconnection: close\r\n\r\n{}"
        )

      session = %{
        boot_data: %{"actorKey" => "u0123", "replicaId" => "r1", "replicaToken" => "t1"},
        cookie: "my_cookie",
        csrf_token: "my_csrf_token"
      }

      batch = %{batch_id: "b1", data_model_digest: "d1", instance_id: "i1", seq: 1, writes: []}

      assert post_write_batch(base_url, session, batch, 5_000) ==
               {:ok, 200, %{}}

      assert_received {:request, request}

      assert request =~ ~r/^content-type: application\/octet-stream\r$/mi
      assert request =~ ~r/^x-csrf-token: my_csrf_token\r$/mi
    end
  end

  describe "subscribe/5" do
    test "raises for a client whose page gave it no CSRF token" do
      client = client_holding([])

      assert_raise RuntimeError,
                   "the client has no CSRF token, since its :cookie_path is no Hologram page",
                   fn -> subscribe(client, "my_key", MyApp.BoardPage, :cards, []) end
    end

    # The reason is the one post_write_batch/4 has.
    test "sends the request with a content type no host parser reads" do
      base_url =
        start_answering_server("HTTP/1.1 204 No Content\r\nconnection: close\r\n\r\n")

      client = %SyncClient{
        base_url: base_url,
        cookie: "my_cookie",
        csrf_token: "my_csrf_token",
        instance_id: "my_instance",
        session_token: "my_token"
      }

      assert subscribe(client, "my_key", "MyApp.BoardPage", :cards, []).request_number == 2

      assert_received {:request, request}

      assert request =~ ~r/^content-type: application\/octet-stream\r$/mi
      assert request =~ ~r/^x-csrf-token: my_csrf_token\r$/mi
    end
  end

  describe "subscribe_body/5" do
    setup do
      client = %SyncClient{
        instance_id: "my_instance",
        request_number: 3,
        session_token: "my_token"
      }

      [client: client]
    end

    test "names the query and the session asked", %{client: client} do
      {instance_token, body} =
        client
        |> subscribe_body("my_key", "MyApp.BoardPage", "cards", [:open, 2])
        |> Map.pop!(:instance_token)

      assert InstanceToken.valid?(instance_token, "my_instance")

      assert body == %{
               instance_id: "my_instance",
               number: 3,
               ops: [
                 [
                   "subscribe",
                   "my_key",
                   "MyApp.BoardPage",
                   "cards",
                   [4, %{"d" => ["aopen", "i2"], "t" => "l"}]
                 ]
               ],
               replaces: [],
               token: "my_token"
             }
    end

    test "spells a module and a field given as atoms the way the browser does", %{client: client} do
      assert subscribe_body(client, "my_key", MyApp.BoardPage, :cards, []).ops ==
               subscribe_body(client, "my_key", "MyApp.BoardPage", "cards", []).ops
    end

    test "is a request the server reads", %{client: client} do
      body =
        client
        |> subscribe_body("my_key", MyApp.BoardPage, :cards, [:open, 2])
        |> Jason.encode!()
        |> Jason.decode!()

      assert {:ok, request} = Request.encode(body["number"], body["replaces"], body["ops"])

      assert [{:subscribe, "my_key", "MyApp.BoardPage", "cards", encoded_args}] =
               Request.decode(request)

      assert Request.decode_args(encoded_args) == [:open, 2]
    end
  end

  describe "write_batch_body/2" do
    setup do
      session = %{
        boot_data: %{
          "actorKey" => "u0123",
          "csrfToken" => "my_csrf_token",
          "instanceId" => "my_page_instance",
          "instanceToken" => "my_page_instance_token",
          "replicaId" => "my_replica_id",
          "replicaToken" => "my_replica_token"
        },
        cookie: "my_cookie",
        csrf_token: "my_csrf_token"
      }

      writes = [%{"op" => "update", "type" => "MyApp.Board"}]

      [session: session, writes: writes]
    end

    test "names the batch, the page's actor and replica pair, and this build's model", %{
      session: session,
      writes: writes
    } do
      batch = %{
        batch_id: "my_batch_id",
        instance_id: "my_stream_instance",
        seq: 3,
        writes: writes
      }

      {instance_token, body} =
        session
        |> write_batch_body(batch)
        |> Map.pop!("instance_token")

      assert InstanceToken.valid?(instance_token, "my_stream_instance")

      assert body == %{
               "actor_key" => "u0123",
               "batch_id" => "my_batch_id",
               "data_model_digest" => Model.digest(),
               "instance_id" => "my_stream_instance",
               "replica_id" => "my_replica_id",
               "replica_token" => "my_replica_token",
               "seq" => 3,
               "writes" => writes
             }
    end

    test "names the page's instance when the batch names none", %{
      session: session,
      writes: writes
    } do
      batch = %{batch_id: "my_batch_id", seq: 1, writes: writes}

      body = write_batch_body(session, batch)

      assert body["instance_id"] == "my_page_instance"
      assert body["instance_token"] == "my_page_instance_token"
    end

    test "speaks as a stale client when told to", %{session: session, writes: writes} do
      batch = %{batch_id: "my_batch_id", data_model_digest: "a3f9c2", seq: 1, writes: writes}

      assert write_batch_body(session, batch)["data_model_digest"] == "a3f9c2"
    end

    test "is a batch the server reads", %{session: session} do
      batch_id = Entity.generate_id()
      replica_id = UUID.uuid4()
      batch = %{batch_id: batch_id, seq: 2, writes: []}
      session = put_in(session, [:boot_data, "replicaId"], replica_id)

      body =
        session
        |> write_batch_body(batch)
        |> Jason.encode!()
        |> Jason.decode!()

      assert {:ok, %{batch_id: ^batch_id, replica_id: ^replica_id, seq: 2}} =
               Envelope.identity(body)
    end

    test "raises for a session whose page gave it no boot data", %{writes: writes} do
      session = %{boot_data: nil, cookie: "my_cookie", csrf_token: nil}
      batch = %{batch_id: "my_batch_id", seq: 1, writes: writes}

      assert_raise RuntimeError,
                   "the session has no boot data, since its page is no Hologram page",
                   fn -> write_batch_body(session, batch) end
    end
  end

  # Reads up to the end of the request's headers.
  defp receive_request(socket, received) do
    if String.contains?(received, "\r\n\r\n") do
      received
    else
      {:ok, data} = :gen_tcp.recv(socket, 0, 5_000)
      receive_request(socket, received <> data)
    end
  end
end
