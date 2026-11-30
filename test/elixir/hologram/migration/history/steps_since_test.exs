defmodule Hologram.Migration.History.StepsSinceTest do
  # async: false - the history is kept in persistent terms, shared by the whole node.
  use Hologram.Test.DatabaseCase, async: false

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
    %{op: :create_entity, entity: Module39},
    %{op: :add_attribute, entity: Module39, name: :points, type: :integer, opts: []}
  ]

  @rename %{op: :rename_attribute, entity: Module39, from: :points, to: :score}

  test "returns the steps after a recorded point and keeps the point for the running model" do
    migrations = [
      %{ops: @create, version: "20260101000000"},
      %{ops: [@rename], version: "20260102000000"}
    ]

    # Stood in the cache as folding to the running model, as a consistent release's files do.
    recorded = %{"20260101000000" => "h1", "20260102000000" => Model.hash()}
    history = %{History.build(recorded, migrations) | model_hash: Model.hash()}
    :persistent_term.put({History, :history, Model.hash()}, {:ok, history})

    at_point = Model.fold(Model.empty(), @create)

    assert {:ok, [{@rename, ^at_point, _renamed}]} = History.steps_since("h1")

    assert {:ok, ^at_point, [@rename]} =
             :persistent_term.get({History, :point, Model.hash(), "20260101000000"})
  end

  test "answers the running model's hash as current, without reading the history" do
    assert History.steps_since(Model.hash()) == :current
    assert :persistent_term.get({History, :history, Model.hash()}, nil) == nil
  end

  # The suite's release holds no migration, so its files fold to an empty model, not the suite's,
  # and no hash can be placed along them.
  test "answers a recorded hash as unknown while the release's files fold to another model" do
    model = Model.fold(Model.empty(), @create)

    Migrator.record_applied(
      %{version: "20260101000000", ops: @create},
      DateTime.utc_now(),
      "0.5.0",
      model
    )

    model_hash = Model.hash(model)

    assert History.steps_since(model_hash) == :unknown
  end
end
