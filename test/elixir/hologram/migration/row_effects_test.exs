defmodule Hologram.Migration.RowEffectsTest do
  use Hologram.Test.BasicCase, async: true

  alias Hologram.Entity.Model
  alias Hologram.Migration.RowEffects
  alias Hologram.Migration.Rows

  @base_version "20261208090000000"

  @base """
  create_entity_type MyApp.Address do
    add_attribute :code, :string
    add_attribute :note, :string, optional: true
    add_attribute :street, :string
  end
  """

  @row %{id: "address", code: "007", note: nil, street: "Main"}

  defp ops(version, body), do: compile_migration(version, body).__hologram_migration__().ops

  defp base_ops, do: ops(@base_version, @base)

  defp run_versions(runs) do
    runs
    |> Enum.with_index(1)
    |> Enum.map(fn {body, index} -> {"2026120809000000#{index}", body} end)
  end

  # Whether dev, applying the runs one at a time, leaves the rows that predate them as production,
  # applying them as one file, does.
  defp same?(runs) do
    model = Model.fold(Model.empty(), base_ops())

    run_ops =
      runs
      |> run_versions()
      |> Enum.map(fn {version, body} -> ops(version, body) end)

    dev = RowEffects.of(run_ops, model)
    production = RowEffects.of([Enum.concat(run_ops)], model)

    RowEffects.same?(dev, production)
  end

  # The same asked of `Hologram.Migration.Rows` for the given row, the runs as migrations of their
  # own against the runs as one migration, so the two models can't drift apart where both apply.
  # A row the runs refuse means dev's table held no such row, which then can't differ.
  defp rows_same?(runs, row) do
    base = %{version: @base_version, ops: base_ops()}

    split =
      runs
      |> run_versions()
      |> Enum.map(fn {version, body} -> %{version: version, ops: ops(version, body)} end)

    whole = %{version: hd(split).version, ops: Enum.flat_map(split, & &1.ops)}

    case {migrate_row([base | split], row), migrate_row([base, whole], row)} do
      {:refused, _whole} -> true
      {_split, :refused} -> false
      {split_row, whole_row} -> split_row == whole_row
    end
  end

  defp migrate_row([_base | migrations] = all, row) do
    Enum.reduce(migrations, row, fn migration, row ->
      all
      |> Rows.context(migration.version)
      |> Rows.migrate(MyApp.Address, row)
    end)
  rescue
    RuntimeError -> :refused
  end

  defp assert_same(runs, row \\ @row) do
    assert same?(runs)
    assert rows_same?(runs, row)
  end

  defp assert_differ(runs, row \\ @row) do
    refute same?(runs)
    refute rows_same?(runs, row)
  end

  describe "of/2 and same?/2, for column ops" do
    test "a default changed after the run that filled a required add differs" do
      assert_differ([
        ~s(update_entity_type MyApp.Address do
             add_attribute :city, :string, default: "Rome"
           end),
        ~s(update_entity_type MyApp.Address do
             update_attribute :city, default: "Paris"
           end)
      ])
    end

    test "two adds in two runs are the same" do
      assert_same([
        ~s(update_entity_type MyApp.Address do
             add_attribute :city, :string, default: "Rome"
           end),
        ~s(update_entity_type MyApp.Address do
             add_attribute :zip, :string, default: "00100"
           end)
      ])
    end

    test "an optional add made required in the next run is the same" do
      assert_same([
        ~s(update_entity_type MyApp.Address do
             add_attribute :city, :string, optional: true, default: "Rome"
           end),
        ~s(update_entity_type MyApp.Address do
             update_attribute :city, optional: false
           end)
      ])
    end

    test "a required add made optional in the next run differs" do
      assert_differ([
        ~s(update_entity_type MyApp.Address do
             add_attribute :city, :string, default: "Rome"
           end),
        ~s(update_entity_type MyApp.Address do
             update_attribute :city, optional: true
           end)
      ])
    end

    test "an add retyped in the next run is the same" do
      assert_same([
        ~s(update_entity_type MyApp.Address do
             add_attribute :level, :string, default: "12"
           end),
        ~s(update_entity_type MyApp.Address do
             update_attribute :level, type: :integer, default: 12
           end)
      ])
    end

    test "a cast and its way back in two runs differ" do
      assert_differ([
        ~s(update_entity_type MyApp.Address do
             update_attribute :code, type: :integer
           end),
        ~s(update_entity_type MyApp.Address do
             update_attribute :code, type: :string
           end)
      ])
    end

    test "a default of an optional add changed in the next run is the same" do
      assert_same([
        ~s(update_entity_type MyApp.Address do
             add_attribute :city, :string, optional: true, default: "Rome"
           end),
        ~s(update_entity_type MyApp.Address do
             update_attribute :city, default: "Paris"
           end)
      ])
    end

    test "a tightening only production refuses differs" do
      assert_differ([
        ~s(update_entity_type MyApp.Address do
             update_attribute :note, optional: false, default: "none"
           end),
        ~s(update_entity_type MyApp.Address do
             update_attribute :note, default: nil
           end)
      ])
    end

    test "a tightening dev got past matches the file's filled one" do
      assert_same(
        [
          ~s(update_entity_type MyApp.Address do
               update_attribute :note, optional: false
             end),
          ~s(update_entity_type MyApp.Address do
               update_attribute :note, default: "none"
             end)
        ],
        %{@row | note: "x"}
      )
    end

    test "a tightening dev got past compares the rest of its table" do
      assert_differ(
        [
          ~s(update_entity_type MyApp.Address do
               update_attribute :note, optional: false
               add_attribute :city, :string, default: "Rome"
             end),
          ~s(update_entity_type MyApp.Address do
               update_attribute :city, default: "Paris"
             end)
        ],
        %{@row | note: "x"}
      )
    end

    test "a tightening of a column deleted in the next run is the same" do
      assert_same(
        [
          ~s(update_entity_type MyApp.Address do
               update_attribute :note, optional: false
             end),
          ~s(update_entity_type MyApp.Address do
               delete_attribute :note
             end)
        ],
        %{@row | note: "x"}
      )
    end

    test "a retype then a tightening dev got past is the same" do
      assert_same(
        [
          ~s(update_entity_type MyApp.Address do
               update_attribute :note, type: :integer
             end),
          ~s(update_entity_type MyApp.Address do
               update_attribute :note, optional: false
             end)
        ],
        %{@row | note: "12"}
      )
    end

    test "a tightening of a column nil in every row skips its table" do
      assert_same([
        ~s(update_entity_type MyApp.Address do
             add_attribute :city, :string, optional: true
             add_attribute :zip, :string, default: "A"
           end),
        ~s(update_entity_type MyApp.Address do
             update_attribute :city, optional: false
             update_attribute :zip, default: "B"
           end)
      ])
    end

    test "a refused column deleted in a later run still skips its table" do
      assert_same([
        ~s(update_entity_type MyApp.Address do
             add_attribute :city, :string, optional: true
             add_attribute :zip, :string, default: "A"
           end),
        ~s(update_entity_type MyApp.Address do
             update_attribute :city, optional: false
           end),
        ~s(update_entity_type MyApp.Address do
             delete_attribute :city
             update_attribute :zip, default: "B"
           end)
      ])
    end

    test "a create backfill makes its source table's columns opaque" do
      refute same?([
               ~s{create_entity_type MyApp.Place do
                    add_attribute :name, :string
                  end

                  update_entity_type MyApp.Address do
                    add_relationship :place, MyApp.Place,
                      optional: true,
                      backfill: create(name: street)

                    add_attribute :city, :string, default: "Rome"
                  end},
               ~s(update_entity_type MyApp.Address do
                    update_relationship :place, optional: false
                    update_attribute :city, default: "Paris"
                  end)
             ])
    end
  end
end
