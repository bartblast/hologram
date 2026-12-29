defmodule HologramClusterTests.ReleasedMessagesTest do
  # Replays what each released version recorded for the server against the current build. For what to
  # do when one fails, see recordings/README.md.
  #
  # async: false - every scenario owns the whole migrations database, and the peer it boots.
  use HologramClusterTests.TestCase, async: false

  import HologramClusterTests.MigrationHelpers
  import HologramClusterTests.RecordingHelpers
  import HologramClusterTests.ReplayHelpers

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

  # The replica pair and the number the tab gave each batch.
  defp recorded_batches(recording) do
    for request <- recording["requests"]["writes"] do
      batch = Jason.decode!(request["body"])

      {batch["replica_id"], batch["seq"]}
    end
  end

  defp read_recording(path) do
    path
    |> File.read!()
    |> Jason.decode!()
  end

  for path <- Path.wildcard("#{__DIR__}/../recordings/*.json") do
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
  end
end
