defmodule HologramClusterTests.OldBatchTest do
  # async: false - every scenario owns the whole migrations database, and the peers it boots.
  use HologramClusterTests.TestCase, async: false

  import HologramClusterTests.MigrationHelpers

  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.EntityOperations
  alias Hologram.Entity
  alias HologramClusterTests.Entities.Item
  alias HologramClusterTests.HTTPClient

  # The point before the file that deletes Item's `memo`.
  @memo_version "20260820120000"

  # The point before the file that renames Item's `parent` to `container`.
  @old_version "20260901120000"

  setup do
    reset_migrations_database!()

    :ok
  end

  # What a tab has from the page it loaded: the session's cookie, and the boot data in the markup.
  defp load_tab(peer) do
    response = HTTPClient.get("http://127.0.0.1:#{peer.port}/sync")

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
      "actor_user_id" => nil,
      "batch_id" => Entity.generate_id(),
      "data_model_digest" => recorded_digest(version),
      "instance_id" => boot_data["instanceId"],
      "replica_id" => boot_data["replicaId"],
      "replica_token" => boot_data["replicaToken"],
      "seq" => 1,
      "writes" => writes
    }

    response =
      HTTPClient.post_json("http://127.0.0.1:#{peer.port}/hologram/mutation", batch, [
        {"cookie", cookie},
        {"x-csrf-token", boot_data["csrfToken"]}
      ])

    assert response.status == 200

    response.body
    |> Jason.decode!()
    |> Map.delete("sync_tokens_digest")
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

  defp stamp(age_ms \\ 0), do: System.os_time(:microsecond) - age_ms * 1000

  defp stored_item(peer, id), do: rpc(peer, EntityOperations, :get, [Item, id])

  defp update_parent(id, parent_id, based_on_revision, stamp) do
    %{
      "op" => "update",
      "type" => inspect(Item),
      "id" => id,
      "data" => %{"parent_id" => parent_id},
      "based_on" => %{"parent_id" => based_on_revision},
      "stamp" => stamp
    }
  end

  test "an old create lands under the names the model has now" do
    peer = start_migration_peer(1)

    box_id = Entity.generate_id()
    toy_id = Entity.generate_id()

    box = %{
      "op" => "create",
      "type" => inspect(Item),
      "id" => box_id,
      "data" => %{"parent_id" => nil, "slug" => "box", "title" => "Box"},
      "stamp" => stamp()
    }

    toy = %{
      "op" => "create",
      "type" => inspect(Item),
      "id" => toy_id,
      "data" => %{"parent_id" => box_id, "slug" => "toy", "title" => "Toy"},
      "stamp" => stamp()
    }

    assert post_old_batch(peer, [box, toy]) == %{
             "status" => "confirmed",
             "dropped" => %{},
             "kept" => %{}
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
             "dropped" => %{},
             "kept" => %{}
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
    assert answer["dropped"] == %{"0" => %{"parent_id" => other_box_id}}

    # The row standing in its place is spelled as the tab's model has it.
    assert answer["kept"]["0"]["parent_id"] == box_id
    assert answer["kept"]["0"]["$revisions"] == %{"parent_id" => revision}
    refute Map.has_key?(answer["kept"]["0"], "container_id")

    assert stored_item(peer, toy_id).container_id == box_id
  end

  test "an old create lands without a deleted attribute, whose value the answer gives back" do
    peer = start_migration_peer(1)

    toy_id = Entity.generate_id()

    toy = %{
      "op" => "create",
      "type" => inspect(Item),
      "id" => toy_id,
      "data" => %{
        "memo" => "From the attic",
        "parent_id" => nil,
        "slug" => "toy",
        "title" => "Toy"
      },
      "stamp" => stamp()
    }

    assert post_old_batch(peer, [toy], @memo_version) == %{
             "status" => "confirmed",
             "dropped" => %{},
             "kept" => %{},
             "left_out" => %{"0" => %{"memo" => "From the attic"}}
           }

    assert %Item{slug: "toy", title: "Toy"} = stored_item(peer, toy_id)
  end
end
