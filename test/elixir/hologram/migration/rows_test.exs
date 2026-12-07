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

  defp context(body) do
    base = compile_migration(@base_version, @base)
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

      assert_raise ArgumentError, ~r/MyApp.Trip has no field :title/, fn ->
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
      assert Enum.map(context.steps, &elem(&1, 0)) == base.__hologram_migration__().ops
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

        assert_raise ArgumentError,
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

      assert_raise ArgumentError,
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
        assert_raise ArgumentError, ~r/has no field/, fn ->
          Rows.migrate(context, MyApp.Trip, row)
        end
      end
    end

    test "raises for a type the model doesn't have right before the migration" do
      context = context("rename_entity_type MyApp.Stop, MyApp.Halt\n")

      assert_raise ArgumentError,
                   "there is no entity type MyApp.Halt right before the migration",
                   fn -> Rows.migrate(context, MyApp.Halt, %{place: "Lyon"}) end
    end

    test "raises for a to-one or to-many given in another shape" do
      context = context("delete_entity_type MyApp.Stop\n")

      assert_raise ArgumentError, ~r/:guide of a MyApp.Trip row is a to-one/, fn ->
        Rows.migrate(context, MyApp.Trip, %{guide: "ann"})
      end

      assert_raise ArgumentError, ~r/:tags of a MyApp.Trip row is a list of rows/, fn ->
        Rows.migrate(context, MyApp.Trip, %{tags: %{label: "food"}})
      end
    end

    test "raises for a reference and the row it's nested in that disagree" do
      context = context("delete_entity_type MyApp.Stop\n")

      assert_raise ArgumentError, ~r/:id of a MyApp.Guide row is "bob", but .* says "ann"/, fn ->
        Rows.migrate(context, MyApp.Trip, %{guide: %{id: "bob"}, guide_id: "ann"})
      end

      assert_raise ArgumentError, ~r/:guide_id of a MyApp.Trip row is nil, but the row/, fn ->
        Rows.migrate(context, MyApp.Trip, %{guide: %{name: "Ann"}, guide_id: nil})
      end

      assert_raise ArgumentError, ~r/:guide_id of a MyApp.Trip row is "ann", but .* is nil/, fn ->
        Rows.migrate(context, MyApp.Trip, %{guide: nil, guide_id: "ann"})
      end

      other_stop = %{{MyApp.Stop, :trip} => [%{trip_id: "other"}], :id => "trip"}

      assert_raise ArgumentError, ~r/:trip_id of a MyApp.Stop row is "other"/, fn ->
        Rows.migrate(context, MyApp.Trip, other_stop)
      end

      other_trip = %{{MyApp.Stop, :trip} => [%{trip: %{id: "other"}}], :id => "trip"}

      assert_raise ArgumentError,
                   ~r/:id of a MyApp.Trip row is "other", but .* says "trip"/,
                   fn ->
                     Rows.migrate(context, MyApp.Trip, other_trip)
                   end

      nil_trip = %{{MyApp.Stop, :trip} => [%{trip: nil}], :id => "trip"}

      assert_raise ArgumentError,
                   ~r/:trip of a MyApp.Stop row is nil, but the row is in a list/,
                   fn ->
                     Rows.migrate(context, MyApp.Trip, nil_trip)
                   end
    end

    test "raises for a row of a list naming the row holding it, which gives no id" do
      context = context("delete_entity_type MyApp.Stop\n")

      for stop <- [%{trip_id: "trip"}, %{trip: %{id: "trip"}}] do
        row = %{{MyApp.Stop, :trip} => [stop], :title => "Paris"}

        assert_raise ArgumentError,
                     ~r/the MyApp.Trip row holding it gives no :id - give it :id "trip"/,
                     fn -> Rows.migrate(context, MyApp.Trip, row) end
      end

      nil_reference = %{{MyApp.Stop, :trip} => [%{trip_id: nil}], :title => "Paris"}

      assert_raise ArgumentError,
                   ~r/gives :trip_id nil, but it points at the MyApp.Trip row/,
                   fn ->
                     Rows.migrate(context, MyApp.Trip, nil_reference)
                   end
    end

    test "takes a nested row of a list that is the row holding it" do
      body = """
      update_entity_type MyApp.Trip do
        rename_attribute :title, :name
      end
      """

      row = %{{MyApp.Stop, :trip} => [%{trip: %{title: "Paris"}}], :id => "trip"}

      assert migrate(body, MyApp.Trip, row) == %{
               {MyApp.Stop, :trip} => [%{trip: %{name: "Paris"}}],
               :id => "trip"
             }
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

    test "raises for an op it doesn't handle yet" do
      for op <- [
            "update_attribute :title, type: :integer",
            "update_relationship :guide, type: [MyApp.Guide]"
          ] do
        context = context("update_entity_type MyApp.Trip do\n  #{op}\nend\n")

        assert_raise ArgumentError,
                     ~r/op at line \d+ changes rows in a way not handled yet/,
                     fn ->
                       Rows.migrate(context, MyApp.Trip, %{title: "Paris"})
                     end
      end
    end
  end
end
