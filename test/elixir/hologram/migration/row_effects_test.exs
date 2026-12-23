defmodule Hologram.Migration.RowEffectsTest do
  use Hologram.Test.BasicCase, async: true

  alias Hologram.DB.Mapper
  alias Hologram.Entity.Model
  alias Hologram.Migration.HistoryCheck
  alias Hologram.Migration.Renderer
  alias Hologram.Migration.RowEffects
  alias Hologram.Migration.Rows
  alias Hologram.Migration.Value

  @base_version "20261208090000000"

  @base """
  create_entity_type MyApp.Address do
    add_attribute :code, :string
    add_attribute :note, :string, optional: true
    add_attribute :street, :string
  end
  """

  @accounts_base @base <>
                   """

                   create_entity_type MyApp.Account do
                     add_attribute :name, :string
                     add_relationship :address, MyApp.Address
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
  defp same?(runs, base \\ @base) do
    {dev, production} = effects(runs, base)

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
  # The runs as migrations of their own must migrate the row: a test that expects them to refuse it
  # uses assert_same_refused/1.
  defp rows_same?(runs, row) do
    case migrated_rows(runs, row) do
      {:refused, _whole} -> flunk("the runs as migrations of their own refused the row")
      {_split, :refused} -> false
      {split_row, whole_row} -> split_row == whole_row
    end
  end

  # The row the runs as migrations of their own leave, and the row the runs as one migration leave.
  defp migrated_rows(runs, row) do
    base = %{version: @base_version, ops: base_ops()}

    split =
      runs
      |> run_versions()
      |> Enum.map(fn {version, body} -> %{version: version, ops: ops(version, body)} end)

    whole = %{version: hd(split).version, ops: Enum.flat_map(split, & &1.ops)}

    {migrate_row([base | split], row), migrate_row([base, whole], row)}
  end

  defp migrate_row([_base | migrations] = all, row) do
    Enum.reduce(migrations, row, fn migration, row ->
      all
      |> Rows.context(migration.version)
      |> Rows.migrate(MyApp.Address, row)
    end)
  rescue
    error in RuntimeError ->
      if error.message =~ "nothing fills it",
        do: :refused,
        else: reraise(error, __STACKTRACE__)
  end

  defp assert_same(runs, row \\ @row) do
    assert same?(runs)
    assert rows_same?(runs, row)
  end

  defp assert_differ(runs, row \\ @row) do
    refute same?(runs)
    refute rows_same?(runs, row)
  end

  # Dev refuses the row in a run, so dev's table holds no such row, and none can differ.
  defp assert_same_refused(runs) do
    assert same?(runs)
    assert {:refused, _whole} = migrated_rows(runs, @row)
  end

  # The model the base and the runs leave.
  defp runs_model(runs, base) do
    run_ops =
      runs
      |> run_versions()
      |> Enum.flat_map(fn {version, body} -> ops(version, body) end)

    Model.empty()
    |> Model.fold(base_ops(base))
    |> Model.fold(run_ops)
  end

  # The ops and the source of a draft holding the given body, compiled under a module of its own.
  defp draft_ops_and_source(body) do
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    module = Module.concat(random_module(), Draft)

    source = """
    defmodule #{inspect(module)} do
      use Hologram.Migration
    #{body}
    end
    """

    [{^module, _bytecode}] = Code.compile_string(source, "app/migrations/draft.ex")

    {module.__hologram_migration__().ops, source}
  end

  defp fn_codes(ops, source, other_ops, other_source) do
    {HistoryCheck.fn_codes(ops, source, & &1),
     HistoryCheck.fn_codes(other_ops, other_source, & &1)}
  end

  defp join_table_name(model, entity_type, relationship) do
    model
    |> Mapper.derive_from_model!()
    |> Map.fetch!(entity_type)
    |> Map.fetch!(:join_tables)
    |> Enum.find(&(&1.relationship == relationship))
    |> Map.fetch!(:name)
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
      assert_same_refused([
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
      assert_same_refused([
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

      differences = RowEffects.differences(dev, production)

      assert Enum.map(differences, &{&1.table, &1.column}) == [
               {"my_app_address", "city"},
               {"my_app_address", "place_id"},
               {"my_app_place", "name"},
               {"my_app_place", nil}
             ]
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

  describe "of/2 and same?/2, for enums, computed fills and created rows" do
    @enum_base """
    create_entity_type MyApp.Address do
      add_attribute :code, :string
      add_attribute :phase, :enum, values: [:draft, :live], default: :draft
      add_attribute :street, :string
    end
    """

    @places_base @base <>
                   """

                   create_entity_type MyApp.Place do
                     add_attribute :name, :string
                   end
                   """

    test "an enum value renamed in two runs is the value renamed once" do
      model = Model.fold(Model.empty(), base_ops(@enum_base))

      dev =
        RowEffects.of(
          [
            ops("20261208090000001", ~s(update_entity_type MyApp.Address do
                 rename_enum_value :phase, :draft, :fresh
               end)),
            ops("20261208090000002", ~s(update_entity_type MyApp.Address do
                 rename_enum_value :phase, :fresh, :new
               end))
          ],
          model
        )

      once =
        RowEffects.of(
          [
            ops("20261208090000001", ~s(update_entity_type MyApp.Address do
                 rename_enum_value :phase, :draft, :new
               end))
          ],
          model
        )

      assert RowEffects.same?(dev, once)

      assert {:remap, %{"draft" => "new"}, {:orig, "my_app_address", "phase", _type}} =
               dev["my_app_address"].columns["phase"]
    end

    test "an enum value renamed and back leaves the column as it was" do
      {dev, production} =
        effects(
          [
            ~s(update_entity_type MyApp.Address do
                 rename_enum_value :phase, :draft, :fresh
               end),
            ~s(update_entity_type MyApp.Address do
                 rename_enum_value :phase, :fresh, :draft
               end)
          ],
          @enum_base
        )

      assert RowEffects.same?(dev, production)
      assert {:orig, "my_app_address", "phase", _type} = dev["my_app_address"].columns["phase"]
    end

    test "an enum value renamed after the run that added its attribute is the same" do
      assert_same([
        ~s(update_entity_type MyApp.Address do
             add_attribute :grade, :enum, values: [:a, :b], default: :a
           end),
        ~s(update_entity_type MyApp.Address do
             rename_enum_value :grade, :a, :x
           end)
      ])
    end

    test "an enum rebuilt after the run that added its attribute is the same" do
      assert_same([
        ~s(update_entity_type MyApp.Address do
             add_attribute :grade, :enum, values: [:a, :b, :c], default: :a
           end),
        ~s(update_entity_type MyApp.Address do
             delete_enum_value :grade, :b
           end)
      ])
    end

    test "a value of an enum type renamed takes the type's new name" do
      {dev, production} =
        effects([
          ~s(update_entity_type MyApp.Address do
               add_attribute :grade, :enum, values: [:a, :b], default: :a
             end),
          ~s(update_entity_type MyApp.Address do
               rename_attribute :grade, :level
             end)
        ])

      assert RowEffects.same?(dev, production)
      assert {:const, "a", type} = dev["my_app_address"].columns["level"]
      assert type =~ "level"
    end

    test "an Elixir fn fill doesn't differ over a column it doesn't read" do
      {dev, production} =
        effects([
          ~s(update_entity_type MyApp.Address do
               add_attribute :zone, :string, default: "A"
             end),
          ~s{update_entity_type MyApp.Address do
               update_attribute :zone, default: "B"
               add_attribute :label, :string, backfill: fn street -> String.upcase(street) end
             end}
        ])

      assert [%{column: "zone"}] = RowEffects.differences(dev, production)
    end

    test "an Elixir fn fill reading a column that differs differs" do
      {dev, production} =
        effects([
          ~s(update_entity_type MyApp.Address do
               add_attribute :zone, :string, default: "A"
             end),
          ~s{update_entity_type MyApp.Address do
               update_attribute :zone, default: "B"
               add_attribute :label, :string, backfill: fn zone -> String.upcase(zone) end
             end}
        ])

      assert [%{column: "zone"}, %{column: "label", dev: {:computed, _term, _inputs}}] =
               RowEffects.differences(dev, production)
    end

    # The update fills only the nils the add left, which are all of the column's values.
    test "an optional add made required with an Elixir fn backfill leaves the rows the add with the backfill does" do
      model = Model.fold(Model.empty(), base_ops())

      ops =
        ops("20261208090000001", ~s{update_entity_type MyApp.Address do
             add_attribute :label, :string, optional: true
           end

           update_entity_type MyApp.Address do
             update_attribute :label, optional: false, backfill: fn street -> String.upcase(street) end
           end})

      other_ops =
        ops("20261208090000001", ~s{update_entity_type MyApp.Address do
             add_attribute :label, :string, backfill: fn street -> String.upcase(street) end
           end})

      assert RowEffects.same_rows?(ops, other_ops, model)
    end

    # Rendered whole, the add's fill takes the byte limit the key puts on it.
    test "a fill limited by a key added in the next run is the same" do
      runs = [
        ~s(update_entity_type MyApp.Address do
             add_attribute :label, :string, backfill: street <> "!"
           end),
        ~s(update_entity_type MyApp.Address do
             add_unique [:label, :street]
           end)
      ]

      production_ops =
        runs
        |> run_versions()
        |> Enum.flat_map(fn {version, body} -> ops(version, body) end)

      model = Model.fold(Model.empty(), base_ops())
      render = Renderer.render(production_ops, model)

      assert %{max_bytes: max_bytes} = Enum.find(render.transactional, &(&1.op == :fill_column))
      assert is_integer(max_bytes)

      assert same?(runs)
    end

    # The create backfill renders in a chunk of its own, so production makes the rows before the
    # default changes too.
    test "a default of created rows changed in the next run is the same" do
      {dev, production} =
        effects([
          ~s{create_entity_type MyApp.Place do
               add_attribute :name, :string
               add_attribute :kind, :string, default: "city"
             end

             update_entity_type MyApp.Address do
               add_relationship :place, MyApp.Place, optional: true, backfill: create(name: street)
             end},
          ~s(update_entity_type MyApp.Place do
               update_attribute :kind, default: "town"
             end)
        ])

      assert RowEffects.same?(dev, production)

      assert {:computed, %{column: "kind", params: ["city"], sql: "$1::text"}, _inputs} =
               dev["my_app_place"].columns["kind"]
    end

    test "rows created the same way in a table the draft creates are the same" do
      assert same?([
               ~s{create_entity_type MyApp.Place do
                    add_attribute :name, :string
                  end},
               ~s{update_entity_type MyApp.Address do
                    add_relationship :place, MyApp.Place, optional: true, backfill: create(name: street)
                  end}
             ])
    end

    test "rows created in a table holding rows are a change of its row set" do
      {dev, production} =
        effects(
          [
            ~s(update_entity_type MyApp.Address do
                 add_attribute :city, :string, default: "Rome"
               end),
            ~s{update_entity_type MyApp.Address do
                 update_attribute :city, default: "Paris"
                 add_relationship :place, MyApp.Place, optional: true, backfill: create(name: city)
               end}
          ],
          @places_base
        )

      assert [
               %{table: "my_app_address", column: "city"},
               %{table: "my_app_address", column: "place_id"},
               %{table: {"my_app_place", 0}, column: "name"},
               %{
                 table: {"my_app_place", 0},
                 column: nil,
                 member: nil,
                 entity_type: MyApp.Place,
                 dev: [{:create_rows, _dev_term, _dev_inputs}],
                 production: [{:create_rows, _production_term, _production_inputs}]
               }
             ] = RowEffects.differences(dev, production)
    end

    test "rows created the same way in a table holding rows are the same" do
      assert same?(
               [
                 ~s(update_entity_type MyApp.Address do
                      add_attribute :city, :string, default: "Rome"
                    end),
                 ~s{update_entity_type MyApp.Address do
                      add_relationship :place, MyApp.Place, optional: true, backfill: create(name: city)
                    end}
               ],
               @places_base
             )
    end

    test "a default of rows created in a table holding rows changed in two later runs differs" do
      {dev, production} =
        effects(
          [
            ~s{update_entity_type MyApp.Place do
                 add_attribute :kind, :string, optional: true, backfill: "x"
               end

               update_entity_type MyApp.Address do
                 add_relationship :place, MyApp.Place, optional: true, backfill: create(name: street)
               end},
            ~s(update_entity_type MyApp.Place do
                 update_attribute :kind, optional: false, default: "A"
               end),
            ~s(update_entity_type MyApp.Place do
                 update_attribute :kind, default: "B"
               end)
          ],
          @places_base
        )

      assert [
               %{
                 table: {"my_app_place", 0},
                 column: "kind",
                 dev: {:const, "A", "text"},
                 production: {:const, "B", "text"}
               }
             ] = RowEffects.differences(dev, production)
    end

    test "a tightening dev got past only by refusing created rows compares the table's own rows" do
      {dev, production} =
        effects(
          [
            ~s{update_entity_type MyApp.Place do
                 add_attribute :kind, :string, optional: true, backfill: "x"
               end

               update_entity_type MyApp.Address do
                 add_relationship :place, MyApp.Place, optional: true, backfill: create(name: street)
               end},
            ~s(update_entity_type MyApp.Place do
                 update_attribute :kind, optional: false
                 add_attribute :zone, :string, default: "A"
               end),
            ~s(update_entity_type MyApp.Place do
                 update_attribute :zone, default: "B"
               end)
          ],
          @places_base
        )

      assert [%{table: "my_app_place", column: "zone"}] = RowEffects.differences(dev, production)
    end

    test "a tightening dev got past only by refusing a table's own rows compares its created rows" do
      {dev, production} =
        effects(
          [
            ~s{update_entity_type MyApp.Place do
                 add_attribute :kind, :string, optional: true
               end

               update_entity_type MyApp.Address do
                 add_relationship :place, MyApp.Place,
                   optional: true,
                   backfill: create(name: street, kind: street)
               end},
            ~s(update_entity_type MyApp.Place do
                 update_attribute :kind, optional: false
               end),
            ~s(update_entity_type MyApp.Place do
                 add_attribute :zone, :string, optional: true
               end),
            ~s(update_entity_type MyApp.Place do
                 update_attribute :zone, optional: false, default: "A"
               end),
            ~s(update_entity_type MyApp.Place do
                 update_attribute :zone, default: "B"
               end)
          ],
          @places_base
        )

      assert [%{table: {"my_app_place", 0}, column: "zone"}] =
               RowEffects.differences(dev, production)
    end

    test "rows created from a table dev refused a column over are left out" do
      {dev, production} =
        effects(
          [
            ~s(update_entity_type MyApp.Address do
                 add_attribute :city, :string, optional: true
               end),
            ~s(update_entity_type MyApp.Address do
                 update_attribute :city, optional: false
               end),
            ~s{update_entity_type MyApp.Address do
                 update_attribute :city, default: "Rome"
                 add_relationship :place, MyApp.Place, optional: true, backfill: create(name: city)
               end}
          ],
          @places_base
        )

      assert %{refused: ["city"]} = dev["my_app_address"]
      assert Map.has_key?(dev, {"my_app_place", 0})
      assert RowEffects.differences(dev, production) == []
    end

    test "rows created from a table dev refused a column over are left out once it's dropped" do
      {dev, production} =
        effects(
          [
            ~s(update_entity_type MyApp.Address do
                 add_attribute :city, :string, optional: true
               end),
            ~s(update_entity_type MyApp.Address do
                 update_attribute :city, optional: false
               end),
            ~s{update_entity_type MyApp.Address do
                 update_attribute :city, default: "Rome"
                 add_relationship :place, MyApp.Place, optional: true, backfill: create(name: city)
               end},
            ~s(update_entity_type MyApp.Address do
                 delete_relationship :place
               end

               delete_entity_type MyApp.Address)
          ],
          @places_base
        )

      assert %{refused: ["city"]} = dev[{"my_app_address", :dropped}]
      assert Map.has_key?(dev, {"my_app_place", 0})
      assert RowEffects.differences(dev, production) == []
    end

    test "a table the draft creates and drops names its entity type with its refusals" do
      {dev, production} =
        effects([
          ~s{create_entity_type MyApp.Place do
               add_attribute :name, :string
             end

             update_entity_type MyApp.Address do
               add_relationship :place, MyApp.Place, optional: true, backfill: create(name: street)
             end

             update_entity_type MyApp.Place do
               add_attribute :kind, :string, default: "city"
             end},
          ~s{update_entity_type MyApp.Place do
               update_attribute :kind, default: nil
               rename_attribute :kind, :sort
             end

             update_entity_type MyApp.Address do
               delete_relationship :place
             end

             delete_entity_type MyApp.Place}
        ])

      assert [
               %{
                 entity_type: MyApp.Place,
                 production: {:refused, {"my_app_place", :dropped}, "sort"}
               }
             ] = RowEffects.differences(dev, production)
    end

    test "a default of rows created in a table the draft creates changed in two later runs differs" do
      {dev, production} =
        effects([
          ~s{create_entity_type MyApp.Place do
               add_attribute :name, :string
               add_attribute :kind, :string, optional: true
             end

             update_entity_type MyApp.Address do
               add_relationship :place, MyApp.Place, optional: true, backfill: create(name: street)
             end},
          ~s(update_entity_type MyApp.Place do
               update_attribute :kind, optional: false, default: "A"
             end),
          ~s(update_entity_type MyApp.Place do
               update_attribute :kind, default: "B"
             end)
        ])

      assert [%{table: "my_app_place", column: "kind"}] = RowEffects.differences(dev, production)
    end

    test "rows created from a table the draft creates are left out" do
      assert same?([
               ~s{create_entity_type MyApp.Spot do
                    add_attribute :label, :string
                  end

                  create_entity_type MyApp.Shop do
                    add_attribute :title, :string
                  end},
               ~s{update_entity_type MyApp.Shop do
                    add_relationship :spot, MyApp.Spot, optional: true, backfill: create(label: title)
                  end},
               ~s(update_entity_type MyApp.Spot do
                    add_attribute :zone, :string, default: "A"
                  end),
               ~s(update_entity_type MyApp.Spot do
                    update_attribute :zone, default: "B"
                  end)
             ])
    end

    test "a to-one widened to a to-many moves its values into the join table" do
      runs = [
        ~s(update_entity_type MyApp.Address do
             add_attribute :city, :string, default: "Rome"
           end),
        ~s{update_entity_type MyApp.Account do
             update_relationship :address, type: [MyApp.Address]
           end}
      ]

      {dev, production} = effects(runs, @accounts_base)

      assert RowEffects.same?(dev, production)

      join_table = join_table_name(runs_model(runs, @accounts_base), MyApp.Account, :address)

      assert dev[join_table].columns == %{
               "target_id" => {:orig, "my_app_account", "address_id", "uuid"}
             }
    end

    test "a to-one of created rows widened to a to-many moves their values into a join table group" do
      base =
        @base <>
          """

          create_entity_type MyApp.Place do
            add_attribute :name, :string
            add_relationship :address, MyApp.Address, optional: true
          end
          """

      runs = [
        ~s{update_entity_type MyApp.Address do
             add_relationship :place, MyApp.Place, optional: true, backfill: create(name: street)
           end},
        ~s{update_entity_type MyApp.Place do
             update_relationship :address, type: [MyApp.Address]
           end}
      ]

      {dev, production} = effects(runs, base)

      assert RowEffects.same?(dev, production)

      join_table = join_table_name(runs_model(runs, base), MyApp.Place, :address)

      assert dev[join_table].columns == %{
               "target_id" => {:orig, "my_app_place", "address_id", "uuid"}
             }

      assert %{
               columns: %{"target_id" => {:const, nil, "uuid"}},
               entity_type: MyApp.Place,
               members: %{"target_id" => :address},
               row_sets: [{:widen_to_many, %{table: {"my_app_place", 0}}, []}]
             } = dev[{join_table, 0}]
    end

    test "rows created from a group of created rows are a group made from it" do
      base =
        @places_base <>
          """

          create_entity_type MyApp.Spot do
            add_attribute :label, :string
          end
          """

      {dev, production} =
        effects(
          [
            ~s{update_entity_type MyApp.Address do
                 add_relationship :place, MyApp.Place, optional: true, backfill: create(name: street)
               end},
            ~s{update_entity_type MyApp.Place do
                 add_relationship :spot, MyApp.Spot, optional: true, backfill: create(label: name)
               end}
          ],
          base
        )

      assert RowEffects.same?(dev, production)

      assert [{:create_rows, _own_term, [{"my_app_place", _own_columns}]}] =
               dev[{"my_app_spot", 0}].row_sets

      assert [{:create_rows, _group_term, [{{"my_app_place", 0}, group_columns}]}] =
               dev[{"my_app_spot", 1}].row_sets

      assert {"name", {:computed, %{column: "name"}, _inputs}} =
               List.keyfind(group_columns, "name", 0)
    end

    test "rows created from a group dev refused a column over are left out" do
      base =
        @places_base <>
          """

          create_entity_type MyApp.Spot do
            add_attribute :label, :string
          end
          """

      {dev, production} =
        effects(
          [
            ~s{update_entity_type MyApp.Place do
                 add_attribute :kind, :string, optional: true, backfill: "x"
               end

               update_entity_type MyApp.Address do
                 add_relationship :place, MyApp.Place, optional: true, backfill: create(name: street)
               end},
            ~s(update_entity_type MyApp.Place do
                 update_attribute :kind, optional: false
               end),
            ~s{update_entity_type MyApp.Place do
                 add_relationship :spot, MyApp.Spot, optional: true, backfill: create(label: name)
               end},
            ~s(update_entity_type MyApp.Spot do
                 add_attribute :zone, :string, default: "A"
               end),
            ~s(update_entity_type MyApp.Spot do
                 update_attribute :zone, default: "B"
               end)
          ],
          base
        )

      assert %{refused: ["kind"]} = dev[{"my_app_place", 0}]
      assert Map.has_key?(dev, {"my_app_spot", 1})

      assert [
               %{table: "my_app_spot", column: "zone"},
               %{table: {"my_app_spot", 0}, column: "zone"}
             ] = RowEffects.differences(dev, production)
    end

    test "rows created in a table holding rows by two creates are two groups" do
      base =
        @accounts_base <>
          """

          create_entity_type MyApp.Place do
            add_attribute :name, :string
          end
          """

      {dev, production} =
        effects(
          [
            ~s{update_entity_type MyApp.Place do
                 add_attribute :kind, :string, optional: true, backfill: "x"
               end

               update_entity_type MyApp.Address do
                 add_relationship :place, MyApp.Place, optional: true, backfill: create(name: street)
               end

               update_entity_type MyApp.Account do
                 add_relationship :place, MyApp.Place, optional: true, backfill: create(name: name)
               end},
            ~s(update_entity_type MyApp.Place do
                 update_attribute :kind, optional: false, default: "A"
               end),
            ~s(update_entity_type MyApp.Place do
                 update_attribute :kind, default: "B"
               end)
          ],
          base
        )

      assert [
               %{
                 table: {"my_app_place", 0},
                 column: "kind",
                 dev: {:const, "A", "text"},
                 production: {:const, "B", "text"}
               },
               %{
                 table: {"my_app_place", 1},
                 column: "kind",
                 dev: {:const, "A", "text"},
                 production: {:const, "B", "text"}
               }
             ] = RowEffects.differences(dev, production)

      sources =
        for number <- [0, 1] do
          [{:create_rows, _term, [{source, _columns}]}] =
            dev[{"my_app_place", number}].row_sets

          source
        end

      assert Enum.sort(sources) == ["my_app_account", "my_app_address"]
    end

    test "a join table that exists from the start keeps its values" do
      base =
        @base <>
          """

          create_entity_type MyApp.Account do
            add_attribute :name, :string
            add_relationship :addresses, [MyApp.Address]
          end
          """

      runs = [
        ~s(update_entity_type MyApp.Address do
             add_attribute :city, :string, default: "Rome"
           end),
        ~s(update_entity_type MyApp.Account do
             add_attribute :label, :string, default: "none"
           end)
      ]

      {dev, production} = effects(runs, base)

      assert RowEffects.same?(dev, production)

      join_table = join_table_name(runs_model(runs, base), MyApp.Account, :addresses)

      assert %{
               columns: %{"target_id" => {:orig, ^join_table, "target_id", "uuid"}},
               entity_type: MyApp.Account,
               members: %{"target_id" => :addresses},
               row_sets: []
             } = dev[join_table]
    end
  end

  describe "differences/2" do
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

    test "keeps a column production refuses over a table a later line drops" do
      {dev, production} =
        effects([
          ~s(update_entity_type MyApp.Address do
               add_attribute :city, :string, default: "Rome"
             end),
          ~s(update_entity_type MyApp.Address do
               update_attribute :city, default: nil
               rename_attribute :city, :town
             end

             delete_entity_type MyApp.Address)
        ])

      assert [
               %{
                 column: "town",
                 entity_type: MyApp.Address,
                 member: nil,
                 production: {:refused, {"my_app_address", :dropped}, "town"}
               }
             ] = RowEffects.differences(dev, production)
    end

    test "skips a table a later line drops when dev refused a column over it too" do
      {dev, production} =
        effects([
          ~s(update_entity_type MyApp.Address do
               add_attribute :city, :string, optional: true
             end),
          ~s(update_entity_type MyApp.Address do
               update_attribute :city, optional: false
             end),
          ~s(update_entity_type MyApp.Address do
               rename_attribute :city, :town
             end

             delete_entity_type MyApp.Address)
        ])

      assert %{refused: ["town"]} = dev[{"my_app_address", :dropped}]
      assert %{refused: ["town"]} = production[{"my_app_address", :dropped}]
      assert RowEffects.differences(dev, production) == []
    end

    test "names a column whose constant production's cast refuses as refused" do
      {dev, production} =
        effects([
          ~s(update_entity_type MyApp.Address do
               add_attribute :score, :float, default: 2.0
             end),
          ~s(update_entity_type MyApp.Address do
               update_attribute :score, default: 1.5
               rename_attribute :score, :points
               update_attribute :points, type: :integer, default: 3
             end)
        ])

      assert [
               %{
                 column: "points",
                 dev: {:const, 2, "int8"},
                 member: :points,
                 production: {:refused, "my_app_address", "points"}
               }
             ] = RowEffects.differences(dev, production)
    end

    test "names a column whose text constant production's cast can't take as refused" do
      {dev, production} =
        effects([
          ~s(update_entity_type MyApp.Address do
               add_attribute :rank, :string, default: "2"
             end),
          ~s(update_entity_type MyApp.Address do
               update_attribute :rank, default: "abc"
               rename_attribute :rank, :points
               update_attribute :points, type: :integer, default: 3
             end)
        ])

      assert [
               %{
                 column: "points",
                 dev: {:const, 2, "int8"},
                 member: :points,
                 production: {:refused, "my_app_address", "points"}
               }
             ] = RowEffects.differences(dev, production)
    end

    test "names a column whose float constant is past the integer range as refused" do
      {dev, production} =
        effects([
          ~s(update_entity_type MyApp.Address do
               add_attribute :score, :float, default: 2.0
             end),
          ~s(update_entity_type MyApp.Address do
               update_attribute :score, default: 1.0e19
               rename_attribute :score, :points
               update_attribute :points, type: :integer, default: 3
             end)
        ])

      assert [
               %{
                 column: "points",
                 dev: {:const, 2, "int8"},
                 member: :points,
                 production: {:refused, "my_app_address", "points"}
               }
             ] = RowEffects.differences(dev, production)
    end

    test "folds a constant production's cast takes" do
      {dev, production} =
        effects([
          ~s(update_entity_type MyApp.Address do
               add_attribute :score, :float, default: 2.0
             end),
          ~s(update_entity_type MyApp.Address do
               update_attribute :score, default: 5.0
               rename_attribute :score, :points
               update_attribute :points, type: :integer, default: 3
             end)
        ])

      assert [
               %{
                 column: "points",
                 dev: {:const, 2, "int8"},
                 production: {:const, 5, "int8"}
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
               %{table: "my_app_account", column: "label", dev: {:computed, _term, _inputs}}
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
               %{column: "label", dev: {:computed, _term, _inputs}}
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

    test "puts a row set that differs only in what its create read after the column it read" do
      {dev, production} =
        effects(
          [
            ~s(update_entity_type MyApp.Address do
                 add_attribute :city, :string, default: "Rome"
               end),
            ~s{update_entity_type MyApp.Address do
                 update_attribute :city, default: "Paris"
                 add_relationship :abbey, MyApp.Abbey, optional: true, backfill: create(name: street)
               end}
          ],
          @base <>
            """

            create_entity_type MyApp.Abbey do
              add_attribute :name, :string
            end
            """
        )

      assert [
               %{table: "my_app_address", column: "city"},
               %{table: {"my_app_abbey", 0}, column: "name"},
               %{table: {"my_app_abbey", 0}, column: nil},
               %{table: "my_app_address", column: "abbey_id"}
             ] = RowEffects.differences(dev, production)
    end
  end

  describe "same_rows?/4" do
    # Only the second rename finds its new name in the store's role type, which the preflight asks
    # about, but both move the same grants.
    test "a role rename above and below the op adding its new name elsewhere leaves the same rows" do
      base = """
      create_entity_type MyApp.Account do
        add_role :editor
      end

      create_entity_type MyApp.Project do
        add_role :editor
      end

      create_entity_type MyApp.User

      set_user_entity_type MyApp.User
      """

      model = Model.fold(Model.empty(), base_ops(base))

      rename = """
      update_entity_type MyApp.Account do
        rename_role :editor, :viewer
      end
      """

      add = """
      update_entity_type MyApp.Project do
        add_role :viewer
      end
      """

      ops = ops("20261208090000001", rename <> add)
      other_ops = ops("20261208090000001", add <> rename)

      assert RowEffects.same_rows?(ops, other_ops, model)
    end

    test "a role delete above and below an op filling another entity type leaves the same rows" do
      base = """
      create_entity_type MyApp.Account do
        add_role :editor
      end

      create_entity_type MyApp.Project do
        add_attribute :name, :string
      end

      create_entity_type MyApp.User

      set_user_entity_type MyApp.User
      """

      model = Model.fold(Model.empty(), base_ops(base))

      delete = """
      update_entity_type MyApp.Account do
        delete_role :editor
      end
      """

      add = """
      update_entity_type MyApp.Project do
        add_attribute :code, :string, backfill: "a"
      end
      """

      ops = ops("20261208090000001", delete <> add)
      other_ops = ops("20261208090000001", add <> delete)

      assert RowEffects.same_rows?(ops, other_ops, model)
    end

    # The role rename below the others is marked as having renames above it, for the preflight, but
    # the two undo each other, so it moves the same grants.
    test "a role rename below a rename taken back leaves the same rows as one alone" do
      base = """
      create_entity_type MyApp.Account do
        add_role :editor
      end

      create_entity_type MyApp.Project do
        add_role :editor
        add_role :viewer
      end

      create_entity_type MyApp.User do
        add_role :owner
      end

      set_user_entity_type MyApp.User
      """

      model = Model.fold(Model.empty(), base_ops(base))

      rename = """
      update_entity_type MyApp.Account do
        rename_role :editor, :viewer
      end
      """

      taken_back = """
      update_entity_type MyApp.User do
        rename_role :owner, :keeper
        rename_role :keeper, :owner
      end
      """

      ops = ops("20261208090000001", rename)
      other_ops = ops("20261208090000001", taken_back <> rename)

      assert RowEffects.same_rows?(ops, other_ops, model)
    end

    test "Elixir fn fills running the same code under other function names leave the same rows" do
      model = Model.fold(Model.empty(), base_ops())

      {ops, source} =
        draft_ops_and_source(~s{
          update_entity_type MyApp.Address do
            add_attribute :zone, :string, optional: true, backfill: fn code -> String.trim(code) end
            delete_attribute :zone
            add_attribute :label, :string, backfill: fn street -> String.upcase(street) end
          end
        })

      {other_ops, other_source} =
        draft_ops_and_source(~s{
          update_entity_type MyApp.Address do
            add_attribute :label, :string, backfill: fn street -> String.upcase(street) end
          end
        })

      refute RowEffects.same_rows?(ops, other_ops, model)

      assert RowEffects.same_rows?(
               ops,
               other_ops,
               model,
               fn_codes(ops, source, other_ops, other_source)
             )
    end

    test "Elixir fn fills running other code under the same function name leave other rows" do
      model = Model.fold(Model.empty(), base_ops())

      {ops, source} =
        draft_ops_and_source(~s{
          update_entity_type MyApp.Address do
            add_attribute :label, :string, backfill: fn street -> String.upcase(street) end
          end
        })

      {other_ops, other_source} =
        draft_ops_and_source(~s{
          update_entity_type MyApp.Address do
            add_attribute :label, :string, backfill: fn street -> String.downcase(street) end
          end
        })

      assert RowEffects.same_rows?(ops, other_ops, model)

      refute RowEffects.same_rows?(
               ops,
               other_ops,
               model,
               fn_codes(ops, source, other_ops, other_source)
             )
    end

    test "Elixir fn fills of two calls on one line leave rows unlike any other" do
      model = Model.fold(Model.empty(), base_ops())

      {ops, source} =
        draft_ops_and_source(~s{
          update_entity_type MyApp.Address do
            add_attribute :a, :string, backfill: fn street -> String.upcase(street) end; add_attribute :b, :string, backfill: fn street -> String.downcase(street) end
          end
        })

      {other_ops, other_source} =
        draft_ops_and_source(~s{
          update_entity_type MyApp.Address do
            add_attribute :b, :string, backfill: fn street -> String.upcase(street) end; add_attribute :a, :string, backfill: fn street -> String.downcase(street) end
          end
        })

      refute RowEffects.same_rows?(
               ops,
               other_ops,
               model,
               fn_codes(ops, source, other_ops, other_source)
             )
    end

    test "an Elixir fn fill whose code can't be read leaves rows unlike any other" do
      model = Model.fold(Model.empty(), base_ops())

      {ops, _source} =
        draft_ops_and_source(~s{
          update_entity_type MyApp.Address do
            add_attribute :label, :string, backfill: fn street -> String.upcase(street) end
          end
        })

      refute RowEffects.same_rows?(ops, ops, model, fn_codes(ops, nil, ops, nil))
    end

    test "an Elixir fn fill whose code can't be read leaves the rows alike when no row gets its values" do
      model = Model.fold(Model.empty(), base_ops())

      {ops, source} =
        draft_ops_and_source(~s{
          update_entity_type MyApp.Address do
            add_attribute :zone, :string, optional: true, backfill: fn code -> String.trim(code) end
            delete_attribute :zone
            add_attribute :label, :string, backfill: fn street -> String.upcase(street) end
          end
        })

      {other_ops, other_source} =
        draft_ops_and_source(~s{
          update_entity_type MyApp.Address do
            add_attribute :label, :string, backfill: fn street -> String.upcase(street) end
          end
        })

      %Value{term: {:function, _module, zone_function, _args}} =
        Enum.find(ops, &(&1.name == :zone)).opts[:backfill]

      {codes, other_codes} = fn_codes(ops, source, other_ops, other_source)

      assert RowEffects.same_rows?(
               ops,
               other_ops,
               model,
               {Map.put(codes, zone_function, :unknown), other_codes}
             )
    end
  end
end
