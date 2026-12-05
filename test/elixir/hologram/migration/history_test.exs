defmodule Hologram.Migration.HistoryTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Migration.History

  alias Hologram.Entity.Model
  alias Hologram.Test.Fixtures.Entity.Module39

  @create [
    %{op: :create_entity_type, entity_type: Module39},
    %{op: :add_attribute, entity_type: Module39, name: :points, type: :integer, opts: []}
  ]

  @to_score %{op: :rename_attribute, entity_type: Module39, from: :points, to: :score}

  @to_points %{op: :rename_attribute, entity_type: Module39, from: :score, to: :points}

  @add_note %{
    op: :add_attribute,
    entity_type: Module39,
    name: :note,
    type: :string,
    opts: [optional: true]
  }

  # Four files: the first creates Module39 with `points`, the second renames it to `score`, the
  # third renames it back, so the first and the third record one digest, and the fourth adds `note`.
  defp history do
    migrations = [
      %{ops: @create, version: "20260101000000000"},
      %{ops: [@to_score], version: "20260102000000000"},
      %{ops: [@to_points], version: "20260103000000000"},
      %{ops: [@add_note], version: "20260104000000000"}
    ]

    recorded = %{
      "20260101000000000" => "h1",
      "20260102000000000" => "h2",
      "20260103000000000" => "h1",
      "20260104000000000" => "h4"
    }

    build(recorded, migrations)
  end

  # The model the given files' ops leave, folded file by file.
  defp fold(files), do: Enum.reduce(files, Model.empty(), &Model.fold(&2, &1))

  describe "steps_since/2" do
    test "answers the running data model's digest as current" do
      history = history()

      assert steps_since(history.data_model_digest, history) == :current
    end

    test "answers a digest naming no point as unknown" do
      assert steps_since("made-up", history()) == :unknown
    end

    test "answers a point the release has no migration for as unknown" do
      history = history()

      lacking = %{
        history
        | positions: Map.put(history.positions, "h5", ["20260105000000000"]),
          recorded: Map.put(history.recorded, "20260105000000000", "h5")
      }

      assert steps_since("h5", lacking) == :unknown
    end

    test "returns each op after an older point with the models around it" do
      renamed_back = fold([@create, [@to_score], [@to_points]])
      noted = fold([@create, [@to_score], [@to_points], [@add_note]])

      assert steps_since("h2", history()) ==
               {:ok,
                [
                  {@to_points, fold([@create, [@to_score]]), renamed_back, renamed_back},
                  {@add_note, renamed_back, noted, noted}
                ]}
    end

    test "returns with each op the model its chunk of the file leaves" do
      file = [
        @add_note,
        %{op: :update_attribute, entity_type: Module39, name: :note, changes: [default: "none"]},
        @to_score
      ]

      migrations = [
        %{ops: @create, version: "20260101000000000"},
        %{ops: file, version: "20260102000000000"}
      ]

      recorded = %{"20260101000000000" => "h1", "20260102000000000" => "h2"}

      first = fold([@create])
      added = fold([@create, Enum.take(file, 1)])
      defaulted = fold([@create, Enum.take(file, 2)])
      renamed = fold([@create, file])

      assert steps_since("h1", build(recorded, migrations)) ==
               {:ok,
                [
                  {Enum.at(file, 0), first, added, defaulted},
                  {Enum.at(file, 1), added, defaulted, defaulted},
                  {@to_score, defaulted, renamed, renamed}
                ]}
    end

    test "reads a digest recorded at several points from the latest" do
      renamed_back = fold([@create, [@to_score], [@to_points]])
      noted = fold([@create, [@to_score], [@to_points], [@add_note]])

      assert steps_since("h1", history()) == {:ok, [{@add_note, renamed_back, noted, noted}]}
    end

    test "answers a digest as unknown when a name stood for another member at an earlier point" do
      create = [
        %{op: :create_entity_type, entity_type: Module39},
        %{op: :add_attribute, entity_type: Module39, name: :left, type: :integer, opts: []},
        %{op: :add_attribute, entity_type: Module39, name: :right, type: :integer, opts: []}
      ]

      swap =
        for {from, to} <- [left: :middle, right: :left, middle: :right],
            do: %{op: :rename_attribute, entity_type: Module39, from: from, to: to}

      migrations = [
        %{ops: create, version: "20260101000000000"},
        %{ops: swap, version: "20260102000000000"},
        %{ops: [@add_note], version: "20260103000000000"}
      ]

      recorded = %{
        "20260101000000000" => "h1",
        "20260102000000000" => "h1",
        "20260103000000000" => "h3"
      }

      assert steps_since("h1", build(recorded, migrations)) == :unknown
    end

    test "reads a digest recorded at several points from the latest when a name changes after it" do
      rename_back = [
        %{op: :rename_attribute, entity_type: Module39, from: :points, to: :score},
        %{op: :rename_attribute, entity_type: Module39, from: :score, to: :points}
      ]

      create = [
        %{op: :create_entity_type, entity_type: Module39},
        %{op: :add_attribute, entity_type: Module39, name: :points, type: :integer, opts: []}
      ]

      rename = %{op: :rename_attribute, entity_type: Module39, from: :points, to: :total}

      migrations = [
        %{ops: create, version: "20260101000000000"},
        %{ops: rename_back, version: "20260102000000000"},
        %{ops: [rename], version: "20260103000000000"}
      ]

      recorded = %{
        "20260101000000000" => "h1",
        "20260102000000000" => "h1",
        "20260103000000000" => "h3"
      }

      assert {:ok, [{^rename, _pre_model, _post_model, _chunk_model}]} =
               steps_since("h1", build(recorded, migrations))
    end

    # The earlier point's file was removed from the release, so the history can't compare it.
    test "answers a digest as unknown when an earlier point of it can't be placed" do
      history = %{
        history()
        | positions: %{"h1" => ["20260103000000000", "20251231000000000"]}
      }

      assert steps_since("h1", history) == :unknown
    end

    # The latest point's file was removed from the release, so the history can't say what it held.
    test "answers a digest as unknown when its latest point can't be placed" do
      history = history()

      assert steps_since("h1", %{history | migrations: List.delete_at(history.migrations, 2)}) ==
               :unknown
    end
  end

  describe "steps_before/2" do
    test "returns each op up to the latest point of the digest with the models around it" do
      [create, add] = @create
      created = fold([[create]])
      added = fold([@create])
      renamed = fold([@create, [@to_score]])

      steps = [
        {create, Model.empty(), created, added},
        {add, created, added, added},
        {@to_score, added, renamed, renamed}
      ]

      assert steps_before("h2", history()) == steps

      renamed_back = fold([@create, [@to_score], [@to_points]])

      assert steps_before("h1", history()) ==
               Enum.concat(steps, [{@to_points, renamed, renamed_back, renamed_back}])
    end

    test "returns no steps for a digest naming no point, or one that can't be placed" do
      history = history()

      assert steps_before("made-up", history) == []

      assert steps_before("h1", %{history | migrations: List.delete_at(history.migrations, 2)}) ==
               []
    end
  end
end
