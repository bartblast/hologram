defmodule Hologram.Test.MigrationCaseTest do
  use Hologram.Test.BasicCase, async: true

  alias Hologram.Migration.Loader
  alias Hologram.Test.MigrationCase

  @base_version "20260813091500000"
  @version "20260813091600000"

  @base """
  create_entity_type MyApp.Trip do
    add_attribute :note, :string, optional: true
    add_attribute :title, :string
  end
  """

  @split """
  update_entity_type MyApp.Trip do
    add_attribute :area, :string, min_length: 0, backfill: coalesce(at(split(title, ": "), 0), "")
    add_attribute :name, :string, min_length: 0, backfill: coalesce(at(split(title, ": "), 1), "")
    delete_attribute :title, old_clients_get: area <> ": " <> name
  end
  """

  # The migrations of a history of the base migration and one of the given body.
  defp migrations(body) do
    Loader.from_modules!([
      compile_migration(@base_version, @base),
      compile_migration(@version, body)
    ])
  end

  defp context(body) do
    body
    |> migrations()
    |> MigrationCase.build_context(@version)
  end

  test "up gives the row as the migration leaves it" do
    context = context(@split)

    assert MigrationCase.up(context, MyApp.Trip, %{title: "EU: Paris", note: "x"}) ==
             %{area: "EU", name: "Paris", note: "x"}
  end

  # The moduledoc's example file, of the same migration.
  test "the module docs' example passes" do
    context = context(@split)
    row = %{area: "EU", name: "Paris"}

    assert MigrationCase.up(context, MyApp.Trip, %{title: "EU: Paris", note: "x"}) ==
             %{area: "EU", name: "Paris", note: "x"}

    assert MigrationCase.down(context, MyApp.Trip, row) == %{title: "EU: Paris"}

    assert MigrationCase.up(context, MyApp.Trip, MigrationCase.down(context, MyApp.Trip, row)) ==
             row
  end

  test "up gives :deleted for a row of a type the migration deletes" do
    context = context("delete_entity_type MyApp.Trip")

    assert MigrationCase.up(context, MyApp.Trip, %{note: "x"}) == :deleted
  end

  test "down gives what a tab built before the migration gets for the row" do
    context = context(@split)

    assert MigrationCase.down(context, MyApp.Trip, %{area: "EU", name: "Paris"}) ==
             %{title: "EU: Paris"}
  end

  test "down gives :withheld for a row old tabs aren't given" do
    context =
      context("""
      create_entity_type MyApp.Stop do
        add_attribute :city, :string
      end
      """)

    assert MigrationCase.down(context, MyApp.Stop, %{city: "Lyon"}) == :withheld
  end

  test "a round trip composed of the two gives the row back" do
    context = context(@split)
    row = %{area: "EU", name: "Paris"}

    assert MigrationCase.up(context, MyApp.Trip, MigrationCase.down(context, MyApp.Trip, row)) ==
             row
  end

  test "a round trip composed of the two shows what a lossy separator loses" do
    context = context(@split)
    row = %{area: "EU: West", name: "Paris"}

    assert MigrationCase.up(context, MyApp.Trip, MigrationCase.down(context, MyApp.Trip, row)) ==
             %{area: "EU", name: "West"}
  end

  test "up given :withheld or :deleted in place of a row raises" do
    context = context(@split)

    assert_raise Hologram.MisuseError,
                 "up/2 was given :withheld in place of a row - down/2 gives it when old tabs " <>
                   "aren't given the row",
                 fn -> MigrationCase.up(context, MyApp.Trip, :withheld) end

    assert_raise Hologram.MisuseError, ~r/^up\/2 was given :deleted in place of a row/, fn ->
      MigrationCase.up(context, MyApp.Trip, :deleted)
    end
  end

  test "down given :deleted or :withheld in place of a row raises" do
    context = context(@split)

    assert_raise Hologram.MisuseError,
                 "down/2 was given :deleted in place of a row - up/2 gives it when the " <>
                   "migration deletes the row's entity type",
                 fn -> MigrationCase.down(context, MyApp.Trip, :deleted) end

    assert_raise Hologram.MisuseError, ~r/^down\/2 was given :withheld in place of a row/, fn ->
      MigrationCase.down(context, MyApp.Trip, :withheld)
    end
  end

  test "down raises for a migration old tabs can't be served through, naming its op's line" do
    context =
      context("""
      update_entity_type MyApp.Trip do
        add_attribute :rank, :integer, optional: true
        delete_attribute :title
      end
      """)

    assert_raise RuntimeError, ~r/^old tabs are told to reload .* the op at line 6 changes/, fn ->
      MigrationCase.down(context, MyApp.Trip, %{note: "x"})
    end

    assert MigrationCase.up(context, MyApp.Trip, %{title: "Paris"}) == %{rank: nil}
  end

  test "the context is worked out once per migration" do
    migrations = migrations(@split)
    migration = List.last(migrations).module

    list_migrations = fn ->
      send(self(), :listed)
      migrations
    end

    context = MigrationCase.context(migration, list_migrations)

    assert MigrationCase.context(migration, list_migrations) == context
    assert_received :listed
    refute_received :listed
  end

  test "a draft at or before the migration raises" do
    draft = """
    update_entity_type MyApp.Trip do
      resolve! :attributes, deleted: [:title], added: [:name]
    end
    """

    assert_raise Hologram.MisuseError, ~r/migration #{@version} is a draft/, fn ->
      context(draft)
    end

    migrations =
      Loader.from_modules!([
        compile_migration(@base_version, @base),
        compile_migration(@version, draft),
        compile_migration("20260813091700000", "delete_entity_type MyApp.Trip")
      ])

    assert_raise Hologram.MisuseError, ~r/migration #{@version} is a draft/, fn ->
      MigrationCase.build_context(migrations, "20260813091700000")
    end
  end

  # The modules are compiled from strings, as a nested module would inherit this module's aliases.
  test "the use line imports up and down, which test the given migration" do
    migrations = migrations(@split)
    migration = List.last(migrations).module

    # Kept for the module's calls, since the migrations it lists are the app's, which here are none.
    MigrationCase.context(migration, fn -> migrations end)

    {{:module, module, _binary, _result}, _bindings} =
      Code.eval_string("""
      defmodule Hologram.Test.Fixtures.Test.MigrationCase.Calls do
        use Hologram.Test.MigrationCase, migration: #{inspect(migration)}, register: false

        def up_row, do: up(MyApp.Trip, %{title: "EU: Paris"})

        def down_row, do: down(MyApp.Trip, %{area: "EU", name: "Paris"})
      end
      """)

    assert module.up_row() == %{area: "EU", name: "Paris"}
    assert module.down_row() == %{title: "EU: Paris"}
  end

  test "a test module with no tests compiles without warnings" do
    migration = compile_migration(@base_version, @base)

    code = """
    defmodule Hologram.Test.Fixtures.Test.MigrationCase.Empty do
      use Hologram.Test.MigrationCase, migration: #{inspect(migration)}, register: false
    end
    """

    assert {_result, []} = Code.with_diagnostics(fn -> Code.eval_string(code) end)
  end

  test "the use line without :migration raises" do
    assert_raise Hologram.MisuseError, ~r/needs the migration module the tests are about/, fn ->
      Code.eval_string("""
      defmodule Hologram.Test.Fixtures.Test.MigrationCase.NoMigration do
        use Hologram.Test.MigrationCase, register: false
      end
      """)
    end
  end

  test "the use line naming a module that isn't a migration raises" do
    assert_raise Hologram.MisuseError, ~r/has to name a migration module, got: String/, fn ->
      Code.eval_string("""
      defmodule Hologram.Test.Fixtures.Test.MigrationCase.NotMigration do
        use Hologram.Test.MigrationCase, migration: String, register: false
      end
      """)
    end
  end
end
