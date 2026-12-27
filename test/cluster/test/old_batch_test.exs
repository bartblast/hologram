defmodule HologramClusterTests.OldBatchTest do
  # async: false - every scenario owns the whole migrations database, and the peers it boots.
  use HologramClusterTests.TestCase, async: false

  import HologramClusterTests.MigrationHelpers

  alias Hologram.DB
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.EntityOperations
  alias Hologram.DB.ModelHistory
  alias Hologram.Entity
  alias HologramClusterTests.Entities.Address
  alias HologramClusterTests.Entities.Contact
  alias HologramClusterTests.Entities.Item
  alias HologramClusterTests.Entities.Trip
  alias HologramClusterTests.HTTPClient

  # The point before the file that merges Contact's `first_name` and `last_name` into `full_name`.
  @contact_version "20261222120000000"

  # The point before the file that deletes Item's `memo`.
  @memo_version "20260820120000000"

  # The point before the file that renames Item's `parent` to `container`.
  @old_version "20260901120000000"

  # The point before the file that reshapes Trip and says what the tabs of this point get instead.
  @trip_version "20261203130000000"

  setup do
    reset_migrations_database!()

    :ok
  end

  # What a tab has from the page it loaded: the session's cookie, and the boot data in the markup.
  #
  # It's the first page request to a freshly booted production peer, which can take well over the
  # HTTP client's default wait, so it gets a longer one.
  defp load_tab(peer) do
    response = HTTPClient.get("http://127.0.0.1:#{peer.port}/sync", [], recv_timeout_ms: 30_000)

    [_full_match, boot_data_json] =
      Regex.run(
        ~r'<script[^>]* id="hologram-boot-data"[^>]*>(.*?)</script>'s,
        response.body
      )

    cookie =
      response.headers
      |> Enum.filter(fn {name, _value} -> name == "set-cookie" end)
      |> Enum.map_join("; ", fn {_name, value} -> hd(String.split(value, ";")) end)

    %{boot_data: Jason.decode!(boot_data_json), cookie: cookie}
  end

  # Posts the writes as a tab of the model at the given point does, and returns the answer, without
  # the digest of the sync tokens its rows' numbers were taken under, which a peer may or may not
  # know yet.
  defp post_old_batch(peer, writes, version \\ @old_version) do
    %{boot_data: boot_data, cookie: cookie} = load_tab(peer)

    batch = %{
      "actor_key" => nil,
      "batch_id" => Entity.generate_id(),
      "data_model_digest" => recorded_client_digest(version),
      "instance_id" => boot_data["instanceId"],
      "instance_token" => boot_data["instanceToken"],
      "replica_id" => boot_data["replicaId"],
      "replica_token" => boot_data["replicaToken"],
      "seq" => 1,
      "writes" => writes
    }

    response =
      HTTPClient.post_json("http://127.0.0.1:#{peer.port}/hologram/write", batch, [
        {"cookie", cookie},
        {"x-csrf-token", boot_data["csrfToken"]}
      ])

    assert response.status == 200

    response.body
    |> Jason.decode!()
    |> Map.delete("sync_tokens_digest")
  end

  # The history applied up to the point before the names are merged, for the contacts below.
  defp plant_contact_model do
    migrations()
    |> Enum.count(&(&1.version <= @contact_version))
    |> plant_applied_prefix!()
  end

  # A contact created an hour ago as Ann Lee under the model before the names were merged, then
  # changed by the given edits, each the minutes since it and the names it set. It's put in with the
  # oplog entries of those writes, before the peer boots and merges the names. The log has to start
  # well before an old write's stamp for the server to trust what it says.
  defp plant_contact(edits \\ [], manager_id \\ nil) do
    id = Entity.generate_id()
    created = {60, %{"first_name" => "Ann", "last_name" => "Lee"}}

    {names, revisions} =
      Enum.reduce([created | edits], {%{}, %{}}, fn {minutes, data}, {names, revisions} ->
        edited = Map.new(data, fn {name, _value} -> {name, minutes_ago(minutes)} end)

        {Map.merge(names, data), Map.merge(revisions, edited)}
      end)

    statement = """
    INSERT INTO "hologram_data"."entities_contact"
      ("id", "first_name", "last_name", "manager_id", "created_at", "server_created_at",
       "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
    VALUES ($1, $2, $3, $4, now(), now(), 0, now(), 0, now(), $5)
    """

    params = [
      Codec.encode(id, :id),
      names["first_name"],
      names["last_name"],
      manager_id && Codec.encode(manager_id, :id),
      revisions
    ]

    digest = recorded_digest(@contact_version)

    with_migrations_db(fn ->
      {:ok, _result} = Connection.query(statement, params)

      model_id = ModelHistory.model_id(digest)

      log_contact_write(id, model_id, "create", created)
      Enum.each(edits, &log_contact_write(id, model_id, "update", &1))
    end)

    id
  end

  # Inserted by hand, as `Hologram.DB.Oplog.append/1` writes under the running model alone.
  defp log_contact_write(id, model_id, op, {minutes, data}) do
    statement = """
    INSERT INTO "hologram_system"."oplog"
      ("authority", "data_model_id", "entity_id", "entity_type", "new_data", "op",
       "server_written_at", "written_at")
    VALUES ('rules', $1, $2, $3::text::"hologram_system"."oplog_entity_type_$enum", $4,
            $5::text::"hologram_system"."oplog_op_$enum", $6, $6)
    """

    written_at =
      minutes
      |> minutes_ago()
      |> DateTime.from_unix!(:microsecond)

    params = [
      model_id,
      Codec.encode(id, :id),
      Codec.encode_enum_value(Contact),
      data,
      op,
      Codec.encode(written_at, :datetime)
    ]

    {:ok, _result} = Connection.query(statement, params)
  end

  # The migration applies to rows written under the old model, so they're put in as that model's
  # table holds them, before the peer boots: the entity module already has the new name.
  defp plant_old_item(slug, parent_id, revisions) do
    id = Entity.generate_id()

    statement = """
    INSERT INTO "hologram_data"."entities_item"
      ("id", "slug", "title", "parent_id", "created_at", "server_created_at", "server_created_seq",
       "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
    VALUES ($1, $2, $2, $3, now(), now(), 0, now(), 0, now(), $4)
    """

    params = [
      Codec.encode(id, :id),
      slug,
      parent_id && Codec.encode(parent_id, :id),
      revisions
    ]

    with_migrations_db(fn -> {:ok, _result} = Connection.query(statement, params) end)

    id
  end

  # Everything the scenarios of a renamed column start from: the history applied up to the old
  # point, a toy in a box, its `parent_id` set at the given revision, and another box to move it to.
  defp plant_toy_in_box(revision) do
    migrations()
    |> Enum.count(&(&1.version <= @old_version))
    |> plant_applied_prefix!()

    box_id = plant_old_item("box", nil, %{})
    other_box_id = plant_old_item("other_box", nil, %{})
    toy_id = plant_old_item("toy", box_id, %{"parent_id" => revision})

    %{box_id: box_id, other_box_id: other_box_id, toy_id: toy_id}
  end

  # A trip a tab of the model before it was reshaped holds as "Bali: Beach week" in Ubud, booked.
  defp create_trip(peer) do
    address = rpc(peer, DB, :create!, [Address.new(%{city: "Ubud"})])

    new_trip =
      Trip.new(%{address_id: address.id, area: "Bali", name: "Beach week", status: :confirmed})

    trip = rpc(peer, DB, :create!, [new_trip])

    # Read again, as a created row comes back without what the database gives it.
    %{address: stored_address(peer, address.id), trip: stored_trip(peer, trip.id)}
  end

  # The stamp of a write made the given number of minutes ago.
  defp minutes_ago(minutes), do: stamp(minutes * 60_000)

  defp stamp(age_ms \\ 0), do: System.os_time(:microsecond) - age_ms * 1000

  defp stored_address(peer, id), do: rpc(peer, EntityOperations, :get, [Address, id])

  defp stored_contact(peer, id), do: rpc(peer, EntityOperations, :get, [Contact, id])

  defp stored_item(peer, id), do: rpc(peer, EntityOperations, :get, [Item, id])

  defp stored_trip(peer, id), do: rpc(peer, EntityOperations, :get, [Trip, id])

  # Based on the revisions the contact was created with, as its tab went offline right after.
  defp update_contact(id, data, minutes) do
    %{
      "op" => "update",
      "entity_type" => inspect(Contact),
      "entity_id" => id,
      "new_data" => data,
      "base_revisions" => Map.new(data, fn {name, _value} -> {name, minutes_ago(60)} end),
      "stamp" => minutes_ago(minutes)
    }
  end

  defp update_parent(id, parent_id, base_revision, stamp) do
    %{
      "op" => "update",
      "entity_type" => inspect(Item),
      "entity_id" => id,
      "new_data" => %{"parent_id" => parent_id},
      "base_revisions" => %{"parent_id" => base_revision},
      "stamp" => stamp
    }
  end

  # Based on the revisions the tab has: a value made from others has the highest of theirs.
  defp update_trip(%{address: address, trip: trip}, data) do
    trip_revisions = trip.__meta__.revisions

    revisions = %{
      "city" => address.__meta__.revisions.city,
      "status" => trip_revisions.status,
      "title" => max(trip_revisions.area, trip_revisions.name)
    }

    base_revisions = Map.take(revisions, Map.keys(data))

    highest =
      base_revisions
      |> Map.values()
      |> Enum.max()

    %{
      "op" => "update",
      "entity_type" => inspect(Trip),
      "entity_id" => trip.id,
      "new_data" => data,
      "base_revisions" => base_revisions,
      "stamp" => max(stamp(), highest + 1)
    }
  end

  test "an old create lands under the names the model has now" do
    peer = start_migration_peer(1)

    box_id = Entity.generate_id()
    toy_id = Entity.generate_id()

    box = %{
      "op" => "create",
      "entity_type" => inspect(Item),
      "entity_id" => box_id,
      "new_data" => %{"parent_id" => nil, "slug" => "box", "title" => "Box"},
      "stamp" => stamp()
    }

    toy = %{
      "op" => "create",
      "entity_type" => inspect(Item),
      "entity_id" => toy_id,
      "new_data" => %{"parent_id" => box_id, "slug" => "toy", "title" => "Toy"},
      "stamp" => stamp()
    }

    assert post_old_batch(peer, [box, toy]) == %{
             "status" => "confirmed",
             "overridden_values" => %{},
             "replacement_values" => %{}
           }

    assert %Item{container_id: ^box_id, slug: "toy", title: "Toy"} = stored_item(peer, toy_id)
  end

  test "an old update based on the stored revision wins a column renamed since" do
    revision = stamp(60_000)
    %{other_box_id: other_box_id, toy_id: toy_id} = plant_toy_in_box(revision)

    peer = start_migration_peer(1)
    update = update_parent(toy_id, other_box_id, revision, stamp())

    assert post_old_batch(peer, [update]) == %{
             "status" => "confirmed",
             "overridden_values" => %{},
             "replacement_values" => %{}
           }

    assert stored_item(peer, toy_id).container_id == other_box_id
  end

  test "an old update with a stale revision and an older stamp loses a column renamed since" do
    revision = stamp(60_000)
    %{box_id: box_id, other_box_id: other_box_id, toy_id: toy_id} = plant_toy_in_box(revision)

    peer = start_migration_peer(1)
    update = update_parent(toy_id, other_box_id, stamp(180_000), stamp(120_000))

    answer = post_old_batch(peer, [update])

    assert answer["status"] == "confirmed"
    assert answer["overridden_values"] == %{"0" => %{"parent_id" => other_box_id}}

    # The row standing in its place is spelled as the tab's model has it.
    assert answer["replacement_values"]["0"]["parent_id"] == box_id
    assert answer["replacement_values"]["0"]["$revisions"] == %{"parent_id" => revision}
    refute Map.has_key?(answer["replacement_values"]["0"], "container_id")

    assert stored_item(peer, toy_id).container_id == box_id
  end

  test "an old create lands without a deleted attribute, whose value the answer gives back" do
    peer = start_migration_peer(1)

    toy_id = Entity.generate_id()

    toy = %{
      "op" => "create",
      "entity_type" => inspect(Item),
      "entity_id" => toy_id,
      "new_data" => %{
        "memo" => "From the attic",
        "parent_id" => nil,
        "slug" => "toy",
        "title" => "Toy"
      },
      "stamp" => stamp()
    }

    assert post_old_batch(peer, [toy], @memo_version) == %{
             "status" => "confirmed",
             "overridden_values" => %{},
             "replacement_values" => %{},
             "untranslated_values" => %{"0" => %{"memo" => "From the attic"}}
           }

    assert %Item{slug: "toy", title: "Toy"} = stored_item(peer, toy_id)
  end

  test "an old update sending back what its tab was given leaves the real values" do
    peer = start_migration_peer(1)
    %{address: address, trip: trip} = held = create_trip(peer)

    # As a form saving all its fields does, with the title alone changed.
    update =
      update_trip(held, %{"city" => "Ubud", "status" => "booked", "title" => "Bali: Surf camp"})

    # What's named as overridden goes back to the value the tab held.
    assert post_old_batch(peer, [update], @trip_version) == %{
             "status" => "confirmed",
             "overridden_values" => %{"0" => %{"city" => "Ubud", "status" => "booked"}},
             "replacement_values" => %{}
           }

    assert %Trip{area: "Bali", name: "Surf camp", status: :confirmed} =
             stored_trip = stored_trip(peer, trip.id)

    assert stored_trip.address_id == address.id

    # Not written again with the same value either.
    assert stored_trip.__meta__.revisions.status == trip.__meta__.revisions.status
    assert stored_address(peer, address.id) == address
  end

  test "an old update's changed values land in the fields they're made from now" do
    peer = start_migration_peer(1)
    %{trip: trip} = held = create_trip(peer)
    update = update_trip(held, %{"status" => "draft", "title" => "Java: Surf camp"})

    assert post_old_batch(peer, [update], @trip_version) == %{
             "status" => "confirmed",
             "overridden_values" => %{},
             "replacement_values" => %{}
           }

    assert %Trip{area: "Java", name: "Surf camp", status: :draft} = stored_trip(peer, trip.id)
  end

  test "an old update's value given from a related row lands in that row" do
    peer = start_migration_peer(1)
    %{address: address, trip: trip} = held = create_trip(peer)
    update = update_trip(held, %{"city" => "Canggu"})

    assert post_old_batch(peer, [update], @trip_version) == %{
             "status" => "confirmed",
             "overridden_values" => %{},
             "replacement_values" => %{}
           }

    assert stored_address(peer, address.id).city == "Canggu"
    assert stored_trip(peer, trip.id) == trip
  end

  test "an old update of one of two merged names keeps the other one" do
    plant_contact_model()
    id = plant_contact()

    peer = start_migration_peer(1)
    update = update_contact(id, %{"first_name" => "Beth"}, 30)

    assert post_old_batch(peer, [update], @contact_version) == %{
             "status" => "confirmed",
             "overridden_values" => %{},
             "replacement_values" => %{}
           }

    assert stored_contact(peer, id).full_name == "Beth Lee"
  end

  test "old updates of two tabs, each of one merged name, both land, whichever comes first" do
    plant_contact_model()

    first_name = {%{"first_name" => "Beth"}, 30}
    last_name = {%{"last_name" => "Moss"}, 25}

    planted =
      for edits <- [[first_name, last_name], [last_name, first_name]] do
        {plant_contact(), edits}
      end

    peer = start_migration_peer(1)

    for {id, edits} <- planted do
      for {data, minutes} <- edits do
        assert post_old_batch(peer, [update_contact(id, data, minutes)], @contact_version) == %{
                 "status" => "confirmed",
                 "overridden_values" => %{},
                 "replacement_values" => %{}
               }
      end

      assert stored_contact(peer, id).full_name == "Beth Moss"
    end
  end

  test "an old update of merged names loses the one edited after it before the migration" do
    plant_contact_model()
    id = plant_contact([{20, %{"first_name" => "Beth"}}])

    peer = start_migration_peer(1)
    update = update_contact(id, %{"first_name" => "Cara", "last_name" => "Moss"}, 30)
    answer = post_old_batch(peer, [update], @contact_version)

    assert answer["status"] == "confirmed"
    assert answer["overridden_values"] == %{"0" => %{"first_name" => "Cara"}}

    assert stored_contact(peer, id).full_name == "Beth Moss"
  end

  test "an old create gets a value made from its related row's names the migration deleted" do
    plant_contact_model()
    manager_id = plant_contact()

    peer = start_migration_peer(1)
    id = Entity.generate_id()

    create = %{
      "op" => "create",
      "entity_type" => inspect(Contact),
      "entity_id" => id,
      "new_data" => %{"first_name" => "Beth", "last_name" => "Moss", "manager_id" => manager_id},
      "stamp" => minutes_ago(30)
    }

    assert post_old_batch(peer, [create], @contact_version) == %{
             "status" => "confirmed",
             "overridden_values" => %{},
             "replacement_values" => %{}
           }

    assert %Contact{full_name: "Beth Moss", manager_name: "Ann Lee"} = stored_contact(peer, id)
  end

  # The manager's edit makes the name the migration gives the contact newer than the delete.
  test "an old delete lands when only the migration changed the row after it" do
    plant_contact_model()
    manager_id = plant_contact([{20, %{"first_name" => "Beth"}}])
    id = plant_contact([], manager_id)

    peer = start_migration_peer(1)

    assert stored_contact(peer, id).manager_name == "Beth Lee"

    delete = %{
      "op" => "delete",
      "entity_type" => inspect(Contact),
      "entity_id" => id,
      "base_revisions" => %{"first_name" => minutes_ago(60), "last_name" => minutes_ago(60)},
      "stamp" => minutes_ago(30)
    }

    assert post_old_batch(peer, [delete], @contact_version) == %{
             "status" => "confirmed",
             "overridden_values" => %{},
             "replacement_values" => %{}
           }

    assert stored_contact(peer, id) == nil
    assert stored_contact(peer, manager_id).full_name == "Beth Lee"
  end
end
