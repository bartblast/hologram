defmodule Hologram.Migration.RendererTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Migration.Renderer

  alias Hologram.DB.Codec
  alias Hologram.DB.Mapper
  alias Hologram.Entity.Model
  alias Hologram.Migration.Value
  alias Hologram.Test.Fixtures.Entity.Module14, as: UserEntity

  @job_attributes [
    {:actor_kind, :enum, [values: [:user, :visitor, :server]]},
    {:attempt, :integer, []},
    {:ended_at, :datetime, [optional: true]},
    {:error, :string, [optional: true]},
    {:node, :string, [optional: true]},
    {:scheduled_at, :datetime, [optional: true]},
    {:started_at, :datetime, [optional: true]},
    {:status, :enum, [values: [:queued, :running, :done, :failed, :cancelled]]}
  ]

  # The grant store derives from the user entity type a term holds, so the tests that include it
  # are the ones exercising the store.
  defp model(entities) do
    entries =
      Map.new(entities, fn {entity_type, entry_overrides} ->
        entry =
          Map.merge(%{attributes: [], relationships: [], roles: [], uniques: []}, entry_overrides)

        {entity_type, entry}
      end)

    user_entity = if Map.has_key?(entries, UserEntity), do: UserEntity

    %{Model.empty() | entity_types: entries, roles: [], user_entity_type: user_entity}
  end

  defp op_kinds(ops), do: Enum.map(ops, & &1.op)

  # The op right before the one op of the given kind.
  defp op_before(ops, kind) do
    [index] = for {%{op: ^kind}, index} <- Enum.with_index(ops), do: index

    Enum.at(ops, index - 1)
  end

  # The {from, to} of each rename of the given kind that renaming the entity type renders, in order.
  defp entity_renames(entity_type, new_entity_type, entry, kind) do
    pre = model(%{entity_type => entry, MyApp.Tag => %{}})
    ops = [%{op: :rename_entity_type, from: entity_type, to: new_entity_type, line: 3}]

    for %{op: ^kind} = op <- render(ops, pre).transactional, do: {op.from, op.to}
  end

  defp rebuild(table, column, values) do
    %{
      op: :rebuild_enum_type,
      enum_type: "#{table}_#{column}_$enum",
      values: values,
      columns: [{table, column}]
    }
  end

  # The rebuild before a fill of the rows holding NULL in the column.
  defp rebuild_for_nulls(table, column, values) do
    table
    |> rebuild(column, values)
    |> Map.put(:nulls_in, {table, column})
  end

  # Two entity types created with required to-ones onto each other, then a rename starting a chunk.
  defp cycle_ops(later_ops \\ []) do
    [
      %{op: :create_entity_type, entity_type: MyApp.A, line: 3},
      %{
        op: :add_attribute,
        entity_type: MyApp.A,
        name: :title,
        type: :string,
        opts: [optional: true],
        line: 4
      },
      %{op: :create_entity_type, entity_type: MyApp.B, line: 5},
      %{op: :add_relationship, entity_type: MyApp.A, name: :b, type: MyApp.B, opts: [], line: 6},
      %{op: :add_relationship, entity_type: MyApp.B, name: :a, type: MyApp.A, opts: [], line: 7},
      %{op: :rename_attribute, entity_type: MyApp.A, from: :title, to: :name, line: 8}
      | later_ops
    ]
  end

  defp cycle_break_op do
    %{
      op: :update_relationship,
      entity_type: MyApp.A,
      name: :b,
      changes: [optional: true],
      line: 10
    }
  end

  describe "render/2, judging a file's backfills" do
    setup do
      [pre_model: model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})]
    end

    test "refuses a computed one naming a field the model lacks", %{pre_model: pre_model} do
      op = %{
        op: :add_attribute,
        entity_type: MyApp.Task,
        name: :city,
        type: :string,
        opts: [optional: true, backfill: %Value{term: {:name, [:nope]}}],
        line: 7
      }

      assert_raise Hologram.CompileError, ~r/reads :nope, which MyApp.Task doesn't have/, fn ->
        render([op], pre_model)
      end
    end

    test "refuses a constant breaking a declared rule", %{pre_model: pre_model} do
      op = %{
        op: :add_attribute,
        entity_type: MyApp.Task,
        name: :code,
        type: :string,
        opts: [max_length: 2, backfill: "long"],
        line: 7
      }

      assert_raise Hologram.CompileError, ~r/must be at most 2 characters/, fn ->
        render([op], pre_model)
      end
    end
  end

  describe "render/2, a constant uuid backfill" do
    test "encodes it whichever case the file wrote it in" do
      uuid = "018f0000-0000-7000-8000-00000000abcd"
      pre_model = model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})

      op = %{
        op: :add_attribute,
        entity_type: MyApp.Task,
        name: :external_id,
        type: :uuid,
        opts: [backfill: String.upcase(uuid)],
        line: 7
      }

      encoded = Codec.encode(uuid, :uuid)

      assert %{transactional: [%{op: :add_column, backfill: ^encoded} | _rest]} =
               render([op], pre_model)
    end
  end

  describe "render/2, a constant float backfill" do
    test "writes an integer the file gave as a float" do
      pre_model = model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})

      op = %{
        op: :add_attribute,
        entity_type: MyApp.Task,
        name: :weight,
        type: :float,
        opts: [backfill: 3],
        line: 7
      }

      assert %{transactional: [%{op: :add_column, backfill: backfill} | _rest]} =
               render([op], pre_model)

      assert backfill === 3.0
    end
  end

  describe "render/2, a computed backfill on an added attribute" do
    setup do
      pre_model =
        model(%{
          MyApp.Tag => %{attributes: [{:rank, :integer, []}]},
          MyApp.Task => %{
            attributes: [{:seats, :integer, []}, {:title, :string, []}],
            relationships: [{:tags, [MyApp.Tag], []}]
          }
        })

      [pre_model: pre_model]
    end

    defp add(name, opts, line \\ 7) do
      %{
        op: :add_attribute,
        entity_type: MyApp.Task,
        name: name,
        type: :integer,
        opts: opts,
        line: line
      }
    end

    defp computed(name, term, opts \\ [optional: true], line \\ 7) do
      add(name, Keyword.put(opts, :backfill, %Value{term: term}), line)
    end

    test "gets a chunk of its own, cut before and after it", %{pre_model: pre_model} do
      ops = [
        add(:first, optional: true),
        computed(:second, {:name, [:first]}),
        add(:third, optional: true)
      ]

      assert %{transactional: transactional} = render(ops, pre_model)

      assert Enum.map(transactional, &{&1.op, &1.column}) == [
               {:add_column, "first"},
               {:add_column, "second"},
               {:fill_column, "second"},
               {:add_column, "third"}
             ]
    end

    test "renders over the row, leaving an optional column nullable", %{pre_model: pre_model} do
      assert %{transactional: [add_op, fill_op]} =
               render([computed(:copy, {:name, [:seats]})], pre_model)

      assert add_op.definition.null
      refute Map.has_key?(add_op, :backfill)

      assert %{
               op: :fill_column,
               table: "my_app_task",
               column: "copy",
               entity_type: MyApp.Task,
               member: :copy,
               nulls_only: false,
               required: false,
               sql: {~s("$r0"."seats"), "", []}
             } = fill_op

      refute Map.has_key?(fill_op, :mapping)
    end

    test "names the tables the fill reads", %{pre_model: pre_model} do
      ops = [
        computed(:copy, {:name, [:seats]}),
        computed(:tag_count, {:count, {:relationship, [:tags]}})
      ]

      fills = Enum.filter(render(ops, pre_model).transactional, &(&1.op == :fill_column))

      assert Enum.map(fills, &{&1.column, &1.reads}) == [
               {"copy", []},
               {"tag_count", ["my_app_task_tags_$join"]}
             ]
    end

    test "names the tables the fill reads as they stand at the op", %{pre_model: pre_model} do
      ops = [
        %{op: :rename_entity_type, from: MyApp.Tag, to: MyApp.Label, line: 5},
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :top,
          type: :integer,
          opts: [
            optional: true,
            backfill: %Value{term: {:most_common, {:relationship, [:tags]}, :rank}}
          ],
          line: 7
        },
        %{op: :rename_entity_type, from: MyApp.Label, to: MyApp.Mark, line: 8}
      ]

      fill_op = Enum.find(render(ops, pre_model).transactional, &(&1.op == :fill_column))

      assert fill_op.reads == ["my_app_label", "my_app_task_tags_$join"]
    end

    test "names no tables for an Elixir fn", %{pre_model: pre_model} do
      op =
        add(:copy,
          optional: true,
          backfill: %Value{
            args: [:seats],
            term: {:function, MyApp.Migration, :fill_copy, [:seats]}
          }
        )

      fill_op = Enum.find(render([op], pre_model).transactional, &(&1.op == :fill_column))

      assert fill_op.function == {MyApp.Migration, :fill_copy}
      assert fill_op.reads == []
    end

    test "adds a required column nullable and tightens it after the fill, with no default", %{
      pre_model: pre_model
    } do
      op = computed(:copy, {:name, [:seats]}, default: 5)

      assert %{transactional: [add_op, fill_op, tighten_op]} = render([op], pre_model)

      assert add_op.definition.null
      refute Map.has_key?(add_op, :backfill)
      assert fill_op.required
      assert fill_op.rules == [default: 5]

      assert %{op: :alter_column, filled: true, before: %{null: true}, after: %{null: false}} =
               tighten_op

      refute Map.has_key?(tighten_op, :fill)
      refute Map.has_key?(tighten_op, :fill_companions)
    end

    test "fills a sort key this file added ahead of a fill ordering by it", %{
      pre_model: pre_model
    } do
      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Tag,
          name: :label,
          type: :string,
          opts: [optional: true],
          line: 6
        },
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :top,
          type: :string,
          opts: [
            optional: true,
            backfill: %Value{term: {:most_common, {:relationship, [:tags]}, :label}}
          ],
          line: 7
        },
        %{op: :rename_attribute, entity_type: MyApp.Tag, from: :label, to: :name, line: 8}
      ]

      %{transactional: transactional} = render(ops, pre_model)

      position = Enum.find_index(transactional, &(&1.op == :fill_column))
      companion_fill = Enum.at(transactional, position - 1)

      assert %{
               op: :fill_companions,
               columns: [%{op: :add_column, table: "my_app_tag", column: "label_$sort"}]
             } = companion_fill

      assert Enum.any?(
               companion_fill.mapping[MyApp.Tag].columns,
               &(&1.name == "label_$sort")
             )
    end

    test "doesn't fill a sort key that stood before the file", %{pre_model: pre_model} do
      with_label =
        put_in(pre_model, [:entity_types, MyApp.Tag, :attributes], [
          {:label, :string, []},
          {:rank, :integer, []}
        ])

      op = %{
        op: :add_attribute,
        entity_type: MyApp.Task,
        name: :top,
        type: :string,
        opts: [
          optional: true,
          backfill: %Value{term: {:most_common, {:relationship, [:tags]}, :label}}
        ],
        line: 7
      }

      refute Enum.any?(render([op], with_label).transactional, &(&1.op == :fill_companions))
    end
  end

  describe "render/2, a create backfill" do
    setup do
      pre_model =
        model(%{
          MyApp.Trip => %{
            attributes: [
              {:city, :string, [optional: true]},
              {:kind, :enum, [values: [:draft, :live]]},
              {:street, :string, [optional: true]}
            ],
            relationships: [
              {:owner, MyApp.User, [optional: true]},
              {:stops, [MyApp.Stop], []}
            ]
          },
          MyApp.Stop => %{
            attributes: [{:label, :string, []}],
            relationships: [{:trip, MyApp.Trip, [optional: true]}]
          },
          MyApp.User => %{attributes: [{:name, :string, [optional: true]}]}
        })

      [pre_model: pre_model]
    end

    defp added(entity, name, type, opts) do
      %{op: :add_attribute, entity_type: entity, name: name, type: type, opts: opts, line: 4}
    end

    defp address_ops(later_ops) do
      [
        %{op: :create_entity_type, entity_type: MyApp.Address, line: 3},
        added(MyApp.Address, :street, :string, max_length: 40),
        added(MyApp.Address, :city, :string, optional: true),
        added(MyApp.Address, :level, :integer, default: 3) | later_ops
      ]
    end

    defp extract(pairs, opts \\ []) do
      %{
        op: :add_relationship,
        entity_type: MyApp.Trip,
        name: :address,
        type: MyApp.Address,
        opts: Keyword.put(opts, :backfill, %Value{term: {:create, pairs}}),
        line: 7
      }
    end

    defp unique_op(:add_unique) do
      %{op: :add_unique, entity_type: MyApp.Address, fields: [:street, :city], opts: [], line: 8}
    end

    defp unique_op(kind) do
      %{op: kind, entity_type: MyApp.Address, fields: [:street, :city], line: 8}
    end

    defp unique_index_position(ops) do
      Enum.find_index(
        ops,
        &(&1.op == :create_index and &1.columns == ["street", "city"])
      )
    end

    test "adds the column, creates the rows and then tightens", %{pre_model: pre_model} do
      ops = address_ops([extract(street: {:name, [:street]})])

      %{transactional: transactional} = render(ops, pre_model)

      position = Enum.find_index(transactional, &(&1.op == :create_rows))

      assert %{op: :add_column, table: "my_app_trip", column: "address_id"} =
               added_op =
               Enum.find(transactional, &(&1.op == :add_column and &1.table == "my_app_trip"))

      assert added_op.definition.null

      add_position = Enum.find_index(transactional, &(&1 == added_op))

      assert add_position < position

      assert %{before: %{null: true}, after: %{null: false}, filled: true} =
               tighten_op =
               Enum.find(transactional, &(&1.op == :alter_column and &1.column == "address_id"))

      tighten_position = Enum.find_index(transactional, &(&1 == tighten_op))

      assert tighten_position > position

      assert Enum.find_index(
               transactional,
               &(&1.op == :create_table and &1.table == "my_app_address")
             ) < position
    end

    test "describes the rows made", %{pre_model: pre_model} do
      ops = address_ops([extract(street: {:name, [:street]})])

      %{transactional: transactional} = render(ops, pre_model)

      assert %{
               column: "address_id",
               columns: columns,
               entity_type: MyApp.Trip,
               entry: %{table: "my_app_address"},
               fill_target: MyApp.Address,
               given_sql: nil,
               member: :address,
               required: true,
               table: "my_app_trip"
             } = create_op = Enum.find(transactional, &(&1.op == :create_rows))

      described = Enum.map(columns, &{&1.column, &1.kind, &1.required})

      assert Enum.sort(described) == [
               {"level", :attribute, true},
               {"street", :attribute, true}
             ]

      assert %{
               companions: [sort_key: "street_$sort", search_key: "street_$search"],
               max_bytes: nil,
               member: :street,
               nulls_only: true,
               references: nil,
               rules: [max_length: 40],
               table: "my_app_address",
               type: :string
             } = Enum.find(columns, &(&1.column == "street"))

      refute Map.has_key?(create_op, :enum_uses)
      refute Map.has_key?(create_op, :mapping)
      refute Map.has_key?(create_op, :sort_keys)
    end

    test "names the tables the values of all the columns read, each once",
         %{pre_model: pre_model} do
      ops =
        address_ops([
          extract(
            street: {:name, [:owner, :name]},
            city: {:name, [:owner, :name]},
            level: {:count, {:relationship, [:stops]}}
          )
        ])

      create_op = Enum.find(render(ops, pre_model).transactional, &(&1.op == :create_rows))

      assert Enum.sort(create_op.reads) == ["my_app_trip_stops_$join", "my_app_user"]
    end

    test "names no tables when the values are the row's own", %{pre_model: pre_model} do
      ops = address_ops([extract(street: {:name, [:street]})])

      create_op = Enum.find(render(ops, pre_model).transactional, &(&1.op == :create_rows))

      assert create_op.reads == []
    end

    test "renders the given values alone when an optional to-one skips rows",
         %{pre_model: pre_model} do
      ops = address_ops([extract([street: {:name, [:street]}], optional: true)])

      %{transactional: transactional} = render(ops, pre_model)

      assert %{given_sql: {[{"street", _sql}], "", []}, required: false} =
               Enum.find(transactional, &(&1.op == :create_rows))

      refute Enum.any?(transactional, &(&1.op == :alter_column))
    end

    test "renders the times of the given values for the link of a row an optional to-one skips",
         %{pre_model: pre_model} do
      ops = address_ops([extract([street: {:name, [:street]}], optional: true)])
      create_op = Enum.find(render(ops, pre_model).transactional, &(&1.op == :create_rows))

      assert create_op.skipped_times == [
               ~s|COALESCE(("$r0"."$revisions"->>'street')::int8, | <>
                 ~s|(EXTRACT(EPOCH FROM "$r0"."created_at") * 1000000)::int8)|
             ]
    end

    test "renders no times for the link of a required to-one, which skips no row",
         %{pre_model: pre_model} do
      ops = address_ops([extract(street: {:name, [:street]})])
      create_op = Enum.find(render(ops, pre_model).transactional, &(&1.op == :create_rows))

      assert create_op.skipped_times == []
    end

    test "gives a to-one no rules, whatever its op declares", %{pre_model: pre_model} do
      resident = %{
        op: :add_relationship,
        entity_type: MyApp.Address,
        name: :resident,
        type: MyApp.Trip,
        opts: [optional: true, max: 3],
        line: 5
      }

      ops =
        address_ops([resident, extract(street: {:name, [:street]}, resident_id: {:name, [:id]})])

      %{transactional: transactional} = render(ops, pre_model)
      create_op = Enum.find(transactional, &(&1.op == :create_rows))

      assert %{kind: :relationship, rules: []} =
               Enum.find(create_op.columns, &(&1.column == "resident_id"))
    end

    test "carries the bound of a unique string", %{pre_model: pre_model} do
      ops = address_ops([unique_op(:add_unique), extract(street: {:name, [:street]})])

      %{transactional: transactional} = render(ops, pre_model)
      create_op = Enum.find(transactional, &(&1.op == :create_rows))

      assert %{max_bytes: 1335} = Enum.find(create_op.columns, &(&1.column == "street"))
    end

    test "creates rows before a tightening", %{pre_model: pre_model} do
      op = %{
        op: :update_relationship,
        entity_type: MyApp.Trip,
        name: :owner,
        changes: [optional: false, backfill: %Value{term: {:create, [name: {:name, [:street]}]}}],
        line: 7
      }

      assert %{
               transactional: [
                 %{
                   op: :create_rows,
                   column: "owner_id",
                   given_sql: nil,
                   required: true
                 },
                 %{
                   op: :alter_column,
                   column: "owner_id",
                   before: %{null: true},
                   after: %{null: false},
                   filled: true
                 }
               ]
             } = render([op], pre_model)
    end

    test "builds an index added above in the transaction, before the rows",
         %{pre_model: pre_model} do
      ops = address_ops([unique_op(:add_unique), extract(street: {:name, [:street]})])

      %{tail: tail, transactional: transactional} = render(ops, pre_model)

      position = Enum.find_index(transactional, &(&1.op == :create_rows))

      assert is_integer(position)

      index_position = unique_index_position(transactional)

      assert index_position < position
      assert %{unique: true} = Enum.at(transactional, index_position)

      assert unique_index_position(tail) == nil
    end

    test "builds an index added below in the tail", %{pre_model: pre_model} do
      ops = address_ops([extract(street: {:name, [:street]}), unique_op(:add_unique)])

      %{tail: tail, transactional: transactional} = render(ops, pre_model)

      assert unique_index_position(transactional) == nil
      assert %{concurrently: true, unique: true} = Enum.at(tail, unique_index_position(tail))
    end

    test "never builds an index added and dropped below", %{pre_model: pre_model} do
      ops =
        address_ops([
          extract(street: {:name, [:street]}),
          unique_op(:add_unique),
          unique_op(:delete_unique)
        ])

      %{tail: tail, transactional: transactional} = render(ops, pre_model)

      assert unique_index_position(transactional) == nil
      assert unique_index_position(tail) == nil
      refute Enum.any?(transactional, &(&1.op == :drop_index))
    end

    test "fills a sort key the file adds before the rows order by it", %{pre_model: pre_model} do
      name = added(MyApp.Stop, :name, :string, optional: true)

      ops =
        address_ops([
          name,
          extract(
            street: {:coalesce, [{:most_common, {:relationship, [:stops]}, :name}, {:value, "x"}]}
          )
        ])

      %{transactional: transactional} = render(ops, pre_model)

      position = Enum.find_index(transactional, &(&1.op == :create_rows))

      assert %{op: :fill_companions, columns: [%{column: "name_$sort", table: "my_app_stop"}]} =
               Enum.at(transactional, position - 1)
    end

    test "rebuilds the target's type before creating rows with a given value the file adds to it",
         %{pre_model: pre_model} do
      with_phase =
        put_in(pre_model, [:entity_types, MyApp.User, :attributes], [
          {:phase, :enum, [values: [:draft], optional: true]}
        ])

      ops = [
        %{
          op: :add_enum_value,
          entity_type: MyApp.User,
          attribute: :phase,
          value: :fresh,
          opts: [],
          line: 5
        },
        %{
          op: :add_relationship,
          entity_type: MyApp.Trip,
          name: :guide,
          type: MyApp.User,
          opts: [backfill: %Value{term: {:create, [phase: {:value, :fresh}]}}],
          line: 7
        }
      ]

      %{transactional: transactional} = render(ops, with_phase)

      assert op_before(transactional, :create_rows) ==
               rebuild("my_app_user", "phase", ["draft", "fresh"])
    end

    test "rebuilds the target's type before creating rows with a default the file adds to it",
         %{pre_model: pre_model} do
      with_phase =
        put_in(pre_model, [:entity_types, MyApp.User, :attributes], [
          {:name, :string, [optional: true]},
          {:phase, :enum, [values: [:draft]]}
        ])

      ops = [
        %{
          op: :add_enum_value,
          entity_type: MyApp.User,
          attribute: :phase,
          value: :fresh,
          opts: [],
          line: 5
        },
        %{
          op: :update_attribute,
          entity_type: MyApp.User,
          name: :phase,
          changes: [default: :fresh],
          line: 6
        },
        %{
          op: :add_relationship,
          entity_type: MyApp.Trip,
          name: :guide,
          type: MyApp.User,
          opts: [backfill: %Value{term: {:create, [name: {:name, [:street]}]}}],
          line: 7
        }
      ]

      %{transactional: transactional} = render(ops, with_phase)

      assert op_before(transactional, :create_rows) ==
               rebuild("my_app_user", "phase", ["draft", "fresh"])
    end

    test "refuses an enum value an op above deletes", %{pre_model: pre_model} do
      ops =
        address_ops([
          added(MyApp.Address, :kind, :enum, values: [:draft, :live]),
          %{
            op: :delete_enum_value,
            entity_type: MyApp.Address,
            attribute: :kind,
            value: :live,
            line: 6
          },
          extract(street: {:name, [:street]}, kind: {:value, :live})
        ])

      assert_raise Hologram.CompileError, ~r/in kind: of its create/, fn ->
        render(ops, pre_model)
      end
    end
  end

  describe "render/2, following the rows of a create backfill" do
    setup do
      pre_model =
        model(%{MyApp.Trip => %{attributes: [{:street, :string, [optional: true]}]}})

      [pre_model: pre_model]
    end

    defp drop_link(entity, name) do
      %{op: :delete_relationship, entity_type: entity, name: name, line: 9}
    end

    defp followed(later_ops, pre_model) do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Address, line: 3},
        added(MyApp.Address, :street, :string, optional: true),
        extract(street: {:name, [:street]})
        | later_ops
      ]

      %{created_rows: created_rows, transactional: transactional} = render(ops, pre_model)

      marks =
        for %{op: :create_rows} = op <- transactional, do: {op.number, op.link_kept}

      {created_rows, marks}
    end

    defp widen(name) do
      %{
        op: :update_relationship,
        entity_type: MyApp.Trip,
        name: name,
        changes: [type: [MyApp.Address], optional: false],
        line: 8
      }
    end

    test "names where they are when nothing below moves them", %{pre_model: pre_model} do
      assert followed([], pre_model) ==
               {[
                  %{
                    link: %{column: "address_id", table: "my_app_trip"},
                    number: 1,
                    pairs_table: nil,
                    target_table: "my_app_address"
                  }
                ], [{1, true}]}
    end

    test "numbers the creates in the file's order", %{pre_model: pre_model} do
      billing = %{extract(street: {:name, [:street]}) | name: :billing}

      {created_rows, marks} =
        followed([billing, drop_link(MyApp.Trip, :address)], pre_model)

      assert created_rows == [
               %{link: nil, number: 1, pairs_table: nil, target_table: "my_app_address"},
               %{
                 link: %{column: "billing_id", table: "my_app_trip"},
                 number: 2,
                 pairs_table: nil,
                 target_table: "my_app_address"
               }
             ]

      assert marks == [{1, false}, {2, true}]
    end

    test "follows renames of both types and of the to-one", %{pre_model: pre_model} do
      later_ops = [
        %{op: :rename_entity_type, from: MyApp.Trip, to: MyApp.Tour, line: 8},
        %{op: :rename_relationship, entity_type: MyApp.Tour, from: :address, to: :stay, line: 9},
        %{op: :rename_entity_type, from: MyApp.Address, to: MyApp.Place, line: 10}
      ]

      assert followed(later_ops, pre_model) ==
               {[
                  %{
                    link: %{column: "stay_id", table: "my_app_tour"},
                    number: 1,
                    pairs_table: nil,
                    target_table: "my_app_place"
                  }
                ], [{1, true}]}
    end

    test "loses a link dropped under a name a rename gave it", %{pre_model: pre_model} do
      later_ops = [
        %{op: :rename_relationship, entity_type: MyApp.Trip, from: :address, to: :stay, line: 8},
        drop_link(MyApp.Trip, :stay)
      ]

      assert followed(later_ops, pre_model) ==
               {[%{link: nil, number: 1, pairs_table: nil, target_table: "my_app_address"}],
                [{1, false}]}
    end

    test "loses a link whose name the file gives a new to-one", %{pre_model: pre_model} do
      again = %{
        op: :add_relationship,
        entity_type: MyApp.Trip,
        name: :address,
        type: MyApp.Address,
        opts: [optional: true],
        line: 10
      }

      assert followed([drop_link(MyApp.Trip, :address), again], pre_model) ==
               {[%{link: nil, number: 1, pairs_table: nil, target_table: "my_app_address"}],
                [{1, false}]}
    end

    test "loses the link and the rows of a target type dropped", %{pre_model: pre_model} do
      later_ops = [
        drop_link(MyApp.Trip, :address),
        %{op: :delete_entity_type, entity_type: MyApp.Address, line: 10}
      ]

      assert followed(later_ops, pre_model) ==
               {[%{link: nil, number: 1, pairs_table: nil, target_table: nil}], [{1, false}]}
    end

    test "loses the link of a source type dropped, and not the rows", %{pre_model: pre_model} do
      later_ops = [%{op: :delete_entity_type, entity_type: MyApp.Trip, line: 10}]

      assert followed(later_ops, pre_model) ==
               {[%{link: nil, number: 1, pairs_table: nil, target_table: "my_app_address"}],
                [{1, false}]}
    end

    test "follows a link the file widens through renames", %{pre_model: pre_model} do
      later_ops = [
        widen(:address),
        %{op: :rename_relationship, entity_type: MyApp.Trip, from: :address, to: :stays, line: 9},
        %{op: :rename_entity_type, from: MyApp.Trip, to: MyApp.Tour, line: 10},
        %{op: :rename_entity_type, from: MyApp.Address, to: MyApp.Place, line: 11}
      ]

      assert followed(later_ops, pre_model) ==
               {[
                  %{
                    link: nil,
                    number: 1,
                    pairs_table: "my_app_tour_stays_$join",
                    target_table: "my_app_place"
                  }
                ], [{1, false}]}
    end

    test "widens a link under the name a rename gave it", %{pre_model: pre_model} do
      later_ops = [
        %{op: :rename_relationship, entity_type: MyApp.Trip, from: :address, to: :stays, line: 8},
        widen(:stays)
      ]

      assert {[%{link: nil, pairs_table: "my_app_trip_stays_$join"}], [{1, false}]} =
               followed(later_ops, pre_model)
    end

    test "leaves out the pairs of another link's widening", %{pre_model: pre_model} do
      billing = %{extract(street: {:name, [:street]}) | name: :billing}

      assert {[%{link: nil, pairs_table: "my_app_trip_address_$join"}, kept],
              [{1, false}, {2, true}]} = followed([billing, widen(:address)], pre_model)

      assert %{link: %{column: "billing_id"}, pairs_table: nil} = kept
    end

    test "loses the pairs of a source type dropped", %{pre_model: pre_model} do
      later_ops = [widen(:address), %{op: :delete_entity_type, entity_type: MyApp.Trip, line: 10}]

      assert {[%{link: nil, pairs_table: nil, target_table: "my_app_address"}], [{1, false}]} =
               followed(later_ops, pre_model)
    end

    test "loses the pairs of a to-many dropped and added again", %{pre_model: pre_model} do
      again = %{
        op: :add_relationship,
        entity_type: MyApp.Trip,
        name: :address,
        type: [MyApp.Address],
        opts: [],
        line: 10
      }

      later_ops = [widen(:address), drop_link(MyApp.Trip, :address), again]

      assert {[%{link: nil, pairs_table: nil}], [{1, false}]} =
               followed(later_ops, pre_model)
    end

    test "loses the pairs of a widened link dropped", %{pre_model: pre_model} do
      assert followed([widen(:address), drop_link(MyApp.Trip, :address)], pre_model) ==
               {[%{link: nil, number: 1, pairs_table: nil, target_table: "my_app_address"}],
                [{1, false}]}
    end
  end

  describe "render/2, a cut leaving a delete apart from its cleanup" do
    setup do
      pre_model =
        model(%{
          MyApp.Place => %{},
          MyApp.Task => %{
            attributes: [{:seats, :integer, []}],
            relationships: [{:place, MyApp.Place, [optional: true]}]
          }
        })

      [pre_model: pre_model]
    end

    test "refuses a deleted target whose inbound relationship goes below the cut", %{
      pre_model: pre_model
    } do
      ops = [
        %{op: :delete_entity_type, entity_type: MyApp.Place, line: 5},
        computed(:copy, {:name, [:seats]}),
        %{op: :delete_relationship, entity_type: MyApp.Task, name: :place, line: 9}
      ]

      assert_raise Hologram.CompileError,
                   ~r/apply apart from the ops around them: add_attribute :copy on MyApp.Task \(line 7\)/,
                   fn -> render(ops, pre_model) end
    end

    test "refuses recreating a target an inbound relationship still points to", %{
      pre_model: pre_model
    } do
      ops = [
        %{op: :delete_entity_type, entity_type: MyApp.Place, line: 5},
        %{op: :create_entity_type, entity_type: MyApp.Place, line: 6}
      ]

      expected_msg =
        "MyApp.Place is deleted and created again in this file while :place on MyApp.Task " <>
          "still targets it - the delete applies apart from the create, so delete the " <>
          "relationship before deleting MyApp.Place, and add it again after creating MyApp.Place"

      assert_raise Hologram.CompileError, expected_msg, fn -> render(ops, pre_model) end
    end

    test "names every recreated target an inbound relationship still points to" do
      pre_model =
        model(%{
          MyApp.Place => %{},
          MyApp.Tag => %{},
          MyApp.Task => %{
            relationships: [
              {:place, MyApp.Place, [optional: true]},
              {:tags, [MyApp.Tag], []}
            ]
          }
        })

      ops = [
        %{op: :delete_entity_type, entity_type: MyApp.Place, line: 5},
        %{op: :delete_entity_type, entity_type: MyApp.Tag, line: 6},
        %{op: :create_entity_type, entity_type: MyApp.Place, line: 7},
        %{op: :create_entity_type, entity_type: MyApp.Tag, line: 8}
      ]

      expected_msg =
        "MyApp.Place is deleted and created again in this file while :place on MyApp.Task " <>
          "still targets it - the delete applies apart from the create, so delete the " <>
          "relationship before deleting MyApp.Place, and add it again after creating " <>
          "MyApp.Place; MyApp.Tag is deleted and created again in this file while :tags on " <>
          "MyApp.Task still targets it - the delete applies apart from the create, so delete " <>
          "the relationship before deleting MyApp.Tag, and add it again after creating MyApp.Tag"

      assert_raise Hologram.CompileError, expected_msg, fn -> render(ops, pre_model) end
    end

    test "names each inbound relationship of a recreated target" do
      pre_model =
        model(%{
          MyApp.Place => %{},
          MyApp.Task => %{
            relationships: [
              {:home, MyApp.Place, [optional: true]},
              {:place, MyApp.Place, [optional: true]}
            ]
          }
        })

      ops = [
        %{op: :delete_entity_type, entity_type: MyApp.Place, line: 5},
        %{op: :create_entity_type, entity_type: MyApp.Place, line: 6}
      ]

      expected_msg =
        "MyApp.Place is deleted and created again in this file while :home on MyApp.Task, " <>
          ":place on MyApp.Task still target it - the delete applies apart from the create, " <>
          "so delete the relationships before deleting MyApp.Place, and add them again after " <>
          "creating MyApp.Place"

      assert_raise Hologram.CompileError, expected_msg, fn -> render(ops, pre_model) end
    end

    test "accepts the recreate with the inbound relationship deleted and added again", %{
      pre_model: pre_model
    } do
      ops = [
        %{op: :delete_relationship, entity_type: MyApp.Task, name: :place, line: 5},
        %{op: :delete_entity_type, entity_type: MyApp.Place, line: 6},
        %{op: :create_entity_type, entity_type: MyApp.Place, line: 7},
        %{
          op: :add_relationship,
          entity_type: MyApp.Task,
          name: :place,
          type: MyApp.Place,
          opts: [optional: true],
          line: 8
        }
      ]

      assert %{transactional: _transactional} = render(ops, pre_model)
    end

    test "accepts the same file with the cleanup moved above the cut", %{pre_model: pre_model} do
      ops = [
        %{op: :delete_relationship, entity_type: MyApp.Task, name: :place, line: 5},
        %{op: :delete_entity_type, entity_type: MyApp.Place, line: 6},
        computed(:copy, {:name, [:seats]})
      ]

      assert %{transactional: _transactional} = render(ops, pre_model)
    end

    # The grant delete applies above the cut, so the store is empty when the change below it
    # re-points the store's references.
    test "accepts a user entity type change below the cut its grant deletes sit above" do
      pre_model =
        model(%{
          UserEntity => %{},
          MyApp.Member => %{},
          MyApp.Task => %{attributes: [{:seats, :integer, []}]}
        })

      ops = [
        %{op: :delete_role_grants, line: 5},
        computed(:copy, {:name, [:seats]}),
        %{op: :set_user_entity_type, entity_type: MyApp.Member, line: 9}
      ]

      assert %{transactional: _transactional} = render(ops, pre_model)

      reversed = [Enum.at(ops, 2), Enum.at(ops, 1), Enum.at(ops, 0)]

      assert_raise Hologram.CompileError, ~r/apply apart from the ops around them/, fn ->
        render(reversed, pre_model)
      end
    end

    test "refuses a computed add above the delete of the to-one holding its column", %{
      pre_model: pre_model
    } do
      ops = [
        computed(:place_id, {:name, [:seats]}),
        %{op: :delete_relationship, entity_type: MyApp.Task, name: :place, line: 9}
      ]

      assert_raise Hologram.CompileError,
                   ~r/apply apart from the ops around them: add_attribute :place_id.*colliding/s,
                   fn -> render(ops, pre_model) end

      assert %{transactional: _transactional} = render(Enum.reverse(ops), pre_model)
    end

    test "names every cut, since any of them may part the pair" do
      pre_model =
        model(%{
          UserEntity => %{},
          MyApp.Member => %{},
          MyApp.Task => %{attributes: [{:seats, :integer, []}]}
        })

      ops = [
        %{op: :set_user_entity_type, entity_type: MyApp.Member, line: 5},
        computed(:copy, {:name, [:seats]}, [optional: true], 7),
        %{op: :delete_role_grants, line: 9},
        computed(:other, {:name, [:seats]}, [optional: true], 11)
      ]

      assert_raise Hologram.CompileError, ~r/:copy on MyApp.Task \(line 7\), .*\(line 11\)/, fn ->
        render(ops, pre_model)
      end
    end

    test "refuses a relationship above a cut whose target is created below it", %{
      pre_model: pre_model
    } do
      add_zone = %{
        op: :add_relationship,
        entity_type: MyApp.Task,
        name: :zone,
        type: MyApp.Zone,
        opts: [optional: true],
        line: 5
      }

      create_zone = %{op: :create_entity_type, entity_type: MyApp.Zone, line: 9}
      fill = computed(:copy, {:name, [:seats]})

      assert_raise Hologram.CompileError, ~r/:zone on MyApp.Task targets MyApp.Zone/, fn ->
        render([add_zone, fill, create_zone], pre_model)
      end

      assert %{transactional: _transactional} =
               render([create_zone, add_zone, fill], pre_model)
    end

    test "rebuilds an enum before filling a default the file adds to it after a cut", %{
      pre_model: pre_model
    } do
      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :grade,
          type: :enum,
          opts: [values: [:a], optional: true],
          line: 3
        },
        computed(:copy, {:name, [:seats]}),
        %{
          op: :add_enum_value,
          entity_type: MyApp.Task,
          attribute: :grade,
          value: :fresh,
          opts: [],
          line: 8
        },
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :grade,
          changes: [optional: false, default: :fresh],
          line: 9
        }
      ]

      %{transactional: transactional} = render(ops, pre_model)

      assert op_before(transactional, :alter_column) ==
               rebuild_for_nulls("my_app_task", "grade", ["a", "fresh"])
    end

    test "marks a tightening filling a value the file adds below a cut" do
      pre_model =
        model(%{
          MyApp.Task => %{
            attributes: [
              {:grade, :enum, [optional: true, values: [:a]]},
              {:seats, :integer, [optional: true]}
            ]
          }
        })

      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :grade,
          changes: [optional: false, default: :fresh],
          line: 3
        },
        computed(:copy, {:name, [:seats]}),
        %{
          op: :add_enum_value,
          entity_type: MyApp.Task,
          attribute: :grade,
          value: :fresh,
          opts: [],
          line: 8
        }
      ]

      %{transactional: rendered} = render(ops, pre_model)

      assert %{default_held: false, fill: "fresh"} =
               Enum.find(rendered, &(&1.op == :alter_column and &1.column == "grade"))
    end

    test "marks a tightening filling a value the file adds below a rename" do
      pre_model =
        model(%{
          MyApp.Task => %{
            attributes: [
              {:grade, :enum, [optional: true, values: [:a]]},
              {:seats, :integer, [optional: true]}
            ]
          }
        })

      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :grade,
          changes: [optional: false, default: :fresh],
          line: 3
        },
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :seats, to: :places, line: 4},
        %{
          op: :add_enum_value,
          entity_type: MyApp.Task,
          attribute: :grade,
          value: :fresh,
          opts: [],
          line: 5
        }
      ]

      %{transactional: rendered} = render(ops, pre_model)

      assert %{default_held: false, fill: "fresh"} =
               Enum.find(rendered, &(&1.op == :alter_column and &1.column == "grade"))
    end

    test "passes a fill of a value whose label a later rename frees and an add takes" do
      pre_model =
        model(%{
          MyApp.Task => %{
            attributes: [
              {:grade, :enum, [optional: true, values: [:a, :b]]},
              {:seats, :integer, [optional: true]}
            ]
          }
        })

      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :grade,
          changes: [optional: false, default: :a],
          line: 3
        },
        computed(:copy, {:name, [:seats]}),
        %{
          op: :rename_enum_value,
          entity_type: MyApp.Task,
          attribute: :grade,
          from: :a,
          to: :z,
          line: 8
        },
        %{
          op: :add_enum_value,
          entity_type: MyApp.Task,
          attribute: :grade,
          value: :a,
          opts: [],
          line: 9
        }
      ]

      assert %{transactional: _transactional} = render(ops, pre_model)
    end

    test "refuses a required add filling a value the file adds below a cut" do
      pre_model =
        model(%{MyApp.Task => %{attributes: [{:seats, :integer, [optional: true]}]}})

      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :grade,
          type: :enum,
          opts: [default: :fresh, values: [:a]],
          line: 3
        },
        computed(:copy, {:name, [:seats]}),
        %{
          op: :add_enum_value,
          entity_type: MyApp.Task,
          attribute: :grade,
          value: :fresh,
          opts: [],
          line: 8
        }
      ]

      expected_msg =
        ~s(the default "fresh" of column "grade" on table "my_app_task" is an enum value ) <>
          "its type doesn't hold yet when the column fills - list the value in the values: of " <>
          "the op adding the attribute, and drop the op adding it to the type further down - " <>
          "or, when a rename further down gives the value its label, list the label in place " <>
          "of the value renamed and drop the rename"

      assert_raise Hologram.CompileError, expected_msg, fn -> render(ops, pre_model) end
    end

    test "refuses a required add filling a label a rename gives a value below a cut" do
      pre_model =
        model(%{MyApp.Task => %{attributes: [{:seats, :integer, [optional: true]}]}})

      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :grade,
          type: :enum,
          opts: [default: :live, values: [:draft]],
          line: 3
        },
        %{
          op: :rename_enum_value,
          entity_type: MyApp.Task,
          attribute: :grade,
          from: :draft,
          to: :live,
          line: 8
        }
      ]

      expected_msg =
        ~s(the default "live" of column "grade" on table "my_app_task" is an enum value ) <>
          "its type doesn't hold yet when the column fills - list the value in the values: of " <>
          "the op adding the attribute, and drop the op adding it to the type further down - " <>
          "or, when a rename further down gives the value its label, list the label in place " <>
          "of the value renamed and drop the rename"

      assert_raise Hologram.CompileError, expected_msg, fn -> render(ops, pre_model) end
    end

    test "accepts the same add with the renamed value's label listed in its values" do
      pre_model =
        model(%{MyApp.Task => %{attributes: [{:seats, :integer, [optional: true]}]}})

      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :grade,
          type: :enum,
          opts: [default: :live, values: [:live]],
          line: 3
        }
      ]

      assert %{transactional: _transactional} = render(ops, pre_model)
    end

    test "accepts the same add with the value listed in its values" do
      pre_model =
        model(%{MyApp.Task => %{attributes: [{:seats, :integer, [optional: true]}]}})

      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :grade,
          type: :enum,
          opts: [default: :fresh, values: [:a, :fresh]],
          line: 3
        },
        computed(:copy, {:name, [:seats]})
      ]

      assert %{transactional: _transactional} = render(ops, pre_model)
    end
  end

  describe "render/2, deleting and adding one name in a file" do
    setup do
      pre_model =
        model(%{
          MyApp.Place => %{},
          MyApp.Task => %{
            attributes: [{:kind, :enum, [values: [:a, :b]]}, {:title, :string, []}],
            relationships: [{:place, MyApp.Place, [optional: true]}, {:tags, [MyApp.Place], []}]
          }
        })

      [pre_model: pre_model]
    end

    defp delete(kind, name), do: %{op: kind, entity_type: MyApp.Task, name: name, line: 5}

    defp add_member(kind, name, type, opts) do
      %{op: kind, entity_type: MyApp.Task, name: name, type: type, opts: opts, line: 6}
    end

    test "drops the attribute's column and adds a new one", %{pre_model: pre_model} do
      ops = [
        delete(:delete_attribute, :title),
        add_member(:add_attribute, :title, :string, optional: true, backfill: "new")
      ]

      %{transactional: transactional} = render(ops, pre_model)
      changes = for %{op: op, column: "title"} = change <- transactional, do: {op, change}

      assert [{:drop_column, _dropped}, {:add_column, %{backfill: "new"}}] = changes
    end

    test "drops an enum's type along with its column", %{pre_model: pre_model} do
      ops = [
        delete(:delete_attribute, :kind),
        add_member(:add_attribute, :kind, :enum, values: [:a, :b, :c], optional: true)
      ]

      transactional = render(ops, pre_model).transactional
      kinds = op_kinds(transactional)

      changes =
        for %{op: op, enum_type: "my_app_task_kind_$enum"} <- transactional,
            op in [:create_enum_type, :drop_enum_type],
            do: op

      assert changes == [:drop_enum_type, :create_enum_type]
      refute :add_enum_value in kinds
      refute :alter_column in kinds
    end

    test "drops a to-one's column and adds a new one", %{pre_model: pre_model} do
      ops = [
        delete(:delete_relationship, :place),
        add_member(:add_relationship, :place, MyApp.Place, optional: true)
      ]

      changes =
        for %{op: op, column: "place_id"} <- render(ops, pre_model).transactional,
            op in [:add_column, :drop_column],
            do: op

      assert changes == [:drop_column, :add_column]
    end

    test "drops a to-many's join table and creates a new one", %{pre_model: pre_model} do
      ops = [
        delete(:delete_relationship, :tags),
        add_member(:add_relationship, :tags, [MyApp.Place], [])
      ]

      changes =
        for %{op: op, table: "my_app_task_tags_$join"} <- render(ops, pre_model).transactional,
            op in [:create_table, :drop_table],
            do: op

      assert changes == [:drop_table, :create_table]
    end

    test "treats an attribute taking a deleted to-one's column as the same name", %{
      pre_model: pre_model
    } do
      ops = [
        delete(:delete_relationship, :place),
        add_member(:add_attribute, :place_id, :uuid, optional: true)
      ]

      changes =
        for %{op: op, column: "place_id"} <- render(ops, pre_model).transactional, do: op

      assert changes == [:drop_column, :add_column]
    end

    test "drops a recreated entity's table" do
      pre_model = model(%{MyApp.Place => %{attributes: [{:name, :string, []}]}})

      ops = [
        %{op: :delete_entity_type, entity_type: MyApp.Place, line: 5},
        %{op: :create_entity_type, entity_type: MyApp.Place, line: 6},
        %{
          op: :add_attribute,
          entity_type: MyApp.Place,
          name: :name,
          type: :string,
          opts: [optional: true],
          line: 7
        }
      ]

      assert [:drop_table, :create_table] =
               ops
               |> render(pre_model)
               |> Map.fetch!(:transactional)
               |> op_kinds()
               |> Enum.filter(&(&1 in [:drop_table, :create_table]))
    end

    test "drops and adds a shared column with the add written above the delete", %{
      pre_model: pre_model
    } do
      ops = [
        add_member(:add_attribute, :place_id, :uuid,
          optional: true,
          backfill: "018f0000-0000-7000-8000-000000000000"
        ),
        delete(:delete_relationship, :place)
      ]

      changes =
        for %{op: op, column: "place_id"} <- render(ops, pre_model).transactional,
            op in [:add_column, :alter_column, :drop_column],
            do: op

      assert changes == [:drop_column, :add_column]
    end

    test "finds the column of a to-one whose long name the mapper shortens" do
      long_name =
        "a"
        |> String.duplicate(61)
        # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
        |> String.to_atom()

      place = {long_name, MyApp.Place, [optional: true]}

      pre_model =
        model(%{MyApp.Place => %{}, MyApp.Task => %{relationships: [place]}})

      column =
        pre_model
        |> Mapper.derive_from_model!()
        |> Map.fetch!(MyApp.Task)
        |> Map.fetch!(:columns)
        |> Enum.find(&(&1.source == {:relationship, long_name}))
        |> Map.fetch!(:name)

      refute column == "#{long_name}_id"

      ops = [
        delete(:delete_relationship, long_name),
        # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
        add_member(:add_attribute, String.to_atom(column), :uuid, optional: true)
      ]

      changes =
        for %{op: op, column: ^column} <- render(ops, pre_model).transactional,
            op in [:add_column, :alter_column, :drop_column],
            do: op

      assert changes == [:drop_column, :add_column]
    end

    test "doesn't take a to-many for the holder of a column named like it", %{
      pre_model: pre_model
    } do
      above = [
        add_member(:add_attribute, :tags_id, :uuid, optional: true),
        delete(:delete_relationship, :tags)
      ]

      below = Enum.reverse(above)

      for ops <- [above, below] do
        kinds = op_kinds(render(ops, pre_model).transactional)

        assert :add_column in kinds
        assert :drop_table in kinds
      end
    end

    test "drops the table of an entity type another takes the table name of" do
      pre_model = model(%{MyApp.TaskItem => %{attributes: [{:name, :string, []}]}})

      ops = [
        %{op: :delete_entity_type, entity_type: MyApp.TaskItem, line: 5},
        %{op: :create_entity_type, entity_type: MyApp.Task.Item, line: 6},
        %{
          op: :add_attribute,
          entity_type: MyApp.Task.Item,
          name: :name,
          type: :string,
          opts: [optional: true],
          line: 7
        }
      ]

      kinds = op_kinds(render(ops, pre_model).transactional)

      assert Enum.filter(kinds, &(&1 in [:alter_column, :create_table, :drop_table])) ==
               [:drop_table, :create_table]

      assert_raise Hologram.CompileError, ~r/apply apart from the ops around them/, fn ->
        render([Enum.at(ops, 1), Enum.at(ops, 2), Enum.at(ops, 0)], pre_model)
      end
    end

    test "drops a join table another entity type's to-many takes the name of" do
      pre_model =
        model(%{
          MyApp.Tag => %{},
          MyApp.Task => %{relationships: [{:item_tags, [MyApp.Tag], []}]},
          MyApp.Task.Item => %{}
        })

      ops = [
        %{op: :delete_relationship, entity_type: MyApp.Task, name: :item_tags, line: 5},
        %{
          op: :add_relationship,
          entity_type: MyApp.Task.Item,
          name: :tags,
          type: [MyApp.Tag],
          opts: [],
          line: 6
        }
      ]

      changes =
        for %{op: op, table: "my_app_task_item_tags_$join"} <-
              render(ops, pre_model).transactional,
            op in [:create_table, :drop_table],
            do: op

      assert changes == [:drop_table, :create_table]
    end

    test "leaves a delete and an add of different names in one chunk", %{pre_model: pre_model} do
      ops = [
        add_member(:add_attribute, :subtitle, :string, optional: true),
        delete(:delete_attribute, :title)
      ]

      # One chunk's diff drops before it adds, while chunks apart would keep the add first.
      assert op_kinds(render(ops, pre_model).transactional) ==
               List.duplicate(:drop_column, 3) ++ List.duplicate(:add_column, 3)
    end
  end

  describe "render/2, a constant fill of an enum value the file deletes" do
    setup do
      [pre_model: model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})]
    end

    defp filled_phase(values) do
      %{
        op: :add_attribute,
        entity_type: MyApp.Task,
        name: :phase,
        type: :enum,
        opts: [values: values, backfill: :live],
        line: 5
      }
    end

    defp phase_value_op(kind, value) do
      %{op: kind, entity_type: MyApp.Task, attribute: :phase, value: value, opts: [], line: 6}
    end

    test "refuses a backfill of an added member whose value the file deletes after it", %{
      pre_model: pre_model
    } do
      ops = [filled_phase([:draft, :live]), phase_value_op(:delete_enum_value, :live)]

      error = assert_raise Hologram.CompileError, fn -> render(ops, pre_model) end

      assert error.message ==
               ~s(the value "live" filling column "phase" on table "my_app_task" is an enum ) <>
                 "value this file deletes from its type, which no longer holds it where the " <>
                 "fill runs, so the fill would fail on every row - fill with a value the type " <>
                 "keeps, or keep the value"
    end

    test "leaves a tightening's default to where it fills rows, after the file rebuilds its type" do
      pre_model =
        model(%{
          MyApp.Task => %{
            attributes: [
              {:grade, :enum, [optional: true, values: [:a, :b]]},
              {:seats, :integer, [optional: true]}
            ]
          }
        })

      ops = [
        %{op: :delete_enum_value, entity_type: MyApp.Task, attribute: :grade, value: :b, line: 2},
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :grade,
          changes: [optional: false, default: :fresh],
          line: 3
        },
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :seats, to: :places, line: 4},
        %{
          op: :add_enum_value,
          entity_type: MyApp.Task,
          attribute: :grade,
          value: :fresh,
          opts: [],
          line: 5
        }
      ]

      %{transactional: rendered} = render(ops, pre_model)

      assert %{default_held: false, fill: "fresh"} =
               Enum.find(rendered, &(&1.op == :alter_column and &1.column == "grade"))
    end

    test "keeps a backfill whose value the file deletes and adds back", %{pre_model: pre_model} do
      ops = [
        filled_phase([:draft, :live]),
        phase_value_op(:delete_enum_value, :live),
        phase_value_op(:add_enum_value, :live)
      ]

      assert [%{op: :create_enum_type, values: values}, %{op: :add_column, backfill: "live"}] =
               render(ops, pre_model).transactional

      assert "live" in values
    end

    test "keeps a backfill whose value the file renames after it", %{pre_model: pre_model} do
      ops = [
        filled_phase([:draft, :live]),
        %{
          op: :rename_enum_value,
          entity_type: MyApp.Task,
          attribute: :phase,
          from: :live,
          to: :on,
          line: 6
        }
      ]

      assert [_create, %{op: :add_column, backfill: "live"}, %{op: :rename_enum_value}] =
               render(ops, pre_model).transactional
    end
  end

  describe "render/2, a fill using an enum value the file adds" do
    setup do
      pre_model =
        model(%{
          MyApp.Task => %{
            attributes: [
              {:kind, :enum, [values: [:draft, :live]]},
              {:state, :enum, [values: [:draft, :fresh]]}
            ]
          }
        })

      [pre_model: pre_model]
    end

    defp add_value(attribute, value) do
      %{
        op: :add_enum_value,
        entity_type: MyApp.Task,
        attribute: attribute,
        value: value,
        opts: [],
        line: 5
      }
    end

    defp enum_fill(name, term, values) do
      %{
        op: :add_attribute,
        entity_type: MyApp.Task,
        name: name,
        type: :enum,
        opts: [values: values, optional: true, backfill: %Value{term: term}],
        line: 7
      }
    end

    defp rename_attribute(from, to) do
      %{op: :rename_attribute, entity_type: MyApp.Task, from: from, to: to, line: 6}
    end

    test "rebuilds the type before a fill holding a literal of the added value", %{
      pre_model: pre_model
    } do
      ops = [
        add_value(:kind, :fresh),
        enum_fill(
          :copy,
          {:coalesce, [{:name, [:kind]}, {:value, :fresh}]},
          [:draft, :live, :fresh]
        )
      ]

      %{transactional: transactional} = render(ops, pre_model)

      assert op_kinds(transactional) ==
               [:add_enum_value, :create_enum_type, :add_column, :rebuild_enum_type, :fill_column]

      assert op_before(transactional, :fill_column) ==
               rebuild("my_app_task", "kind", ["draft", "live", "fresh"])
    end

    test "follows a value renamed after its add", %{pre_model: pre_model} do
      ops = [
        add_value(:kind, :temp),
        %{
          op: :rename_enum_value,
          entity_type: MyApp.Task,
          attribute: :kind,
          from: :temp,
          to: :fresh,
          line: 6
        },
        enum_fill(:copy, {:coalesce, [{:name, [:kind]}, {:value, :fresh}]}, [
          :draft,
          :live,
          :fresh
        ])
      ]

      %{transactional: transactional} = render(ops, pre_model)

      assert op_before(transactional, :fill_column) ==
               rebuild("my_app_task", "kind", ["draft", "live", "fresh"])
    end

    test "follows the type through an attribute rename", %{pre_model: pre_model} do
      ops = [
        add_value(:kind, :fresh),
        rename_attribute(:kind, :sort),
        enum_fill(:copy, {:coalesce, [{:name, [:sort]}, {:value, :fresh}]}, [
          :draft,
          :live,
          :fresh
        ])
      ]

      %{transactional: transactional} = render(ops, pre_model)

      assert op_before(transactional, :fill_column) ==
               rebuild("my_app_task", "sort", ["draft", "live", "fresh"])
    end

    test "rebuilds the type for a value added after a rename split the type's own chunk", %{
      pre_model: pre_model
    } do
      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :grade,
          type: :enum,
          opts: [values: [:a], optional: true],
          line: 3
        },
        rename_attribute(:state, :status),
        add_value(:grade, :fresh),
        enum_fill(:copy, {:coalesce, [{:name, [:grade]}, {:value, :fresh}]}, [:a, :fresh])
      ]

      %{transactional: transactional} = render(ops, pre_model)

      assert op_before(transactional, :fill_column) ==
               rebuild("my_app_task", "grade", ["a", "fresh"])
    end

    test "accepts a value on a type the same chunk created", %{pre_model: pre_model} do
      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :grade,
          type: :enum,
          opts: [values: [:a], optional: true],
          line: 3
        },
        add_value(:grade, :fresh),
        enum_fill(:copy, {:coalesce, [{:name, [:grade]}, {:value, :fresh}]}, [:a, :fresh])
      ]

      refute :rebuild_enum_type in op_kinds(render(ops, pre_model).transactional)
    end

    test "rebuilds the type before a constant tightening using the added value" do
      pre_model =
        model(%{
          MyApp.Task => %{attributes: [{:kind, :enum, [optional: true, values: [:draft]]}]}
        })

      ops = [
        add_value(:kind, :fresh),
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :kind,
          changes: [optional: false, backfill: :fresh],
          line: 7
        }
      ]

      assert [
               %{op: :add_enum_value},
               rebuild,
               %{op: :alter_column, column: "kind", fill: "fresh"}
             ] = render(ops, pre_model).transactional

      assert rebuild == rebuild_for_nulls("my_app_task", "kind", ["draft", "fresh"])
    end

    test "rebuilds a standing type before a copy into it that can hold the added value" do
      pre_model =
        model(%{
          MyApp.Task => %{
            attributes: [
              {:grade, :enum, [optional: true, values: [:a]]},
              {:kind, :enum, [values: [:a, :fresh]]}
            ]
          }
        })

      ops = [
        add_value(:grade, :fresh),
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :grade,
          changes: [optional: false, backfill: %Value{term: {:name, [:kind]}}],
          line: 7
        }
      ]

      assert [
               %{op: :add_enum_value},
               rebuild,
               %{op: :fill_column, column: "grade"},
               %{op: :alter_column, column: "grade"}
             ] = render(ops, pre_model).transactional

      assert rebuild == rebuild_for_nulls("my_app_task", "grade", ["a", "fresh"])
    end

    test "accepts a value a rebuild has carried into a new type", %{pre_model: pre_model} do
      # The rename cuts the chunk, so the add runs as its own step before the rebuild.
      ops = [
        add_value(:kind, :fresh),
        rename_attribute(:state, :phase),
        %{
          op: :reorder_enum_values,
          entity_type: MyApp.Task,
          attribute: :kind,
          values: [:fresh, :live, :draft],
          line: 6
        },
        enum_fill(:copy, {:coalesce, [{:name, [:kind]}, {:value, :fresh}]}, [
          :draft,
          :live,
          :fresh
        ])
      ]

      kinds = op_kinds(render(ops, pre_model).transactional)

      assert Enum.filter(kinds, &(&1 in [:add_enum_value, :rebuild_enum_type, :fill_column])) ==
               [:add_enum_value, :rebuild_enum_type, :fill_column]
    end

    test "accepts a value that was on the type already", %{pre_model: pre_model} do
      ops = [
        add_value(:kind, :fresh),
        enum_fill(:copy, {:coalesce, [{:name, [:kind]}, {:value, :live}]}, [
          :draft,
          :live,
          :fresh
        ])
      ]

      refute :rebuild_enum_type in op_kinds(render(ops, pre_model).transactional)
    end

    test "rebuilds nothing for an added value no op uses", %{pre_model: pre_model} do
      assert op_kinds(render([add_value(:kind, :fresh)], pre_model).transactional) ==
               [:add_enum_value]
    end
  end

  describe "render/2, a backfill on a tightening" do
    setup do
      pre_model =
        model(%{
          MyApp.Task => %{
            attributes: [
              {:notes, :string, [optional: true]},
              {:rank, :integer, [optional: true]}
            ]
          }
        })

      [pre_model: pre_model]
    end

    defp tighten(name, backfill, line \\ 7) do
      %{
        op: :update_attribute,
        entity_type: MyApp.Task,
        name: name,
        changes: [optional: false, backfill: backfill],
        line: line
      }
    end

    test "stamps a constant as the fill, naming the companions", %{pre_model: pre_model} do
      %{transactional: [alter]} = render([tighten(:notes, "none")], pre_model)

      assert %{
               op: :alter_column,
               column: "notes",
               fill: "none",
               fill_source: :backfill,
               fill_companions: [sort_key: "notes_$sort", search_key: "notes_$search"]
             } = alter
    end

    test "wins over the declared default", %{pre_model: pre_model} do
      op = put_in(tighten(:notes, "none").changes[:default], "other")

      assert %{transactional: [%{fill: "none"}]} = render([op], pre_model)
    end

    test "fills the rows holding nil before a computed tightening", %{pre_model: pre_model} do
      op = tighten(:notes, %Value{term: {:coalesce, [{:name, [:notes]}, {:value, ""}]}})

      assert %{transactional: [fill, alter]} = render([op], pre_model)

      assert %{
               op: :fill_column,
               column: "notes",
               companions: [sort_key: "notes_$sort", search_key: "notes_$search"],
               nulls_only: true,
               required: true
             } = fill

      assert %{op: :alter_column, column: "notes", filled: true} = alter
      refute Map.has_key?(alter, :fill)
    end

    test "names the tables a computed tightening reads" do
      pre_model =
        model(%{
          MyApp.Task => %{
            attributes: [{:notes, :string, [optional: true]}],
            relationships: [{:owner, MyApp.User, [optional: true]}]
          },
          MyApp.User => %{attributes: [{:name, :string, []}]}
        })

      op = tighten(:notes, %Value{term: {:name, [:owner, :name]}})

      assert %{transactional: [%{op: :fill_column, reads: ["my_app_user"]}, _alter]} =
               render([op], pre_model)
    end

    test "fills a relationship whose op states the target it has" do
      pre_model =
        model(%{
          MyApp.Task => %{
            relationships: [
              {:creator, MyApp.User, []},
              {:owner, MyApp.User, [optional: true]}
            ]
          },
          MyApp.User => %{}
        })

      tighten = fn backfill ->
        %{
          op: :update_relationship,
          entity_type: MyApp.Task,
          name: :owner,
          changes: [type: MyApp.User, optional: false, backfill: backfill],
          line: 3
        }
      end

      id = "02wLIRxqmq3AUo6vl2OW36"

      assert %{transactional: [%{op: :alter_column, fill: <<_id::128>>, fill_source: :backfill}]} =
               render([tighten.(id)], pre_model)

      computed = tighten.(%Value{term: {:name, [:creator_id]}})

      assert %{transactional: [%{op: :fill_column, column: "owner_id"}, alter]} =
               render([computed], pre_model)

      assert %{op: :alter_column, column: "owner_id", filled: true} = alter
    end

    test "renders an attribute cast in a chunk led by a relationship change as no retarget" do
      pre_model =
        model(%{
          MyApp.Task => %{
            attributes: [{:seats, :integer, []}],
            relationships: [{:owner, MyApp.User, [optional: true]}]
          },
          MyApp.User => %{}
        })

      ops = [
        %{
          op: :update_relationship,
          entity_type: MyApp.Task,
          name: :owner,
          changes: [optional: false],
          line: 3
        },
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :seats,
          changes: [type: :string],
          line: 4
        },
        %{op: :create_entity_type, entity_type: MyApp.Place, line: 5}
      ]

      %{transactional: transactional} = render(ops, pre_model)

      assert %{op: :create_table} = Enum.find(transactional, &(&1[:table] == "my_app_place"))

      assert %{after: %{null: false}} =
               Enum.find(transactional, &(&1.op == :alter_column and &1.column == "owner_id"))

      assert %{after: %{type: "text"}} =
               Enum.find(transactional, &(&1.op == :alter_column and &1.column == "seats"))
    end

    test "renders a required retarget widened by the next op, which drops the column" do
      pre_model =
        model(%{
          MyApp.Admin => %{},
          MyApp.Task => %{relationships: [{:reviewer, MyApp.User, [optional: true]}]},
          MyApp.User => %{}
        })

      update = fn changes, line ->
        %{
          op: :update_relationship,
          entity_type: MyApp.Task,
          name: :reviewer,
          changes: changes,
          line: line
        }
      end

      ops = [
        update.([type: MyApp.Admin, optional: false], 3),
        update.([type: [MyApp.Admin]], 4)
      ]

      %{transactional: transactional} = render(ops, pre_model)

      assert [
               %{op: :drop_foreign_key, table: "my_app_task"},
               %{op: :alter_column, column: "reviewer_id", after: %{null: false}},
               %{op: :add_foreign_key, column: "reviewer_id", references: "my_app_admin"},
               %{op: :create_table, table: "my_app_task_reviewer_$join"},
               %{op: :add_foreign_key, column: "source_id", references: "my_app_task"},
               %{op: :add_foreign_key, column: "target_id", references: "my_app_admin"},
               %{
                 op: :widen_to_many,
                 column: "reviewer_id",
                 join_table: "my_app_task_reviewer_$join"
               },
               %{op: :drop_foreign_key, constraint: "my_app_task_reviewer_id_$fk"},
               %{op: :drop_column, table: "my_app_task", column: "reviewer_id", revisions: true}
             ] = transactional
    end

    test "keeps a constant tightening apart from a type change beside it", %{
      pre_model: pre_model
    } do
      update = %{
        op: :update_attribute,
        entity_type: MyApp.Task,
        name: :rank,
        changes: [type: :string],
        line: 6
      }

      %{transactional: ops} = render([update, tighten(:rank, "0")], pre_model)

      assert [
               %{op: :alter_column, before: %{type: "int8"}, after: %{type: "text", null: true}},
               %{op: :alter_column, before: %{type: "text"}, fill: "0"}
             ] = Enum.filter(ops, &(&1.op == :alter_column))
    end
  end

  describe "render/2, an added relationship's options" do
    setup do
      pre_model =
        model(%{
          MyApp.Task => %{
            attributes: [{:notes, :string, [optional: true]}],
            relationships: [{:owner, MyApp.Task, [optional: true]}]
          }
        })

      [pre_model: pre_model]
    end

    test "still renders an added relationship whose options are a map", %{pre_model: pre_model} do
      op = %{
        op: :add_relationship,
        entity_type: MyApp.Task,
        name: :parent,
        type: MyApp.Task,
        opts: %{optional: true},
        line: 7
      }

      assert %{
               transactional: [
                 %{op: :add_column, column: "parent_id", definition: %{null: true}} | _rest
               ]
             } = render([op], pre_model)
    end

    test "still renders a constant one on an added attribute", %{pre_model: pre_model} do
      op = %{
        op: :add_attribute,
        entity_type: MyApp.Task,
        name: :summary,
        type: :string,
        opts: [backfill: "none"],
        line: 7
      }

      assert %{transactional: [%{op: :add_column, backfill: "none"} | _rest]} =
               render([op], pre_model)
    end
  end

  describe "render/2, old_clients_get" do
    test "gives the statements each op gives without it" do
      pre_model =
        model(%{
          MyApp.Comment => %{attributes: [{:text, :string, []}]},
          MyApp.Task => %{
            attributes: [
              {:notes, :string, []},
              {:status, :enum, [values: [:done, :todo]]},
              {:title, :string, []}
            ],
            relationships: [
              {:creator, MyApp.Comment, []},
              {:owner, MyApp.Comment, []},
              {:tags, [MyApp.Comment], []}
            ]
          }
        })

      task_op = fn kind, fields ->
        Map.merge(%{op: kind, entity_type: MyApp.Task, line: 3}, fields)
      end

      for {op, key, value} <- [
            {task_op.(:add_enum_value, %{attribute: :status, value: :in_review, opts: []}), :opts,
             :todo},
            {task_op.(:delete_attribute, %{name: :title}), :opts,
             %Value{term: {:name, [:notes]}}},
            {task_op.(:delete_relationship, %{name: :owner}), :opts,
             %Value{term: {:name, [:creator_id]}}},
            {task_op.(:delete_relationship, %{name: :tags}), :opts, []},
            {task_op.(:update_attribute, %{name: :notes, changes: [optional: true]}), :changes,
             %Value{term: {:name, [:title]}}},
            {task_op.(:update_relationship, %{name: :creator, changes: [optional: true]}),
             :changes, %Value{term: {:name, [:owner_id]}}},
            {%{op: :delete_entity_type, entity_type: MyApp.Comment, line: 3}, :opts, []}
          ] do
        pre_model =
          if op.op == :delete_entity_type,
            do: put_in(pre_model.entity_types[MyApp.Task].relationships, []),
            else: pre_model

        with_option =
          Map.update(op, key, [old_clients_get: value], &[{:old_clients_get, value} | &1])

        bare = render([op], pre_model)

        assert bare != render([], pre_model)
        assert render([with_option], pre_model) == bare
      end
    end

    test "refuses a value old clients can't be given" do
      pre_model = model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})

      op = %{
        op: :delete_attribute,
        entity_type: MyApp.Task,
        name: :title,
        opts: [old_clients_get: 5],
        line: 3
      }

      expected_msg =
        "the old_clients_get of :title on MyApp.Task (line 3) holds 5, which isn't a value of " <>
          "type :string"

      assert_error Hologram.CompileError, expected_msg, fn -> render([op], pre_model) end
    end
  end

  describe "render/2, a replaced key whose columns the file writes" do
    setup do
      pre_model =
        model(%{
          MyApp.Task => %{
            attributes: [
              {:grade, :enum, [values: [:a, :b]]},
              {:kind, :string, []},
              {:seats, :integer, []},
              {:slug, :string, [optional: true]}
            ],
            uniques: [{[:kind, :slug], []}, {[:grade, :seats], []}]
          },
          MyApp.User => %{
            attributes: [{:handle, :string, []}, {:name, :string, []}],
            uniques: [{[:handle, :name], []}]
          }
        })

      [pre_model: pre_model]
    end

    defp loosened_key_ops(later_ops) do
      [
        %{op: :delete_unique, entity_type: MyApp.Task, fields: [:kind, :slug], line: 3},
        %{
          op: :add_unique,
          entity_type: MyApp.Task,
          fields: [:kind, :slug],
          opts: [when: [slug: {:!=, nil}]],
          line: 4
        }
        | later_ops
      ]
    end

    defp reordered_key_ops(entity_type, fields, later_ops) do
      [
        %{op: :delete_unique, entity_type: entity_type, fields: fields, line: 3},
        %{
          op: :add_unique,
          entity_type: entity_type,
          fields: Enum.reverse(fields),
          opts: [],
          line: 4
        }
        | later_ops
      ]
    end

    defp slug_fill(backfill) do
      %{
        op: :update_attribute,
        entity_type: MyApp.Task,
        name: :slug,
        changes: [optional: false, backfill: backfill],
        line: 5
      }
    end

    defp assert_built_in_transaction(result, dropped_index, built_index) do
      refute Enum.any?(result.transactional, &(&1.op == :retire_index))
      assert result.tail == []

      assert %{op: :drop_index} =
               Enum.find(result.transactional, &(&1[:index] == dropped_index))

      assert %{op: :create_index, unique: true} = build = List.last(result.transactional)
      assert build.index == built_index
      refute Map.has_key?(build, :concurrently)

      build
    end

    test "drops the old index and builds the new one at the end of the transaction after a fill",
         %{pre_model: pre_model} do
      fill = slug_fill(%Value{term: {:coalesce, [{:name, [:slug]}, {:name, [:kind]}]}})

      result = render(loosened_key_ops([fill]), pre_model)

      assert %{op: :fill_column, column: "slug"} =
               Enum.find(result.transactional, &(&1.op == :fill_column))

      build =
        assert_built_in_transaction(
          result,
          "my_app_task_kind_slug_$uidx",
          "my_app_task_kind_slug_$uidx"
        )

      assert build.not_null == ["slug"]
    end

    test "does the same after a constant fill of a tightening", %{pre_model: pre_model} do
      result = render(loosened_key_ops([slug_fill("none")]), pre_model)

      assert %{fill: "none"} =
               Enum.find(result.transactional, &(&1.op == :alter_column and &1.column == "slug"))

      assert_built_in_transaction(
        result,
        "my_app_task_kind_slug_$uidx",
        "my_app_task_kind_slug_$uidx"
      )
    end

    test "does the same after a type change", %{pre_model: pre_model} do
      retype = %{
        op: :update_attribute,
        entity_type: MyApp.Task,
        name: :seats,
        changes: [type: :string],
        line: 5
      }

      result = render(reordered_key_ops(MyApp.Task, [:grade, :seats], [retype]), pre_model)

      assert_built_in_transaction(
        result,
        "my_app_task_grade_seats_$uidx",
        "my_app_task_seats_grade_$uidx"
      )
    end

    test "does the same after an enum rebuild", %{pre_model: pre_model} do
      delete_value = %{
        op: :delete_enum_value,
        entity_type: MyApp.Task,
        attribute: :grade,
        value: :b,
        line: 5
      }

      result = render(reordered_key_ops(MyApp.Task, [:grade, :seats], [delete_value]), pre_model)

      assert Enum.any?(result.transactional, &(&1.op == :rebuild_enum_type))

      assert_built_in_transaction(
        result,
        "my_app_task_grade_seats_$uidx",
        "my_app_task_seats_grade_$uidx"
      )
    end

    test "does the same after a create backfill making rows in the table", %{
      pre_model: pre_model
    } do
      extract = %{
        op: :add_relationship,
        entity_type: MyApp.Task,
        name: :owner,
        type: MyApp.User,
        opts: [
          optional: true,
          backfill: %Value{term: {:create, [handle: {:name, [:kind]}, name: {:name, [:kind]}]}}
        ],
        line: 5
      }

      result = render(reordered_key_ops(MyApp.User, [:handle, :name], [extract]), pre_model)

      assert Enum.any?(result.transactional, &(&1.op == :create_rows))

      assert_built_in_transaction(
        result,
        "my_app_user_handle_name_$uidx",
        "my_app_user_name_handle_$uidx"
      )
    end

    test "does the same after a create backfill linking rows through a key's column" do
      pre_model =
        model(%{
          MyApp.Task => %{
            attributes: [{:kind, :string, []}],
            relationships: [{:owner, MyApp.User, [optional: true]}],
            uniques: [{[:owner, :kind], []}]
          },
          MyApp.User => %{attributes: [{:name, :string, [optional: true]}]}
        })

      tighten = %{
        op: :update_relationship,
        entity_type: MyApp.Task,
        name: :owner,
        changes: [
          optional: false,
          backfill: %Value{term: {:create, [name: {:name, [:kind]}]}}
        ],
        line: 5
      }

      result = render(reordered_key_ops(MyApp.Task, [:owner, :kind], [tighten]), pre_model)

      assert %{table: "my_app_task", column: "owner_id"} =
               Enum.find(result.transactional, &(&1.op == :create_rows))

      assert_built_in_transaction(
        result,
        "my_app_task_owner_id_kind_$uidx",
        "my_app_task_kind_owner_id_$uidx"
      )
    end

    test "still retires the old index after a backfilled add to the table", %{
      pre_model: pre_model
    } do
      add = %{
        op: :add_attribute,
        entity_type: MyApp.Task,
        name: :code,
        type: :string,
        opts: [backfill: "none"],
        line: 5
      }

      result = render(loosened_key_ops([add]), pre_model)

      assert %{op: :retire_index, index: "my_app_task_kind_slug_$uidx"} =
               Enum.find(result.transactional, &(&1.op == :retire_index))

      assert [
               %{op: :create_index, index: "my_app_task_kind_slug_$uidx", concurrently: true},
               %{op: :drop_index, index: "my_app_task_kind_slug_$old_uidx"}
             ] = result.tail
    end

    test "builds the new index as a later table rename leaves it", %{pre_model: pre_model} do
      ops =
        loosened_key_ops([
          slug_fill("none"),
          %{op: :rename_entity_type, from: MyApp.Task, to: MyApp.Chore, line: 6}
        ])

      result = render(ops, pre_model)

      build =
        assert_built_in_transaction(
          result,
          "my_app_task_kind_slug_$uidx",
          "my_app_chore_kind_slug_$uidx"
        )

      assert build.table == "my_app_chore"
    end
  end

  describe "render/2" do
    test "renders an entity creation as its table with columns and constraints" do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Task, line: 3},
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :title,
          type: :string,
          opts: [],
          line: 4
        }
      ]

      result = render(ops, Model.empty())

      assert result.tail == []

      created_tables =
        result.transactional
        |> Enum.filter(&(&1.op == :create_table))
        |> Enum.map(& &1.table)

      assert created_tables == ["my_app_task"]

      task_table =
        Enum.find(result.transactional, &(&1.op == :create_table and &1.table == "my_app_task"))

      assert Map.keys(task_table.columns) == [
               "$revisions",
               "created_at",
               "id",
               "server_created_at",
               "server_created_seq",
               "server_updated_at",
               "server_updated_seq",
               "title",
               "title_$search",
               "title_$sort",
               "updated_at"
             ]

      assert task_table.primary_key.constraint == "my_app_task_$pk"

      assert result.post_model ==
               model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})
    end

    test "renders an added attribute as its column, carrying the backfill" do
      pre = model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})

      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :priority,
          type: :integer,
          opts: [backfill: 0],
          line: 3
        }
      ]

      result = render(ops, pre)

      assert [add_column] = result.transactional
      assert add_column.op == :add_column
      assert add_column.table == "my_app_task"
      assert add_column.column == "priority"
      assert add_column.backfill == 0
      assert add_column.definition.null == false
    end

    test "carries a required attribute's declared default as its backfill" do
      pre = model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})

      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :priority,
          type: :integer,
          opts: [default: 5],
          line: 3
        },
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :priority, to: :rank, line: 4}
      ]

      result = render(ops, pre)

      assert %{column: "priority", backfill: 5} =
               Enum.find(result.transactional, &(&1.op == :add_column))
    end

    test "carries the declared default the add's chunk leaves" do
      pre =
        model(%{MyApp.Task => %{attributes: [{:amount, :string, []}, {:title, :string, []}]}})

      add_op = %{
        op: :add_attribute,
        entity_type: MyApp.Task,
        name: :priority,
        type: :integer,
        opts: [default: 5],
        line: 3
      }

      update_op = %{
        op: :update_attribute,
        entity_type: MyApp.Task,
        name: :priority,
        changes: [default: 7],
        line: 5
      }

      rename_op = %{
        op: :rename_attribute,
        entity_type: MyApp.Task,
        from: :amount,
        to: :cost,
        line: 4
      }

      same_chunk = render([add_op, update_op], pre)
      later_chunk = render([add_op, rename_op, update_op], pre)

      assert %{backfill: 7} = Enum.find(same_chunk.transactional, &(&1.op == :add_column))
      assert %{backfill: 5} = Enum.find(later_chunk.transactional, &(&1.op == :add_column))
    end

    test "keeps an explicit backfill over the declared default" do
      pre = model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})

      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :priority,
          type: :integer,
          opts: [default: 5, backfill: 0],
          line: 3
        }
      ]

      result = render(ops, pre)

      assert [%{op: :add_column, backfill: 0}] = result.transactional
    end

    # The refusal over rows reads what the member can take for its ways out: a relationship and a
    # unique attribute take no default.
    test "stamps what the member of a required add nothing fills can take" do
      pre = model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}, MyApp.User => %{}})

      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :code,
          type: :integer,
          opts: [optional: true],
          line: 3
        },
        %{
          op: :add_relationship,
          entity_type: MyApp.Task,
          name: :author,
          type: MyApp.User,
          opts: [optional: true],
          line: 4
        },
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :serial,
          type: :integer,
          opts: [optional: true, unique: true],
          line: 5
        },
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :code,
          changes: [type: :float, optional: false],
          line: 6
        },
        %{
          op: :update_relationship,
          entity_type: MyApp.Task,
          name: :author,
          changes: [optional: false],
          line: 7
        },
        # The type the attribute has already, which changes nothing.
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :serial,
          changes: [type: :integer, optional: false],
          line: 8
        }
      ]

      stamps =
        for %{op: :add_column, column: column} = op <- render(ops, pre).transactional,
            into: %{},
            do: {column, op[:unfilled]}

      assert stamps == %{
               "author_id" => %{kind: :relationship, takes_default: false, type_stated: false},
               "code" => %{kind: :attribute, takes_default: true, type_stated: true},
               "serial" => %{kind: :attribute, takes_default: false, type_stated: false}
             }
    end

    test "returns the added columns under the names the file leaves them with" do
      pre = model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})

      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :note,
          type: :string,
          opts: [optional: true],
          line: 3
        },
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :legacy,
          type: :integer,
          opts: [optional: true],
          line: 4
        },
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :note, to: :remark, line: 5},
        %{op: :rename_entity_type, from: MyApp.Task, to: MyApp.Job, line: 6},
        %{op: :delete_attribute, entity_type: MyApp.Job, name: :legacy, line: 7}
      ]

      result = render(ops, pre)

      assert Enum.sort_by(result.added_columns, & &1.column) == [
               %{op: :add_column, table: "my_app_job", column: "remark"},
               %{op: :add_column, table: "my_app_job", column: "remark_$search"},
               %{op: :add_column, table: "my_app_job", column: "remark_$sort"}
             ]
    end

    test "leaves an optional attribute's declared default out of its backfill" do
      pre = model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})

      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :priority,
          type: :integer,
          opts: [optional: true, default: 5],
          line: 3
        }
      ]

      result = render(ops, pre)

      assert [add_column] = result.transactional
      refute Map.has_key?(add_column, :backfill)
    end

    test "renames an added column only on its own table" do
      pre =
        model(%{
          MyApp.Job => %{attributes: [{:title, :string, []}]},
          MyApp.Task => %{attributes: [{:title, :string, []}]}
        })

      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Job,
          name: :code,
          type: :integer,
          opts: [optional: true],
          line: 3
        },
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :code,
          type: :integer,
          opts: [optional: true],
          line: 4
        },
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :code, to: :number, line: 5}
      ]

      result = render(ops, pre)

      assert Enum.sort_by(result.added_columns, & &1.table) == [
               %{op: :add_column, table: "my_app_job", column: "code"},
               %{op: :add_column, table: "my_app_task", column: "number"}
             ]
    end

    test "leaves the columns of a table the same file drops out of the added columns" do
      pre = model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})

      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :code,
          type: :integer,
          opts: [optional: true],
          line: 3
        },
        %{op: :rename_entity_type, from: MyApp.Task, to: MyApp.Job, line: 4},
        %{op: :delete_entity_type, entity_type: MyApp.Job, line: 5}
      ]

      result = render(ops, pre)

      assert result.added_columns == []
    end

    test "leaves the backfill out of the model it produces" do
      pre = model(%{MyApp.Task => %{attributes: []}})

      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :priority,
          type: :integer,
          opts: [backfill: 0],
          line: 3
        }
      ]

      result = render(ops, pre)

      assert result.post_model ==
               model(%{MyApp.Task => %{attributes: [{:priority, :integer, []}]}})
    end

    test "renders a deleted attribute as its column drop, the derived companions following" do
      pre =
        model(%{
          MyApp.Task => %{attributes: [{:legacy, :string, []}, {:title, :string, []}]}
        })

      ops = [%{op: :delete_attribute, entity_type: MyApp.Task, name: :legacy, line: 3}]

      result = render(ops, pre)

      assert result.transactional == [
               %{op: :drop_column, table: "my_app_task", column: "legacy", revisions: true},
               %{
                 op: :drop_column,
                 table: "my_app_task",
                 column: "legacy_$search",
                 revisions: true
               },
               %{op: :drop_column, table: "my_app_task", column: "legacy_$sort", revisions: true}
             ]
    end

    test "renders a deleted entity as its grants' delete and its table drop" do
      pre = model(%{MyApp.Archive => %{}, MyApp.Task => %{}, UserEntity => %{}})

      ops = [%{op: :delete_entity_type, entity_type: MyApp.Archive, line: 3}]

      result = render(ops, pre)

      # The grant store follows the model: its entity_type value goes with the entity
      # type, and PostgreSQL removes an enum value only by rebuilding the type. The rebuild is
      # refused over grants still holding the value, so they are deleted first, with or without
      # roles on the entity type.
      assert op_kinds(result.transactional) == [:delete_grants, :drop_table, :rebuild_enum_type]

      assert hd(result.transactional) == %{
               op: :delete_grants,
               table: "hologram_role_grant",
               grants: [%{"entity_type" => "MyApp.Archive"}]
             }

      assert Enum.find(result.transactional, &(&1.op == :drop_table)).table == "my_app_archive"
      assert result.post_model == model(%{MyApp.Task => %{}, UserEntity => %{}})
    end

    test "renders a to-one relationship as its reference column and constraint" do
      pre = model(%{MyApp.Task => %{}, MyApp.User => %{}})

      ops = [
        %{
          op: :add_relationship,
          entity_type: MyApp.Task,
          name: :author,
          type: MyApp.User,
          opts: [optional: true],
          line: 3
        }
      ]

      result = render(ops, pre)

      # Its plain index is the index plan's, built beside the migrations.
      assert op_kinds(result.transactional) == [:add_column, :add_foreign_key]
      assert result.tail == []
    end

    test "renders a to-many relationship as its join table" do
      pre = model(%{MyApp.Tag => %{}, MyApp.Task => %{}})

      ops = [
        %{
          op: :add_relationship,
          entity_type: MyApp.Task,
          name: :tags,
          type: [MyApp.Tag],
          opts: [],
          line: 3
        }
      ]

      result = render(ops, pre)

      # Its reverse index is the index plan's, built beside the migrations.
      assert result.tail == []

      assert op_kinds(result.transactional) == [
               :create_table,
               :add_foreign_key,
               :add_foreign_key
             ]
    end

    test "builds indexes of tables born in the file inside the transaction" do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.User, line: 3},
        %{op: :create_entity_type, entity_type: MyApp.Task, line: 4},
        %{
          op: :add_relationship,
          entity_type: MyApp.Task,
          name: :author,
          type: MyApp.User,
          opts: [unique: true],
          line: 5
        }
      ]

      result = render(ops, Model.empty())

      assert result.tail == []
      assert :create_index in op_kinds(result.transactional)
    end

    test "builds a unique index of a table born in the file inside the transaction" do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Task, line: 3},
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :slug,
          type: :string,
          opts: [unique: true],
          line: 4
        }
      ]

      result = render(ops, Model.empty())

      assert result.tail == []

      assert %{index: "my_app_task_slug_$uidx", unique: true} =
               Enum.find(result.transactional, &(&1.op == :create_index and &1.unique))
    end

    test "builds a unique index of a table that predates the file in the tail" do
      pre = model(%{MyApp.Task => %{attributes: [{:slug, :string, []}]}})

      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :slug,
          changes: [unique: true],
          line: 3
        }
      ]

      result = render(ops, pre)

      assert result.transactional == []
      assert [create_index] = result.tail

      assert create_index.index == "my_app_task_slug_$uidx"
      assert create_index.unique == true
      assert create_index.concurrently == true
    end

    test "builds a key's index of a table born in the file inside the transaction" do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.User, line: 3},
        %{op: :create_entity_type, entity_type: MyApp.Task, line: 4},
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :slug,
          type: :string,
          opts: [],
          line: 5
        },
        %{
          op: :add_relationship,
          entity_type: MyApp.Task,
          name: :owner,
          type: MyApp.User,
          opts: [],
          line: 6
        },
        %{op: :add_unique, entity_type: MyApp.Task, fields: [:owner, :slug], opts: [], line: 7}
      ]

      result = render(ops, Model.empty())

      assert result.tail == []

      assert %{columns: ["owner_id", "slug"], nulls_distinct: false} =
               Enum.find(
                 result.transactional,
                 &(&1.op == :create_index and &1.index == "my_app_task_owner_id_slug_$uidx")
               )

      assert result.post_model.entity_types[MyApp.Task].uniques == [{[:owner, :slug], []}]
    end

    test "builds a key's index of a table that predates the file in the tail" do
      pre = model(%{MyApp.Task => %{attributes: [{:kind, :string, []}, {:slug, :string, []}]}})

      ops = [
        %{op: :add_unique, entity_type: MyApp.Task, fields: [:kind, :slug], opts: [], line: 3}
      ]

      result = render(ops, pre)

      assert result.transactional == []
      assert [create_index] = result.tail

      assert create_index.index == "my_app_task_kind_slug_$uidx"
      assert create_index.columns == ["kind", "slug"]
      assert create_index.unique == true
      assert create_index.concurrently == true
    end

    test "renders a deleted key as its index drop" do
      pre =
        model(%{
          MyApp.Task => %{
            attributes: [{:kind, :string, []}, {:slug, :string, []}],
            uniques: [{[:kind, :slug], []}]
          }
        })

      ops = [%{op: :delete_unique, entity_type: MyApp.Task, fields: [:kind, :slug], line: 3}]

      result = render(ops, pre)

      assert result.tail == []
      assert [%{op: :drop_index, index: "my_app_task_kind_slug_$uidx"}] = result.transactional
    end

    test "retires the index of a key whose field order changed until its new index is built" do
      pre =
        model(%{
          MyApp.Task => %{
            attributes: [{:kind, :string, []}, {:slug, :string, []}],
            uniques: [{[:kind, :slug], []}]
          }
        })

      ops = [
        %{op: :delete_unique, entity_type: MyApp.Task, fields: [:kind, :slug], line: 3},
        %{op: :add_unique, entity_type: MyApp.Task, fields: [:slug, :kind], opts: [], line: 4}
      ]

      result = render(ops, pre)

      assert result.transactional == [
               %{
                 op: :retire_index,
                 table: "my_app_task",
                 index: "my_app_task_kind_slug_$uidx",
                 retired: "my_app_task_kind_slug_$old_uidx",
                 key_columns: ["kind", "slug"]
               }
             ]

      assert [
               %{
                 op: :create_index,
                 index: "my_app_task_slug_kind_$uidx",
                 columns: ["slug", "kind"],
                 concurrently: true
               },
               %{
                 op: :drop_index,
                 table: "my_app_task",
                 index: "my_app_task_kind_slug_$old_uidx",
                 key_columns: ["kind", "slug"],
                 concurrently: true,
                 if_exists: true
               }
             ] = result.tail
    end

    test "stamps a retirement with the key's columns at its place and the tail's drop with them at the end of the file" do
      pre =
        model(%{
          MyApp.Task => %{
            attributes: [{:kind, :string, []}, {:slug, :string, []}],
            uniques: [{[:kind, :slug], []}]
          }
        })

      ops = [
        %{op: :delete_unique, entity_type: MyApp.Task, fields: [:kind, :slug], line: 3},
        %{op: :add_unique, entity_type: MyApp.Task, fields: [:slug, :kind], opts: [], line: 4},
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :slug, to: :handle, line: 5}
      ]

      result = render(ops, pre)

      assert [
               %{
                 op: :retire_index,
                 retired: "my_app_task_kind_slug_$old_uidx",
                 key_columns: ["kind", "slug"]
               }
               | _renames
             ] = result.transactional

      assert %{key_columns: ["kind", "handle"]} =
               Enum.find(result.tail, &(&1.op == :drop_index))
    end

    test "numbers the retired name of a key whose index a column rename gave a name already retired from" do
      pre =
        model(%{
          MyApp.Task => %{
            attributes: [{:kind, :string, []}, {:slug, :string, []}, {:code, :string, []}],
            uniques: [{[:slug, :kind], []}, {[:code, :kind], []}]
          }
        })

      ops = [
        %{op: :delete_unique, entity_type: MyApp.Task, fields: [:slug, :kind], line: 3},
        %{op: :add_unique, entity_type: MyApp.Task, fields: [:kind, :slug], opts: [], line: 4},
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :slug, to: :handle, line: 5},
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :code, to: :slug, line: 6},
        %{op: :delete_unique, entity_type: MyApp.Task, fields: [:slug, :kind], line: 7},
        %{op: :add_unique, entity_type: MyApp.Task, fields: [:kind, :slug], opts: [], line: 8}
      ]

      result = render(ops, pre)

      assert [
               %{
                 index: "my_app_task_slug_kind_$uidx",
                 retired: "my_app_task_slug_kind_$old_uidx",
                 key_columns: ["slug", "kind"]
               },
               %{
                 index: "my_app_task_slug_kind_$uidx",
                 retired: "my_app_task_slug_kind_$old_uidx_2",
                 key_columns: ["slug", "kind"]
               }
             ] = Enum.filter(result.transactional, &(&1.op == :retire_index))

      assert [
               %{index: "my_app_task_slug_kind_$old_uidx", key_columns: ["handle", "kind"]},
               %{index: "my_app_task_slug_kind_$old_uidx_2", key_columns: ["slug", "kind"]}
             ] = Enum.filter(result.tail, &(&1.op == :drop_index))
    end

    test "retires the index of a key whose condition changed, freeing its name for the new index" do
      pre =
        model(%{
          MyApp.Task => %{
            attributes: [{:kind, :string, []}, {:slug, :string, [optional: true]}],
            uniques: [{[:kind, :slug], []}]
          }
        })

      ops = [
        %{op: :delete_unique, entity_type: MyApp.Task, fields: [:kind, :slug], line: 3},
        %{
          op: :add_unique,
          entity_type: MyApp.Task,
          fields: [:kind, :slug],
          opts: [when: [slug: {:!=, nil}]],
          line: 4
        }
      ]

      result = render(ops, pre)

      assert result.transactional == [
               %{
                 op: :retire_index,
                 table: "my_app_task",
                 index: "my_app_task_kind_slug_$uidx",
                 retired: "my_app_task_kind_slug_$old_uidx",
                 key_columns: ["kind", "slug"]
               }
             ]

      assert [
               %{op: :create_index, index: "my_app_task_kind_slug_$uidx", not_null: ["slug"]},
               %{op: :drop_index, table: "my_app_task", index: "my_app_task_kind_slug_$old_uidx"}
             ] = result.tail
    end

    test "drops the index of a key replaced by one over other fields" do
      pre =
        model(%{
          MyApp.Task => %{
            attributes: [{:kind, :string, []}, {:size, :string, []}, {:slug, :string, []}],
            uniques: [{[:kind, :slug], []}]
          }
        })

      ops = [
        %{op: :delete_unique, entity_type: MyApp.Task, fields: [:kind, :slug], line: 3},
        %{op: :add_unique, entity_type: MyApp.Task, fields: [:size, :slug], opts: [], line: 4}
      ]

      result = render(ops, pre)

      assert result.transactional == [
               %{
                 op: :drop_index,
                 table: "my_app_task",
                 index: "my_app_task_kind_slug_$uidx",
                 columns: ["kind", "slug"]
               }
             ]

      assert [%{op: :create_index, index: "my_app_task_size_slug_$uidx"}] = result.tail
    end

    test "drops the index of a key replaced on a table born in the file" do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Task, line: 3},
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :kind,
          type: :string,
          opts: [],
          line: 4
        },
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :slug,
          type: :string,
          opts: [],
          line: 5
        },
        %{op: :add_unique, entity_type: MyApp.Task, fields: [:kind, :slug], opts: [], line: 6},
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :slug, to: :handle, line: 7},
        %{op: :delete_unique, entity_type: MyApp.Task, fields: [:kind, :handle], line: 8},
        %{op: :add_unique, entity_type: MyApp.Task, fields: [:handle, :kind], opts: [], line: 9}
      ]

      result = render(ops, Model.empty())

      assert result.tail == []
      refute Enum.any?(result.transactional, &(&1.op == :retire_index))
      assert %{op: :drop_index} = Enum.find(result.transactional, &(&1.op == :drop_index))

      assert %{op: :create_index} =
               Enum.find(result.transactional, &(&1[:index] == "my_app_task_handle_kind_$uidx"))
    end

    test "retires the index of a key replaced before its entity type is renamed" do
      pre =
        model(%{
          MyApp.Task => %{
            attributes: [{:kind, :string, []}, {:slug, :string, []}],
            uniques: [{[:kind, :slug], []}]
          }
        })

      ops = [
        %{op: :delete_unique, entity_type: MyApp.Task, fields: [:kind, :slug], line: 3},
        %{op: :add_unique, entity_type: MyApp.Task, fields: [:slug, :kind], opts: [], line: 4},
        %{op: :rename_entity_type, from: MyApp.Task, to: MyApp.Chore, line: 5}
      ]

      result = render(ops, pre)

      assert [
               %{
                 op: :retire_index,
                 table: "my_app_task",
                 index: "my_app_task_kind_slug_$uidx",
                 retired: "my_app_task_kind_slug_$old_uidx"
               }
               | _renames
             ] = result.transactional

      refute Enum.any?(result.transactional, &(&1.op == :drop_index))

      assert [
               %{
                 op: :create_index,
                 table: "my_app_chore",
                 index: "my_app_chore_slug_kind_$uidx"
               },
               %{op: :drop_index, table: "my_app_chore", index: "my_app_task_kind_slug_$old_uidx"}
             ] = result.tail
    end

    test "drops the index of a replaced key whose field's column the file drops after it" do
      pre =
        model(%{
          MyApp.Task => %{
            attributes: [{:kind, :string, []}, {:slug, :string, []}],
            uniques: [{[:kind, :slug], []}]
          }
        })

      ops = [
        %{op: :delete_unique, entity_type: MyApp.Task, fields: [:kind, :slug], line: 3},
        %{op: :delete_attribute, entity_type: MyApp.Task, name: :kind, line: 4},
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :kind,
          type: :string,
          opts: [optional: true],
          line: 5
        },
        %{op: :add_unique, entity_type: MyApp.Task, fields: [:slug, :kind], opts: [], line: 6}
      ]

      result = render(ops, pre)

      assert [%{op: :drop_index, index: "my_app_task_kind_slug_$uidx"} | _rest] =
               result.transactional

      assert %{op: :drop_column, column: "kind"} =
               Enum.find(result.transactional, &(&1.op == :drop_column))

      refute Enum.any?(result.transactional, &(&1.op == :retire_index))
      assert [%{op: :create_index, index: "my_app_task_slug_kind_$uidx"}] = result.tail
    end

    test "builds a unique reference index of a table born in the file inside the transaction" do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Task, line: 3},
        %{
          op: :add_relationship,
          entity_type: MyApp.Task,
          name: :parent,
          type: MyApp.Task,
          opts: [optional: true, unique: true],
          line: 4
        }
      ]

      result = render(ops, Model.empty())

      assert result.tail == []

      index_names =
        result.transactional
        |> Enum.filter(&(&1.op == :create_index))
        |> Enum.map(& &1.index)

      assert "my_app_task_parent_id_$uidx" in index_names
      refute "my_app_task_parent_id_$idx" in index_names
    end

    test "builds a unique reference index of a table that predates the file in the tail" do
      pre =
        model(%{
          MyApp.Task => %{relationships: [{:parent, MyApp.Task, [optional: true]}]}
        })

      ops = [
        %{
          op: :update_relationship,
          entity_type: MyApp.Task,
          name: :parent,
          changes: [unique: true],
          line: 3
        }
      ]

      result = render(ops, pre)

      assert [create_index] = result.tail

      assert create_index.index == "my_app_task_parent_id_$uidx"
      assert create_index.unique == true
      assert create_index.concurrently == true
      refute Enum.any?(result.transactional, &(&1.op == :drop_index))
    end

    test "builds a unique index added before an attribute rename under the renamed names" do
      pre = model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})

      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :title,
          changes: [unique: true],
          line: 3
        },
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :title, to: :handle, line: 4}
      ]

      result = render(ops, pre)

      assert [
               %{
                 op: :create_index,
                 table: "my_app_task",
                 index: "my_app_task_handle_$uidx",
                 columns: ["handle"],
                 unique: true,
                 concurrently: true
               }
             ] = result.tail

      refute Enum.any?(result.transactional, &(&1[:from] == "my_app_task_title_$uidx"))
    end

    test "builds a compound key added before a rename of one of its attributes under the renamed names" do
      pre = model(%{MyApp.Task => %{attributes: [{:kind, :string, []}, {:slug, :string, []}]}})

      ops = [
        %{op: :add_unique, entity_type: MyApp.Task, fields: [:kind, :slug], opts: [], line: 3},
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :slug, to: :handle, line: 4}
      ]

      result = render(ops, pre)

      assert [
               %{
                 op: :create_index,
                 table: "my_app_task",
                 index: "my_app_task_kind_handle_$uidx",
                 columns: ["kind", "handle"],
                 unique: true
               }
             ] = result.tail

      refute Enum.any?(result.transactional, &(&1[:from] == "my_app_task_kind_slug_$uidx"))
    end

    test "builds a key with a condition added before a rename of a checked attribute under the renamed names" do
      pre = model(%{MyApp.Task => %{attributes: [{:kind, :string, []}, {:slug, :string, []}]}})

      ops = [
        %{
          op: :add_unique,
          entity_type: MyApp.Task,
          fields: [:kind, :slug],
          opts: [when: [slug: {:!=, nil}]],
          line: 3
        },
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :slug, to: :handle, line: 4}
      ]

      result = render(ops, pre)

      assert [
               %{
                 op: :create_index,
                 table: "my_app_task",
                 index: "my_app_task_kind_handle_$uidx",
                 columns: ["kind", "handle"],
                 not_null: ["handle"],
                 nulls_distinct: false,
                 unique: true
               }
             ] = result.tail

      assert result.post_model.entity_types[MyApp.Task].uniques == [
               {[:kind, :handle], [when: [handle: {:!=, nil}]]}
             ]
    end

    test "builds a unique index added before an entity rename on the renamed table" do
      pre = model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})

      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :title,
          changes: [unique: true],
          line: 3
        },
        %{op: :rename_entity_type, from: MyApp.Task, to: MyApp.Job, line: 4}
      ]

      result = render(ops, pre)

      assert [
               %{
                 op: :create_index,
                 table: "my_app_job",
                 index: "my_app_job_title_$uidx",
                 columns: ["title"]
               }
             ] = result.tail

      refute Enum.any?(result.transactional, &(&1[:from] == "my_app_task_title_$uidx"))
    end

    test "builds a unique index added before an entity rename under its own name when a standing one holds it" do
      pre =
        model(%{
          MyApp.Task => %{
            attributes: [{:due, :integer, []}, {:item_due, :integer, [unique: true]}]
          }
        })

      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :due,
          changes: [unique: true],
          line: 3
        },
        %{op: :rename_entity_type, from: MyApp.Task, to: MyApp.TaskItem, line: 4}
      ]

      result = render(ops, pre)

      assert Enum.filter(result.transactional, &(&1.op == :rename_index)) == [
               %{
                 op: :rename_index,
                 from: "my_app_task_item_due_$uidx",
                 to: "my_app_task_item_item_due_$uidx"
               }
             ]

      assert [
               %{
                 op: :create_index,
                 table: "my_app_task_item",
                 index: "my_app_task_item_due_$uidx",
                 columns: ["due"]
               }
             ] = result.tail
    end

    # A non-unique string's sort key index is the index plan's to build and rename, not a
    # migration's (see Hologram.DB.IndexBuilder).
    test "builds no sort key index for an added attribute, under its name or the one a later rename gives it" do
      pre = model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})

      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :note,
          type: :string,
          opts: [optional: true],
          line: 3
        },
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :note, to: :remark, line: 4}
      ]

      result = render(ops, pre)

      index_ops =
        Enum.filter(
          result.transactional ++ result.tail,
          &(&1.op in [:create_index, :drop_index, :rename_index])
        )

      assert index_ops == []
    end

    test "drops nothing and builds nothing for a unique index the same file takes back" do
      pre =
        model(%{MyApp.Task => %{attributes: [{:amount, :string, []}, {:title, :string, []}]}})

      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :title,
          changes: [unique: true],
          line: 3
        },
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :amount, to: :cost, line: 4},
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :title,
          changes: [unique: false],
          line: 5
        }
      ]

      result = render(ops, pre)

      assert result.tail == []
      refute Enum.any?(result.transactional, &(&1[:index] == "my_app_task_title_$uidx"))
    end

    test "drops nothing for a unique index the same file renames and then deletes with its attribute" do
      pre =
        model(%{MyApp.Task => %{attributes: [{:amount, :string, []}, {:title, :string, []}]}})

      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :title,
          changes: [unique: true],
          line: 3
        },
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :title, to: :handle, line: 4},
        %{op: :delete_attribute, entity_type: MyApp.Task, name: :handle, line: 5}
      ]

      result = render(ops, pre)

      assert result.tail == []

      refute Enum.any?(
               result.transactional,
               &(&1.op in [:drop_index, :rename_index] and
                   String.ends_with?(&1[:index] || &1.from, "_$uidx"))
             )
    end

    test "builds nothing for an index on a table the same file deletes" do
      pre =
        model(%{MyApp.Task => %{attributes: [{:amount, :string, []}, {:title, :string, []}]}})

      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :title,
          changes: [unique: true],
          line: 3
        },
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :amount, to: :cost, line: 4},
        %{op: :delete_entity_type, entity_type: MyApp.Task, line: 5}
      ]

      result = render(ops, pre)

      assert result.tail == []
      assert :drop_table in op_kinds(result.transactional)
    end

    test "builds indexes of a table born in the file inside the transaction, before and after the file renames it" do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Task, line: 3},
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :slug,
          type: :string,
          opts: [unique: true],
          line: 4
        },
        %{op: :rename_entity_type, from: MyApp.Task, to: MyApp.Job, line: 5},
        %{
          op: :add_attribute,
          entity_type: MyApp.Job,
          name: :code,
          type: :string,
          opts: [optional: true, unique: true],
          line: 6
        }
      ]

      result = render(ops, Model.empty())

      assert result.tail == []

      assert %{table: "my_app_task"} =
               Enum.find(result.transactional, &(&1[:index] == "my_app_task_slug_$uidx"))

      assert %{op: :rename_index, to: "my_app_job_slug_$uidx"} =
               Enum.find(result.transactional, &(&1[:from] == "my_app_task_slug_$uidx"))

      assert %{table: "my_app_job"} =
               Enum.find(result.transactional, &(&1[:index] == "my_app_job_code_$uidx"))
    end

    test "builds in the tail an index on a table renamed onto the name of a table the file created and deleted" do
      pre = model(%{MyApp.Job => %{attributes: [{:title, :string, []}]}})

      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Tag, line: 3},
        %{op: :rename_attribute, entity_type: MyApp.Job, from: :title, to: :slug, line: 4},
        %{op: :delete_entity_type, entity_type: MyApp.Tag, line: 5},
        %{op: :rename_entity_type, from: MyApp.Job, to: MyApp.Tag, line: 6},
        %{
          op: :update_attribute,
          entity_type: MyApp.Tag,
          name: :slug,
          changes: [unique: true],
          line: 7
        }
      ]

      result = render(ops, pre)

      assert [%{op: :create_index, table: "my_app_tag", index: "my_app_tag_slug_$uidx"}] =
               result.tail
    end

    test "renames a column only in the tail builds of its own table, keeping their order" do
      pre =
        model(%{
          MyApp.Job => %{attributes: [{:title, :string, []}]},
          MyApp.Task => %{attributes: [{:amount, :string, []}, {:title, :string, []}]}
        })

      # The unrelated rename splits the file, so Task's build is emitted before Job's.
      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :title,
          changes: [unique: true],
          line: 3
        },
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :amount, to: :cost, line: 4},
        %{
          op: :update_attribute,
          entity_type: MyApp.Job,
          name: :title,
          changes: [unique: true],
          line: 5
        },
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :title, to: :handle, line: 6}
      ]

      result = render(ops, pre)

      assert [
               %{table: "my_app_task", index: "my_app_task_handle_$uidx", columns: ["handle"]},
               %{table: "my_app_job", index: "my_app_job_title_$uidx", columns: ["title"]}
             ] = result.tail
    end

    test "builds in the tail an index on a table renamed away before the file creates another under its name" do
      pre = model(%{MyApp.Task => %{attributes: [{:amount, :string, []}]}})

      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :amount,
          changes: [unique: true],
          line: 3
        },
        %{op: :rename_entity_type, from: MyApp.Task, to: MyApp.Job, line: 4},
        %{op: :create_entity_type, entity_type: MyApp.Task, line: 5}
      ]

      result = render(ops, pre)

      assert [%{op: :create_index, table: "my_app_job", index: "my_app_job_amount_$uidx"}] =
               result.tail

      refute Enum.any?(result.transactional, &(&1.op == :create_index and &1.unique))
    end

    test "defers the referencing ops past the objects they name" do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Task, line: 3},
        %{
          op: :add_relationship,
          entity_type: MyApp.Task,
          name: :author,
          type: MyApp.User,
          opts: [],
          line: 4
        },
        %{op: :create_entity_type, entity_type: MyApp.User, line: 5}
      ]

      result = render(ops, Model.empty())
      kinds = op_kinds(result.transactional)

      reversed_kinds = Enum.reverse(kinds)
      last_create = Enum.find_index(reversed_kinds, &(&1 == :create_table))
      first_reference = Enum.find_index(reversed_kinds, &(&1 == :add_foreign_key))

      assert Enum.count(kinds, &(&1 == :create_table)) == 2
      assert first_reference < last_create
    end

    test "renders an entity rename as its table and every name derived from it" do
      pre =
        model(%{
          MyApp.Draft => %{
            attributes: [{:status, :enum, [values: [:todo, :done]]}],
            relationships: [{:author, MyApp.User, []}, {:tags, [MyApp.Tag], []}]
          },
          MyApp.Tag => %{},
          MyApp.User => %{},
          UserEntity => %{}
        })

      ops = [%{op: :rename_entity_type, from: MyApp.Draft, to: MyApp.Sketch, line: 3}]

      result = render(ops, pre)

      assert result.tail == []

      assert result.transactional == [
               %{op: :rename_table, from: "my_app_draft", to: "my_app_sketch"},
               %{
                 op: :rename_constraint,
                 table: "my_app_sketch",
                 from: "my_app_draft_$pk",
                 to: "my_app_sketch_$pk"
               },
               %{
                 op: :rename_enum_type,
                 from: "my_app_draft_status_$enum",
                 to: "my_app_sketch_status_$enum"
               },
               %{
                 op: :rename_constraint,
                 table: "my_app_sketch",
                 from: "my_app_draft_author_id_$fk",
                 to: "my_app_sketch_author_id_$fk"
               },
               %{
                 op: :rename_table,
                 from: "my_app_draft_tags_$join",
                 to: "my_app_sketch_tags_$join"
               },
               %{
                 op: :rename_constraint,
                 table: "my_app_sketch_tags_$join",
                 from: "my_app_draft_tags_$join_$pk",
                 to: "my_app_sketch_tags_$join_$pk"
               },
               %{
                 op: :rename_constraint,
                 table: "my_app_sketch_tags_$join",
                 from: "my_app_draft_tags_$join_source_id_$fk",
                 to: "my_app_sketch_tags_$join_source_id_$fk"
               },
               %{
                 op: :rename_constraint,
                 table: "my_app_sketch_tags_$join",
                 from: "my_app_draft_tags_$join_target_id_$fk",
                 to: "my_app_sketch_tags_$join_target_id_$fk"
               },
               %{
                 op: :rename_enum_value,
                 enum_type: "hologram_role_grant_entity_type_$enum",
                 from: "MyApp.Draft",
                 to: "MyApp.Sketch"
               },
               %{
                 op: :rederive_grant_ids,
                 table: "hologram_role_grant",
                 column: "entity_type",
                 from: "MyApp.Draft",
                 value: "MyApp.Sketch"
               }
             ]
    end

    test "renames an enum type after the one holding its new name in an entity rename" do
      entry = %{
        attributes: [{:due, :enum, [values: [:a, :b]]}, {:item_due, :enum, [values: [:c, :d]]}]
      }

      assert entity_renames(MyApp.Task, MyApp.TaskItem, entry, :rename_enum_type) == [
               {"my_app_task_item_due_$enum", "my_app_task_item_item_due_$enum"},
               {"my_app_task_due_$enum", "my_app_task_item_due_$enum"}
             ]
    end

    test "renames a foreign key after the one holding its new name in an entity rename" do
      entry = %{relationships: [{:author, MyApp.Tag, []}, {:item_author, MyApp.Tag, []}]}

      assert entity_renames(MyApp.Task, MyApp.TaskItem, entry, :rename_constraint) == [
               {"my_app_task_$pk", "my_app_task_item_$pk"},
               {"my_app_task_item_author_id_$fk", "my_app_task_item_item_author_id_$fk"},
               {"my_app_task_author_id_$fk", "my_app_task_item_author_id_$fk"}
             ]
    end

    test "renames a join table, with its constraints, after the one holding its new name in an entity rename" do
      pre =
        model(%{
          MyApp.Tag => %{},
          MyApp.Task => %{
            relationships: [{:flags, [MyApp.Tag], []}, {:item_flags, [MyApp.Tag], []}]
          }
        })

      ops = [%{op: :rename_entity_type, from: MyApp.Task, to: MyApp.TaskItem, line: 3}]

      result = render(ops, pre)

      assert Enum.drop(result.transactional, 2) == [
               %{
                 op: :rename_table,
                 from: "my_app_task_item_flags_$join",
                 to: "my_app_task_item_item_flags_$join"
               },
               %{
                 op: :rename_constraint,
                 table: "my_app_task_item_item_flags_$join",
                 from: "my_app_task_item_flags_$join_$pk",
                 to: "my_app_task_item_item_flags_$join_$pk"
               },
               %{
                 op: :rename_constraint,
                 table: "my_app_task_item_item_flags_$join",
                 from: "my_app_task_item_flags_$join_source_id_$fk",
                 to: "my_app_task_item_item_flags_$join_source_id_$fk"
               },
               %{
                 op: :rename_constraint,
                 table: "my_app_task_item_item_flags_$join",
                 from: "my_app_task_item_flags_$join_target_id_$fk",
                 to: "my_app_task_item_item_flags_$join_target_id_$fk"
               },
               %{
                 op: :rename_table,
                 from: "my_app_task_flags_$join",
                 to: "my_app_task_item_flags_$join"
               },
               %{
                 op: :rename_constraint,
                 table: "my_app_task_item_flags_$join",
                 from: "my_app_task_flags_$join_$pk",
                 to: "my_app_task_item_flags_$join_$pk"
               },
               %{
                 op: :rename_constraint,
                 table: "my_app_task_item_flags_$join",
                 from: "my_app_task_flags_$join_source_id_$fk",
                 to: "my_app_task_item_flags_$join_source_id_$fk"
               },
               %{
                 op: :rename_constraint,
                 table: "my_app_task_item_flags_$join",
                 from: "my_app_task_flags_$join_target_id_$fk",
                 to: "my_app_task_item_flags_$join_target_id_$fk"
               }
             ]
    end

    # Names over PostgreSQL's limit are cut one by one, so here only the primary keys clash.
    test "renames a join table after the one whose primary key holds its new primary key name" do
      name = String.duplicate("a", 30)

      entry = %{
        relationships: [
          {:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaa, [MyApp.Tag], []},
          {:item_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaa, [MyApp.Tag], []}
        ]
      }

      from = MyApp.AccountBilling.Task
      to = MyApp.Account.Billing.Task.Item

      assert entity_renames(from, to, entry, :rename_table) == [
               {"my_app_account_billing_task", "my_app_account_billing_task_item"},
               {"task_item_#{name}_1c255323_$join", "task_item_item_#{name}_2bb05ca8_$join"},
               {"task_#{name}_06ffe5a7_$join", "billing_task_item_#{name}_1c255323_$join"}
             ]

      pk_renames =
        from
        |> entity_renames(to, entry, :rename_constraint)
        |> Enum.filter(fn {pre_name, _post_name} -> String.ends_with?(pre_name, "$pk") end)

      assert pk_renames == [
               {"my_app_account_billing_task_$pk", "my_app_account_billing_task_item_$pk"},
               {"task_item_#{name}_$join_c95ee920_$pk", "item_item_#{name}_$join_48d89e32_$pk"},
               {"task_#{name}_$join_dd51a71b_$pk", "task_item_#{name}_$join_c95ee920_$pk"}
             ]
    end

    test "renames a unique index after the one holding its new name in an entity rename" do
      entry = %{
        attributes: [{:code, :integer, [unique: true]}, {:item_code, :integer, [unique: true]}]
      }

      assert entity_renames(MyApp.Task, MyApp.TaskItem, entry, :rename_index) == [
               {"my_app_task_item_code_$uidx", "my_app_task_item_item_code_$uidx"},
               {"my_app_task_code_$uidx", "my_app_task_item_code_$uidx"}
             ]
    end

    test "renames a chain of names from its free end in an entity rename" do
      entry = %{
        attributes: [
          {:due, :enum, [values: [:a]]},
          {:item_due, :enum, [values: [:b]]},
          {:item_item_due, :enum, [values: [:c]]}
        ]
      }

      assert entity_renames(MyApp.Task, MyApp.TaskItem, entry, :rename_enum_type) == [
               {"my_app_task_item_item_due_$enum", "my_app_task_item_item_item_due_$enum"},
               {"my_app_task_item_due_$enum", "my_app_task_item_item_due_$enum"},
               {"my_app_task_due_$enum", "my_app_task_item_due_$enum"}
             ]
    end

    test "keeps the order of an entity rename's names when each new one is free by its turn" do
      entry = %{
        attributes: [
          {:item_status, :enum, [values: [:a]]},
          {:other, :enum, [values: [:b]]},
          {:status, :enum, [values: [:c]]}
        ]
      }

      assert entity_renames(MyApp.Task, MyApp.TaskItem, entry, :rename_enum_type) == [
               {"my_app_task_item_status_$enum", "my_app_task_item_item_status_$enum"},
               {"my_app_task_other_$enum", "my_app_task_item_other_$enum"},
               {"my_app_task_status_$enum", "my_app_task_item_status_$enum"}
             ]
    end

    test "renames the derived companions with their string attribute" do
      pre = model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})

      ops = [%{op: :rename_attribute, entity_type: MyApp.Task, from: :title, to: :name, line: 3}]

      result = render(ops, pre)

      assert result.transactional == [
               %{
                 op: :rename_column,
                 table: "my_app_task",
                 from: "title",
                 to: "name",
                 revisions: true
               },
               %{
                 op: :rename_column,
                 table: "my_app_task",
                 from: "title_$sort",
                 to: "name_$sort",
                 revisions: true
               },
               %{
                 op: :rename_column,
                 table: "my_app_task",
                 from: "title_$search",
                 to: "name_$search",
                 revisions: true
               }
             ]
    end

    test "renders an attribute rename as its column, enum type following" do
      pre =
        model(%{
          MyApp.Task => %{attributes: [{:state, :enum, [values: [:todo, :done]]}]}
        })

      ops = [
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :state, to: :status, line: 3}
      ]

      result = render(ops, pre)

      assert result.transactional == [
               %{
                 op: :rename_column,
                 table: "my_app_task",
                 from: "state",
                 to: "status",
                 revisions: true
               },
               %{
                 op: :rename_enum_type,
                 from: "my_app_task_state_$enum",
                 to: "my_app_task_status_$enum"
               }
             ]
    end

    test "renders a to-one relationship rename as its reference column and derived names" do
      pre =
        model(%{MyApp.Task => %{relationships: [{:author, MyApp.User, []}]}, MyApp.User => %{}})

      ops = [
        %{op: :rename_relationship, entity_type: MyApp.Task, from: :author, to: :creator, line: 3}
      ]

      result = render(ops, pre)

      assert result.transactional == [
               %{
                 op: :rename_column,
                 table: "my_app_task",
                 from: "author_id",
                 to: "creator_id",
                 revisions: true
               },
               %{
                 op: :rename_constraint,
                 table: "my_app_task",
                 from: "my_app_task_author_id_$fk",
                 to: "my_app_task_creator_id_$fk"
               }
             ]
    end

    test "renames a unique attribute's index with it" do
      pre = model(%{MyApp.Task => %{attributes: [{:slug, :string, [unique: true]}]}})

      ops = [%{op: :rename_attribute, entity_type: MyApp.Task, from: :slug, to: :handle, line: 3}]

      result = render(ops, pre)

      assert Enum.filter(result.transactional, &(&1.op == :rename_index)) == [
               %{
                 op: :rename_index,
                 from: "my_app_task_slug_$uidx",
                 to: "my_app_task_handle_$uidx"
               }
             ]
    end

    test "renames a unique to-one relationship's index with it" do
      pre =
        model(%{
          MyApp.Task => %{relationships: [{:author, MyApp.User, [unique: true]}]},
          MyApp.User => %{}
        })

      ops = [
        %{op: :rename_relationship, entity_type: MyApp.Task, from: :author, to: :creator, line: 3}
      ]

      result = render(ops, pre)

      assert result.transactional == [
               %{
                 op: :rename_column,
                 table: "my_app_task",
                 from: "author_id",
                 to: "creator_id",
                 revisions: true
               },
               %{
                 op: :rename_constraint,
                 table: "my_app_task",
                 from: "my_app_task_author_id_$fk",
                 to: "my_app_task_creator_id_$fk"
               },
               %{
                 op: :rename_index,
                 from: "my_app_task_author_id_$uidx",
                 to: "my_app_task_creator_id_$uidx"
               }
             ]
    end

    test "renames a key's index with an attribute it names" do
      pre =
        model(%{
          MyApp.Task => %{
            attributes: [{:kind, :integer, []}, {:slug, :integer, []}],
            uniques: [{[:kind, :slug], []}]
          }
        })

      ops = [%{op: :rename_attribute, entity_type: MyApp.Task, from: :slug, to: :handle, line: 3}]

      result = render(ops, pre)

      assert result.tail == []

      assert result.transactional == [
               %{
                 op: :rename_column,
                 table: "my_app_task",
                 from: "slug",
                 to: "handle",
                 revisions: true
               },
               %{
                 op: :rename_index,
                 from: "my_app_task_kind_slug_$uidx",
                 to: "my_app_task_kind_handle_$uidx"
               }
             ]

      assert result.post_model.entity_types[MyApp.Task].uniques == [{[:kind, :handle], []}]
    end

    test "renames a key's index with an attribute its condition checks" do
      pre =
        model(%{
          MyApp.Task => %{
            attributes: [{:kind, :integer, []}, {:slug, :integer, []}],
            relationships: [{:owner, MyApp.User, []}],
            uniques: [
              {[:kind, :slug], [when: [slug: {:!=, nil}]]},
              {[:owner, :slug], [when: [owner: {:!=, nil}, slug: {:!=, nil}]]}
            ]
          },
          MyApp.User => %{}
        })

      ops = [
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :slug, to: :handle, line: 3},
        %{op: :rename_relationship, entity_type: MyApp.Task, from: :owner, to: :author, line: 4}
      ]

      result = render(ops, pre)

      assert result.tail == []

      assert Enum.filter(result.transactional, &(&1.op == :rename_index)) == [
               %{
                 op: :rename_index,
                 from: "my_app_task_kind_slug_$uidx",
                 to: "my_app_task_kind_handle_$uidx"
               },
               %{
                 op: :rename_index,
                 from: "my_app_task_owner_id_slug_$uidx",
                 to: "my_app_task_owner_id_handle_$uidx"
               },
               %{
                 op: :rename_index,
                 from: "my_app_task_owner_id_handle_$uidx",
                 to: "my_app_task_author_id_handle_$uidx"
               }
             ]
    end

    test "renames a key's index with a to-one relationship it names" do
      pre =
        model(%{
          MyApp.Task => %{
            attributes: [{:slug, :integer, []}],
            relationships: [{:owner, MyApp.User, []}],
            uniques: [{[:owner, :slug], []}]
          },
          MyApp.User => %{}
        })

      ops = [
        %{op: :rename_relationship, entity_type: MyApp.Task, from: :owner, to: :author, line: 3}
      ]

      result = render(ops, pre)

      assert Enum.filter(result.transactional, &(&1.op == :rename_index)) == [
               %{
                 op: :rename_index,
                 from: "my_app_task_owner_id_slug_$uidx",
                 to: "my_app_task_author_id_slug_$uidx"
               }
             ]
    end

    test "renames the index of every key naming a renamed attribute" do
      pre =
        model(%{
          MyApp.Task => %{
            attributes: [{:kind, :integer, []}, {:size, :integer, []}, {:slug, :integer, []}],
            uniques: [{[:kind, :slug], []}, {[:slug, :size], []}]
          }
        })

      ops = [%{op: :rename_attribute, entity_type: MyApp.Task, from: :slug, to: :handle, line: 3}]

      result = render(ops, pre)

      assert Enum.filter(result.transactional, &(&1.op == :rename_index)) == [
               %{
                 op: :rename_index,
                 from: "my_app_task_kind_slug_$uidx",
                 to: "my_app_task_kind_handle_$uidx"
               },
               %{
                 op: :rename_index,
                 from: "my_app_task_slug_size_$uidx",
                 to: "my_app_task_handle_size_$uidx"
               }
             ]
    end

    test "renames a key's index after the one holding its new name in an attribute rename" do
      pre =
        model(%{
          MyApp.Task => %{
            attributes: [{:a, :integer, []}, {:q, :integer, []}, {:z, :integer, []}],
            uniques: [{[:a, :q], []}, {[:a, :z, :q], []}]
          }
        })

      ops = [%{op: :rename_attribute, entity_type: MyApp.Task, from: :a, to: :a_z, line: 3}]

      result = render(ops, pre)

      assert Enum.filter(result.transactional, &(&1.op == :rename_index)) == [
               %{
                 op: :rename_index,
                 from: "my_app_task_a_z_q_$uidx",
                 to: "my_app_task_a_z_z_q_$uidx"
               },
               %{
                 op: :rename_index,
                 from: "my_app_task_a_q_$uidx",
                 to: "my_app_task_a_z_q_$uidx"
               }
             ]
    end

    test "renders a field rename followed by a change of the key naming it, in file order" do
      pre =
        model(%{
          MyApp.Task => %{
            attributes: [{:kind, :integer, []}, {:size, :integer, []}, {:slug, :integer, []}],
            uniques: [{[:kind, :slug], []}]
          }
        })

      ops = [
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :slug, to: :handle, line: 3},
        %{op: :delete_unique, entity_type: MyApp.Task, fields: [:kind, :handle], line: 4},
        %{op: :add_unique, entity_type: MyApp.Task, fields: [:handle, :size], opts: [], line: 5}
      ]

      result = render(ops, pre)

      assert result.transactional == [
               %{
                 op: :rename_column,
                 table: "my_app_task",
                 from: "slug",
                 to: "handle",
                 revisions: true
               },
               %{
                 op: :rename_index,
                 from: "my_app_task_kind_slug_$uidx",
                 to: "my_app_task_kind_handle_$uidx"
               },
               %{
                 op: :drop_index,
                 table: "my_app_task",
                 index: "my_app_task_kind_handle_$uidx",
                 columns: ["kind", "handle"]
               }
             ]

      assert [%{op: :create_index, index: "my_app_task_handle_size_$uidx"}] = result.tail
      assert result.post_model.entity_types[MyApp.Task].uniques == [{[:handle, :size], []}]
    end

    test "renames a key's index with its entity" do
      pre =
        model(%{
          MyApp.Task => %{
            attributes: [{:kind, :integer, []}, {:slug, :integer, []}],
            uniques: [{[:kind, :slug], []}]
          }
        })

      ops = [%{op: :rename_entity_type, from: MyApp.Task, to: MyApp.Chore, line: 3}]

      result = render(ops, pre)

      assert %{
               op: :rename_index,
               from: "my_app_task_kind_slug_$uidx",
               to: "my_app_chore_kind_slug_$uidx"
             } in result.transactional
    end

    test "renames a unique attribute's index with its entity" do
      pre = model(%{MyApp.Task => %{attributes: [{:slug, :string, [unique: true]}]}})

      ops = [%{op: :rename_entity_type, from: MyApp.Task, to: MyApp.Ticket, line: 3}]

      result = render(ops, pre)

      assert Enum.filter(result.transactional, &(&1.op == :rename_index)) == [
               %{
                 op: :rename_index,
                 from: "my_app_task_slug_$uidx",
                 to: "my_app_ticket_slug_$uidx"
               }
             ]
    end

    test "leaves another entity type's attributes of the same names alone" do
      pre =
        model(%{
          MyApp.Project => %{attributes: [{:handle, :string, []}, {:slug, :string, []}]},
          MyApp.Task => %{attributes: [{:slug, :string, []}]}
        })

      ops = [%{op: :rename_attribute, entity_type: MyApp.Task, from: :slug, to: :handle, line: 3}]

      result = render(ops, pre)

      assert result.transactional == [
               %{
                 op: :rename_column,
                 table: "my_app_task",
                 from: "slug",
                 to: "handle",
                 revisions: true
               },
               %{
                 op: :rename_column,
                 table: "my_app_task",
                 from: "slug_$sort",
                 to: "handle_$sort",
                 revisions: true
               },
               %{
                 op: :rename_column,
                 table: "my_app_task",
                 from: "slug_$search",
                 to: "handle_$search",
                 revisions: true
               }
             ]
    end

    test "leaves another entity type's relationships of the same names alone" do
      pre =
        model(%{
          MyApp.Project => %{
            relationships: [{:author, MyApp.User, []}, {:creator, MyApp.User, []}]
          },
          MyApp.Task => %{relationships: [{:author, MyApp.User, []}]},
          MyApp.User => %{}
        })

      ops = [
        %{op: :rename_relationship, entity_type: MyApp.Task, from: :author, to: :creator, line: 3}
      ]

      result = render(ops, pre)

      assert result.transactional == [
               %{
                 op: :rename_column,
                 table: "my_app_task",
                 from: "author_id",
                 to: "creator_id",
                 revisions: true
               },
               %{
                 op: :rename_constraint,
                 table: "my_app_task",
                 from: "my_app_task_author_id_$fk",
                 to: "my_app_task_creator_id_$fk"
               }
             ]
    end

    test "leaves another entity type's to-many relationships of the same names alone" do
      pre =
        model(%{
          MyApp.Project => %{
            relationships: [{:labels, [MyApp.Tag], []}, {:tags, [MyApp.Tag], []}]
          },
          MyApp.Tag => %{},
          MyApp.Task => %{relationships: [{:tags, [MyApp.Tag], []}]}
        })

      ops = [
        %{op: :rename_relationship, entity_type: MyApp.Task, from: :tags, to: :labels, line: 3}
      ]

      result = render(ops, pre)

      assert result.transactional == [
               %{
                 op: :rename_table,
                 from: "my_app_task_tags_$join",
                 to: "my_app_task_labels_$join"
               },
               %{
                 op: :rename_constraint,
                 table: "my_app_task_labels_$join",
                 from: "my_app_task_tags_$join_$pk",
                 to: "my_app_task_labels_$join_$pk"
               },
               %{
                 op: :rename_constraint,
                 table: "my_app_task_labels_$join",
                 from: "my_app_task_tags_$join_source_id_$fk",
                 to: "my_app_task_labels_$join_source_id_$fk"
               },
               %{
                 op: :rename_constraint,
                 table: "my_app_task_labels_$join",
                 from: "my_app_task_tags_$join_target_id_$fk",
                 to: "my_app_task_labels_$join_target_id_$fk"
               }
             ]
    end

    test "renders a to-many relationship rename as its join table and derived names" do
      pre = model(%{MyApp.Tag => %{}, MyApp.Task => %{relationships: [{:tags, [MyApp.Tag], []}]}})

      ops = [
        %{op: :rename_relationship, entity_type: MyApp.Task, from: :tags, to: :labels, line: 3}
      ]

      result = render(ops, pre)

      assert op_kinds(result.transactional) == [
               :rename_table,
               :rename_constraint,
               :rename_constraint,
               :rename_constraint
             ]

      assert hd(result.transactional) == %{
               op: :rename_table,
               from: "my_app_task_tags_$join",
               to: "my_app_task_labels_$join"
             }
    end

    # Both of the store's enums derive SORTED, and a value rename moves a label without moving
    # its position - so a new label that sorts elsewhere leaves the database in an order the
    # model does not derive, which the drift check refuses on the next boot.
    test "renders an entity rename that moves its entity_type position as a rebuild" do
      pre = model(%{MyApp.Task => %{}, UserEntity => %{}})

      ops = [%{op: :rename_entity_type, from: UserEntity, to: MyApp.Zebra, line: 3}]

      result = render(ops, pre)

      assert Enum.find(result.transactional, &(&1.op == :rebuild_enum_type)) == %{
               op: :rebuild_enum_type,
               enum_type: "hologram_role_grant_entity_type_$enum",
               values: ["MyApp.Task", "MyApp.Zebra"],
               columns: [{"hologram_role_grant", "entity_type"}],
               remap: [
                 %{
                   from: "Hologram.Test.Fixtures.Entity.Module14",
                   to: "MyApp.Zebra",
                   scope: nil
                 }
               ]
             }

      refute Enum.any?(result.transactional, &(&1.op == :rename_enum_value))

      # The relabeled grants take the ids their new labels derive, right after the relabel.
      kinds = op_kinds(result.transactional)

      assert Enum.take(kinds, -2) == [
               :rebuild_enum_type,
               :rederive_grant_ids
             ]
    end

    test "renders an entity rename with no grant store without re-deriving grant ids" do
      pre = model(%{MyApp.Draft => %{}, MyApp.Tag => %{}})

      ops = [%{op: :rename_entity_type, from: MyApp.Draft, to: MyApp.Sketch, line: 3}]

      result = render(ops, pre)

      refute Enum.any?(result.transactional, &(&1.op == :rederive_grant_ids))
    end

    test "renders an entity rename that keeps its entity_type position as a value rename" do
      pre = model(%{MyApp.Task => %{}, UserEntity => %{}})

      ops = [%{op: :rename_entity_type, from: UserEntity, to: MyApp.Account, line: 3}]

      result = render(ops, pre)

      assert Enum.find(result.transactional, &(&1.op == :rename_enum_value)) == %{
               op: :rename_enum_value,
               enum_type: "hologram_role_grant_entity_type_$enum",
               from: "Hologram.Test.Fixtures.Entity.Module14",
               to: "MyApp.Account"
             }

      refute Enum.any?(result.transactional, &(&1.op == :rebuild_enum_type))
    end

    test "renders a role rename that moves its position as a rebuild" do
      pre =
        model(%{
          MyApp.Task => %{roles: [{:editor, []}, {:viewer, []}]},
          UserEntity => %{}
        })

      ops = [%{op: :rename_role, entity_type: MyApp.Task, from: :viewer, to: :admin, line: 3}]

      result = render(ops, pre)

      assert result.transactional == [
               %{
                 op: :rebuild_enum_type,
                 enum_type: "hologram_role_grant_role_$enum",
                 values: ["admin", "editor"],
                 columns: [{"hologram_role_grant", "role"}],
                 remap: [%{from: "viewer", to: "admin", scope: nil}]
               },
               %{
                 op: :rederive_grant_ids,
                 table: "hologram_role_grant",
                 column: "role",
                 from: "viewer",
                 value: "admin"
               }
             ]
    end

    test "renders a role rename no other entity type shares as a value rename" do
      pre = model(%{MyApp.Task => %{roles: [{:moderator, []}]}, UserEntity => %{}})

      ops = [
        %{op: :rename_role, entity_type: MyApp.Task, from: :moderator, to: :maintainer, line: 3}
      ]

      result = render(ops, pre)

      assert result.transactional == [
               %{
                 op: :rename_enum_value,
                 enum_type: "hologram_role_grant_role_$enum",
                 from: "moderator",
                 to: "maintainer"
               },
               %{
                 op: :rederive_grant_ids,
                 table: "hologram_role_grant",
                 column: "role",
                 from: "moderator",
                 value: "maintainer"
               }
             ]
    end

    test "renders a role rename another entity type shares as a scoped rebuild" do
      pre =
        model(%{
          MyApp.Other => %{roles: [{:editor, []}]},
          MyApp.Task => %{roles: [{:editor, []}]},
          UserEntity => %{}
        })

      ops = [%{op: :rename_role, entity_type: MyApp.Task, from: :editor, to: :reviewer, line: 3}]

      result = render(ops, pre)

      # A value rename would relabel MyApp.Other's grants too, and drop a value the model
      # still requires. The rebuild keeps "editor" for MyApp.Other and moves only the rows
      # whose entity_type is MyApp.Task.
      assert result.transactional == [
               %{
                 op: :rebuild_enum_type,
                 enum_type: "hologram_role_grant_role_$enum",
                 values: ["editor", "reviewer"],
                 columns: [{"hologram_role_grant", "role"}],
                 remap: [
                   %{
                     from: "editor",
                     to: "reviewer",
                     scope: {"entity_type", "MyApp.Task"}
                   }
                 ]
               },
               %{
                 op: :rederive_grant_ids,
                 table: "hologram_role_grant",
                 column: "role",
                 from: "editor",
                 value: "reviewer"
               }
             ]
    end

    # The label can be on grants an older delete_role left behind, which the preflight looks for.
    test "marks the scoped rebuild of a role rename to a label the role type has" do
      pre =
        model(%{
          MyApp.Other => %{roles: [{:editor, []}, {:viewer, []}]},
          MyApp.Task => %{roles: [{:editor, []}]},
          UserEntity => %{}
        })

      ops = [%{op: :rename_role, entity_type: MyApp.Task, from: :editor, to: :viewer, line: 3}]

      assert [rebuild_op, %{op: :rederive_grant_ids}] = render(ops, pre).transactional

      assert rebuild_op == %{
               op: :rebuild_enum_type,
               enum_type: "hologram_role_grant_role_$enum",
               values: ["editor", "viewer"],
               columns: [{"hologram_role_grant", "role"}],
               remap: [
                 %{from: "editor", to: "viewer", scope: {"entity_type", "MyApp.Task"}}
               ],
               renamed_role_of: {"entity_type", "MyApp.Task"}
             }
    end

    test "marks the unscoped rebuild of a role rename to a label the role type has" do
      pre =
        model(%{
          MyApp.Other => %{roles: [{:viewer, []}]},
          MyApp.Task => %{roles: [{:editor, []}]},
          UserEntity => %{}
        })

      ops = [%{op: :rename_role, entity_type: MyApp.Task, from: :editor, to: :viewer, line: 3}]

      assert [rebuild_op, %{op: :rederive_grant_ids}] = render(ops, pre).transactional

      assert rebuild_op == %{
               op: :rebuild_enum_type,
               enum_type: "hologram_role_grant_role_$enum",
               values: ["viewer"],
               columns: [{"hologram_role_grant", "role"}],
               remap: [%{from: "editor", to: "viewer", scope: nil}],
               renamed_role_of: {"entity_type", "MyApp.Task"}
             }
    end

    # The refusal of such a rename takes the file back, and the labels the renames above it gave.
    test "marks a role rename to a label the role type has below a rename that moved grants" do
      pre =
        model(%{
          MyApp.Other => %{roles: [{:editor, []}, {:viewer, []}]},
          MyApp.Task => %{roles: [{:editor, []}, {:owner, []}]},
          UserEntity => %{}
        })

      type_rename = %{op: :rename_entity_type, from: MyApp.Other, to: MyApp.Another, line: 3}

      other_role_rename = %{
        op: :rename_role,
        entity_type: MyApp.Task,
        from: :owner,
        to: :admin,
        line: 3
      }

      role_rename = %{
        op: :rename_role,
        entity_type: MyApp.Task,
        from: :editor,
        to: :viewer,
        line: 4
      }

      relabeled? = fn ops ->
        ops
        |> render(pre)
        |> Map.fetch!(:transactional)
        |> Enum.find(&Map.has_key?(&1, :renamed_role_of))
        |> Map.has_key?(:grants_relabeled)
      end

      assert relabeled?.([type_rename, role_rename])
      assert relabeled?.([other_role_rename, role_rename])
      refute relabeled?.([role_rename, other_role_rename])
    end

    test "renders a global role rename as the grant store's value rename" do
      pre = %{
        Model.empty()
        | entity_types: %{
            MyApp.Task => %{attributes: [], relationships: [], roles: [], uniques: []},
            UserEntity => %{attributes: [], relationships: [], roles: [], uniques: []}
          },
          roles: [{MyApp.Roles.Moderator, []}],
          user_entity_type: UserEntity
      }

      ops = [
        %{op: :rename_role, from: MyApp.Roles.Moderator, to: MyApp.Roles.Maintainer, line: 3}
      ]

      result = render(ops, pre)

      assert result.transactional == [
               %{
                 op: :rename_enum_value,
                 enum_type: "hologram_role_grant_role_$enum",
                 from: "MyApp.Roles.Moderator",
                 to: "MyApp.Roles.Maintainer"
               },
               %{
                 op: :rederive_grant_ids,
                 table: "hologram_role_grant",
                 column: "role",
                 from: "MyApp.Roles.Moderator",
                 value: "MyApp.Roles.Maintainer"
               }
             ]
    end

    test "renders an enum value rename as the attribute type's value rename" do
      pre =
        model(%{MyApp.Task => %{attributes: [{:status, :enum, [values: [:todo, :done]]}]}})

      ops = [
        %{
          op: :rename_enum_value,
          entity_type: MyApp.Task,
          attribute: :status,
          from: :done,
          to: :completed,
          line: 3
        }
      ]

      result = render(ops, pre)

      assert result.transactional == [
               %{
                 op: :rename_enum_value,
                 enum_type: "my_app_task_status_$enum",
                 from: "done",
                 to: "completed"
               }
             ]
    end

    test "renders renames and other changes in file order" do
      pre = model(%{MyApp.Draft => %{attributes: [{:title, :string, []}]}})

      ops = [
        %{op: :rename_entity_type, from: MyApp.Draft, to: MyApp.Sketch, line: 3},
        %{
          op: :add_attribute,
          entity_type: MyApp.Sketch,
          name: :summary,
          type: :string,
          opts: [optional: true],
          line: 4
        }
      ]

      result = render(ops, pre)
      kinds = op_kinds(result.transactional)

      assert Enum.at(kinds, 0) == :rename_table
      assert List.last(kinds) == :add_column

      add_columns = Enum.filter(result.transactional, &(&1.op == :add_column))

      assert Enum.map(add_columns, &{&1.table, &1.column}) == [
               {"my_app_sketch", "summary"},
               {"my_app_sketch", "summary_$search"},
               {"my_app_sketch", "summary_$sort"}
             ]
    end

    test "renders an attribute type change as its column alteration" do
      pre = model(%{MyApp.Task => %{attributes: [{:estimate, :integer, []}]}})

      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :estimate,
          changes: [type: :float],
          line: 3
        }
      ]

      result = render(ops, pre)

      assert [alter_column] = result.transactional
      assert alter_column.op == :alter_column
      assert alter_column.table == "my_app_task"
      assert alter_column.column == "estimate"
      assert alter_column.before.type == "int8"
      assert alter_column.after.type == "float8"
    end

    # An id and a uuid are the same 128-bit number in one uuid column, spelled apart only in
    # the entity struct.
    test "renders no statement for an attribute changed between :uuid and :id" do
      for {from_type, to_type} <- [{:uuid, :id}, {:id, :uuid}] do
        pre = model(%{MyApp.Task => %{attributes: [{:ref, from_type, []}]}})

        ops = [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :ref,
            changes: [type: to_type],
            line: 3
          }
        ]

        result = render(ops, pre)

        assert result.transactional == []
        assert result.tail == []
      end
    end

    test "applies a type change after the backfill of the attribute added above it" do
      pre = model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})

      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :estimate,
          type: :float,
          opts: [backfill: 7.5],
          line: 3
        },
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :estimate,
          changes: [type: :integer],
          line: 4
        }
      ]

      assert [add_column, alter_column] = render(ops, pre).transactional

      assert add_column.op == :add_column
      assert add_column.definition.type == "float8"
      assert add_column.backfill == 7.5

      assert alter_column.op == :alter_column
      assert alter_column.before.type == "float8"
      assert alter_column.after.type == "int8"
    end

    test "keeps a change restating the type of an attribute added with a backfill beside the add" do
      pre = model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})

      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :seats,
          type: :integer,
          opts: [backfill: 7],
          line: 3
        },
        %{
          op: :add_relationship,
          entity_type: MyApp.Task,
          name: :owner,
          type: MyApp.Owner,
          opts: [optional: true],
          line: 4
        },
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :seats,
          changes: [type: :integer],
          line: 5
        },
        %{op: :create_entity_type, entity_type: MyApp.Owner, line: 6}
      ]

      result = render(ops, pre)

      assert %{op: :add_column, column: "seats", backfill: 7} =
               Enum.find(result.transactional, &(&1[:column] == "seats"))

      refute Enum.any?(result.transactional, &(&1.op == :alter_column))
    end

    test "keeps a type change beside the add when the attribute added with a backfill was deleted" do
      pre = model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})

      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :seats,
          type: :integer,
          opts: [backfill: 7],
          line: 3
        },
        %{op: :delete_attribute, entity_type: MyApp.Task, name: :seats, line: 4},
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :seats,
          type: :integer,
          opts: [optional: true],
          line: 5
        },
        %{
          op: :add_relationship,
          entity_type: MyApp.Task,
          name: :owner,
          type: MyApp.Owner,
          opts: [optional: true],
          line: 6
        },
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :seats,
          changes: [type: :float],
          line: 7
        },
        %{op: :create_entity_type, entity_type: MyApp.Owner, line: 8}
      ]

      result = render(ops, pre)

      assert %{op: :add_column, column: "seats", definition: %{type: "float8"}} =
               seats = Enum.find(result.transactional, &(&1[:column] == "seats"))

      refute Map.has_key?(seats, :backfill)
      refute Enum.any?(result.transactional, &(&1.op == :alter_column))
    end

    test "renders an optional flip as its column nullability" do
      pre = model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})

      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :title,
          changes: [optional: true],
          line: 3
        }
      ]

      result = render(ops, pre)

      assert [alter_column] = result.transactional
      assert alter_column.op == :alter_column
      assert alter_column.before.null == false
      assert alter_column.after.null == true
    end

    test "carries a tightening's declared default as its fill" do
      pre = model(%{MyApp.Task => %{attributes: [{:amount, :integer, [optional: true]}]}})

      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :amount,
          changes: [optional: false, default: 5],
          line: 3
        },
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :amount, to: :cost, line: 4}
      ]

      result = render(ops, pre)

      assert %{column: "amount", fill: 5, fill_companions: []} =
               Enum.find(result.transactional, &(&1.op == :alter_column))
    end

    test "names a tightened string column's companions with its fill" do
      pre = model(%{MyApp.Task => %{attributes: [{:note, :string, [optional: true]}]}})

      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :note,
          changes: [optional: false, default: "Zed"],
          line: 3
        },
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :note, to: :remark, line: 4}
      ]

      result = render(ops, pre)

      assert %{
               column: "note",
               fill: "Zed",
               fill_companions: [sort_key: "note_$sort", search_key: "note_$search"],
               fill_member: {MyApp.Task, :note}
             } = Enum.find(result.transactional, &(&1.op == :alter_column))
    end

    test "leaves a tightening that also changes the type without a fill" do
      pre = model(%{MyApp.Task => %{attributes: [{:amount, :string, [optional: true]}]}})

      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :amount,
          changes: [type: :integer, optional: false, default: 5],
          line: 3
        }
      ]

      result = render(ops, pre)

      alter_column = Enum.find(result.transactional, &(&1.op == :alter_column))

      assert alter_column.after.null == false
      refute Map.has_key?(alter_column, :fill)
    end

    test "renders nothing for changes the physical schema does not carry" do
      pre =
        model(%{
          MyApp.Task => %{
            attributes: [{:priority, :integer, [optional: true]}],
            roles: [{:owner, []}]
          }
        })

      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :priority,
          changes: [default: 0],
          line: 3
        },
        %{
          op: :update_role,
          entity_type: MyApp.Task,
          name: :owner,
          changes: [granted_to: :creator],
          line: 4
        }
      ]

      result = render(ops, pre)

      assert result.transactional == []
      assert result.tail == []

      assert result.post_model ==
               model(%{
                 MyApp.Task => %{
                   attributes: [{:priority, :integer, [default: 0, optional: true]}],
                   roles: [{:owner, [granted_to: :creator]}]
                 }
               })
    end

    test "renders a deleted enum value as its type rebuild" do
      pre =
        model(%{
          MyApp.Task => %{attributes: [{:status, :enum, [values: [:todo, :doing, :done]]}]}
        })

      ops = [
        %{
          op: :delete_enum_value,
          entity_type: MyApp.Task,
          attribute: :status,
          value: :doing,
          line: 3
        }
      ]

      result = render(ops, pre)

      assert [rebuild] = result.transactional
      assert rebuild.op == :rebuild_enum_type
      assert rebuild.enum_type == "my_app_task_status_$enum"
      assert rebuild.values == ["todo", "done"]
      assert rebuild.columns == [{"my_app_task", "status"}]
    end

    test "renders reordered enum values as their type rebuild" do
      pre =
        model(%{
          MyApp.Task => %{attributes: [{:status, :enum, [values: [:todo, :doing, :done]]}]}
        })

      ops = [
        %{
          op: :reorder_enum_values,
          entity_type: MyApp.Task,
          attribute: :status,
          values: [:done, :todo, :doing],
          line: 3
        }
      ]

      result = render(ops, pre)

      assert [rebuild] = result.transactional
      assert rebuild.op == :rebuild_enum_type
      assert rebuild.values == ["done", "todo", "doing"]
    end

    test "renders a global role addition as the grant store's value" do
      pre = %{
        Model.empty()
        | entity_types: %{
            MyApp.Task => %{attributes: [], relationships: [], roles: [], uniques: []},
            UserEntity => %{attributes: [], relationships: [], roles: [], uniques: []}
          },
          roles: [],
          user_entity_type: UserEntity
      }

      ops = [%{op: :create_role, role: MyApp.Roles.Admin, opts: [], line: 3}]

      result = render(ops, pre)

      assert [add_enum_value] = result.transactional
      assert add_enum_value.op == :add_enum_value
      assert add_enum_value.enum_type == "hologram_role_grant_role_$enum"
      assert add_enum_value.value == "MyApp.Roles.Admin"
    end

    test "deletes the grants of a deleted role before the rebuild dropping its label" do
      pre =
        model(%{
          MyApp.Task => %{roles: [{:editor, []}, {:viewer, []}]},
          UserEntity => %{}
        })

      ops = [%{op: :delete_role, entity_type: MyApp.Task, name: :viewer, line: 3}]

      assert render(ops, pre).transactional == [
               %{
                 op: :delete_grants,
                 table: "hologram_role_grant",
                 grants: [%{"entity_type" => "MyApp.Task", "role" => "viewer"}]
               },
               rebuild("hologram_role_grant", "role", ["editor"])
             ]
    end

    test "deletes the grants of a deleted role whose label another entity type keeps" do
      pre =
        model(%{
          MyApp.Other => %{roles: [{:viewer, []}]},
          MyApp.Task => %{roles: [{:viewer, []}]},
          UserEntity => %{}
        })

      ops = [%{op: :delete_role, entity_type: MyApp.Task, name: :viewer, line: 3}]

      assert render(ops, pre).transactional == [
               %{
                 op: :delete_grants,
                 table: "hologram_role_grant",
                 grants: [%{"entity_type" => "MyApp.Task", "role" => "viewer"}]
               }
             ]
    end

    test "deletes the grants of all the roles a chunk deletes in one op" do
      base =
        model(%{
          MyApp.Other => %{roles: [{:viewer, []}]},
          MyApp.Task => %{roles: [{:editor, []}, {:viewer, []}]},
          UserEntity => %{}
        })

      pre = %{base | roles: [{MyApp.Roles.Admin, []}]}

      # The role deleted twice gives its labels once.
      ops = [
        %{op: :delete_role, entity_type: MyApp.Task, name: :viewer, line: 3},
        %{op: :delete_role, role: MyApp.Roles.Admin, line: 4},
        %{op: :delete_role, entity_type: MyApp.Other, name: :viewer, line: 5},
        %{op: :add_role, entity_type: MyApp.Task, name: :viewer, opts: [], line: 6},
        %{op: :delete_role, entity_type: MyApp.Task, name: :viewer, line: 7}
      ]

      assert render(ops, pre).transactional == [
               %{
                 op: :delete_grants,
                 table: "hologram_role_grant",
                 grants: [
                   %{"entity_type" => "MyApp.Task", "role" => "viewer"},
                   %{"entity_type" => nil, "role" => "MyApp.Roles.Admin"},
                   %{"entity_type" => "MyApp.Other", "role" => "viewer"}
                 ]
               },
               rebuild("hologram_role_grant", "role", ["editor"])
             ]
    end

    test "deletes no grants of a deleted role in a file emptying the grant store by then" do
      pre =
        model(%{
          MyApp.Task => %{attributes: [{:title, :string, []}], roles: [{:viewer, []}]},
          UserEntity => %{}
        })

      empty = %{op: :delete_role_grants, line: 3}
      delete = %{op: :delete_role, entity_type: MyApp.Task, name: :viewer, line: 4}

      # A rename starts a chunk of its own.
      rename = %{
        op: :rename_attribute,
        entity_type: MyApp.Task,
        from: :title,
        to: :name,
        line: 5
      }

      kinds = fn ops -> op_kinds(render(ops, pre).transactional) end

      assert :delete_grants in kinds.([delete])
      refute :delete_grants in kinds.([empty, delete])
      refute :delete_grants in kinds.([delete, empty])

      assert :delete_grants in kinds.([rename, delete])
      refute :delete_grants in kinds.([empty, rename, delete])

      # The store isn't empty yet where the first chunk deletes the role.
      assert :delete_grants in kinds.([delete, rename, empty])
    end

    test "deletes no grants of a deleted role without a grant store" do
      with_store = model(%{MyApp.Task => %{roles: [{:viewer, []}]}, UserEntity => %{}})
      without_store = Map.put(with_store, :user_entity_type, nil)
      ops = [%{op: :delete_role, entity_type: MyApp.Task, name: :viewer, line: 3}]

      assert :delete_grants in op_kinds(render(ops, with_store).transactional)
      assert render(ops, without_store).transactional == []
    end

    test "deletes no grants on an entity type created in the same chunk" do
      with_type = model(%{MyApp.Archive => %{}, UserEntity => %{}})
      without_type = model(%{UserEntity => %{}})

      create = %{op: :create_entity_type, entity_type: MyApp.Archive, line: 3}
      delete = %{op: :delete_entity_type, entity_type: MyApp.Archive, line: 4}

      assert :delete_grants in op_kinds(render([delete], with_type).transactional)
      refute :delete_grants in op_kinds(render([create, delete], without_type).transactional)
    end

    test "deletes no grants of a role added in the same chunk" do
      without_roles = model(%{MyApp.Task => %{}, UserEntity => %{}})

      with_roles = %{
        model(%{MyApp.Task => %{roles: [{:viewer, []}]}, UserEntity => %{}})
        | roles: [{MyApp.Roles.Admin, []}]
      }

      deletes = [
        %{op: :delete_role, entity_type: MyApp.Task, name: :viewer, line: 7},
        %{op: :delete_role, role: MyApp.Roles.Admin, line: 8}
      ]

      adds = [
        %{op: :add_role, entity_type: MyApp.Task, name: :viewer, opts: [], line: 3},
        %{op: :create_role, role: MyApp.Roles.Admin, opts: [], line: 4}
      ]

      # The role of an entity type the chunk creates is in no model before it.
      created = [
        %{op: :create_entity_type, entity_type: MyApp.Other, line: 5},
        %{op: :add_role, entity_type: MyApp.Other, name: :viewer, opts: [], line: 6},
        %{op: :delete_role, entity_type: MyApp.Other, name: :viewer, line: 9}
      ]

      assert :delete_grants in op_kinds(render(deletes, with_roles).transactional)

      added_ops = Enum.concat([adds, created, deletes])

      refute :delete_grants in op_kinds(render(added_ops, without_roles).transactional)
    end

    # set_user_entity_type carries no physical form of its own - the grant store is derived,
    # so its DDL falls out of the diff between the models the op folds between. These pin
    # what that produces, which is why they needed no renderer change to pass.
    test "renders the first user entity type as the grant store's creation" do
      without_user_type = model(%{UserEntity => %{}})
      pre = Map.put(without_user_type, :user_entity_type, nil)
      ops = [%{op: :set_user_entity_type, entity_type: UserEntity, line: 3}]

      result = render(ops, pre)

      assert op_kinds(result.transactional) == [
               :create_enum_type,
               :create_enum_type,
               :create_table,
               :add_foreign_key,
               :add_foreign_key,
               :create_index
             ]

      assert Enum.find(result.transactional, &(&1.op == :create_table)).table ==
               "hologram_role_grant"

      assert result.tail == []
    end

    test "empties the grant store before re-pointing its references" do
      pre = model(%{MyApp.Member => %{}, UserEntity => %{}})

      ops = [
        %{op: :delete_role_grants, line: 3},
        %{op: :set_user_entity_type, entity_type: MyApp.Member, line: 4}
      ]

      result = render(ops, pre)

      # The delete comes FIRST: the added keys validate against whatever rows remain, so
      # emptying the store after them would be emptying it too late.
      assert op_kinds(result.transactional) == [
               :delete_role_grants,
               :drop_foreign_key,
               :drop_foreign_key,
               :add_foreign_key,
               :add_foreign_key
             ]

      assert hd(result.transactional).table == "hologram_role_grant"
      assert result.tail == []
    end

    test "empties the grant store before dropping it" do
      pre = model(%{UserEntity => %{}})

      ops = [
        %{op: :delete_role_grants, line: 3},
        %{op: :set_user_entity_type, entity_type: nil, line: 4}
      ]

      result = render(ops, pre)

      # The store's two references to the user entity type drop ahead of the table itself,
      # so the user entity table is droppable whatever the two names sort like.
      assert op_kinds(result.transactional) == [
               :delete_role_grants,
               :drop_foreign_key,
               :drop_foreign_key,
               :drop_table,
               :drop_enum_type,
               :drop_enum_type
             ]

      assert result.tail == []
    end

    test "renders a widened relationship as its join table, the values moving into it" do
      pre = model(%{MyApp.Tag => %{}, MyApp.Task => %{relationships: [{:tags, MyApp.Tag, []}]}})

      ops = [
        %{
          op: :update_relationship,
          entity_type: MyApp.Task,
          name: :tags,
          changes: [type: [MyApp.Tag]],
          line: 3
        }
      ]

      result = render(ops, pre)
      kinds = op_kinds(result.transactional)

      # The join table exists before the values move, and the column they came from
      # survives until they have.
      assert Enum.find_index(kinds, &(&1 == :create_table)) <
               Enum.find_index(kinds, &(&1 == :widen_to_many))

      assert Enum.find_index(kinds, &(&1 == :widen_to_many)) <
               Enum.find_index(kinds, &(&1 == :drop_column))

      assert Enum.find(result.transactional, &(&1.op == :widen_to_many)) == %{
               op: :widen_to_many,
               table: "my_app_task",
               join_table: "my_app_task_tags_$join",
               column: "tags_id"
             }
    end

    test "refuses to narrow a relationship whose rows may hold several targets" do
      pre = model(%{MyApp.Tag => %{}, MyApp.Task => %{relationships: [{:tags, [MyApp.Tag], []}]}})

      ops = [
        %{
          op: :update_relationship,
          entity_type: MyApp.Task,
          name: :tags,
          changes: [type: MyApp.Tag],
          line: 3
        }
      ]

      expected_msg =
        "changing relationship :tags on MyApp.Task from to-many to to-one is not supported - " <>
          "a row holding several targets has no one target to keep - " <>
          "delete the relationship and add it with the new cardinality, " <>
          "or write the migration that picks the survivors"

      assert_error Hologram.CompileError, expected_msg, fn -> render(ops, pre) end
    end

    test "renders a relationship pointed at another entity type as its reference change" do
      pre =
        model(%{
          MyApp.Account => %{},
          MyApp.Task => %{relationships: [{:author, MyApp.User, []}]},
          MyApp.User => %{}
        })

      ops = [
        %{
          op: :update_relationship,
          entity_type: MyApp.Task,
          name: :author,
          changes: [type: MyApp.Account],
          line: 3
        }
      ]

      result = render(ops, pre)

      assert op_kinds(result.transactional) == [:drop_foreign_key, :add_foreign_key]

      assert Enum.find(result.transactional, &(&1.op == :add_foreign_key)).references ==
               "my_app_account"
    end

    test "renders an added enum value as its type value" do
      pre =
        model(%{MyApp.Task => %{attributes: [{:status, :enum, [values: [:todo, :done]]}]}})

      ops = [
        %{
          op: :add_enum_value,
          entity_type: MyApp.Task,
          attribute: :status,
          value: :archived,
          opts: [],
          line: 3
        }
      ]

      result = render(ops, pre)

      assert [add_enum_value] = result.transactional
      assert add_enum_value.op == :add_enum_value
      assert add_enum_value.enum_type == "my_app_task_status_$enum"
      assert add_enum_value.value == "archived"
    end

    # The born-here exemption is the file's: Job is created before the rename, and the
    # required attribute added after it lands on Job's empty table.
    test "renders a required attribute added to an entity the same file created before a rename" do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Job, line: 3},
        %{
          op: :add_attribute,
          entity_type: MyApp.Job,
          name: :title,
          type: :string,
          opts: [],
          line: 4
        },
        %{op: :rename_attribute, entity_type: MyApp.Job, from: :title, to: :name, line: 6},
        %{
          op: :add_attribute,
          entity_type: MyApp.Job,
          name: :code,
          type: :integer,
          opts: [],
          line: 8
        }
      ]

      result = render(ops, Model.empty())

      assert %{table: "my_app_job", column: "code"} =
               Enum.find(result.transactional, &(&1.op == :add_column))

      assert result.post_model.entity_types[MyApp.Job].attributes == [
               {:code, :integer, []},
               {:name, :string, []}
             ]
    end

    test "refuses a required attribute added to an entity that predates the file" do
      pre = model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})

      ops = [
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :title, to: :name, line: 3},
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :code,
          type: :integer,
          opts: [],
          line: 4
        }
      ]

      expected_msg =
        "required attributes added without a value for existing rows - :code on MyApp.Task - " <>
          "declare backfill: <value> for a one-time value, default: <value> to give every row " <>
          "one, or optional: true to leave them empty"

      assert_error Hologram.CompileError, expected_msg, fn -> render(ops, pre) end
    end

    # The cycle check guards rows that could never be inserted, so only the model the file leaves
    # needs it: the tables closing this cycle are new and empty, and the file breaks it.
    test "applies a file whose required to-one cycle stands only between renames" do
      ops = cycle_ops([cycle_break_op()])

      result = render(ops, model(%{}))

      assert {:b, MyApp.B, [optional: true]} in result.post_model.entity_types[MyApp.A].relationships

      expected_msg =
        normalize_newlines("""
        cyclic required to-one relationships - no row in such a cycle can ever be created, mark at least one relationship in each cycle as optional: true:
          * MyApp.A (relationship :b) -> MyApp.B (relationship :a) -> MyApp.A\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        render(cycle_ops(), model(%{}))
      end
    end

    test "applies a file whose required to-one cycle stands only above a computed add" do
      pre = model(%{MyApp.Task => %{attributes: [{:seats, :integer, []}]}})

      computed_add = %{
        op: :add_attribute,
        entity_type: MyApp.Task,
        name: :copy,
        type: :integer,
        opts: [optional: true, backfill: %Value{term: {:name, [:seats]}}],
        line: 9
      }

      ops = cycle_ops([computed_add, cycle_break_op()])

      result = render(ops, pre)

      assert {:b, MyApp.B, [optional: true]} in result.post_model.entity_types[MyApp.A].relationships
    end

    # Each grant delete renders first in its chunk, so one in an earlier chunk has emptied the
    # store before a later chunk moves its references onto the new user entity type.
    test "applies a user entity type change whose grant delete the file puts above a rename" do
      pre =
        model(%{
          MyApp.Member => %{},
          MyApp.Task => %{attributes: [{:title, :string, []}]},
          UserEntity => %{}
        })

      ops = [
        %{op: :delete_role_grants, line: 3},
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :title, to: :name, line: 4},
        %{op: :set_user_entity_type, entity_type: MyApp.Member, line: 5}
      ]

      result = render(ops, pre)
      kinds = op_kinds(result.transactional)

      assert hd(kinds) == :delete_role_grants
      assert :add_foreign_key in kinds
      assert result.post_model.user_entity_type == MyApp.Member
    end

    test "applies a user entity type delete whose grant delete the file puts above a rename" do
      pre =
        model(%{
          MyApp.Task => %{attributes: [{:title, :string, []}]},
          UserEntity => %{}
        })

      ops = [
        %{op: :delete_role_grants, line: 3},
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :title, to: :name, line: 4},
        %{op: :delete_entity_type, entity_type: UserEntity, line: 5}
      ]

      result = render(ops, pre)
      kinds = op_kinds(result.transactional)

      assert hd(kinds) == :delete_role_grants
      assert :drop_foreign_key in kinds
      assert result.post_model.user_entity_type == nil
    end

    # Each chunk applies on its own, so a grant delete in a later chunk would render after
    # the store's references had already moved onto the new user entity type.
    test "refuses a user entity type change whose grant delete the file puts after a rename" do
      pre =
        model(%{
          MyApp.Member => %{},
          MyApp.Task => %{attributes: [{:title, :string, []}]},
          UserEntity => %{}
        })

      ops = [
        %{op: :set_user_entity_type, entity_type: MyApp.Member, line: 3},
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :title, to: :name, line: 4},
        %{op: :delete_role_grants, line: 5}
      ]

      expected_msg =
        "the user entity type changes from #{inspect(UserEntity)} to MyApp.Member, " <>
          "and role grants reference #{inspect(UserEntity)} rows - add " <>
          "`delete_role_grants()` above it, which empties the role grant store in the " <>
          "same migration"

      assert_error Hologram.CompileError, expected_msg, fn -> render(ops, pre) end
    end

    # The same for a target deleted in one chunk and its inbound relationship in a later
    # one: the table would drop while the foreign key onto it still stands.
    test "refuses a deleted target whose inbound relationship the file deletes after a rename" do
      pre =
        model(%{
          MyApp.Task => %{
            attributes: [{:title, :string, []}],
            relationships: [{:author, MyApp.User, []}]
          },
          MyApp.User => %{}
        })

      ops = [
        %{op: :delete_entity_type, entity_type: MyApp.User, line: 3},
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :title, to: :name, line: 4},
        %{op: :delete_relationship, entity_type: MyApp.Task, name: :author, line: 5}
      ]

      expected_msg =
        "relationship targets deleted at this point in migration history - " <>
          ":author on MyApp.Task targets MyApp.User - delete the relationship in the " <>
          "migration that deletes its target, or an earlier one"

      assert_error Hologram.CompileError, expected_msg, fn -> render(ops, pre) end
    end

    test "returns an empty render for ops with no physical shadow" do
      pre = model(%{MyApp.Task => %{roles: [{:editor, []}]}})

      ops = [
        %{
          op: :update_role,
          entity_type: MyApp.Task,
          name: :editor,
          changes: [granted_to: :creator],
          line: 3
        }
      ]

      result = render(ops, pre)

      assert result.transactional == []
      assert result.tail == []

      assert result.post_model ==
               model(%{MyApp.Task => %{roles: [{:editor, [granted_to: :creator]}]}})
    end
  end

  describe "render/2, the removals" do
    setup do
      pre_model =
        model(%{
          MyApp.Place => %{},
          MyApp.Task => %{
            attributes: [{:code, :integer, [optional: true]}, {:title, :string, []}],
            relationships: [{:place, MyApp.Place, [optional: true]}]
          }
        })

      [pre_model: pre_model]
    end

    defp removed(kind, name, line) do
      %{op: kind, entity_type: MyApp.Task, name: name, line: line}
    end

    defp renamed(name, to, line) do
      %{op: :rename_attribute, entity_type: MyApp.Task, from: name, to: to, line: line}
    end

    defp removals(ops, pre_model), do: render(ops, pre_model).removals

    test "names a dropped attribute's column as it stood before the file", %{
      pre_model: pre_model
    } do
      assert removals([removed(:delete_attribute, :code, 3)], pre_model) == [
               %{op: :drop_column, table: "my_app_task", column: "code"}
             ]
    end

    test "names a column renamed and then dropped by its name before the file", %{
      pre_model: pre_model
    } do
      ops = [renamed(:code, :number, 3), removed(:delete_attribute, :number, 4)]

      assert removals(ops, pre_model) == [
               %{op: :drop_column, table: "my_app_task", column: "code"}
             ]
    end

    test "follows two columns swapping names to their names before the file", %{
      pre_model: pre_model
    } do
      pre_model =
        put_in(
          pre_model.entity_types[MyApp.Task].attributes,
          [{:code, :integer, [optional: true]}, {:rank, :integer, [optional: true]}]
        )

      ops = [
        renamed(:code, :swap, 3),
        renamed(:rank, :code, 4),
        renamed(:swap, :rank, 5),
        removed(:delete_attribute, :code, 6)
      ]

      assert removals(ops, pre_model) == [
               %{op: :drop_column, table: "my_app_task", column: "rank"}
             ]
    end

    test "names a column dropped from a renamed table under the table's name before the file", %{
      pre_model: pre_model
    } do
      ops = [
        %{op: :rename_entity_type, from: MyApp.Task, to: MyApp.Job, line: 3},
        %{op: :delete_attribute, entity_type: MyApp.Job, name: :code, line: 4}
      ]

      assert removals(ops, pre_model) == [
               %{op: :drop_column, table: "my_app_task", column: "code"}
             ]
    end

    test "leaves out a column the file added and dropped again", %{pre_model: pre_model} do
      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :rank,
          type: :integer,
          opts: [optional: true],
          line: 3
        },
        renamed(:rank, :position, 4),
        removed(:delete_attribute, :position, 5)
      ]

      assert removals(ops, pre_model) == []
    end

    test "names a column dropped and added again in one chunk once", %{pre_model: pre_model} do
      ops = [
        removed(:delete_attribute, :code, 3),
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :code,
          type: :integer,
          opts: [optional: true],
          line: 4
        }
      ]

      assert removals(ops, pre_model) == [
               %{op: :drop_column, table: "my_app_task", column: "code"}
             ]
    end

    test "leaves out the column of a to-one widened to a to-many", %{pre_model: pre_model} do
      ops = [
        %{
          op: :update_relationship,
          entity_type: MyApp.Task,
          name: :place,
          changes: [type: [MyApp.Place], optional: false],
          line: 3
        }
      ]

      assert removals(ops, pre_model) == []
    end

    test "names a dropped to-one's column", %{pre_model: pre_model} do
      assert removals([removed(:delete_relationship, :place, 3)], pre_model) == [
               %{op: :drop_column, table: "my_app_task", column: "place_id"}
             ]
    end

    test "names a dropped attribute's companion columns too", %{pre_model: pre_model} do
      assert removals([removed(:delete_attribute, :title, 3)], pre_model) == [
               %{op: :drop_column, table: "my_app_task", column: "title"},
               %{op: :drop_column, table: "my_app_task", column: "title_$search"},
               %{op: :drop_column, table: "my_app_task", column: "title_$sort"}
             ]
    end

    test "names a deleted entity type's table as it stood before the file", %{
      pre_model: pre_model
    } do
      ops = [
        %{op: :rename_entity_type, from: MyApp.Task, to: MyApp.Job, line: 3},
        %{op: :delete_entity_type, entity_type: MyApp.Job, line: 4}
      ]

      assert removals(ops, pre_model) == [%{op: :drop_table, table: "my_app_task"}]
    end

    # The rename puts the drops in chunks of their own, so the column's drop renders on its own.
    test "names a deleted entity type's table in place of its columns dropped before", %{
      pre_model: pre_model
    } do
      ops = [
        removed(:delete_attribute, :code, 3),
        renamed(:title, :name, 4),
        %{op: :delete_entity_type, entity_type: MyApp.Task, line: 5}
      ]

      assert removals(ops, pre_model) == [%{op: :drop_table, table: "my_app_task"}]
    end

    test "keeps a to-one's column dropped ahead of the type it pointed at", %{
      pre_model: pre_model
    } do
      ops = [
        removed(:delete_relationship, :place, 3),
        %{op: :delete_entity_type, entity_type: MyApp.Place, line: 4}
      ]

      assert removals(ops, pre_model) == [
               %{op: :drop_column, table: "my_app_task", column: "place_id"},
               %{op: :drop_table, table: "my_app_place"}
             ]
    end

    test "leaves out the table of an entity type the file created and deleted again", %{
      pre_model: pre_model
    } do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Stop, line: 3},
        %{op: :delete_entity_type, entity_type: MyApp.Stop, line: 4}
      ]

      assert removals(ops, pre_model) == []
    end

    test "names the join table of a deleted to-many", %{pre_model: pre_model} do
      pre_model =
        put_in(
          pre_model.entity_types[MyApp.Task].relationships,
          [{:places, [MyApp.Place], []}]
        )

      assert removals([removed(:delete_relationship, :places, 3)], pre_model) == [
               %{op: :drop_table, table: "my_app_task_places_$join"}
             ]
    end

    test "names the role grant store emptied on a user entity type change" do
      pre_model = model(%{UserEntity => %{}, MyApp.Member => %{}})

      ops = [
        %{op: :delete_role_grants, line: 3},
        %{op: :set_user_entity_type, entity_type: MyApp.Member, line: 4}
      ]

      assert removals(ops, pre_model) == [%{op: :delete_rows, table: "hologram_role_grant"}]
    end

    test "names the role grant store dropped with the user entity type once" do
      pre_model = model(%{UserEntity => %{}, MyApp.Member => %{}})

      ops = [
        %{op: :delete_role_grants, line: 3},
        %{op: :delete_entity_type, entity_type: UserEntity, line: 4}
      ]

      assert removals(ops, pre_model) == [
               %{op: :drop_table, table: "hologram_role_grant"},
               %{op: :drop_table, table: Mapper.table_name(UserEntity)}
             ]
    end

    defp grants_model(other_roles) do
      model(%{
        MyApp.Other => %{roles: Enum.map(other_roles, &{&1, []})},
        MyApp.Task => %{
          attributes: [{:code, :integer, [optional: true]}],
          roles: [{:editor, []}, {:viewer, []}]
        },
        UserEntity => %{}
      })
    end

    defp grants_removal(labels) do
      %{
        op: :delete_grants,
        table: "hologram_role_grant",
        grants:
          Enum.map(labels, fn {entity_type, role} ->
            %{"entity_type" => entity_type, "role" => role}
          end)
      }
    end

    defp role_deleted(entity_type, name, line) do
      %{op: :delete_role, entity_type: entity_type, name: name, line: line}
    end

    defp role_renamed(from, to, line) do
      %{op: :rename_role, entity_type: MyApp.Task, from: from, to: to, line: line}
    end

    test "names the grants of a deleted role by their labels" do
      assert removals([role_deleted(MyApp.Task, :viewer, 3)], grants_model([])) == [
               grants_removal([{"MyApp.Task", "viewer"}])
             ]
    end

    test "traces a deleted role's grants back through a rename of every row holding the label" do
      ops = [role_renamed(:viewer, :reader, 3), role_deleted(MyApp.Task, :reader, 4)]

      # No grant held the new label before the file, so the labels with it match none.
      assert removals(ops, grants_model([])) == [
               grants_removal([{"MyApp.Task", "viewer"}, {"MyApp.Task", "reader"}])
             ]
    end

    test "traces a deleted role's grants back through a rename on its entity type only" do
      rename = role_renamed(:viewer, :reader, 3)
      pre_model = grants_model([:reader, :viewer])

      assert removals([rename, role_deleted(MyApp.Task, :reader, 4)], pre_model) == [
               grants_removal([{"MyApp.Task", "viewer"}, {"MyApp.Task", "reader"}])
             ]

      # Out of the rename's scope, the labels are the ones before the file.
      assert removals([rename, role_deleted(MyApp.Other, :reader, 4)], pre_model) == [
               grants_removal([{"MyApp.Other", "reader"}])
             ]
    end

    # The rename moves every row holding the label, no other entity type declaring it, but the other
    # one's grants hold the new label before it.
    test "keeps the label of a deleted role whose name another entity type's rename takes" do
      ops = [
        role_deleted(MyApp.Task, :viewer, 3),
        role_renamed(:editor, :viewer, 4),
        role_deleted(MyApp.Other, :viewer, 5)
      ]

      assert [_task_grants, %{grants: grants}] = removals(ops, grants_model([:viewer]))
      assert %{"entity_type" => "MyApp.Other", "role" => "viewer"} in grants
    end

    test "names no grants of a role added under a name a rename above freed" do
      ops = [
        role_renamed(:viewer, :reader, 3),
        %{op: :add_role, entity_type: MyApp.Task, name: :viewer, opts: [], line: 4},
        # A rename starts a chunk of its own, so the role is in the model before the delete's.
        renamed(:code, :number, 5),
        role_deleted(MyApp.Task, :viewer, 6)
      ]

      rendered = render(ops, grants_model([]))

      assert :delete_grants in op_kinds(rendered.transactional)
      assert rendered.removals == []
    end

    test "leaves labels alone through a rename of an app's enum value" do
      pre_model =
        put_in(
          grants_model([]).entity_types[MyApp.Task].attributes,
          [{:status, :enum, [optional: true, values: [:closed, :open]]}]
        )

      ops = [
        %{
          op: :rename_enum_value,
          entity_type: MyApp.Task,
          attribute: :status,
          from: :open,
          to: :viewer,
          line: 3
        },
        role_deleted(MyApp.Task, :viewer, 4)
      ]

      assert removals(ops, pre_model) == [grants_removal([{"MyApp.Task", "viewer"}])]
    end

    test "names the role grant store emptied later in place of a deleted role's grants" do
      pre_model = grants_model([])

      # A rename starts a chunk of its own, so the role's grants are deleted before the store's.
      ops = [role_deleted(MyApp.Task, :viewer, 3), renamed(:code, :number, 4)]
      empty = %{op: :delete_role_grants, line: 5}

      assert removals(ops, pre_model) == [grants_removal([{"MyApp.Task", "viewer"}])]

      assert removals(Enum.concat(ops, [empty]), pre_model) == [
               %{op: :delete_rows, table: "hologram_role_grant"}
             ]
    end

    test "names the role grant store emptied twice once" do
      empty = %{op: :delete_role_grants, line: 3}
      rendered = render([empty, renamed(:code, :number, 4), empty], grants_model([]))

      assert Enum.count(rendered.transactional, &(&1.op == :delete_role_grants)) == 2
      assert rendered.removals == [%{op: :delete_rows, table: "hologram_role_grant"}]
    end

    test "names no grants of a role deleted in a file making the role grant store" do
      pre_model = %{grants_model([]) | user_entity_type: nil}

      ops = [
        %{op: :set_user_entity_type, entity_type: UserEntity, line: 3},
        renamed(:code, :number, 4),
        role_deleted(MyApp.Task, :viewer, 5)
      ]

      rendered = render(ops, pre_model)

      assert :delete_grants in op_kinds(rendered.transactional)
      assert rendered.removals == []
    end

    test "names the role grant store dropped later in place of a deleted role's grants" do
      pre_model = grants_model([])
      ops = [role_deleted(MyApp.Task, :viewer, 3), renamed(:code, :number, 4)]

      drop = [
        %{op: :delete_role_grants, line: 5},
        %{op: :delete_entity_type, entity_type: UserEntity, line: 6}
      ]

      assert removals(ops, pre_model) == [grants_removal([{"MyApp.Task", "viewer"}])]

      assert removals(ops ++ drop, pre_model) == [
               %{op: :drop_table, table: "hologram_role_grant"},
               %{op: :drop_table, table: Mapper.table_name(UserEntity)}
             ]
    end
  end

  describe "render/2, the filled columns" do
    setup do
      pre_model =
        model(%{
          MyApp.Task => %{attributes: [{:code, :integer, [optional: true]}]}
        })

      [pre_model: pre_model]
    end

    defp added(name, opts, line) do
      %{
        op: :add_attribute,
        entity_type: MyApp.Task,
        name: name,
        type: :integer,
        opts: opts,
        line: line
      }
    end

    defp converted(line) do
      %{
        op: :update_attribute,
        entity_type: MyApp.Task,
        name: :code,
        changes: [type: :string],
        line: line
      }
    end

    defp filled(ops, pre_model), do: render(ops, pre_model).filled

    defp tightened(changes, line) do
      %{op: :update_attribute, entity_type: MyApp.Task, name: :code, changes: changes, line: line}
    end

    test "names a constant fill of an added column, whose rows held nil", %{pre_model: pre_model} do
      assert filled([added(:rank, [optional: true, backfill: 3], 3)], pre_model) == [
               %{column: "rank", number: 1, old_nil: true, scope: :all, table: "my_app_task"}
             ]
    end

    test "names a computed fill of every row of an added column", %{pre_model: pre_model} do
      ops = [added(:rank, [optional: true, backfill: %Value{term: {:name, [:code]}}], 3)]

      assert filled(ops, pre_model) == [
               %{column: "rank", number: 1, old_nil: true, scope: :all, table: "my_app_task"}
             ]
    end

    test "names a type change of a column standing before the file as writing its values", %{
      pre_model: pre_model
    } do
      assert filled([converted(3)], pre_model) == [
               %{
                 column: "code",
                 number: 1,
                 old_nil: false,
                 scope: :non_null,
                 table: "my_app_task"
               }
             ]
    end

    test "leaves out an added column without a backfill", %{pre_model: pre_model} do
      assert filled([added(:rank, [optional: true], 3)], pre_model) == []
    end

    # The diff applies an add ahead of a type change in one chunk.
    test "numbers the steps in the order they apply", %{pre_model: pre_model} do
      ops = [converted(3), added(:rank, [optional: true, backfill: 3], 4)]

      numbered =
        ops
        |> filled(pre_model)
        |> Enum.map(&{&1.number, &1.column})

      assert numbered == [
               {1, "rank"},
               {2, "code"}
             ]
    end

    test "names a filled column by the name the file leaves", %{pre_model: pre_model} do
      ops = [
        added(:rank, [optional: true, backfill: 3], 3),
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :rank, to: :position, line: 4},
        %{op: :rename_entity_type, from: MyApp.Task, to: MyApp.Job, line: 5}
      ]

      assert filled(ops, pre_model) == [
               %{column: "position", number: 1, old_nil: true, scope: :all, table: "my_app_job"}
             ]
    end

    test "leaves out a column the file fills and drops again", %{pre_model: pre_model} do
      ops = [
        added(:rank, [optional: true, backfill: 3], 3),
        %{op: :delete_attribute, entity_type: MyApp.Task, name: :rank, line: 4}
      ]

      assert filled(ops, pre_model) == []
    end

    test "leaves out the columns of a table the file drops", %{pre_model: pre_model} do
      ops = [converted(3), %{op: :delete_entity_type, entity_type: MyApp.Task, line: 4}]

      assert filled(ops, pre_model) == []
    end

    test "names a value given on turning a column required, numbered on its op", %{
      pre_model: pre_model
    } do
      ops = [tightened([optional: false, backfill: 7], 3)]
      rendered = render(ops, pre_model)

      assert rendered.filled == [
               %{column: "code", number: 1, old_nil: true, scope: :ids, table: "my_app_task"}
             ]

      assert [%{op: :alter_column, fill_number: 1}] = rendered.transactional
    end

    test "names a computed fill of the rows holding nil, numbered on its op", %{
      pre_model: pre_model
    } do
      ops = [
        added(:rank, [optional: true], 3),
        tightened([optional: false, backfill: %Value{term: {:name, [:rank]}}], 4)
      ]

      rendered = render(ops, pre_model)

      assert rendered.filled == [
               %{column: "code", number: 1, old_nil: true, scope: :ids, table: "my_app_task"}
             ]

      assert [%{fill_number: 1}] = Enum.filter(rendered.transactional, &(&1.op == :fill_column))
    end

    test "numbers a fill of the rows holding nil among the other steps", %{pre_model: pre_model} do
      ops = [
        added(:rank, [optional: true, backfill: 3], 3),
        tightened([optional: false, backfill: 7], 4)
      ]

      rendered = render(ops, pre_model)

      assert Enum.map(rendered.filled, &{&1.number, &1.column, &1.scope}) == [
               {1, "rank", :all},
               {2, "code", :ids}
             ]

      assert [%{fill_number: 2}] = Enum.filter(rendered.transactional, &Map.has_key?(&1, :fill))
    end
  end

  describe "render/2, the retarget marks" do
    setup do
      pre_model =
        model(%{
          MyApp.Stop => %{},
          MyApp.Trip => %{
            relationships: [
              {:owner, MyApp.User, [optional: true]},
              {:riders, [MyApp.User], []},
              {:reviewer, MyApp.User, [optional: true]}
            ]
          },
          MyApp.User => %{}
        })

      [pre_model: pre_model]
    end

    defp retarget(name, changes, line \\ 3) do
      %{
        op: :update_relationship,
        entity_type: MyApp.Trip,
        name: name,
        changes: changes,
        line: line
      }
    end

    defp marked(ops, pre_model) do
      ops
      |> render(pre_model)
      |> Map.fetch!(:transactional)
      |> Enum.filter(&Map.has_key?(&1, :retarget))
    end

    test "marks the key a to-one retarget adds", %{pre_model: pre_model} do
      ops = [retarget(:owner, type: MyApp.Stop, optional: false)]

      assert [%{op: :add_foreign_key, table: "my_app_trip", column: "owner_id"} = op] =
               marked(ops, pre_model)

      assert op.retarget == %{
               entity_type: MyApp.Trip,
               name: :owner,
               line: 3,
               old_target: MyApp.User,
               target: MyApp.Stop,
               references: "my_app_stop",
               cardinality: :one,
               optional: false,
               job_actor: false
             }
    end

    test "marks the join table key a to-many retarget adds", %{pre_model: pre_model} do
      ops = [retarget(:riders, type: [MyApp.Stop])]

      assert [
               %{op: :add_foreign_key, table: "my_app_trip_riders_$join", column: "target_id"} =
                 op
             ] =
               marked(ops, pre_model)

      assert op.retarget == %{
               entity_type: MyApp.Trip,
               name: :riders,
               line: 3,
               old_target: MyApp.User,
               target: MyApp.Stop,
               references: "my_app_stop",
               cardinality: :many,
               optional: nil,
               job_actor: false
             }
    end

    test "marks the move of the values on a widening to another target", %{pre_model: pre_model} do
      ops = [retarget(:owner, type: [MyApp.Stop])]

      assert [%{op: :widen_to_many, table: "my_app_trip", column: "owner_id"} = op] =
               marked(ops, pre_model)

      assert op.retarget == %{
               entity_type: MyApp.Trip,
               name: :owner,
               line: 3,
               old_target: MyApp.User,
               target: MyApp.Stop,
               references: "my_app_stop",
               cardinality: :many,
               optional: nil,
               job_actor: false
             }
    end

    test "marks nothing on a widening to the same target", %{pre_model: pre_model} do
      assert marked([retarget(:owner, type: [MyApp.User])], pre_model) == []
    end

    test "marks nothing for a type stating the target the relationship has", %{
      pre_model: pre_model
    } do
      ops = [
        retarget(:owner, [type: MyApp.User], 3),
        retarget(:reviewer, [type: MyApp.Stop], 4)
      ]

      assert [%{retarget: %{name: :reviewer, line: 4}}] = marked(ops, pre_model)
    end

    test "marks an op with no line with a nil line", %{pre_model: pre_model} do
      op =
        :owner
        |> retarget(type: MyApp.Stop)
        |> Map.delete(:line)

      assert [%{retarget: %{line: nil, optional: true}}] = marked([op], pre_model)
    end

    test "marks a job type's actor following the user entity type" do
      pre_model =
        %{
          model(%{
            MyApp.Account => %{},
            MyApp.Job => %{
              attributes: @job_attributes,
              relationships: [{:actor, MyApp.Account, [optional: true]}]
            },
            MyApp.Member => %{}
          })
          | user_entity_type: MyApp.Account
        }

      ops = [
        %{op: :delete_role_grants, line: 3},
        %{op: :set_user_entity_type, entity_type: MyApp.Member, line: 4},
        %{
          op: :update_relationship,
          entity_type: MyApp.Job,
          name: :actor,
          changes: [type: MyApp.Member],
          line: 5
        }
      ]

      assert [%{retarget: %{job_actor: true, old_target: MyApp.Account, target: MyApp.Member}}] =
               marked(ops, pre_model)
    end

    test "marks an :actor beside an :actor_kind but not every job attribute as no job's" do
      pre_model =
        %{
          model(%{
            MyApp.Account => %{},
            MyApp.Member => %{},
            MyApp.Trip => %{
              attributes: [{:actor_kind, :string, []}],
              relationships: [{:actor, MyApp.Account, [optional: true]}]
            }
          })
          | user_entity_type: MyApp.Account
        }

      ops = [
        %{op: :delete_role_grants, line: 3},
        %{op: :set_user_entity_type, entity_type: MyApp.Member, line: 4},
        %{
          op: :update_relationship,
          entity_type: MyApp.Trip,
          name: :actor,
          changes: [type: MyApp.Member],
          line: 5
        }
      ]

      assert [%{retarget: %{job_actor: false}}] = marked(ops, pre_model)
    end

    test "marks an :actor of a type with no :actor_kind as no job's" do
      pre_model =
        %{
          model(%{
            MyApp.Account => %{},
            MyApp.Member => %{},
            MyApp.Trip => %{relationships: [{:actor, MyApp.Account, [optional: true]}]}
          })
          | user_entity_type: MyApp.Account
        }

      ops = [
        %{op: :delete_role_grants, line: 3},
        %{op: :set_user_entity_type, entity_type: MyApp.Member, line: 4},
        %{
          op: :update_relationship,
          entity_type: MyApp.Trip,
          name: :actor,
          changes: [type: MyApp.Member],
          line: 5
        }
      ]

      assert [%{retarget: %{job_actor: false}}] = marked(ops, pre_model)
    end
  end

  describe "render/2, the widened to-ones" do
    setup do
      pre_model =
        model(%{
          MyApp.Place => %{},
          MyApp.Task => %{relationships: [{:place, MyApp.Place, [optional: true]}]}
        })

      [pre_model: pre_model]
    end

    defp widened(ops, pre_model), do: render(ops, pre_model).widened

    defp widened_place(line) do
      %{
        op: :update_relationship,
        entity_type: MyApp.Task,
        name: :place,
        changes: [type: [MyApp.Place]],
        line: line
      }
    end

    test "names the join table a widening fills", %{pre_model: pre_model} do
      assert widened([widened_place(3)], pre_model) == [
               %{join_table: "my_app_task_place_$join", link_numbers: []}
             ]
    end

    test "names the join table by the name the file leaves", %{pre_model: pre_model} do
      ops = [
        widened_place(3),
        %{op: :rename_relationship, entity_type: MyApp.Task, from: :place, to: :spots, line: 4},
        %{op: :rename_entity_type, from: MyApp.Task, to: MyApp.Job, line: 5}
      ]

      assert widened(ops, pre_model) == [
               %{join_table: "my_app_job_spots_$join", link_numbers: []}
             ]
    end

    test "names the creates whose link the widening moves", %{pre_model: pre_model} do
      ops = [
        %{
          op: :update_relationship,
          entity_type: MyApp.Task,
          name: :place,
          changes: [optional: false, backfill: %Value{term: {:create, []}}],
          line: 3
        },
        widened_place(4)
      ]

      assert widened(ops, pre_model) == [
               %{join_table: "my_app_task_place_$join", link_numbers: [1]}
             ]
    end

    test "names the column of a widened to-one whose join table the file drops as removed", %{
      pre_model: pre_model
    } do
      ops = [
        widened_place(3),
        %{op: :delete_relationship, entity_type: MyApp.Task, name: :place, line: 4}
      ]

      rendered = render(ops, pre_model)

      assert rendered.widened == []
      assert rendered.removals == [%{op: :drop_column, table: "my_app_task", column: "place_id"}]
    end

    test "names only the table of a widened to-one whose table the file drops", %{
      pre_model: pre_model
    } do
      ops = [widened_place(3), %{op: :delete_entity_type, entity_type: MyApp.Task, line: 4}]

      rendered = render(ops, pre_model)

      assert rendered.widened == []
      assert rendered.removals == [%{op: :drop_table, table: "my_app_task"}]
    end
  end
end
