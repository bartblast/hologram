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

  # The digest of the model the given files' ops leave.
  defp digest_of(files) do
    files
    |> fold()
    |> Model.digest()
  end

  # The client digest a bundle built at the given version sends, of the digest the table records
  # for it.
  defp at(history, version) do
    versions =
      for migration <- history.migrations, migration.version <= version, do: migration.version

    client_digest(Map.fetch!(history.recorded, version), versions)
  end

  # Three attributes, the second file swaps `left` and `right` through a temporary name, so the
  # first two points have one data model digest with each value under the other's name, and the
  # third adds `note`.
  defp swap_migrations do
    create = [
      %{op: :create_entity_type, entity_type: Module39},
      %{op: :add_attribute, entity_type: Module39, name: :left, type: :integer, opts: []},
      %{op: :add_attribute, entity_type: Module39, name: :right, type: :integer, opts: []}
    ]

    swap =
      for {from, to} <- [left: :middle, right: :left, middle: :right],
          do: %{op: :rename_attribute, entity_type: Module39, from: from, to: to}

    [
      %{ops: create, version: "20260101000000000"},
      %{ops: swap, version: "20260102000000000"},
      %{ops: [@add_note], version: "20260103000000000"}
    ]
  end

  describe "client_digest/2" do
    test "is the data model digest itself with no versions" do
      assert client_digest("0123456789abcdef0123456789abcdef", []) ==
               "0123456789abcdef0123456789abcdef"
    end

    test "has a data model digest's shape" do
      assert client_digest("h1", ["20260101000000000"]) =~ ~r/\A[0-9a-f]{32}\z/
    end

    test "differs for different versions, and not for their order" do
      first = client_digest("h1", ["20260101000000000"])
      both = client_digest("h1", ["20260101000000000", "20260102000000000"])

      assert first != both
      assert first != client_digest("h2", ["20260101000000000"])
      assert client_digest("h1", ["20260102000000000", "20260101000000000"]) == both
    end
  end

  describe "build/3" do
    test "places each point of one data model digest under a client digest of its own" do
      migrations = swap_migrations()
      [%{ops: create}, %{ops: swap}, _note] = migrations
      swapped = digest_of([create, swap])

      # The swap ends at the model the first file left.
      assert digest_of([create]) == swapped

      history = build(%{}, migrations)

      first = client_digest(swapped, ["20260101000000000"])
      second = client_digest(swapped, ["20260101000000000", "20260102000000000"])

      assert positions(history, first) == {:ok, ["20260101000000000"]}
      assert positions(history, second) == {:ok, ["20260102000000000"]}
      assert positions(history, swapped) == :error
    end

    # A Hologram that spelled the model term another way recorded a digest this one doesn't work
    # out, and its bundles carry that one.
    test "places a point under the digest the table records and the one this Hologram works out" do
      history = history()
      versions = ["20260101000000000", "20260102000000000"]

      assert positions(history, client_digest("h2", versions)) ==
               {:ok, ["20260102000000000"]}

      computed = digest_of([@create, [@to_score]])

      assert positions(history, client_digest(computed, versions)) ==
               {:ok, ["20260102000000000"]}
    end

    test "places a bare data model digest that only one point has, under either of its digests" do
      history = history()

      assert positions(history, "h2") == {:ok, ["20260102000000000"]}
      assert positions(history, "h4") == {:ok, ["20260104000000000"]}

      assert positions(history, digest_of([@create, [@to_score]])) ==
               {:ok, ["20260102000000000"]}
    end

    # The first and the third file record one digest: a rename and its reverse in between.
    test "places no bare data model digest two points have" do
      history = history()

      assert positions(history, "h1") == :error
      assert positions(history, digest_of([@create])) == :error
    end

    # A bundle of the first point and one of the second send one bare digest, and the second file
    # gave `note` new values, which the digest can't tell.
    test "places no bare data model digest of a point before an attribute was deleted and added back" do
      create = [%{op: :create_entity_type, entity_type: Module39}, @add_note]
      readd = [%{op: :delete_attribute, entity_type: Module39, name: :note}, @add_note]

      migrations = [
        %{ops: create, version: "20260101000000000"},
        %{ops: readd, version: "20260102000000000"}
      ]

      readded = digest_of([create, readd])

      assert digest_of([create]) == readded
      assert positions(build(%{}, migrations), readded) == :error
    end

    # The release dropped the first two files, but the first still records the third's digest.
    test "places no bare data model digest a recorded version without a file has too" do
      migrations = [
        %{ops: @create, version: "20260103000000000"},
        %{ops: [@add_note], version: "20260104000000000"}
      ]

      recorded = %{
        "20260101000000000" => "h1",
        "20260102000000000" => "h2",
        "20260103000000000" => "h1",
        "20260104000000000" => "h4"
      }

      history = build(recorded, migrations)

      assert positions(history, "h1") == :error
      assert positions(history, "h4") == {:ok, ["20260104000000000"]}
    end

    test "places no recorded version the release has no file for" do
      history = build(%{"20260101000000000" => "h1"}, [])

      assert history.positions == %{}
      assert history.bare_positions == %{}
    end

    test "holds the client digest of a build with every file" do
      history = history()
      versions = Enum.map(history.migrations, & &1.version)

      assert history.client_digest == client_digest(history.data_model_digest, versions)
    end

    test "holds the data model digest as the client digest with no files" do
      history = build(%{}, [])

      assert history.client_digest == Model.digest(Model.empty())
    end
  end

  describe "steps_since/2" do
    test "answers the running build's client digest as current" do
      history = history()

      assert steps_since(history.client_digest, history) == :current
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

      history = history()

      assert steps_since(at(history, "20260102000000000"), history) ==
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
      history = build(recorded, migrations)

      first = fold([@create])
      added = fold([@create, Enum.take(file, 1)])
      defaulted = fold([@create, Enum.take(file, 2)])
      renamed = fold([@create, file])

      assert steps_since(at(history, "20260101000000000"), history) ==
               {:ok,
                [
                  {Enum.at(file, 0), first, added, defaulted},
                  {Enum.at(file, 1), added, defaulted, defaulted},
                  {@to_score, defaulted, renamed, renamed}
                ]}
    end

    test "reads the steps of each point of one recorded digest from that point" do
      history = history()
      renamed_back = fold([@create, [@to_score], [@to_points]])
      noted = fold([@create, [@to_score], [@to_points], [@add_note]])

      assert steps_since(at(history, "20260103000000000"), history) ==
               {:ok, [{@add_note, renamed_back, noted, noted}]}

      assert {:ok,
              [
                {@to_score, _created, _renamed, _chunk},
                {@to_points, _renamed_again, _renamed_back, _chunk_again},
                {@add_note, _pre_model, _post_model, _chunk_model}
              ]} =
               steps_since(at(history, "20260101000000000"), history)
    end

    test "returns a swap's steps to a point before it that has the same data model digest" do
      migrations = swap_migrations()
      [_create, %{ops: swap}, _note] = migrations

      recorded = %{
        "20260101000000000" => "h1",
        "20260102000000000" => "h1",
        "20260103000000000" => "h3"
      }

      history = build(recorded, migrations)

      assert {:ok, steps} = steps_since(at(history, "20260101000000000"), history)
      assert Enum.map(steps, &elem(&1, 0)) == Enum.concat(swap, [@add_note])

      assert {:ok, [{@add_note, _pre_model, _post_model, _chunk_model}]} =
               steps_since(at(history, "20260102000000000"), history)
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
      digest = at(history, "20260103000000000")

      assert steps_since(digest, %{history | migrations: List.delete_at(history.migrations, 2)}) ==
               :unknown
    end
  end

  describe "points_since/2" do
    test "answers the running build's client digest as current" do
      history = history()

      assert points_since(history.client_digest, history) == :current
    end

    test "answers a digest naming no point as unknown" do
      assert points_since("made-up", history()) == :unknown
    end

    test "returns the digest's point and the later ones with the steps before each" do
      migrations = [
        %{ops: @create, version: "20260101000000000"},
        %{ops: [@to_score], version: "20260102000000000"},
        %{ops: [@add_note], version: "20260103000000000"}
      ]

      # The table lacks the time of the last one, and its digest is the one this Hologram works out.
      recorded = %{"20260101000000000" => "h1", "20260102000000000" => "h2"}

      applied = %{
        "20260101000000000" => ~U[2026-01-01 10:00:00.000000Z],
        "20260102000000000" => ~U[2026-01-02 10:00:00.000000Z]
      }

      history = build(recorded, migrations, applied)

      renamed = digest_of([@create, [@to_score]])
      noted = digest_of([@create, [@to_score], [@add_note]])

      assert points_since(at(history, "20260101000000000"), history) ==
               {:ok,
                %{
                  earlier: [],
                  points: [
                    %{
                      applied_at: ~U[2026-01-01 10:00:00.000000Z],
                      digests: [digest_of([@create]), "h1"],
                      steps: 0,
                      version: "20260101000000000"
                    },
                    %{
                      applied_at: ~U[2026-01-02 10:00:00.000000Z],
                      digests: [renamed, "h2"],
                      steps: 1,
                      version: "20260102000000000"
                    },
                    %{
                      applied_at: nil,
                      digests: [noted],
                      steps: 2,
                      version: "20260103000000000"
                    }
                  ]
                }}

      assert {:ok, %{earlier: earlier, points: [%{steps: 0}, %{steps: 1}]}} =
               points_since(at(history, "20260102000000000"), history)

      assert earlier == [digest_of([@create]), "h1"]
    end

    # The third file was applied first, so its recorded digest is of a model without the second's rename.
    test "answers unknown when the later files were applied out of order" do
      migrations = [
        %{ops: @create, version: "20260101000000000"},
        %{ops: [@to_score], version: "20260102000000000"},
        %{ops: [@add_note], version: "20260103000000000"}
      ]

      applied = %{
        "20260101000000000" => ~U[2026-01-01 10:00:00.000000Z],
        "20260102000000000" => ~U[2026-01-03 10:00:00.000000Z],
        "20260103000000000" => ~U[2026-01-02 10:00:00.000000Z]
      }

      history = build(%{"20260101000000000" => "h1"}, migrations, applied)
      digest = at(history, "20260101000000000")

      assert {:ok, [_rename, _add]} = steps_since(digest, history)
      assert points_since(digest, history) == :unknown
    end

    # The second file is still pending, so the third one's recorded digest is of a model without it.
    test "answers unknown when a file without a time comes before one that has one" do
      migrations = [
        %{ops: @create, version: "20260101000000000"},
        %{ops: [@to_score], version: "20260102000000000"},
        %{ops: [@add_note], version: "20260103000000000"}
      ]

      applied = %{
        "20260101000000000" => ~U[2026-01-01 10:00:00.000000Z],
        "20260103000000000" => ~U[2026-01-02 10:00:00.000000Z]
      }

      history = build(%{"20260101000000000" => "h1"}, migrations, applied)
      digest = at(history, "20260101000000000")

      assert {:ok, [_rename, _add]} = steps_since(digest, history)
      assert points_since(digest, history) == :unknown
    end

    # The swap was applied after the third file, which still leaves the model the digest is of.
    test "answers unknown when the files up to the digest's point were applied out of order" do
      delete = %{op: :delete_attribute, entity_type: Module39, name: :left}

      migrations =
        Enum.concat(swap_migrations(), [%{ops: [delete], version: "20260104000000000"}])

      noted =
        migrations
        |> Enum.take(3)
        |> Enum.map(& &1.ops)
        |> digest_of()

      applied = %{
        "20260101000000000" => ~U[2026-01-01 10:00:00.000000Z],
        "20260102000000000" => ~U[2026-01-03 10:00:00.000000Z],
        "20260103000000000" => ~U[2026-01-02 10:00:00.000000Z],
        "20260104000000000" => ~U[2026-01-04 10:00:00.000000Z]
      }

      history = build(%{"20260103000000000" => noted}, migrations, applied)
      digest = at(history, "20260103000000000")

      assert {:ok, [_delete]} = steps_since(digest, history)
      assert points_since(digest, history) == :unknown
    end

    # The first and the third point have one model, whose field was renamed and renamed back.
    test "gives a digest shared with an earlier point across a rename under neither" do
      history = history()

      assert {:ok, %{earlier: earlier, points: [own, later]}} =
               points_since(at(history, "20260103000000000"), history)

      assert earlier == [digest_of([@create, [@to_score]]), "h2"]
      assert own.digests == []
      assert "h4" in later.digests
    end

    test "gives a digest shared with an earlier point under both when no file between renames" do
      migrations = [
        %{ops: @create, version: "20260101000000000"},
        %{ops: [], version: "20260102000000000"},
        %{ops: [@add_note], version: "20260103000000000"}
      ]

      history = build(%{}, migrations)
      digest = digest_of([@create])
      versions = ["20260101000000000", "20260102000000000"]

      assert {:ok, %{earlier: [^digest], points: [%{digests: [^digest]}, %{steps: 1}]}} =
               points_since(client_digest(digest, versions), history)
    end
  end

  describe "steps_before/2" do
    test "returns each op up to the point of the digest with the models around it" do
      [create, add] = @create
      created = fold([[create]])
      added = fold([@create])
      renamed = fold([@create, [@to_score]])

      steps = [
        {create, Model.empty(), created, added},
        {add, created, added, added},
        {@to_score, added, renamed, renamed}
      ]

      history = history()

      assert steps_before(at(history, "20260102000000000"), history) == steps

      renamed_back = fold([@create, [@to_score], [@to_points]])

      assert steps_before(at(history, "20260103000000000"), history) ==
               Enum.concat(steps, [{@to_points, renamed, renamed_back, renamed_back}])
    end

    test "returns no steps for a digest naming no point, or one that can't be placed" do
      history = history()

      assert steps_before("made-up", history) == []

      digest = at(history, "20260103000000000")

      assert steps_before(digest, %{history | migrations: List.delete_at(history.migrations, 2)}) ==
               []
    end
  end
end
