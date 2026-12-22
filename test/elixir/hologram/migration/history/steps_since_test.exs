defmodule Hologram.Migration.History.StepsSinceTest do
  # async: false - the history is kept in persistent terms, shared by the whole node.
  use Hologram.Test.FixtureDatabaseCase, async: false

  alias Hologram.Entity.Model
  alias Hologram.Migration.History
  alias Hologram.Migrator
  alias Hologram.Test.Fixtures.Entity.Module39

  setup do
    History.reset_cache()
    on_exit(&History.reset_cache/0)

    :ok
  end

  @create [
    %{op: :create_entity_type, entity_type: Module39},
    %{op: :add_attribute, entity_type: Module39, name: :points, type: :integer, opts: []}
  ]

  @rename %{op: :rename_attribute, entity_type: Module39, from: :points, to: :score}

  test "returns the steps after a recorded point and keeps the point for the running model" do
    migrations = [
      %{ops: @create, version: "20260101000000000"},
      %{ops: [@rename], version: "20260102000000000"}
    ]

    # Stood in the cache as folding to the running model, as a consistent release's files do.
    recorded = %{"20260101000000000" => "h1", "20260102000000000" => Model.digest()}
    history = %{History.build(recorded, migrations) | data_model_digest: Model.digest()}
    :persistent_term.put({History, :history, Model.digest()}, {:ok, history})

    at_point = Model.fold(Model.empty(), @create)

    digest = History.client_digest("h1", ["20260101000000000"])

    assert {:ok, [{@rename, ^at_point, _renamed, _chunk_model}]} = History.steps_since(digest)

    assert {:ok, ^at_point, [[@rename]]} =
             :persistent_term.get({History, :point, Model.digest(), ["20260101000000000"]})
  end

  test "returns the points since a recorded one from the history kept for the running model" do
    migrations = [
      %{ops: @create, version: "20260101000000000"},
      %{ops: [@rename], version: "20260102000000000"}
    ]

    recorded = %{"20260101000000000" => "h1", "20260102000000000" => Model.digest()}
    history = %{History.build(recorded, migrations) | data_model_digest: Model.digest()}
    :persistent_term.put({History, :history, Model.digest()}, {:ok, history})

    digest = History.client_digest("h1", ["20260101000000000"])

    assert {:ok, %{earlier: [], points: [%{steps: 0}, %{steps: 1}]}} =
             History.points_since(digest)

    assert History.points_since("made-up") == :unknown
    assert History.points_since(History.client_digest()) == :current
  end

  test "keeps apart two digests sharing their latest point" do
    create = [
      %{op: :create_entity_type, entity_type: Module39},
      %{op: :add_attribute, entity_type: Module39, name: :points, type: :integer, opts: []},
      %{op: :add_attribute, entity_type: Module39, name: :total, type: :integer, opts: []}
    ]

    swap =
      for {from, to} <- [points: :middle, total: :points, middle: :total],
          do: %{op: :rename_attribute, entity_type: Module39, from: from, to: to}

    migrations = [
      %{ops: create, version: "20260101000000000"},
      %{ops: swap, version: "20260102000000000"},
      %{ops: [@rename], version: "20260103000000000"}
    ]

    history = %{
      History.build(%{}, migrations)
      | data_model_digest: Model.digest(),
        positions: %{
          "h1" => ["20260102000000000"],
          "h2" => ["20260102000000000", "20260101000000000"]
        }
    }

    :persistent_term.put({History, :history, Model.digest()}, {:ok, history})

    assert {:ok, [{@rename, _pre_model, _post_model, _chunk_model}]} = History.steps_since("h1")
    assert History.steps_since("h2") == :unknown
  end

  test "answers the running build's client digest as current, without reading the history" do
    assert History.steps_since(History.client_digest()) == :current
    assert :persistent_term.get({History, :history, Model.digest()}, nil) == nil
  end

  # A bundle built before two attributes swapped names through a temporary one carries the running
  # data model's digest, and is served the swap's steps, not answered as current.
  test "answers the running data model's digest by its point when the build's client digest differs" do
    create = [
      %{op: :create_entity_type, entity_type: Module39},
      %{op: :add_attribute, entity_type: Module39, name: :points, type: :integer, opts: []},
      %{op: :add_attribute, entity_type: Module39, name: :total, type: :integer, opts: []}
    ]

    swap =
      for {from, to} <- [points: :middle, total: :points, middle: :total],
          do: %{op: :rename_attribute, entity_type: Module39, from: from, to: to}

    migrations = [
      %{ops: create, version: "20260101000000000"},
      %{ops: swap, version: "20260102000000000"}
    ]

    history = %{
      History.build(%{}, migrations)
      | data_model_digest: Model.digest(),
        positions: %{Model.digest() => ["20260101000000000"]}
    }

    :persistent_term.put({History, :history, Model.digest()}, {:ok, history})
    :persistent_term.put({History, :client_digest, Model.digest()}, history.client_digest)

    assert {:ok, steps} = History.steps_since(Model.digest())
    assert Enum.map(steps, &elem(&1, 0)) == swap

    assert History.steps_since(history.client_digest) == :current
  end

  # The suite's release holds no migration, so its files fold to an empty model, not the suite's,
  # and no digest can be placed along them.
  test "answers a recorded digest as unknown while the release's files fold to another model" do
    model = Model.fold(Model.empty(), @create)

    Migrator.record_applied(
      %{version: "20260101000000000", ops: @create},
      DateTime.utc_now(),
      "0.5.0",
      model
    )

    data_model_digest = Model.digest(model)

    assert History.read(Model.digest()) == :error
    assert History.steps_since(data_model_digest) == :unknown
  end

  # An empty model is what the suite's release folds to, so the history is read for its digest.
  test "reads the recorded versions and digests as text, leading zeros included" do
    applied_at = ~U[2026-08-13 09:15:22.000000Z]
    data_model_digest = Model.digest(Model.empty())

    Migrator.record_applied(
      %{version: "00000000000000001", ops: []},
      applied_at,
      "0.5.0",
      Model.empty()
    )

    assert {:ok, history} = History.read(data_model_digest)

    assert history.recorded == %{"00000000000000001" => data_model_digest}
    assert history.applied == %{"00000000000000001" => applied_at}
  end
end
