defmodule HologramClusterTests.OldTabTest do
  # async: false - every scenario owns the whole migrations database, and the peers it boots.
  use HologramClusterTests.TestCase, async: false

  import HologramClusterTests.MigrationHelpers

  alias Hologram.Component.Derived
  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.DB.EntityOperations
  alias Hologram.DB.ModelHistory
  alias Hologram.Query
  alias Hologram.Sync.Carry
  alias Hologram.Test.SyncClient
  alias HologramClusterTests.Components.FirstTickets
  alias HologramClusterTests.Components.LentShelves
  alias HologramClusterTests.Entities.Address
  alias HologramClusterTests.Entities.Book
  alias HologramClusterTests.Entities.Guide
  alias HologramClusterTests.Entities.Item
  alias HologramClusterTests.Entities.Shelf
  alias HologramClusterTests.Entities.Ticket
  alias HologramClusterTests.Entities.Trip

  @page "HologramClusterTests.SyncPage"

  # The point before the file that renames Item's `parent` to `container`.
  @old_version "20260901120000000"

  # The point before the file that renames Ticket's `subject` to `title` and adds `:archived` to its
  # `status`.
  @ticket_version "20261201120000000"

  # The point before the file that deletes Trip's `note`, with nothing for the tabs reading it.
  @note_version "20261203120000000"

  # The point right after that file, and before the one that reshapes Trip and says what the tabs of
  # this point get instead.
  @trip_version "20261203130000000"

  # The point before the file that reorders Book's `status`.
  @book_version "20261204120000000"

  # The point before the file that reorders Ticket's `status`.
  @order_version "20261204130000000"

  # The point right after that file, and before the one that adds `:waiting` to the `status`, which the
  # tabs of both points get as `:open`.
  @waiting_version "20261205120000000"

  # A production peer applies the chain at boot, recording the data model digest after each
  # file - what a tab built at that point greets with.
  setup do
    reset_migrations_database!()

    peer = start_migration_peer(1)

    %{old_digest: recorded_client_digest(@old_version), peer: peer}
  end

  defp create_item(peer, attrs) do
    item = rpc(peer, DB, :create!, [Item.new(attrs)])

    item.id
  end

  defp create_ticket(peer, title, status) do
    ticket = rpc(peer, DB, :create!, [Ticket.new(%{status: status, title: title})])

    ticket.id
  end

  # A shelf with an unread and an open book, the given one of them lent.
  defp create_shelf(peer, name, lent_status) do
    shelf = rpc(peer, DB, :create!, [Shelf.new(%{name: name})])

    for status <- [:unread, :open] do
      book =
        Book.new(%{
          lent: status == lent_status,
          shelf_id: shelf.id,
          status: status,
          title: "#{name} #{status}"
        })

      rpc(peer, DB, :create!, [book])
    end

    shelf.id
  end

  defp create_address(peer, city) do
    address = rpc(peer, DB, :create!, [Address.new(%{city: city})])

    address.id
  end

  defp create_guide(peer, name) do
    guide = rpc(peer, DB, :create!, [Guide.new(%{name: name})])

    guide.id
  end

  defp create_trip(peer, attrs) do
    defaults = %{
      address_id: create_address(peer, "Ubud"),
      area: "Bali",
      name: "Beach week",
      status: :draft
    }

    new_trip =
      defaults
      |> Map.merge(attrs)
      |> Trip.new()

    trip = rpc(peer, DB, :create!, [new_trip])

    trip.id
  end

  defp update_trip(peer, id, changes), do: rpc(peer, DB, :update!, [Trip, id, changes])

  defp add_guide(peer, trip_id, guide_id) do
    rpc(peer, EntityOperations, :add_relationship, [Trip, trip_id, :guides, guide_id])
  end

  # A tab of the model before the file that reshapes Trip.
  defp connect_trip_tab(peer) do
    connect(peer,
      data_model_digest: recorded_client_digest(@trip_version),
      synced_types: [Item, Trip]
    )
  end

  # A tab of the model before the file that reorders Book's `status`.
  defp connect_book_tab(peer) do
    connect(peer,
      data_model_digest: recorded_client_digest(@book_version),
      lazy_types: [Book, Shelf],
      synced_types: [Book, Item, Shelf]
    )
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
    case next_deltas(client, entity_type) do
      {%{"put_entity" => rows}, client} -> {rows, client}
      {_deltas, client} -> put_rows(client, entity_type)
    end
  end

  # What the next frame naming the given type says of it, per op.
  defp next_deltas(client, entity_type) do
    {frame, client} = SyncClient.await_frame(client, "sync_deltas")
    label = inspect(entity_type)

    deltas =
      for {op, %{^label => payloads}} <- Jason.decode!(frame["data"])["deltas"],
          into: %{},
          do: {op, payloads}

    if deltas == %{}, do: next_deltas(client, entity_type), else: {deltas, client}
  end

  # The next word on a lazy query.
  defp query_answer(client) do
    {frame, client} = SyncClient.await_frame(client, "sync_query")

    {Jason.decode!(frame["data"]), client}
  end

  # The key the tab spells for a query of FirstTickets. The term is written by hand, since the stages
  # refuse a name the model no longer has.
  defp old_tickets_key(fields) do
    Query
    |> struct!([{:entity, Ticket} | fields])
    |> Carry.spell_query()
  end

  # A tab of the given point, with everything but the lazy tickets.
  defp connect_ticket_tab(peer, version) do
    peer
    |> connect(
      data_model_digest: recorded_client_digest(version),
      lazy_types: [Ticket],
      synced_types: [Item, Ticket]
    )
    |> drain_fill()
  end

  # The key the tab spells for the given field of LentShelves. The names its query reads are the same
  # in both models.
  defp lent_shelves_key(field) do
    LentShelves.__derived__()
    |> Enum.find(&(&1.name == field))
    |> Derived.query_term!(LentShelves, [])
    |> Carry.spell_query()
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

    key = old_tickets_key(sort: [subject: :asc, id: :asc], take: 2)

    # The page is full without the ticket whose status the tab doesn't know.
    {rows, after_rows} =
      peer
      |> connect_ticket_tab(@ticket_version)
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
    recorded_digest = "fedcba9876543210fedcba9876543210"
    record_digest(@old_version, recorded_digest)

    client =
      connect(peer,
        data_model_digest: versions_client_digest(recorded_digest, @old_version),
        synced_types: [Item]
      )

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

  # A tab of the point right after the delete is served (see the describe below), so the delete alone
  # makes this one reload.
  test "a tab reading an attribute deleted with nothing in its place is told to reload", %{
    peer: peer
  } do
    client =
      connect(peer,
        data_model_digest: recorded_client_digest(@note_version),
        synced_types: [Item, Trip]
      )

    {frame, _client} = SyncClient.await_frame(client, "sync_reload")

    assert frame["data"] =~ ~s("reason":"data_model_digest")
  end

  describe "an old tab's lazy query through a derived field, once an enum was reordered" do
    # The tab means the shelf whose unread book is lent. In the current order the open book comes
    # first, which would answer with the other shelf.
    test "is refused when the field depends on the enum's order", %{peer: peer} do
      create_shelf(peer, "a", :unread)
      create_shelf(peer, "b", :open)

      key = lent_shelves_key(:next_lent)

      {answer, _client} =
        peer
        |> connect_book_tab()
        |> drain_fill()
        |> SyncClient.subscribe(key, LentShelves, :next_lent, [])
        |> query_answer()

      assert %{"key" => ^key, "reason" => "stale", "scope" => "refused"} = answer
    end

    test "is answered when the field doesn't depend on the enum's order", %{peer: peer} do
      create_shelf(peer, "a", :unread)
      b_id = create_shelf(peer, "b", :open)

      key = lent_shelves_key(:open_lent)

      {answer, _client} =
        peer
        |> connect_book_tab()
        |> drain_fill()
        |> SyncClient.subscribe(key, LentShelves, :open_lent, [])
        |> query_answer()

      assert %{"ids" => [^b_id], "key" => ^key, "scope" => "ready"} = answer
    end
  end

  # The tabs of both points have the waiting tickets as open ones. The tab of the first has the statuses
  # as open, closed and archived, and the tab of the second as archived, open and closed. The current
  # order is archived, open, closed and waiting.
  describe "an old tab's lazy query on an enum changed since" do
    test "is answered with the rows of both values of one name, and again after a write", %{
      peer: peer
    } do
      open_id = create_ticket(peer, "a", :open)
      waiting_id = create_ticket(peer, "b", :waiting)
      closed_id = create_ticket(peer, "c", :closed)
      create_ticket(peer, "d", :archived)

      key = old_tickets_key(filter: [{:status, :==, :open}], sort: [id: :asc])

      answered_tabs =
        for version <- [@order_version, @waiting_version] do
          {rows, after_rows} =
            peer
            |> connect_ticket_tab(version)
            |> SyncClient.subscribe(key, FirstTickets, :with_status, [:open])
            |> put_rows(Ticket)

          assert [
                   %{"id" => ^open_id, "status" => "open"},
                   %{"id" => ^waiting_id, "status" => "open"}
                 ] = Enum.sort_by(rows, & &1["title"])

          {answer, answered} = query_answer(after_rows)

          assert %{"ids" => ids, "key" => ^key} = answer
          assert Enum.sort(ids) == Enum.sort([open_id, waiting_id])

          answered
        end

      rpc(peer, DB, :update!, [Ticket, closed_id, [status: :waiting]])

      for tab <- answered_tabs do
        {rows, after_rows} = put_rows(tab, Ticket)

        assert [%{"id" => ^closed_id, "status" => "open"}] = rows

        {answer, _client} = query_answer(after_rows)

        assert %{"ids" => ids, "key" => ^key} = answer
        assert Enum.sort(ids) == Enum.sort([open_id, waiting_id, closed_id])
      end
    end

    test "is answered with a page in the tab's order", %{peer: peer} do
      closed_id = create_ticket(peer, "a", :closed)
      waiting_id = create_ticket(peer, "b", :waiting)
      archived_id = create_ticket(peer, "c", :archived)
      open_id = create_ticket(peer, "d", :open)

      key = old_tickets_key(sort: [status: :asc, id: :asc], take: 3)

      # One status to the tabs, so sorted by id.
      open_ids = Enum.sort([open_id, waiting_id])

      for {version, page_ids} <- [
            {@order_version, Enum.concat(open_ids, [closed_id])},
            {@waiting_version, [archived_id | open_ids]}
          ] do
        {answer, _client} =
          peer
          |> connect_ticket_tab(version)
          |> SyncClient.subscribe(key, FirstTickets, :by_status, [])
          |> query_answer()

        assert %{"ids" => ^page_ids, "key" => ^key} = answer
      end
    end

    test "is answered with a count in the tab's order", %{peer: peer} do
      # Each status has another number of tickets, so a count tells which ones it's taken over.
      for {status, count} <- [archived: 1, open: 2, closed: 4, waiting: 8], _index <- 1..count do
        create_ticket(peer, "a", status)
      end

      key = old_tickets_key(cardinality: :count, filter: [{:status, :>, :open}])

      # The closed and the archived ones, then the closed ones alone.
      for {version, count} <- [{@order_version, 5}, {@waiting_version, 4}] do
        {answer, _client} =
          peer
          |> connect_ticket_tab(version)
          |> SyncClient.subscribe(key, FirstTickets, :count_past, [:open])
          |> query_answer()

        assert %{"key" => ^key, "n" => ^count} = answer
      end
    end
  end

  describe "an old tab of a reshaped type" do
    test "is filled with what the migration gives it", %{peer: peer} do
      leader_id = create_guide(peer, "Made")
      trip_id = create_trip(peer, %{leader_id: leader_id, status: :confirmed})

      {rows, after_rows} =
        peer
        |> connect_trip_tab()
        |> put_rows(Trip)

      assert [
               %{
                 "city" => "Ubud",
                 "driver_id" => ^leader_id,
                 "guide_id" => nil,
                 "id" => ^trip_id,
                 "leader_id" => ^leader_id,
                 "status" => "booked",
                 "title" => "Bali: Beach week"
               } = row
             ] = rows

      for name <- ["address_id", "area", "guides", "name"] do
        refute Map.has_key?(row, name)
      end

      filled = drain_fill(after_rows)

      assert {:timeout, _client} = SyncClient.next_frame(filled, "sync_reload", 200)
    end

    test "is told of a change under the names it has", %{peer: peer} do
      leader_id = create_guide(peer, "Made")
      trip_id = create_trip(peer, %{})

      filled =
        peer
        |> connect_trip_tab()
        |> drain_fill()

      update_trip(peer, trip_id, leader_id: leader_id, name: "Surf camp", status: :confirmed)

      {deltas, _client} = next_deltas(filled, Trip)

      assert %{
               "patch_entity" => [
                 %{
                   "driver_id" => ^leader_id,
                   "id" => ^trip_id,
                   "leader_id" => ^leader_id,
                   "status" => "booked",
                   "title" => "Bali: Surf camp"
                 } = patch
               ]
             } = deltas

      refute Map.has_key?(patch, "name")
    end

    test "isn't sent a row while it holds an enum value with none to show for it", %{peer: peer} do
      cancelled_id = create_trip(peer, %{name: "Cancelled", status: :cancelled})
      shown_id = create_trip(peer, %{name: "Shown"})

      {rows, after_rows} =
        peer
        |> connect_trip_tab()
        |> put_rows(Trip)

      assert [%{"id" => ^shown_id}] = rows

      filled = drain_fill(after_rows)

      update_trip(peer, shown_id, status: :cancelled)

      {drop, after_drop} = next_deltas(filled, Trip)

      assert drop == %{"unsync_entity" => [shown_id]}

      update_trip(peer, cancelled_id, status: :booked)

      {put, _client} = next_deltas(after_drop, Trip)

      assert %{
               "put_entity" => [
                 %{"id" => ^cancelled_id, "status" => "booked", "title" => "Bali: Cancelled"}
               ]
             } = put
    end

    test "is told of a change of the related row an attribute moved to", %{peer: peer} do
      address_id = create_address(peer, "Ubud")
      trip_id = create_trip(peer, %{address_id: address_id})

      filled =
        peer
        |> connect_trip_tab()
        |> drain_fill()

      rpc(peer, DB, :update!, [Address, address_id, [city: "Canggu"]])

      {deltas, _client} = next_deltas(filled, Trip)

      assert %{"patch_entity" => [%{"city" => "Canggu", "id" => ^trip_id}]} = deltas
    end

    test "is shown the only link of a widened to-one, and no row with several", %{peer: peer} do
      first_id = create_guide(peer, "Made")
      second_id = create_guide(peer, "Wayan")
      trip_id = create_trip(peer, %{})

      add_guide(peer, trip_id, first_id)

      {rows, after_rows} =
        peer
        |> connect_trip_tab()
        |> put_rows(Trip)

      assert [%{"guide_id" => ^first_id, "id" => ^trip_id}] = rows

      filled = drain_fill(after_rows)

      add_guide(peer, trip_id, second_id)

      {deltas, _client} = next_deltas(filled, Trip)

      assert deltas == %{"unsync_entity" => [trip_id]}
    end
  end
end
