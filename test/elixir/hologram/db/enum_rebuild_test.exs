defmodule Hologram.DB.EnumRebuildTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.DB.EnumRebuild

  @kind_type "task_kind_$enum"
  @status_type "task_status_$enum"

  @add_done %{op: :add_enum_value, enum_type: @status_type, value: "done", position: nil}

  @other_op %{op: :drop_column, table: "task", column: "name"}

  @rebuild_status %{
    op: :rebuild_enum_type,
    enum_type: @status_type,
    values: ["todo", "done"],
    columns: [{"task", "status"}]
  }

  @term %{
    tables: %{
      "task" => %{
        columns: %{
          "id" => %{type: "uuid", collation: nil, null: false},
          "kind" => %{type: @kind_type, collation: nil, null: false},
          "status" => %{type: @status_type, collation: nil, null: false}
        },
        primary_key: %{columns: ["id"], constraint: "task_$pk"},
        foreign_keys: %{},
        indexes: %{}
      }
    },
    enum_types: %{@kind_type => ["bug", "chore"], @status_type => ["todo", "done"]}
  }

  defp added(pairs \\ [{@status_type, "done"}]), do: MapSet.new(pairs)

  defp alter_status(uses \\ [{@status_type, "done"}]) do
    %{op: :alter_column, table: "task", column: "status", uses: uses}
  end

  defp create_rows(uses \\ [{@status_type, "done"}]), do: %{op: :create_rows, uses: uses}

  defp fill_status(nulls_only) do
    %{
      op: :fill_column,
      table: "task",
      column: "status",
      nulls_only: nulls_only,
      uses: [{@status_type, "done"}]
    }
  end

  defp insert_rebuilds(ops, added \\ MapSet.new()) do
    insert(ops, added, fn -> @term end, &Map.get(&1, :uses, []))
  end

  describe "insert/4" do
    test "inserts a rebuild right before the op using an added value" do
      ops = [@add_done, @other_op, create_rows(), @other_op]

      assert insert_rebuilds(ops) ==
               {[@add_done, @other_op, @rebuild_status, create_rows(), @other_op], added([])}
    end

    test "gives the rebuild before an alter of a column the column it fills" do
      rebuild = Map.put(@rebuild_status, :nulls_in, {"task", "status"})

      assert insert_rebuilds([@add_done, alter_status()]) ==
               {[@add_done, rebuild, alter_status()], added()}
    end

    test "gives the rebuild before a fill of the rows holding NULL the column it fills" do
      rebuild = Map.put(@rebuild_status, :nulls_in, {"task", "status"})

      assert insert_rebuilds([@add_done, fill_status(true)]) ==
               {[@add_done, rebuild, fill_status(true)], added()}
    end

    test "gives the rebuild before a fill of every row no column" do
      assert insert_rebuilds([@add_done, fill_status(false)]) ==
               {[@add_done, @rebuild_status, fill_status(false)], added([])}
    end

    test "inserts nothing and derives no term when no op uses an added value" do
      ops = [
        @add_done,
        create_rows([{@status_type, "todo"}, {@kind_type, "done"}]),
        alter_status([])
      ]

      term_fun = fn -> flunk("the term was derived") end

      assert insert(ops, MapSet.new(), term_fun, &Map.get(&1, :uses, [])) == {ops, added()}
    end

    test "inserts nothing for a value used before it is added" do
      ops = [create_rows(), @add_done]

      assert insert_rebuilds(ops) == {ops, added()}
    end

    test "follows a rename of the type" do
      rename = %{op: :rename_enum_type, from: "job_status_$enum", to: @status_type}
      ops = [%{@add_done | enum_type: "job_status_$enum"}, rename, create_rows()]

      assert {[_add, ^rename, @rebuild_status, _create], _added} = insert_rebuilds(ops)
    end

    test "follows a rename of the value" do
      rename = %{op: :rename_enum_value, enum_type: @status_type, from: "closed", to: "done"}
      ops = [%{@add_done | value: "closed"}, rename, create_rows()]

      assert {[_add, ^rename, @rebuild_status, _create], _added} = insert_rebuilds(ops)
    end

    test "leaves the values of other types as they are on a rename" do
      kind_value = {@kind_type, "done"}

      ops = [
        %{op: :rename_enum_value, enum_type: @status_type, from: "done", to: "closed"},
        %{op: :rename_enum_type, from: @status_type, to: "job_status_$enum"}
      ]

      assert insert_rebuilds(ops, added([kind_value, {@status_type, "done"}])) ==
               {ops, added([kind_value, {"job_status_$enum", "closed"}])}
    end

    test "forgets the added values of a type that is dropped" do
      drop = %{op: :drop_enum_type, enum_type: @status_type}

      assert insert_rebuilds([drop], added([{@kind_type, "chore"}, {@status_type, "done"}])) ==
               {[drop], added([{@kind_type, "chore"}])}
    end

    test "inserts nothing after a rebuild already among the ops" do
      ops = [@add_done, @rebuild_status, create_rows()]

      assert insert_rebuilds(ops) == {ops, added([])}
    end

    test "inserts a rebuild for a value added after the type is created or rebuilt" do
      create_type = %{op: :create_enum_type, enum_type: @status_type, values: ["todo"]}

      for op <- [create_type, %{@rebuild_status | values: ["todo"]}] do
        assert insert_rebuilds([op, @add_done, create_rows()]) ==
                 {[op, @add_done, @rebuild_status, create_rows()], added([])}
      end
    end

    test "inserts one rebuild for two uses when the first one always runs" do
      ops = [@add_done, create_rows(), alter_status()]

      assert insert_rebuilds(ops) ==
               {[@add_done, @rebuild_status, create_rows(), alter_status()], added([])}
    end

    test "inserts a rebuild for each use while the ones before may be skipped" do
      ops = [@add_done, alter_status(), create_rows()]
      skippable = Map.put(@rebuild_status, :nulls_in, {"task", "status"})

      assert insert_rebuilds(ops) ==
               {[@add_done, skippable, alter_status(), @rebuild_status, create_rows()], added([])}
    end

    test "takes the values added by an earlier call" do
      {_ops, added} = insert_rebuilds([@add_done])

      assert insert_rebuilds([create_rows()], added) ==
               {[@rebuild_status, create_rows()], added([])}
    end

    test "inserts one rebuild per type an op uses, sorted by type" do
      uses = [{@status_type, "done"}, {@kind_type, "chore"}, {@kind_type, "bug"}]
      create = create_rows(uses)

      rebuild_kind = %{
        op: :rebuild_enum_type,
        enum_type: @kind_type,
        values: ["bug", "chore"],
        columns: [{"task", "kind"}]
      }

      assert insert_rebuilds([create], added(uses)) ==
               {[rebuild_kind, @rebuild_status, create], added([])}
    end
  end
end
