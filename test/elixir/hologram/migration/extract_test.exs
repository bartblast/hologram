defmodule Hologram.Migration.ExtractTest do
  # What a create backfill leaves behind: a row of the target for each source row, and the source
  # row pointing at it. The scratch tier for the reason BackfillTest gives.
  #
  # async: false - every module of the scratch tier opens raw sessions beside its scratch
  # connection.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import Hologram.Migrator, only: [run: 3]

  alias Hologram.DB.Clock
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.DB.SortKey
  alias Hologram.Entity.Model
  alias Hologram.Entity.Validator
  alias Hologram.Migration.Value
  alias Hologram.Migration.Value.RowCreate

  @context %{
    otp_app: "hologram",
    env: "test",
    hologram_version: "0.5.0"
  }

  @missing_id "02wLIRxqmq3AUo6vl2OksX"

  @old_moment ~U[2020-01-01 00:00:00.000000Z]

  @old_stamp DateTime.to_unix(@old_moment, :microsecond)

  @source_columns ~w($revisions code id server_updated_at server_updated_seq updated_at)

  setup %{scratch: scratch} do
    create =
      migration("20260813091522000", [
        %{op: :create_entity_type, entity_type: MyApp.User, line: 2},
        attribute(MyApp.User, :nick, :string, optional: true),
        %{op: :create_entity_type, entity_type: MyApp.Trip, line: 3},
        attribute(MyApp.Trip, :code, :string, optional: true),
        attribute(MyApp.Trip, :street, :string, optional: true),
        attribute(MyApp.Trip, :city, :string, optional: true),
        to_one(MyApp.Trip, :owner, MyApp.User, optional: true),
        %{op: :create_entity_type, entity_type: MyApp.Stop, line: 5},
        attribute(MyApp.Stop, :name, :string, optional: true),
        to_one(MyApp.Stop, :trip, MyApp.Trip, optional: true)
      ])

    first_model = Model.fold(Model.empty(), create.ops)

    route(scratch, fn -> assert run([create], first_model, @context) == :ok end)

    [create: create, first_model: first_model]
  end

  defp add_unique(entity, fields) do
    %{op: :add_unique, entity_type: entity, fields: fields, opts: [], line: 8}
  end

  defp apply_file(%{create: create, first_model: first_model}, ops) do
    file = migration("20260813142237000", ops)

    run([create, file], Model.fold(first_model, file.ops), @context)
  end

  # Runs the file over the rows the function inserts, expecting the refusal, and checks that the
  # schema and the rows came back as they were.
  defp assert_refused(%{scratch: scratch} = context, insert_rows, ops, message) do
    route(scratch, fn ->
      insert_rows.()

      schema = schema_rows()
      trips = trip_rows()

      error = assert_raise RuntimeError, fn -> apply_file(context, ops) end

      assert error.message == message
      assert schema_rows() == schema
      assert trip_rows() == trips
    end)
  end

  defp attribute(entity, name, type, opts) do
    %{op: :add_attribute, entity_type: entity, name: name, type: type, opts: opts, line: 4}
  end

  defp create(pairs), do: %Value{term: {:create, pairs}}

  defp create_address(attributes, later_ops) do
    added =
      for {name, opts} <- attributes, do: attribute(MyApp.Address, name, :string, opts)

    [%{op: :create_entity_type, entity_type: MyApp.Address, line: 3} | added ++ later_ops]
  end

  defp delete_attribute(entity, name) do
    %{op: :delete_attribute, entity_type: entity, name: name, line: 10}
  end

  defp extract(pairs, opts \\ []) do
    to_one(MyApp.Trip, :address, MyApp.Address, Keyword.put(opts, :backfill, create(pairs)))
  end

  defp field(name), do: {:name, [name]}

  defp index_columns(table) do
    {:ok, %{rows: rows}} =
      Connection.query(
        "SELECT indexdef FROM pg_catalog.pg_indexes " <>
          "WHERE schemaname = 'hologram_data' AND tablename = $1 AND indexdef LIKE '%UNIQUE%'",
        [table]
      )

    for [definition] <- rows,
        [columns] = Regex.run(~r/\((.*)\)/, definition, capture: :all_but_first) do
      columns
    end
    |> Enum.sort()
  end

  defp insert_row(table, values) do
    columns = Enum.map(values, fn {name, _value} -> ~s("#{name}") end)
    params = Enum.map(values, fn {_name, value} -> value end)

    placeholders =
      values
      |> Enum.with_index(1)
      |> Enum.map(fn {_value, position} -> "$#{position}" end)

    moment = "'#{DateTime.to_iso8601(@old_moment)}'"

    column_list =
      Enum.join(
        [~s|"id"| | columns] ++
          ~w("created_at" "server_created_at" "server_created_seq" "server_updated_at") ++
          ~w("server_updated_seq" "updated_at" "$revisions"),
        ", "
      )

    value_list =
      Enum.join(
        ["gen_random_uuid()" | placeholders] ++
          [moment, moment, "0", moment, "0", moment, ~s|'{"code": 5}'|],
        ", "
      )

    {:ok, %{rows: [[id]]}} =
      Connection.query(
        ~s|INSERT INTO "hologram_data"."#{table}" (#{column_list}) VALUES (#{value_list}) | <>
          ~s|RETURNING "id"|,
        params
      )

    id
  end

  defp insert_trip(code, values \\ []), do: insert_row("my_app_trip", [{:code, code} | values])

  defp insert_trips(count) do
    {:ok, _result} =
      Connection.query(
        ~s|INSERT INTO "hologram_data"."my_app_trip" ("id", "street", "created_at", | <>
          ~s|"server_created_at", "server_created_seq", "server_updated_at", | <>
          ~s|"server_updated_seq", "updated_at", "$revisions") | <>
          ~s|SELECT gen_random_uuid(), 's' \|\| n, now(), now(), 0, now(), 0, now(), '{}' | <>
          ~s|FROM generate_series(1, $1::int) n|,
        [count]
      )
  end

  defp log do
    {:ok, %{rows: rows}} =
      Connection.query(
        ~s|SELECT "seq", "op", "entity_type", "entity_id", "new_data", "old_data", | <>
          ~s|encode("digest", 'hex'), "actor_id", "authority", "replica_id", "write_batch_seq", | <>
          ~s|"written_at", "server_written_at" | <>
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
          written_at,
          server_written_at
        ] <- rows do
      %{
        actor_id: actor_id,
        authority: authority,
        data_model_digest: data_model_digest,
        entity_id: entity_id,
        entity_type: entity_type,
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

  # Each trip's code with the given columns of the row it points at, nil for one pointing at none.
  defp update_attribute(entity, name, changes) do
    %{op: :update_attribute, entity_type: entity, name: name, changes: changes, line: 9}
  end

  defp pointed(columns, table \\ "my_app_address", ref \\ "address_id") do
    select_list = Enum.map_join(columns, ", ", &~s(a."#{&1}"))

    {:ok, %{rows: rows}} =
      Connection.query(
        ~s|SELECT t."code", a."id" IS NULL, #{select_list} FROM "hologram_data"."my_app_trip" t | <>
          ~s|LEFT JOIN "hologram_data"."#{table}" a ON a."id" = t."#{ref}" ORDER BY t."code"|
      )

    for [code, missing? | values] <- rows, do: {code, if(missing?, do: nil, else: values)}
  end

  defp post_digest(%{first_model: first_model}, ops) do
    first_model
    |> Model.fold(ops)
    |> Model.digest()
  end

  defp rows(table, columns, order_by) do
    select_list = Enum.map_join(columns, ", ", &~s("#{&1}"))

    {:ok, %{rows: rows}} =
      Connection.query(
        ~s|SELECT #{select_list} FROM "hologram_data"."#{table}" ORDER BY "#{order_by}"|
      )

    rows
  end

  defp schema_rows do
    {:ok, %{rows: columns}} =
      Connection.query(
        "SELECT table_name, column_name, is_nullable FROM information_schema.columns " <>
          "WHERE table_schema = 'hologram_data' ORDER BY table_name, column_name"
      )

    {:ok, %{rows: indexes}} =
      Connection.query(
        "SELECT indexname FROM pg_catalog.pg_indexes WHERE schemaname = 'hologram_data' " <>
          "ORDER BY indexname"
      )

    {columns, indexes}
  end

  defp to_one(entity, name, target, opts) do
    %{op: :add_relationship, entity_type: entity, name: name, type: target, opts: opts, line: 7}
  end

  defp trip_rows do
    {:ok, %{rows: rows}} =
      Connection.query(~s|SELECT to_jsonb(t) FROM "hologram_data"."my_app_trip" t ORDER BY "id"|)

    rows
  end

  describe "run/3, an added to-one with a create backfill" do
    test "makes one row for each source row and points it there", %{scratch: scratch} = context do
      ops =
        create_address([street: [], city: [optional: true]], [
          extract(street: field(:street), city: field(:city))
        ])

      route(scratch, fn ->
        insert_trip("a", street: "Main", city: "Oslo")
        insert_trip("b", street: "Main", city: "Oslo")
        insert_trip("c", street: "Side")

        assert apply_file(context, ops) == :ok

        assert pointed(["street", "city"]) == [
                 {"a", ["Main", "Oslo"]},
                 {"b", ["Main", "Oslo"]},
                 {"c", ["Side", nil]}
               ]

        {:ok, %{rows: [[count, not_null]]}} =
          Connection.query(
            ~s|SELECT count(DISTINCT "address_id"), (SELECT a.attnotnull | <>
              ~s|FROM pg_catalog.pg_attribute a | <>
              ~s|WHERE a.attrelid = 'hologram_data.my_app_trip'::regclass | <>
              ~s|AND a.attname = 'address_id') FROM "hologram_data"."my_app_trip"|
          )

        assert count == 3
        assert not_null
      end)
    end

    test "fills computed values, a default and a to-one, leaving the others nil",
         %{scratch: scratch} = context do
      ops =
        create_address([street: [], kind: [default: "home"], note: [optional: true]], [
          to_one(MyApp.Address, :resident, MyApp.User, optional: true),
          extract(
            street: {:concat, [field(:street), {:value, "!"}]},
            resident_id: field(:owner_id)
          )
        ])

      route(scratch, fn ->
        user_id = insert_row("my_app_user", [])
        insert_trip("a", street: "Main", owner_id: user_id)
        insert_trip("b", street: "Side")

        assert apply_file(context, ops) == :ok

        assert pointed(["street", "kind", "note", "resident_id"]) == [
                 {"a", ["Main!", "home", nil, user_id]},
                 {"b", ["Side!", "home", nil, nil]}
               ]
      end)
    end

    test "fills a to-one with the same reference from an entity and from its id",
         %{scratch: scratch} = context do
      ops =
        create_address([street: []], [
          to_one(MyApp.Address, :host, MyApp.User, optional: true),
          to_one(MyApp.Address, :resident, MyApp.User, optional: true),
          extract(street: field(:street), host: field(:owner), resident_id: field(:owner_id))
        ])

      route(scratch, fn ->
        user_id = insert_row("my_app_user", [])
        insert_trip("a", street: "Main", owner_id: user_id)
        insert_trip("b", street: "Side")

        assert apply_file(context, ops) == :ok

        assert pointed(["street", "host_id", "resident_id"]) == [
                 {"a", ["Main", user_id, user_id]},
                 {"b", ["Side", nil, nil]}
               ]
      end)
    end

    test "fills an enum from a string constant's atom and from its default",
         %{scratch: scratch} = context do
      ops =
        create_address([street: []], [
          attribute(MyApp.Address, :state, :enum, values: [:old, :live], default: :live),
          attribute(MyApp.Address, :level, :enum, values: [:low, :high]),
          extract(street: field(:street), level: {:value, :high})
        ])

      route(scratch, fn ->
        insert_trip("a", street: "Main")

        assert apply_file(context, ops) == :ok

        {:ok, %{rows: rows}} =
          Connection.query(
            ~s|SELECT "state"::text, "level"::text FROM "hologram_data"."my_app_address"|
          )

        assert rows == [["live", "high"]]
      end)
    end

    test "keeps the rows a standing target has", %{scratch: scratch} = context do
      route(scratch, fn ->
        owner_id = insert_row("my_app_user", [])
        insert_trip("a", street: "Main", owner_id: owner_id)

        ops = [
          attribute(MyApp.User, :name, :string, optional: true),
          to_one(
            MyApp.Trip,
            :guide,
            MyApp.User,
            backfill: create(name: field(:street))
          )
        ]

        assert apply_file(context, ops) == :ok
        assert pointed(["name"], "my_app_user", "guide_id") == [{"a", ["Main"]}]
        assert pointed(["id", "name"], "my_app_user", "owner_id") == [{"a", [owner_id, nil]}]
        assert length(rows("my_app_user", ["id"], "id")) == 2
      end)
    end

    test "skips a source row whose every given value is nil when the to-one is optional",
         %{scratch: scratch} = context do
      ops =
        create_address(
          [street: [optional: true], city: [optional: true], kind: [default: "home"]],
          [extract([street: field(:street), city: field(:city)], optional: true)]
        )

      route(scratch, fn ->
        insert_trip("a", street: "Main")
        insert_trip("b", city: "Oslo")
        insert_trip("c")

        assert apply_file(context, ops) == :ok

        assert pointed(["street", "city", "kind"]) == [
                 {"a", ["Main", nil, "home"]},
                 {"b", [nil, "Oslo", "home"]},
                 {"c", nil}
               ]

        assert length(rows("my_app_address", ["id"], "id")) == 2
      end)
    end

    test "makes a row for every source row when the to-one is required",
         %{scratch: scratch} = context do
      ops =
        create_address([street: [optional: true]], [extract(street: field(:street))])

      route(scratch, fn ->
        insert_trip("a")

        assert apply_file(context, ops) == :ok
        assert pointed(["street"]) == [{"a", [nil]}]
      end)
    end

    test "dates the rows as new and keeps the source row's updated_at",
         %{scratch: scratch} = context do
      ops =
        create_address([street: [], city: [optional: true]], [extract(street: field(:street))])

      route(scratch, fn ->
        insert_trip("a", street: "Main")

        stamp_before = Clock.stamp()

        assert apply_file(context, ops) == :ok

        stamp_after = Clock.stamp()

        [[created, updated, server_created, server_updated, created_seq, updated_seq, revisions]] =
          rows(
            "my_app_address",
            ["created_at", "updated_at", "server_created_at", "server_updated_at"] ++
              ["server_created_seq", "server_updated_seq", "$revisions"],
            "id"
          )

        assert [updated, server_created, server_updated] == [created, created, created]
        assert created_seq == updated_seq
        assert created_seq > 0

        stamp = DateTime.to_unix(created, :microsecond)

        # The street has the revision it has in the trip, which lists none, so the trip's created_at.
        assert revisions == %{"street" => @old_stamp}
        assert stamp in stamp_before..stamp_after

        assert [[@old_moment, @old_moment, ^created, trip_seq, trip_revisions]] =
                 rows(
                   "my_app_trip",
                   ["updated_at", "server_created_at", "server_updated_at"] ++
                     ["server_updated_seq", "$revisions"],
                   "id"
                 )

        assert trip_seq > created_seq
        assert trip_revisions == %{"code" => 5}
      end)
    end

    test "lists no revision of an attribute added below the create in the rows made",
         %{scratch: scratch} = context do
      ops =
        create_address([street: []], [
          extract(street: field(:street)),
          attribute(MyApp.Address, :rank, :integer, backfill: 7)
        ])

      route(scratch, fn ->
        insert_trip("a", street: "Main")

        assert apply_file(context, ops) == :ok

        assert rows("my_app_address", ["rank", "$revisions"], "id") == [
                 [7, %{"street" => @old_stamp}]
               ]
      end)
    end

    test "gives every row its own entity id and serial, in source row order across pages",
         %{scratch: scratch} = context do
      ops = create_address([street: []], [extract(street: field(:street))])

      route(scratch, fn ->
        insert_trips(1005)

        assert apply_file(context, ops) == :ok

        {:ok, %{rows: made}} =
          Connection.query(
            ~s|SELECT a."id", a."street" = t."street", a."server_created_seq", | <>
              ~s|a."street_$sort", a."street" FROM "hologram_data"."my_app_trip" t | <>
              ~s|JOIN "hologram_data"."my_app_address" a ON a."id" = t."address_id" ORDER BY t."id"|
          )

        assert length(made) == 1005
        assert Enum.all?(made, fn [_id, same?, _seq, _key, _street] -> same? end)

        assert Enum.all?(made, fn [_id, _same?, _seq, key, street] ->
                 key == SortKey.compute(street)
               end)

        ids = Enum.map(made, fn [id | _rest] -> Codec.decode(id, :id) end)
        serials = Enum.map(made, fn [_id, _same?, seq | _rest] -> seq end)

        assert Enum.all?(ids, &Validator.attribute_value_valid?(&1, :id))

        assert Enum.all?(made, fn [<<_time::48, version::4, _bits::76>> | _rest] ->
                 version == 7
               end)

        assert length(Enum.uniq(ids)) == 1005
        assert serials == Enum.sort(serials)
        assert length(Enum.uniq(serials)) == 1005
      end)
    end

    test "writes the sort and search keys of given and defaulted values",
         %{scratch: scratch} = context do
      long = String.duplicate("Straße ", 12)

      ops = create_address([street: [], kind: [default: long]], [extract(street: field(:street))])

      route(scratch, fn ->
        insert_trip("a", street: long)

        assert apply_file(context, ops) == :ok

        keys = [SortKey.compute(long), SortKey.search_key(long)]

        assert rows("my_app_address", ["street_$sort", "street_$search"], "id") == [keys]
        assert rows("my_app_address", ["kind_$sort", "kind_$search"], "id") == [keys]
      end)
    end

    test "reads the moved attributes a later op deletes", %{scratch: scratch} = context do
      ops =
        create_address([street: [], city: [optional: true]], [
          extract(street: field(:street), city: field(:city)),
          delete_attribute(MyApp.Trip, :street),
          delete_attribute(MyApp.Trip, :city)
        ])

      route(scratch, fn ->
        insert_trip("a", street: "Main", city: "Oslo")

        assert apply_file(context, ops) == :ok
        assert pointed(["street", "city"]) == [{"a", ["Main", "Oslo"]}]

        {columns, _indexes} = schema_rows()
        trip_columns = for ["my_app_trip", column, _nullable] <- columns, do: column

        refute "street" in trip_columns
        refute "city" in trip_columns
      end)
    end

    test "makes every row of a source filling a page exactly", %{scratch: scratch} = context do
      ops = create_address([street: []], [extract(street: field(:street))])

      route(scratch, fn ->
        insert_trips(1000)

        assert apply_file(context, ops) == :ok

        {:ok, %{rows: [[count]]}} =
          Connection.query(
            ~s|SELECT count(DISTINCT a."id") FROM "hologram_data"."my_app_trip" t | <>
              ~s|JOIN "hologram_data"."my_app_address" a ON a."id" = t."address_id" | <>
              ~s|AND a."street" = t."street"|
          )

        assert count == 1000
      end)
    end

    test "fills values read through a to-one and an aggregate, skipping a row when both are nil",
         %{scratch: scratch} = context do
      ops =
        create_address(
          [street: [optional: true], stop: [optional: true], kind: [default: "home"]],
          [
            add_unique(MyApp.Address, [:street, :stop]),
            extract(
              [
                street: {:concat, [{:name, [:owner, :nick]}, {:value, "!"}]},
                stop: {:most_common, {:referencing, MyApp.Stop, :trip}, :name}
              ],
              optional: true
            )
          ]
        )

      route(scratch, fn ->
        user_id = insert_row("my_app_user", nick: "Ann")
        insert_trip("a", owner_id: user_id)
        trip_id = insert_trip("b")
        insert_trip("c")

        for name <- ["Oslo", "Rome", "Rome"],
            do: insert_row("my_app_stop", name: name, trip_id: trip_id)

        assert apply_file(context, ops) == :ok

        assert pointed(["street", "stop", "kind"]) == [
                 {"a", ["Ann!", nil, "home"]},
                 {"b", [nil, "Rome", "home"]},
                 {"c", nil}
               ]

        assert length(rows("my_app_address", ["id"], "id")) == 2
      end)
    end

    test "makes nothing over an empty source", %{scratch: scratch} = context do
      ops = create_address([street: []], [extract(street: field(:street))])

      route(scratch, fn ->
        assert apply_file(context, ops) == :ok
        assert rows("my_app_address", ["id"], "id") == []
      end)
    end

    test "makes rows of one target twice in one file", %{scratch: scratch} = context do
      ops =
        create_address([street: []], [
          extract(street: field(:street)),
          to_one(MyApp.Trip, :billing, MyApp.Address, backfill: create(street: field(:city)))
        ])

      route(scratch, fn ->
        insert_trip("a", street: "Main", city: "Oslo")
        insert_trip("b", street: "Side", city: "Rome")

        assert apply_file(context, ops) == :ok

        assert pointed(["street"]) == [{"a", ["Main"]}, {"b", ["Side"]}]

        assert pointed(["street"], "my_app_address", "billing_id") == [
                 {"a", ["Oslo"]},
                 {"b", ["Rome"]}
               ]

        assert length(rows("my_app_address", ["id"], "id")) == 4
      end)
    end

    test "takes the rows back when a later op fails", context do
      ops =
        create_address([street: []], [
          extract(street: field(:street)),
          update_attribute(MyApp.Trip, :city, optional: false)
        ])

      assert_refused(
        context,
        fn -> insert_trip("a", street: "Main") end,
        ops,
        ~s(cannot make column "city" on table "my_app_trip" required - found 1 row with NULL - ) <>
          "add backfill: <value or expression> to the op, declare default: <value>, keep the attribute " <>
          "optional: true, or fix the data"
      )
    end
  end

  describe "run/3, a tightened to-one with a create backfill" do
    test "makes rows for the source rows pointing at none", %{scratch: scratch} = context do
      ops = [
        attribute(MyApp.User, :name, :string, optional: true),
        %{
          op: :update_relationship,
          entity_type: MyApp.Trip,
          name: :owner,
          changes: [optional: false, backfill: create(name: field(:street))],
          line: 7
        }
      ]

      route(scratch, fn ->
        owner_id = insert_row("my_app_user", [])
        insert_trip("a", street: "Main", owner_id: owner_id)
        insert_trip("b", street: "Side")

        assert apply_file(context, ops) == :ok

        assert [{"a", [^owner_id, nil]}, {"b", [_made_id, "Side"]}] =
                 pointed(["id", "name"], "my_app_user", "owner_id")

        assert length(rows("my_app_user", ["id"], "id")) == 2

        assert [[@old_moment], [moment]] = rows("my_app_trip", ["server_updated_at"], "code")
        assert moment != @old_moment
      end)
    end

    test "makes a row saved meanwhile without a value wait, and be refused",
         %{scratch: scratch, scratch_opts: scratch_opts} = context do
      ops = [
        %{
          op: :update_relationship,
          entity_type: MyApp.Trip,
          name: :owner,
          changes: [optional: false, backfill: create(nick: field(:street))],
          line: 7
        }
      ]

      route(scratch, fn -> insert_trip("a", street: "Main") end)

      holder = start_supervised!({Postgrex, scratch_opts}, id: :holder)
      writer = start_supervised!({Postgrex, scratch_opts}, id: :writer)

      # Stops the migration as it logs the new rows, with its locks held.
      Postgrex.query!(holder, "BEGIN", [])
      Postgrex.query!(holder, ~s|LOCK TABLE "hologram_system"."oplog" IN SHARE MODE|, [])

      migration = Task.async(fn -> route(scratch, fn -> apply_file(context, ops) end) end)

      wait_for_blocked_sessions(scratch_opts, 1)

      save =
        Task.async(fn ->
          Postgrex.query(
            writer,
            ~s|INSERT INTO "hologram_data"."my_app_trip" ("id", "code", "created_at", | <>
              ~s|"server_created_at", "server_created_seq", "server_updated_at", | <>
              ~s|"server_updated_seq", "updated_at", "$revisions") | <>
              ~s|VALUES (gen_random_uuid(), 'b', now(), now(), 0, now(), 0, now(), '{}')|,
            []
          )
        end)

      wait_for_blocked_sessions(scratch_opts, 2)

      Postgrex.query!(holder, "COMMIT", [])

      assert Task.await(migration) == :ok

      assert {:error, %Postgrex.Error{postgres: %{code: :not_null_violation, column: "owner_id"}}} =
               Task.await(save)

      route(scratch, fn ->
        assert pointed(["nick"], "my_app_user", "owner_id") == [{"a", ["Main"]}]
      end)
    end

    test "refuses a key another session takes while the file waits for the target",
         %{create: create, first_model: first_model, scratch: scratch, scratch_opts: scratch_opts} do
      unique =
        migration("20260813100000000", [update_attribute(MyApp.User, :nick, unique: true)])

      tighten =
        migration("20260813142237000", [
          %{
            op: :update_relationship,
            entity_type: MyApp.Trip,
            name: :owner,
            changes: [optional: false, backfill: create(nick: field(:street))],
            line: 7
          }
        ])

      unique_model = Model.fold(first_model, unique.ops)
      post_model = Model.fold(unique_model, tighten.ops)

      {schema, trips} =
        route(scratch, fn ->
          assert run([create, unique], unique_model, @context) == :ok
          insert_trip("a", street: "Main")

          {schema_rows(), trip_rows()}
        end)

      holder = start_supervised!({Postgrex, scratch_opts}, id: :holder)

      Postgrex.query!(holder, "BEGIN", [])

      Postgrex.query!(
        holder,
        ~s|INSERT INTO "hologram_data"."my_app_user" ("id", "nick", "created_at", | <>
          ~s|"server_created_at", "server_created_seq", "server_updated_at", | <>
          ~s|"server_updated_seq", "updated_at", "$revisions") | <>
          ~s|VALUES (gen_random_uuid(), 'Main', now(), now(), 0, now(), 0, now(), '{}')|,
        []
      )

      # The refusal is kept as a value, since a raise would take the linked test down with it.
      migration =
        Task.async(fn ->
          route(scratch, fn ->
            assert_raise RuntimeError, fn ->
              run([create, unique, tighten], post_model, @context)
            end
          end)
        end)

      wait_for_blocked_sessions(scratch_opts, 1)

      Postgrex.query!(holder, "COMMIT", [])

      assert Task.await(migration).message ==
               ~s(the backfill of column "owner_id" on table "my_app_trip" creates rows in ) <>
                 ~s{"my_app_user" that would make 1 key repeat over ("nick") - fix the data or } <>
                 "the backfill, or drop the unique declaration before the op"

      route(scratch, fn ->
        assert schema_rows() == schema
        assert trip_rows() == trips
        assert rows("my_app_user", ["nick"], "nick") == [["Main"]]
      end)
    end

    test "refuses a key repeating after another session changes a row the backfill reads",
         %{create: create, first_model: first_model, scratch: scratch, scratch_opts: scratch_opts} do
      teams =
        migration("20260813100000000", [
          %{op: :create_entity_type, entity_type: MyApp.Team, line: 2},
          attribute(MyApp.Team, :name, :string, optional: true),
          to_one(MyApp.Trip, :team, MyApp.Team, optional: true),
          update_attribute(MyApp.User, :nick, unique: true)
        ])

      tighten =
        migration("20260813142237000", [
          %{
            op: :update_relationship,
            entity_type: MyApp.Trip,
            name: :owner,
            changes: [optional: false, backfill: create(nick: {:name, [:team, :name]})],
            line: 7
          }
        ])

      teams_model = Model.fold(first_model, teams.ops)
      post_model = Model.fold(teams_model, tighten.ops)

      {schema, trips} =
        route(scratch, fn ->
          assert run([create, teams], teams_model, @context) == :ok

          for name <- ["Blue", "Red"] do
            insert_trip(name, team_id: insert_row("my_app_team", name: name))
          end

          {schema_rows(), trip_rows()}
        end)

      holder = start_supervised!({Postgrex, scratch_opts}, id: :holder)

      Postgrex.query!(holder, "BEGIN", [])
      Postgrex.query!(holder, ~s|LOCK TABLE "hologram_data"."my_app_user" IN SHARE MODE|, [])
      Postgrex.query!(holder, ~s|UPDATE "hologram_data"."my_app_team" SET "name" = 'Red'|, [])

      # The refusal is kept as a value, since a raise would take the linked test down with it.
      migration =
        Task.async(fn ->
          route(scratch, fn ->
            assert_raise RuntimeError, fn ->
              run([create, teams, tighten], post_model, @context)
            end
          end)
        end)

      wait_for_blocked_sessions(scratch_opts, 1)

      Postgrex.query!(holder, "COMMIT", [])

      assert Task.await(migration).message ==
               ~s(the backfill of column "owner_id" on table "my_app_trip" creates rows in ) <>
                 ~s{"my_app_user" that would make 1 key repeat over ("nick") - fix the data or } <>
                 "the backfill, or drop the unique declaration before the op"

      route(scratch, fn ->
        assert schema_rows() == schema
        assert trip_rows() == trips
        assert rows("my_app_user", ["nick"], "nick") == []
      end)
    end

    # No check asks about an index over an expression.
    test "leaves a key repeated under an index no check asks about to PostgreSQL's error",
         %{scratch: scratch} = context do
      ops = [
        %{
          op: :update_relationship,
          entity_type: MyApp.Trip,
          name: :owner,
          changes: [optional: false, backfill: create(nick: field(:street))],
          line: 7
        }
      ]

      route(scratch, fn ->
        {:ok, _result} =
          Connection.query(
            ~s|CREATE UNIQUE INDEX "by_hand" ON "hologram_data"."my_app_user" (lower("nick"))|
          )

        insert_row("my_app_user", nick: "main")
        insert_trip("a", street: "Main")

        error = assert_raise Postgrex.Error, fn -> apply_file(context, ops) end

        assert error.postgres.constraint == "by_hand"
      end)
    end

    # Read as NULL, the ids would repeat each other under an index not keeping nulls distinct.
    # The file applies, and the check for drift after it reports the index.
    test "makes rows differing only in a column the framework fills",
         %{scratch: scratch} = context do
      ops = [
        %{
          op: :update_relationship,
          entity_type: MyApp.Trip,
          name: :owner,
          changes: [optional: false, backfill: create(nick: field(:street))],
          line: 7
        }
      ]

      route(scratch, fn ->
        {:ok, _result} =
          Connection.query(
            ~s|CREATE UNIQUE INDEX "by_hand" ON "hologram_data"."my_app_user" ("nick", "id") | <>
              "NULLS NOT DISTINCT"
          )

        insert_trip("a", street: "Main")
        insert_trip("b", street: "Main")

        assert_raise RuntimeError, ~r/index "by_hand" is not derived from the data model/, fn ->
          apply_file(context, ops)
        end

        assert rows("my_app_user", ["nick"], "nick") == [["Main"], ["Main"]]
      end)
    end

    # The backfill gives no value for the column, and stamps the same one on every row it makes.
    test "leaves rows repeating each other in a column the backfill doesn't give to PostgreSQL's error",
         %{scratch: scratch} = context do
      ops = [
        %{
          op: :update_relationship,
          entity_type: MyApp.Trip,
          name: :owner,
          changes: [optional: false, backfill: create(nick: field(:street))],
          line: 7
        }
      ]

      route(scratch, fn ->
        {:ok, _result} =
          Connection.query(
            ~s|CREATE UNIQUE INDEX "by_hand" ON "hologram_data"."my_app_user" ("created_at")|
          )

        insert_trip("a", street: "Main")
        insert_trip("b", street: "Side")

        error = assert_raise Postgrex.Error, fn -> apply_file(context, ops) end

        assert error.postgres.constraint == "by_hand"
      end)
    end

    test "never lowers the revision of a source row's reference", %{scratch: scratch} = context do
      ops = [
        %{
          op: :update_relationship,
          entity_type: MyApp.Trip,
          name: :owner,
          changes: [optional: false, backfill: create(nick: field(:street))],
          line: 7
        }
      ]

      ahead = 9_000_000_000_000_000

      route(scratch, fn ->
        ahead_id = insert_trip("a", street: "Main")
        behind_id = insert_trip("b", street: "Side")

        for {id, revision} <- [{ahead_id, ahead}, {behind_id, 5}] do
          {:ok, _result} =
            Connection.query(
              ~s|UPDATE "hologram_data"."my_app_trip" SET "$revisions" = $2 WHERE "id" = $1|,
              [id, %{"code" => 6, "owner_id" => revision}]
            )
        end

        stamp_before = Clock.stamp()

        assert apply_file(context, ops) == :ok

        [[created_at, revisions] | _rest] =
          rows("my_app_user", ["created_at", "$revisions"], "nick")

        stamp = DateTime.to_unix(created_at, :microsecond)

        assert revisions == %{"nick" => @old_stamp}

        assert rows("my_app_trip", ["code", "$revisions"], "code") == [
                 ["a", %{"code" => 6, "owner_id" => ahead + 1}],
                 ["b", %{"code" => 6, "owner_id" => stamp}]
               ]

        assert stamp in stamp_before..Clock.stamp()
      end)
    end

    test "gives a reference a source row lists no revision of one above the row's created_at",
         %{scratch: scratch} = context do
      ops = [
        %{
          op: :update_relationship,
          entity_type: MyApp.Trip,
          name: :owner,
          changes: [optional: false, backfill: create(nick: field(:street))],
          line: 7
        }
      ]

      ahead = 9_000_000_000_000_001

      route(scratch, fn ->
        trip_id = insert_trip("a", street: "Main")

        {:ok, _result} =
          Connection.query(
            ~s|UPDATE "hologram_data"."my_app_trip" SET "created_at" = $2 WHERE "id" = $1|,
            [trip_id, DateTime.from_unix!(ahead, :microsecond)]
          )

        assert apply_file(context, ops) == :ok

        assert rows("my_app_trip", ["$revisions"], "id") == [
                 [%{"code" => 5, "owner_id" => ahead + 1}]
               ]
      end)
    end
  end

  describe "run/3, the log entries of a create backfill" do
    defp assert_guide_pair_logged(scratch, context, ops) do
      route(scratch, fn ->
        trip_id = insert_trip("a", street: "Main")

        assert apply_file(context, ops) == :ok

        [[address_id]] = rows("my_app_address", ["id"], "id")

        assert [pair] = entries("add_relationship", "MyApp.Address")
        assert pair.entity_id == address_id

        assert pair.new_data == %{"relationship" => "guide", "target_id" => id_text(trip_id)}
      end)
    end

    defp delete_relationship(entity, name) do
      %{op: :delete_relationship, entity_type: entity, name: name, line: 11}
    end

    defp entries(op, type), do: Enum.filter(log(), &(&1.op == op and &1.entity_type == type))

    defp entry_seqs(op, type) do
      for entry <- entries(op, type), do: [entry.entity_id, entry.seq]
    end

    defp id_text(id), do: Codec.decode(id, :id)

    defp rename(op, from, to) do
      Map.merge(%{op: op, from: from, to: to, line: 12}, rename_entity_type(op))
    end

    defp rename_entity_type(:rename_attribute), do: %{entity_type: MyApp.Address}

    defp rename_entity_type(:rename_entity_type), do: %{}

    defp rename_entity_type(:rename_relationship), do: %{entity_type: MyApp.Trip}

    defp widen(name, target, entity \\ MyApp.Trip) do
      %{
        op: :update_relationship,
        entity_type: entity,
        name: name,
        changes: [type: [target], optional: false],
        line: 8
      }
    end

    test "hold each row made and each source row's new reference",
         %{scratch: scratch} = context do
      ops =
        create_address([street: [], city: [optional: true]], [extract(street: field(:street))])

      route(scratch, fn ->
        insert_trip("a", street: "Main")

        assert apply_file(context, ops) == :ok

        [[address_id, address_seq, made_at]] =
          rows("my_app_address", ["id", "server_created_seq", "server_created_at"], "id")

        [[trip_id, trip_seq, ^made_at]] =
          rows("my_app_trip", ["id", "server_updated_seq", "server_updated_at"], "id")

        digest = post_digest(context, ops)

        assert log() == [
                 %{
                   actor_id: nil,
                   authority: "migration",
                   data_model_digest: digest,
                   entity_id: address_id,
                   entity_type: "MyApp.Address",
                   new_data: %{"city" => nil, "street" => "Main"},
                   old_data: nil,
                   op: "create",
                   replica_id: nil,
                   seq: address_seq,
                   server_written_at: made_at,
                   write_batch_seq: nil,
                   written_at: made_at
                 },
                 %{
                   actor_id: nil,
                   authority: "migration",
                   data_model_digest: digest,
                   entity_id: trip_id,
                   entity_type: "MyApp.Trip",
                   new_data: %{"address_id" => id_text(address_id)},
                   old_data: %{"address_id" => nil},
                   op: "update",
                   replica_id: nil,
                   seq: trip_seq,
                   server_written_at: made_at,
                   write_batch_seq: nil,
                   written_at: made_at
                 }
               ]
      end)
    end

    test "hold values of every kind in their JSON form", %{scratch: scratch} = context do
      ops =
        create_address([street: []], [
          attribute(MyApp.Address, :state, :enum,
            values: [:zqx_only_here],
            default: :zqx_only_here
          ),
          attribute(MyApp.Address, :day, :date, default: ~D[2026-01-02]),
          attribute(MyApp.Address, :at, :datetime, default: ~U[2026-01-02 03:04:05Z]),
          attribute(MyApp.Address, :hour, :time, default: ~T[03:04:05]),
          attribute(MyApp.Address, :ratio, :float, default: 1.5),
          attribute(MyApp.Address, :live, :boolean, default: true),
          attribute(MyApp.Address, :token, :uuid,
            default: "7f9c24e8-3b12-4c8f-9a6d-1e5b0c7d2a43"
          ),
          attribute(MyApp.Address, :secret, :string, default: "hidden", server_only: true),
          attribute(MyApp.Address, :note, :string, optional: true),
          to_one(MyApp.Address, :resident, MyApp.User, optional: true),
          extract(street: field(:street), resident_id: field(:owner_id))
        ])

      route(scratch, fn ->
        user_id = insert_row("my_app_user", [])
        insert_trip("a", street: "Main", owner_id: user_id)

        assert apply_file(context, ops) == :ok

        assert [%{new_data: data}] = entries("create", "MyApp.Address")

        assert data == %{
                 "at" => "2026-01-02T03:04:05.000000Z",
                 "day" => "2026-01-02",
                 "hour" => "03:04:05.000000",
                 "live" => true,
                 "note" => nil,
                 "ratio" => 1.5,
                 "resident_id" => id_text(user_id),
                 "secret" => "hidden",
                 "state" => "zqx_only_here",
                 "street" => "Main",
                 "token" => "7f9c24e8-3b12-4c8f-9a6d-1e5b0c7d2a43"
               }
      end)
    end

    test "hold no values when the file leaves the rows made no field",
         %{scratch: scratch} = context do
      ops =
        create_address([street: []], [
          extract(street: field(:street)),
          delete_attribute(MyApp.Address, :street)
        ])

      route(scratch, fn ->
        insert_trip("a", street: "Main")

        assert apply_file(context, ops) == :ok

        [[address_id]] = rows("my_app_address", ["id"], "id")

        assert [%{new_data: data, entity_id: ^address_id}] = entries("create", "MyApp.Address")
        assert data == %{}
      end)
    end

    test "are one per row, under the row's serial, across pages", %{scratch: scratch} = context do
      ops = create_address([street: []], [extract(street: field(:street))])

      route(scratch, fn ->
        insert_trips(2000)

        assert apply_file(context, ops) == :ok

        assert entry_seqs("create", "MyApp.Address") ==
                 rows("my_app_address", ["id", "server_created_seq"], "server_created_seq")

        assert entry_seqs("update", "MyApp.Trip") ==
                 rows("my_app_trip", ["id", "server_updated_seq"], "server_updated_seq")

        assert length(log()) == 4000
      end)
    end

    test "carry serials of their own across two creates into one target",
         %{scratch: scratch} = context do
      ops =
        create_address([street: []], [
          extract(street: field(:street)),
          to_one(MyApp.Trip, :billing, MyApp.Address, backfill: create(street: field(:city)))
        ])

      route(scratch, fn ->
        insert_trip("a", street: "Main", city: "Oslo")
        insert_trip("b", street: "Side", city: "Rome")

        assert apply_file(context, ops) == :ok

        seqs = Enum.map(log(), & &1.seq)

        assert length(seqs) == 8
        assert Enum.uniq(seqs) == seqs

        for {ref, column} <- [{"address_id", "address_id"}, {"billing_id", "billing_id"}] do
          {:ok, %{rows: made}} =
            Connection.query(
              ~s|SELECT a."server_created_seq", t."id", a."id" | <>
                ~s|FROM "hologram_data"."my_app_trip" t | <>
                ~s|JOIN "hologram_data"."my_app_address" a ON a."id" = t."#{column}" | <>
                ~s|ORDER BY t."id"|
            )

          made_seqs = Enum.map(made, &hd/1)
          assert made_seqs == Enum.sort(made_seqs)

          updated =
            for %{new_data: %{^ref => id}} = entry <- entries("update", "MyApp.Trip"),
                do: {entry.entity_id, id}

          assert Enum.sort(updated) ==
                   made
                   |> Enum.map(fn [_seq, trip_id, id] -> {trip_id, id_text(id)} end)
                   |> Enum.sort()
        end

        # Each create's entries have its own time.
        for {ref, column} <- [{"address_id", "address_id"}, {"billing_id", "billing_id"}] do
          {:ok, %{rows: [[made_at]]}} =
            Connection.query(
              ~s|SELECT DISTINCT a."server_created_at" FROM "hologram_data"."my_app_trip" t | <>
                ~s|JOIN "hologram_data"."my_app_address" a ON a."id" = t."#{column}"|
            )

          assert for(
                   %{new_data: %{^ref => _id}} = entry <- entries("update", "MyApp.Trip"),
                   do: {entry.written_at, entry.server_written_at}
                 ) == [{made_at, made_at}, {made_at, made_at}]
        end

        # The second create's link is the row's last, and the first one's entry stays.
        last_seqs = for [seq] <- rows("my_app_trip", ["server_updated_seq"], "id"), do: seq
        billing = for %{new_data: %{"billing_id" => _id}} = entry <- log(), do: entry.seq

        assert Enum.sort(last_seqs) == Enum.sort(billing)
      end)
    end

    test "keep the create of a row a later create links, beside its update",
         %{scratch: scratch} = context do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Address, line: 2},
        attribute(MyApp.Address, :street, :string, []),
        extract(street: field(:street)),
        %{op: :create_entity_type, entity_type: MyApp.Place, line: 3},
        attribute(MyApp.Place, :name, :string, []),
        to_one(MyApp.Address, :place, MyApp.Place, backfill: create(name: field(:street)))
      ]

      route(scratch, fn ->
        insert_trip("a", street: "Main")

        assert apply_file(context, ops) == :ok

        [[place_id]] = rows("my_app_place", ["id"], "id")

        [[address_id, created_seq, updated_seq]] =
          rows("my_app_address", ["id", "server_created_seq", "server_updated_seq"], "id")

        assert updated_seq > created_seq

        assert [create] = entries("create", "MyApp.Address")
        assert {create.entity_id, create.seq} == {address_id, created_seq}
        assert create.new_data["place_id"] == id_text(place_id)

        assert [update] = entries("update", "MyApp.Address")
        assert {update.entity_id, update.seq} == {address_id, updated_seq}
        assert update.new_data["place_id"] == id_text(place_id)
      end)
    end

    test "hold the names and values the rest of the file leaves", %{scratch: scratch} = context do
      ops =
        create_address([street: []], [
          extract(street: field(:street)),
          rename(:rename_attribute, :street, :road),
          rename(:rename_relationship, :address, :stay),
          rename(:rename_entity_type, MyApp.Address, MyApp.Place),
          rename(:rename_entity_type, MyApp.Trip, MyApp.Tour),
          attribute(MyApp.Place, :rank, :integer, backfill: 7)
        ])

      route(scratch, fn ->
        insert_trip("a", street: "Main")

        assert apply_file(context, ops) == :ok

        [[place_id]] = rows("my_app_place", ["id"], "id")

        assert [create, update] = log()

        assert {create.op, create.entity_type} == {"create", "MyApp.Place"}
        assert %{"rank" => 7, "road" => "Main"} = create.new_data
        refute Map.has_key?(create.new_data, "street")

        assert {update.op, update.entity_type} == {"update", "MyApp.Tour"}
        assert update.new_data["stay_id"] == id_text(place_id)
        assert update.old_data == %{"stay_id" => nil}

        assert Enum.uniq([create.data_model_digest, update.data_model_digest]) == [
                 post_digest(context, ops)
               ]
      end)
    end

    test "leave out a link the file drops again, whose source rows stay as they were",
         %{scratch: scratch} = context do
      ops =
        create_address([street: []], [
          extract(street: field(:street)),
          delete_relationship(MyApp.Trip, :address)
        ])

      route(scratch, fn ->
        insert_trip("a", street: "Main")
        trips = trip_rows()

        assert apply_file(context, ops) == :ok
        assert trip_rows() == trips

        assert [%{entity_type: "MyApp.Address", op: "create"} = entry] = log()

        # The source row has no time of this write, so the entry's is the row made's.
        [[made_at]] = rows("my_app_address", ["server_created_at"], "id")
        assert {entry.written_at, entry.server_written_at} == {made_at, made_at}
      end)
    end

    # The second link keeps the row it's made for changed, and only that one is in the log.
    test "leave out the dropped link of a row another create links",
         %{scratch: scratch} = context do
      ops =
        create_address([street: []], [
          extract(street: field(:street)),
          to_one(MyApp.Trip, :billing, MyApp.Address, backfill: create(street: field(:city))),
          delete_relationship(MyApp.Trip, :address)
        ])

      route(scratch, fn ->
        insert_trip("a", street: "Main", city: "Oslo")

        assert apply_file(context, ops) == :ok

        [[trip_seq]] = rows("my_app_trip", ["server_updated_seq"], "id")

        assert [%{new_data: %{"billing_id" => _id} = data, seq: ^trip_seq}] =
                 entries("update", "MyApp.Trip")

        refute Map.has_key?(data, "address_id")

        assert length(entries("create", "MyApp.Address")) == 2
      end)
    end

    test "hold a pair for each link the file widens, the source rows staying as they were",
         %{scratch: scratch} = context do
      ops = [
        %{
          op: :update_relationship,
          entity_type: MyApp.Trip,
          name: :owner,
          changes: [optional: false, backfill: create(nick: field(:street))],
          line: 7
        },
        widen(:owner, MyApp.User),
        delete_attribute(MyApp.Trip, :street),
        rename(:rename_relationship, :owner, :guests),
        rename(:rename_entity_type, MyApp.Trip, MyApp.Tour)
      ]

      route(scratch, fn ->
        owner_id = insert_row("my_app_user", [])
        held_id = insert_trip("a", street: "Main", owner_id: owner_id)
        trip_id = insert_trip("b", street: "Side")
        insert_trips(1200)
        trips = rows("my_app_trip", @source_columns, "id")

        assert apply_file(context, ops) == :ok
        assert rows("my_app_tour", @source_columns, "id") == trips

        pairs = rows("my_app_tour_guests_$join", ["source_id", "target_id"], "source_id")
        made = for [_source_id, target_id] = pair <- pairs, target_id != owner_id, do: pair
        assert length(made) == 1201

        # The pair of the link standing before the file comes first, with the file's fills.
        assert [held | logged] = entries("add_relationship", "MyApp.Tour")

        assert [held.entity_id, held.new_data] == [
                 held_id,
                 %{"relationship" => "guests", "target_id" => id_text(owner_id)}
               ]

        assert for(entry <- logged, do: [entry.entity_id, entry.new_data]) ==
                 for(
                   [source_id, target_id] <- made,
                   do: [
                     source_id,
                     %{"relationship" => "guests", "target_id" => id_text(target_id)}
                   ]
                 )

        assert %{actor_id: nil, old_data: nil, replica_id: nil, write_batch_seq: nil} =
                 pair = Enum.find(logged, &(&1.entity_id == trip_id))

        assert pair.data_model_digest == post_digest(context, ops)

        creates = entries("create", "MyApp.User")
        assert length(creates) == 1201
        assert List.last(creates).seq < hd(logged).seq

        # And the street each trip held, which the file drops.
        assert length(entries("update", "MyApp.Trip")) == 1202
        assert length(log()) == 3605
      end)
    end

    test "leave out the pairs of a widened link the file drops again",
         %{scratch: scratch} = context do
      ops =
        create_address([street: []], [
          extract(street: field(:street)),
          widen(:address, MyApp.Address),
          delete_attribute(MyApp.Trip, :street),
          delete_relationship(MyApp.Trip, :address)
        ])

      route(scratch, fn ->
        insert_trip("a", street: "Main")

        assert apply_file(context, ops) == :ok

        assert [
                 %{entity_type: "MyApp.Trip", op: "update", old_data: %{"street" => "Main"}},
                 %{entity_type: "MyApp.Address", op: "create"}
               ] = log()
      end)
    end

    test "hold a pair for each given to-one the file widens, on the side of the rows made",
         %{scratch: scratch} = context do
      rename = fn from, to ->
        %{op: :rename_relationship, entity_type: MyApp.Stop, from: from, to: to, line: 9}
      end

      given = [name: field(:street), guide_id: field(:owner_id), trip_id: field(:id)]

      ops = [
        to_one(MyApp.Stop, :guide, MyApp.User, optional: true),
        to_one(MyApp.Trip, :stop, MyApp.Stop, optional: true, backfill: create(given)),
        delete_relationship(MyApp.Trip, :stop),
        rename.(:guide, :guides),
        widen(:guides, MyApp.User, MyApp.Stop),
        widen(:trip, MyApp.Trip, MyApp.Stop),
        rename.(:trip, :trips),
        %{op: :rename_entity_type, from: MyApp.Stop, to: MyApp.Place, line: 10}
      ]

      route(scratch, fn ->
        owner_id = insert_row("my_app_user", [])
        insert_trips(1201)

        # The last one, so it comes past a whole page of rows given no id.
        trip_ids = rows("my_app_trip", ["id"], "id")
        [guided_id] = List.last(trip_ids)

        {:ok, _result} =
          Connection.query(
            ~s|UPDATE "hologram_data"."my_app_trip" SET "owner_id" = $1 WHERE "id" = $2|,
            [owner_id, guided_id]
          )

        standing_id = insert_row("my_app_stop", name: "Port", trip_id: guided_id)
        trips = rows("my_app_trip", @source_columns, "id")

        assert apply_file(context, ops) == :ok
        assert rows("my_app_trip", @source_columns, "id") == trips

        logged = fn relationship ->
          for entry <- entries("add_relationship", "MyApp.Place"),
              entry.new_data["relationship"] == relationship,
              do: [entry.entity_id, entry.new_data["target_id"]]
        end

        pairs = rows("my_app_place_trips_$join", ["source_id", "target_id"], "target_id")

        made =
          for [source_id, target_id] <- pairs,
              source_id != standing_id,
              do: [source_id, id_text(target_id)]

        assert length(made) == 1201

        # The pair of the row standing before the file comes first, with the file's fills.
        assert logged.("trips") == [[standing_id, id_text(guided_id)] | made]

        [[guided_place_id]] = for [id, target] <- made, target == id_text(guided_id), do: [id]
        assert logged.("guides") == [[guided_place_id, id_text(owner_id)]]

        creates = entries("create", "MyApp.Place")
        assert length(creates) == 1201
        assert [_standing_pair, first_pair | _rest] = entries("add_relationship", "MyApp.Place")
        assert List.last(creates).seq < first_pair.seq
        assert length(log()) == 2404
      end)
    end

    test "hold the pairs of a given to-one beside the widened link's",
         %{scratch: scratch} = context do
      ops =
        create_address([street: []], [
          to_one(MyApp.Address, :trip, MyApp.Trip, optional: true),
          extract(street: field(:street), trip_id: field(:id)),
          widen(:address, MyApp.Address),
          widen(:trip, MyApp.Trip, MyApp.Address)
        ])

      route(scratch, fn ->
        trip_id = insert_trip("a", street: "Main")

        assert apply_file(context, ops) == :ok

        [[address_id]] = rows("my_app_address", ["id"], "id")

        assert [link] = entries("add_relationship", "MyApp.Trip")
        assert {link.entity_id, link.new_data["target_id"]} == {trip_id, id_text(address_id)}

        assert [given] = entries("add_relationship", "MyApp.Address")
        assert {given.entity_id, given.new_data["target_id"]} == {address_id, id_text(trip_id)}

        # A pair has no row with a time, so both have the time of the rows made with them.
        [[made_at]] = rows("my_app_address", ["server_created_at"], "id")

        for pair <- [link, given] do
          assert {pair.written_at, pair.server_written_at} == {made_at, made_at}
        end
      end)
    end

    test "hold one pair for a given to-one left nil that a later create fills",
         %{scratch: scratch} = context do
      ops =
        create_address([street: []], [
          to_one(MyApp.Address, :owner, MyApp.User, optional: true),
          extract(street: field(:street), owner_id: field(:owner_id)),
          %{
            op: :update_relationship,
            entity_type: MyApp.Address,
            name: :owner,
            changes: [optional: false, backfill: create(nick: field(:street))],
            line: 8
          },
          widen(:owner, MyApp.User, MyApp.Address)
        ])

      route(scratch, fn ->
        owner_id = insert_row("my_app_user", nick: "Ann")
        insert_trip("a", street: "Main", owner_id: owner_id)
        insert_trip("b", street: "Side")

        assert apply_file(context, ops) == :ok

        user_ids =
          for [user_id, nick] <- rows("my_app_user", ["id", "nick"], "nick"),
              do: {nick, id_text(user_id)}

        assert [{"Ann", ann_id}, {"Side", side_id}] = user_ids

        pairs =
          for pair <- entries("add_relationship", "MyApp.Address"),
              do: {pair.entity_id, pair.new_data["target_id"]}

        address_rows = rows("my_app_address", ["street", "id"], "id")
        streets = Map.new(address_rows, &List.to_tuple/1)

        assert Enum.sort(pairs) ==
                 Enum.sort([{streets["Main"], ann_id}, {streets["Side"], side_id}])
      end)
    end

    test "hold one pair for each row of two creates into one target",
         %{scratch: scratch} = context do
      ops =
        create_address([street: []], [
          to_one(MyApp.Address, :trip, MyApp.Trip, optional: true),
          extract([street: field(:street), trip_id: field(:id)], optional: true),
          to_one(MyApp.Trip, :billing, MyApp.Address,
            optional: true,
            backfill: create(street: field(:city), trip_id: field(:id))
          ),
          widen(:trip, MyApp.Trip, MyApp.Address)
        ])

      route(scratch, fn ->
        trip_id = insert_trip("a", street: "Main", city: "Oslo")

        assert apply_file(context, ops) == :ok

        pairs = entries("add_relationship", "MyApp.Address")
        owner_ids = Enum.map(pairs, & &1.entity_id)
        address_ids = for [id] <- rows("my_app_address", ["id"], "id"), do: id

        assert length(owner_ids) == 2
        assert Enum.sort(owner_ids) == Enum.sort(address_ids)
        assert Enum.all?(pairs, &(&1.new_data["target_id"] == id_text(trip_id)))
      end)
    end

    test "hold a pair naming the row another link of the same source row points at",
         %{scratch: scratch} = context do
      ops =
        create_address([street: []], [
          extract(street: field(:street)),
          to_one(MyApp.Address, :host, MyApp.User, backfill: create(nick: field(:street))),
          to_one(MyApp.Address, :guide, MyApp.User,
            optional: true,
            backfill: %Value{term: field(:host_id)}
          ),
          %{
            op: :update_relationship,
            entity_type: MyApp.Address,
            name: :guide,
            changes: [optional: false, backfill: create(nick: field(:street))],
            line: 8
          },
          widen(:guide, MyApp.User, MyApp.Address)
        ])

      route(scratch, fn ->
        insert_trip("a", street: "Main")

        assert apply_file(context, ops) == :ok

        [[user_id]] = rows("my_app_user", ["id"], "id")
        [[address_id]] = rows("my_app_address", ["id"], "id")

        assert [pair] = entries("add_relationship", "MyApp.Address")
        assert pair.entity_id == address_id
        assert pair.new_data == %{"relationship" => "guide", "target_id" => id_text(user_id)}
      end)
    end

    test "hold the pair of a given to-one left nil that a later backfill fills",
         %{scratch: scratch} = context do
      ops =
        create_address([street: []], [
          to_one(MyApp.Trip, :previous, MyApp.Trip, optional: true),
          to_one(MyApp.Address, :origin, MyApp.Trip, optional: true),
          to_one(MyApp.Address, :guide, MyApp.Trip, optional: true),
          extract(
            [street: field(:street), origin_id: field(:id), guide_id: field(:previous_id)],
            optional: true
          ),
          %{
            op: :update_relationship,
            entity_type: MyApp.Address,
            name: :guide,
            changes: [optional: false, backfill: %Value{term: field(:origin_id)}],
            line: 8
          },
          widen(:guide, MyApp.Trip, MyApp.Address)
        ])

      assert_guide_pair_logged(scratch, context, ops)
    end

    test "hold the pair of a to-one added and filled below the create",
         %{scratch: scratch} = context do
      ops =
        create_address([street: []], [
          to_one(MyApp.Address, :origin, MyApp.Trip, optional: true),
          extract([street: field(:street), origin_id: field(:id)], optional: true),
          to_one(MyApp.Address, :guide, MyApp.Trip,
            optional: true,
            backfill: %Value{term: field(:origin_id)}
          ),
          widen(:guide, MyApp.Trip, MyApp.Address)
        ])

      assert_guide_pair_logged(scratch, context, ops)
    end

    test "leave out the pairs of a given to-one the file drops again",
         %{scratch: scratch} = context do
      ops =
        create_address([street: []], [
          to_one(MyApp.Address, :trip, MyApp.Trip, optional: true),
          extract(street: field(:street), trip_id: field(:id)),
          delete_relationship(MyApp.Trip, :address),
          widen(:trip, MyApp.Trip, MyApp.Address),
          delete_relationship(MyApp.Address, :trip)
        ])

      route(scratch, fn ->
        insert_trip("a", street: "Main")

        assert apply_file(context, ops) == :ok
        assert [%{entity_type: "MyApp.Address", op: "create"}] = log()
      end)
    end

    test "leave out a type the file drops again", %{scratch: scratch} = context do
      ops =
        create_address([street: []], [
          extract(street: field(:street)),
          delete_relationship(MyApp.Trip, :address),
          %{op: :delete_entity_type, entity_type: MyApp.Address, line: 12}
        ])

      route(scratch, fn ->
        insert_trip("a", street: "Main")
        trips = trip_rows()

        assert apply_file(context, ops) == :ok
        assert trip_rows() == trips
        assert log() == []
      end)
    end

    test "hold only the rows a tightening points anew", %{scratch: scratch} = context do
      ops = [
        %{
          op: :update_relationship,
          entity_type: MyApp.Trip,
          name: :owner,
          changes: [optional: false, backfill: create(nick: field(:street))],
          line: 7
        }
      ]

      route(scratch, fn ->
        owner_id = insert_row("my_app_user", [])
        insert_trip("a", street: "Main", owner_id: owner_id)
        trip_id = insert_trip("b", street: "Side")

        assert apply_file(context, ops) == :ok

        assert [%{new_data: %{"nick" => "Side"}}] = entries("create", "MyApp.User")
        assert [%{entity_id: ^trip_id}] = entries("update", "MyApp.Trip")
        assert length(log()) == 2
      end)
    end

    test "are none when no row qualifies", %{scratch: scratch} = context do
      ops =
        create_address([street: [optional: true]], [
          extract([street: field(:street)], optional: true)
        ])

      route(scratch, fn ->
        insert_trip("a")
        trips = trip_rows()

        assert apply_file(context, ops) == :ok
        assert for([row] <- trip_rows(), do: [Map.delete(row, "address_id")]) == trips
        assert log() == []
      end)
    end

    test "are written for the creates of each file", %{scratch: scratch} = context do
      %{create: create, first_model: first_model} = context

      second =
        migration(
          "20260813142237000",
          create_address([street: []], [extract(street: field(:street))])
        )

      third =
        migration("20260813142238000", [
          to_one(MyApp.Trip, :billing, MyApp.Address, backfill: create(street: field(:city)))
        ])

      second_model = Model.fold(first_model, second.ops)
      third_model = Model.fold(second_model, third.ops)

      route(scratch, fn ->
        insert_trip("a", street: "Main", city: "Oslo")

        assert run([create, second, third], third_model, @context) == :ok

        digests =
          Enum.map([second_model, second_model, third_model, third_model], &Model.digest/1)

        assert Enum.map(log(), & &1.data_model_digest) == digests
      end)
    end
  end

  # The migrations are written as source, since the recipes are.
  describe "run/3, merging a type back into the one it was extracted from" do
    defp add_fields(opts) do
      """
      update_entity_type MyApp.Trip do
        add_attribute :street, :string, #{opts}
      end
      """
    end

    # Runs the extract, then the merge, with rows inserted before each, expecting the merge's
    # refusal, and checks that the schema and the rows came back as they were before it.
    defp assert_merge_refused(%{scratch: scratch} = context, inserts, files, message) do
      {before_extract, after_extract} = inserts
      {extract, merge} = files
      {extracted, extracted_model} = compiled(context, [extract])
      {merged, merged_model} = compiled(context, [extract, merge])

      route(scratch, fn ->
        before_extract.()

        assert run(extracted, extracted_model, @context) == :ok

        after_extract.()

        schema = schema_rows()
        trips = trip_rows()
        addresses = rows("my_app_address", ["id", "street", "city"], "id")

        error = assert_raise RuntimeError, fn -> run(merged, merged_model, @context) end

        assert error.message == message
        assert schema_rows() == schema
        assert trip_rows() == trips
        assert rows("my_app_address", ["id", "street", "city"], "id") == addresses
      end)
    end

    # Each address with the code of the trip it stores.
    defp address_owners do
      {:ok, %{rows: rows}} =
        Connection.query(
          ~s|SELECT t."code", a."street", a."city" FROM "hologram_data"."my_app_address" a | <>
            ~s|JOIN "hologram_data"."my_app_trip" t ON t."id" = a."trip_id" ORDER BY t."code"|
        )

      rows
    end

    defp columns(table) do
      {columns, _indexes} = schema_rows()

      for [^table, column, _nullable] <- columns, do: column
    end

    # The migrations after the first one, with the model the last of them leaves.
    defp compiled(%{create: create, first_model: first_model}, bodies) do
      files =
        for {body, index} <- Enum.with_index(bodies) do
          version = Integer.to_string(20_260_813_142_237_000 + index)

          migration(version, compile_migration(version, body).__hologram_migration__().ops)
        end

      {[create | files], Enum.reduce(files, first_model, &Model.fold(&2, &1.ops))}
    end

    defp delete_address, do: "delete_entity_type MyApp.Address\n"

    defp delete_link do
      """
      update_entity_type MyApp.Trip do
        delete_relationship :address
      end
      """
    end

    defp extract_to_link(opts) do
      """
      create_entity_type MyApp.Address do
        add_attribute :street, :string, optional: true
        add_attribute :city, :string, optional: true
      end

      update_entity_type MyApp.Trip do
        add_relationship :address, MyApp.Address, #{opts}backfill: create(street: street, city: city)

        delete_attribute :street
        delete_attribute :city
      end
      """
    end

    # Address stores the trip, so the rows are made through a to-one of Trip the file deletes.
    defp extract_to_owner do
      """
      create_entity_type MyApp.Address do
        add_attribute :street, :string, optional: true
        add_attribute :city, :string, optional: true
        add_relationship :trip, MyApp.Trip
      end

      update_entity_type MyApp.Trip do
        add_relationship :tmp_address, MyApp.Address,
          optional: true,
          backfill: create(street: street, city: city, trip_id: id)

        delete_relationship :tmp_address
        delete_attribute :street
        delete_attribute :city
      end
      """
    end

    defp merge_from_owner(opts) do
      add_fields(
        opts <>
          "backfill: fn id -> MyApp.Address |> filter(trip_id == ^id) |> most_common(street) end"
      ) <> delete_address()
    end

    defp not_null?(table, column) do
      {columns, _indexes} = schema_rows()

      [table, column, "NO"] in columns
    end

    test "takes the fields back through the to-one, in required fields too",
         %{scratch: scratch} = context do
      merge =
        """
        update_entity_type MyApp.Trip do
          add_attribute :street, :string, backfill: address.street
          add_attribute :city, :string, optional: true, backfill: address.city
        end
        """ <> delete_link() <> delete_address()

      {files, model} = compiled(context, [extract_to_link(""), merge])

      route(scratch, fn ->
        insert_trip("a", street: "Main", city: "Oslo")
        insert_trip("b", street: "Main", city: "Rome")
        insert_trip("c", street: "Side")

        assert run(files, model, @context) == :ok

        assert rows("my_app_trip", ["code", "street", "city"], "code") == [
                 ["a", "Main", "Oslo"],
                 ["b", "Main", "Rome"],
                 ["c", "Side", nil]
               ]

        assert not_null?("my_app_trip", "street")
        refute not_null?("my_app_trip", "city")
        refute "address_id" in columns("my_app_trip")
        assert columns("my_app_address") == []
      end)
    end

    test "leaves an optional field nil for a row pointing at none",
         %{scratch: scratch} = context do
      merge =
        add_fields("optional: true, backfill: address.street") <>
          delete_link() <> delete_address()

      {files, model} = compiled(context, [extract_to_link("optional: true, "), merge])

      route(scratch, fn ->
        insert_trip("a", street: "Main")
        insert_trip("b")

        assert run(files, model, @context) == :ok

        assert rows("my_app_trip", ["code", "street"], "code") == [["a", "Main"], ["b", nil]]
        refute "address_id" in columns("my_app_trip")
        assert columns("my_app_address") == []
      end)
    end

    test "fills a required field for a row pointing at none from a fallback",
         %{scratch: scratch} = context do
      merge =
        add_fields(~s|backfill: coalesce(address.street, "none")|) <>
          delete_link() <> delete_address()

      {files, model} = compiled(context, [extract_to_link("optional: true, "), merge])

      route(scratch, fn ->
        insert_trip("a", street: "Main")
        insert_trip("b")

        assert run(files, model, @context) == :ok

        assert rows("my_app_trip", ["code", "street"], "code") == [["a", "Main"], ["b", "none"]]
        assert not_null?("my_app_trip", "street")
      end)
    end

    test "refuses a required field for rows pointing at none, counting them", context do
      assert_merge_refused(
        context,
        {fn ->
           insert_trip("a", street: "Main")
           insert_trip("b")
           insert_trip("c")
         end, fn -> :ok end},
        {extract_to_link("optional: true, "),
         add_fields("backfill: address.street") <> delete_link() <> delete_address()},
        ~s(the backfill of column "street" on table "my_app_trip" leaves 2 rows without a ) <>
          "value - give the expression a value for them, like coalesce(..., <value>), or make " <>
          "the attribute optional: true"
      )
    end

    test "takes a field back from the rows pointing at this one, in a required field too",
         %{scratch: scratch} = context do
      {files, model} = compiled(context, [extract_to_owner(), merge_from_owner("")])

      route(scratch, fn ->
        insert_trip("a", street: "Main")
        insert_trip("b", street: "Side")

        assert run(files, model, @context) == :ok

        assert rows("my_app_trip", ["code", "street"], "code") == [["a", "Main"], ["b", "Side"]]
        assert not_null?("my_app_trip", "street")
        assert columns("my_app_address") == []
      end)
    end

    test "takes the most common value of several rows, leaving an optional field nil for none",
         %{scratch: scratch} = context do
      {extracted, extracted_model} = compiled(context, [extract_to_owner()])

      {merged, merged_model} =
        compiled(context, [extract_to_owner(), merge_from_owner("optional: true, ")])

      route(scratch, fn ->
        trip_id = insert_trip("a", street: "Main")

        assert run(extracted, extracted_model, @context) == :ok

        insert_row("my_app_address", street: "Side", trip_id: trip_id)
        insert_row("my_app_address", street: "Side", trip_id: trip_id)
        insert_trip("b")

        assert run(merged, merged_model, @context) == :ok

        assert rows("my_app_trip", ["code", "street"], "code") == [["a", "Side"], ["b", nil]]
        assert columns("my_app_address") == []
      end)
    end

    test "refuses a required field for a row no row points at, counting them", context do
      assert_merge_refused(
        context,
        {fn -> insert_trip("a", street: "Main") end, fn -> insert_trip("b") end},
        {extract_to_owner(), merge_from_owner("")},
        ~s(the backfill of column "street" on table "my_app_trip" leaves 1 row without a ) <>
          "value - give the expression a value for them, like coalesce(..., <value>), or make " <>
          "the attribute optional: true"
      )
    end

    test "makes one row storing each source row through a to-one the file deletes",
         %{scratch: scratch} = context do
      {files, model} = compiled(context, [extract_to_owner()])

      route(scratch, fn ->
        insert_trip("a", street: "Main", city: "Oslo")
        insert_trip("b", street: "Main", city: "Oslo")
        insert_trip("c")

        assert run(files, model, @context) == :ok

        assert address_owners() == [
                 ["a", "Main", "Oslo"],
                 ["b", "Main", "Oslo"],
                 ["c", nil, nil]
               ]

        assert length(rows("my_app_address", ["id"], "id")) == 3
        assert not_null?("my_app_address", "trip_id")
        refute "tmp_address_id" in columns("my_app_trip")
        refute "street" in columns("my_app_trip")
        refute "city" in columns("my_app_trip")
      end)
    end
  end

  describe "RowCreate.run!/1" do
    @tag :requires_superuser
    test "refuses a role that may not create temporary tables, naming the grant",
         %{scratch: scratch, scratch_opts: scratch_opts} do
      database = Mapper.quote_identifier(scratch_opts[:database])

      message =
        "a backfill creating rows needs a temporary table, which this database role may not " <>
          "create - run GRANT TEMPORARY ON DATABASE <database> TO <role>"

      op = %{column: "owner_id", given_sql: nil, table: "my_app_trip"}

      route(scratch, fn ->
        insert_trip("a")

        # A role every server has, as a new one would belong to the whole server.
        for statement <- [
              "REVOKE TEMPORARY ON DATABASE #{database} FROM PUBLIC",
              "GRANT USAGE ON SCHEMA hologram_data TO pg_monitor",
              ~s|GRANT SELECT ON "hologram_data"."my_app_trip" TO pg_monitor|,
              "SET ROLE pg_monitor"
            ] do
          {:ok, _result} = Connection.query(statement)
        end

        assert_raise RuntimeError, message, fn ->
          RowCreate.run!(op)
        end
      end)
    end
  end

  describe "run/3, a create backfill refused before it writes" do
    test "refuses a required field left nil, counting the rows", context do
      assert_refused(
        context,
        fn ->
          insert_trip("a", street: "Main")
          insert_trip("b")
          insert_trip("c")
        end,
        create_address([street: []], [extract(street: field(:street))]),
        ~s(the backfill of column "street" on table "my_app_address" leaves 2 rows without a ) <>
          "value - give its expression a value for them, like coalesce(..., <value>), or make " <>
          "the attribute optional: true"
      )
    end

    test "refuses a required to-one left nil", context do
      assert_refused(
        context,
        fn -> insert_trip("a", street: "Main") end,
        create_address([street: []], [
          to_one(MyApp.Address, :resident, MyApp.User, []),
          extract(street: field(:street), resident_id: field(:owner_id))
        ]),
        ~s(the backfill of column "resident_id" on table "my_app_address" leaves 1 row without a ) <>
          "value - give its expression a value for them, like coalesce(..., <value>), or make " <>
          "the relationship optional: true"
      )
    end

    test "refuses an id no row of its target holds", context do
      assert_refused(
        context,
        fn -> insert_trip("a", street: "Main") end,
        create_address([street: []], [
          to_one(MyApp.Address, :resident, MyApp.User, []),
          extract(
            street: field(:street),
            resident_id: {:coalesce, [field(:owner_id), {:value, @missing_id}]}
          )
        ]),
        ~s(the backfill of column "resident_id" on table "my_app_address" writes an id no ) <>
          "MyApp.User holds in 1 row - change the backfill or add the rows it names"
      )
    end

    test "refuses a value over the bound of a standing unique index", context do
      assert_refused(
        context,
        fn -> insert_trip("a", street: random_text(3000)) end,
        create_address([street: [unique: true]], [extract(street: field(:street))]),
        ~s(the backfill of column "street" on table "my_app_address" writes values breaking the ) <>
          "attribute's rules: must hold at most 2692 bytes (the most its unique index can carry) (1 row) - " <>
          "change the expression or the rule"
      )
    end

    test "refuses keys repeating among the new rows", context do
      assert_refused(
        context,
        fn ->
          insert_trip("a", street: "Main", city: "Oslo")
          insert_trip("b", street: "Main", city: "Oslo")
          insert_trip("c", street: "Main", city: "Rome")
        end,
        create_address([street: [], city: []], [
          add_unique(MyApp.Address, [:street, :city]),
          extract(street: field(:street), city: field(:city))
        ]),
        ~s(the backfill of column "address_id" on table "my_app_trip" creates rows in ) <>
          ~s{"my_app_address" that would make 1 key repeat over ("street", "city") - fix the } <>
          "data or the backfill, or drop the unique declaration before the op"
      )
    end

    # The rows leave city out, so they hold nil in it and repeat the key through it.
    test "refuses keys repeating through a field the new rows leave out", context do
      assert_refused(
        context,
        fn ->
          insert_trip("a", street: "Main", city: "Oslo")
          insert_trip("b", street: "Main", city: "Rome")
        end,
        create_address([street: [], city: [optional: true]], [
          add_unique(MyApp.Address, [:street, :city]),
          extract(street: field(:street))
        ]),
        ~s(the backfill of column "address_id" on table "my_app_trip" creates rows in ) <>
          ~s{"my_app_address" that would make 1 key repeat over ("street", "city") - fix the } <>
          "data or the backfill, or drop the unique declaration before the op"
      )
    end

    test "refuses keys repeating among values read through a to-one and an aggregate", context do
      ops =
        create_address([street: [], stop: [optional: true], kind: [default: "home"]], [
          add_unique(MyApp.Address, [:street, :stop, :kind]),
          extract(
            street: {:name, [:owner, :nick]},
            stop: {:most_common, {:referencing, MyApp.Stop, :trip}, :name}
          )
        ])

      insert_rows = fn ->
        user_id = insert_row("my_app_user", nick: "Ann")

        for {code, stop} <- [{"a", "Rome"}, {"b", "Rome"}, {"c", "Oslo"}] do
          trip_id = insert_trip(code, owner_id: user_id)

          for _time <- 1..2, do: insert_row("my_app_stop", name: stop, trip_id: trip_id)
        end
      end

      assert_refused(
        context,
        insert_rows,
        ops,
        ~s(the backfill of column "address_id" on table "my_app_trip" creates rows in "my_app_address" ) <>
          ~s[that would make 1 key repeat over ("street", "stop", "kind") - fix the data or the ] <>
          "backfill, or drop the unique declaration before the op"
      )
    end

    test "refuses a key repeating one a standing row holds",
         %{create: create, first_model: first_model} = context do
      named =
        migration("20260813100000000", [
          attribute(MyApp.User, :name, :string, optional: true, unique: true)
        ])

      named_model = Model.fold(first_model, named.ops)

      file =
        migration("20260813142237000", [
          to_one(MyApp.Trip, :guide, MyApp.User, backfill: create(name: field(:street)))
        ])

      route(context.scratch, fn ->
        assert run([create, named], named_model, @context) == :ok

        insert_row("my_app_user", name: "Main")
        insert_trip("a", street: "Main")
        insert_trip("b", street: "Side")

        expected_msg =
          ~s(the backfill of column "guide_id" on table "my_app_trip" creates rows in ) <>
            ~s{"my_app_user" that would make 1 key repeat over ("name") - fix the data or the } <>
            "backfill, or drop the unique declaration before the op"

        assert_raise RuntimeError, expected_msg, fn ->
          run([create, named, file], Model.fold(named_model, file.ops), @context)
        end

        assert rows("my_app_user", ["name"], "id") == [["Main"]]
      end)
    end

    test "accepts nils repeating under a unique index", %{scratch: scratch} = context do
      ops =
        create_address([street: [], city: [optional: true, unique: true]], [
          extract(street: field(:street), city: field(:city))
        ])

      route(scratch, fn ->
        insert_trip("a", street: "Main")
        insert_trip("b", street: "Side")

        assert apply_file(context, ops) == :ok
        assert pointed(["city"]) == [{"a", [nil]}, {"b", [nil]}]
      end)
    end
  end

  describe "run/3, a create backfill breaking a declared rule" do
    test "refuses a given value, naming the rule and the rows", context do
      assert_refused(
        context,
        fn ->
          insert_trip("a", street: "Main")
          insert_trip("b", street: "Longer")
        end,
        create_address([street: [max_length: 4]], [extract(street: field(:street))]),
        ~s(the backfill of column "street" on table "my_app_address" writes values breaking the ) <>
          "attribute's rules: must be at most 4 characters (1 row) - change the " <>
          "expression or the rule"
      )
    end

    test "refuses a default a rule tightened above it no longer takes", context do
      assert_refused(
        context,
        fn -> insert_trip("a", street: "Main") end,
        create_address([street: [], kind: [default: "home"]], [
          update_attribute(MyApp.Address, :kind, max_length: 2),
          extract(street: field(:street))
        ]),
        ~s(the backfill of column "kind" on table "my_app_address" writes values breaking the ) <>
          "attribute's rules: must be at most 2 characters (1 row) - change the " <>
          "expression or the rule"
      )
    end
  end

  describe "run/3, an index below a create backfill" do
    test "builds one over a type born in the file after the commit",
         %{scratch: scratch} = context do
      ops =
        create_address([street: [], city: []], [
          extract(street: field(:street), city: field(:city)),
          add_unique(MyApp.Address, [:street, :city])
        ])

      route(scratch, fn ->
        insert_trip("a", street: "Main", city: "Oslo")

        assert apply_file(context, ops) == :ok
        assert ~s(street, city) in index_columns("my_app_address")
      end)
    end

    test "refuses the keys the rows repeat before the commit", context do
      assert_refused(
        context,
        fn ->
          insert_trip("a", street: "Main", city: "Oslo")
          insert_trip("b", street: "Main", city: "Oslo")
        end,
        create_address([street: [], city: []], [
          extract(street: field(:street), city: field(:city)),
          add_unique(MyApp.Address, [:street, :city])
        ]),
        ~s{found 1 duplicate key in "my_app_address" over ("street", "city") - a unique index } <>
          "cannot be built while rows repeat a key - update the rows or drop the unique " <>
          "declaration"
      )
    end

    test "refuses a value over its bound", context do
      assert_refused(
        context,
        fn -> insert_trip("a", street: random_text(3000), city: "Oslo") end,
        create_address([street: [], city: []], [
          extract(street: field(:street), city: field(:city)),
          add_unique(MyApp.Address, [:street, :city])
        ]),
        ~s(the backfill of column "street" on table "my_app_address" writes values breaking the ) <>
          "attribute's rules: must hold at most 1335 bytes (the most its unique index can carry) (1 row) - " <>
          "change the expression or the rule"
      )
    end

    test "refuses the keys a computed add declaring its own index repeats", context do
      assert_refused(
        context,
        fn ->
          insert_trip("a", street: "Main")
          insert_trip("b", street: "Main")
        end,
        create_address([street: []], [
          extract(street: field(:street)),
          attribute(MyApp.Address, :copy, :string,
            unique: true,
            backfill: %Value{term: field(:street)}
          )
        ]),
        ~s{found 1 duplicate key in "my_app_address" over ("copy") - a unique index cannot be } <>
          "built while rows repeat a key - update the rows or drop the unique declaration"
      )
    end

    test "refuses a value over the bound of a computed add's own index", context do
      assert_refused(
        context,
        fn -> insert_trip("a", street: random_text(3000)) end,
        create_address([street: []], [
          extract(street: field(:street)),
          attribute(MyApp.Address, :copy, :string,
            unique: true,
            backfill: %Value{term: field(:street)}
          )
        ]),
        ~s(the backfill of column "copy" on table "my_app_address" writes values breaking the ) <>
          "attribute's rules: must hold at most 2692 bytes (the most its unique index can carry) (1 row) - " <>
          "change the expression or the rule"
      )
    end

    test "never builds one the file drops again", %{scratch: scratch} = context do
      street = random_text(3000)

      ops =
        create_address([street: [], city: []], [
          extract(street: field(:street), city: field(:city)),
          add_unique(MyApp.Address, [:street, :city]),
          %{op: :delete_unique, entity_type: MyApp.Address, fields: [:street, :city], line: 9}
        ])

      route(scratch, fn ->
        insert_trip("a", street: street, city: "Oslo")

        assert apply_file(context, ops) == :ok
        assert pointed(["street"]) == [{"a", [street]}]
        assert index_columns("my_app_address") == ["id"]
      end)
    end
  end

  describe "run/3, a declared default written when a field turns required below a create" do
    setup do
      [default: random_text(2800)]
    end

    test "is refused over the bound of a key standing there", %{default: default} = context do
      ops =
        [optional: true, default: default]
        |> long_default_ops()
        |> Enum.map(fn
          %{op: :add_relationship} = op ->
            put_in(op.opts[:backfill], create(street: field(:street), note: field(:city)))

          op ->
            op
        end)

      assert_refused(context, &insert_main_trip/0, ops, long_default_message())
    end

    test "is refused as the create writes it when the create leaves the field out",
         %{default: default} = context do
      ops = long_default_ops(optional: true, default: default)

      assert_refused(
        context,
        &insert_main_trip/0,
        ops,
        ~s(the backfill of column "note" on table "my_app_address" writes values breaking the ) <>
          "attribute's rules: must hold at most 1335 bytes (the most its unique index " <>
          "can carry) (1 row) - change the expression or the rule"
      )
    end

    test "is refused before anything applies when an op below the create sets it",
         %{default: default} = context do
      ops = long_default_ops([optional: true], default: default)

      expected_msg =
        ~r/the default of :note on MyApp.Address \(line 9\) holds .* must hold at most 1335 bytes/

      route(context.scratch, fn ->
        assert_raise Hologram.CompileError, expected_msg, fn -> apply_file(context, ops) end
      end)
    end

    test "passes when no row holds nil there", %{default: default, scratch: scratch} = context do
      ops = long_default_ops(optional: true, default: default)

      route(scratch, fn -> assert apply_file(context, ops) == :ok end)
    end

    test "passes when it fits the key", %{scratch: scratch} = context do
      ops = long_default_ops(optional: true, default: random_text(1335))

      route(scratch, fn ->
        insert_main_trip()

        assert apply_file(context, ops) == :ok
      end)
    end

    defp insert_main_trip, do: insert_trip("a", street: "Main")

    defp long_default_message do
      "the default of :note on MyApp.Address holds 2800 bytes, and the rows holding nil can't " <>
        ~s{take it as the attribute turns required - the unique key over ("city", "note") } <>
        "carries at most 1335 bytes of it - shorten the default, keep the attribute " <>
        "optional: true, or drop the unique declaration before making it required"
    end

    # The rename keeps the ops below it apart, so the key stands where the default is written.
    defp long_default_ops(note_opts, changes \\ []) do
      later_ops = [
        update_attribute(MyApp.Address, :note, Keyword.put(changes, :optional, false)),
        %{op: :rename_attribute, entity_type: MyApp.Address, from: :street, to: :road, line: 8},
        %{op: :delete_unique, entity_type: MyApp.Address, fields: [:city, :note], line: 9},
        update_attribute(MyApp.Address, :note, default: nil)
      ]

      create_address(
        [street: [], city: [optional: true], note: note_opts],
        [add_unique(MyApp.Address, [:city, :note]), extract(street: field(:street))] ++
          later_ops
      )
    end
  end

  # The lines a draft writes when the create leaves out a member its target requires above it.
  describe "run/3, a member lifted above a create leaving it out and required again below" do
    # Runs the file creating the target, then the one lifting the given member, with a trip and a
    # row of the target there already.
    defp apply_lifted(context, kind, member, zone_values, changes) do
      zone = """
      create_entity_type MyApp.Zone do
        add_attribute :city, :string
        add_#{kind} #{member}
      end
      """

      [name | _rest] = String.split(member, ",")

      lifted = """
      update_entity_type MyApp.Zone do
        update_#{kind} #{name}, optional: true
      end

      update_entity_type MyApp.Trip do
        add_relationship :zone, MyApp.Zone, optional: true, backfill: create(city: street)
        delete_attribute :street
      end

      update_entity_type MyApp.Zone do
        #{changes}
      end
      """

      {standing_files, standing_model} = compiled(context, [zone])
      {files, model} = compiled(context, [zone, lifted])

      assert run(standing_files, standing_model, @context) == :ok

      insert_trip("a", street: "Main")
      insert_row("my_app_zone", [{:city, "Oslo"} | zone_values.()])

      assert run(files, model, @context) == :ok
    end

    test "gives the rows made the default of an attribute changing its type",
         %{scratch: scratch} = context do
      route(scratch, fn ->
        apply_lifted(context, "attribute", ":kind, :integer", fn -> [kind: 7] end, """
        update_attribute :kind, default: 1.5, type: :float
        update_attribute :kind, optional: false, backfill: 1.5
        """)

        assert rows("my_app_zone", ["city", "kind"], "city") == [["Main", 1.5], ["Oslo", 7.0]]
        assert not_null?("my_app_zone", "kind")
      end)
    end

    test "gives the rows made the default an enum gains in the file",
         %{scratch: scratch} = context do
      route(scratch, fn ->
        apply_lifted(
          context,
          "attribute",
          ":kind, :enum, values: [:a]",
          fn -> [kind: "a"] end,
          """
          update_attribute :kind, default: :b, optional: false
          add_enum_value :kind, :b, after: :a
          """
        )

        assert rows("my_app_zone", ["city", "kind"], "city") == [["Main", "b"], ["Oslo", "a"]]
        assert not_null?("my_app_zone", "kind")
      end)
    end

    test "leaves the rows made without links when a to-one turns into a to-many",
         %{scratch: scratch} = context do
      route(scratch, fn ->
        boss_id = insert_row("my_app_user", [])
        boss = fn -> [boss_id: boss_id] end

        apply_lifted(context, "relationship", ":boss, MyApp.User", boss, """
        update_relationship :boss, optional: false, type: [MyApp.User]
        """)

        assert rows("my_app_zone", ["city"], "city") == [["Main"], ["Oslo"]]

        assert [[_oslo_id, ^boss_id]] =
                 rows("my_app_zone_boss_$join", ["source_id", "target_id"], "source_id")
      end)
    end
  end

  # The lines a draft writes when the create gives a value that can be nil to a member that turns
  # optional and gets a value rule.
  test "run/3, gives the rows made values breaking a rule their attribute gets below the create",
       %{scratch: scratch} = context do
    zone = """
    create_entity_type MyApp.Zone do
      add_attribute :city, :string
    end
    """

    extract = """
    update_entity_type MyApp.Zone do
      update_attribute :city, optional: true
    end

    update_entity_type MyApp.Trip do
      add_relationship :zone, MyApp.Zone, optional: true, backfill: create(city: street)
      delete_attribute :street
    end

    update_entity_type MyApp.Zone do
      update_attribute :city, max_length: 9
    end
    """

    route(scratch, fn ->
      {files, model} = compiled(context, [zone, extract])

      insert_trip("a", street: "A long street name")

      assert run(files, model, @context) == :ok
      assert rows("my_app_zone", ["city"], "city") == [["A long street name"]]
    end)
  end

  # The lines a draft writes when the target loses an attribute in a unique key.
  test "run/3, makes rows repeating a key deleted above the create",
       %{scratch: scratch} = context do
    zone = """
    create_entity_type MyApp.Zone do
      add_attribute :city, :string
      add_attribute :kind, :string
      add_unique [:city, :kind]
    end
    """

    extract = """
    update_entity_type MyApp.Zone do
      delete_unique [:city, :kind]
      update_attribute :kind, optional: true
    end

    update_entity_type MyApp.Trip do
      add_relationship :zone, MyApp.Zone, optional: true, backfill: create(city: street)
      delete_attribute :street
    end

    update_entity_type MyApp.Zone do
      delete_attribute :kind
    end
    """

    route(scratch, fn ->
      {files, model} = compiled(context, [zone, extract])

      insert_trip("a", street: "Main")
      insert_trip("b", street: "Main")

      assert run(files, model, @context) == :ok
      assert rows("my_app_zone", ["city"], "city") == [["Main"], ["Main"]]
    end)
  end

  # The line a draft writes when the create gives a value of the type its attribute only gets in the
  # same file.
  test "run/3, gives the rows made values of the type their attribute gets above the create",
       %{scratch: scratch} = context do
    zone = """
    create_entity_type MyApp.Zone do
      add_attribute :city, :integer
    end
    """

    extract = """
    update_entity_type MyApp.Zone do
      update_attribute :city, type: :string
    end

    update_entity_type MyApp.Trip do
      add_relationship :zone, MyApp.Zone, optional: true, backfill: create(city: street)
      delete_attribute :street
    end
    """

    route(scratch, fn ->
      {standing_files, standing_model} = compiled(context, [zone])
      {files, model} = compiled(context, [zone, extract])

      assert run(standing_files, standing_model, @context) == :ok

      insert_trip("a", street: "Main")
      insert_row("my_app_zone", city: 7)

      assert run(files, model, @context) == :ok
      assert rows("my_app_zone", ["city"], "city") == [["7"], ["Main"]]
    end)
  end

  # The line a draft writes when the create links each row back through a to-one that gets its
  # target in the same file.
  test "run/3, links the rows made through a to-one retargeted to the source above the create",
       %{scratch: scratch} = context do
    zone = """
    create_entity_type MyApp.Zone do
      add_attribute :city, :string
      add_relationship :boss, MyApp.User
    end
    """

    extract = """
    update_entity_type MyApp.Zone do
      update_relationship :boss, optional: true, type: MyApp.Trip
    end

    update_entity_type MyApp.Trip do
      add_relationship :zone, MyApp.Zone, optional: true, backfill: create(city: street, boss_id: id)
      delete_attribute :street
    end
    """

    route(scratch, fn ->
      {files, model} = compiled(context, [zone, extract])

      trip_id = insert_trip("a", street: "Main")

      assert run(files, model, @context) == :ok
      assert rows("my_app_zone", ["city", "boss_id"], "city") == [["Main", trip_id]]
    end)
  end

  # The lines a draft suggests when two types each move a value to the other.
  test "run/3, makes no rows for the ones another create made, with creates both ways",
       %{scratch: scratch} = context do
    zone = """
    create_entity_type MyApp.Zone do
      add_attribute :city, :string
      add_attribute :m, :string, optional: true
    end
    """

    extracts = """
    update_entity_type MyApp.Trip do
      add_attribute :m, :string, optional: true
      add_relationship :zone, MyApp.Zone, optional: true, backfill: create(city: street)
      delete_attribute :street
    end

    update_entity_type MyApp.Zone do
      add_relationship :trip, MyApp.Trip, optional: true, backfill: create(m: m)
      delete_attribute :m
    end
    """

    route(scratch, fn ->
      {standing_files, standing_model} = compiled(context, [zone])
      {files, model} = compiled(context, [zone, extracts])

      assert run(standing_files, standing_model, @context) == :ok

      trip_id = insert_trip("a", street: "Main")
      insert_row("my_app_zone", city: "Oslo", m: "x")
      insert_row("my_app_zone", city: "Rome")

      assert run(files, model, @context) == :ok

      assert [["Main", main_id, nil], ["Oslo", _oslo_id, made_id], ["Rome", _rome_id, nil]] =
               rows("my_app_zone", ["city", "id", "trip_id"], "city")

      assert rows("my_app_trip", ["id", "m", "zone_id"], "m") ==
               [[made_id, "x", nil], [trip_id, nil, main_id]]
    end)
  end

  # Past what PostgreSQL's compression could bring under an index entry's size.
  defp random_text(size) do
    size
    |> :crypto.strong_rand_bytes()
    |> Base.encode64()
    |> binary_part(0, size)
  end
end
