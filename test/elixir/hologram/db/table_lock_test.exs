defmodule Hologram.DB.TableLockTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.DB.TableLock

  @unique_index %{columns: ["name"], nulls_distinct: true, unique: true}

  # A card belongs to a deck and to a previous card, a deck to a team. A tag stands alone.
  @schema %{
    enum_types: %{},
    tables: %{
      "card" => %{
        columns: %{},
        foreign_keys: %{
          "deck_id" => %{
            constraint: "card_deck_id_fkey",
            on_delete: :restrict,
            references: "deck"
          },
          "previous_id" => %{
            constraint: "card_previous_id_fkey",
            on_delete: :restrict,
            references: "card"
          }
        },
        indexes: %{"card_name_index" => @unique_index},
        primary_key: nil
      },
      "deck" => %{
        columns: %{},
        foreign_keys: %{
          "team_id" => %{
            constraint: "deck_team_id_fkey",
            on_delete: :restrict,
            references: "team"
          }
        },
        indexes: %{"deck_name_index" => @unique_index},
        primary_key: nil
      },
      "tag" => %{columns: %{}, foreign_keys: %{}, indexes: %{}, primary_key: nil},
      "team" => %{columns: %{}, foreign_keys: %{}, indexes: %{}, primary_key: nil}
    }
  }

  defp add_foreign_key_op(table, column, references) do
    %{
      op: :add_foreign_key,
      table: table,
      column: column,
      references: references,
      on_delete: :restrict,
      constraint: "#{table}_#{column}_fkey"
    }
  end

  defp alter_column_op(table, column, type_before, type_after) do
    %{
      op: :alter_column,
      table: table,
      column: column,
      before: %{type: type_before},
      after: %{type: type_after}
    }
  end

  defp backfill_op(table, column) do
    %{op: :add_column, table: table, column: column, definition: %{}, backfill: "a"}
  end

  # The source and its column are the link, the target gets the rows.
  defp create_rows_op(table, column, target, target_columns, reads \\ []) do
    %{
      op: :create_rows,
      table: table,
      column: column,
      columns: Enum.map(target_columns, &%{column: &1, table: target}),
      entry: %{table: target},
      link_kept: true,
      reads: reads
    }
  end

  defp create_table_op(table) do
    %{op: :create_table, table: table, columns: %{}, primary_key: nil}
  end

  # What the migrator fills after the ops, with the given companions by their attributes.
  defp fill_companions_op(table, columns, companions) do
    attributes = Enum.uniq(for {_column, _kind, attribute} <- companions, do: attribute)

    mapping = %{
      Card => %{
        table: table,
        columns:
          Enum.map(attributes, &%{name: to_string(&1), source: {:attribute, &1}}) ++
            Enum.map(companions, fn {column, kind, attribute} ->
              %{name: column, source: {kind, attribute}}
            end)
      }
    }

    %{
      op: :fill_companions,
      columns: Enum.map(columns, &%{op: :add_column, table: table, column: &1}),
      mapping: mapping
    }
  end

  # A tightening that fills the rows holding no value.
  defp filling_op(table, column) do
    table
    |> alter_column_op(column, "text", "text")
    |> Map.put(:fill, "a")
  end

  # A string's companions, as the ops add them.
  defp name_companions_op(table, columns \\ ["name_$search", "name_$sort"]) do
    fill_companions_op(table, columns, [
      {"name_$search", :search_key, :name},
      {"name_$sort", :sort_key, :name}
    ])
  end

  # Whether the tables a card points at are locked for a check of unchanged references. Its own table
  # is one of them.
  defp references_locked?(ops), do: plan(ops, @schema)["deck"] == :exclusive

  describe "plan/2, per op" do
    test "add_column" do
      ops = [%{op: :add_column, table: "tag", column: "name", definition: %{}}]

      assert plan(ops, @schema) == %{"tag" => :access_exclusive}
    end

    test "add_foreign_key" do
      assert plan([add_foreign_key_op("tag", "team_id", "team")], @schema) == %{
               "tag" => :share_row_exclusive,
               "team" => :share_row_exclusive
             }
    end

    test "add_enum_value" do
      ops = [%{op: :add_enum_value, enum_type: "card_state", value: "new", position: :last}]

      assert plan(ops, @schema) == %{}
    end

    test "alter_column" do
      assert plan([alter_column_op("card", "deck_id", "uuid", "uuid")], @schema) == %{
               "card" => :access_exclusive
             }
    end

    test "alter_column with a fill" do
      ops = [
        %{op: :alter_column, table: "tag", column: "name", before: %{}, after: %{}, fill: "a"}
      ]

      assert plan(ops, @schema) == %{"tag" => :access_exclusive}
    end

    test "alter_column with a fill of a reference" do
      ops = [
        %{op: :alter_column, table: "card", column: "deck_id", before: %{}, after: %{}, fill: "a"}
      ]

      assert plan(ops, @schema) == %{"card" => :access_exclusive, "deck" => :exclusive}
    end

    test "create_enum_type" do
      ops = [%{op: :create_enum_type, enum_type: "card_state", values: ["new"]}]

      assert plan(ops, @schema) == %{}
    end

    test "create_index" do
      ops = [%{op: :create_index, table: "tag", index: "tag_name_index"}]

      assert plan(ops, @schema) == %{"tag" => :share}
    end

    test "create_rows" do
      ops = [create_rows_op("deck", "team_id", "team", ["name"])]

      assert plan(ops, @schema) == %{
               "deck" => :access_exclusive,
               "team" => :share_row_exclusive
             }
    end

    test "create_rows filling references" do
      ops = [create_rows_op("tag", "card_id", "card", ["name", "deck_id"])]

      assert plan(ops, @schema) == %{
               "card" => :share_row_exclusive,
               "deck" => :exclusive,
               "tag" => :access_exclusive
             }
    end

    test "create_rows filling a reference to its target" do
      ops = [create_rows_op("tag", "card_id", "card", ["previous_id"])]

      assert plan(ops, @schema) == %{"card" => :exclusive, "tag" => :access_exclusive}
    end

    test "create_rows with a target an invalid unique index stands on" do
      ops = [create_rows_op("tag", "card_id", "card", ["name", "previous_id"])]

      assert plan(ops, @schema, ["card_name_index"]) == %{
               "card" => :access_exclusive,
               "tag" => :access_exclusive
             }
    end

    test "create_rows with a target a retired unique index stands on" do
      ops = [create_rows_op("tag", "card_id", "card", ["name", "previous_id"])]
      schema = put_in(@schema.tables["card"].indexes, %{"card_name_$old_uidx" => @unique_index})

      assert plan(ops, schema) == %{"card" => :access_exclusive, "tag" => :access_exclusive}
    end

    test "create_rows with an invalid unique index on another table" do
      ops = [create_rows_op("tag", "card_id", "card", ["name"])]

      assert plan(ops, @schema, ["deck_name_index"]) == %{
               "card" => :share_row_exclusive,
               "tag" => :access_exclusive
             }
    end

    test "create_rows reading tables" do
      ops = [create_rows_op("deck", "tag_id", "tag", ["name"], ["card", "team"])]

      assert plan(ops, @schema) == %{
               "card" => :share,
               "deck" => :access_exclusive,
               "tag" => :share_row_exclusive,
               "team" => :share
             }
    end

    test "create_table" do
      assert plan([create_table_op("label")], @schema) == %{}
    end

    test "delete_grants" do
      ops = [%{op: :delete_grants, table: "tag", grants: [%{"role" => "viewer"}]}]

      assert plan(ops, @schema) == %{"tag" => :exclusive}
    end

    test "delete_role_grants" do
      assert plan([%{op: :delete_role_grants, table: "tag"}], @schema) == %{"tag" => :exclusive}
    end

    test "drop_column" do
      ops = [%{op: :drop_column, table: "card", column: "name"}]

      assert plan(ops, @schema) == %{"card" => :access_exclusive}
    end

    test "drop_column holding a reference" do
      ops = [%{op: :drop_column, table: "card", column: "deck_id"}]

      assert plan(ops, @schema) == %{"card" => :access_exclusive, "deck" => :access_exclusive}
    end

    test "drop_enum_type" do
      assert plan([%{op: :drop_enum_type, enum_type: "card_state"}], @schema) == %{}
    end

    test "drop_foreign_key" do
      ops = [%{op: :drop_foreign_key, table: "card", constraint: "card_deck_id_fkey"}]

      assert plan(ops, @schema) == %{"card" => :access_exclusive, "deck" => :access_exclusive}
    end

    test "drop_index" do
      assert plan([%{op: :drop_index, index: "card_name_index"}], @schema) == %{
               "card" => :access_exclusive
             }
    end

    test "retire_index" do
      op = %{op: :retire_index, table: "card", index: "card_name_index", retired: "retired"}

      assert plan([op], @schema) == %{"card" => :access_exclusive}
    end

    test "drop_table" do
      assert plan([%{op: :drop_table, table: "card"}], @schema) == %{
               "card" => :access_exclusive,
               "deck" => :access_exclusive
             }
    end

    test "fill_column" do
      ops = [%{op: :fill_column, table: "tag", column: "name"}]

      assert plan(ops, @schema) == %{"tag" => :access_exclusive}
    end

    test "fill_column of a reference" do
      ops = [%{op: :fill_column, table: "deck", column: "team_id", reads: []}]

      assert plan(ops, @schema) == %{"deck" => :access_exclusive, "team" => :exclusive}
    end

    test "fill_column of a reference an earlier op adds" do
      ops = [
        %{op: :add_column, table: "tag", column: "deck_id", definition: %{}},
        add_foreign_key_op("tag", "deck_id", "deck"),
        %{op: :fill_column, table: "tag", column: "deck_id", reads: ["card"]}
      ]

      assert plan(ops, @schema) == %{
               "card" => :share,
               "deck" => :exclusive,
               "tag" => :access_exclusive
             }
    end

    test "fill_companions" do
      ops = [%{op: :fill_companions, columns: [%{table: "tag", column: "name"}], mapping: %{}}]

      assert plan(ops, @schema) == %{}
    end

    test "rebuild_enum_type" do
      ops = [
        %{
          op: :rebuild_enum_type,
          enum_type: "state",
          values: ["new"],
          columns: [{"card", "state"}, {"tag", "state"}]
        }
      ]

      assert plan(ops, @schema) == %{"card" => :access_exclusive, "tag" => :access_exclusive}
    end

    test "rederive_grant_ids" do
      ops = [%{op: :rederive_grant_ids, table: "tag", column: "role", from: "a", value: "b"}]

      assert plan(ops, @schema) == %{"tag" => :exclusive}
    end

    test "rename_column" do
      ops = [%{op: :rename_column, table: "card", from: "deck_id", to: "pack_id"}]

      assert plan(ops, @schema) == %{"card" => :access_exclusive}
    end

    test "rename_constraint" do
      ops = [%{op: :rename_constraint, table: "card", from: "card_deck_id_fkey", to: "renamed"}]

      assert plan(ops, @schema) == %{"card" => :access_exclusive}
    end

    test "rename_enum_type" do
      assert plan([%{op: :rename_enum_type, from: "state", to: "phase"}], @schema) == %{}
    end

    test "rename_enum_value" do
      ops = [%{op: :rename_enum_value, enum_type: "state", from: "new", to: "fresh"}]

      assert plan(ops, @schema) == %{}
    end

    test "rename_index" do
      assert plan([%{op: :rename_index, from: "card_name_index", to: "renamed"}], @schema) == %{}
    end

    test "rename_table" do
      assert plan([%{op: :rename_table, from: "tag", to: "label"}], @schema) == %{
               "tag" => :access_exclusive
             }
    end

    test "widen_to_many" do
      ops = [%{op: :widen_to_many, table: "card", join_table: "card_decks", column: "deck_id"}]

      assert plan(ops, @schema) == %{"card" => :access_exclusive}
    end

    test "widen_to_many, to another target" do
      ops = [
        create_table_op("card_tags"),
        add_foreign_key_op("card_tags", "source_id", "card"),
        add_foreign_key_op("card_tags", "target_id", "tag"),
        %{op: :widen_to_many, table: "card", join_table: "card_tags", column: "deck_id"},
        %{op: :drop_column, table: "card", column: "deck_id", revisions: true}
      ]

      assert plan(ops, @schema) == %{
               "card" => :access_exclusive,
               "deck" => :access_exclusive,
               "tag" => :exclusive
             }
    end
  end

  describe "plan/2, rows written twice" do
    test "a single write" do
      for op <- [
            backfill_op("card", "name"),
            alter_column_op("card", "name", "float8", "int8"),
            filling_op("card", "name"),
            create_rows_op("card", "tag_id", "tag", ["name"]),
            %{op: :drop_column, table: "card", column: "name", revisions: true},
            %{op: :fill_column, table: "card", column: "name", companions: []},
            %{op: :rebuild_enum_type, enum_type: "state", columns: [{"card", "state"}]},
            %{op: :rederive_grant_ids, table: "card"},
            %{op: :rename_column, table: "card", from: "name", to: "title", revisions: true}
          ] do
        refute references_locked?([op]), inspect(op)
      end
    end

    test "an update after each write" do
      for op <- [
            backfill_op("card", "name"),
            alter_column_op("card", "name", "float8", "int8"),
            filling_op("card", "name"),
            create_rows_op("card", "tag_id", "tag", ["name"]),
            %{op: :drop_column, table: "card", column: "name", revisions: true},
            %{op: :fill_column, table: "card", column: "name", companions: []},
            %{op: :rebuild_enum_type, enum_type: "state", columns: [{"card", "state"}]},
            %{op: :rederive_grant_ids, table: "card"},
            %{op: :rename_column, table: "card", from: "name", to: "title", revisions: true}
          ] do
        assert references_locked?([op, backfill_op("card", "other")]), inspect(op)
      end
    end

    test "each update after a write" do
      for op <- [
            filling_op("card", "name"),
            create_rows_op("card", "tag_id", "tag", ["name"]),
            %{op: :drop_column, table: "card", column: "name", revisions: true},
            %{op: :fill_column, table: "card", column: "name", companions: []},
            %{op: :rederive_grant_ids, table: "card"},
            %{op: :rename_column, table: "card", from: "name", to: "title", revisions: true}
          ] do
        assert references_locked?([backfill_op("card", "other"), op]), inspect(op)
      end
    end

    test "a rewrite after a write" do
      for op <- [
            alter_column_op("card", "name", "float8", "int8"),
            %{
              op: :rebuild_enum_type,
              enum_type: "state",
              columns: [{"card", "state"}, {"card", "other_state"}]
            }
          ] do
        refute references_locked?([backfill_op("card", "other"), op, op]), inspect(op)
      end
    end

    test "ops that write no row" do
      ops = [
        %{op: :add_column, table: "card", column: "note", definition: %{}},
        alter_column_op("card", "name", "text", "text"),
        add_foreign_key_op("card", "tag_id", "tag"),
        %{op: :create_index, table: "card", index: "card_other_index"},
        %{op: :rename_column, table: "card", from: "deck_id", to: "pack_id"},
        %{op: :rename_table, from: "card", to: "note"}
      ]

      refute references_locked?([backfill_op("card", "other") | ops])
    end

    test "locks every reference of the table" do
      ops = [
        add_foreign_key_op("card", "tag_id", "tag"),
        backfill_op("card", "name"),
        backfill_op("card", "other")
      ]

      assert plan(ops, @schema) == %{
               "card" => :access_exclusive,
               "deck" => :exclusive,
               "tag" => :exclusive
             }
    end

    test "writes to different tables" do
      ops = [backfill_op("tag", "name"), backfill_op("card", "name")]

      refute references_locked?(ops)
    end

    test "writes to a table before and after its rename" do
      ops = [
        backfill_op("card", "name"),
        %{op: :rename_table, from: "card", to: "note"},
        backfill_op("note", "other")
      ]

      assert references_locked?(ops)
    end

    test "a fill writing its companions after it" do
      op = %{
        op: :fill_column,
        table: "card",
        column: "name",
        companions: [{:sort_key, "name_$sort"}]
      }

      assert references_locked?([op])
    end

    test "an add and its companions, with a backfill" do
      assert references_locked?([backfill_op("card", "name"), name_companions_op("card")])
    end

    test "an add and its companions, with nothing filling it" do
      add = %{op: :add_column, table: "card", column: "name", definition: %{}}

      refute references_locked?([
               add,
               backfill_op("card", "other"),
               name_companions_op("card", ["name", "name_$search", "name_$sort", "other"])
             ])
    end

    test "an add and its companions, with a fill op" do
      add = %{op: :add_column, table: "card", column: "name", definition: %{}}

      for fill <- [
            %{op: :fill_column, table: "card", column: "name", companions: []},
            filling_op("card", "name")
          ] do
        assert references_locked?([add, fill, name_companions_op("card", ["name_$sort"])])
      end
    end

    test "an add and its companions, with a backfill and a rename" do
      ops = [
        backfill_op("card", "title"),
        %{op: :rename_column, table: "card", from: "title", to: "name", revisions: true},
        name_companions_op("card", ["name_$sort"])
      ]

      assert references_locked?(ops)
    end

    test "an add and its companions, with a rename and nothing filling it" do
      ops = [
        %{op: :add_column, table: "card", column: "title", definition: %{}},
        %{op: :rename_column, table: "card", from: "title", to: "name", revisions: true},
        name_companions_op("card")
      ]

      refute references_locked?(ops)
    end

    test "an added column that is no companion" do
      refute references_locked?([
               backfill_op("card", "name"),
               name_companions_op("card", ["name"])
             ])
    end

    test "companions of a column from before" do
      refute references_locked?([name_companions_op("card", ["name_$sort"])])
      assert references_locked?([name_companions_op("card")])
    end

    test "companions of a column the ops turn into text" do
      ops = [
        alter_column_op("card", "name", "int8", "text"),
        name_companions_op("card", ["name_$sort"])
      ]

      assert references_locked?(ops)
    end

    test "companions filled in the middle and after the ops" do
      fill = name_companions_op("card", ["name_$sort"])

      assert references_locked?([backfill_op("tag", "name"), fill, fill])
    end

    test "companions of an unknown table" do
      assert plan([name_companions_op("unknown")], @schema) == %{}
    end

    test "a rename or drop of a string's companions" do
      rename_ops =
        for suffix <- ["", "_$search", "_$sort"] do
          %{
            op: :rename_column,
            table: "card",
            from: "name#{suffix}",
            to: "title#{suffix}",
            revisions: true
          }
        end

      drop_ops =
        for suffix <- ["", "_$search", "_$sort"] do
          %{op: :drop_column, table: "card", column: "name#{suffix}", revisions: true}
        end

      refute references_locked?(rename_ops)
      refute references_locked?(drop_ops)
    end

    test "a rename or drop of a column the ops add" do
      add = backfill_op("card", "name")
      rename = %{op: :rename_column, table: "card", from: "name", to: "title", revisions: true}
      drop = %{op: :drop_column, table: "card", column: "title", revisions: true}

      refute references_locked?([add, rename, drop])
    end

    test "a rename of a column over one the ops added and dropped" do
      ops = [
        %{op: :add_column, table: "card", column: "title", definition: %{}},
        %{op: :drop_column, table: "card", column: "title", revisions: true},
        %{op: :rename_column, table: "card", from: "name", to: "title", revisions: true},
        %{op: :drop_column, table: "card", column: "title", revisions: true}
      ]

      assert references_locked?(ops)
    end

    test "a rename of a link to created rows" do
      ops = [
        %{op: :add_column, table: "card", column: "tag_id", definition: %{}},
        create_rows_op("card", "tag_id", "tag", ["name"]),
        %{op: :rename_column, table: "card", from: "tag_id", to: "label_id", revisions: true}
      ]

      assert references_locked?(ops)
    end

    test "a drop of a link to created rows that isn't kept" do
      add = %{op: :add_column, table: "card", column: "tag_id", definition: %{}}
      create = %{create_rows_op("card", "tag_id", "tag", ["name"]) | link_kept: false}
      drop = %{op: :drop_column, table: "card", column: "tag_id", revisions: true}
      widen = %{op: :widen_to_many, table: "card", join_table: "card_tags", column: "tag_id"}

      refute references_locked?([add, create, drop])
      refute references_locked?([add, create, widen, drop])
    end

    test "grants deleted before they are written" do
      ops = [
        %{op: :delete_role_grants, table: "card"},
        %{op: :rebuild_enum_type, enum_type: "role", columns: [{"card", "role"}]},
        %{op: :rederive_grant_ids, table: "card"}
      ]

      refute references_locked?(ops)
    end

    test "grants deleted after they are written" do
      ops = [
        %{op: :rederive_grant_ids, table: "card"},
        %{op: :delete_role_grants, table: "card"},
        %{op: :rederive_grant_ids, table: "card"}
      ]

      refute references_locked?(ops)
    end

    test "rows created and then written once" do
      ops = [create_rows_op("tag", "card_id", "card", ["name"]), backfill_op("card", "other")]

      refute references_locked?(ops)
    end

    test "a table the ops create, with and without rows" do
      create = create_table_op("label")
      reference = add_foreign_key_op("label", "deck_id", "deck")
      writes = [backfill_op("label", "a"), backfill_op("label", "b")]
      rows = create_rows_op("tag", "label_id", "label", ["name"])

      refute references_locked?([create, reference | writes])
      assert references_locked?([create, reference, rows | writes])
    end
  end

  describe "plan/2" do
    test "no ops" do
      assert plan([], @schema) == %{}
    end

    test "keeps the strongest mode of a table, whichever op comes first" do
      share = %{op: :create_index, table: "tag", index: "tag_name_index"}
      share_row_exclusive = add_foreign_key_op("card", "tag_id", "tag")
      exclusive = %{op: :delete_role_grants, table: "tag"}
      access_exclusive = %{op: :add_column, table: "tag", column: "name", definition: %{}}

      weakest_first = [share, share_row_exclusive, exclusive, access_exclusive]

      for {op, index} <- Enum.with_index(weakest_first),
          mode = Enum.at([:share, :share_row_exclusive, :exclusive, :access_exclusive], index) do
        weaker = Enum.take(weakest_first, index)

        assert plan(Enum.take(weakest_first, index + 1), @schema)["tag"] == mode
        assert plan([op | weaker], @schema)["tag"] == mode
      end
    end

    test "a table changed after its rename" do
      ops = [
        %{op: :rename_table, from: "card", to: "note"},
        %{op: :fill_column, table: "note", column: "deck_id", reads: ["team"]}
      ]

      assert plan(ops, @schema) == %{
               "card" => :access_exclusive,
               "deck" => :exclusive,
               "team" => :share
             }
    end

    test "tables that swap their names" do
      ops = [
        %{op: :rename_table, from: "card", to: "$card"},
        %{op: :rename_table, from: "tag", to: "card"},
        %{op: :rename_table, from: "$card", to: "tag"},
        %{op: :fill_column, table: "card", column: "team_id", reads: []},
        %{op: :fill_column, table: "tag", column: "deck_id", reads: []}
      ]

      assert plan(ops, @schema) == %{
               "card" => :access_exclusive,
               "deck" => :exclusive,
               "tag" => :access_exclusive
             }
    end

    test "a table dropped and another one created under its name" do
      ops = [
        %{op: :drop_table, table: "tag"},
        create_table_op("tag"),
        add_foreign_key_op("card", "tag_id", "tag"),
        %{op: :fill_column, table: "card", column: "tag_id", reads: ["tag"]}
      ]

      assert plan(ops, @schema) == %{"card" => :access_exclusive, "tag" => :access_exclusive}
    end

    test "a table created and then changed" do
      ops = [
        create_table_op("label"),
        %{op: :add_column, table: "label", column: "name", definition: %{}},
        %{op: :create_index, table: "label", index: "label_name_index"},
        %{op: :drop_index, index: "label_name_index"},
        %{op: :rename_table, from: "label", to: "sticker"},
        %{op: :drop_table, table: "sticker"}
      ]

      assert plan(ops, @schema) == %{}
    end

    test "a reference of a table the ops create" do
      ops = [
        create_table_op("label"),
        add_foreign_key_op("label", "team_id", "team"),
        create_rows_op("tag", "label_id", "label", ["team_id"])
      ]

      assert plan(ops, @schema) == %{"tag" => :access_exclusive, "team" => :exclusive}
    end

    test "an index dropped after its rename" do
      ops = [
        %{op: :rename_index, from: "card_name_index", to: "renamed"},
        %{op: :drop_index, index: "renamed"}
      ]

      assert plan(ops, @schema) == %{"card" => :access_exclusive}
    end

    test "an index retired after its rename" do
      ops = [
        %{op: :rename_index, from: "card_name_index", to: "renamed"},
        %{op: :retire_index, table: "card", index: "renamed", retired: "retired"}
      ]

      assert plan(ops, @schema) == %{"card" => :access_exclusive}
    end

    test "a missing index dropped with its table and columns" do
      op = %{op: :drop_index, table: "tag", index: "tag_missing_index", columns: ["name"]}

      assert plan([op], @schema) == %{"tag" => :access_exclusive}
    end

    test "a missing index dropped without its table" do
      assert plan([%{op: :drop_index, index: "missing_index"}], @schema) == %{}
    end

    test "an index created and then dropped" do
      ops = [
        %{op: :create_index, table: "tag", index: "tag_name_index"},
        %{op: :drop_index, index: "tag_name_index"}
      ]

      assert plan(ops, @schema) == %{"tag" => :access_exclusive}
    end

    test "a foreign key dropped after its constraint's rename" do
      ops = [
        %{op: :rename_constraint, table: "card", from: "card_deck_id_fkey", to: "renamed"},
        %{op: :drop_foreign_key, table: "card", constraint: "renamed"}
      ]

      assert plan(ops, @schema) == %{"card" => :access_exclusive, "deck" => :access_exclusive}
    end

    test "a reference's column dropped after its rename" do
      ops = [
        %{op: :rename_column, table: "card", from: "deck_id", to: "pack_id"},
        %{op: :drop_column, table: "card", column: "pack_id"}
      ]

      assert plan(ops, @schema) == %{"card" => :access_exclusive, "deck" => :access_exclusive}
    end

    test "a reference's column dropped after its table's rename" do
      ops = [
        %{op: :rename_table, from: "card", to: "note"},
        %{op: :drop_column, table: "note", column: "deck_id"}
      ]

      assert plan(ops, @schema) == %{"card" => :access_exclusive, "deck" => :access_exclusive}
    end

    test "a reference dropped and added again to another table" do
      ops = [
        %{op: :drop_column, table: "deck", column: "team_id"},
        %{op: :add_column, table: "deck", column: "team_id", definition: %{}},
        add_foreign_key_op("deck", "team_id", "tag"),
        %{op: :fill_column, table: "deck", column: "team_id", reads: []}
      ]

      assert plan(ops, @schema) == %{
               "deck" => :access_exclusive,
               "tag" => :exclusive,
               "team" => :access_exclusive
             }
    end

    test "names the schema doesn't hold" do
      ops = [
        %{op: :add_column, table: "unknown", column: "name", definition: %{}},
        add_foreign_key_op("unknown", "other_id", "other_unknown"),
        %{op: :alter_column, table: "unknown", column: "x", before: %{}, after: %{}, fill: "a"},
        create_rows_op("unknown", "other_id", "other_unknown", ["name"], ["unknown"]),
        %{op: :delete_role_grants, table: "unknown"},
        %{op: :drop_column, table: "unknown", column: "name"},
        %{op: :drop_foreign_key, table: "unknown", constraint: "unknown_fkey"},
        %{op: :drop_index, index: "unknown_index"},
        %{op: :drop_table, table: "unknown"},
        %{op: :rename_column, table: "unknown", from: "a", to: "b"},
        %{op: :rename_constraint, table: "unknown", from: "a", to: "b"},
        %{op: :rename_index, from: "unknown_index", to: "other_index"},
        %{op: :rename_table, from: "unknown", to: "other_unknown"}
      ]

      assert plan(ops, @schema) == %{}
    end

    test "a foreign key to a table the schema doesn't hold" do
      foreign_key = %{constraint: "x_fkey", on_delete: :restrict, references: "elsewhere"}
      schema = put_in(@schema.tables["tag"].foreign_keys["x_id"], foreign_key)
      ops = [%{op: :drop_column, table: "tag", column: "x_id"}]

      assert plan(ops, schema) == %{"tag" => :access_exclusive}
    end
  end
end
