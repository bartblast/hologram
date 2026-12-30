defmodule HologramClusterTests.RecorderTest do
  # Records the messages a tab of this build has for the server: the writes in its queue, and its
  # requests. A normal run checks the recording and throws it away. With the RECORDING env variable
  # set, it's also written to the file named there.
  #
  # The file is copied into released versions (see HologramClusterTests.RecordingHelpers).
  #
  # async: false - the scenario owns the whole migrations database, and the peers it boots.
  use HologramClusterTests.TestCase, async: false

  import HologramClusterTests.MigrationHelpers
  import HologramClusterTests.RecordingHelpers

  alias Hologram.DB.ModelHistory
  alias HologramClusterTests.RecordingHelpers
  alias HologramClusterTests.RecordingPage

  # The proxy logs an error for each request it gets while no peer runs, which is expected here.
  @moduletag :capture_log

  # Two production peers boot one after another, which can take long on a loaded runner.
  @moduletag timeout: 300_000

  # A write's body is bytes, and a handshake's is text.
  @record_requests_script """
  globalThis.recordedRequests = [];

  const originalFetch = globalThis.fetch;

  globalThis.fetch = async (url, opts) => {
    if (!["/hologram/sse/handshake", "/hologram/write"].includes(url)) {
      return originalFetch(url, opts);
    }

    const {body, headers, method} = opts;

    const request = {
      answered: false,
      body: typeof body === "string" ? body : new TextDecoder().decode(body),
      headers: {...headers},
      method,
      url,
    };

    globalThis.recordedRequests.push(request);

    const response = await originalFetch(url, opts);
    request.answered = response.ok;

    return response;
  };

  globalThis.EventSource = class extends globalThis.EventSource {
    constructor(url, opts) {
      super(url, opts);

      const request = {answered: false, url};
      globalThis.recordedRequests.push(request);

      this.addEventListener("open", () => (request.answered = true));
    }
  };
  """

  setup do
    reset_migrations_database!()

    :ok
  end

  defp answered_requests(session) do
    session
    |> async_script_result("return JSON.stringify(globalThis.recordedRequests);")
    |> Jason.decode!()
    |> Enum.filter(& &1["answered"])
    |> Enum.map(&Map.delete(&1, "answered"))
  end

  # The place the tab is at in the stream, which it has once the first rows are stored.
  defp has_cursor?(session) do
    session
    |> dump_databases()
    |> Enum.any?(fn {_name, database} -> "cursor" in database["stores"]["meta"]["keys"] end)
  end

  defp last_request(requests, path) do
    requests
    |> Enum.filter(&(URI.parse(&1["url"]).path == path))
    |> List.last()
  end

  # What the server needs of its history to place a digest. The ops, the source code and the models
  # are left out, as it doesn't read them to answer a message.
  defp recorded_history do
    for migration <- with_migrations_db(&ModelHistory.fetch_migrations/0) do
      Map.take(migration, [:applied_at, :data_model_digest, :hologram_version, :version])
    end
  end

  defp recorded_requests(session) do
    requests = answered_requests(session)

    %{
      handshake: last_request(requests, "/hologram/sse/handshake"),
      stream: last_request(requests, "/hologram/sse"),
      writes: write_requests(requests)
    }
  end

  # The last request of each batch, in the order of the queue.
  defp write_requests(requests) do
    requests
    |> Enum.filter(&(&1["url"] == "/hologram/write"))
    |> Map.new(&{Jason.decode!(&1["body"])["seq"], &1})
    |> Enum.sort_by(fn {seq, _request} -> seq end)
    |> Enum.map(fn {_seq, request} -> request end)
  end

  feature "a tab's queued writes and requests are recorded, and land", %{session: session} do
    first_peer = start_migration_peer(1)
    start_supervised!({Proxy, upstreams: [first_peer.port]})

    visit(session, RecordingPage)
    await_value(true, fn -> has_cursor?(session) end)

    async_script_result(session, @record_requests_script)

    # Both batches are made with no server, so that they're both still in the queue.
    stop_peer(first_peer)

    session
    |> click(button("Create parcels"))
    |> assert_text(css("#parcels"), "Box:0,Lamp:0,Rug:0")

    session
    |> click(button("Change parcels"))
    |> assert_text(css("#parcels"), "Box:2,Lamp:0")

    await_value(2, fn -> queued_count(session) end)

    databases = dump_databases(session)
    cookies = cookies(session)

    second_peer = start_migration_peer(2)
    Proxy.put_upstreams([second_peer.port])

    await_value(0, fn -> queued_count(session) end)

    await_value(true, fn ->
      match?(%{handshake: %{}, stream: %{}}, recorded_requests(session))
    end)

    assert rpc(second_peer, RecordingHelpers, :stored_parcels, []) == [
             %{
               box: nil,
               label: "Box",
               moves: 2,
               parts: ["Lamp"],
               sent_at: ~U[2026-12-01 10:00:00.000000Z],
               status: :sent
             },
             %{box: "Box", label: "Lamp", moves: 0, parts: [], sent_at: nil, status: :packed}
           ]

    recording = %{
      cookies: cookies,
      databases: databases,
      history: recorded_history(),
      release: to_string(Application.spec(:hologram, :vsn)),
      requests: recorded_requests(session)
    }

    assert [%{"stores" => %{"queue" => %{"keys" => [1, 2], "values" => [_create, _change]}}}] =
             Map.values(recording.databases)

    assert [_cookie | _rest] = recording.cookies
    assert Enum.map(recording.history, & &1.version) == Enum.map(migrations(), & &1.version)

    assert %{
             handshake: %{"body" => _handshake_body},
             stream: %{"url" => _stream_url},
             writes: [%{"body" => _create_body}, %{"body" => _change_body}]
           } = recording.requests

    if path = System.get_env("RECORDING") do
      File.write!(path, Jason.encode!(recording, pretty: true) <> "\n")
    end
  end
end
