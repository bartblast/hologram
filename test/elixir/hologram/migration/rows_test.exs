defmodule Hologram.Migration.RowsTest do
  use Hologram.Test.BasicCase, async: true

  alias Hologram.Entity.Model
  alias Hologram.Migration.Loader
  alias Hologram.Migration.Rows

  @base_version "20260813091500000"
  @version "20260813091600000"

  @base """
  create_entity_type MyApp.Guide do
    add_attribute :name, :string
  end

  create_entity_type MyApp.Tag do
    add_attribute :label, :string
  end

  create_entity_type MyApp.Trip do
    add_attribute :note, :string, optional: true
    add_attribute :title, :string

    add_relationship :guide, MyApp.Guide, optional: true
    add_relationship :tags, [MyApp.Tag]
  end

  create_entity_type MyApp.Stop do
    add_attribute :place, :string

    add_relationship :trip, MyApp.Trip
  end
  """

  defp context(body, base_extra \\ "") do
    base = compile_migration(@base_version, @base <> base_extra)
    migration = compile_migration(@version, body)

    context_of([base, migration], @version)
  end

  defp context_of(modules, version) do
    modules
    |> Loader.from_modules!()
    |> Rows.context(version)
  end

  defp migrate(body, entity_type, row) do
    body
    |> context()
    |> Rows.migrate(entity_type, row)
  end

  describe "context/2" do
    test "holds the model right before the migration, folded from the earlier ones" do
      base = compile_migration(@base_version, @base)

      renaming =
        compile_migration(@version, """
        update_entity_type MyApp.Trip do
          rename_attribute :title, :name
        end
        """)

      adding =
        compile_migration("20260813091700000", """
        update_entity_type MyApp.Trip do
          add_attribute :rating, :integer, backfill: 5
        end
        """)

      migrations = Loader.from_modules!([base, renaming, adding])
      context = Rows.context(migrations, "20260813091700000")

      assert Rows.migrate(context, MyApp.Trip, %{id: "trip", name: "Paris"}) == %{
               id: "trip",
               name: "Paris",
               rating: 5
             }

      assert_raise Hologram.MisuseError, ~r/MyApp.Trip has no field :title/, fn ->
        Rows.migrate(context, MyApp.Trip, %{title: "Paris"})
      end
    end

    test "leaves out the migrations after the given one" do
      base = compile_migration(@base_version, @base)

      later =
        compile_migration(@version, """
        update_entity_type MyApp.Trip do
          rename_attribute :title, :name
        end
        """)

      context = context_of([base, later], @base_version)

      assert context.model == Model.empty()

      ops = for chunk <- context.chunks, {op, _pre, _post, _chunk_model} <- chunk, do: op

      assert ops == base.__hologram_migration__().ops
    end

    test "raises for a draft at or before the migration" do
      base = compile_migration(@base_version, @base)

      draft =
        compile_migration(@version, """
        update_entity_type MyApp.Trip do
          resolve! :attributes, deleted: [:title], added: [:name]
        end
        """)

      later = compile_migration("20260813091700000", "delete_entity_type MyApp.Stop")

      assert_raise Hologram.MisuseError, ~r/migration #{@version} is a draft/, fn ->
        context_of([base, draft, later], "20260813091700000")
      end
    end

    test "raises for a constant backfill breaking the attribute's rules" do
      assert_raise Hologram.CompileError,
                   ~r/the backfill of :code .* must be at most 2 characters/,
                   fn ->
                     context("""
                     update_entity_type MyApp.Trip do
                       add_attribute :code, :string, max_length: 2, backfill: "abcdef"
                     end
                     """)
                   end
    end

    test "raises for an old_clients_get constant of the wrong type" do
      assert_raise Hologram.CompileError, ~r/old_clients_get.* :note/, fn ->
        context("""
        update_entity_type MyApp.Trip do
          delete_attribute :note, old_clients_get: 5
        end
        """)
      end
    end

    test "raises for a fill using an enum value the same file adds" do
      assert_raise Hologram.CompileError,
                   ~r/uses the enum value "fresh", which this file adds to its type/,
                   fn ->
                     context(
                       """
                       update_entity_type MyApp.Guide do
                         add_enum_value :phase, :fresh
                       end

                       update_entity_type MyApp.Trip do
                         add_relationship :leader, MyApp.Guide, backfill: create(name: title, phase: :fresh)
                       end
                       """,
                       """
                       update_entity_type MyApp.Guide do
                         add_attribute :phase, :enum, values: [:draft], backfill: :draft
                       end
                       """
                     )
                   end
    end

    test "allows a fill using an enum value an earlier file adds" do
      base =
        compile_migration(@base_version, """
        #{@base}
        update_entity_type MyApp.Guide do
          add_attribute :phase, :enum, values: [:draft], backfill: :draft
        end
        """)

      adding =
        compile_migration(@version, """
        update_entity_type MyApp.Guide do
          add_enum_value :phase, :fresh
        end
        """)

      filling =
        compile_migration("20260813091700000", """
        update_entity_type MyApp.Trip do
          add_relationship :leader, MyApp.Guide, backfill: create(name: title, phase: :fresh)
        end
        """)

      context = context_of([base, adding, filling], "20260813091700000")

      assert %{leader: %{name: "Paris", phase: :fresh}} =
               Rows.migrate(context, MyApp.Trip, %{id: "trip", title: "Paris"})
    end

    test "raises for a to-many turned to-one" do
      assert_raise Hologram.CompileError,
                   ~r/changing relationship :tags on MyApp.Trip from to-many to to-one/,
                   fn ->
                     context("""
                     update_entity_type MyApp.Trip do
                       update_relationship :tags, type: MyApp.Tag
                     end
                     """)
                   end
    end

    test "raises for a version no migration has" do
      base = compile_migration(@base_version, @base)

      assert_raise ArgumentError, "there is no migration of version 20260813091600000", fn ->
        context_of([base], @version)
      end
    end
  end

  describe "migrate/3 names" do
    test "renames an attribute" do
      body = """
      update_entity_type MyApp.Trip do
        rename_attribute :title, :name
      end
      """

      assert migrate(body, MyApp.Trip, %{id: "trip", title: "Paris", note: nil}) == %{
               id: "trip",
               name: "Paris",
               note: nil
             }
    end

    test "renames a relationship, its reference and the lists of rows pointing by it" do
      body = """
      update_entity_type MyApp.Trip do
        rename_relationship :guide, :leader
      end

      update_entity_type MyApp.Stop do
        rename_relationship :trip, :journey
      end
      """

      row = %{
        :guide => %{id: "ann", name: "Ann"},
        :guide_id => "ann",
        {MyApp.Stop, :trip} => [%{id: "stop", place: "Lyon"}],
        :id => "trip"
      }

      assert migrate(body, MyApp.Trip, row) == %{
               :id => "trip",
               :leader => %{id: "ann", name: "Ann"},
               :leader_id => "ann",
               {MyApp.Stop, :journey} => [%{id: "stop", place: "Lyon"}]
             }

      assert migrate(body, MyApp.Stop, %{place: "Lyon", trip_id: "trip"}) == %{
               journey_id: "trip",
               place: "Lyon"
             }
    end

    test "renames a type and the lists of its rows other rows hold" do
      body = "rename_entity_type MyApp.Stop, MyApp.Halt\n"

      row = %{{MyApp.Stop, :trip} => [%{place: "Lyon"}], title: "Paris"}

      assert migrate(body, MyApp.Trip, row) == %{
               {MyApp.Halt, :trip} => [%{place: "Lyon"}],
               :title => "Paris"
             }

      assert migrate(body, MyApp.Stop, %{place: "Lyon"}) == %{place: "Lyon"}
    end

    test "applies the ops of a nested row's type to it" do
      body = """
      update_entity_type MyApp.Guide do
        rename_attribute :name, :full_name
      end

      update_entity_type MyApp.Tag do
        add_attribute :color, :string, backfill: "red"
      end
      """

      row = %{guide: %{name: "Ann"}, tags: [%{label: "food"}], title: "Paris"}

      assert migrate(body, MyApp.Trip, row) == %{
               guide: %{full_name: "Ann"},
               tags: [%{color: "red", label: "food"}],
               title: "Paris"
             }
    end

    test "applies the ops in file order" do
      body = """
      update_entity_type MyApp.Trip do
        rename_attribute :title, :name
        add_attribute :title, :string, default: "Untitled"
      end
      """

      assert migrate(body, MyApp.Trip, %{title: "Paris"}) == %{name: "Paris", title: "Untitled"}
    end

    test "refuses a struct where a row goes, and takes one as an attribute value" do
      context =
        context(
          """
          update_entity_type MyApp.Trip do
            rename_attribute :starts_on, :start_date
          end
          """,
          """

          update_entity_type MyApp.Trip do
            add_attribute :starts_on, :date, optional: true
          end
          """
        )

      assert_raise Hologram.MisuseError, ~r/expected a row as a map, got: ~D\[2026-01-01\]/, fn ->
        Rows.migrate(context, MyApp.Trip, ~D[2026-01-01])
      end

      assert_raise Hologram.MisuseError, ~r/:guide of a MyApp.Trip row is a to-one/, fn ->
        Rows.migrate(context, MyApp.Trip, %{guide: ~D[2026-01-01]})
      end

      assert_raise Hologram.MisuseError, ~r/:tags of a MyApp.Trip row holds rows as maps/, fn ->
        Rows.migrate(context, MyApp.Trip, %{tags: [~D[2026-01-01]]})
      end

      assert_raise Hologram.MisuseError, ~r/:trip of a MyApp.Stop row is a to-one/, fn ->
        Rows.migrate(context, MyApp.Trip, %{
          :id => "paris",
          {MyApp.Stop, :trip} => [%{trip: ~D[2026-01-01]}]
        })
      end

      assert Rows.migrate(context, MyApp.Trip, %{starts_on: ~D[2026-01-01]}) == %{
               start_date: ~D[2026-01-01]
             }
    end
  end

  describe "migrate/3 adds" do
    test "fills an added attribute with its constant backfill" do
      body = """
      update_entity_type MyApp.Trip do
        add_attribute :rating, :integer, backfill: 5
      end
      """

      assert migrate(body, MyApp.Trip, %{title: "Paris"}) == %{rating: 5, title: "Paris"}
    end

    test "fills a required added attribute with its declared default" do
      body = """
      update_entity_type MyApp.Trip do
        add_attribute :status, :string, default: "draft"
      end
      """

      assert migrate(body, MyApp.Trip, %{title: "Paris"}) == %{status: "draft", title: "Paris"}
    end

    test "gives a declared default in the form it's stored in" do
      body = """
      update_entity_type MyApp.Trip do
        add_attribute :starts_at, :datetime, default: ~U[2026-01-01 00:00:00Z]
      end
      """

      assert %{starts_at: starts_at} = migrate(body, MyApp.Trip, %{title: "Paris"})
      assert starts_at.microsecond == {0, 6}
    end

    test "leaves an optional added attribute nil" do
      body = """
      update_entity_type MyApp.Trip do
        add_attribute :memo, :string, optional: true, default: "none"
      end
      """

      assert migrate(body, MyApp.Trip, %{title: "Paris"}) == %{memo: nil, title: "Paris"}
    end

    test "fills an added to-one's reference with its constant backfill, or nil" do
      body = """
      update_entity_type MyApp.Trip do
        add_relationship :driver, MyApp.Guide, backfill: "0Xq8x4bWZi7mIgbB9A3dBQ"
        add_relationship :helper, MyApp.Guide, optional: true
      end
      """

      assert migrate(body, MyApp.Trip, %{title: "Paris"}) == %{
               driver_id: "0Xq8x4bWZi7mIgbB9A3dBQ",
               helper_id: nil,
               title: "Paris"
             }
    end

    test "fills a to-one from its last add when the chunk deletes an earlier one" do
      body = """
      update_entity_type MyApp.Trip do
        add_relationship :driver, MyApp.Guide, optional: true
        delete_relationship :driver
        add_relationship :driver, MyApp.Guide, backfill: "0Xq8x4bWZi7mIgbB9A3dBQ"
      end
      """

      assert migrate(body, MyApp.Trip, %{title: "Paris"}) == %{
               driver_id: "0Xq8x4bWZi7mIgbB9A3dBQ",
               title: "Paris"
             }
    end

    test "fills a to-one from its last add when the chunk makes it required and deletes it" do
      body = """
      update_entity_type MyApp.Trip do
        update_relationship :guide, optional: false
        delete_relationship :guide
        add_relationship :guide, MyApp.Guide, backfill: "0Xq8x4bWZi7mIgbB9A3dBQ"
      end
      """

      assert migrate(body, MyApp.Trip, %{guide_id: nil, title: "Paris"}) == %{
               guide_id: "0Xq8x4bWZi7mIgbB9A3dBQ",
               title: "Paris"
             }
    end

    test "gives an added to-many no rows" do
      body = """
      update_entity_type MyApp.Trip do
        add_relationship :guides, [MyApp.Guide]
      end
      """

      assert migrate(body, MyApp.Trip, %{title: "Paris"}) == %{guides: [], title: "Paris"}
    end

    test "passes rows through the ops that change no stored value" do
      body = """
      create_entity_type MyApp.Hotel do
        add_attribute :name, :string
      end

      update_entity_type MyApp.Trip do
        update_attribute :title, max_length: 100
        add_attribute :status, :enum, values: [:draft, :booked], default: :draft
        add_unique [:title, :note]
        add_enum_value :status, :archived
        reorder_enum_values :status, [:archived, :booked, :draft]
        delete_unique [:title, :note]
        update_attribute :note, type: :string, max_length: 10
        update_relationship :guide, type: MyApp.Guide
      end

      set_user_entity_type MyApp.Guide

      update_entity_type MyApp.Guide do
        add_role :assistant
      end
      """

      assert migrate(body, MyApp.Trip, %{title: "Paris"}) == %{status: :draft, title: "Paris"}
    end
  end

  describe "migrate/3 computed fills" do
    test "fills added attributes with an expression of each word" do
      body = """
      update_entity_type MyApp.Trip do
        add_attribute :heading, :string, backfill: title
        add_attribute :banner, :string, backfill: "Trip to " <> title
        add_attribute :city, :string, optional: true, backfill: at(split(title, ", "), 0)
        add_attribute :memo, :string, backfill: coalesce(note, "none")
        add_attribute :tag_count, :integer, backfill: count(tags)
        add_attribute :top_tag, :string, optional: true, backfill: most_common(tags, label)
      end
      """

      tags = [%{label: "food"}, %{label: "art"}, %{label: "food"}]
      row = %{note: nil, tags: tags, title: "Paris, France"}

      assert migrate(body, MyApp.Trip, row) == %{
               banner: "Trip to Paris, France",
               city: "Paris",
               heading: "Paris, France",
               memo: "none",
               note: nil,
               tag_count: 3,
               tags: tags,
               title: "Paris, France",
               top_tag: "food"
             }
    end

    test "fills an added attribute with a fn querying the rows pointing at the row" do
      body = """
      update_entity_type MyApp.Trip do
        add_attribute :stop_count, :integer,
          backfill: fn id -> MyApp.Stop |> filter(trip_id == ^id) |> count() end

        add_attribute :top_place, :string,
          optional: true,
          backfill: fn id -> MyApp.Stop |> filter(trip_id == ^id) |> most_common(place) end
      end
      """

      stops = [%{place: "Lyon"}, %{place: "Nice"}, %{place: "Lyon"}]

      assert migrate(body, MyApp.Trip, %{{MyApp.Stop, :trip} => stops, :id => "trip"}) == %{
               {MyApp.Stop, :trip} => stops,
               :id => "trip",
               :stop_count => 3,
               :top_place => "Lyon"
             }
    end

    test "fills an added attribute with an Elixir fn calling the migration's own function" do
      body = """
      def shout(text), do: String.upcase(text) <> "!"

      update_entity_type MyApp.Trip do
        add_attribute :loud, :string, backfill: fn title -> shout(title) end
      end
      """

      assert migrate(body, MyApp.Trip, %{title: "Paris"}) == %{loud: "PARIS!", title: "Paris"}
    end

    test "lets through what an Elixir fn raises" do
      body = """
      update_entity_type MyApp.Trip do
        add_attribute :loud, :string, backfill: fn title -> raise KeyError, key: title end
      end
      """

      assert_raise KeyError, fn -> migrate(body, MyApp.Trip, %{title: "Paris"}) end
    end

    test "raises for an Elixir fn returning a value of the wrong type" do
      body = """
      update_entity_type MyApp.Trip do
        add_attribute :size, :integer, backfill: fn title -> Function.identity(title) end
      end
      """

      assert_raise RuntimeError,
                   ~s(the backfill of :size at line 5 returned "Paris" for a MyApp.Trip row, ) <>
                     "which isn't a value of type :integer",
                   fn -> migrate(body, MyApp.Trip, %{title: "Paris"}) end
    end

    test "raises for an Elixir fn returning a value an enum or a reference can't take" do
      cases = [
        {"add_attribute :status, :enum, values: [:draft], backfill: fn title -> String.to_atom(title) end",
         "returned :Paris for a MyApp.Trip row, which isn't one of [:draft]"},
        {"add_relationship :leader, MyApp.Guide, backfill: fn title -> Function.identity(title) end",
         ~s(returned "Paris" for a MyApp.Trip row, which isn't the id of a MyApp.Guide)}
      ]

      for {op, refusal} <- cases do
        context = context("update_entity_type MyApp.Trip do\n  #{op}\nend\n")

        assert_raise RuntimeError, ~r/#{Regex.escape(refusal)}$/, fn ->
          Rows.migrate(context, MyApp.Trip, %{title: "Paris"})
        end
      end
    end

    test "reads the nil reference of a to-one given as a nil row" do
      body = """
      update_entity_type MyApp.Trip do
        add_attribute :has_guide, :boolean, backfill: fn guide_id -> guide_id != nil end
      end
      """

      assert migrate(body, MyApp.Trip, %{guide: nil}) == %{guide: nil, has_guide: false}
    end

    test "fills an added to-one's reference with an expression" do
      body = """
      update_entity_type MyApp.Trip do
        add_relationship :leader, MyApp.Guide, optional: true, backfill: guide.id
      end
      """

      assert migrate(body, MyApp.Trip, %{guide: %{id: "ann", name: "Ann"}}) == %{
               guide: %{id: "ann", name: "Ann"},
               leader_id: "ann"
             }
    end

    test "reads a field an earlier op of the file renamed or added" do
      body = """
      update_entity_type MyApp.Trip do
        rename_attribute :title, :name
        add_attribute :city, :string, default: "Paris"
        add_attribute :label, :string, backfill: name <> " in " <> city
      end
      """

      assert migrate(body, MyApp.Trip, %{title: "Trip"}) == %{
               city: "Paris",
               label: "Trip in Paris",
               name: "Trip"
             }
    end

    test "reads through a to-one's row, nil when the row or its reference is nil" do
      body = """
      update_entity_type MyApp.Trip do
        add_attribute :guide_name, :string, optional: true, backfill: guide.name
      end
      """

      assert migrate(body, MyApp.Trip, %{guide: %{name: "Ann"}}) == %{
               guide: %{name: "Ann"},
               guide_name: "Ann"
             }

      assert migrate(body, MyApp.Trip, %{guide: nil}) == %{guide: nil, guide_name: nil}
      assert migrate(body, MyApp.Trip, %{guide_id: nil}) == %{guide_id: nil, guide_name: nil}
    end

    test "reads through a to-one the row holding the list the row is in" do
      body = """
      update_entity_type MyApp.Stop do
        add_attribute :trip_title, :string, backfill: trip.title
      end
      """

      row = %{{MyApp.Stop, :trip} => [%{place: "Lyon"}], :id => "trip", :title => "Paris"}

      assert migrate(body, MyApp.Trip, row) == %{
               {MyApp.Stop, :trip} => [%{place: "Lyon", trip_title: "Paris"}],
               :id => "trip",
               :title => "Paris"
             }
    end

    test "raises for a field, to-one, list or nested field a fill reads that isn't given" do
      cases = [
        {":string, backfill: title", %{note: "x"}, ":title of a MyApp.Trip row"},
        {":integer, backfill: count(tags)", %{title: "Paris"}, ":tags of a MyApp.Trip row"},
        {":integer, backfill: fn id -> MyApp.Stop |> filter(trip_id == ^id) |> count() end",
         %{id: "trip"}, "{MyApp.Stop, :trip} of a MyApp.Trip row"},
        {":string, backfill: guide.name", %{title: "Paris"}, ":guide of a MyApp.Trip row"},
        {":string, backfill: guide.name", %{guide_id: "ann"}, ":guide of a MyApp.Trip row"},
        {":string, backfill: guide.name", %{guide: %{id: "ann"}}, ":name of a MyApp.Guide row"},
        {":datetime, backfill: created_at", %{title: "Paris"}, ":created_at of a MyApp.Trip row"},
        {":string, backfill: fn id -> Function.identity(id) end", %{title: "Paris"},
         ":id of a MyApp.Trip row"},
        {":string, backfill: fn guide_id -> Function.identity(guide_id) end",
         %{guide: %{name: "Ann"}}, ":guide_id of a MyApp.Trip row"}
      ]

      for {type_and_backfill, row, read} <- cases do
        context =
          context("""
          update_entity_type MyApp.Trip do
            add_attribute :value, #{type_and_backfill}, optional: true
          end
          """)

        assert_raise Hologram.MisuseError,
                     ~r/the add_attribute op at line 5 reads #{Regex.escape(read)}, which the row doesn't give/,
                     fn -> Rows.migrate(context, MyApp.Trip, row) end
      end
    end
  end

  describe "migrate/3 required members" do
    test "fills only the nil values of an attribute turned required" do
      for {change, filled} <- [
            {~s(backfill: "none"), "none"},
            {~s(default: "none"), "none"},
            {"backfill: title", "Paris"},
            {"backfill: fn title -> String.upcase(title) end", "PARIS"}
          ] do
        body = """
        update_entity_type MyApp.Trip do
          update_attribute :note, optional: false, #{change}
        end
        """

        assert migrate(body, MyApp.Trip, %{note: nil, title: "Paris"}) == %{
                 note: filled,
                 title: "Paris"
               }

        # A row holding a value isn't read, so it needn't give what the fill reads.
        assert migrate(body, MyApp.Trip, %{note: "x"}) == %{note: "x"}
      end
    end

    test "leaves nil a member made required and optional again in one chunk" do
      body = """
      update_entity_type MyApp.Trip do
        update_attribute :note, optional: false
        update_attribute :note, optional: true
        add_attribute :status, :string, default: "draft"
        update_attribute :status, optional: true
      end
      """

      assert migrate(body, MyApp.Trip, %{note: nil}) == %{note: nil, status: nil}

      # Nothing reads the member, so a row needn't give it.
      assert migrate(body, MyApp.Trip, %{title: "Paris"}) == %{status: nil, title: "Paris"}
    end

    test "leaves the rows of a type deleted in the chunk that changes its member" do
      body = """
      update_entity_type MyApp.Trip do
        update_attribute :note, optional: false
      end

      delete_entity_type MyApp.Stop
      delete_entity_type MyApp.Trip
      """

      assert migrate(body, MyApp.Trip, %{note: nil}) == :deleted
    end

    test "fills only a nil reference of a to-one turned required" do
      body = """
      update_entity_type MyApp.Trip do
        update_relationship :guide, optional: false, backfill: "0Xq8x4bWZi7mIgbB9A3dBQ"
      end
      """

      assert migrate(body, MyApp.Trip, %{guide: nil, title: "Paris"}) == %{
               guide_id: "0Xq8x4bWZi7mIgbB9A3dBQ",
               title: "Paris"
             }

      assert migrate(body, MyApp.Trip, %{guide: %{name: "Ann"}}) == %{guide: %{name: "Ann"}}
      assert migrate(body, MyApp.Trip, %{guide_id: "ann"}) == %{guide_id: "ann"}
    end

    test "moves a row whose reference a fill writes into the given list of the row it points at" do
      context =
        context(
          """
          update_entity_type MyApp.Stop do
            update_relationship :alternate_trip, optional: false, backfill: fn trip_id -> trip_id end
          end

          update_entity_type MyApp.Trip do
            add_attribute :alternate_count, :integer,
              backfill: fn id -> MyApp.Stop |> filter(alternate_trip_id == ^id) |> count() end
          end
          """,
          """

          update_entity_type MyApp.Stop do
            add_relationship :alternate_trip, MyApp.Trip, optional: true
          end

          update_entity_type MyApp.Trip do
            add_relationship :first_stop, MyApp.Stop, optional: true
          end
          """
        )

      row = %{
        {MyApp.Stop, :trip} => [%{id: "stop", alternate_trip_id: nil}],
        {MyApp.Stop, :alternate_trip} => [],
        :id => "trip"
      }

      stop = %{id: "stop", alternate_trip_id: "trip"}

      assert Rows.migrate(context, MyApp.Trip, row) == %{
               {MyApp.Stop, :trip} => [stop],
               {MyApp.Stop, :alternate_trip} => [stop],
               :alternate_count => 1,
               :id => "trip"
             }

      # The same stop given twice joins the list once.
      twice = Map.put(row, :first_stop, %{id: "stop", trip_id: "trip", alternate_trip_id: nil})

      assert %{alternate_count: 1, first_stop: %{alternate_trip_id: "trip"}} =
               twice_migrated = Rows.migrate(context, MyApp.Trip, twice)

      assert [%{id: "stop"}] = twice_migrated[{MyApp.Stop, :alternate_trip}]

      # Each copy of a trip given twice holds the stop.
      trip_twice =
        Map.put(row, :first_stop, %{
          id: "stop",
          trip_id: "trip",
          alternate_trip_id: nil,
          trip: %{{MyApp.Stop, :alternate_trip} => [], :id => "trip"}
        })

      assert %{alternate_count: 1, first_stop: %{trip: %{alternate_count: 1}}} =
               Rows.migrate(context, MyApp.Trip, trip_twice)

      # A list can't hold the only copy of the row it's nested under.
      nested_only = Map.delete(trip_twice, {MyApp.Stop, :trip})

      assert_raise Hologram.MisuseError,
                   "the update_relationship op at line 5 points :alternate_trip of a " <>
                     "MyApp.Stop row at the MyApp.Trip row nested under it, which gives " <>
                     "{MyApp.Stop, :alternate_trip}, so the list would hold the row it's " <>
                     "nested under - give the list in another place of the row",
                   fn -> Rows.migrate(context, MyApp.Trip, nested_only) end
    end

    test "fills a nil reference of a to-one turned required with an Elixir fn" do
      body = """
      def fallback(nil), do: "0Xq8x4bWZi7mIgbB9A3dBQ"

      update_entity_type MyApp.Trip do
        update_relationship :guide, optional: false, backfill: fn guide_id -> fallback(guide_id) end
      end
      """

      assert migrate(body, MyApp.Trip, %{guide: nil}) == %{guide_id: "0Xq8x4bWZi7mIgbB9A3dBQ"}
    end

    test "raises for a member turned required the row doesn't give" do
      context =
        context("""
        update_entity_type MyApp.Trip do
          update_attribute :note, optional: false, backfill: "none"
        end
        """)

      assert_raise Hologram.MisuseError,
                   ~r/the update_attribute op at line 5 reads :note of a MyApp.Trip row/,
                   fn -> Rows.migrate(context, MyApp.Trip, %{title: "Paris"}) end
    end

    test "raises for a required member left nil" do
      cases = [
        {"add_attribute :heading, :string, backfill: note", "the backfill gives nil for it"},
        {"add_attribute :heading, :string, backfill: fn note -> Function.identity(note) end",
         "the fn returned nil for it"},
        {"update_attribute :note, optional: false", "nothing fills it"},
        {"update_relationship :guide, optional: false", "nothing fills it"},
        {"add_attribute :code, :string, unique: true, default: \"x\"",
         "nothing fills it, as a unique attribute takes no declared default"}
      ]

      for {op, reason} <- cases do
        context = context("update_entity_type MyApp.Trip do\n  #{op}\nend\n")
        [_create, name | _rest] = String.split(op, [" ", ","], trim: true)

        row = %{guide_id: nil, note: nil, title: "Paris"}

        assert_raise RuntimeError,
                     ~r/the \w+ op at line 5 leaves #{name} of a MyApp.Trip row nil, but it's required - #{Regex.escape(reason)}$/,
                     fn -> Rows.migrate(context, MyApp.Trip, row) end
      end
    end
  end

  describe "migrate/3 deletes" do
    test "deletes an attribute" do
      body = """
      update_entity_type MyApp.Trip do
        delete_attribute :note
      end
      """

      assert migrate(body, MyApp.Trip, %{note: "x", title: "Paris"}) == %{title: "Paris"}
    end

    test "deletes a to-one, its reference and the lists of rows pointing by it" do
      body = """
      update_entity_type MyApp.Trip do
        delete_relationship :guide
      end

      update_entity_type MyApp.Stop do
        delete_relationship :trip
      end
      """

      row = %{
        :guide => %{name: "Ann"},
        :guide_id => "ann",
        {MyApp.Stop, :trip} => [%{place: "Lyon"}],
        :title => "Paris"
      }

      assert migrate(body, MyApp.Trip, row) == %{title: "Paris"}
    end

    test "deletes a to-many" do
      body = """
      update_entity_type MyApp.Trip do
        delete_relationship :tags
      end
      """

      assert migrate(body, MyApp.Trip, %{tags: [%{label: "food"}], title: "Paris"}) == %{
               title: "Paris"
             }
    end

    test "leaves an attribute named like a to-many's reference when deleting or renaming it" do
      tags_id = """
      update_entity_type MyApp.Trip do
        add_attribute :tags_id, :string, optional: true
      end
      """

      row = %{tags: [%{label: "food"}], tags_id: "x", title: "Paris"}

      deleting = """
      update_entity_type MyApp.Trip do
        delete_relationship :tags
      end
      """

      deleting_context = context(deleting, tags_id)

      assert Rows.migrate(deleting_context, MyApp.Trip, row) == %{
               tags_id: "x",
               title: "Paris"
             }

      renaming = """
      update_entity_type MyApp.Trip do
        rename_relationship :tags, :labels
      end
      """

      renaming_context = context(renaming, tags_id)

      assert Rows.migrate(renaming_context, MyApp.Trip, row) == %{
               labels: [%{label: "food"}],
               tags_id: "x",
               title: "Paris"
             }
    end

    test "raises for a list a row doesn't give of a type created, deleted and renamed to again" do
      body = """
      create_entity_type MyApp.Badge do
        add_attribute :code, :string
      end

      delete_entity_type MyApp.Badge

      rename_entity_type MyApp.Tag, MyApp.Badge

      update_entity_type MyApp.Badge do
        add_relationship :trip, MyApp.Trip, optional: true
      end

      update_entity_type MyApp.Trip do
        add_attribute :badge_count, :integer,
          backfill: fn id -> MyApp.Badge |> filter(trip_id == ^id) |> count() end
      end
      """

      assert_raise Hologram.MisuseError,
                   "the add_attribute op at line 17 reads {MyApp.Badge, :trip} of a MyApp.Trip " <>
                     "row, which the row doesn't give - give it in the row",
                   fn -> migrate(body, MyApp.Trip, %{id: "paris"}) end
    end

    test "gives :deleted for a row of a deleted type, and leaves out its rows nested elsewhere" do
      body = "delete_entity_type MyApp.Stop\n"

      assert migrate(body, MyApp.Stop, %{place: "Lyon"}) == :deleted

      row = %{{MyApp.Stop, :trip} => [%{place: "Lyon"}], :title => "Paris"}

      assert migrate(body, MyApp.Trip, row) == %{title: "Paris"}
    end
  end

  describe "migrate/3 rows" do
    test "keeps given ids and leaves out the ones the graph gave" do
      body = """
      update_entity_type MyApp.Trip do
        add_attribute :rating, :integer, backfill: 5
      end
      """

      assert migrate(body, MyApp.Trip, %{guide: %{name: "Ann"}, title: "Paris"}) == %{
               guide: %{name: "Ann"},
               rating: 5,
               title: "Paris"
             }

      assert migrate(body, MyApp.Trip, %{guide: %{id: "ann", name: "Ann"}, id: "trip"}) == %{
               guide: %{id: "ann", name: "Ann"},
               id: "trip",
               rating: 5
             }
    end

    test "keeps a nil to-one row" do
      body = """
      update_entity_type MyApp.Trip do
        rename_relationship :guide, :leader
      end
      """

      assert migrate(body, MyApp.Trip, %{guide: nil, guide_id: nil}) == %{
               leader: nil,
               leader_id: nil
             }
    end

    test "passes system fields through" do
      at = ~U[2026-08-13 09:15:00.000000Z]

      body = """
      update_entity_type MyApp.Trip do
        rename_attribute :title, :name
      end
      """

      assert migrate(body, MyApp.Trip, %{created_at: at, server_updated_seq: 3, title: "Paris"}) ==
               %{created_at: at, name: "Paris", server_updated_seq: 3}
    end

    test "raises for a field the type doesn't have right before the migration" do
      context =
        context("""
        update_entity_type MyApp.Trip do
          rename_attribute :title, :name
        end
        """)

      for row <- [
            %{name: "Paris"},
            %{guide: %{nickname: "Ann"}},
            %{{MyApp.Guide, :trip} => []},
            %{{MyApp.Stop, :place} => []},
            %{tags_id: "food"}
          ] do
        assert_raise Hologram.MisuseError, ~r/has no field/, fn ->
          Rows.migrate(context, MyApp.Trip, row)
        end
      end
    end

    test "raises for a type the model doesn't have right before the migration" do
      context = context("rename_entity_type MyApp.Stop, MyApp.Halt\n")

      assert_raise Hologram.MisuseError,
                   "there is no entity type MyApp.Halt right before the migration",
                   fn -> Rows.migrate(context, MyApp.Halt, %{place: "Lyon"}) end
    end

    test "raises for a to-one or to-many given in another shape" do
      context = context("delete_entity_type MyApp.Stop\n")

      assert_raise Hologram.MisuseError, ~r/:guide of a MyApp.Trip row is a to-one/, fn ->
        Rows.migrate(context, MyApp.Trip, %{guide: "ann"})
      end

      assert_raise Hologram.MisuseError, ~r/:tags of a MyApp.Trip row is a list of rows/, fn ->
        Rows.migrate(context, MyApp.Trip, %{tags: %{label: "food"}})
      end
    end

    test "raises for a reference and the row it's nested in that disagree" do
      context = context("delete_entity_type MyApp.Stop\n")

      assert_raise Hologram.MisuseError,
                   ~r/:id of a MyApp.Guide row is "bob", but .* says "ann"/,
                   fn ->
                     Rows.migrate(context, MyApp.Trip, %{guide: %{id: "bob"}, guide_id: "ann"})
                   end

      assert_raise Hologram.MisuseError,
                   ~r/:guide_id of a MyApp.Trip row is nil, but the row/,
                   fn ->
                     Rows.migrate(context, MyApp.Trip, %{guide: %{name: "Ann"}, guide_id: nil})
                   end

      assert_raise Hologram.MisuseError,
                   ~r/:guide_id of a MyApp.Trip row is "ann", but .* is nil/,
                   fn ->
                     Rows.migrate(context, MyApp.Trip, %{guide: nil, guide_id: "ann"})
                   end

      other_stop = %{{MyApp.Stop, :trip} => [%{trip_id: "other"}], :id => "trip"}

      assert_raise Hologram.MisuseError, ~r/:trip_id of a MyApp.Stop row is "other"/, fn ->
        Rows.migrate(context, MyApp.Trip, other_stop)
      end

      other_trip = %{{MyApp.Stop, :trip} => [%{trip: %{id: "other"}}], :id => "trip"}

      assert_raise Hologram.MisuseError,
                   ~r/:id of the MyApp.Trip row under :trip of a MyApp.Stop row is "other", .* says "trip"/,
                   fn ->
                     Rows.migrate(context, MyApp.Trip, other_trip)
                   end

      nil_trip = %{{MyApp.Stop, :trip} => [%{trip: nil}], :id => "trip"}

      assert_raise Hologram.MisuseError,
                   ~r/:trip of a MyApp.Stop row is nil, but the row is in a list/,
                   fn ->
                     Rows.migrate(context, MyApp.Trip, nil_trip)
                   end
    end

    test "raises for a row of a list naming the row holding it, which gives no id" do
      context = context("delete_entity_type MyApp.Stop\n")

      for stop <- [%{trip_id: "trip"}, %{trip: %{id: "trip"}}] do
        row = %{{MyApp.Stop, :trip} => [stop], :title => "Paris"}

        assert_raise Hologram.MisuseError,
                     ~r/the MyApp.Trip row holding it gives no :id - give it :id "trip"/,
                     fn -> Rows.migrate(context, MyApp.Trip, row) end
      end

      nil_reference = %{{MyApp.Stop, :trip} => [%{trip_id: nil}], :title => "Paris"}

      assert_raise Hologram.MisuseError,
                   ~r/gives :trip_id nil, but it points at the MyApp.Trip row/,
                   fn ->
                     Rows.migrate(context, MyApp.Trip, nil_reference)
                   end
    end

    test "takes the id the reference to the row holding a list gives as the one its rows name" do
      body = """
      update_entity_type MyApp.Trip do
        rename_attribute :title, :name
      end
      """

      trip = %{{MyApp.Stop, :trip} => [%{place: "Louvre", trip_id: "paris"}], :title => "Paris"}

      assert migrate(body, MyApp.Stop, %{place: "Eiffel", trip: trip, trip_id: "paris"}) == %{
               place: "Eiffel",
               trip: %{
                 {MyApp.Stop, :trip} => [%{place: "Louvre", trip_id: "paris"}],
                 :name => "Paris"
               },
               trip_id: "paris"
             }

      other = put_in(trip, [{MyApp.Stop, :trip}], [%{place: "Louvre", trip_id: "rome"}])

      assert_raise Hologram.MisuseError, ~r/:trip_id of a MyApp.Stop row is "rome"/, fn ->
        migrate(body, MyApp.Stop, %{place: "Eiffel", trip: other, trip_id: "paris"})
      end
    end

    test "merges a nested row of a list into the row holding it, which it is" do
      body = """
      update_entity_type MyApp.Trip do
        rename_attribute :title, :name
      end
      """

      row = %{{MyApp.Stop, :trip} => [%{trip: %{title: "Paris"}}], :id => "trip"}

      assert migrate(body, MyApp.Trip, row) == %{
               {MyApp.Stop, :trip} => [%{}],
               :id => "trip",
               :name => "Paris"
             }
    end

    test "fills the row holding a list once when a row of the list nests it" do
      body = """
      update_entity_type MyApp.Trip do
        update_attribute :note, optional: false, backfill: title
      end
      """

      row = %{
        {MyApp.Stop, :trip} => [%{place: "Lyon", trip: %{id: "trip"}}],
        :id => "trip",
        :note => nil,
        :title => "Paris"
      }

      assert migrate(body, MyApp.Trip, row) == %{
               {MyApp.Stop, :trip} => [%{place: "Lyon"}],
               :id => "trip",
               :note => "Paris",
               :title => "Paris"
             }
    end

    test "raises for a nested row of a list disagreeing with the row holding it" do
      context =
        context("update_entity_type MyApp.Tag do\n  rename_attribute :label, :name\nend\n")

      row = %{
        {MyApp.Stop, :trip} => [%{trip: %{note: "kept", title: "Other"}}],
        :id => "trip",
        :note => nil,
        :title => "Paris"
      }

      assert_raise Hologram.MisuseError,
                   ~r/:(note|title) of the MyApp.Trip row under :trip of a MyApp.Stop row is "(kept|Other)", but the row holding the list, which it is, says (nil|"Paris")/,
                   fn -> Rows.migrate(context, MyApp.Trip, row) end
    end

    test "names no generated id when a nested row of a list disagrees with the row holding it" do
      context =
        context("update_entity_type MyApp.Tag do\n  rename_attribute :label, :name\nend\n")

      row = %{
        {MyApp.Stop, :trip} => [%{trip: %{guide_id: nil}}],
        :guide => %{name: "Ann"},
        :id => "trip"
      }

      assert_raise Hologram.MisuseError,
                   ~r/:guide_id .* is nil, but the row holding the list, which it is, points at a row given without an :id$/,
                   fn -> Rows.migrate(context, MyApp.Trip, row) end
    end

    test "raises for a nested row of a list giving rows of its own" do
      context =
        context("update_entity_type MyApp.Tag do\n  rename_attribute :label, :name\nend\n")

      row = %{{MyApp.Stop, :trip} => [%{trip: %{tags: []}}], :id => "trip"}

      assert_raise Hologram.MisuseError,
                   ~r/gives :tags, but it is the row holding the list, so its nested rows are given there/,
                   fn -> Rows.migrate(context, MyApp.Trip, row) end
    end

    test "takes a reference and the row it's nested in that agree" do
      body = """
      update_entity_type MyApp.Trip do
        rename_relationship :guide, :leader
      end
      """

      row = %{
        :guide => %{name: "Ann"},
        :guide_id => "ann",
        {MyApp.Stop, :trip} => [%{place: "Lyon", trip_id: "trip"}],
        :id => "trip"
      }

      assert migrate(body, MyApp.Trip, row) == %{
               :id => "trip",
               :leader => %{name: "Ann"},
               :leader_id => "ann",
               {MyApp.Stop, :trip} => [%{place: "Lyon", trip_id: "trip"}]
             }
    end
  end

  describe "migrate/3 type changes" do
    test "leaves a value alone when the chunk changes its type and back" do
      body = """
      update_entity_type MyApp.Trip do
        update_attribute :starts_on, type: :datetime
        update_attribute :starts_on, type: :date
      end
      """

      base_extra = """
      update_entity_type MyApp.Trip do
        add_attribute :starts_on, :date, optional: true
      end
      """

      context = context(body, base_extra)
      row = %{starts_on: ~D[2026-08-13], title: "Paris"}

      assert Rows.migrate(context, MyApp.Trip, row) == row
    end

    test "casts no value of an attribute the chunk that changes its type deletes" do
      body = """
      update_entity_type MyApp.Trip do
        update_attribute :note, type: :integer
        delete_attribute :note
      end
      """

      assert migrate(body, MyApp.Trip, %{note: "Paris", title: "Paris"}) == %{title: "Paris"}
    end

    test "casts a value the way its column is cast, for each pair of types" do
      cases = [
        {:integer, :float, 3, 3.0},
        {:float, :integer, -3.0, -3},
        {:date, :datetime, ~D[2026-08-13], ~U[2026-08-13 00:00:00.000000Z]},
        {:datetime, :date, ~U[2026-08-13 00:00:00.000000Z], ~D[2026-08-13]},
        {:string, :integer, " 042 ", 42},
        {:string, :float, "1.5e3", 1500.0},
        {:boolean, :string, true, "true"},
        {:time, :string, ~T[09:15:00.000000], "09:15:00"},
        {:float, :string, 0.1, "0.1"}
      ]

      for {from_type, to_type, value, cast} <- cases do
        context =
          context(
            """
            update_entity_type MyApp.Probe do
              update_attribute :value, type: #{inspect(to_type)}
            end
            """,
            """

            create_entity_type MyApp.Probe do
              add_attribute :value, #{inspect(from_type)}, optional: true
            end
            """
          )

        assert Rows.migrate(context, MyApp.Probe, %{value: value}) === %{value: cast},
               "#{inspect(from_type)} to #{inspect(to_type)}"
      end
    end

    test "casts an id to a uuid by the number it holds" do
      context =
        context(
          """
          update_entity_type MyApp.Probe do
            update_attribute :value, type: :uuid
          end
          """,
          """

          create_entity_type MyApp.Probe do
            add_attribute :value, :id
          end
          """
        )

      id = "02wLIRxqmq3AUo6vl2OW36"

      assert Rows.migrate(context, MyApp.Probe, %{value: id}) == %{
               value: Hologram.Entity.id_to_uuid(id)
             }
    end

    test "casts an enum value to its label" do
      context =
        context(
          """
          update_entity_type MyApp.Probe do
            update_attribute :status, type: :string
          end
          """,
          """

          create_entity_type MyApp.Probe do
            add_attribute :status, :enum, values: [:draft, :live]
          end
          """
        )

      assert Rows.migrate(context, MyApp.Probe, %{status: :live}) == %{status: "live"}
    end

    test "leaves nil nil" do
      body = """
      update_entity_type MyApp.Trip do
        update_attribute :note, type: :integer
      end
      """

      assert migrate(body, MyApp.Trip, %{note: nil}) == %{note: nil}
    end

    test "raises for a value the column's cast refuses" do
      body = """
      update_entity_type MyApp.Trip do
        update_attribute :title, type: :integer
      end
      """

      assert_raise RuntimeError,
                   ~s(the update_attribute op at line 5 casts :title of a MyApp.Trip row to ) <>
                     ~s(:integer, but the column's cast refuses its value "Paris"),
                   fn -> migrate(body, MyApp.Trip, %{title: "Paris"}) end
    end

    test "fills no nil from the declared default when the chunk also changes the type" do
      context =
        context(
          """
          update_entity_type MyApp.Probe do
            update_attribute :value, type: :float
            update_attribute :value, optional: false, default: 1.0
          end
          """,
          """

          create_entity_type MyApp.Probe do
            add_attribute :value, :integer, optional: true
          end
          """
        )

      assert Rows.migrate(context, MyApp.Probe, %{value: 3}) == %{value: 3.0}

      assert_raise RuntimeError,
                   "the update_attribute op at line 6 leaves :value of a MyApp.Probe row nil, " <>
                     "but it's required - nothing fills it, as the declared default fills no " <>
                     "attribute whose type the same change changes",
                   fn -> Rows.migrate(context, MyApp.Probe, %{value: nil}) end
    end

    test "fills a nil from the declared default when the chunk changes the type and back" do
      context =
        context(
          """
          update_entity_type MyApp.Probe do
            update_attribute :value, type: :float
            update_attribute :value, type: :integer, optional: false, default: 7
          end
          """,
          """

          create_entity_type MyApp.Probe do
            add_attribute :value, :integer, optional: true
          end
          """
        )

      assert Rows.migrate(context, MyApp.Probe, %{value: nil}) == %{value: 7}
      assert Rows.migrate(context, MyApp.Probe, %{value: 3}) == %{value: 3}
    end

    test "fills no nil from the declared default of an op when the chunk leaves the attribute optional" do
      context =
        context(
          """
          update_entity_type MyApp.Probe do
            update_attribute :value, type: :float
            update_attribute :value, optional: false, default: 1.5
            update_attribute :value, type: :integer, optional: true, default: nil
          end
          """,
          """

          create_entity_type MyApp.Probe do
            add_attribute :value, :integer, optional: true
          end
          """
        )

      assert Rows.migrate(context, MyApp.Probe, %{value: nil}) == %{value: nil}
      assert Rows.migrate(context, MyApp.Probe, %{value: 3}) == %{value: 3}
    end

    test "fills a nil from the default the chunk leaves when an op on the way declares another" do
      context =
        context(
          """
          update_entity_type MyApp.Probe do
            update_attribute :value, type: :float
            update_attribute :value, optional: false, default: 1.5
            update_attribute :value, type: :integer, default: 7
          end
          """,
          """

          create_entity_type MyApp.Probe do
            add_attribute :value, :integer, optional: true
          end
          """
        )

      assert Rows.migrate(context, MyApp.Probe, %{value: nil}) == %{value: 7}
      assert Rows.migrate(context, MyApp.Probe, %{value: 3}) == %{value: 3}
    end

    test "fills a nil from the declared default when the chunk keeps the column's type" do
      context =
        context(
          """
          update_entity_type MyApp.Probe do
            update_attribute :value, type: :id
            update_attribute :value, optional: false, default: "035AcivUdKQvzL2LKLOpVu"
          end
          """,
          """

          create_entity_type MyApp.Probe do
            add_attribute :value, :uuid, optional: true
          end
          """
        )

      assert Rows.migrate(context, MyApp.Probe, %{value: nil}) == %{
               value: "035AcivUdKQvzL2LKLOpVu"
             }
    end

    test "casts and fills nothing of an attribute a later op of the chunk deletes and adds back" do
      body = """
      update_entity_type MyApp.Trip do
        update_attribute :note, type: :integer, optional: false
        delete_attribute :note
        add_attribute :note, :integer, default: 7
      end
      """

      assert migrate(body, MyApp.Trip, %{note: "Paris"}) == %{note: 7}
      assert migrate(body, MyApp.Trip, %{note: nil}) == %{note: 7}
    end

    test "reads nothing for an attribute a chunk after a rename loosens and makes required again" do
      body = """
      update_entity_type MyApp.Trip do
        rename_attribute :title, :name
        update_attribute :name, optional: true
        update_attribute :name, optional: false
      end
      """

      assert migrate(body, MyApp.Trip, %{note: "x"}) == %{note: "x"}
    end

    test "reads nothing for an attribute the chunk loosens and makes required again" do
      body = """
      update_entity_type MyApp.Trip do
        update_attribute :title, optional: true
        update_attribute :title, optional: false
      end
      """

      assert migrate(body, MyApp.Trip, %{note: "Louvre"}) == %{note: "Louvre"}
    end

    test "fills nothing for an attribute added that a later op of the chunk deletes and adds back" do
      body = """
      update_entity_type MyApp.Trip do
        add_attribute :score, :integer, optional: true
        delete_attribute :score
        add_attribute :score, :integer, backfill: 7
      end
      """

      assert migrate(body, MyApp.Trip, %{title: "Paris"}) == %{score: 7, title: "Paris"}
    end

    test "fills a nil from the default the chunk leaves when an op on the way retypes it and back" do
      body = """
      update_entity_type MyApp.Trip do
        update_attribute :note, type: :integer, optional: false, default: 7
        update_attribute :note, type: :string, default: "Paris"
      end
      """

      assert migrate(body, MyApp.Trip, %{note: nil}) == %{note: "Paris"}
      assert migrate(body, MyApp.Trip, %{note: "Louvre"}) == %{note: "Louvre"}
    end

    test "fills a nil from the default the chunk leaves when ops on the way retype it twice and back" do
      body = """
      update_entity_type MyApp.Trip do
        update_attribute :note, type: :integer
        update_attribute :note, type: :float, optional: false, default: 1.5
        update_attribute :note, type: :string, default: "Paris"
      end
      """

      assert migrate(body, MyApp.Trip, %{note: nil}) == %{note: "Paris"}
      assert migrate(body, MyApp.Trip, %{note: "Louvre"}) == %{note: "Louvre"}
    end

    test "fills a nil from the enum default the chunk leaves when ops on the way retype it twice and back" do
      body = """
      update_entity_type MyApp.Trip do
        update_attribute :status, type: :string
        update_attribute :status, type: :integer, optional: false, default: 7
        update_attribute :status, type: :enum, values: [:draft, :live], default: :draft
      end
      """

      base_extra = """

      update_entity_type MyApp.Trip do
        add_attribute :status, :enum, values: [:draft, :live], optional: true
      end
      """

      context = context(body, base_extra)

      assert Rows.migrate(context, MyApp.Trip, %{status: nil}) == %{status: :draft}
      assert Rows.migrate(context, MyApp.Trip, %{status: :live}) == %{status: :live}
    end

    test "fills a nil from the default the chunk leaves when a later op of it changes a uuid to an id" do
      body = """
      update_entity_type MyApp.Probe do
        update_attribute :value, optional: false, default: "11111111-1111-1111-1111-111111111111"
        update_attribute :value, type: :id, default: "035AcivUdKQvzL2LKLOpVu"
      end
      """

      base_extra = """

      create_entity_type MyApp.Probe do
        add_attribute :value, :uuid, optional: true
      end
      """

      context = context(body, base_extra)

      assert Rows.migrate(context, MyApp.Probe, %{value: nil}) == %{
               value: "035AcivUdKQvzL2LKLOpVu"
             }

      assert Rows.migrate(context, MyApp.Probe, %{value: "11111111-1111-1111-1111-111111111111"}) ==
               %{value: "0WCfTognxqNqfz8qrH12uH"}
    end

    test "fills a nil from the declared default when one op changes a uuid to an id and requires it" do
      context =
        context(
          """
          update_entity_type MyApp.Probe do
            update_attribute :value, type: :id, optional: false, default: "035AcivUdKQvzL2LKLOpVu"
          end
          """,
          """

          create_entity_type MyApp.Probe do
            add_attribute :value, :uuid, optional: true
          end
          """
        )

      assert Rows.migrate(context, MyApp.Probe, %{value: nil}) == %{
               value: "035AcivUdKQvzL2LKLOpVu"
             }
    end

    test "raises for an instant past midnight and a float with a fraction, as the migrator does" do
      cases = [
        {:datetime, :date, ~U[2026-08-13 23:59:59.000000Z]},
        {:datetime, :date, ~U[2026-08-13 00:00:00.000001Z]},
        {:float, :integer, 2.5},
        {:float, :integer, -0.1}
      ]

      for {from_type, to_type, value} <- cases do
        context =
          context(
            """
            update_entity_type MyApp.Probe do
              update_attribute :value, type: #{inspect(to_type)}
            end
            """,
            """

            create_entity_type MyApp.Probe do
              add_attribute :value, #{inspect(from_type)}, optional: true
            end
            """
          )

        assert_raise RuntimeError, ~r/the column's cast refuses its value/, fn ->
          Rows.migrate(context, MyApp.Probe, %{value: value})
        end
      end
    end

    test "takes midnight in UTC when it casts an instant to a date" do
      context =
        context(
          """
          update_entity_type MyApp.Probe do
            update_attribute :value, type: :date
          end
          """,
          """

          create_entity_type MyApp.Probe do
            add_attribute :value, :datetime, optional: true
          end
          """
        )

      # 01:00 at an offset of an hour is midnight in UTC, and midnight there is 23:00 in UTC.
      utc_midnight = %DateTime{
        ~U[2026-08-13 01:00:00.000000Z]
        | time_zone: "Europe/Warsaw",
          zone_abbr: "CET",
          utc_offset: 3600
      }

      past_utc_midnight = %{utc_midnight | hour: 0}

      assert Rows.migrate(context, MyApp.Probe, %{value: utc_midnight}) == %{
               value: ~D[2026-08-13]
             }

      assert_raise RuntimeError, ~r/the column's cast refuses its value/, fn ->
        Rows.migrate(context, MyApp.Probe, %{value: past_utc_midnight})
      end
    end

    test "casts a value once per chunk, to the type the chunk leaves" do
      context =
        context(
          """
          update_entity_type MyApp.Probe do
            update_attribute :value, type: :datetime
            update_attribute :value, type: :string
          end
          """,
          """

          create_entity_type MyApp.Probe do
            add_attribute :value, :date
          end
          """
        )

      # Through an instant, the text would hold its time too.
      assert Rows.migrate(context, MyApp.Probe, %{value: ~D[2026-08-13]}) == %{
               value: "2026-08-13"
             }
    end

    test "doesn't cast a declared default the chunk leaves again" do
      body = """
      update_entity_type MyApp.Trip do
        add_attribute :seats, :integer, default: 4
        update_attribute :seats, type: :string, default: "four"
      end
      """

      assert migrate(body, MyApp.Trip, %{title: "Paris"}) == %{seats: "four", title: "Paris"}
    end

    test "casts before it fills the nils the op makes required" do
      body = """
      update_entity_type MyApp.Trip do
        update_attribute :note, type: :integer
        update_attribute :note, optional: false, backfill: 7
      end
      """

      assert migrate(body, MyApp.Trip, %{note: nil}) == %{note: 7}
      assert migrate(body, MyApp.Trip, %{note: "12"}) == %{note: 12}
    end
  end

  describe "migrate/3 enums" do
    @enum_base """

    create_entity_type MyApp.Probe do
      add_attribute :status, :enum, values: [:draft, :live], optional: true
    end
    """

    test "maps a renamed enum value" do
      context =
        context(
          """
          update_entity_type MyApp.Probe do
            rename_enum_value :status, :live, :public
          end
          """,
          @enum_base
        )

      assert Rows.migrate(context, MyApp.Probe, %{status: :live}) == %{status: :public}
      assert Rows.migrate(context, MyApp.Probe, %{status: :draft}) == %{status: :draft}
    end

    test "raises for a deleted enum value the row holds" do
      context =
        context(
          """
          update_entity_type MyApp.Probe do
            delete_enum_value :status, :draft
          end
          """,
          @enum_base
        )

      assert Rows.migrate(context, MyApp.Probe, %{status: :live}) == %{status: :live}

      assert_raise RuntimeError,
                   "the delete_enum_value op at line 5 deletes :draft of :status, which a " <>
                     "MyApp.Probe row holds",
                   fn -> Rows.migrate(context, MyApp.Probe, %{status: :draft}) end
    end

    test "refuses no row for an enum value the chunk deleting it adds back or drops the column of" do
      adding_back =
        context(
          """
          update_entity_type MyApp.Probe do
            delete_enum_value :status, :draft
            add_enum_value :status, :draft
          end
          """,
          @enum_base
        )

      assert Rows.migrate(adding_back, MyApp.Probe, %{status: :draft}) == %{status: :draft}

      dropping =
        context(
          """
          update_entity_type MyApp.Probe do
            delete_enum_value :status, :draft
            delete_attribute :status
          end
          """,
          @enum_base
        )

      assert Rows.migrate(dropping, MyApp.Probe, %{status: :draft}) == %{}

      replacing =
        context(
          """
          update_entity_type MyApp.Probe do
            delete_enum_value :status, :draft
            delete_attribute :status
            add_attribute :status, :enum, values: [:live, :archived], default: :archived
          end
          """,
          @enum_base
        )

      assert Rows.migrate(replacing, MyApp.Probe, %{status: :draft}) == %{status: :archived}
    end

    test "keeps the label of a row holding an enum value the chunk deleting it turns into text" do
      context =
        context(
          """
          update_entity_type MyApp.Probe do
            delete_enum_value :status, :draft
            update_attribute :status, type: :string
          end
          """,
          @enum_base
        )

      assert Rows.migrate(context, MyApp.Probe, %{status: :draft}) == %{status: "draft"}
    end
  end

  describe "migrate/3 relationship type changes" do
    test "widens the copy of a row widening another row makes to show its id" do
      body = """
      update_entity_type MyApp.Person do
        update_relationship :manager, type: [MyApp.Person]
      end
      """

      base_extra = """
      create_entity_type MyApp.Person do
        add_attribute :name, :string
        add_relationship :manager, MyApp.Person, optional: true
      end

      update_entity_type MyApp.Trip do
        add_relationship :boss, MyApp.Person, optional: true
        add_relationship :deputy, MyApp.Person, optional: true
      end
      """

      row = %{
        boss_id: "a",
        boss: %{name: "A", manager_id: "b"},
        deputy_id: "b",
        deputy: %{name: "B", manager_id: "a"},
        title: "Paris"
      }

      context = context(body, base_extra)

      assert Rows.migrate(context, MyApp.Trip, row) == %{
               boss: %{
                 manager: [
                   %{
                     id: "b",
                     manager: [%{id: "a", manager: [%{id: "b"}], name: "A"}],
                     name: "B"
                   }
                 ],
                 name: "A"
               },
               boss_id: "a",
               deputy: %{
                 manager: [%{id: "a", manager: [%{id: "b"}], name: "A"}],
                 name: "B"
               },
               deputy_id: "b",
               title: "Paris"
             }
    end

    @widen """
    update_entity_type MyApp.Trip do
      update_relationship :guide, type: [MyApp.Guide]
    end
    """

    test "widens a reference into its one link" do
      assert migrate(@widen, MyApp.Trip, %{guide_id: "ann"}) == %{guide: [%{id: "ann"}]}
    end

    test "widens a nested row into a list of it" do
      assert migrate(@widen, MyApp.Trip, %{guide: %{id: "ann", name: "Ann"}}) == %{
               guide: [%{id: "ann", name: "Ann"}]
             }

      assert migrate(@widen, MyApp.Trip, %{guide: %{name: "Ann"}}) == %{guide: [%{name: "Ann"}]}
    end

    test "widens a reference given beside its nested row into a list of the row with that id" do
      row = %{guide_id: "ann", guide: %{name: "Ann"}}

      assert migrate(@widen, MyApp.Trip, row) == %{guide: [%{id: "ann", name: "Ann"}]}
    end

    test "shows the id of the row a reference given alone widens into, given elsewhere beside its reference" do
      base_extra = """

      update_entity_type MyApp.Tag do
        add_relationship :guide, MyApp.Guide, optional: true
      end
      """

      context = context(@widen, base_extra)
      row = %{guide_id: "ann", tags: [%{guide: %{name: "Ann"}, guide_id: "ann", label: "Art"}]}

      assert Rows.migrate(context, MyApp.Trip, row) == %{
               guide: [%{id: "ann", name: "Ann"}],
               tags: [%{guide: %{name: "Ann"}, guide_id: "ann", label: "Art"}]
             }
    end

    test "widens a reference given alone into the row of the target the graph holds with its id" do
      body = """
      update_entity_type MyApp.Trip do
        update_relationship :guide, type: [MyApp.Guide]
        add_attribute :leader, :string, optional: true, backfill: most_common(guide, name)
      end
      """

      base_extra = """

      update_entity_type MyApp.Tag do
        add_relationship :guide, MyApp.Guide, optional: true
      end
      """

      context = context(body, base_extra)
      ann = %{id: "ann", name: "Ann"}
      row = %{guide_id: "ann", tags: [%{guide: ann, label: "Art"}]}

      assert Rows.migrate(context, MyApp.Trip, row) == %{
               guide: [ann],
               leader: "Ann",
               tags: [%{guide: ann, label: "Art"}]
             }
    end

    test "keeps the id hidden on a row a retargeted to-one reuses that a widened list shows it in" do
      body = """
      update_entity_type MyApp.Trip do
        update_relationship :leader, type: MyApp.Guide
        update_relationship :leader, type: [MyApp.Guide]
      end
      """

      base_extra = """

      update_entity_type MyApp.Tag do
        add_relationship :guide, MyApp.Guide, optional: true
      end

      update_entity_type MyApp.Trip do
        add_relationship :leader, MyApp.Tag, optional: true
      end
      """

      context = context(body, base_extra)
      tag = %{guide: %{name: "Ann"}, guide_id: "ann", label: "Art"}
      row = %{leader: %{id: "ann", label: "Lead"}, tags: [tag]}

      assert Rows.migrate(context, MyApp.Trip, row) == %{
               leader: [%{id: "ann", name: "Ann"}],
               tags: [tag]
             }
    end

    test "keeps the id hidden on a row a retargeted to-one reuses from another link of the same row" do
      body = """
      update_entity_type MyApp.Trip do
        update_relationship :leader, type: MyApp.Guide
        update_relationship :leader, type: [MyApp.Guide]
      end
      """

      base_extra = """

      update_entity_type MyApp.Trip do
        add_relationship :leader, MyApp.Tag, optional: true
      end
      """

      context = context(body, base_extra)
      row = %{guide: %{name: "Ann"}, guide_id: "ann", leader: %{id: "ann", label: "Lead"}}

      assert Rows.migrate(context, MyApp.Trip, row) == %{
               guide: %{name: "Ann"},
               guide_id: "ann",
               leader: [%{id: "ann", name: "Ann"}]
             }
    end

    test "stamps the copy a widened list takes of a row a create links like the row itself" do
      widening = """
        update_entity_type MyApp.Trip do
          update_relationship :leader, type: MyApp.Guide
          update_relationship :leader, type: [MyApp.Guide]
        end
      """

      base_extra = """

      update_entity_type MyApp.Tag do
        add_relationship :guide, MyApp.Guide, optional: true
      end

      update_entity_type MyApp.Trip do
        add_relationship :leader, MyApp.Tag, optional: true
      end
      """

      given_at = ~U[2026-01-01 00:00:00.000000Z]
      tag = %{guide: %{name: "Ann", server_updated_at: given_at}, guide_id: "ann", label: "Art"}
      row = %{leader: %{id: "ann", label: "Lead"}, tags: [tag]}

      linking = """
      update_entity_type MyApp.Guide do
        add_relationship :badge, MyApp.Tag, backfill: create(label: name)
      end

      #{widening}
      """

      linking_context = context(linking, base_extra)

      assert %{
               leader: [%{server_updated_at: copy_at}],
               tags: [%{guide: %{server_updated_at: at}}]
             } = Rows.migrate(linking_context, MyApp.Trip, row)

      assert DateTime.after?(at, given_at)
      assert copy_at == at

      dropping = """
      update_entity_type MyApp.Guide do
        add_relationship :badge, MyApp.Tag, optional: true, backfill: create(label: name)
      end

      #{widening}
      update_entity_type MyApp.Guide do
        delete_relationship :badge
      end
      """

      dropping_context = context(dropping, base_extra)

      assert %{
               leader: [%{server_updated_at: ^given_at}],
               tags: [%{guide: %{server_updated_at: ^given_at}}]
             } = Rows.migrate(dropping_context, MyApp.Trip, row)
    end

    test "widens nil into no link" do
      assert migrate(@widen, MyApp.Trip, %{guide_id: nil}) == %{guide: []}
      assert migrate(@widen, MyApp.Trip, %{guide: nil}) == %{guide: []}
    end

    test "drops the rows pointing at a row by the widened to-one" do
      body = """
      update_entity_type MyApp.Stop do
        update_relationship :trip, type: [MyApp.Trip]
      end
      """

      row = %{{MyApp.Stop, :trip} => [%{place: "Lyon"}], :id => "trip"}

      assert migrate(body, MyApp.Trip, row) == %{id: "trip"}
    end

    test "raises for a widened to-one the row doesn't give" do
      assert_raise Hologram.MisuseError,
                   "the update_relationship op at line 5 reads :guide_id of a MyApp.Trip row, " <>
                     "which the row doesn't give - give it in the row",
                   fn -> migrate(@widen, MyApp.Trip, %{title: "Paris"}) end
    end

    test "keeps the ids a retargeted to-one and to-many hold" do
      body = """
      create_entity_type MyApp.Mentor do
        add_attribute :name, :string
      end

      update_entity_type MyApp.Trip do
        update_relationship :guide, type: MyApp.Mentor
        update_relationship :tags, type: [MyApp.Mentor]
      end
      """

      row = %{guide: %{id: "ann", name: "Ann"}, tags: [%{id: "food", label: "Food"}]}

      assert migrate(body, MyApp.Trip, row) == %{guide: %{id: "ann"}, tags: [%{id: "food"}]}
      assert migrate(body, MyApp.Trip, %{guide_id: "ann"}) == %{guide_id: "ann"}
    end

    test "reads through a retargeted link the row of the new target the row gives with its id" do
      body = """
      update_entity_type MyApp.Trip do
        update_relationship :guide, type: MyApp.Mentor
        add_attribute :leader, :string, optional: true, backfill: guide.name
      end
      """

      base_extra = """

      create_entity_type MyApp.Mentor do
        add_attribute :name, :string
      end

      update_entity_type MyApp.Trip do
        add_relationship :mentor, MyApp.Mentor, optional: true
      end
      """

      context = context(body, base_extra)
      mentor = %{id: "ann", name: "Anne"}

      assert Rows.migrate(context, MyApp.Trip, %{guide: %{id: "ann", name: "Ann"}, mentor: mentor}) ==
               %{guide: %{id: "ann", name: "Anne"}, leader: "Anne", mentor: mentor}

      assert Rows.migrate(context, MyApp.Trip, %{guide_id: "ann", mentor: mentor}) ==
               %{guide_id: "ann", leader: "Anne", mentor: mentor}
    end

    test "reads through a reference given alone the row with more than the id its id stands for" do
      body = """
      update_entity_type MyApp.Tag do
        add_attribute :guide_name, :string, optional: true, backfill: guide.name
      end
      """

      base_extra = """

      update_entity_type MyApp.Tag do
        add_relationship :guide, MyApp.Guide, optional: true
      end
      """

      row = %{
        tags: [
          %{guide: %{id: "ann"}, label: "Art"},
          %{guide: %{id: "ann", name: "Ann"}, label: "Music"},
          %{guide_id: "ann", label: "Food"}
        ],
        title: "Paris"
      }

      context = context(body, base_extra)

      assert Rows.migrate(context, MyApp.Trip, row) == %{
               tags: [
                 %{guide: %{id: "ann"}, guide_name: "Ann", label: "Art"},
                 %{guide: %{id: "ann", name: "Ann"}, guide_name: "Ann", label: "Music"},
                 %{guide_id: "ann", guide_name: "Ann", label: "Food"}
               ],
               title: "Paris"
             }
    end

    test "reads through a row of only the id the row with more than the id it stands in for" do
      body = """
      update_entity_type MyApp.Tag do
        add_attribute :guide_name, :string, optional: true, backfill: guide.name
      end
      """

      base_extra = """

      update_entity_type MyApp.Tag do
        add_relationship :guide, MyApp.Guide, optional: true
      end
      """

      row = %{
        tags: [
          %{guide: %{id: "ann"}, label: "Art"},
          %{guide: %{}, guide_id: "ann", label: "Food"},
          %{guide: %{id: "ann", name: "Ann"}, label: "Music"}
        ],
        title: "Paris"
      }

      context = context(body, base_extra)

      assert Rows.migrate(context, MyApp.Trip, row) == %{
               tags: [
                 %{guide: %{id: "ann"}, guide_name: "Ann", label: "Art"},
                 %{guide: %{}, guide_id: "ann", guide_name: "Ann", label: "Food"},
                 %{guide: %{id: "ann", name: "Ann"}, guide_name: "Ann", label: "Music"}
               ],
               title: "Paris"
             }
    end

    test "makes no row for a row of only the id that stands in for a row the graph holds" do
      body = """
      update_entity_type MyApp.Tag do
        update_relationship :guide, type: MyApp.Trip
      end

      update_entity_type MyApp.Trip do
        add_relationship :leader, MyApp.Guide, optional: true, backfill: create(name: title)
      end
      """

      base_extra = """

      update_entity_type MyApp.Tag do
        add_relationship :guide, MyApp.Guide, optional: true
      end
      """

      row = %{
        id: "paris",
        tags: [%{label: "Art", guide: %{id: "paris", name: "Ann"}}],
        title: "Paris"
      }

      context = context(body, base_extra)

      assert Rows.migrate(context, MyApp.Trip, row) == %{
               id: "paris",
               leader: %{name: "Paris"},
               tags: [%{guide: %{id: "paris"}, label: "Art"}],
               title: "Paris"
             }
    end

    test "points a retargeted link at a row of only the id when the row of the new target with it nests the link" do
      body = """
      update_entity_type MyApp.Tag do
        update_relationship :guide, type: MyApp.Trip
      end
      """

      base_extra = """

      update_entity_type MyApp.Tag do
        add_relationship :guide, MyApp.Guide, optional: true
      end
      """

      row = %{
        id: "paris",
        tags: [%{label: "Art", guide: %{id: "paris", name: "Ann"}}],
        title: "Paris"
      }

      context = context(body, base_extra)

      assert Rows.migrate(context, MyApp.Trip, row) == %{
               id: "paris",
               tags: [%{guide: %{id: "paris"}, label: "Art"}],
               title: "Paris"
             }

      self_body = """
      update_entity_type MyApp.Trip do
        update_relationship :guide, type: MyApp.Trip
      end
      """

      self_row = %{guide: %{id: "paris", name: "Ann"}, id: "paris", title: "Paris"}

      self_context = context(self_body)

      assert Rows.migrate(self_context, MyApp.Trip, self_row) == %{
               guide: %{id: "paris"},
               id: "paris",
               title: "Paris"
             }
    end

    test "fills the row of the new target a retargeted link's row of only the id stands in for" do
      body = """
      update_entity_type MyApp.Tag do
        update_relationship :guide, type: MyApp.Trip
      end

      update_entity_type MyApp.Trip do
        update_attribute :note, optional: false, default: "none"
      end
      """

      base_extra = """

      update_entity_type MyApp.Tag do
        add_relationship :guide, MyApp.Guide, optional: true
      end
      """

      row = %{
        id: "paris",
        note: nil,
        tags: [%{label: "Art", guide: %{id: "paris", name: "Ann"}}],
        title: "Paris"
      }

      context = context(body, base_extra)

      assert Rows.migrate(context, MyApp.Trip, row) == %{
               id: "paris",
               note: "none",
               tags: [%{guide: %{id: "paris"}, label: "Art"}],
               title: "Paris"
             }
    end

    test "raises for a row under a retargeted link that gives no id" do
      body = """
      create_entity_type MyApp.Mentor do
        add_attribute :name, :string
      end

      update_entity_type MyApp.Trip do
        update_relationship :guide, type: MyApp.Mentor
      end
      """

      assert_raise Hologram.MisuseError,
                   "the update_relationship op at line 9 points :guide of a MyApp.Trip row at a " <>
                     "MyApp.Mentor by the id of the row under it, which gives no :id - give it one",
                   fn -> migrate(body, MyApp.Trip, %{guide: %{name: "Ann"}}) end
    end
  end

  describe "migrate/3 relationship type changes, more" do
    @mentor """

    create_entity_type MyApp.Mentor do
      add_attribute :name, :string
    end
    """

    test "retargets and widens a to-one in one op" do
      context =
        context(
          """
          update_entity_type MyApp.Trip do
            update_relationship :guide, type: [MyApp.Mentor]
          end
          """,
          @mentor
        )

      assert Rows.migrate(context, MyApp.Trip, %{guide: %{id: "ann", name: "Ann"}}) == %{
               guide: [%{id: "ann"}]
             }

      assert Rows.migrate(context, MyApp.Trip, %{guide_id: "ann"}) == %{guide: [%{id: "ann"}]}
    end

    test "drops the rows pointing at a row of the old target by the retargeted link" do
      context =
        context(
          """
          update_entity_type MyApp.Trip do
            update_relationship :guide, type: MyApp.Mentor
          end
          """,
          @mentor
        )

      row = %{{MyApp.Trip, :guide} => [%{title: "Paris"}], :id => "ann", :name => "Ann"}

      assert Rows.migrate(context, MyApp.Guide, row) == %{id: "ann", name: "Ann"}
    end

    test "counts a row the file made and retargeted in the list of the row of the new target" do
      body = """
      create_entity_type MyApp.Badge do
        add_attribute :code, :string

        add_relationship :holder, MyApp.Trip, optional: true
      end

      update_entity_type MyApp.Stop do
        add_relationship :badge, MyApp.Badge, backfill: create(code: place, holder_id: trip_id)
      end

      update_entity_type MyApp.Badge do
        update_relationship :holder, type: MyApp.Guide
      end

      update_entity_type MyApp.Guide do
        add_attribute :badge_count, :integer,
          backfill: fn id -> MyApp.Badge |> filter(holder_id == ^id) |> count() end
      end
      """

      row = %{
        {MyApp.Stop, :trip} => [%{id: "lyon", place: "Lyon"}],
        :guide => %{id: "paris", name: "Ann"},
        :id => "paris"
      }

      assert %{guide: %{badge_count: 1}} = migrate(body, MyApp.Trip, row)
    end

    test "lists a row the file made and retargeted under the row of the new target, not the row of only the id it nests" do
      body = """
      create_entity_type MyApp.Badge do
        add_attribute :code, :string

        add_relationship :holder, MyApp.Trip, optional: true
        add_relationship :mentor, MyApp.Guide, optional: true
      end

      update_entity_type MyApp.Stop do
        add_relationship :badge, MyApp.Badge,
          backfill: create(code: place, holder_id: trip_id, mentor_id: trip.guide_id)
      end

      update_entity_type MyApp.Badge do
        update_relationship :mentor, type: [MyApp.Guide]
        update_relationship :holder, type: MyApp.Guide
      end
      """

      row = %{
        {MyApp.Stop, :trip} => [%{id: "lyon", place: "Lyon"}],
        :guide => %{id: "paris", name: "Ann"},
        :id => "paris"
      }

      badge = %{code: "Lyon", holder_id: "paris", mentor: [%{id: "paris"}]}

      assert migrate(body, MyApp.Trip, row) == %{
               :id => "paris",
               :guide => %{:id => "paris", :name => "Ann", {MyApp.Badge, :holder} => [badge]},
               {MyApp.Stop, :trip} => [%{id: "lyon", place: "Lyon", badge: badge}]
             }
    end

    test "raises when a row the file made and retargeted nests the only row of the new target" do
      body = """
      create_entity_type MyApp.Badge do
        add_attribute :code, :string

        add_relationship :holder, MyApp.Trip, optional: true
        add_relationship :mentor, MyApp.Guide, optional: true
      end

      update_entity_type MyApp.Stop do
        add_relationship :badge, MyApp.Badge,
          backfill: create(code: place, holder_id: trip_id, mentor_id: trip.guide_id)
      end

      update_entity_type MyApp.Badge do
        update_relationship :mentor, type: [MyApp.Guide]
        update_relationship :holder, type: MyApp.Guide
      end
      """

      row = %{
        {MyApp.Stop, :trip} => [%{id: "lyon", place: "Lyon"}],
        :guide_id => "paris",
        :id => "paris"
      }

      assert_raise ArgumentError,
                   "the update_relationship op at line 18 points :holder of a MyApp.Badge row at " <>
                     "the MyApp.Guide row nested under it, whose {MyApp.Badge, :holder} list the " <>
                     "migration fills, so the list would hold the row it's nested under",
                   fn -> migrate(body, MyApp.Trip, row) end
    end

    test "reads a field of the row a retargeted to-one points at, given as the row it's nested under" do
      context =
        context(
          """
          update_entity_type MyApp.Tag do
            update_relationship :guide, type: MyApp.Trip
            add_attribute :trip_title, :string, optional: true, backfill: guide.title
          end
          """,
          """

          update_entity_type MyApp.Tag do
            add_relationship :guide, MyApp.Guide, optional: true
          end
          """
        )

      row = %{
        id: "paris",
        title: "Paris",
        tags: [%{label: "Art", guide: %{id: "paris", name: "Ann"}}]
      }

      assert Rows.migrate(context, MyApp.Trip, row) == %{
               id: "paris",
               title: "Paris",
               tags: [%{label: "Art", guide: %{id: "paris"}, trip_title: "Paris"}]
             }
    end

    test "widens a to-one of the row a retargeted to-one points at, given as the row it's nested under" do
      context =
        context(
          """
          update_entity_type MyApp.Tag do
            update_relationship :guide, type: MyApp.Trip
          end

          update_entity_type MyApp.Trip do
            update_relationship :guide, type: [MyApp.Guide]
          end
          """,
          """

          update_entity_type MyApp.Tag do
            add_relationship :guide, MyApp.Guide, optional: true
          end
          """
        )

      row = %{
        id: "paris",
        title: "Paris",
        guide: nil,
        tags: [%{label: "Art", guide: %{id: "paris", name: "Ann"}}]
      }

      assert Rows.migrate(context, MyApp.Trip, row) == %{
               id: "paris",
               title: "Paris",
               guide: [],
               tags: [%{label: "Art", guide: %{id: "paris"}}]
             }
    end

    test "reads a field of the row a retargeted to-one points at after a create links a row to it" do
      context =
        context(
          """
          update_entity_type MyApp.Tag do
            update_relationship :guide, type: MyApp.Trip
          end

          create_entity_type MyApp.Badge do
            add_attribute :code, :string
            add_relationship :trip, MyApp.Trip
          end

          update_entity_type MyApp.Trip do
            add_relationship :badge, MyApp.Badge, optional: true, backfill: create(code: title, trip_id: id)
          end

          update_entity_type MyApp.Tag do
            add_attribute :trip_title, :string, optional: true, backfill: guide.title
          end
          """,
          """

          update_entity_type MyApp.Tag do
            add_relationship :guide, MyApp.Guide, optional: true
          end
          """
        )

      row = %{
        id: "paris",
        title: "Paris",
        tags: [%{label: "Art", guide: %{id: "paris", name: "Ann"}}]
      }

      assert Rows.migrate(context, MyApp.Trip, row) == %{
               :id => "paris",
               :title => "Paris",
               :tags => [%{label: "Art", guide: %{id: "paris"}, trip_title: "Paris"}],
               :badge => %{code: "Paris", trip_id: "paris"},
               {MyApp.Badge, :trip} => [%{code: "Paris", trip_id: "paris"}]
             }
    end

    test "reads a field of the row a retargeted to-one points at after a fill links a made row to it" do
      context =
        context(
          """
          update_entity_type MyApp.Tag do
            update_relationship :guide, type: MyApp.Trip
          end

          create_entity_type MyApp.Badge do
            add_attribute :code, :string
          end

          update_entity_type MyApp.Trip do
            add_relationship :badge, MyApp.Badge, optional: true, backfill: create(code: title)
          end

          update_entity_type MyApp.Badge do
            add_relationship :trip, MyApp.Trip, backfill: "0Xq8x4bWZi7mIgbB9A3dBQ"
          end

          update_entity_type MyApp.Tag do
            add_attribute :trip_title, :string, optional: true, backfill: guide.title
          end
          """,
          """

          update_entity_type MyApp.Tag do
            add_relationship :guide, MyApp.Guide, optional: true
          end
          """
        )

      id = "0Xq8x4bWZi7mIgbB9A3dBQ"
      row = %{id: id, title: "Paris", tags: [%{label: "Art", guide: %{id: id, name: "Ann"}}]}

      assert Rows.migrate(context, MyApp.Trip, row) == %{
               :id => id,
               :title => "Paris",
               :tags => [%{label: "Art", guide: %{id: id}, trip_title: "Paris"}],
               :badge => %{code: "Paris", trip_id: id},
               {MyApp.Badge, :trip} => [%{code: "Paris", trip_id: id}]
             }
    end

    test "reads a field of the row a retargeted to-one points at through a to-many the file adds to it" do
      context =
        context(
          """
          update_entity_type MyApp.Tag do
            update_relationship :guide, type: MyApp.Trip
          end

          update_entity_type MyApp.Trip do
            add_relationship :extra_tags, [MyApp.Tag], optional: true
          end

          update_entity_type MyApp.Tag do
            add_attribute :trip_title, :string, optional: true, backfill: guide.title
          end
          """,
          """

          update_entity_type MyApp.Tag do
            add_relationship :guide, MyApp.Guide, optional: true
          end
          """
        )

      row = %{
        id: "paris",
        title: "Paris",
        tags: [%{label: "Art", guide: %{id: "paris", name: "Ann"}}]
      }

      assert Rows.migrate(context, MyApp.Trip, row) == %{
               id: "paris",
               title: "Paris",
               tags: [%{label: "Art", guide: %{id: "paris"}, trip_title: "Paris"}],
               extra_tags: []
             }
    end

    test "reads a field of the rows a retargeted and widened to-one lists, given as the row it's nested under" do
      context =
        context(
          """
          update_entity_type MyApp.Tag do
            update_relationship :guide, type: [MyApp.Trip]
            add_attribute :trip_title, :string, optional: true, backfill: most_common(guide, title)
          end
          """,
          """

          update_entity_type MyApp.Tag do
            add_relationship :guide, MyApp.Guide, optional: true
          end
          """
        )

      row = %{
        id: "paris",
        title: "Paris",
        tags: [%{label: "Art", guide: %{id: "paris", name: "Ann"}}]
      }

      assert Rows.migrate(context, MyApp.Trip, row) == %{
               id: "paris",
               title: "Paris",
               tags: [%{label: "Art", guide: [%{id: "paris"}], trip_title: "Paris"}]
             }
    end

    test "reads a field of the row a widened to-one lists, given as the row it's nested under without an id" do
      body = """
      update_entity_type MyApp.Stop do
        update_relationship :trip, type: [MyApp.Trip]
        add_attribute :trip_title, :string, optional: true, backfill: most_common(trip, title)
      end
      """

      row = %{{MyApp.Stop, :trip} => [%{place: "Louvre"}], :title => "Paris"}

      assert migrate(body, MyApp.Trip, row) == %{title: "Paris"}
    end

    test "links a row the file made, retargeted and widened, to the row of the new target the graph holds" do
      body = """
      create_entity_type MyApp.Badge do
        add_attribute :code, :string

        add_relationship :holder, MyApp.Trip, optional: true
      end

      update_entity_type MyApp.Stop do
        add_relationship :badge, MyApp.Badge, backfill: create(code: place, holder_id: trip_id)
      end

      update_entity_type MyApp.Badge do
        update_relationship :holder, type: [MyApp.Guide]
      end
      """

      row = %{
        {MyApp.Stop, :trip} => [%{id: "lyon", place: "Lyon"}],
        :guide => %{id: "paris", name: "Ann"},
        :id => "paris"
      }

      assert %{{MyApp.Stop, :trip} => [%{badge: %{holder: [%{id: "paris", name: "Ann"}]}}]} =
               migrate(body, MyApp.Trip, row)
    end

    test "raises for a row under a retargeted to-many that gives no id" do
      context =
        context(
          """
          update_entity_type MyApp.Trip do
            update_relationship :tags, type: [MyApp.Mentor]
          end
          """,
          @mentor
        )

      assert_raise Hologram.MisuseError,
                   ~r/points :tags of a MyApp.Trip row at a MyApp.Mentor/,
                   fn ->
                     Rows.migrate(context, MyApp.Trip, %{tags: [%{label: "food"}]})
                   end
    end
  end

  describe "migrate/3 filled values" do
    test "raises for a filled value breaking the attribute's rules" do
      body = """
      update_entity_type MyApp.Trip do
        add_attribute :code, :string, max_length: 3, backfill: title
      end
      """

      assert migrate(body, MyApp.Trip, %{title: "PAR"}) == %{code: "PAR", title: "PAR"}

      assert_raise RuntimeError,
                   ~s(the backfill of :code at line 5 gives a MyApp.Trip row "Paris", which ) <>
                     "must be at most 3 characters",
                   fn -> migrate(body, MyApp.Trip, %{title: "Paris"}) end
    end

    test "raises for an empty text the attribute takes by default" do
      body = """
      update_entity_type MyApp.Trip do
        add_attribute :code, :string, backfill: coalesce(note, "")
      end
      """

      assert_raise RuntimeError, ~r/must be at least 1 character - text needs/, fn ->
        migrate(body, MyApp.Trip, %{note: nil})
      end
    end

    test "raises for a filled value over its unique index's byte bound" do
      body = """
      update_entity_type MyApp.Trip do
        add_attribute :code, :string, unique: true, backfill: title
      end
      """

      assert_raise RuntimeError, ~r/must hold at most 2692 bytes/, fn ->
        migrate(body, MyApp.Trip, %{title: String.duplicate("a", 2693)})
      end
    end

    test "raises for a value an update's fill of nils gives breaking the attribute's rules" do
      body = """
      update_entity_type MyApp.Trip do
        update_attribute :note, max_length: 3, optional: false, backfill: title
      end
      """

      assert migrate(body, MyApp.Trip, %{note: "Lyon", title: "Paris"}) == %{
               note: "Lyon",
               title: "Paris"
             }

      assert_raise RuntimeError,
                   ~r/gives a MyApp.Trip row "Paris", which must be at most 3/,
                   fn ->
                     migrate(body, MyApp.Trip, %{note: nil, title: "Paris"})
                   end
    end

    test "raises for a value an Elixir fn gives breaking the attribute's rules" do
      body = """
      update_entity_type MyApp.Trip do
        add_attribute :size, :integer, max: 9, backfill: fn title -> String.length(title) end
      end
      """

      assert_raise RuntimeError, ~r/gives a MyApp.Trip row 10, which must be at most 9/, fn ->
        migrate(body, MyApp.Trip, %{title: "Paris, FR!"})
      end
    end

    test "checks nothing of an enum filled by an Elixir fn" do
      body = """
      update_entity_type MyApp.Trip do
        add_attribute :status, :enum, values: [:short, :long],
          backfill: fn title -> if String.length(title) > 5, do: :long, else: :short end
      end
      """

      assert migrate(body, MyApp.Trip, %{title: "Paris"}) == %{status: :short, title: "Paris"}
    end

    test "stores a value an Elixir fn gives as the column holds it" do
      body = """
      update_entity_type MyApp.Trip do
        add_attribute :size, :float, backfill: fn title -> String.length(title) end
      end
      """

      assert migrate(body, MyApp.Trip, %{title: "Paris"}) === %{size: 5.0, title: "Paris"}
    end

    test "checks the rules on a value an Elixir fn gives as the column holds it" do
      body = """
      update_entity_type MyApp.Trip do
        add_attribute :size, :float, max: 4.5, backfill: fn title -> String.length(title) end
      end
      """

      assert_raise RuntimeError, ~r/gives a MyApp.Trip row 5.0, which must be at most 4.5/, fn ->
        migrate(body, MyApp.Trip, %{title: "Paris"})
      end
    end
  end

  describe "migrate/3 create backfills" do
    test "makes a row of the target under a to-one the source row holds" do
      body = """
      create_entity_type MyApp.Address do
        add_attribute :street, :string
        add_attribute :city, :string, optional: true
      end

      update_entity_type MyApp.Trip do
        add_relationship :address, MyApp.Address, backfill: create(street: title, city: note)

        delete_attribute :note, old_clients_get: address.city
      end
      """

      assert migrate(body, MyApp.Trip, %{note: "Lyon", title: "Paris"}) == %{
               address: %{city: "Lyon", street: "Paris"},
               title: "Paris"
             }
    end

    test "keeps a row made through a temporary to-one among the rows pointing at its source" do
      body = """
      create_entity_type MyApp.Address do
        add_attribute :street, :string, optional: true
        add_attribute :city, :string, optional: true

        add_relationship :trip, MyApp.Trip
      end

      update_entity_type MyApp.Trip do
        add_relationship :tmp_address, MyApp.Address,
          optional: true,
          backfill: create(street: title, city: note, trip_id: id)

        delete_relationship :tmp_address

        add_attribute :street, :string,
          optional: true,
          backfill: fn id -> MyApp.Address |> filter(trip_id == ^id) |> most_common(street) end
      end
      """

      assert migrate(body, MyApp.Trip, %{id: "trip", note: "Lyon", title: "Paris"}) == %{
               :id => "trip",
               :note => "Lyon",
               :street => "Paris",
               :title => "Paris",
               {MyApp.Address, :trip} => [%{city: "Lyon", street: "Paris", trip_id: "trip"}]
             }
    end

    test "fills a required to-one with the row made" do
      body = """
      update_entity_type MyApp.Trip do
        add_relationship :leader, MyApp.Guide, backfill: create(name: title)
      end
      """

      assert migrate(body, MyApp.Trip, %{title: "Paris"}) == %{
               leader: %{name: "Paris"},
               title: "Paris"
             }
    end

    test "makes one row for a row given twice, in the lists of each copy of the row it points at" do
      context =
        context(
          """
          update_entity_type MyApp.Stop do
            add_relationship :ticket, MyApp.Ticket, backfill: create(code: place, trip_id: trip_id)
          end

          update_entity_type MyApp.Trip do
            add_attribute :ticket_count, :integer,
              backfill: fn id -> MyApp.Ticket |> filter(trip_id == ^id) |> count() end
          end
          """,
          """

          create_entity_type MyApp.Ticket do
            add_attribute :code, :string

            add_relationship :trip, MyApp.Trip, optional: true
          end

          update_entity_type MyApp.Trip do
            add_relationship :first_stop, MyApp.Stop, optional: true
          end
          """
        )

      row = %{
        {MyApp.Stop, :trip} => [%{id: "stop", place: "Lyon"}],
        {MyApp.Ticket, :trip} => [],
        :first_stop => %{
          id: "stop",
          place: "Lyon",
          trip: %{{MyApp.Ticket, :trip} => [], :id => "trip"}
        },
        :id => "trip"
      }

      assert %{
               {MyApp.Stop, :trip} => [%{ticket: ticket}],
               {MyApp.Ticket, :trip} => [ticket],
               :first_stop => %{ticket: ticket, trip: %{ticket_count: 1}},
               :ticket_count => 1
             } = Rows.migrate(context, MyApp.Trip, row)
    end

    test "makes a row only where a to-one turned required holds nil" do
      body = """
      update_entity_type MyApp.Trip do
        update_relationship :guide, optional: false, backfill: create(name: title)
      end
      """

      assert migrate(body, MyApp.Trip, %{guide_id: nil, title: "Paris"}) == %{
               guide: %{name: "Paris"},
               title: "Paris"
             }

      assert migrate(body, MyApp.Trip, %{guide: nil, title: "Paris"}) == %{
               guide: %{name: "Paris"},
               title: "Paris"
             }

      # A row holding a reference isn't read, so it needn't give what the create reads.
      assert migrate(body, MyApp.Trip, %{guide_id: "ann"}) == %{guide_id: "ann"}
    end

    test "makes no row where every value an optional to-one's create gives is nil" do
      body = """
      update_entity_type MyApp.Trip do
        add_relationship :leader, MyApp.Guide, optional: true, backfill: create(name: note)
      end
      """

      assert migrate(body, MyApp.Trip, %{note: nil}) == %{leader_id: nil, note: nil}

      assert migrate(body, MyApp.Trip, %{note: "Ann"}) == %{
               leader: %{name: "Ann"},
               note: "Ann"
             }
    end

    test "makes a row where only some values an optional to-one's create gives are nil" do
      body = """
      create_entity_type MyApp.Address do
        add_attribute :street, :string, optional: true
        add_attribute :city, :string, optional: true
      end

      update_entity_type MyApp.Trip do
        add_relationship :address, MyApp.Address,
          optional: true,
          backfill: create(street: title, city: note)
      end
      """

      assert migrate(body, MyApp.Trip, %{note: nil, title: "Paris"}) == %{
               address: %{city: nil, street: "Paris"},
               note: nil,
               title: "Paris"
             }
    end

    test "adds a row made to a list of rows pointing at its source that the row gives" do
      body = """
      update_entity_type MyApp.Trip do
        add_relationship :tmp_stop, MyApp.Stop,
          optional: true,
          backfill: create(place: title, trip_id: id)

        delete_relationship :tmp_stop
      end
      """

      row = %{:id => "trip", :title => "Paris", {MyApp.Stop, :trip} => [%{place: "Lyon"}]}

      assert migrate(body, MyApp.Trip, row) == %{
               :id => "trip",
               :title => "Paris",
               {MyApp.Stop, :trip} => [%{place: "Lyon"}, %{place: "Paris", trip_id: "trip"}]
             }

      # A table that held rows before can hold more of them pointing at the trip than the row
      # gives, so no list is made up.
      assert migrate(body, MyApp.Trip, %{id: "trip", title: "Paris"}) == %{
               id: "trip",
               title: "Paris"
             }
    end

    test "reads a row made in a later fill, but not its id" do
      body = """
      update_entity_type MyApp.Trip do
        add_relationship :leader, MyApp.Guide, backfill: create(name: title)
        add_attribute :leader_name, :string, backfill: leader.name
      end
      """

      assert migrate(body, MyApp.Trip, %{title: "Paris"}) == %{
               leader: %{name: "Paris"},
               leader_name: "Paris",
               title: "Paris"
             }

      reading_id = """
      update_entity_type MyApp.Trip do
        add_relationship :leader, MyApp.Guide, backfill: create(name: title)
        add_relationship :helper, MyApp.Guide, backfill: leader_id
      end
      """

      assert_raise ArgumentError,
                   "the add_relationship op at line 6 reads :leader_id of a MyApp.Trip row, " <>
                     "which holds what only the migrator gives a row a create backfill makes",
                   fn -> migrate(reading_id, MyApp.Trip, %{title: "Paris"}) end
    end

    test "stamps a row given with its server time when it keeps the link to the row made" do
      body = """
      update_entity_type MyApp.Trip do
        add_relationship :leader, MyApp.Guide, backfill: create(name: title)
      end
      """

      given_at = ~U[2026-01-01 00:00:00.000000Z]

      assert %{server_updated_at: stamped} =
               migrate(body, MyApp.Trip, %{server_updated_at: given_at, title: "Paris"})

      assert DateTime.after?(stamped, given_at)

      dropping = """
      update_entity_type MyApp.Trip do
        add_relationship :leader, MyApp.Guide, optional: true, backfill: create(name: title)
        delete_relationship :leader
      end
      """

      assert migrate(dropping, MyApp.Trip, %{server_updated_at: given_at, title: "Paris"}) == %{
               server_updated_at: given_at,
               title: "Paris"
             }
    end

    test "raises when a later op reads the server time of a row a create linked" do
      body = """
      update_entity_type MyApp.Trip do
        add_relationship :leader, MyApp.Guide, backfill: create(name: title)
        add_attribute :seen_at, :datetime, backfill: server_updated_at
      end
      """

      assert_raise ArgumentError,
                   "the add_attribute op at line 6 reads :server_updated_at of a MyApp.Trip row " <>
                     "a create backfill linked earlier in the file, which the migrator gives it " <>
                     "as it writes the link",
                   fn ->
                     migrate(body, MyApp.Trip, %{
                       server_updated_at: ~U[2026-01-01 00:00:00.000000Z],
                       title: "Paris"
                     })
                   end
    end

    test "raises when a later op reads the server sequence of a row a create linked" do
      body = """
      update_entity_type MyApp.Trip do
        add_relationship :leader, MyApp.Guide, backfill: create(name: title)
        add_attribute :seen_seq, :integer, backfill: server_updated_seq
      end
      """

      assert_raise ArgumentError,
                   "the add_attribute op at line 6 reads :server_updated_seq of a MyApp.Trip row " <>
                     "a create backfill linked earlier in the file, which the migrator gives it " <>
                     "as it writes the link",
                   fn -> migrate(body, MyApp.Trip, %{server_updated_seq: 3, title: "Paris"}) end

      dropping = """
      update_entity_type MyApp.Trip do
        add_relationship :leader, MyApp.Guide, optional: true, backfill: create(name: title)
        delete_relationship :leader
        add_attribute :seen_seq, :integer, backfill: server_updated_seq
      end
      """

      assert migrate(dropping, MyApp.Trip, %{server_updated_seq: 3, title: "Paris"}) == %{
               seen_seq: 3,
               server_updated_seq: 3,
               title: "Paris"
             }
    end

    test "raises for a row given with its server sequence when it keeps the link to the row made" do
      body = """
      update_entity_type MyApp.Trip do
        add_relationship :leader, MyApp.Guide, backfill: create(name: title)
      end
      """

      assert_raise Hologram.MisuseError,
                   "a create backfill links a MyApp.Trip row given with :server_updated_seq, " <>
                     "which the migrator gives a new one as it writes the link - leave it out of " <>
                     "the row",
                   fn -> migrate(body, MyApp.Trip, %{server_updated_seq: 3, title: "Paris"}) end

      dropping = """
      update_entity_type MyApp.Trip do
        add_relationship :leader, MyApp.Guide, optional: true, backfill: create(name: title)
        delete_relationship :leader
      end
      """

      assert migrate(dropping, MyApp.Trip, %{server_updated_seq: 3, title: "Paris"}) == %{
               server_updated_seq: 3,
               title: "Paris"
             }
    end

    test "reads the server time a row keeps once an op drops the link a create gave it" do
      body = """
      update_entity_type MyApp.Trip do
        add_relationship :leader, MyApp.Guide, optional: true, backfill: create(name: title)
        delete_relationship :leader
        add_attribute :seen_at, :datetime, backfill: server_updated_at
      end
      """

      given_at = ~U[2026-01-01 00:00:00.000000Z]

      assert migrate(body, MyApp.Trip, %{server_updated_at: given_at, title: "Paris"}) == %{
               seen_at: given_at,
               server_updated_at: given_at,
               title: "Paris"
             }
    end

    test "reads no rows of a type the migration creates pointing at a row it made none for" do
      body = """
      create_entity_type MyApp.Address do
        add_attribute :street, :string, optional: true

        add_relationship :trip, MyApp.Trip, optional: true
      end

      update_entity_type MyApp.Trip do
        add_relationship :tmp_address, MyApp.Address,
          optional: true,
          backfill: create(street: title)

        delete_relationship :tmp_address

        add_attribute :street, :string,
          optional: true,
          backfill: fn id -> MyApp.Address |> filter(trip_id == ^id) |> most_common(street) end
      end
      """

      assert migrate(body, MyApp.Trip, %{id: "trip", title: nil}) == %{
               id: "trip",
               street: nil,
               title: nil
             }
    end

    test "gives a column the create leaves out its declared default, and nil without one" do
      body = """
      create_entity_type MyApp.Badge do
        add_attribute :name, :string
        add_attribute :level, :string, default: "new"
        add_attribute :note, :string, optional: true

        add_relationship :guide, MyApp.Guide, optional: true
      end

      update_entity_type MyApp.Trip do
        add_relationship :badge, MyApp.Badge, backfill: create(name: title)
      end
      """

      assert migrate(body, MyApp.Trip, %{title: "Paris"}) == %{
               badge: %{guide_id: nil, level: "new", name: "Paris", note: nil},
               title: "Paris"
             }
    end

    test "applies the later ops of the file to the row made" do
      body = """
      update_entity_type MyApp.Trip do
        add_relationship :leader, MyApp.Guide, backfill: create(name: title)
      end

      update_entity_type MyApp.Guide do
        rename_attribute :name, :label
      end
      """

      assert migrate(body, MyApp.Trip, %{title: "Paris"}) == %{
               leader: %{label: "Paris"},
               title: "Paris"
             }
    end

    test "raises for a required column the create leaves nil" do
      body = """
      update_entity_type MyApp.Trip do
        add_relationship :leader, MyApp.Guide, backfill: create(name: note)
      end
      """

      assert_raise RuntimeError,
                   "the create of :leader at line 5 gives :name of a MyApp.Guide row nil, " <>
                     "but it's required",
                   fn -> migrate(body, MyApp.Trip, %{note: nil}) end
    end

    test "raises for a value the create gives breaking the column's rules" do
      body = """
      create_entity_type MyApp.Badge do
        add_attribute :code, :string, max_length: 3
      end

      update_entity_type MyApp.Trip do
        add_relationship :badge, MyApp.Badge, backfill: create(code: title)
      end
      """

      assert migrate(body, MyApp.Trip, %{title: "PAR"}) == %{
               badge: %{code: "PAR"},
               title: "PAR"
             }

      assert_raise RuntimeError,
                   ~s(the create of :badge at line 9 gives :code of a MyApp.Badge row "Paris", ) <>
                     "which must be at most 3 characters",
                   fn -> migrate(body, MyApp.Trip, %{title: "Paris"}) end
    end

    test "raises for a value the create gives over its unique index's byte bound" do
      body = """
      create_entity_type MyApp.Badge do
        add_attribute :code, :string, unique: true
      end

      update_entity_type MyApp.Trip do
        add_relationship :badge, MyApp.Badge, backfill: create(code: title)
      end
      """

      assert_raise RuntimeError,
                   ~r/gives :code of a MyApp.Badge row .*must hold at most 2692 bytes/,
                   fn ->
                     migrate(body, MyApp.Trip, %{title: String.duplicate("a", 2693)})
                   end
    end
  end
end
