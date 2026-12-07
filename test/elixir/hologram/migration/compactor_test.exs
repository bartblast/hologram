defmodule Hologram.Migration.CompactorTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Migration.Compactor

  alias Hologram.Migration

  @formatter_opts [locals_without_parens: Migration.locals_without_parens()]

  # The draft text holding the given body under its use line.
  defp draft(body) do
    indented =
      body
      |> String.trim_trailing()
      |> String.split("\n")
      |> Enum.map_join("\n", fn
        "" -> ""
        line -> "  " <> line
      end)

    """
    defmodule MyApp.Migrations.Draft do
      use Hologram.Migration

    #{indented}
    end
    """
  end

  defp assert_compacts(body, expected) do
    assert compact(draft(body), @formatter_opts) == draft(expected)
  end

  defp refute_compacts(body) do
    source = draft(body)
    assert compact(source, @formatter_opts) == source
  end

  test "the issue's example - added, renamed twice, then made required with a backfill - reads as one add" do
    assert_compacts(
      """
      # Trips get a city.
      update_entity_type MyApp.Trip do
        add_attribute :city, :string, optional: true
      end

      update_entity_type MyApp.Trip do
        rename_attribute :city, :town
      end

      update_entity_type MyApp.Trip do
        rename_attribute :town, :place
      end

      update_entity_type MyApp.Trip do
        # Make it required.
        update_attribute :place, optional: false, backfill: fn destination ->
          destination |> String.split(", ") |> hd()
        end
      end
      """,
      """
      # Trips get a city.
      update_entity_type MyApp.Trip do
        add_attribute :place, :string,
          backfill: fn destination -> destination |> String.split(", ") |> hd() end
      end
      """
    )
  end

  test "a draft no rule applies to stays as written, its formatting included" do
    refute_compacts("""
    update_entity_type MyApp.Trip do
      add_attribute :city,   :string
      rename_attribute :name, :title
    end
    """)
  end

  test "compacting a compacted draft changes nothing" do
    source =
      draft("""
      update_entity_type MyApp.Trip do
        add_attribute :city, :string
      end

      update_entity_type MyApp.Trip do
        rename_attribute :city, :place
      end
      """)

    compacted = compact(source, @formatter_opts)

    assert compacted != source
    assert compact(compacted, @formatter_opts) == compacted
  end

  describe "rule 1, two renames" do
    test "merge into one" do
      assert_compacts(
        """
        update_entity_type MyApp.Trip do
          rename_attribute :city, :town
        end

        update_entity_type MyApp.Trip do
          rename_attribute :town, :place
        end
        """,
        """
        update_entity_type MyApp.Trip do
          rename_attribute :city, :place
        end
        """
      )
    end

    test "back to the first name both go" do
      assert_compacts(
        """
        update_entity_type MyApp.Trip do
          rename_relationship :owner, :author
          add_attribute :city, :string
        end

        update_entity_type MyApp.Trip do
          rename_relationship :author, :owner
        end
        """,
        """
        update_entity_type MyApp.Trip do
          add_attribute :city, :string
        end
        """
      )
    end

    test "of different entity types stay" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        rename_attribute :city, :town
      end

      update_entity_type MyApp.Hotel do
        rename_attribute :town, :place
      end
      """)
    end

    test "of an attribute and a relationship stay" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        rename_attribute :city, :town
        rename_relationship :town, :place
      end
      """)
    end

    test "stay with a statement naming the member between them" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        rename_attribute :city, :town
      end

      update_entity_type MyApp.Hotel do
        add_attribute :label, :string, backfill: fn hotel -> hotel.trip.town end
      end

      update_entity_type MyApp.Trip do
        rename_attribute :town, :place
      end
      """)
    end

    test "stay with an op on the entity type between them" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        rename_attribute :city, :town
      end

      rename_entity_type MyApp.Trip, MyApp.Journey

      update_entity_type MyApp.Trip do
        rename_attribute :town, :place
      end
      """)
    end
  end

  describe "rule 2, an add then a rename" do
    test "is the add under the new name" do
      assert_compacts(
        """
        create_entity_type MyApp.Trip do
          add_relationship :owner, MyApp.User, optional: true
        end

        update_entity_type MyApp.Trip do
          rename_relationship :owner, :author
        end
        """,
        """
        create_entity_type MyApp.Trip do
          add_relationship :author, MyApp.User, optional: true
        end
        """
      )
    end

    test "stays when a later update changes a default, since the rename ends a chunk" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :seats, :string, default: "a"
      end

      update_entity_type MyApp.Trip do
        rename_attribute :seats, :places
      end

      update_entity_type MyApp.Trip do
        update_attribute :places, default: "b"
      end
      """)
    end

    test "stays with a statement naming the relationship's column between them" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_relationship :owner, MyApp.User, optional: true
      end

      update_entity_type MyApp.Hotel do
        add_attribute :label, :string, backfill: fn hotel -> hotel.owner_id end
      end

      update_entity_type MyApp.Trip do
        rename_relationship :owner, :author
      end
      """)
    end
  end

  describe "rule 3, an add then an update" do
    test "merges the update's options into the add, the later winning" do
      assert_compacts(
        """
        update_entity_type MyApp.Trip do
          add_attribute :city, :string, optional: true, max_length: 10
        end

        update_entity_type MyApp.Trip do
          update_attribute :city, max_length: 20, min_length: 1
        end
        """,
        """
        update_entity_type MyApp.Trip do
          add_attribute :city, :string, optional: true, max_length: 20, min_length: 1
        end
        """
      )
    end

    test "takes the update's type in place of the add's" do
      assert_compacts(
        """
        update_entity_type MyApp.Trip do
          add_attribute :seats, :integer, optional: true
        end

        update_entity_type MyApp.Trip do
          update_attribute :seats, type: :string
        end
        """,
        """
        update_entity_type MyApp.Trip do
          add_attribute :seats, :string, optional: true
        end
        """
      )
    end

    test "moves a constant backfill past other statements" do
      assert_compacts(
        """
        update_entity_type MyApp.Trip do
          add_attribute :city, :string, optional: true
        end

        update_entity_type MyApp.Hotel do
          add_attribute :stars, :integer, default: 3
        end

        update_entity_type MyApp.Trip do
          update_attribute :city, optional: false, backfill: "Paris"
        end
        """,
        """
        update_entity_type MyApp.Trip do
          add_attribute :city, :string, backfill: "Paris"
        end

        update_entity_type MyApp.Hotel do
          add_attribute :stars, :integer, default: 3
        end
        """
      )
    end

    test "moves a default onto an optional add" do
      assert_compacts(
        """
        update_entity_type MyApp.Trip do
          add_attribute :city, :string, optional: true
        end

        update_entity_type MyApp.Trip do
          update_attribute :city, default: "Paris"
        end
        """,
        """
        update_entity_type MyApp.Trip do
          add_attribute :city, :string, optional: true, default: "Paris"
        end
        """
      )
    end

    test "keeps a default off a required add with no backfill, whose rows it would fill" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :city, :string, default: "Rome"
      end

      update_entity_type MyApp.Trip do
        update_attribute :city, default: "Paris"
      end
      """)
    end

    test "keeps a backfill off an add that fills its rows" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :city, :string, optional: true, default: "Rome"
      end

      update_entity_type MyApp.Trip do
        update_attribute :city, optional: false, backfill: "Paris"
      end
      """)
    end

    test "keeps a type change off an add that fills its rows" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :seats, :integer, backfill: 2
      end

      update_entity_type MyApp.Trip do
        update_attribute :seats, type: :string
      end
      """)
    end

    test "keeps a required add's default fill apart from an update making it optional" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :city, :string, default: "Rome"
      end

      update_entity_type MyApp.Trip do
        update_attribute :city, optional: true
      end
      """)
    end

    test "keeps an update whose options hold a comment apart" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :city, :string, optional: true
      end

      update_entity_type MyApp.Trip do
        update_attribute :city,
          optional: false,
          backfill: fn destination ->
            # The city part.
            destination |> String.split(", ") |> hd()
          end
      end
      """)
    end

    test "keeps a constant backfill apart when a later update changes a default" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :seats, :string, default: "old"
        add_attribute :city, :string, optional: true
      end

      update_entity_type MyApp.Trip do
        update_attribute :city, optional: false, backfill: "Paris"
      end

      update_entity_type MyApp.Trip do
        update_attribute :seats, default: "new"
      end
      """)
    end

    test "keeps an update apart when a comment stands before its options" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :city, :string, optional: true
      end

      update_entity_type MyApp.Trip do
        update_attribute :city,
          # Most trips start there.
          default: "Paris"
      end
      """)
    end

    test "keeps a computed backfill apart when a later update changes a default" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :city, :string, optional: true
        update_attribute :city, optional: false, backfill: fn trip -> trip.destination end
      end

      update_entity_type MyApp.Hotel do
        update_attribute :name, default: "Hotel"
      end
      """)
    end

    test "keeps an update with old_clients_get apart" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :seats, :integer, optional: true
      end

      update_entity_type MyApp.Trip do
        update_attribute :seats, type: :string, old_clients_get: fn seats -> seats end
      end
      """)
    end

    test "keeps a backfill reading the rows from moving past another statement" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :city, :string, optional: true
      end

      defp helper(value), do: value

      update_entity_type MyApp.Trip do
        update_attribute :city, optional: false, backfill: fn trip -> trip.destination end
      end
      """)
    end

    test "keeps a constant backfill from moving past rows made with create" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :city, :string, optional: true
      end

      update_entity_type MyApp.Hotel do
        add_relationship :address, MyApp.Address, backfill: create(street: "Main")
      end

      update_entity_type MyApp.Trip do
        update_attribute :city, optional: false, backfill: "Paris"
      end
      """)
    end

    test "keeps a default from moving past rows made with create" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :city, :string, optional: true
      end

      update_entity_type MyApp.Hotel do
        add_relationship :trip, MyApp.Trip, backfill: create(name: name)
      end

      update_entity_type MyApp.Trip do
        update_attribute :city, default: "Paris"
      end
      """)
    end

    test "keeps an option reading a module attribute from moving past other code" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :city, :string, optional: true
      end

      @city "Paris"

      update_entity_type MyApp.Trip do
        update_attribute :city, default: @city
      end
      """)
    end

    test "leaves an add in a create_entity_type block alone" do
      refute_compacts("""
      create_entity_type MyApp.Trip do
        add_attribute :city, :string, optional: true
      end

      update_entity_type MyApp.Trip do
        update_attribute :city, max_length: 20
      end
      """)
    end
  end

  describe "rule 4, an add then a delete" do
    test "drops the add, its updates and renames, and the delete" do
      assert_compacts(
        """
        update_entity_type MyApp.Trip do
          add_attribute :name, :string
          add_attribute :city, :string, optional: true
        end

        update_entity_type MyApp.Trip do
          rename_attribute :city, :town
          update_attribute :town, max_length: 20
        end

        update_entity_type MyApp.Trip do
          delete_attribute :town
        end
        """,
        """
        update_entity_type MyApp.Trip do
          add_attribute :name, :string
        end
        """
      )
    end

    test "keeps the chain when dropping it would leave a function of the draft unused" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :city, :string, optional: true
      end

      defp city(trip), do: trip.destination

      update_entity_type MyApp.Trip do
        update_attribute :city, optional: false, backfill: &city/1
      end

      update_entity_type MyApp.Trip do
        delete_attribute :city
      end
      """)
    end

    test "keeps a chain making rows with create" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_relationship :address, MyApp.Address, optional: true, backfill: create(street: street)
      end

      update_entity_type MyApp.Trip do
        delete_relationship :address
      end
      """)
    end

    test "keeps the chain when dropping it would leave a module attribute unused" do
      refute_compacts("""
      @city "Paris"

      update_entity_type MyApp.Trip do
        add_attribute :city, :string, backfill: ^@city
      end

      update_entity_type MyApp.Trip do
        delete_attribute :city
      end
      """)
    end

    test "keeps the chain when the draft imports a module" do
      refute_compacts("""
      import String, only: [upcase: 1]

      update_entity_type MyApp.Trip do
        add_attribute :city, :string, backfill: fn trip -> upcase(trip.destination) end
      end

      update_entity_type MyApp.Trip do
        delete_attribute :city
      end
      """)
    end

    test "keeps a chain holding a rename when a later update changes a default" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :city, :string, optional: true
        rename_attribute :city, :town
        delete_attribute :town
      end

      update_entity_type MyApp.Hotel do
        update_attribute :name, default: "Hotel"
      end
      """)
    end

    test "keeps the chain when a statement names the member" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :city, :string, optional: true
      end

      update_entity_type MyApp.Hotel do
        add_attribute :place, :string, backfill: fn hotel -> hotel.trip.city end
      end

      update_entity_type MyApp.Trip do
        delete_attribute :city
      end
      """)
    end
  end

  describe "rule 5, two updates" do
    test "merge into the first" do
      assert_compacts(
        """
        update_entity_type MyApp.Trip do
          update_attribute :city, max_length: 10
        end

        update_entity_type MyApp.Trip do
          update_attribute :city, max_length: 20, optional: true
        end
        """,
        """
        update_entity_type MyApp.Trip do
          update_attribute :city, max_length: 20, optional: true
        end
        """
      )
    end

    test "stay when the first carries a backfill" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        update_attribute :city, optional: false, backfill: "Paris"
      end

      update_entity_type MyApp.Trip do
        update_attribute :city, max_length: 20
      end
      """)
    end

    test "stay when the second undoes making the member required" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        update_attribute :city, optional: false
      end

      update_entity_type MyApp.Trip do
        update_attribute :city, optional: true
      end
      """)
    end

    test "stay when the second changes the default the first filled the rows with" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        update_attribute :city, optional: false
      end

      update_entity_type MyApp.Trip do
        update_attribute :city, default: "Paris"
      end
      """)
    end

    test "stay when the default would move up below a statement on the member" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        update_attribute :city, optional: false, backfill: "Rome"
      end

      update_entity_type MyApp.Trip do
        update_attribute :city, max_length: 20
      end

      update_entity_type MyApp.Trip do
        update_attribute :city, default: "Paris"
      end
      """)
    end

    test "stay when both change the type" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        update_attribute :seats, type: :string
      end

      update_entity_type MyApp.Trip do
        update_attribute :seats, type: :integer
      end
      """)
    end

    test "stay when one changes the type and the other makes the member required" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        update_attribute :seats, type: :string
      end

      update_entity_type MyApp.Trip do
        update_attribute :seats, optional: false
      end
      """)
    end
  end

  describe "rule 6, emptied blocks" do
    test "an emptied create_entity_type block becomes the plain create" do
      assert_compacts(
        """
        create_entity_type MyApp.Trip do
          rename_attribute :city, :town
        end

        update_entity_type MyApp.Trip do
          rename_attribute :town, :city
        end
        """,
        """
        create_entity_type MyApp.Trip
        """
      )
    end
  end

  describe "comments and code" do
    test "comments and helper functions the rules leave stay, and the removed statements' go" do
      assert_compacts(
        """
        # Trips get a city.
        update_entity_type MyApp.Trip do
          # A city to sort by.
          add_attribute :city, :string
        end

        # A helper.
        defp helper(value), do: value

        # Hotels get stars.

        # Renamed, since a city is a place too.
        update_entity_type MyApp.Trip do
          rename_attribute :city, :place
        end
        """,
        """
        # Trips get a city.
        update_entity_type MyApp.Trip do
          # A city to sort by.
          add_attribute :place, :string
        end

        # A helper.
        defp helper(value), do: value

        # Hotels get stars.
        """
      )
    end
  end

  describe "a draft the rules can't read safely stays as written" do
    test "an alias" do
      refute_compacts("""
      alias MyApp.Trip

      update_entity_type Trip do
        rename_attribute :city, :town
      end

      update_entity_type MyApp.Trip do
        rename_attribute :town, :place
      end
      """)
    end

    test "a question" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        rename_attribute :city, :town
        resolve! :rename_or_replace, entity_type: MyApp.Trip
      end

      update_entity_type MyApp.Trip do
        rename_attribute :town, :place
      end
      """)
    end

    test "an op inside other code" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        rename_attribute :city, :town
      end

      if true do
        update_entity_type MyApp.Trip do
          rename_attribute :town, :place
        end
      end
      """)
    end

    test "a member name that isn't a literal atom" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        rename_attribute :city, :town
      end

      update_entity_type MyApp.Trip do
        rename_attribute @name, :place
      end
      """)
    end

    test "text that doesn't parse" do
      source = "defmodule MyApp.Migrations.Draft do\n  use Hologram.Migration\n"
      assert compact(source, @formatter_opts) == source
    end
  end
end
