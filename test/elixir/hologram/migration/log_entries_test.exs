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
        to_one(MyApp.Trip, :owner, MyApp.User, optional: true)
      ])

    first_model = Model.fold(Model.empty(), create.ops)

    route(scratch, fn -> assert run([create], first_model, @context) == :ok end)

    [create: create, first_model: first_model]
  end

  defp apply_file(%{create: create, first_model: first_model}, ops) do
    file = migration("20260813142237000", ops)

    run([create, file], Model.fold(first_model, file.ops), @context)
  end

  defp attribute(entity, name, type, opts) do
    %{op: :add_attribute, entity_type: entity, name: name, type: type, opts: opts, line: 4}
  end

  defp delete_attribute(entity, name) do
    %{op: :delete_attribute, entity_type: entity, name: name, line: 10}
  end

  defp delete_relationship(entity, name) do
    %{op: :delete_relationship, entity_type: entity, name: name, line: 11}
  end

  defp id_text(id), do: Codec.decode(id, :id)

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

  defp migration(version, ops) do
    %{version: version, path: "app/migrations/#{version}.ex", ops: ops}
  end

  defp removals do
    for entry <- log(), do: {entry.entity_type, entry.entity_id, entry.new_data, entry.old_data}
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
