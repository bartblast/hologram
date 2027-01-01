defmodule HologramClusterTests.ReleasedMessagesTest do
  # Replays what each released version recorded for the server against the current build. For what to
  # do when one fails, see recordings/README.md.
  #
  # async: false - every scenario owns the whole migrations database, and the peer it boots.
  use HologramClusterTests.TestCase, async: false

  import HologramClusterTests.MigrationHelpers
  import HologramClusterTests.RecordingHelpers
  import HologramClusterTests.ReplayHelpers

  alias Hologram.Sync.Frame
  alias Hologram.Test.SyncClient
  alias HologramClusterTests.RecordingHelpers
  alias HologramClusterTests.RecordingPage

  # The proxy logs an error for a request that is still open when the peer stops.
  @moduletag :capture_log

  # A production peer boots in each test, which can take long on a loaded runner.
  @moduletag timeout: 240_000

  setup do
    reset_migrations_database!()

    :ok
  end

  # What the recorded batches do to the parcels, both of them landed (see
  # HologramClusterTests.RecordingPage).
  defp assert_parcels_landed(peer) do
    assert rpc(peer, RecordingHelpers, :stored_parcels, []) == [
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
  end

  # A tab of a release speaking the current version of the sync protocol is served. Any other is told
  # to reload, and the page it loads then sends the writes the tab had queued.
  defp assert_answered(client, recording) do
    if recorded_protocol_version(recording) == Frame.protocol_version(),
      do: assert_synced(client),
      else: assert_told_to_reload(client)
  end

  # A tab told to reload gets no session, so it never gets the frame that says it holds everything.
  defp assert_synced(client) do
    {frame, client} = SyncClient.await_frame(client, "synced")

    if Jason.decode!(frame["data"])["scope"] == "all" do
      assert {:timeout, _client} = SyncClient.next_frame(client, "sync_reload", 200)
    else
      assert_synced(client)
    end
  end

  defp assert_told_to_reload(client) do
    {frame, _client} = SyncClient.await_frame(client, "sync_reload")

    assert Jason.decode!(frame["data"])["reason"] == "protocol_version"
  end

  defp first_batch(recording) do
    [request | _rest] = recording["requests"]["writes"]

    Jason.decode!(request["body"])
  end

  defp instance_id(recording), do: first_batch(recording)["instance_id"]

  defp instance_token?(recording) do
    recording
    |> first_batch()
    |> Map.has_key?("instance_token")
  end

  # Opens the recorded stream, with only the handshake it names replaced. The stream is cut when the
  # test ends, so the peer's session goes with it.
  defp open_recorded_stream(base_url, recording, handshake_id) do
    %URI{query: query} = URI.parse(recording["requests"]["stream"]["url"])

    replayed_query =
      String.replace(query, ~r/(?<=handshake_id=)[^&]+/, handshake_id, global: false)

    client = SyncClient.open_stream(base_url, cookie_header(recording), replayed_query)
    on_exit(fn -> SyncClient.close(client) end)

    client
  end

  # The replica pair and the number the tab gave each batch.
  defp recorded_batches(recording) do
    for request <- recording["requests"]["writes"] do
      batch = Jason.decode!(request["body"])

      {batch["replica_id"], batch["seq"]}
    end
  end

  defp recorded_protocol_version(recording) do
    %URI{query: query} = URI.parse(recording["requests"]["stream"]["url"])

    query
    |> URI.decode_query()
    |> Map.fetch!("protocol_version")
    |> String.to_integer()
  end

  defp read_recording(path) do
    path
    |> File.read!()
    |> Jason.decode!()
  end

  recordings_dir = Path.expand("../recordings", __DIR__)
  recording_paths = Path.wildcard("#{recordings_dir}/*.json")

  # Without a recording there would be no tests, and the module would pass.
  if recording_paths == [] do
    raise "no recordings in #{recordings_dir}"
  end

  for path <- recording_paths do
    @external_resource path

    # Attributes, since feature/3 also puts the name in the test's body, where a variable of the
    # comprehension isn't known.
    @recording_path path
    @release Path.basename(path, ".json")

    feature "lands the writes a #{@release} tab left queued", %{session: session} do
      recording = read_recording(@recording_path)
      plant_history!(recording["history"])

      peer = start_migration_peer(1)
      start_supervised!({Proxy, upstreams: [peer.port]})

      restore_browser(session, recording)
      assert queued_count(session) == 2

      visit(session, RecordingPage)
      await_value(0, fn -> queued_count(session) end)

      assert_parcels_landed(peer)

      # Where the server refuses the recorded pair, the page sends the batches under a new one, and
      # they land all the same.
      assert landed_batches() == recorded_batches(recording)

      # The page's own database stays. The recorded one is that, or gets deleted once it's empty.
      await_value(1, fn -> length(database_names(session)) end)
    end

    # The tab's bundle still runs and sends its own messages, unlike above, where this build's page
    # sends what the tab left. Bundles from before v0.13.5 know no instance token, so the server
    # refuses their writes with a conflict, which keeps them queued, and their handshakes.
    test "answers the messages of an open #{@release} tab" do
      recording = read_recording(@recording_path)
      %{"handshake" => handshake, "writes" => writes} = recording["requests"]
      plant_history!(recording["history"])

      peer = start_migration_peer(1)
      base_url = "http://127.0.0.1:#{peer.port}"

      write_statuses = Enum.map(writes, &post_recorded(base_url, recording, &1).status)
      handshake_response = post_recorded(base_url, recording, handshake)

      handshake_id =
        if instance_token?(recording) do
          assert write_statuses == [200, 200]
          assert_parcels_landed(peer)

          assert handshake_response.status == 200

          Jason.decode!(handshake_response.body)["handshakeId"]
        else
          assert write_statuses == [409, 409]
          assert rpc(peer, RecordingHelpers, :stored_parcels, []) == []

          assert handshake_response.status == 403

          # Such a tab gets no stream, so this only checks that its query is still read.
          SyncClient.redeem_handshake(base_url, cookie_header(recording), instance_id(recording))
        end

      base_url
      |> open_recorded_stream(recording, handshake_id)
      |> assert_answered(recording)
    end
  end
end
