defmodule Hologram.Test.MigrationCase do
  @moduledoc """
  Case template for testing what a migration does to rows, with no database. For a migration that
  splits the title of a trip into an area and a name:

      update_entity_type MyApp.Trip do
        add_attribute :area, :string, min_length: 0, backfill: coalesce(at(split(title, ": "), 0), "")
        add_attribute :name, :string, min_length: 0, backfill: coalesce(at(split(title, ": "), 1), "")
        delete_attribute :title, old_clients_get: area <> ": " <> name
      end

  the test file could read:

      defmodule MyApp.Migrations.V20260813091500945Test do
        use Hologram.Test.MigrationCase, migration: MyApp.Migrations.V20260813091500945

        test "area and name are the parts of the title around the colon" do
          assert up(MyApp.Trip, %{title: "EU: Paris", note: "x"}) ==
                   %{area: "EU", name: "Paris", note: "x"}
        end

        test "old tabs get the title made of area and name" do
          assert down(MyApp.Trip, %{area: "EU", name: "Paris"}) == %{title: "EU: Paris"}
        end

        test "the title comes back the same" do
          row = %{area: "EU", name: "Paris"}

          assert up(MyApp.Trip, down(MyApp.Trip, row)) == row
        end
      end

  It imports `up/2` and `down/2`, which are macros, so they're called in test bodies and functions
  rather than captured with `&`. It takes the options of `ExUnit.Case`, with `async: true` by
  default. The `:migration` option names the migration module the tests are about.

  `up/2` gives what the migration does to a row: its renames, adds, deletes, type changes, enum
  changes and backfills. `down/2` gives what a tab built right before the migration gets for a row
  the migration left, the way the server gives it to such a tab: under the old names, with old enum
  labels, casts back and what `old_clients_get:` says. Both work the rows out in Elixir. The tests
  read no table and can run at the same time.

  ## Rows

  A row is a plain map of its fields by atom, with values as the app sees them: enum values as
  atoms, ids and uuids as strings, `Date`, `DateTime` and `Time` structs. Give only the fields a case
  needs. The output holds the fields given, renamed and cast, plus the ones the migration adds, and
  loses the ones it deletes. One system field can change: a row a `create(...)` backfill links to
  the row it makes, and that gives `:server_updated_at`, gets the time of the link there, which is
  new on every run, so leave the field out of such a row when comparing it whole.

  A to-one is given as its reference, `<name>_id`, or as the related row under `<name>`: a map, or
  nil. A to-many is a list of rows under its name. The rows of another type whose to-one points at
  the row, which a fn reads with `Type |> filter(ref_id == ^id)`, go in a list under `{Type, :ref}`.
  Rows nested this way go through the migration too, so a nested row is given as the model has
  its type at the same point. A row in a `{Type, :ref}` list that gives the row under `:ref` gives
  the row holding the list again: in `up/2` its fields merge into that row and come out there. One
  that disagrees with that row, or gives rows of its own, raises `Hologram.MisuseError`.

  In `up/2`, a row given without an `:id`, and a row a `create(...)` backfill makes, gets one the
  test never sees, so references and lists of rows pointing at it work. The output leaves those ids
  out, and gives a to-one whose row has no `:id` given as the nested row alone.

  ## Errors

  Both functions raise `Hologram.MisuseError` for a row the test gets wrong: one that isn't a map, a
  type the model doesn't have at that point, a field the type doesn't have there (`:id` and the
  system fields are always allowed), a value of the wrong kind for a to-one or a to-many, a nested
  row whose id or reference the row holding it contradicts, and a field a backfill or an
  `old_clients_get:` reads that the row doesn't give, so a row written for the wrong side of the
  migration fails at once. The one exception is a type the migration deletes with
  `old_clients_get: []`: `down/2` gives `:withheld` for its rows, spelled as the model has it right
  before the migration, without checking their fields. A delete without it has old tabs reload, so
  `down/2` raises, as below.

  Both raise `Hologram.CompileError` for any file the migrator refuses whatever the rows hold, such
  as a constant backfill or default that doesn't suit the member's type or rules, an
  `old_clients_get:` constant of the wrong type, a backfill on an op that also changes the member's
  type, or a backfill using an enum value the same file adds.

  `up/2` raises `ArgumentError` for a migration whose rows it can't work out, such as an op that
  reads a field only the migrator gives a row a `create(...)` backfill makes.

  `up/2` raises `RuntimeError` where the migration itself would fail on the row: a required member
  left nil, a filled value breaking the attribute's rules or too long for its unique indexes, a
  value the type change can't convert, or an enum value deleted while the row holds it. Unique keys
  across rows, and references to rows no table holds, aren't checked.

  A fn backfill or `old_clients_get:` that raises lets the exception through, and one that gives a
  value of the wrong type raises. `down/2` runs no `old_clients_get:` fn for a row holding an enum
  value old tabs don't know, which it withholds first. A row withheld because an `old_clients_get:`
  fn gives no value the old type allows has every other fn of the row run.

  `down/2` raises `RuntimeError` when the migration changes something in a way old tabs can't be
  served through, so the server tells them to reload. The message names the line of the first op
  that does it.

  Every migration up to the one tested has to be resolved: a draft among them raises
  `Hologram.MisuseError`.

  ## Round trips

  A round trip is the two functions composed, in either direction:

      row = %{area: "EU", name: "Paris"}

      assert up(MyApp.Trip, down(MyApp.Trip, row)) == row

  `up/2` gives every field the migration adds, so a row compared this way has to hold the fields
  added with a constant or a default too. Each function raises `Hologram.MisuseError` when given
  `:deleted` or `:withheld` in place of a row, so a composed call that loses the row fails with a
  clear message.

  ## The generated test file

  `mix holo.gen.migration` writes a starting test file with each migration, at
  `test/migrations/<version>_test.exs` in the app's directory: the `use` line and a comment showing
  `up/2`, `down/2` and, for migrations that keep everything, a round trip, with no tests yet. Deleting an unmerged migration to generate
  it again means deleting its test file too, or the old one stays behind naming a module that's
  gone.
  """

  use ExUnit.CaseTemplate

  alias Hologram.Migration.Loader
  alias Hologram.Migration.Rows
  alias Hologram.Sync.Lens

  @type context :: %{
          lens: {:ok, Lens.t()} | {:unservable, pos_integer},
          rows: Rows.context()
        }

  defmacro __using__(opts) do
    migration = fetch_migration!(opts, __CALLER__)
    parent = ExUnit.CaseTemplate.__proxy__(__MODULE__, Keyword.put_new(opts, :async, true))

    quote do
      unquote(parent)

      import Hologram.Test.MigrationCase, only: [down: 2, up: 2]

      @doc false
      @spec __hologram_migration_case__() :: module
      def __hologram_migration_case__, do: unquote(migration)
    end
  end

  @doc """
  Returns the given row of the given entity type as the migration leaves it, or `:deleted` when the
  migration deletes the type. The type and the row are spelled as the model has them right before
  the migration: under its names, as the migration file spells them.

  See the module docs for the shape of a row and what raises.
  """
  defmacro up(entity_type, row) do
    module = __MODULE__

    quote do
      unquote(module).up_migration(
        __hologram_migration_case__(),
        unquote(entity_type),
        unquote(row)
      )
    end
  end

  @doc """
  Returns what a tab built right before the migration gets for the given row of the given entity
  type, under the names the tab knows, or `:withheld` when such a tab isn't given the row. The type
  and the row are spelled as the model has them right after the migration, except a type the
  migration deletes with `old_clients_get: []`, spelled as before it, whose rows are withheld with
  their fields unchecked.

  See the module docs for the shape of a row and what raises.
  """
  defmacro down(entity_type, row) do
    module = __MODULE__

    quote do
      unquote(module).down_migration(
        __hologram_migration_case__(),
        unquote(entity_type),
        unquote(row)
      )
    end
  end

  @doc false
  @spec up_migration(module, module, Rows.row()) :: Rows.row() | :deleted
  def up_migration(migration, entity_type, row) do
    migration
    |> context()
    |> up(entity_type, row)
  end

  @doc false
  @spec down_migration(module, module, Rows.row()) :: Rows.row() | :withheld
  def down_migration(migration, entity_type, row) do
    migration
    |> context()
    |> down(entity_type, row)
  end

  @doc false
  # Returns the context of the given migration among the migrations the given function lists, kept
  # once worked out, so the tests of a migration fold the history once per VM.
  @spec context(module, (-> list(%{atom => any}))) :: context
  def context(migration, list_migrations \\ &Loader.list!/0) do
    key = {__MODULE__, migration}

    case :persistent_term.get(key, nil) do
      nil ->
        context = build_context(list_migrations.(), migration.__hologram_migration__().version)
        :persistent_term.put(key, context)
        context

      context ->
        context
    end
  end

  @doc false
  # Returns the context of the migration of the given version among the given migrations.
  @spec build_context(list(%{atom => any}), String.t()) :: context
  def build_context(migrations, version) do
    rows = Rows.context(migrations, version)
    %{ops: ops} = Enum.find(migrations, &(&1.version == version))

    %{lens: lens(rows.model, ops), rows: rows}
  end

  @doc false
  @spec up(context, module, Rows.row()) :: Rows.row() | :deleted
  def up(_context, _entity_type, marker) when marker in [:deleted, :withheld] do
    refuse_marker!(:up, marker)
  end

  def up(context, entity_type, row), do: Rows.migrate(context.rows, entity_type, row)

  @doc false
  @spec down(context, module, Rows.row()) :: Rows.row() | :withheld
  def down(_context, _entity_type, marker) when marker in [:deleted, :withheld] do
    refuse_marker!(:down, marker)
  end

  def down(%{lens: {:unservable, line}}, _entity_type, _row) do
    raise "old tabs are told to reload after this migration, so they get no rows: the op " <>
            "at line #{line} changes what they read in a way they can't be served through"
  end

  def down(%{lens: {:ok, lens}, rows: rows}, entity_type, row) do
    case Lens.old_row(lens, entity_type, row, rows.post_model) do
      {:ok, old_row} -> old_row
      :withheld -> :withheld
    end
  end

  @spec refuse_marker!(:down | :up, :deleted | :withheld) :: no_return
  defp refuse_marker!(function, marker) do
    given_by =
      case marker do
        :deleted -> "up/2 gives it when the migration deletes the row's entity type"
        :withheld -> "down/2 gives it when old tabs aren't given the row"
      end

    raise Hologram.MisuseError,
          "#{function}/2 was given #{inspect(marker)} in place of a row - #{given_by}"
  end

  defp fetch_migration!(opts, caller) do
    case Keyword.fetch(opts, :migration) do
      {:ok, migration} ->
        migration
        |> Macro.expand(caller)
        |> validate_migration!()

      :error ->
        raise Hologram.MisuseError,
          message:
            "use Hologram.Test.MigrationCase needs the migration module the tests are about, " <>
              "like: use Hologram.Test.MigrationCase, migration: MyApp.Migrations.V20260813091500945"
    end
  end

  defp validate_migration!(migration) do
    if is_atom(migration) and Code.ensure_compiled(migration) == {:module, migration} and
         function_exported?(migration, :__hologram_migration__, 0) do
      migration
    else
      raise Hologram.MisuseError,
        message:
          "the :migration option of use Hologram.Test.MigrationCase has to name a migration " <>
            "module, got: #{Macro.to_string(migration)}"
    end
  end

  # The lens a tab built right before the migration is served through, or the line of the first op
  # after which no lens serves it.
  defp lens(pre_model, ops) do
    case Lens.build(pre_model, ops) do
      {:ok, lens} ->
        {:ok, lens}

      :unservable ->
        count =
          Enum.find(1..length(ops), &(Lens.build(pre_model, Enum.take(ops, &1)) == :unservable))

        {:unservable, Enum.at(ops, count - 1).line}
    end
  end
end
