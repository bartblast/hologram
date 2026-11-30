defmodule Hologram.Migration.HistoryTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Migration.History

  alias Hologram.Entity.Model
  alias Hologram.Test.Fixtures.Entity.Module39

  @create [
    %{op: :create_entity, entity: Module39},
    %{op: :add_attribute, entity: Module39, name: :points, type: :integer, opts: []}
  ]

  @to_score %{op: :rename_attribute, entity: Module39, from: :points, to: :score}

  @to_points %{op: :rename_attribute, entity: Module39, from: :score, to: :points}

  @add_note %{
    op: :add_attribute,
    entity: Module39,
    name: :note,
    type: :string,
    opts: [optional: true]
  }

  # Four files: the first creates Module39 with `points`, the second renames it to `score`, the
  # third renames it back, so the first and the third record one hash, and the fourth adds `note`.
  defp history do
    migrations = [
      %{ops: @create, version: "20260101000000"},
      %{ops: [@to_score], version: "20260102000000"},
      %{ops: [@to_points], version: "20260103000000"},
      %{ops: [@add_note], version: "20260104000000"}
    ]

    recorded = %{
      "20260101000000" => "h1",
      "20260102000000" => "h2",
      "20260103000000" => "h1",
      "20260104000000" => "h4"
    }

    build(recorded, migrations)
  end

  # The model the given files' ops leave, folded file by file.
  defp fold(files), do: Enum.reduce(files, Model.empty(), &Model.fold(&2, &1))

  describe "steps_since/2" do
    test "answers the running model's hash as current" do
      history = history()

      assert steps_since(history.model_hash, history) == :current
    end

    test "answers a hash naming no point as unknown" do
      assert steps_since("made-up", history()) == :unknown
    end

    test "answers a point the release has no migration for as unknown" do
      history = history()

      lacking = %{
        history
        | positions: Map.put(history.positions, "h5", ["20260105000000"]),
          recorded: Map.put(history.recorded, "20260105000000", "h5")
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
        %{op: :change_attribute, entity: Module39, name: :note, changes: [default: "none"]},
        @to_score
      ]

      migrations = [
        %{ops: @create, version: "20260101000000"},
        %{ops: file, version: "20260102000000"}
      ]

      recorded = %{"20260101000000" => "h1", "20260102000000" => "h2"}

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

    test "reads a hash recorded at several points from the latest" do
      renamed_back = fold([@create, [@to_score], [@to_points]])
      noted = fold([@create, [@to_score], [@to_points], [@add_note]])

      assert steps_since("h1", history()) == {:ok, [{@add_note, renamed_back, noted, noted}]}
    end

    # The latest point's file was removed from the release, so the history can't say what it held.
    test "answers a hash as unknown when its latest point can't be placed" do
      history = history()

      assert steps_since("h1", %{history | migrations: List.delete_at(history.migrations, 2)}) ==
               :unknown
    end
  end
end
