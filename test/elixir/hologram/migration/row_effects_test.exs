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

  defp base_ops(base \\ @base), do: ops(@base_version, base)

  defp run_versions(runs) do
    runs
    |> Enum.with_index(1)
    |> Enum.map(fn {body, index} -> {"2026120809000000#{index}", body} end)
  end

  # Whether dev, applying the runs one at a time, leaves the rows that predate them as production,
  # applying them as one file, does.
  defp same?(runs) do
    {dev, production} = effects(runs)

    RowEffects.same?(dev, production)
  end

  defp effects(runs, base \\ @base) do
    model = Model.fold(Model.empty(), base_ops(base))

    run_ops =
      runs
      |> run_versions()
      |> Enum.map(fn {version, body} -> ops(version, body) end)

    {RowEffects.of(run_ops, model), RowEffects.of([Enum.concat(run_ops)], model)}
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

    test "a create backfill reads its source table's values" do
      {dev, production} =
        effects([
          ~s{create_entity_type MyApp.Place do
               add_attribute :name, :string
             end

             update_entity_type MyApp.Address do
               add_attribute :city, :string, default: "Rome"
             end},
          ~s{update_entity_type MyApp.Address do
               update_attribute :city, default: "Paris"
               add_relationship :place, MyApp.Place, optional: true, backfill: create(name: city)
             end}
        ])

      assert [%{column: "city"}, %{column: "place_id", dev: {:opaque, _op, _inputs}}] =
               RowEffects.differences(dev, production)
    end
  end

  describe "of/2 and same?/2, for tables and renames" do
    test "an attribute renamed between runs is the same" do
      assert_same([
        ~s(update_entity_type MyApp.Address do
             add_attribute :city, :string, default: "Rome"
           end),
        ~s(update_entity_type MyApp.Address do
             rename_attribute :city, :town
           end)
      ])
    end

    test "a default changed after a run that renamed an attribute differs" do
      assert_differ(
        [
          ~s(update_entity_type MyApp.Address do
               rename_attribute :note, :remark
               add_attribute :city, :string, default: "Rome"
             end),
          ~s(update_entity_type MyApp.Address do
               update_attribute :city, default: "Paris"
             end)
        ],
        %{@row | note: "x"}
      )
    end

    test "an entity type renamed between runs is the same" do
      assert same?([
               ~s(update_entity_type MyApp.Address do
                    add_attribute :city, :string, default: "Rome"
                  end),
               ~s(rename_entity_type MyApp.Address, MyApp.Location)
             ])
    end

    test "a default changed after a run that renamed an entity type differs" do
      refute same?([
               ~s(rename_entity_type MyApp.Address, MyApp.Location

                  update_entity_type MyApp.Location do
                    add_attribute :city, :string, default: "Rome"
                  end),
               ~s(update_entity_type MyApp.Location do
                    update_attribute :city, default: "Paris"
                  end)
             ])
    end

    test "an attribute deleted then added again in the next run is the same" do
      assert_same([
        ~s(update_entity_type MyApp.Address do
             delete_attribute :street
           end),
        ~s(update_entity_type MyApp.Address do
             add_attribute :street, :string, default: "none"
           end)
      ])
    end

    test "an entity type deleted between runs is the same" do
      assert same?([
               ~s(update_entity_type MyApp.Address do
                    add_attribute :city, :string, default: "Rome"
                  end),
               ~s(delete_entity_type MyApp.Address)
             ])
    end

    test "an entity type the draft creates is left out" do
      assert same?([
               ~s(create_entity_type MyApp.Place do
                    add_attribute :name, :string
                    add_attribute :kind, :string, default: "city"
                  end),
               ~s(update_entity_type MyApp.Place do
                    update_attribute :kind, default: "town"
                  end)
             ])
    end

    test "an opaque op the same in both renders is the same" do
      assert same?([
               ~s(update_entity_type MyApp.Address do
                    add_attribute :city, :string, default: "Rome"
                  end),
               ~s(update_entity_type MyApp.Address do
                    add_attribute :label, :string, backfill: street <> " " <> city
                  end)
             ])
    end

    test "an opaque op numbered otherwise in the two renders is the same" do
      assert same?([
               ~s(update_entity_type MyApp.Address do
                    update_attribute :note, optional: false, default: "none"
                    add_attribute :city, :string, optional: true
                  end),
               ~s(update_entity_type MyApp.Address do
                    update_attribute :city, optional: false, backfill: street
                  end)
             ])
    end

    test "an Elixir fn fill compiled in two migration modules is the same" do
      model = Model.fold(Model.empty(), base_ops())

      body = """
      def shout(text), do: String.upcase(text)

      update_entity_type MyApp.Address do
        add_attribute :label, :string, backfill: fn street -> shout(street) end
      end
      """

      draft = RowEffects.of([ops("20261208090000001", body)], model)
      finalized = RowEffects.of([ops("20261208090000002", body)], model)

      assert RowEffects.same?(draft, finalized)
    end

    test "a column production refuses stays refused through an op writing its whole table" do
      {_dev, production} =
        effects([
          ~s(update_entity_type MyApp.Address do
               add_attribute :phase, :enum, values: [:draft], default: :draft
               add_attribute :city, :string, default: "Rome"
             end),
          ~s(update_entity_type MyApp.Address do
               update_attribute :city, default: nil
             end),
          ~s(update_entity_type MyApp.Address do
               rename_enum_value :phase, :draft, :fresh
             end)
        ])

      assert production["my_app_address"].columns["city"] == {:refused, "my_app_address", "city"}
    end

    test "an opaque op over values that differ differs" do
      refute same?([
               ~s(update_entity_type MyApp.Address do
                    add_attribute :city, :string, default: "Rome"
                  end),
               ~s(update_entity_type MyApp.Address do
                    update_attribute :city, default: "Paris"
                    add_attribute :label, :string, backfill: street <> " " <> city
                  end)
             ])
    end
  end

  describe "differences/2" do
    @accounts_base @base <>
                     """

                     create_entity_type MyApp.Account do
                       add_attribute :name, :string
                       add_relationship :address, MyApp.Address
                     end
                     """

    test "is empty for the same effects" do
      {dev, production} =
        effects([
          ~s(update_entity_type MyApp.Address do
               add_attribute :city, :string, default: "Rome"
             end)
        ])

      assert RowEffects.differences(dev, production) == []
    end

    test "names a differing column with its entity type and member" do
      {dev, production} =
        effects([
          ~s(update_entity_type MyApp.Address do
               rename_attribute :note, :remark
               add_attribute :city, :string, default: "Rome"
             end),
          ~s(update_entity_type MyApp.Address do
               update_attribute :city, default: "Paris"
             end)
        ])

      assert RowEffects.differences(dev, production) == [
               %{
                 column: "city",
                 dev: {:const, "Rome", "text"},
                 entity_type: MyApp.Address,
                 member: :city,
                 production: {:const, "Paris", "text"},
                 table: "my_app_address"
               }
             ]
    end

    test "names a column production refuses by the name a later run gives it" do
      {dev, production} =
        effects([
          ~s(update_entity_type MyApp.Address do
               add_attribute :city, :string, default: "Rome"
             end),
          ~s(update_entity_type MyApp.Address do
               update_attribute :city, default: nil
               rename_attribute :city, :town
             end)
        ])

      assert [
               %{
                 column: "town",
                 member: :town,
                 production: {:refused, "my_app_address", "town"}
               }
             ] = RowEffects.differences(dev, production)
    end

    test "names a column production requires a value in by the name a later run gives it" do
      {dev, production} =
        effects([
          ~s(update_entity_type MyApp.Address do
               update_attribute :note, optional: false, default: "none"
             end),
          ~s(update_entity_type MyApp.Address do
               update_attribute :note, default: nil
               rename_attribute :note, :remark
             end)
        ])

      assert [
               %{
                 column: "remark",
                 member: :remark,
                 production: {:refused, "my_app_address", "remark"}
               }
             ] = RowEffects.differences(dev, production)
    end

    test "names a column only production refuses" do
      {dev, production} =
        effects([
          ~s(update_entity_type MyApp.Address do
               update_attribute :note, optional: false, default: "none"
             end),
          ~s(update_entity_type MyApp.Address do
               update_attribute :note, default: nil
             end)
        ])

      assert [%{column: "note", member: :note, production: {:refused, "my_app_address", "note"}}] =
               RowEffects.differences(dev, production)
    end

    test "puts a column that differs only in what an op read after the column it read" do
      {dev, production} =
        effects(
          [
            ~s(update_entity_type MyApp.Address do
                 add_attribute :city, :string, default: "Rome"
               end),
            ~s(update_entity_type MyApp.Address do
                 update_attribute :city, default: "Paris"
               end

               update_entity_type MyApp.Account do
                 add_attribute :label, :string, optional: true, backfill: address.city
               end)
          ],
          @accounts_base
        )

      assert [
               %{table: "my_app_address", column: "city"},
               %{table: "my_app_account", column: "label", dev: {:opaque, _op, _inputs}}
             ] = RowEffects.differences(dev, production)
    end

    test "puts a column that differs only in what an op read after the column of its table it read" do
      {dev, production} =
        effects([
          ~s(update_entity_type MyApp.Address do
               add_attribute :zone, :string, default: "A"
             end),
          ~s(update_entity_type MyApp.Address do
               update_attribute :zone, default: "B"
               add_attribute :label, :string, backfill: street <> zone
             end)
        ])

      assert [
               %{column: "zone", dev: {:const, "A", "text"}, production: {:const, "B", "text"}},
               %{column: "label", dev: {:opaque, _op, _inputs}}
             ] = RowEffects.differences(dev, production)
    end

    test "counts what a column renamed after an op wrote it held before as its own difference" do
      {dev, production} =
        effects([
          ~s(update_entity_type MyApp.Address do
               add_attribute :zone, :string, default: "A"
             end),
          ~s(update_entity_type MyApp.Address do
               update_attribute :zone, optional: true, default: "B"
             end),
          ~s(update_entity_type MyApp.Address do
               update_attribute :zone, optional: false, backfill: street
               add_attribute :label, :string, backfill: street <> zone
             end),
          ~s(update_entity_type MyApp.Address do
               rename_attribute :zone, :zone_code
             end)
        ])

      assert [%{column: "zone_code"}, %{column: "label"}] =
               RowEffects.differences(dev, production)
    end

    test "counts what a column held before an op wrote it as its own difference" do
      {dev, production} =
        effects([
          ~s(update_entity_type MyApp.Address do
               add_attribute :zone, :string, default: "A"
             end),
          ~s(update_entity_type MyApp.Address do
               update_attribute :zone, optional: true, default: "B"
             end),
          ~s(update_entity_type MyApp.Address do
               update_attribute :zone, optional: false, backfill: street
               add_attribute :label, :string, backfill: street <> zone
             end)
        ])

      assert [%{column: "zone"}, %{column: "label"}] = RowEffects.differences(dev, production)
    end
  end
end
