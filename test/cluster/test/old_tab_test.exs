defmodule HologramClusterTests.OldTabTest do
  # async: false - every scenario owns the whole migrations database, and the peers it boots.
  use HologramClusterTests.TestCase, async: false

  import HologramClusterTests.MigrationHelpers

  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.DB.ModelHistory
  alias Hologram.Query
  alias Hologram.Sync.Carry
  alias Hologram.Test.SyncClient
  alias HologramClusterTests.Components.FirstTickets
  alias HologramClusterTests.Entities.Item
  alias HologramClusterTests.Entities.Ticket

  @page "HologramClusterTests.SyncPage"

  # The point before the file that renames Item's `parent` to `container`.
  @old_version "20260901120000"

  # The point before the file that renames Ticket's `subject` to `title` and adds `:archived` to its
  # `status`.
  @ticket_version "20261201120000"

  # A production peer applies the chain at boot, recording the data model digest after each
  # file - what a tab built at that point greets with.
  setup do
    reset_migrations_database!()

    peer = start_migration_peer(1)

    %{old_digest: recorded_digest(@old_version), peer: peer}
  end

  defp create_item(peer, attrs) do
    item = rpc(peer, DB, :create!, [Item.new(attrs)])

    item.id
  end

  defp create_ticket(peer, title, status) do
    ticket = rpc(peer, DB, :create!, [Ticket.new(%{status: status, title: title})])

    ticket.id
  end

  # The stream is cut when the test ends, so the peer's session goes with it.
  defp connect(peer, opts) do
    client =
      SyncClient.connect(
        "http://127.0.0.1:#{peer.port}",
        Keyword.merge([cookie_path: "/sync", page: @page], opts)
      )

    on_exit(fn -> SyncClient.close(client) end)

    client
  end

  defp put_items(client), do: put_rows(client, Item)

  # The rows of the next frame that puts any of the given type.
  defp put_rows(client, entity_type) do
    {frame, client} = SyncClient.await_frame(client, "sync_deltas")

    rows =
      frame["data"]
      |> Jason.decode!()
      |> get_in(["deltas", "put_entity", inspect(entity_type)])

    if rows, do: {rows, client}, else: put_rows(client, entity_type)
  end

  # The next word on a lazy query.
  defp query_answer(client) do
    {frame, client} = SyncClient.await_frame(client, "sync_query")

    {Jason.decode!(frame["data"]), client}
  end

  # The key the tab spells for FirstTickets' query. The term is written by hand, since the stages
  # refuse a name the model no longer has.
  defp old_tickets_key do
    Carry.spell_query(%Query{entity: Ticket, sort: [subject: :asc, id: :asc], take: 2})
  end

  # Every completeness marker of the fill, up to the one saying the client holds everything.
  defp drain_fill(client) do
    {synced, client} = SyncClient.await_frame(client, "synced")

    if synced["data"] =~ ~s("scope":"all"), do: client, else: drain_fill(client)
  end

  defp record_digest(version, data_model_digest) do
    statement =
      ~s(UPDATE "hologram_system"."migration" SET "data_model_digest" = $2 WHERE "version" = $1)

    with_migrations_db(fn ->
      {:ok, _result} =
        Connection.query(statement, [
          ModelHistory.encode_version(version),
          ModelHistory.encode_digest(data_model_digest)
        ])
    end)
  end

  defp create_contained_item(peer) do
    container_id = create_item(peer, %{slug: "box", title: "Box"})
    create_item(peer, %{container_id: container_id, slug: "toy", title: "Toy"})

    container_id
  end

  defp toy(rows), do: Enum.find(rows, &(&1["slug"] == "toy"))

  test "an old tab is served rows under the names its model had", %{
    old_digest: old_digest,
    peer: peer
  } do
    container_id = create_contained_item(peer)

    # The rows arriving at all say the tab is served: a tab told to reload gets no session.
    {rows, after_rows} =
      peer
      |> connect(data_model_digest: old_digest, synced_types: [Item])
      |> put_items()

    toy = toy(rows)

    assert toy["parent_id"] == container_id
    refute Map.has_key?(toy, "container_id")

    filled = drain_fill(after_rows)

    assert {:timeout, _client} = SyncClient.next_frame(filled, "sync_reload", 200)
  end

  test "an old tab's lazy query is answered in its names, and again after a write", %{peer: peer} do
    a_id = create_ticket(peer, "a", :open)
    create_ticket(peer, "b", :archived)
    c_id = create_ticket(peer, "c", :closed)
    d_id = create_ticket(peer, "d", :open)

    key = old_tickets_key()

    filled =
      peer
      |> connect(
        data_model_digest: recorded_digest(@ticket_version),
        lazy_types: [Ticket],
        synced_types: [Item, Ticket]
      )
      |> drain_fill()

    # The page is full without the ticket whose status the tab doesn't know.
    {rows, after_rows} =
      filled
      |> SyncClient.subscribe(key, FirstTickets, :tickets, [])
      |> put_rows(Ticket)

    assert [
             %{"id" => ^a_id, "status" => "open", "subject" => "a"} = a_row,
             %{"id" => ^c_id, "status" => "closed", "subject" => "c"}
           ] = Enum.sort_by(rows, & &1["subject"])

    refute Map.has_key?(a_row, "title")

    {answer, answered} = query_answer(after_rows)

    assert %{"ids" => [^a_id, ^c_id], "key" => ^key} = answer

    # Moved past the page's end, so the next ticket takes its place.
    rpc(peer, DB, :update!, [Ticket, a_id, [title: "e"]])

    {next_rows, after_next_rows} = put_rows(answered, Ticket)

    assert [%{"id" => ^d_id, "subject" => "d"}] = next_rows

    {next_answer, _client} = query_answer(after_next_rows)

    assert %{"ids" => [^c_id, ^d_id], "key" => ^key} = next_answer
  end

  # The peer's own Hologram works out the same digest for the point as the one that recorded it,
  # so only a digest the table alone holds shows the table placing the tab.
  test "an old tab is placed by the digest the migration table records", %{peer: peer} do
    container_id = create_contained_item(peer)
    record_digest(@old_version, "fedcba9876543210fedcba9876543210")

    client =
      connect(peer, data_model_digest: "fedcba9876543210fedcba9876543210", synced_types: [Item])

    {rows, _client} = put_items(client)

    assert toy(rows)["parent_id"] == container_id
  end

  test "an old tab naming no synced types is told to reload", %{
    old_digest: old_digest,
    peer: peer
  } do
    client = connect(peer, data_model_digest: old_digest)

    {frame, _client} = SyncClient.await_frame(client, "sync_reload")

    assert frame["data"] =~ ~s("reason":"data_model_digest")
  end

  test "a tab of a model the history doesn't know is told to reload", %{peer: peer} do
    client =
      connect(peer, data_model_digest: "0123456789abcdef0123456789abcdef", synced_types: [Item])

    {frame, _client} = SyncClient.await_frame(client, "sync_reload")

    assert frame["data"] =~ ~s("reason":"data_model_digest")
  end
end
