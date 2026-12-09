defmodule Hologram.Migration.CompactorTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Migration.Compactor

  alias Hologram.Entity.Model
  alias Hologram.Migration
  alias Hologram.Migration.HistoryCheck
  alias Hologram.Migration.RowEffects

  @formatter_opts [locals_without_parens: Migration.locals_without_parens()]

  # The entity types the drafts' rows predate, for the check that a compaction keeps them.
  @rows_base """
  create_entity_type MyApp.User do
    add_attribute :name, :string
  end

  create_entity_type MyApp.Hotel do
    add_attribute :name, :string
  end

  create_entity_type MyApp.Trip do
    add_attribute :destination, :string
    add_attribute :title, :string
    add_relationship :owner, MyApp.User
  end
  """

  @rows_base_without_trip """
  create_entity_type MyApp.User do
    add_attribute :name, :string
  end

  create_entity_type MyApp.Hotel do
    add_attribute :name, :string
  end
  """

  @rows_base_with_city @rows_base <>
                         """

                         update_entity_type MyApp.Trip do
                           add_attribute :city, :string
                         end
                         """

  @rows_base_with_address @rows_base <>
                            """

                            create_entity_type MyApp.Address do
                              add_attribute :street, :string
                            end

                            update_entity_type MyApp.Trip do
                              add_attribute :street, :string
                            end
                            """

  # The draft text holding the given body under its use line, with LF line breaks, which the
  # formatter writes, also where the test file is checked out with CRLF ones.
  defp draft(body) do
    indented =
      body
      |> normalize_newlines()
      |> String.trim_trailing()
      |> String.split("\n")
      |> Enum.map_join("\n", fn
        "" -> ""
        line -> "  " <> line
      end)

    normalize_newlines("""
    defmodule MyApp.Migrations.Draft do
      use Hologram.Migration

    #{indented}
    end
    """)
  end

  # The compacted draft is the expected one, and leaves the rows that predate the draft as the draft
  # does, as the dev run's check that keeps a compaction measures it (see
  # Hologram.Migrator.Dev.install_compacted/6), from the model the given migration body leaves. A
  # nil body is for a draft no dev database could run as written, as a required add with no value
  # over rows, whose rows aren't checked.
  defp assert_compacts(body, expected, rows_base \\ @rows_base) do
    assert compact(draft(body), @formatter_opts) == draft(expected)

    if rows_base do
      assert keeps_rows?(body, expected, rows_base)
    end
  end

  defp keeps_rows?(body, expected, rows_base) do
    model =
      Model.fold(
        Model.empty(),
        compile_migration("20261208090000000", rows_base).__hologram_migration__().ops
      )

    {ops, source} = compile_draft(body)
    {compacted_ops, compacted_source} = compile_draft(expected)

    fn_codes = HistoryCheck.fn_codes(ops, source, & &1)
    compacted_fn_codes = HistoryCheck.fn_codes(compacted_ops, compacted_source, & &1)

    RowEffects.same_rows?(ops, compacted_ops, model, {fn_codes, compacted_fn_codes})
  end

  # The ops and the source of the draft holding the given body, compiled under a module of its own.
  defp compile_draft(body) do
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    module = Module.concat(random_module(), Draft)

    source =
      body
      |> draft()
      |> String.replace("MyApp.Migrations.Draft", inspect(module), global: false)

    [{^module, _bytecode}] = Code.compile_string(source, "app/migrations/draft.ex")

    {module.__hologram_migration__().ops, source}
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
        """,
        @rows_base_with_city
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
        """,
        nil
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

    test "stay when going joins two updates in one chunk, since the renames cut the chunks" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        update_attribute :city, optional: false
        rename_attribute :name, :title
        rename_attribute :title, :name
        update_attribute :city, optional: true
      end
      """)
    end

    test "stay when going joins an add filling rows and an update in one chunk, since the renames cut the chunks" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :city, :string, default: "Rome"
        rename_attribute :name, :title
        rename_attribute :title, :name
        update_attribute :city, optional: true
      end
      """)
    end

    test "go when the add before them is to an entity type created, which has no rows to fill" do
      assert_compacts(
        """
        create_entity_type MyApp.Trip do
          add_attribute :city, :string, default: "Rome"
          add_attribute :name, :string
        end

        update_entity_type MyApp.Trip do
          rename_attribute :name, :title
          rename_attribute :title, :name
          update_attribute :city, optional: true
        end
        """,
        """
        create_entity_type MyApp.Trip do
          add_attribute :city, :string, default: "Rome"
          add_attribute :name, :string
          update_attribute :city, optional: true
        end
        """,
        @rows_base_without_trip
      )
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
        """,
        @rows_base_without_trip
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

    test "stays with a delete of the to-one whose column the new name is between them" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :scratch, :string, backfill: fn trip -> trip.name end
        delete_relationship :parent
        rename_attribute :scratch, :parent_id
      end
      """)
    end

    test "stays when going joins two updates in one chunk, since the rename cuts the chunks" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :memo, :string, optional: true
        update_attribute :code, type: :integer
        rename_attribute :memo, :note
        update_attribute :code, type: :string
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

    test "keeps an update's backfill that reads the member off the add" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :city, :string, optional: true
        update_attribute :city, optional: false, backfill: fn trip -> trip.city || "Rome" end
      end
      """)
    end

    test "keeps an update's backfill that reads the member by its argument off the add" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :city, :string, optional: true
        update_attribute :city, optional: false, backfill: fn city -> city || "Rome" end
      end
      """)
    end

    test "keeps a backfill off an add that fills its rows" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :city, :string, optional: true, default: "Rome"
        update_attribute :city, optional: false, backfill: "Paris"
      end
      """)
    end

    test "keeps an update changing a rule off an add whose backfill the rule would check" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :city, :string, backfill: fn destination -> destination end
        update_attribute :city, min_length: 3
      end
      """)
    end

    test "keeps an update changing a rule off an add with a constant backfill" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :seats, :integer, backfill: 2
        update_attribute :seats, min: 3
      end
      """)
    end

    test "merges an update changing a rule into an add with a default and no backfill" do
      assert_compacts(
        """
        update_entity_type MyApp.Trip do
          add_attribute :city, :string, default: "Paris"
        end

        update_entity_type MyApp.Trip do
          update_attribute :city, max_length: 20
        end
        """,
        """
        update_entity_type MyApp.Trip do
          add_attribute :city, :string, default: "Paris", max_length: 20
        end
        """
      )
    end

    test "keeps an optional add's backfill apart from an update making it required with a default" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :city, :string, optional: true, backfill: fn trip -> trip.destination end
        update_attribute :city, optional: false, default: "Rome"
      end
      """)
    end

    test "keeps an optional add's backfill and default apart from an update making it required" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :city, :string,
          optional: true,
          default: "Rome",
          backfill: fn trip -> trip.destination end

        update_attribute :city, optional: false
      end
      """)
    end

    test "merges an optional add's backfill into an update making it required with no default" do
      assert_compacts(
        """
        update_entity_type MyApp.Trip do
          add_attribute :city, :string, optional: true, backfill: fn destination -> String.trim(destination) end
          update_attribute :city, optional: false
        end
        """,
        """
        update_entity_type MyApp.Trip do
          add_attribute :city, :string, backfill: fn destination -> String.trim(destination) end
        end
        """
      )
    end

    test "keeps a type change off an add that fills its rows" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :seats, :integer, backfill: 2
        update_attribute :seats, type: :string
      end
      """)
    end

    test "keeps a required add's default fill apart from an update making it optional" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :city, :string, default: "Rome"
        update_attribute :city, optional: true
      end
      """)
    end

    test "keeps a required add's default fill apart from an update whose optional value isn't a literal" do
      refute_compacts("""
      @relax true

      update_entity_type MyApp.Trip do
        add_attribute :city, :string, default: "Rome"
        update_attribute :city, optional: @relax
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

    test "keeps a constant backfill from moving past rows made with a piped create" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :city, :string, optional: true
      end

      update_entity_type MyApp.Hotel do
        add_relationship :address, MyApp.Address, backfill: [street: "Main"] |> create()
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

    test "keeps an update making the member optional apart from an add making rows with create" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_relationship :address, MyApp.Address, backfill: create(street: street)
        update_relationship :address, optional: true
      end
      """)
    end

    test "keeps an update making the member required apart from an add making rows with create" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_relationship :address, MyApp.Address, optional: true, backfill: create(street: street)
        update_relationship :address, optional: false
      end
      """)
    end

    test "keeps an update whose optional: may change it apart from an add making rows with create" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_relationship :address, MyApp.Address, backfill: create(street: street)
        update_relationship :address, optional: Mix.env() == :dev
      end
      """)
    end

    test "merges an update leaving the optionality as it was into an add making rows with create" do
      assert_compacts(
        """
        update_entity_type MyApp.Trip do
          add_relationship :address, MyApp.Address, optional: true, backfill: create(street: street)
        end

        update_entity_type MyApp.Trip do
          update_relationship :address, optional: true
        end
        """,
        """
        update_entity_type MyApp.Trip do
          add_relationship :address, MyApp.Address, optional: true, backfill: create(street: street)
        end
        """,
        @rows_base_with_address
      )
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

    test "merges an update into an add in a create_entity_type block" do
      assert_compacts(
        """
        create_entity_type MyApp.Trip do
          add_attribute :city, :string, optional: true
          update_attribute :city, optional: false, backfill: "Paris"
        end
        """,
        """
        create_entity_type MyApp.Trip do
          add_attribute :city, :string, backfill: "Paris"
        end
        """,
        @rows_base_without_trip
      )
    end

    test "keeps an update apart from an add in a create_entity_type block when rows are made between" do
      refute_compacts("""
      create_entity_type MyApp.Address do
        add_attribute :city, :string, optional: true
      end

      update_entity_type MyApp.Trip do
        add_relationship :address, MyApp.Address, backfill: create(city: destination)
      end

      update_entity_type MyApp.Address do
        update_attribute :city, optional: false, backfill: "Paris"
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
        """,
        nil
      )
    end

    # The fn left compiles to another function, as the fns are numbered in the module: the rows
    # check compares fns by their code.
    test "drops a chain whose add has an fn backfill above another fn backfill" do
      assert_compacts(
        """
        update_entity_type MyApp.Hotel do
          add_attribute :label, :string, optional: true, backfill: fn name -> String.trim(name) end
        end

        update_entity_type MyApp.Hotel do
          delete_attribute :label
        end

        update_entity_type MyApp.Trip do
          add_attribute :city, :string, backfill: fn destination -> String.trim(destination) end
        end
        """,
        """
        update_entity_type MyApp.Trip do
          add_attribute :city, :string, backfill: fn destination -> String.trim(destination) end
        end
        """
      )
    end

    test "keeps the chain when dropping it would leave a function of the draft unused" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :city, :string, optional: true
      end

      defp city(destination), do: String.trim(destination)

      update_entity_type MyApp.Trip do
        update_attribute :city, optional: false, backfill: fn destination -> city(destination) end
        delete_attribute :city
      end
      """)
    end

    test "keeps a chain making rows with create" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_relationship :address, MyApp.Address, optional: true, backfill: create(street: street)
        delete_relationship :address
      end
      """)
    end

    test "keeps the chain when dropping it would leave a module attribute unused" do
      refute_compacts("""
      @city "Paris"

      update_entity_type MyApp.Trip do
        add_attribute :city, :string, backfill: ^@city
        delete_attribute :city
      end
      """)
    end

    test "keeps the chain when the draft imports a module" do
      refute_compacts("""
      import String, only: [upcase: 1]

      update_entity_type MyApp.Trip do
        add_attribute :city, :string, backfill: fn trip -> upcase(trip.destination) end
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
        """,
        @rows_base_with_city
      )
    end

    test "stay when the first carries a backfill" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        update_attribute :city, optional: false, backfill: "Paris"
        update_attribute :city, max_length: 20
      end
      """)
    end

    test "stay when the second undoes making the member required" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        update_attribute :city, optional: false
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

    test "stay when the second's old_clients_get reads a member added between them" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        update_attribute :title, default: "untitled"
        add_attribute :nickname, :string, optional: true
        update_attribute :title, optional: true, old_clients_get: coalesce(nickname, "untitled")
      end
      """)
    end

    test "merge when the second's old_clients_get is a constant" do
      assert_compacts(
        """
        update_entity_type MyApp.Trip do
          update_attribute :title, default: "untitled"
          add_attribute :nickname, :string, optional: true
          update_attribute :title, optional: true, old_clients_get: "untitled"
        end
        """,
        """
        update_entity_type MyApp.Trip do
          update_attribute :title, default: "untitled", optional: true, old_clients_get: "untitled"
          add_attribute :nickname, :string, optional: true
        end
        """
      )
    end

    test "stay when both change the type" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        update_attribute :seats, type: :string
        update_attribute :seats, type: :integer
      end
      """)
    end

    test "stay when one changes the type and the other makes the member required" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        update_attribute :seats, type: :string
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
        """,
        nil
      )
    end
  end

  describe "rule 7, a create then an update of the type" do
    test "moves the update's members into the create block, where the member rules apply" do
      assert_compacts(
        """
        create_entity_type MyApp.Trip do
          add_attribute :name, :string
          add_attribute :city, :string, optional: true
        end

        update_entity_type MyApp.Trip do
          update_attribute :city, max_length: 20
          add_attribute :seats, :integer, optional: true
        end
        """,
        """
        create_entity_type MyApp.Trip do
          add_attribute :name, :string
          add_attribute :city, :string, optional: true, max_length: 20
          add_attribute :seats, :integer, optional: true
        end
        """,
        @rows_base_without_trip
      )
    end

    test "moves members past a relationship targeting the type" do
      assert_compacts(
        """
        create_entity_type MyApp.Address do
          add_attribute :street, :string
        end

        update_entity_type MyApp.Trip do
          add_relationship :address, MyApp.Address, optional: true
        end

        update_entity_type MyApp.Address do
          add_attribute :city, :string, optional: true
        end
        """,
        """
        create_entity_type MyApp.Address do
          add_attribute :street, :string
          add_attribute :city, :string, optional: true
        end

        update_entity_type MyApp.Trip do
          add_relationship :address, MyApp.Address, optional: true
        end
        """
      )
    end

    test "stays with a statement making rows of the type between them" do
      refute_compacts("""
      create_entity_type MyApp.Address do
        add_attribute :street, :string, optional: true
      end

      update_entity_type MyApp.Trip do
        add_relationship :address, MyApp.Address, backfill: create(street: street)
      end

      update_entity_type MyApp.Address do
        add_attribute :city, :string, default: "Paris"
      end
      """)
    end

    test "stays with a statement between them naming a moved member" do
      refute_compacts("""
      create_entity_type MyApp.Address do
        add_attribute :street, :string, optional: true
      end

      update_entity_type MyApp.Trip do
        add_attribute :city, :string, optional: true
      end

      update_entity_type MyApp.Address do
        add_attribute :city, :string, optional: true
      end
      """)
    end

    test "stays when a moved member names a type created between them" do
      refute_compacts("""
      create_entity_type MyApp.Address do
        add_attribute :street, :string
      end

      create_entity_type MyApp.Country

      update_entity_type MyApp.Address do
        add_relationship :country, MyApp.Country, optional: true
      end
      """)
    end

    test "stays when the type is renamed between them" do
      refute_compacts("""
      create_entity_type MyApp.Address do
        add_attribute :street, :string
      end

      update_entity_type MyApp.Trip do
        add_relationship :address, MyApp.Address, optional: true
      end

      rename_entity_type MyApp.Address, MyApp.Place

      create_entity_type MyApp.Address

      update_entity_type MyApp.Address do
        add_attribute :city, :string, optional: true
      end
      """)
    end

    test "moves a member other than the ones the rules read only from a block right below" do
      assert_compacts(
        """
        create_entity_type MyApp.Address do
          add_attribute :street, :string
        end

        update_entity_type MyApp.Address do
          add_unique [:street]
        end
        """,
        """
        create_entity_type MyApp.Address do
          add_attribute :street, :string
          add_unique [:street]
        end
        """,
        nil
      )

      refute_compacts("""
      create_entity_type MyApp.Address do
        add_attribute :street, :string
      end

      update_entity_type MyApp.Trip do
        add_attribute :city, :string, optional: true
      end

      update_entity_type MyApp.Address do
        add_unique [:street]
      end
      """)
    end

    test "moves a computed backfill only from a block right below" do
      assert_compacts(
        """
        create_entity_type MyApp.Address do
          add_attribute :street, :string, optional: true
        end

        update_entity_type MyApp.Address do
          add_attribute :label, :string, backfill: street
        end
        """,
        """
        create_entity_type MyApp.Address do
          add_attribute :street, :string, optional: true
          add_attribute :label, :string, backfill: street
        end
        """
      )

      refute_compacts("""
      create_entity_type MyApp.Address do
        add_attribute :street, :string, optional: true
      end

      update_entity_type MyApp.Trip do
        add_attribute :city, :string, optional: true
      end

      update_entity_type MyApp.Address do
        add_attribute :label, :string, backfill: street
      end
      """)
    end

    test "stays with a comment inside or right above the update block" do
      refute_compacts("""
      create_entity_type MyApp.Address do
        add_attribute :street, :string
      end

      # Addresses get a city.
      update_entity_type MyApp.Address do
        add_attribute :city, :string, optional: true
      end
      """)

      refute_compacts("""
      create_entity_type MyApp.Address do
        add_attribute :street, :string
      end

      update_entity_type MyApp.Address do
        # A city.
        add_attribute :city, :string, optional: true
      end
      """)
    end

    test "leaves a plain create as written" do
      refute_compacts("""
      create_entity_type MyApp.Address

      update_entity_type MyApp.Address do
        add_attribute :city, :string, optional: true
      end
      """)
    end

    test "stays with a comment below the create block's last member" do
      refute_compacts("""
      create_entity_type MyApp.Address do
        add_attribute :street, :string
        # More to come.
      end

      update_entity_type MyApp.Address do
        add_attribute :city, :string, optional: true
      end
      """)
    end

    test "stays with a comment inside an empty create block" do
      refute_compacts("""
      create_entity_type MyApp.Address do
        # More to come.
      end

      update_entity_type MyApp.Address do
        add_attribute :city, :string, optional: true
      end
      """)
    end
  end

  describe "rule 8, a create then a rename of the type" do
    test "creates the type under the new name, its blocks between them following" do
      assert_compacts(
        """
        create_entity_type MyApp.Address do
          add_attribute :street, :string
        end

        update_entity_type MyApp.Trip do
          add_attribute :city, :string, optional: true
        end

        update_entity_type MyApp.Address do
          add_unique [:street]
        end

        rename_entity_type MyApp.Address, MyApp.Place
        """,
        """
        create_entity_type MyApp.Place do
          add_attribute :street, :string
        end

        update_entity_type MyApp.Trip do
          add_attribute :city, :string, optional: true
        end

        update_entity_type MyApp.Place do
          add_unique [:street]
        end
        """,
        nil
      )
    end

    test "renames a plain create" do
      assert_compacts(
        """
        create_entity_type MyApp.Address

        rename_entity_type MyApp.Address, MyApp.Place
        """,
        """
        create_entity_type MyApp.Place
        """
      )
    end

    test "stays with a statement between them naming the type" do
      refute_compacts("""
      create_entity_type MyApp.Address

      update_entity_type MyApp.Trip do
        add_relationship :address, MyApp.Address, optional: true
      end

      rename_entity_type MyApp.Address, MyApp.Place
      """)
    end

    # MyApp.TaskItem and MyApp.Task.Item derive one table, which the delete frees before the
    # rename, so the create can't move above the delete.
    test "stays with a statement between them on a type whose table is the new name's" do
      refute_compacts("""
      create_entity_type MyApp.Temp

      delete_entity_type MyApp.Task.Item

      rename_entity_type MyApp.Temp, MyApp.TaskItem
      """)
    end

    test "stays with a block of the type naming the type itself" do
      refute_compacts("""
      create_entity_type MyApp.Address do
        add_relationship :parent, MyApp.Address, optional: true
      end

      rename_entity_type MyApp.Address, MyApp.Place
      """)
    end
  end

  describe "rule 9, a create then a delete of the type" do
    test "drops every statement on the type" do
      assert_compacts(
        """
        update_entity_type MyApp.Trip do
          add_attribute :city, :string, optional: true
        end

        create_entity_type MyApp.Address do
          add_attribute :street, :string
        end

        update_entity_type MyApp.Address do
          add_unique [:street]
        end

        delete_entity_type MyApp.Address
        """,
        """
        update_entity_type MyApp.Trip do
          add_attribute :city, :string, optional: true
        end
        """,
        nil
      )
    end

    test "drops a block spelling the type with a leading Elixir" do
      assert_compacts(
        """
        update_entity_type MyApp.Trip do
          add_attribute :city, :string, optional: true
        end

        create_entity_type MyApp.Address

        update_entity_type Elixir.MyApp.Address do
          add_attribute :street, :string
        end

        delete_entity_type MyApp.Address
        """,
        """
        update_entity_type MyApp.Trip do
          add_attribute :city, :string, optional: true
        end
        """
      )
    end

    test "keeps a block spelled with two leading Elixir segments, another module" do
      assert_compacts(
        """
        create_entity_type MyApp.Address

        update_entity_type Elixir.Elixir.MyApp.Address do
          add_attribute :street, :string
        end

        delete_entity_type MyApp.Address
        """,
        """
        update_entity_type Elixir.Elixir.MyApp.Address do
          add_attribute :street, :string
        end
        """,
        nil
      )
    end

    test "stays with another statement naming the type" do
      refute_compacts("""
      create_entity_type MyApp.Address

      set_user_entity_type MyApp.Address

      delete_entity_type MyApp.Address
      """)
    end

    test "stays when a statement on the type makes rows with create(...)" do
      refute_compacts("""
      create_entity_type MyApp.Address do
        add_relationship :owner, MyApp.User, optional: true, backfill: create(name: "x")
      end

      delete_entity_type MyApp.Address
      """)
    end

    test "stays when a statement on the type makes rows with a piped create" do
      refute_compacts("""
      create_entity_type MyApp.Address do
        add_relationship :owner, MyApp.User, optional: true, backfill: [name: "x"] |> create()
      end

      delete_entity_type MyApp.Address
      """)
    end

    test "stays when the type is renamed first" do
      refute_compacts("""
      create_entity_type MyApp.Address

      update_entity_type MyApp.Trip do
        add_relationship :address, MyApp.Address, optional: true
      end

      rename_entity_type MyApp.Address, MyApp.Place

      delete_entity_type MyApp.Place
      """)
    end
  end

  describe "rule 10, two updates of the type" do
    test "moves the second block's members to the end of the first" do
      assert_compacts(
        """
        update_entity_type MyApp.Trip do
          add_attribute :city, :string, optional: true
        end

        update_entity_type MyApp.Hotel do
          add_attribute :stars, :integer, optional: true
        end

        update_entity_type MyApp.Trip do
          add_attribute :seats, :integer, optional: true
        end
        """,
        """
        update_entity_type MyApp.Trip do
          add_attribute :city, :string, optional: true
          add_attribute :seats, :integer, optional: true
        end

        update_entity_type MyApp.Hotel do
          add_attribute :stars, :integer, optional: true
        end
        """
      )
    end

    test "stays with a statement between them reading a moved member" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :city, :string, optional: true
      end

      update_entity_type MyApp.Hotel do
        add_attribute :label, :string, optional: true, backfill: trip.seats
      end

      update_entity_type MyApp.Trip do
        delete_attribute :seats
      end
      """)
    end

    test "stays with a statement between them other than a member op naming the type" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :city, :string, optional: true
      end

      set_user_entity_type MyApp.Trip

      update_entity_type MyApp.Trip do
        add_attribute :seats, :integer, optional: true
      end
      """)
    end

    test "keeps a type change from moving past other statements, which can cut the chunks" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        update_attribute :price, type: :integer
      end

      update_entity_type MyApp.Hotel do
        rename_attribute :stars, :rating
      end

      update_entity_type MyApp.Trip do
        update_attribute :price, type: :float
      end
      """)
    end

    test "keeps a rename from moving past other statements, which joins the chunks around it" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :memo, :string, optional: true
      end

      update_entity_type MyApp.Hotel do
        update_attribute :code, type: :integer
      end

      update_entity_type MyApp.Trip do
        rename_attribute :name, :title
      end

      update_entity_type MyApp.Hotel do
        update_attribute :code, type: :string
      end
      """)
    end

    test "keeps an update from moving past other statements, which can cut the chunks" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        update_attribute :seats, type: :integer
      end

      update_entity_type MyApp.Hotel do
        rename_attribute :stars, :rating
      end

      update_entity_type MyApp.Trip do
        update_attribute :seats, optional: false
      end
      """)
    end

    test "keeps an add filling rows with its default from moving past other statements, which can cut the chunks" do
      refute_compacts("""
      update_entity_type MyApp.Trip do
        add_attribute :memo, :string, optional: true
      end

      update_entity_type MyApp.Hotel do
        rename_attribute :stars, :rating
      end

      update_entity_type MyApp.Trip do
        add_attribute :city, :string, default: "Rome"
      end

      update_entity_type MyApp.Guide do
        add_attribute :code, :string, optional: true
      end

      update_entity_type MyApp.Trip do
        update_attribute :city, optional: true
      end
      """)
    end

    test "joins three blocks in a row under a comment" do
      assert_compacts(
        """
        # Trips change.
        update_entity_type MyApp.Trip do
          add_attribute :city, :string, optional: true
        end

        update_entity_type MyApp.Trip do
          add_attribute :seats, :integer, optional: true
        end

        update_entity_type MyApp.Trip do
          add_attribute :price, :float, optional: true
        end
        """,
        """
        # Trips change.
        update_entity_type MyApp.Trip do
          add_attribute :city, :string, optional: true
          add_attribute :seats, :integer, optional: true
          add_attribute :price, :float, optional: true
        end
        """
      )
    end
  end

  describe "rule 11, two renames of the type" do
    test "merge into one" do
      assert_compacts(
        """
        rename_entity_type MyApp.Trip, MyApp.Journey

        update_entity_type MyApp.Hotel do
          add_attribute :stars, :integer, optional: true
        end

        rename_entity_type MyApp.Journey, MyApp.Voyage
        """,
        """
        rename_entity_type MyApp.Trip, MyApp.Voyage

        update_entity_type MyApp.Hotel do
          add_attribute :stars, :integer, optional: true
        end
        """
      )
    end

    test "back to the first name drop both" do
      assert_compacts(
        """
        update_entity_type MyApp.Hotel do
          add_attribute :stars, :integer, optional: true
        end

        rename_entity_type MyApp.Trip, MyApp.Journey

        rename_entity_type MyApp.Journey, MyApp.Trip
        """,
        """
        update_entity_type MyApp.Hotel do
          add_attribute :stars, :integer, optional: true
        end
        """
      )
    end

    # MyApp.TaskItem and MyApp.Task.Item derive one table, which the delete frees before the
    # second rename, so the merged rename can't move above the delete.
    test "stay with a statement between them on a type whose table is the last name's" do
      refute_compacts("""
      rename_entity_type MyApp.Source, MyApp.Temp

      delete_entity_type MyApp.Task.Item

      rename_entity_type MyApp.Temp, MyApp.TaskItem
      """)
    end

    test "stay with a block on the middle name between them" do
      refute_compacts("""
      rename_entity_type MyApp.Trip, MyApp.Journey

      update_entity_type MyApp.Journey do
        add_attribute :city, :string, optional: true
      end

      rename_entity_type MyApp.Journey, MyApp.Voyage
      """)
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
        """,
        nil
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

    test "an entity type named by a module attribute" do
      refute_compacts("""
      @target MyApp.Trip

      update_entity_type @target do
        add_attribute :city, :string
      end

      @target MyApp.Stop

      update_entity_type @target do
        delete_attribute :city
      end
      """)
    end

    test "an entity type renamed through a module attribute" do
      refute_compacts("""
      @target MyApp.Journey

      rename_entity_type MyApp.Trip, @target

      @target MyApp.Route

      rename_entity_type @target, MyApp.Voyage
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

  describe "rename_module/3" do
    test "replaces the last segment of the migration module's name, keeping comments and code" do
      source =
        normalize_newlines("""
        # The draft.
        defmodule MyApp.Migrations.Draft do
          use Hologram.Migration

          # Tasks get a title.
          update_entity_type MyApp.Task do
            add_attribute :title, :string, optional: true, backfill: &title/1
            update_attribute :note, backfill: &MyApp.Migrations.Draft.title/1
            update_attribute :summary, backfill: &MyApp.Migrations.Draft.Texts.summary/1
          end

          def title(_row), do: "untitled"
        end
        """)

      expected = String.replace(source, ".Draft", ".V20260813091522123")

      assert rename_module(source, "V20260813091522123", @formatter_opts) ==
               {:ok, expected, MyApp.Migrations.V20260813091522123}
    end

    test "renames a migration module that passes options to its use" do
      source =
        normalize_newlines("""
        defmodule MyApp.Migrations.Draft do
          use Hologram.Migration, []

          update_entity_type MyApp.Task do
            add_attribute :title, :string, optional: true
          end
        end
        """)

      expected = String.replace(source, ".Draft", ".V20260813091522123")

      assert rename_module(source, "V20260813091522123", @formatter_opts) ==
               {:ok, expected, MyApp.Migrations.V20260813091522123}
    end

    test "renames references spelled with a leading Elixir, keeping it" do
      source =
        normalize_newlines("""
        defmodule MyApp.Migrations.Draft do
          use Hologram.Migration

          update_entity_type MyApp.Task do
            update_attribute :note, backfill: &Elixir.MyApp.Migrations.Draft.title/1
            update_attribute :body, backfill: &Elixir.Elixir.MyApp.Migrations.Draft.body/1
          end

          def title(_row), do: "untitled"
        end
        """)

      expected =
        source
        |> String.replace("Draft do", "V20260813091522123 do")
        |> String.replace(
          "&Elixir.MyApp.Migrations.Draft",
          "&Elixir.MyApp.Migrations.V20260813091522123"
        )

      assert rename_module(source, "V20260813091522123", @formatter_opts) ==
               {:ok, expected, MyApp.Migrations.V20260813091522123}
    end

    test "renames remote calls, captures and delegations through an atom naming the module or a module nested in it, leaving other atoms" do
      source =
        normalize_newlines("""
        defmodule MyApp.Migrations.Draft do
          use Hologram.Migration

          update_entity_type MyApp.Task do
            update_attribute :note, backfill: fn r -> :"Elixir.MyApp.Migrations.Draft".title(r) end
            update_attribute :body, backfill: &:"Elixir.MyApp.Migrations.Draft".body/1
            update_attribute :sum, backfill: &:"Elixir.MyApp.Migrations.Draft.Texts".sum/1
            update_attribute :label, backfill: &:"Elixir.MyApp.Migrations.Drafts".label/1
            update_attribute :kind, backfill: fn _row -> :"Elixir.MyApp.Migrations.Draft" end
          end

          def title(_row), do: "untitled"

          defdelegate heading(row), to: :"Elixir.MyApp.Migrations.Draft", as: :title
          defdelegate name(row), to: :"Elixir.MyApp.Migrations.Drafts", as: :title
        end
        """)

      expected =
        source
        |> String.replace("Draft do", "V1 do")
        |> String.replace(
          ~S(to: :"Elixir.MyApp.Migrations.Draft",),
          ~S(to: :"Elixir.MyApp.Migrations.V1",)
        )
        |> String.replace(
          ~S(:"Elixir.MyApp.Migrations.Draft".),
          ~S(:"Elixir.MyApp.Migrations.V1".)
        )
        |> String.replace(
          ~S(:"Elixir.MyApp.Migrations.Draft.Texts"),
          ~S(:"Elixir.MyApp.Migrations.V1.Texts")
        )

      assert rename_module(source, "V1", @formatter_opts) ==
               {:ok, expected, MyApp.Migrations.V1}
    end

    test "renames an alias, import or require of an atom naming the module, keeping the name it binds" do
      source =
        normalize_newlines("""
        alias :"Elixir.MyApp.Migrations.Draft", as: Self

        defmodule MyApp.Migrations.Draft do
          use Hologram.Migration

          alias :"Elixir.MyApp.Migrations.Draft"
          import :"Elixir.MyApp.Migrations.Draft.Texts"
          require :"Elixir.MyApp.Migrations.Drafts"

          update_entity_type MyApp.Task do
            update_attribute :note, backfill: fn r -> Self.title(r) end
            update_attribute :body, backfill: fn r -> Draft.title(r) end
          end

          def title(_row), do: "untitled"
        end
        """)

      expected =
        source
        |> String.replace("Draft do", "V1 do")
        |> String.replace(
          ~S(alias :"Elixir.MyApp.Migrations.Draft", as: Self),
          ~S(alias :"Elixir.MyApp.Migrations.V1", as: Self)
        )
        |> String.replace(
          ~s(alias :"Elixir.MyApp.Migrations.Draft"\n),
          ~s(alias :"Elixir.MyApp.Migrations.V1", as: Draft\n)
        )
        |> String.replace(
          ~S(import :"Elixir.MyApp.Migrations.Draft.Texts"),
          ~S(import :"Elixir.MyApp.Migrations.V1.Texts")
        )

      assert rename_module(source, "V1", @formatter_opts) ==
               {:ok, expected, MyApp.Migrations.V1}
    end

    test "renames a migration module whose use spells Hologram.Migration with a leading Elixir" do
      source =
        normalize_newlines("""
        defmodule MyApp.Migrations.Draft do
          use Elixir.Hologram.Migration

          update_entity_type MyApp.Task do
            add_attribute :title, :string, optional: true
          end
        end
        """)

      expected = String.replace(source, ".Draft", ".V20260813091522123")

      assert rename_module(source, "V20260813091522123", @formatter_opts) ==
               {:ok, expected, MyApp.Migrations.V20260813091522123}
    end

    test "renames plain references in a module spelled with a leading Elixir" do
      source =
        normalize_newlines("""
        defmodule Elixir.MyApp.Migrations.Draft do
          use Hologram.Migration

          update_entity_type MyApp.Task do
            update_attribute :note, backfill: &MyApp.Migrations.Draft.title/1
          end

          def title(_row), do: "untitled"
        end
        """)

      expected = String.replace(source, ".Draft", ".V20260813091522123")

      assert rename_module(source, "V20260813091522123", @formatter_opts) ==
               {:ok, expected, MyApp.Migrations.V20260813091522123}
    end

    test "keeps the short name an alias of the module binds" do
      source =
        normalize_newlines("""
        defmodule MyApp.Migrations.Draft do
          use Hologram.Migration

          alias MyApp.Migrations.Draft
          alias MyApp.Migrations.Draft, warn: false
          alias MyApp.Migrations.Draft, as: Self
          alias MyApp.Migrations.Draft.Texts

          update_entity_type MyApp.Task do
            update_attribute :note, backfill: &Draft.title/1
            update_attribute :body, backfill: &Self.title/1
            update_attribute :summary, backfill: &Texts.summary/1
          end

          def title(_row), do: "untitled"
        end
        """)

      expected =
        source
        |> String.replace(".Draft", ".V20260813091522123")
        |> String.replace(
          "V20260813091522123\n",
          "V20260813091522123, as: Draft\n",
          global: false
        )
        |> String.replace("warn: false\n", "as: Draft, warn: false\n")

      assert rename_module(source, "V20260813091522123", @formatter_opts) ==
               {:ok, expected, MyApp.Migrations.V20260813091522123}
    end

    test "keeps the short names a grouped alias of the module or a module nested in it binds, and renames grouped imports and requires" do
      source =
        normalize_newlines("""
        defmodule MyApp.Migrations.Draft do
          use Hologram.Migration

          alias MyApp.Migrations.{Draft, Draft.Texts, Other}
          alias MyApp.{Migrations.Draft}, warn: false
          alias MyApp.Migrations.Draft.{Labels}
          alias MyApp.Migrations.{Other.Draft, Draft}

          alias MyApp.Migrations.{
            Draft,
            Other
            # The end of the group.
          }

          alias MyApp.Migrations.{
            # The helpers.
            Helpers,
            # The draft itself.
            Draft
          }

          import MyApp.Migrations.{Draft.Formats, Other}
          require MyApp.Migrations.{Draft.Checks}

          update_entity_type MyApp.Task do
            update_attribute :note, backfill: &Draft.title/1
            update_attribute :summary, backfill: &Texts.summary/1
            update_attribute :body, backfill: &Other.body/1
            update_attribute :label, backfill: &Labels.label/1
          end

          def title(_row), do: "untitled"
        end
        """)

      expected =
        normalize_newlines("""
        defmodule MyApp.Migrations.V20260813091522123 do
          use Hologram.Migration

          alias MyApp.Migrations.V20260813091522123, as: Draft
          alias MyApp.Migrations.V20260813091522123.Texts
          alias MyApp.Migrations.{Other}
          alias MyApp.Migrations.V20260813091522123, as: Draft, warn: false
          alias MyApp.Migrations.V20260813091522123.{Labels}
          alias MyApp.Migrations.{Other.Draft}
          alias MyApp.Migrations.V20260813091522123, as: Draft

          alias MyApp.Migrations.V20260813091522123, as: Draft

          alias MyApp.Migrations.{
            Other
            # The end of the group.
          }

          alias MyApp.Migrations.{
            # The helpers.
            Helpers
          }

          # The draft itself.
          alias MyApp.Migrations.V20260813091522123, as: Draft

          import MyApp.Migrations.V20260813091522123.Formats
          import MyApp.Migrations.{Other}
          require MyApp.Migrations.V20260813091522123.Checks

          update_entity_type MyApp.Task do
            update_attribute :note, backfill: &Draft.title/1
            update_attribute :summary, backfill: &Texts.summary/1
            update_attribute :body, backfill: &Other.body/1
            update_attribute :label, backfill: &Labels.label/1
          end

          def title(_row), do: "untitled"
        end
        """)

      assert rename_module(source, "V20260813091522123", @formatter_opts) ==
               {:ok, expected, MyApp.Migrations.V20260813091522123}
    end

    test "keeps the short name an alias of __MODULE__ binds" do
      source =
        normalize_newlines("""
        defmodule MyApp.Migrations.Draft do
          use Hologram.Migration

          alias __MODULE__
          alias __MODULE__, as: Self

          update_entity_type MyApp.Task do
            update_attribute :note, backfill: &Draft.title/1
            update_attribute :body, backfill: &Self.title/1
          end

          def title(_row), do: "untitled"

          def body(row) do
            alias __MODULE__
            Draft.title(row)
          end

          # Where __MODULE__ names the nested module.
          defmodule Texts do
            alias __MODULE__
          end
        end
        """)

      expected =
        source
        |> String.replace(".Draft do", ".V20260813091522123 do")
        |> String.replace("alias __MODULE__\n", "alias __MODULE__, as: Draft\n", global: false)
        |> String.replace(
          "  alias __MODULE__\n    Draft",
          "  alias __MODULE__, as: Draft\n    Draft"
        )

      assert rename_module(source, "V20260813091522123", @formatter_opts) ==
               {:ok, expected, MyApp.Migrations.V20260813091522123}
    end

    # The draft module is gone once the draft is finalized, so an alias left naming it would leave
    # the backfill calling a module that no longer exists.
    test "renames an alias of the module above it, keeping the short name it binds" do
      source =
        normalize_newlines("""
        alias MyApp.Migrations.Draft, as: Self
        alias MyApp.Migrations.Draft

        defmodule MyApp.Migrations.Draft do
          use Hologram.Migration

          update_entity_type MyApp.Task do
            update_attribute :note, backfill: &Self.title/1
            update_attribute :body, backfill: &Draft.title/1
          end

          def title(_row), do: "untitled"
        end
        """)

      expected =
        source
        |> String.replace(".Draft", ".V20260813091522123")
        |> String.replace(
          "V20260813091522123\n\n",
          "V20260813091522123, as: Draft\n\n",
          global: false
        )

      assert rename_module(source, "V20260813091522123", @formatter_opts) ==
               {:ok, expected, MyApp.Migrations.V20260813091522123}
    end

    test "returns :error when the text holds no migration module" do
      source = "defmodule MyApp.Migrations.Draft do\nend\n"

      assert rename_module(source, "V20260813091522123", @formatter_opts) == :error
    end
  end
end
