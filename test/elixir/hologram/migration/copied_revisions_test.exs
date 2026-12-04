defmodule Hologram.Migration.CopiedRevisionsTest do
  # What a backfill stores as the time of the values it copies, and which of two edits made around a
  # migration wins for it. Here an edit is judged as the server judges it once the migration ran: by its
  # stamp against the revisions of the row holding the value now. The scratch tier for the reason
  # BackfillTest gives.
  #
  # async: false - every module of the scratch tier opens raw sessions beside its scratch
  # connection.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import Hologram.Migrator, only: [run: 3]

  alias Hologram.DB.Clock
  alias Hologram.DB.Connection
  alias Hologram.DB.Merge
  alias Hologram.DB.Revisions
  alias Hologram.Entity.Model

  @add_address """
  update_entity_type MyApp.Visit do
    add_relationship :address, MyApp.Address, backfill: create(city: city)
    delete_attribute :city
  end
  """

  @add_optional_address """
  update_entity_type MyApp.Visit do
    add_relationship :address, MyApp.Address,
      optional: true,
      backfill: create(city: city, country: country)

    delete_attribute :city
    delete_attribute :country
  end
  """

  @context %{
    otp_app: "hologram",
    env: "test",
    hologram_version: "0.5.0",
    timestamp: ~U[2026-08-13 09:15:22.000000Z]
  }

  @move_to_title """
  update_entity_type MyApp.Visit do
    add_attribute :title, :string, optional: true, backfill: city
    delete_attribute :city
  end
  """

  # The times are hours apart, so however long a migration takes, their order stays.

  # The rows were made this many seconds before the migration.
  @created 4 * 60 * 60

  # The value was there this many seconds before the migration.
  @written 3 * 60 * 60

  # Somebody changed it in a tab that was offline.
  @edited 2 * 60 * 60

  # Somebody else changed it later, and this one arrived before the migration.
  @edited_later 60 * 60

  setup %{scratch: scratch} do
    create =
      compile_migration("20260813091522000", """
      create_entity_type MyApp.User do
        add_attribute :name, :string, optional: true
      end

      create_entity_type MyApp.Address do
        add_attribute :city, :string, optional: true
        add_attribute :country, :string, optional: true
      end

      create_entity_type MyApp.Visit do
        add_attribute :city, :string, optional: true
        add_attribute :country, :string, optional: true
        add_attribute :label, :string, optional: true
        add_relationship :keeper, MyApp.User, optional: true
        add_relationship :place, MyApp.Address, optional: true
        add_relationship :users, [MyApp.User]
      end

      create_entity_type MyApp.Note do
        add_attribute :text, :string, optional: true
        add_relationship :visit, MyApp.Visit, optional: true
      end
      """)

    route(scratch, fn -> migrate([create]) end)

    [create: create]
  end

  defp add_title(backfill) do
    """
    update_entity_type MyApp.Visit do
      add_attribute :title, :string, optional: true, backfill: #{backfill}
    end
    """
  end

  # The stamp of an edit made the given seconds before now.
  defp ago(seconds), do: Clock.stamp() - seconds * 1_000_000

  # Runs the given migration over the rows there are, and returns stamps from right before and after it.
  defp deploy(%{create: create}, body) do
    migration = compile_migration("20260813142237000", body)

    stamp_before = Clock.stamp()
    migrate([create, migration])

    {stamp_before, Clock.stamp()}
  end

  defp insert(table, values, revisions \\ %{}) do
    columns = Enum.map_join(values, &~s(, "#{elem(&1, 0)}"))

    placeholders =
      values
      |> Enum.with_index(2)
      |> Enum.map_join(fn {_value, position} -> ", $#{position}" end)

    {:ok, %{rows: [[id]]}} =
      Connection.query(
        ~s|INSERT INTO "hologram_data"."my_app_#{table}" ("id", "created_at", | <>
          ~s|"server_created_at", "server_created_seq", "server_updated_at", | <>
          ~s|"server_updated_seq", "updated_at", "$revisions"#{columns}) | <>
          "SELECT gen_random_uuid(), t, t, 0, t, 0, t, $1#{placeholders} " <>
          ~s|FROM (SELECT now() - interval '#{@created} seconds' AS t) AS m RETURNING "id"|,
        [revisions | Enum.map(values, &elem(&1, 1))]
      )

    id
  end

  # Whether a delete of the only row of the given table goes through, made the given seconds ago over the
  # revisions the row had then. The columns it lists no revision for were last set when it was made, before
  # any delete here, so they never stop one.
  defp deletes?(table, seen, seconds) do
    Merge.resolve_delete(seen, ago(seconds), revisions(table)) == :delete
  end

  # Whether an edit of the given column of the only row of the given table lands, made the given seconds
  # ago over the value that was there.
  defp lands?(table, column, written, seconds) do
    stored = %{column => revision(table, column)}

    {winners, _lost} =
      Merge.resolve(%{column => "Moss"}, %{column => written}, ago(seconds), stored)

    winners != %{}
  end

  # Whether an edit made the given seconds ago is followed over the given reference of the visit, which a
  # newer reference than the edit stops.
  defp leads?(column, seconds), do: revision("visit", column) <= ago(seconds)

  defp migrate(modules) do
    migrations =
      for module <- modules do
        %{ops: ops, version: version} = module.__hologram_migration__()

        %{ops: ops, path: "app/migrations/#{version}.ex", version: version}
      end

    model = Enum.reduce(migrations, Model.empty(), &Model.fold(&2, &1.ops))

    assert run(migrations, model, @context) == :ok
  end

  # The revision the given column of the only row of the given table has, listed or not.
  defp revision(table, column) do
    {:ok, %{rows: [[revision]]}} =
      Connection.query(
        ~s|SELECT #{Revisions.stored_sql("'#{column}'")} FROM "hologram_data"."my_app_#{table}"|
      )

    revision
  end

  # The revisions the only row of the given table lists.
  defp revisions(table) do
    {:ok, %{rows: [[revisions]]}} =
      Connection.query(~s|SELECT "$revisions" FROM "hologram_data"."my_app_#{table}"|)

    revisions
  end

  defp value(table, column) do
    {:ok, %{rows: [[value]]}} =
      Connection.query(~s|SELECT "#{column}" FROM "hologram_data"."my_app_#{table}"|)

    value
  end

  describe "run/3, an edit made before the migration and arriving after it" do
    test "lands in the row a create made when nobody else changed the value",
         %{scratch: scratch} = context do
      route(scratch, fn ->
        written = ago(@written)
        insert("visit", [city: "Oslo"], %{"city" => written})
        deploy(context, @add_address)

        assert value("address", "city") == "Oslo"
        assert leads?("address_id", @edited)
        assert lands?("address", "city", written, @edited)
      end)
    end

    test "loses in the row a create made to a newer edit", %{scratch: scratch} = context do
      route(scratch, fn ->
        insert("visit", [city: "Bergen"], %{"city" => ago(@edited_later)})
        deploy(context, @add_address)

        assert leads?("address_id", @edited)
        refute lands?("address", "city", ago(@written), @edited)
      end)
    end

    test "lands in a backfilled field when nobody else changed the value",
         %{scratch: scratch} = context do
      route(scratch, fn ->
        written = ago(@written)
        insert("visit", [city: "Oslo"], %{"city" => written})
        deploy(context, @move_to_title)

        assert value("visit", "title") == "Oslo"
        assert lands?("visit", "title", written, @edited)
      end)
    end

    test "loses in a backfilled field to a newer edit", %{scratch: scratch} = context do
      route(scratch, fn ->
        insert("visit", [city: "Bergen"], %{"city" => ago(@edited_later)})
        deploy(context, @move_to_title)

        refute lands?("visit", "title", ago(@written), @edited)
      end)
    end

    test "loses in a renamed field to a newer edit", %{scratch: scratch} = context do
      route(scratch, fn ->
        insert("visit", [city: "Bergen"], %{"city" => ago(@edited_later)})

        deploy(context, """
        update_entity_type MyApp.Visit do
          rename_attribute :city, :title
        end
        """)

        refute lands?("visit", "title", ago(@written), @edited)
      end)
    end

    test "lands in a field filled through the reference it changes, whatever changed behind that",
         %{scratch: scratch} = context do
      route(scratch, fn ->
        place = ago(@written)
        address_id = insert("address", [city: "Oslo"], %{"city" => ago(@edited_later)})
        insert("visit", [place_id: address_id], %{"place_id" => place})

        deploy(context, """
        update_entity_type MyApp.Visit do
          add_attribute :title, :string, optional: true, backfill: place.city
          delete_relationship :place
        end
        """)

        assert value("visit", "title") == "Oslo"
        assert lands?("visit", "title", place, @edited)
      end)
    end

    test "loses in a field filled through a reference to a newer change of that",
         %{scratch: scratch} = context do
      route(scratch, fn ->
        address_id = insert("address", [city: "Oslo"], %{"city" => ago(@written)})
        insert("visit", [place_id: address_id], %{"place_id" => ago(@edited_later)})
        deploy(context, add_title("place.city"))

        refute lands?("visit", "title", ago(@written), @edited)
      end)
    end
  end

  describe "run/3, a delete made before the migration and arriving after it" do
    test "goes through when a field was filled with a count", %{scratch: scratch} = context do
      route(scratch, fn ->
        seen = %{"city" => ago(@written)}
        insert("visit", [city: "Oslo"], seen)

        deploy(context, """
        update_entity_type MyApp.Visit do
          add_attribute :user_count, :integer, backfill: count(users)
        end
        """)

        assert value("visit", "user_count") == 0
        assert deletes?("visit", seen, @edited)
      end)
    end

    test "goes through when a field was filled with when the row was updated",
         %{scratch: scratch} = context do
      route(scratch, fn ->
        seen = %{"city" => ago(@written)}
        insert("visit", [city: "Oslo"], seen)

        deploy(context, """
        update_entity_type MyApp.Visit do
          add_attribute :seen_at, :datetime, backfill: updated_at
        end
        """)

        assert value("visit", "seen_at") == value("visit", "updated_at")
        assert deletes?("visit", seen, @edited)
      end)
    end

    test "goes through when a field was filled from another row's field changed later",
         %{scratch: scratch} = context do
      route(scratch, fn ->
        seen = %{"place_id" => ago(@written)}
        address_id = insert("address", [city: "Oslo"], %{"city" => ago(@edited_later)})
        insert("visit", [place_id: address_id], seen)
        deploy(context, add_title("place.city"))

        assert value("visit", "title") == "Oslo"
        assert deletes?("visit", seen, @edited)
      end)
    end

    test "is dropped when a field was filled from one of the row's own changed later",
         %{scratch: scratch} = context do
      route(scratch, fn ->
        insert("visit", [city: "Bergen"], %{"city" => ago(@edited_later)})
        deploy(context, @move_to_title)

        refute deletes?("visit", %{"city" => ago(@written)}, @edited)
      end)
    end
  end

  describe "run/3, an edit made after the migration" do
    test "lands in the row a create made", %{scratch: scratch} = context do
      route(scratch, fn ->
        insert("visit", [city: "Bergen"], %{"city" => ago(@edited_later)})
        deploy(context, @add_address)

        assert leads?("address_id", 0)
        assert lands?("address", "city", ago(@written), 0)
      end)
    end

    test "lands in a backfilled field", %{scratch: scratch} = context do
      route(scratch, fn ->
        insert("visit", [city: "Bergen"], %{"city" => ago(@edited_later)})
        deploy(context, @move_to_title)

        assert lands?("visit", "title", ago(@written), 0)
      end)
    end
  end

  describe "run/3, the revision of a backfilled field" do
    test "is the newest of several fields", %{scratch: scratch} = context do
      route(scratch, fn ->
        city = ago(@written)
        country = ago(@edited_later)

        insert(
          "visit",
          [city: "Oslo", country: "Norway"],
          %{"city" => city, "country" => country}
        )

        deploy(context, add_title(~s|fn city, country -> query(city <> ", " <> country) end|))

        assert value("visit", "title") == "Oslo, Norway"

        assert revisions("visit") == %{
                 "city" => city,
                 "country" => country,
                 "title" => country
               }
      end)
    end

    test "is none for a constant", %{scratch: scratch} = context do
      route(scratch, fn ->
        city = ago(@written)
        insert("visit", [city: "Oslo"], %{"city" => city})
        deploy(context, add_title(~s("none")))

        assert value("visit", "title") == "none"
        assert revisions("visit") == %{"city" => city}
      end)
    end

    test "is none when the field copied has none", %{scratch: scratch} = context do
      route(scratch, fn ->
        insert("visit", city: "Oslo")
        deploy(context, add_title("city"))

        assert value("visit", "title") == "Oslo"
        assert revisions("visit") == %{}
      end)
    end

    test "is the reference's for a path, whatever changed behind it",
         %{scratch: scratch} = context do
      route(scratch, fn ->
        place = ago(@written)
        address_id = insert("address", [city: "Oslo"], %{"city" => ago(@edited_later)})
        insert("visit", [place_id: address_id], %{"place_id" => place})

        deploy(context, add_title("place.city"))

        assert value("visit", "title") == "Oslo"
        assert revisions("visit") == %{"place_id" => place, "title" => place}
      end)
    end

    test "is the reference's when it leads nowhere", %{scratch: scratch} = context do
      route(scratch, fn ->
        place = ago(@edited_later)
        insert("visit", [], %{"place_id" => place})

        deploy(context, add_title("place.city"))

        assert value("visit", "title") == nil
        assert revisions("visit") == %{"place_id" => place, "title" => place}
      end)
    end

    test "is the row's created_at when no row points at it", %{scratch: scratch} = context do
      route(scratch, fn ->
        insert("visit", [])

        deploy(
          context,
          add_title("fn id -> MyApp.Note |> filter(visit_id == ^id) |> most_common(text) end")
        )

        assert value("visit", "title") == nil
        assert revisions("visit") == %{}
      end)
    end

    test "is the newest of the rows pointing at the row", %{scratch: scratch} = context do
      route(scratch, fn ->
        newest = ago(@edited_later)
        visit_id = insert("visit", [])
        other_id = insert("visit", city: "other")

        insert("note", [text: "a", visit_id: visit_id], %{"text" => ago(@written)})
        insert("note", [text: "a", visit_id: visit_id], %{"visit_id" => newest})
        insert("note", [text: "b", visit_id: visit_id], %{"text" => ago(@edited)})
        insert("note", [text: "c", visit_id: other_id], %{"text" => Clock.stamp()})

        deploy(
          context,
          add_title("fn id -> MyApp.Note |> filter(visit_id == ^id) |> most_common(text) end")
        )

        {:ok, %{rows: rows}} =
          Connection.query(
            ~s|SELECT "title", "$revisions" FROM "hologram_data"."my_app_visit" WHERE "id" = $1|,
            [visit_id]
          )

        assert rows == [["a", %{"title" => newest}]]
      end)
    end

    test "is the newest of the fields an Elixir fn takes", %{scratch: scratch} = context do
      route(scratch, fn ->
        city = ago(@edited_later)

        insert(
          "visit",
          [city: "Oslo", label: "x"],
          %{"city" => city, "label" => ago(@written), "country" => Clock.stamp()}
        )

        deploy(context, add_title("fn city, label -> String.upcase(city) <> label end"))

        assert value("visit", "title") == "OSLOx"
        assert revisions("visit")["title"] == city
      end)
    end

    test "is stored when an Elixir fn gives nil too", %{scratch: scratch} = context do
      route(scratch, fn ->
        city = ago(@edited_later)
        insert("visit", [], %{"city" => city})

        deploy(context, add_title("fn city -> if city, do: String.upcase(city) end"))

        assert value("visit", "title") == nil
        assert revisions("visit") == %{"city" => city, "title" => city}
      end)
    end

    test "is the copied reference's for a to-one", %{scratch: scratch} = context do
      route(scratch, fn ->
        keeper = ago(@written)
        user_id = insert("user", [])
        insert("visit", [keeper_id: user_id], %{"keeper_id" => keeper})

        deploy(context, """
        update_entity_type MyApp.Visit do
          add_relationship :owner, MyApp.User, backfill: keeper
        end
        """)

        assert value("visit", "owner_id") == user_id
        assert revisions("visit") == %{"keeper_id" => keeper, "owner_id" => keeper}
      end)
    end

    test "stays as it was when only the rows holding nil are filled",
         %{scratch: scratch} = context do
      route(scratch, fn ->
        emptied = ago(@written)
        revisions = %{"city" => ago(@edited_later), "country" => emptied, "label" => emptied}
        insert("visit", [city: "Oslo"], revisions)

        deploy(context, """
        update_entity_type MyApp.Visit do
          update_attribute :country, optional: false, backfill: fn city -> String.upcase(city) end
          update_attribute :label, optional: false, backfill: city
        end
        """)

        assert value("visit", "country") == "OSLO"
        assert value("visit", "label") == "Oslo"
        assert revisions("visit") == revisions
        assert lands?("visit", "label", emptied, @edited)
      end)
    end
  end

  describe "run/3, the revisions a create leaves" do
    test "are the newest of the fields a value is made from, and the migration's for the others",
         %{scratch: scratch} = context do
      route(scratch, fn ->
        city = ago(@written)
        country = ago(@edited_later)

        insert(
          "visit",
          [city: "Oslo", country: "Norway"],
          %{"city" => city, "country" => country}
        )

        {stamp_before, stamp_after} =
          deploy(context, """
          create_entity_type MyApp.Stop do
            add_attribute :city, :string
            add_attribute :full, :string
            add_attribute :kind, :string
            add_attribute :note, :string, optional: true
          end

          update_entity_type MyApp.Visit do
            add_relationship :stop, MyApp.Stop,
              backfill: create(city: city, full: city <> country, kind: "home")
          end
          """)

        assert revisions("stop") == %{"city" => city, "full" => country}
        assert revision("stop", "kind") in stamp_before..stamp_after
        assert revision("stop", "note") == revision("stop", "kind")
      end)
    end

    test "are the newest along a path, and the migration's for a count",
         %{scratch: scratch} = context do
      route(scratch, fn ->
        city = ago(@edited_later)
        address_id = insert("address", [city: "Oslo"], %{"city" => city})
        insert("visit", [place_id: address_id], %{"place_id" => ago(@written)})

        {stamp_before, stamp_after} =
          deploy(context, """
          create_entity_type MyApp.Stop do
            add_attribute :city, :string, optional: true
            add_attribute :user_count, :integer
          end

          update_entity_type MyApp.Visit do
            add_relationship :stop, MyApp.Stop,
              backfill: create(city: place.city, user_count: count(users))
          end
          """)

        assert revisions("stop") == %{"city" => city}
        assert revision("stop", "user_count") in stamp_before..stamp_after
      end)
    end

    test "are the source row's created_at for a field copied from one nobody edited",
         %{scratch: scratch} = context do
      route(scratch, fn ->
        insert("visit", city: "Oslo")
        created = revision("visit", "city")
        deploy(context, @add_address)

        assert revisions("address") == %{"city" => created}
        assert lands?("address", "city", created, @edited)
      end)
    end

    test "are none for the link of a to-one the migration adds", %{scratch: scratch} = context do
      route(scratch, fn ->
        written = ago(@written)
        insert("visit", [city: "Oslo", label: "x"], %{"city" => written, "label" => written})
        deploy(context, @add_address)

        assert revisions("visit") == %{"label" => written}
      end)
    end

    test "are the migration's for the link of a to-one that was there",
         %{scratch: scratch} = context do
      route(scratch, fn ->
        written = ago(@written)
        insert("visit", [city: "Oslo"], %{"city" => written, "place_id" => written})

        {stamp_before, stamp_after} =
          deploy(context, """
          update_entity_type MyApp.Visit do
            update_relationship :place, optional: false, backfill: create(city: city)
          end
          """)

        assert revisions("address")["city"] == written
        assert %{"city" => ^written, "place_id" => stamp} = revisions("visit")
        assert stamp in stamp_before..stamp_after
        refute leads?("place_id", @edited)
      end)
    end
  end

  describe "run/3, the revision a create leaves on the link where every given value is nil" do
    test "is the newest of the values' times, and an older edit loses to it",
         %{scratch: scratch} = context do
      route(scratch, fn ->
        cleared = ago(@edited_later)

        insert("visit", [label: "x"], %{"city" => cleared, "country" => ago(@written)})
        deploy(context, @add_optional_address)

        assert value("visit", "address_id") == nil
        assert revisions("visit") == %{"address_id" => cleared}
        refute leads?("address_id", @edited)
        assert leads?("address_id", 10)
      end)
    end

    test "is left beside the rows made for others", %{scratch: scratch} = context do
      route(scratch, fn ->
        cleared = ago(@edited_later)
        cleared_id = insert("visit", [], %{"city" => cleared})
        moved_id = insert("visit", [city: "Oslo"], %{"city" => ago(@written)})

        deploy(context, @add_optional_address)

        {:ok, %{rows: rows}} =
          Connection.query(~s|SELECT "id", "$revisions" FROM "hologram_data"."my_app_visit"|)

        assert Map.new(rows, &List.to_tuple/1) == %{
                 cleared_id => %{"address_id" => cleared},
                 moved_id => %{}
               }
      end)
    end

    test "lets a later delete of the row and an older edit of another field through",
         %{scratch: scratch} = context do
      route(scratch, fn ->
        written = ago(@written)

        insert("visit", [label: "x"], %{"city" => ago(@edited), "label" => written})
        deploy(context, @add_optional_address)

        assert deletes?("visit", %{"label" => written}, @edited_later)
        assert lands?("visit", "label", written, @edited + 30 * 60)
      end)
    end

    test "is none when the values have no times", %{scratch: scratch} = context do
      route(scratch, fn ->
        insert("visit", label: "x")
        deploy(context, @add_optional_address)

        assert revisions("visit") == %{}
      end)
    end

    test "leaves out the times of other rows", %{scratch: scratch} = context do
      route(scratch, fn ->
        pointed = ago(@written)
        address_id = insert("address", [], %{"city" => ago(@edited_later)})
        insert("visit", [place_id: address_id], %{"place_id" => pointed})

        deploy(context, """
        create_entity_type MyApp.Stop do
          add_attribute :city, :string, optional: true
        end

        update_entity_type MyApp.Visit do
          add_relationship :stop, MyApp.Stop, optional: true, backfill: create(city: place.city)
        end
        """)

        assert value("visit", "stop_id") == nil
        assert revisions("visit") == %{"place_id" => pointed, "stop_id" => pointed}
      end)
    end

    test "is none when the file drops the link again", %{scratch: scratch} = context do
      route(scratch, fn ->
        cleared = ago(@edited_later)
        insert("visit", [label: "x"], %{"city" => cleared})

        deploy(context, """
        update_entity_type MyApp.Visit do
          add_relationship :address, MyApp.Address, optional: true, backfill: create(city: city)
          delete_relationship :address
        end
        """)

        assert revisions("visit") == %{"city" => cleared}
      end)
    end
  end
end
