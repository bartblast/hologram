defmodule Hologram.Migration.LogEntriesTest do
  # The log entries a migration file writes for the values it changes or removes, beside the ones of
  # its create backfills (see Hologram.Migration.ExtractTest). The scratch tier, since the rows have
  # to be there before the file applies, committed, as an app's are.
  #
  # async: false - every module of the scratch tier opens raw sessions beside its scratch
  # connection.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import Hologram.Migrator, only: [run: 3]

  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.Entity.Model
  alias Hologram.Migration.Value

  @context %{
    otp_app: "hologram",
    env: "test",
    hologram_version: "0.5.0"
  }

  @old_moment ~U[2020-01-01 00:00:00.000000Z]

  setup %{scratch: scratch} do
    create =
      migration("20260813091522000", [
        %{op: :create_entity_type, entity_type: MyApp.User, line: 2},
        attribute(MyApp.User, :nick, :string, optional: true),
        %{op: :create_entity_type, entity_type: MyApp.Trip, line: 3},
        attribute(MyApp.Trip, :code, :string, optional: true),
        attribute(MyApp.Trip, :seats, :integer, optional: true),
        to_one(MyApp.Trip, :owner, MyApp.User, optional: true),
        to_one(MyApp.Trip, :riders, [MyApp.User], [])
      ])

    first_model = Model.fold(Model.empty(), create.ops)

    route(scratch, fn -> assert run([create], first_model, @context) == :ok end)

    [create: create, first_model: first_model]
  end

  defp apply_file(%{create: create, first_model: first_model}, ops) do
    file = migration("20260813142237000", ops)

    run([create, file], Model.fold(first_model, file.ops), @context)
  end

  # Applies a file of the given ops first, then the given function's rows, then a file of the given
  # later ops, and returns what the function returned.
  defp apply_files(%{create: create, first_model: first_model}, ops, insert_rows, later_ops) do
    file = migration("20260813110000000", ops)
    later_file = migration("20260813142237000", later_ops)
    model = Model.fold(first_model, file.ops)

    assert run([create, file], model, @context) == :ok

    inserted = insert_rows.()

    assert run([create, file, later_file], Model.fold(model, later_file.ops), @context) == :ok

    inserted
  end

  # The Elixir fn of a fill, called on each row.
  @spec shout(String.t() | nil) :: String.t() | nil
  def shout(nil), do: nil

  def shout(nick), do: String.upcase(nick)

  defp attribute(entity, name, type, opts) do
    %{op: :add_attribute, entity_type: entity, name: name, type: type, opts: opts, line: 4}
  end

  defp delete_entity_type(entity) do
    %{op: :delete_entity_type, entity_type: entity, line: 13}
  end

  defp delete_attribute(entity, name) do
    %{op: :delete_attribute, entity_type: entity, name: name, line: 10}
  end

  defp delete_relationship(entity, name) do
    %{op: :delete_relationship, entity_type: entity, name: name, line: 11}
  end

  defp entries do
    for entry <- log(), do: {entry.op, entry.entity_type, entry.entity_id, entry.old_data}
  end

  # The logged entries as the grants they delete, each with the labels it held.
  defp grant_deletes do
    for {"delete", "Hologram.Auth.RoleGrant", id, old_data} <- entries() do
      {id, old_data["entity_type"], old_data["role"]}
    end
  end

  defp id_text(id), do: Codec.decode(id, :id)

  defp insert_grant(user_id, entity_type \\ "MyApp.Trip", role \\ "editor") do
    insert_row("hologram_role_grant", user_id: user_id, role: role, entity_type: entity_type)
  end

  defp insert_pair(join_table \\ "my_app_trip_riders_$join", source_id, target_id) do
    {:ok, _result} =
      Connection.query(
        ~s|INSERT INTO "hologram_data"."#{join_table}" ("source_id", "target_id") VALUES ($1, $2)|,
        [source_id, target_id]
      )

    :ok
  end

  defp pair_removal(trip_id, user_id) do
    {"delete_relationship", "MyApp.Trip", trip_id,
     %{"relationship" => "riders", "target_id" => id_text(user_id)}}
  end

  # Inserts the given number of trips, each holding the given user as its rider, in one statement
  # each, and returns the trip ids in the order of the table.
  defp insert_riding_trips(count, user_id) do
    moment = "'#{DateTime.to_iso8601(@old_moment)}'"

    {:ok, _result} =
      Connection.query(
        ~s|INSERT INTO "hologram_data"."my_app_trip" ("id", "created_at", "server_created_at", | <>
          ~s|"server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", | <>
          ~s|"$revisions") SELECT gen_random_uuid(), #{moment}, #{moment}, 1000000, #{moment}, | <>
          ~s|1000000, #{moment}, '{}' FROM generate_series(1, $1)|,
        [count]
      )

    {:ok, %{rows: rows}} =
      Connection.query(
        ~s|INSERT INTO "hologram_data"."my_app_trip_riders_$join" ("source_id", "target_id") | <>
          ~s|SELECT "id", $1 FROM "hologram_data"."my_app_trip" RETURNING "source_id"|,
        [user_id]
      )

    Enum.sort(for [id] <- rows, do: id)
  end

  defp insert_row(table, values) do
    columns = Enum.map_join(values, fn {name, _value} -> ~s(, "#{name}") end)
    params = Enum.map(values, fn {_name, value} -> value end)
    placeholders = Enum.map_join(1..length(values)//1, fn position -> ", $#{position}" end)
    moment = "'#{DateTime.to_iso8601(@old_moment)}'"

    {:ok, %{rows: [[id]]}} =
      Connection.query(
        ~s|INSERT INTO "hologram_data"."#{table}" ("id"#{columns}, "created_at", | <>
          ~s|"server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", | <>
          ~s|"updated_at", "$revisions") VALUES (gen_random_uuid()#{placeholders}, #{moment}, | <>
          ~s|#{moment}, 1000000, #{moment}, 1000000, #{moment}, '{}') RETURNING "id"|,
        params
      )

    id
  end

  # Inserts the given number of users, each holding the viewer role on every trip.
  defp insert_viewers(count) do
    moment = "'#{DateTime.to_iso8601(@old_moment)}'"
    times = "#{moment}, #{moment}, 1000000, #{moment}, 1000000, #{moment}, '{}'"

    columns =
      ~s|"created_at", "server_created_at", "server_created_seq", "server_updated_at", | <>
        ~s|"server_updated_seq", "updated_at", "$revisions"|

    {:ok, _users} =
      Connection.query(
        ~s|INSERT INTO "hologram_data"."my_app_user" ("id", #{columns}) | <>
          ~s|SELECT gen_random_uuid(), #{times} FROM generate_series(1, $1)|,
        [count]
      )

    {:ok, _grants} =
      Connection.query(
        ~s|INSERT INTO "hologram_data"."hologram_role_grant" | <>
          ~s|("id", "user_id", "role", "entity_type", #{columns}) | <>
          ~s|SELECT gen_random_uuid(), "id", 'viewer', 'MyApp.Trip', #{times} | <>
          ~s|FROM "hologram_data"."my_app_user"|
      )

    :ok
  end

  defp log do
    {:ok, %{rows: rows}} =
      Connection.query(
        ~s|SELECT "seq", "op", "entity_type", "entity_id", "new_data", "old_data", | <>
          ~s|encode("digest", 'hex'), "actor_id", "authority", "replica_id", "write_batch_seq", | <>
          ~s|"job_id", "written_at", "server_written_at" | <>
          ~s|FROM "hologram_system"."oplog" | <>
          ~s|LEFT JOIN "hologram_system"."data_model" ON "data_model"."id" = "data_model_id" | <>
          ~s|ORDER BY "seq"|
      )

    for [
          seq,
          op,
          entity_type,
          entity_id,
          new_data,
          old_data,
          data_model_digest,
          actor_id,
          authority,
          replica_id,
          write_batch_seq,
          job_id,
          written_at,
          server_written_at
        ] <- rows do
      %{
        actor_id: actor_id,
        authority: authority,
        data_model_digest: data_model_digest,
        entity_id: entity_id,
        entity_type: entity_type,
        job_id: job_id,
        new_data: new_data,
        old_data: old_data,
        op: op,
        replica_id: replica_id,
        seq: seq,
        server_written_at: server_written_at,
        write_batch_seq: write_batch_seq,
        written_at: written_at
      }
    end
  end

  defp fills do
    for entry <- log(), entry.op == "update" do
      {entry.entity_type, entry.entity_id, entry.new_data, entry.old_data}
    end
  end

  defp migration(version, ops) do
    %{version: version, path: "app/migrations/#{version}.ex", ops: ops}
  end

  defp removals do
    for entry <- log(), do: {entry.entity_type, entry.entity_id, entry.new_data, entry.old_data}
  end

  # The times an app delete's entry holds, each encoded as Oplog encodes a system attribute's value.
  defp old_times do
    moment = Codec.encode_json(@old_moment, :datetime)

    Map.new(~w(created_at server_created_at server_updated_at updated_at), &{&1, moment})
  end

  defp rename_attribute(entity, from, to) do
    %{op: :rename_attribute, entity_type: entity, from: from, to: to, line: 12}
  end

  defp row_numbers(table) do
    {:ok, %{rows: rows}} =
      Connection.query(
        ~s|SELECT "id", "server_updated_seq", "server_updated_at", "updated_at", "$revisions" | <>
          ~s|FROM "hologram_data"."#{table}" ORDER BY "id"|
      )

    rows
  end

  defp table_columns(table) do
    {:ok, %{rows: rows}} =
      Connection.query(
        "SELECT column_name FROM information_schema.columns " <>
          "WHERE table_schema = 'hologram_data' AND table_name = $1",
        [table]
      )

    List.flatten(rows)
  end

  defp tighten(entity, name, backfill) do
    %{
      op: :update_attribute,
      entity_type: entity,
      name: name,
      changes: [optional: false, backfill: backfill],
      line: 9
    }
  end

  defp to_one(entity, name, target, opts) do
    %{op: :add_relationship, entity_type: entity, name: name, type: target, opts: opts, line: 7}
  end

  describe "run/3, a dropped field" do
    test "logs an update per row that held a value, under the model before the file",
         %{first_model: first_model, scratch: scratch} = context do
      route(scratch, fn ->
        user_id = insert_row("my_app_user", nick: "zoe", "nick_$sort": "zoe")
        insert_row("my_app_user", nick: nil)
        numbers = row_numbers("my_app_user")

        assert apply_file(context, [delete_attribute(MyApp.User, :nick)]) == :ok

        assert [entry] = log()

        assert %{
                 actor_id: nil,
                 authority: "migration",
                 data_model_digest: digest,
                 entity_id: ^user_id,
                 entity_type: "MyApp.User",
                 job_id: nil,
                 new_data: new_data,
                 old_data: old_data,
                 op: "update",
                 replica_id: nil,
                 seq: seq,
                 server_written_at: written_at,
                 write_batch_seq: nil,
                 written_at: written_at
               } = entry

        assert new_data == %{}
        assert old_data == %{"nick" => "zoe"}
        assert digest == Model.digest(first_model)
        refute seq == 1_000_000
        assert row_numbers("my_app_user") == numbers
      end)
    end

    test "logs a dropped to-one under its reference field", %{scratch: scratch} = context do
      route(scratch, fn ->
        user_id = insert_row("my_app_user", nick: "zoe")
        trip_id = insert_row("my_app_trip", owner_id: user_id)
        insert_row("my_app_trip", code: "a")

        assert apply_file(context, [delete_relationship(MyApp.Trip, :owner)]) == :ok

        assert removals() == [
                 {"MyApp.Trip", trip_id, %{}, %{"owner_id" => id_text(user_id)}}
               ]
      end)
    end

    test "logs one update per row for all the fields a file drops on its type",
         %{scratch: scratch} = context do
      ops = [
        delete_attribute(MyApp.Trip, :code),
        delete_attribute(MyApp.Trip, :seats),
        delete_relationship(MyApp.Trip, :owner)
      ]

      route(scratch, fn ->
        user_id = insert_row("my_app_user", nick: "zoe")
        full_id = insert_row("my_app_trip", code: "a", seats: 4, owner_id: user_id)
        partial_id = insert_row("my_app_trip", seats: 2)

        assert apply_file(context, ops) == :ok

        assert Enum.sort(removals()) ==
                 Enum.sort([
                   {"MyApp.Trip", full_id, %{},
                    %{"code" => "a", "owner_id" => id_text(user_id), "seats" => 4}},
                   {"MyApp.Trip", partial_id, %{}, %{"seats" => 2}}
                 ])
      end)
    end

    test "names a field renamed then dropped by the name it had before the file",
         %{scratch: scratch} = context do
      ops = [
        rename_attribute(MyApp.User, :nick, :handle),
        delete_attribute(MyApp.User, :handle)
      ]

      route(scratch, fn ->
        user_id = insert_row("my_app_user", nick: "zoe")

        assert apply_file(context, ops) == :ok

        assert removals() == [{"MyApp.User", user_id, %{}, %{"nick" => "zoe"}}]
      end)
    end

    test "logs nothing for a field the file adds and drops again",
         %{scratch: scratch} = context do
      ops = [
        attribute(MyApp.User, :mood, :string, backfill: "calm"),
        delete_attribute(MyApp.User, :mood)
      ]

      route(scratch, fn ->
        insert_row("my_app_user", nick: "zoe")

        assert apply_file(context, ops) == :ok

        assert log() == []
      end)
    end

    test "takes its entries back when a later op of the file is refused",
         %{scratch: scratch} = context do
      ops = [
        delete_attribute(MyApp.User, :nick),
        %{
          op: :update_attribute,
          entity_type: MyApp.Trip,
          name: :code,
          changes: [optional: false],
          line: 9
        }
      ]

      route(scratch, fn ->
        insert_row("my_app_user", nick: "zoe")
        insert_row("my_app_trip", code: nil)

        assert_raise RuntimeError, fn -> apply_file(context, ops) end

        assert log() == []
      end)
    end
  end

  describe "run/3, a deleted entity type" do
    test "logs what an app delete of each row logs, its pairs ahead of it",
         %{first_model: first_model, scratch: scratch} = context do
      route(scratch, fn ->
        user_ids =
          Enum.sort([insert_row("my_app_user", nick: "a"), insert_row("my_app_user", [])])

        coded_id = insert_row("my_app_trip", code: "x", owner_id: hd(user_ids))
        seated_id = insert_row("my_app_trip", seats: 3)

        user_ids
        |> Enum.reverse()
        |> Enum.each(&insert_pair(coded_id, &1))

        assert apply_file(context, [delete_entity_type(MyApp.Trip)]) == :ok

        coded =
          Map.merge(old_times(), %{
            "code" => "x",
            "owner_id" => id_text(hd(user_ids)),
            "seats" => nil
          })

        seated = Map.merge(old_times(), %{"code" => nil, "owner_id" => nil, "seats" => 3})

        coded_entries = [
          pair_removal(coded_id, Enum.at(user_ids, 0)),
          pair_removal(coded_id, Enum.at(user_ids, 1)),
          {"delete", "MyApp.Trip", coded_id, coded}
        ]

        seated_entries = [{"delete", "MyApp.Trip", seated_id, seated}]

        assert entries() ==
                 if(coded_id < seated_id,
                   do: coded_entries ++ seated_entries,
                   else: seated_entries ++ coded_entries
                 )

        assert Enum.all?(log(), &(&1.data_model_digest == Model.digest(first_model)))
        assert Enum.all?(log(), &(&1.new_data == nil and &1.authority == "migration"))
      end)
    end

    test "logs nothing for an empty table", %{scratch: scratch} = context do
      route(scratch, fn ->
        assert apply_file(context, [delete_entity_type(MyApp.Trip)]) == :ok

        assert log() == []
      end)
    end

    test "names a type renamed then deleted as it stood before the file",
         %{scratch: scratch} = context do
      ops = [
        %{op: :rename_entity_type, from: MyApp.Trip, to: MyApp.Journey, line: 12},
        delete_entity_type(MyApp.Journey)
      ]

      route(scratch, fn ->
        trip_id = insert_row("my_app_trip", code: "x")

        assert apply_file(context, ops) == :ok

        assert [{"delete", "MyApp.Trip", ^trip_id, _old_data}] = entries()
      end)
    end

    # The rename puts the drops in chunks of their own, so the field's drop renders on its own.
    test "logs only the deletes for a type and its field the file deletes",
         %{scratch: scratch} = context do
      ops = [
        delete_attribute(MyApp.Trip, :code),
        rename_attribute(MyApp.Trip, :seats, :places),
        delete_entity_type(MyApp.Trip)
      ]

      route(scratch, fn ->
        trip_id = insert_row("my_app_trip", code: "x")

        assert apply_file(context, ops) == :ok

        assert [{"delete", "MyApp.Trip", ^trip_id, %{"code" => "x"}}] = entries()
      end)
    end

    test "logs the deletes of a type the file deletes and creates again",
         %{scratch: scratch} = context do
      ops = [
        delete_entity_type(MyApp.Trip),
        %{op: :create_entity_type, entity_type: MyApp.Trip, line: 14},
        attribute(MyApp.Trip, :code, :string, optional: true)
      ]

      route(scratch, fn ->
        trip_id = insert_row("my_app_trip", code: "x")

        assert apply_file(context, ops) == :ok

        assert [{"delete", "MyApp.Trip", ^trip_id, %{"code" => "x"}}] = entries()
      end)
    end

    test "logs the updates of a to-one dropped ahead of the type it pointed at",
         %{scratch: scratch} = context do
      ops = [
        delete_relationship(MyApp.Trip, :owner),
        delete_relationship(MyApp.Trip, :riders),
        delete_entity_type(MyApp.User)
      ]

      route(scratch, fn ->
        user_id = insert_row("my_app_user", nick: "a")
        trip_id = insert_row("my_app_trip", owner_id: user_id)
        insert_pair(trip_id, user_id)

        assert apply_file(context, ops) == :ok

        assert [
                 {"update", "MyApp.Trip", ^trip_id, %{"owner_id" => _owner_id}},
                 {"delete_relationship", "MyApp.Trip", ^trip_id, _pair},
                 {"delete", "MyApp.User", ^user_id, %{"nick" => "a"}}
               ] = entries()
      end)
    end
  end

  # Beside the entries, the recreated type starts empty: the rows of the type the file deleted
  # don't carry over into the one it creates under the same name.
  describe "run/3, an entity type deleted and created again" do
    test "leaves the recreated entity type with no rows", %{scratch: scratch} = context do
      ops = [
        delete_entity_type(MyApp.Trip),
        %{op: :create_entity_type, entity_type: MyApp.Trip, line: 14},
        attribute(MyApp.Trip, :fare, :integer, optional: true)
      ]

      route(scratch, fn ->
        insert_row("my_app_trip", code: "a")
        insert_row("my_app_trip", code: "b")

        assert apply_file(context, ops) == :ok

        assert row_numbers("my_app_trip") == []

        columns = table_columns("my_app_trip")

        assert "fare" in columns
        refute "code" in columns
      end)
    end

    test "adds a required attribute to the recreated entity type without a value for the old rows",
         %{scratch: scratch} = context do
      ops = [
        delete_entity_type(MyApp.Trip),
        %{op: :create_entity_type, entity_type: MyApp.Trip, line: 14},
        attribute(MyApp.Trip, :fare, :integer, [])
      ]

      route(scratch, fn ->
        insert_row("my_app_trip", code: "a")
        insert_row("my_app_trip", code: "b")

        assert apply_file(context, ops) == :ok

        assert row_numbers("my_app_trip") == []
      end)
    end

    test "leaves no rows with a rename between the delete and the create",
         %{scratch: scratch} = context do
      ops = [
        delete_entity_type(MyApp.Trip),
        %{op: :rename_entity_type, from: MyApp.User, to: MyApp.Rider, line: 13},
        %{op: :create_entity_type, entity_type: MyApp.Trip, line: 14},
        attribute(MyApp.Trip, :fare, :integer, [])
      ]

      route(scratch, fn ->
        insert_row("my_app_trip", code: "a")
        insert_row("my_app_trip", code: "b")

        assert apply_file(context, ops) == :ok

        assert row_numbers("my_app_trip") == []
      end)
    end
  end

  describe "run/3, deleted entity types pointing at each other" do
    # The zone's table sorts after the area's, which is the order the tables drop in.
    test "log the type pointing at the other first", %{scratch: scratch} = context do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Area, line: 2},
        %{op: :create_entity_type, entity_type: MyApp.Zone, line: 3},
        to_one(MyApp.Zone, :area, MyApp.Area, optional: true)
      ]

      later_ops = [delete_entity_type(MyApp.Area), delete_entity_type(MyApp.Zone)]

      route(scratch, fn ->
        {area_id, zone_id} =
          apply_files(
            context,
            ops,
            fn ->
              area_id = insert_row("my_app_area", [])

              {area_id, insert_row("my_app_zone", area_id: area_id)}
            end,
            later_ops
          )

        assert [
                 {"delete", "MyApp.Zone", ^zone_id, %{"area_id" => _area_id}},
                 {"delete", "MyApp.Area", ^area_id, _old_data}
               ] = entries()
      end)
    end

    # The rename puts each type's delete in a chunk of its own, the area's first, and the zone's
    # dropped to-one to the area gives way to the zone's delete.
    test "log the updates of a to-one ahead of every delete, across chunks",
         %{scratch: scratch} = context do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Area, line: 2},
        %{op: :create_entity_type, entity_type: MyApp.Zone, line: 3},
        to_one(MyApp.Zone, :area, MyApp.Area, optional: true),
        to_one(MyApp.Trip, :zone, MyApp.Zone, optional: true)
      ]

      later_ops = [
        delete_relationship(MyApp.Zone, :area),
        delete_entity_type(MyApp.Area),
        rename_attribute(MyApp.User, :nick, :handle),
        delete_relationship(MyApp.Trip, :zone),
        delete_entity_type(MyApp.Zone)
      ]

      route(scratch, fn ->
        {area_id, zone_id, trip_id} =
          apply_files(
            context,
            ops,
            fn ->
              area_id = insert_row("my_app_area", [])
              zone_id = insert_row("my_app_zone", area_id: area_id)

              {area_id, zone_id, insert_row("my_app_trip", zone_id: zone_id)}
            end,
            later_ops
          )

        assert [
                 {"update", "MyApp.Trip", ^trip_id, %{"zone_id" => _zone_id}},
                 {"delete", "MyApp.Zone", ^zone_id, %{"area_id" => _area_id}},
                 {"delete", "MyApp.Area", ^area_id, _old_data}
               ] = entries()
      end)
    end

    # The spot and the zone point at each other, and both at the area, whose table sorts first.
    # Inside the loop no order is one app code could write, so the spot's delete ahead of the
    # zone's pair to it is only the order the sort picks.
    test "log a loop of types ahead of a type it points at", %{scratch: scratch} = context do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Area, line: 2},
        %{op: :create_entity_type, entity_type: MyApp.Spot, line: 3},
        %{op: :create_entity_type, entity_type: MyApp.Zone, line: 4},
        to_one(MyApp.Spot, :area, MyApp.Area, optional: true),
        to_one(MyApp.Spot, :zone, MyApp.Zone, optional: true),
        to_one(MyApp.Zone, :area, MyApp.Area, optional: true),
        to_one(MyApp.Zone, :spots, [MyApp.Spot], [])
      ]

      later_ops = [
        delete_entity_type(MyApp.Area),
        delete_entity_type(MyApp.Spot),
        delete_entity_type(MyApp.Zone)
      ]

      route(scratch, fn ->
        {area_id, spot_id, zone_id} =
          apply_files(
            context,
            ops,
            fn ->
              area_id = insert_row("my_app_area", [])
              zone_id = insert_row("my_app_zone", area_id: area_id)
              spot_id = insert_row("my_app_spot", area_id: area_id, zone_id: zone_id)
              insert_pair("my_app_zone_spots_$join", zone_id, spot_id)

              {area_id, spot_id, zone_id}
            end,
            later_ops
          )

        assert [
                 {"delete", "MyApp.Spot", ^spot_id, _spot},
                 {"delete_relationship", "MyApp.Zone", ^zone_id, %{"relationship" => "spots"}},
                 {"delete", "MyApp.Zone", ^zone_id, _zone},
                 {"delete", "MyApp.Area", ^area_id, _area}
               ] = entries()
      end)
    end

    # "acme_user" sorts before "hologram_role_grant", the order the tables drop in. The store's drop
    # stands for its emptying too, so each grant logs one delete.
    test "log the grant store ahead of the user entity type it points at",
         %{scratch: scratch} = context do
      ops = [
        %{op: :create_entity_type, entity_type: Acme.User, line: 2},
        %{op: :add_role, entity_type: MyApp.Trip, name: :editor, opts: [], line: 3},
        %{op: :set_user_entity_type, entity_type: Acme.User, line: 4}
      ]

      later_ops = [
        %{op: :delete_role_grants, line: 3},
        delete_entity_type(Acme.User)
      ]

      route(scratch, fn ->
        {user_id, grant_id} =
          apply_files(
            context,
            ops,
            fn ->
              user_id = insert_row("acme_user", [])

              grant_id =
                insert_row("hologram_role_grant",
                  user_id: user_id,
                  role: "editor",
                  entity_type: "MyApp.Trip"
                )

              {user_id, grant_id}
            end,
            later_ops
          )

        assert [
                 {"delete", "Hologram.Auth.RoleGrant", ^grant_id, %{"user_id" => _user_id}},
                 {"delete", "Acme.User", ^user_id, _old_data}
               ] = entries()
      end)
    end
  end

  describe "run/3, a deleted to-many" do
    # The type's table sorts ahead of the join table, which is the order the tables drop in.
    test "logs its pairs ahead of the deletes of the type it pointed at, deleted too",
         %{scratch: scratch} = context do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Area, line: 2},
        to_one(MyApp.Trip, :areas, [MyApp.Area], [])
      ]

      later_ops = [delete_relationship(MyApp.Trip, :areas), delete_entity_type(MyApp.Area)]

      route(scratch, fn ->
        {area_id, trip_id} =
          apply_files(
            context,
            ops,
            fn ->
              area_id = insert_row("my_app_area", [])
              trip_id = insert_row("my_app_trip", [])
              insert_pair("my_app_trip_areas_$join", trip_id, area_id)

              {area_id, trip_id}
            end,
            later_ops
          )

        assert [
                 {"delete_relationship", "MyApp.Trip", ^trip_id, %{"relationship" => "areas"}},
                 {"delete", "MyApp.Area", ^area_id, _old_data}
               ] = entries()
      end)
    end

    test "logs a delete_relationship per pair", %{scratch: scratch} = context do
      route(scratch, fn ->
        user_ids = Enum.sort([insert_row("my_app_user", []), insert_row("my_app_user", [])])
        trip_ids = Enum.sort([insert_row("my_app_trip", []), insert_row("my_app_trip", [])])

        for trip_id <- trip_ids, user_id <- user_ids, do: insert_pair(trip_id, user_id)

        assert apply_file(context, [delete_relationship(MyApp.Trip, :riders)]) == :ok

        assert entries() ==
                 for(trip_id <- trip_ids, user_id <- user_ids, do: pair_removal(trip_id, user_id))
      end)
    end
  end

  describe "run/3, a user entity type change" do
    setup do
      ops = [
        %{op: :create_entity_type, entity_type: Acme.User, line: 2},
        %{op: :add_role, entity_type: MyApp.Trip, name: :editor, opts: [], line: 3},
        %{op: :set_user_entity_type, entity_type: Acme.User, line: 4}
      ]

      [user_ops: ops]
    end

    test "logs what a revoke of each grant logs", %{scratch: scratch, user_ops: ops} = context do
      later_ops = [
        %{op: :delete_role_grants, line: 3},
        %{op: :set_user_entity_type, entity_type: MyApp.User, line: 4}
      ]

      route(scratch, fn ->
        grants =
          apply_files(
            context,
            ops,
            fn ->
              Enum.sort(
                for _index <- 1..2 do
                  user_id = insert_row("acme_user", [])

                  {insert_grant(user_id), user_id}
                end
              )
            end,
            later_ops
          )

        assert entries() ==
                 Enum.map(grants, fn {grant_id, user_id} ->
                   old_data =
                     Map.merge(old_times(), %{
                       "entity_id" => nil,
                       "entity_type" => "MyApp.Trip",
                       "granted_by_id" => nil,
                       "role" => "editor",
                       "user_id" => id_text(user_id)
                     })

                   {"delete", "Hologram.Auth.RoleGrant", grant_id, old_data}
                 end)

        assert Enum.all?(log(), &(&1.new_data == nil and &1.authority == "migration"))
      end)
    end

    test "logs nothing without grants", %{scratch: scratch, user_ops: ops} = context do
      later_ops = [
        %{op: :delete_role_grants, line: 3},
        %{op: :set_user_entity_type, entity_type: MyApp.User, line: 4}
      ]

      route(scratch, fn ->
        apply_files(context, ops, fn -> insert_row("acme_user", []) end, later_ops)

        assert log() == []
      end)
    end

    test "logs the grants ahead of the old user entity type it deletes",
         %{scratch: scratch, user_ops: ops} = context do
      later_ops = [
        %{op: :delete_role_grants, line: 3},
        %{op: :set_user_entity_type, entity_type: MyApp.User, line: 4},
        delete_entity_type(Acme.User)
      ]

      route(scratch, fn ->
        {user_id, grant_id} =
          apply_files(
            context,
            ops,
            fn ->
              user_id = insert_row("acme_user", [])

              {user_id, insert_grant(user_id)}
            end,
            later_ops
          )

        assert [
                 {"delete", "Hologram.Auth.RoleGrant", ^grant_id, _grant_data},
                 {"delete", "Acme.User", ^user_id, _user_data}
               ] = entries()
      end)
    end
  end

  describe "run/3, a deleted role or entity type with grants" do
    setup do
      ops = [
        %{op: :add_role, entity_type: MyApp.Trip, name: :editor, opts: [], line: 2},
        %{op: :add_role, entity_type: MyApp.Trip, name: :viewer, opts: [], line: 3},
        %{op: :add_role, entity_type: MyApp.User, name: :viewer, opts: [], line: 4},
        %{op: :create_role, role: MyApp.Roles.Admin, opts: [], line: 5},
        %{
          op: :add_role,
          entity_type: MyApp.User,
          name: MyApp.Roles.Admin,
          opts: [],
          line: 6
        },
        %{op: :set_user_entity_type, entity_type: MyApp.User, line: 7}
      ]

      [store_ops: ops]
    end

    defp delete_role(entity, name) do
      %{op: :delete_role, entity_type: entity, name: name, line: 14}
    end

    defp rename_role(entity, from, to) do
      %{op: :rename_role, entity_type: entity, from: from, to: to, line: 15}
    end

    # A grant of each role the store's ops declare, by its labels.
    defp insert_grants do
      user_id = insert_row("my_app_user", [])

      Map.new(
        [
          {"MyApp.Trip", "editor"},
          {"MyApp.Trip", "viewer"},
          {"MyApp.User", "viewer"},
          {"MyApp.User", "MyApp.Roles.Admin"},
          {nil, "MyApp.Roles.Admin"}
        ],
        fn {entity_type, role} = labels ->
          {labels, insert_grant(user_id, entity_type, role)}
        end
      )
    end

    # Applies the later ops over a grant of each role, and asserts that the log holds the deletes
    # of the grants with the given labels, under the ids and the labels they held before the file.
    defp assert_logged_grants(context, later_ops, logged) do
      route(context.scratch, fn ->
        grants = apply_files(context, context.store_ops, &insert_grants/0, later_ops)

        expected =
          for {entity_type, role} = labels <- logged, do: {grants[labels], entity_type, role}

        assert grant_deletes() == Enum.sort(expected)
        assert length(log()) == length(logged)
      end)
    end

    test "logs what a revoke of each grant of the role logs",
         %{scratch: scratch, store_ops: ops} = context do
      route(scratch, fn ->
        {grant_ids, user_id, trip_id} =
          apply_files(
            context,
            ops,
            fn ->
              user_id = insert_row("my_app_user", [])
              trip_id = insert_row("my_app_trip", [])

              type_wide_id = insert_grant(user_id, "MyApp.Trip", "viewer")

              scoped_id =
                insert_row("hologram_role_grant",
                  user_id: user_id,
                  role: "viewer",
                  entity_type: "MyApp.Trip",
                  entity_id: trip_id
                )

              insert_grant(user_id, "MyApp.Trip", "editor")

              {{type_wide_id, scoped_id}, user_id, trip_id}
            end,
            [delete_role(MyApp.Trip, :viewer)]
          )

        {type_wide_id, scoped_id} = grant_ids

        old_data =
          Map.merge(old_times(), %{
            "entity_id" => nil,
            "entity_type" => "MyApp.Trip",
            "granted_by_id" => nil,
            "role" => "viewer",
            "user_id" => id_text(user_id)
          })

        assert entries() ==
                 Enum.sort_by(
                   [
                     {"delete", "Hologram.Auth.RoleGrant", type_wide_id, old_data},
                     {"delete", "Hologram.Auth.RoleGrant", scoped_id,
                      %{old_data | "entity_id" => id_text(trip_id)}}
                   ],
                   &elem(&1, 2)
                 )

        assert Enum.all?(log(), &(&1.new_data == nil and &1.authority == "migration"))
      end)
    end

    test "logs no grant of a role another entity type declares under the name", context do
      assert_logged_grants(
        context,
        [delete_role(MyApp.Trip, :viewer)],
        [{"MyApp.Trip", "viewer"}]
      )
    end

    test "logs the grants of a global role, and none of an entity role under its name", context do
      assert_logged_grants(
        context,
        [%{op: :delete_role, role: MyApp.Roles.Admin, line: 3}],
        [{nil, "MyApp.Roles.Admin"}]
      )
    end

    test "logs the grants on an entity type ahead of its rows",
         %{scratch: scratch, store_ops: ops} = context do
      route(scratch, fn ->
        {trip_id, grants} =
          apply_files(
            context,
            ops,
            fn -> {insert_row("my_app_trip", []), insert_grants()} end,
            [delete_entity_type(MyApp.Trip)]
          )

        [first_id, second_id] =
          Enum.sort([grants[{"MyApp.Trip", "editor"}], grants[{"MyApp.Trip", "viewer"}]])

        assert [
                 {"delete", "Hologram.Auth.RoleGrant", ^first_id, _first_data},
                 {"delete", "Hologram.Auth.RoleGrant", ^second_id, _second_data},
                 {"delete", "MyApp.Trip", ^trip_id, _trip_data}
               ] = entries()
      end)
    end

    test "logs the grants of a role renamed then deleted under the role's name before the file",
         context do
      assert_logged_grants(
        context,
        [rename_role(MyApp.Trip, :viewer, :reader), delete_role(MyApp.Trip, :reader)],
        [{"MyApp.Trip", "viewer"}]
      )
    end

    test "logs the grants of a role deleted on an entity type renamed above it", context do
      ops = [
        %{op: :rename_entity_type, from: MyApp.Trip, to: MyApp.Voyage, line: 3},
        delete_role(MyApp.Voyage, :viewer)
      ]

      assert_logged_grants(context, ops, [{"MyApp.Trip", "viewer"}])
    end

    test "logs the grants on an entity type renamed then deleted", context do
      ops = [
        %{op: :rename_entity_type, from: MyApp.Trip, to: MyApp.Voyage, line: 3},
        delete_entity_type(MyApp.Voyage)
      ]

      assert_logged_grants(context, ops, [{"MyApp.Trip", "editor"}, {"MyApp.Trip", "viewer"}])
    end

    test "follows two roles swapping names to their names before the file", context do
      ops = [
        rename_role(MyApp.Trip, :editor, :swap),
        rename_role(MyApp.Trip, :viewer, :editor),
        rename_role(MyApp.Trip, :swap, :viewer),
        delete_role(MyApp.Trip, :viewer)
      ]

      assert_logged_grants(context, ops, [{"MyApp.Trip", "editor"}])
    end

    test "logs the grants of a role whose name a rename on another entity type takes too",
         context do
      ops = [
        delete_role(MyApp.Trip, :viewer),
        rename_role(MyApp.Trip, :editor, :viewer),
        delete_role(MyApp.User, :viewer)
      ]

      assert_logged_grants(context, ops, [{"MyApp.Trip", "viewer"}, {"MyApp.User", "viewer"}])
    end

    # The rename puts the deletes in chunks of their own, so each has a removal of its own.
    test "logs a grant two deletes of the file match once", context do
      ops = [
        delete_role(MyApp.Trip, :viewer),
        rename_attribute(MyApp.Trip, :code, :number),
        delete_entity_type(MyApp.Trip)
      ]

      assert_logged_grants(context, ops, [{"MyApp.Trip", "editor"}, {"MyApp.Trip", "viewer"}])
    end
  end

  describe "run/3, a fill" do
    test "logs an update per row with the constant an added field takes, under the model after the file",
         %{scratch: scratch} = context do
      ops = [attribute(MyApp.User, :mood, :string, backfill: "calm")]
      post_model = Model.fold(context.first_model, ops)

      route(scratch, fn ->
        first_id = insert_row("my_app_user", nick: "zoe")
        second_id = insert_row("my_app_user", nick: nil)
        numbers = row_numbers("my_app_user")

        assert apply_file(context, ops) == :ok

        assert [first, second] = Enum.sort_by(log(), & &1.entity_id)

        assert %{
                 actor_id: nil,
                 authority: "migration",
                 data_model_digest: digest,
                 entity_type: "MyApp.User",
                 new_data: %{"mood" => "calm"},
                 old_data: nil,
                 op: "update",
                 seq: seq,
                 server_written_at: written_at,
                 written_at: written_at
               } = first

        assert [first.entity_id, second.entity_id] == Enum.sort([first_id, second_id])
        assert %{new_data: %{"mood" => "calm"}, data_model_digest: ^digest} = second
        assert second.written_at == written_at
        assert digest == Model.digest(post_model)
        refute seq == 1_000_000

        assert row_numbers("my_app_user") == numbers
      end)
    end

    test "logs every row of a computed fill with the value it left",
         %{scratch: scratch} = context do
      ops = [
        attribute(MyApp.Trip, :label, :string,
          optional: true,
          backfill: %Value{term: {:name, [:code]}}
        )
      ]

      route(scratch, fn ->
        named_id = insert_row("my_app_trip", code: "a")
        unnamed_id = insert_row("my_app_trip", code: nil)

        assert apply_file(context, ops) == :ok

        assert Enum.sort(fills()) ==
                 Enum.sort([
                   {"MyApp.Trip", named_id, %{"label" => "a"}, nil},
                   {"MyApp.Trip", unnamed_id, %{"label" => nil}, nil}
                 ])
      end)
    end

    test "logs every row of an Elixir fn fill, with null where it returned nil",
         %{scratch: scratch} = context do
      ops = [
        attribute(MyApp.User, :loud, :string,
          optional: true,
          backfill: %Value{term: {:function, __MODULE__, :shout, [:nick]}, args: [:nick]}
        )
      ]

      route(scratch, fn ->
        named_id = insert_row("my_app_user", nick: "zoe")
        unnamed_id = insert_row("my_app_user", nick: nil)

        assert apply_file(context, ops) == :ok

        assert Enum.sort(fills()) ==
                 Enum.sort([
                   {"MyApp.User", named_id, %{"loud" => "ZOE"}, nil},
                   {"MyApp.User", unnamed_id, %{"loud" => nil}, nil}
                 ])
      end)
    end

    test "logs the rows holding a value of a type change, with the converted values",
         %{scratch: scratch} = context do
      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Trip,
          name: :seats,
          changes: [type: :string],
          line: 9
        }
      ]

      route(scratch, fn ->
        held_id = insert_row("my_app_trip", seats: 4)
        insert_row("my_app_trip", seats: nil)

        assert apply_file(context, ops) == :ok

        assert fills() == [{"MyApp.Trip", held_id, %{"seats" => "4"}, nil}]
      end)
    end

    test "logs a nil old reference for a to-one the file adds and fills",
         %{scratch: scratch} = context do
      route(scratch, fn ->
        user_id = insert_row("my_app_user", nick: "zoe")
        trip_id = insert_row("my_app_trip", code: "a")

        ops = [to_one(MyApp.Trip, :guide, MyApp.User, optional: true, backfill: id_text(user_id))]

        assert apply_file(context, ops) == :ok

        assert fills() == [
                 {"MyApp.Trip", trip_id, %{"guide_id" => id_text(user_id)}, %{"guide_id" => nil}}
               ]
      end)
    end

    test "logs a field filled then renamed under the name the file leaves",
         %{scratch: scratch} = context do
      ops = [
        attribute(MyApp.User, :mood, :string, backfill: "calm"),
        rename_attribute(MyApp.User, :mood, :temper)
      ]

      route(scratch, fn ->
        user_id = insert_row("my_app_user", nick: "zoe")

        assert apply_file(context, ops) == :ok

        assert fills() == [{"MyApp.User", user_id, %{"temper" => "calm"}, nil}]
      end)
    end

    test "logs one update per row for all the fields the file fills on its type",
         %{scratch: scratch} = context do
      ops = [
        attribute(MyApp.User, :mood, :string, backfill: "calm"),
        attribute(MyApp.User, :rank, :integer, backfill: 3)
      ]

      route(scratch, fn ->
        user_id = insert_row("my_app_user", nick: "zoe")

        assert apply_file(context, ops) == :ok

        assert fills() == [{"MyApp.User", user_id, %{"mood" => "calm", "rank" => 3}, nil}]
      end)
    end

    test "leaves the rows a create of the file made to their create entries",
         %{scratch: scratch} = context do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Plan, line: 5},
        attribute(MyApp.Plan, :label, :string, optional: true),
        to_one(MyApp.Trip, :plan, MyApp.Plan,
          optional: true,
          backfill: %Value{term: {:create, [label: {:name, [:code]}]}}
        ),
        attribute(MyApp.Plan, :copy, :string,
          optional: true,
          backfill: %Value{term: {:name, [:label]}}
        )
      ]

      route(scratch, fn ->
        insert_row("my_app_trip", code: "a")

        assert apply_file(context, ops) == :ok

        assert [{"create", "MyApp.Plan", _plan_id, %{"copy" => "a", "label" => "a"}}] =
                 for(
                   entry <- log(),
                   entry.entity_type == "MyApp.Plan",
                   do: {entry.op, entry.entity_type, entry.entity_id, entry.new_data}
                 )
      end)
    end

    test "logs nothing for an empty table", %{scratch: scratch} = context do
      route(scratch, fn ->
        assert apply_file(context, [attribute(MyApp.User, :mood, :string, backfill: "calm")]) ==
                 :ok

        assert log() == []
      end)
    end
  end

  describe "run/3, a fill of the rows holding nil" do
    test "logs only the rows a computed fill wrote", %{scratch: scratch} = context do
      ops = [tighten(MyApp.Trip, :code, %Value{term: {:name, [:owner, :nick]}})]

      route(scratch, fn ->
        owner_id = insert_row("my_app_user", nick: "zoe")
        insert_row("my_app_trip", code: "a", owner_id: owner_id)
        filled_id = insert_row("my_app_trip", code: nil, owner_id: owner_id)

        assert apply_file(context, ops) == :ok

        assert fills() == [{"MyApp.Trip", filled_id, %{"code" => "zoe"}, nil}]
      end)
    end

    test "logs only the rows an Elixir fn fill wrote", %{scratch: scratch} = context do
      ops = [
        tighten(MyApp.User, :nick, %Value{
          term: {:function, __MODULE__, :shout, [:id]},
          args: [:id]
        })
      ]

      route(scratch, fn ->
        insert_row("my_app_user", nick: "zoe")
        filled_id = insert_row("my_app_user", nick: nil)

        assert apply_file(context, ops) == :ok

        nick = shout(id_text(filled_id))

        assert fills() == [{"MyApp.User", filled_id, %{"nick" => nick}, nil}]
      end)
    end

    test "logs a nil old reference for a to-one standing before the file",
         %{scratch: scratch} = context do
      first_ops = [to_one(MyApp.Trip, :guide, MyApp.User, optional: true)]

      later_ops = [
        %{
          op: :update_relationship,
          entity_type: MyApp.Trip,
          name: :owner,
          changes: [optional: false, backfill: %Value{term: {:name, [:guide]}}],
          line: 9
        }
      ]

      route(scratch, fn ->
        {guide_id, filled_id} =
          apply_files(
            context,
            first_ops,
            fn ->
              owner_id = insert_row("my_app_user", nick: "zoe")
              guide_id = insert_row("my_app_user", nick: "max")
              insert_row("my_app_trip", owner_id: owner_id, guide_id: guide_id)

              {guide_id, insert_row("my_app_trip", owner_id: nil, guide_id: guide_id)}
            end,
            later_ops
          )

        assert fills() == [
                 {"MyApp.Trip", filled_id, %{"owner_id" => id_text(guide_id)},
                  %{"owner_id" => nil}}
               ]
      end)
    end

    test "logs only the rows that held nil for a value given on turning a field required",
         %{scratch: scratch} = context do
      route(scratch, fn ->
        owner_id = insert_row("my_app_user", nick: "zoe")
        held_id = insert_row("my_app_trip", code: "a", owner_id: owner_id)
        filled_id = insert_row("my_app_trip", code: nil, owner_id: nil)

        ops = [
          tighten(MyApp.Trip, :code, "none"),
          %{
            op: :update_relationship,
            entity_type: MyApp.Trip,
            name: :owner,
            changes: [optional: false, backfill: id_text(owner_id)],
            line: 9
          }
        ]

        assert apply_file(context, ops) == :ok

        assert fills() == [
                 {"MyApp.Trip", filled_id, %{"code" => "none", "owner_id" => id_text(owner_id)},
                  %{"owner_id" => nil}}
               ]

        refute Enum.any?(log(), &(&1.entity_id == held_id))
      end)
    end

    test "logs a row a fill and a type change both wrote once", %{scratch: scratch} = context do
      ops = [
        tighten(MyApp.Trip, :seats, 0),
        %{
          op: :update_attribute,
          entity_type: MyApp.Trip,
          name: :seats,
          changes: [type: :string],
          line: 10
        }
      ]

      route(scratch, fn ->
        held_id = insert_row("my_app_trip", seats: 4)
        filled_id = insert_row("my_app_trip", seats: nil)

        assert apply_file(context, ops) == :ok

        assert Enum.sort(fills()) ==
                 Enum.sort([
                   {"MyApp.Trip", held_id, %{"seats" => "4"}, nil},
                   {"MyApp.Trip", filled_id, %{"seats" => "0"}, nil}
                 ])
      end)
    end

    test "logs only the removals of a field the file fills and drops again",
         %{scratch: scratch} = context do
      ops = [tighten(MyApp.Trip, :code, "none"), delete_attribute(MyApp.Trip, :code)]

      route(scratch, fn ->
        held_id = insert_row("my_app_trip", code: "a")
        insert_row("my_app_trip", code: nil)

        assert apply_file(context, ops) == :ok

        assert removals() == [{"MyApp.Trip", held_id, %{}, %{"code" => "a"}}]
      end)
    end

    test "logs nothing when no row held nil", %{scratch: scratch} = context do
      route(scratch, fn ->
        insert_row("my_app_trip", code: "a")

        assert apply_file(context, [tighten(MyApp.Trip, :code, "none")]) == :ok

        assert log() == []
      end)
    end
  end

  describe "run/3, a widened to-one" do
    defp pairs do
      for entry <- log(), entry.op == "add_relationship" do
        {entry.entity_type, entry.entity_id, entry.new_data}
      end
    end

    defp widen_owner do
      %{
        op: :update_relationship,
        entity_type: MyApp.Trip,
        name: :owner,
        changes: [type: [MyApp.User]],
        line: 8
      }
    end

    test "logs a pair per row that held a target, under the model after the file",
         %{scratch: scratch} = context do
      ops = [widen_owner()]
      post_model = Model.fold(context.first_model, ops)

      route(scratch, fn ->
        user_id = insert_row("my_app_user", nick: "zoe")
        trip_id = insert_row("my_app_trip", owner_id: user_id)
        insert_row("my_app_trip", owner_id: nil)

        assert apply_file(context, ops) == :ok

        assert [
                 %{
                   actor_id: nil,
                   authority: "migration",
                   entity_id: ^trip_id,
                   entity_type: "MyApp.Trip",
                   job_id: nil,
                   new_data: new_data,
                   old_data: nil,
                   op: "add_relationship",
                   replica_id: nil,
                   server_written_at: written_at,
                   write_batch_seq: nil,
                   written_at: written_at
                 } = entry
               ] = log()

        assert new_data == %{"relationship" => "owner", "target_id" => id_text(user_id)}
        assert entry.data_model_digest == Model.digest(post_model)
      end)
    end

    test "logs each pair once when a create of the file links the same to-one",
         %{scratch: scratch} = context do
      ops = [
        %{
          op: :update_relationship,
          entity_type: MyApp.Trip,
          name: :owner,
          changes: [optional: false, backfill: %Value{term: {:create, [nick: {:name, [:code]}]}}],
          line: 7
        },
        widen_owner()
      ]

      route(scratch, fn ->
        user_id = insert_row("my_app_user", nick: "zoe")
        held_id = insert_row("my_app_trip", code: "a", owner_id: user_id)
        linked_id = insert_row("my_app_trip", code: "b", owner_id: nil)

        assert apply_file(context, ops) == :ok

        {:ok, %{rows: [[made_id]]}} =
          Connection.query(~s|SELECT "id" FROM "hologram_data"."my_app_user" WHERE "nick" = 'b'|)

        assert Enum.sort(pairs()) ==
                 Enum.sort([
                   {"MyApp.Trip", held_id,
                    %{"relationship" => "owner", "target_id" => id_text(user_id)}},
                   {"MyApp.Trip", linked_id,
                    %{"relationship" => "owner", "target_id" => id_text(made_id)}}
                 ])
      end)
    end

    test "logs no pair and the removal of the to-one when the file drops the join table",
         %{scratch: scratch} = context do
      ops = [widen_owner(), delete_relationship(MyApp.Trip, :owner)]

      route(scratch, fn ->
        user_id = insert_row("my_app_user", nick: "zoe")
        trip_id = insert_row("my_app_trip", owner_id: user_id)
        insert_row("my_app_trip", owner_id: nil)

        assert apply_file(context, ops) == :ok

        assert entries() == [{"update", "MyApp.Trip", trip_id, %{"owner_id" => id_text(user_id)}}]
      end)
    end

    test "logs the removal of the to-one ahead of the deletes of the type it pointed at",
         %{scratch: scratch} = context do
      ops = [
        widen_owner(),
        delete_relationship(MyApp.Trip, :owner),
        delete_relationship(MyApp.Trip, :riders),
        delete_entity_type(MyApp.User)
      ]

      route(scratch, fn ->
        user_id = insert_row("my_app_user", nick: "zoe")
        trip_id = insert_row("my_app_trip", owner_id: user_id)

        assert apply_file(context, ops) == :ok

        assert [
                 {"update", "MyApp.Trip", ^trip_id, %{"owner_id" => owner_id}},
                 {"delete", "MyApp.User", ^user_id, _old_data}
               ] = entries()

        assert owner_id == id_text(user_id)
      end)
    end
  end

  describe "run/3, several pending files" do
    # Both files fill step 1 on the trips, so the later file would also log the trip the earlier one
    # filled if the earlier file's filled ids carried over, and the later file fills the plan the
    # earlier one's create made, which it would leave out if the earlier file's created ids did.
    test "log each file under the model before it and its fills once",
         %{create: create, first_model: first_model, scratch: scratch} do
      file =
        migration("20260813110000000", [
          rename_attribute(MyApp.User, :nick, :handle),
          tighten(MyApp.Trip, :seats, 0),
          %{op: :create_entity_type, entity_type: MyApp.Plan, line: 5},
          attribute(MyApp.Plan, :label, :string, optional: true),
          attribute(MyApp.Plan, :note, :string, optional: true),
          to_one(MyApp.Trip, :plan, MyApp.Plan,
            optional: true,
            backfill: %Value{term: {:create, [label: {:name, [:code]}]}}
          )
        ])

      later_file =
        migration("20260813142237000", [
          delete_attribute(MyApp.User, :handle),
          tighten(MyApp.Trip, :code, "none"),
          tighten(MyApp.Plan, :note, "none")
        ])

      model = Model.fold(first_model, file.ops)

      route(scratch, fn ->
        user_id = insert_row("my_app_user", nick: "zoe")
        seated_id = insert_row("my_app_trip", code: "a", seats: nil)
        coded_id = insert_row("my_app_trip", code: nil, seats: 2)

        assert run([create, file, later_file], Model.fold(model, later_file.ops), @context) ==
                 :ok

        {:ok, %{rows: [[plan_id]]}} =
          Connection.query(~s|SELECT "id" FROM "hologram_data"."my_app_plan"|)

        assert [removal] = Enum.filter(log(), &(&1.op == "update" and &1.new_data == %{}))

        assert %{entity_id: ^user_id, old_data: %{"handle" => "zoe"}} = removal
        assert removal.data_model_digest == Model.digest(model)

        fills =
          for entry <- log(),
              entry.op == "update",
              entry.new_data != %{},
              not Map.has_key?(entry.new_data, "plan_id"),
              do: {entry.entity_type, entry.entity_id, entry.new_data}

        assert Enum.sort(fills) ==
                 Enum.sort([
                   {"MyApp.Plan", plan_id, %{"note" => "none"}},
                   {"MyApp.Trip", coded_id, %{"code" => "none"}},
                   {"MyApp.Trip", seated_id, %{"seats" => 0}}
                 ])
      end)
    end
  end

  describe "run/3, more rows than a page" do
    test "logs a delete_relationship per pair of a deleted to-many",
         %{scratch: scratch} = context do
      route(scratch, fn ->
        user_id = insert_row("my_app_user", [])
        trip_ids = insert_riding_trips(1001, user_id)

        assert apply_file(context, [delete_relationship(MyApp.Trip, :riders)]) == :ok

        assert entries() == Enum.map(trip_ids, &pair_removal(&1, user_id))
      end)
    end

    test "logs each pair of a deleted entity type once, ahead of its row's delete",
         %{scratch: scratch} = context do
      route(scratch, fn ->
        user_id = insert_row("my_app_user", [])
        trip_ids = insert_riding_trips(1001, user_id)

        assert apply_file(context, [delete_entity_type(MyApp.Trip)]) == :ok

        old_data = Map.merge(old_times(), %{"code" => nil, "owner_id" => nil, "seats" => nil})

        assert entries() ==
                 Enum.flat_map(
                   trip_ids,
                   &[pair_removal(&1, user_id), {"delete", "MyApp.Trip", &1, old_data}]
                 )
      end)
    end

    test "logs each grant of two deleted roles once", %{scratch: scratch} = context do
      ops = [
        %{op: :add_role, entity_type: MyApp.Trip, name: :editor, opts: [], line: 2},
        %{op: :add_role, entity_type: MyApp.Trip, name: :viewer, opts: [], line: 3},
        %{op: :set_user_entity_type, entity_type: MyApp.User, line: 4}
      ]

      later_ops = [
        %{op: :delete_role, entity_type: MyApp.Trip, name: :editor, line: 3},
        %{op: :delete_role, entity_type: MyApp.Trip, name: :viewer, line: 4}
      ]

      route(scratch, fn ->
        apply_files(context, ops, fn -> insert_viewers(1001) end, later_ops)

        ids = for {id, "MyApp.Trip", "viewer"} <- grant_deletes(), do: id

        assert length(log()) == 1001
        assert length(Enum.uniq(ids)) == 1001
      end)
    end
  end

  describe "run/3, a file removing nothing" do
    # The setup's file is one, applied to an empty database.
    test "records no model before it", %{scratch: scratch} do
      route(scratch, fn ->
        {:ok, %{rows: rows}} =
          Connection.query(~s|SELECT encode("digest", 'hex') FROM "hologram_system"."data_model"|)

        refute [Model.digest(Model.empty())] in rows
      end)
    end
  end
end
