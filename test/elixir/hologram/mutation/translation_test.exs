defmodule Hologram.Mutation.TranslationTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Mutation.Translation

  alias Hologram.Entity.Model
  alias Hologram.Test.Fixtures.Policy.Module59, as: Task
  alias Hologram.Test.Fixtures.Policy.Module60, as: Label

  @label "Hologram.Test.Fixtures.Policy.Module59"

  # The model a batch was built against: a task with a `stage` and a `signed_by`, a `board` to-one
  # and a `tags` to-many.
  @old_model Model.fold(Model.empty(), [
               %{op: :create_entity, entity: Label},
               %{op: :create_entity, entity: Task},
               %{op: :add_attribute, entity: Task, name: :stage, type: :string, opts: []},
               %{op: :add_attribute, entity: Task, name: :signed_by, type: :string, opts: []},
               %{op: :add_relationship, entity: Task, name: :board, type: Label, opts: []},
               %{op: :add_relationship, entity: Task, name: :tags, type: [Label], opts: []}
             ])

  # The steps from the old model, each with the model before and after it.
  defp steps(ops) do
    {steps, _model} =
      Enum.map_reduce(ops, @old_model, fn op, pre_model ->
        post_model = Model.fold_op(pre_model, op)

        {{op, pre_model, post_model}, post_model}
      end)

    steps
  end

  defp batch(writes), do: %{"model_hash" => "0ld", "seq" => 1, "writes" => writes}

  defp update(data, opts \\ []) do
    %{
      "op" => "update",
      "type" => Keyword.get(opts, :type, @label),
      "id" => "1",
      "data" => data,
      "based_on" => Keyword.get(opts, :based_on, %{}),
      "deltas" => Keyword.get(opts, :deltas),
      "stamp" => 5
    }
  end

  @rename_stage %{op: :rename_attribute, entity: Task, from: :stage, to: :phase}

  test "renames an attribute in a write's values, amounts and revisions" do
    write = update(%{"stage" => "review"}, based_on: %{"stage" => 3}, deltas: %{"stage" => 1})

    assert {:ok, %{"writes" => [translated]} = raw, info} =
             translate(batch([write]), steps([@rename_stage]))

    assert translated["data"] == %{"phase" => "review"}
    assert translated["deltas"] == %{"phase" => 1}
    assert translated["based_on"] == %{"phase" => 3}
    assert translated["stamp"] == 5
    assert raw["model_hash"] == "0ld"

    assert info == %{left_out: %{}, names: %{"0" => %{"phase" => "stage"}}, positions: [0]}
  end

  test "follows a chain of renames to the name the write spelled" do
    ops = [@rename_stage, %{op: :rename_attribute, entity: Task, from: :phase, to: :step}]

    assert {:ok, %{"writes" => [translated]}, info} =
             translate(batch([update(%{"stage" => "x"})]), steps(ops))

    assert translated["data"] == %{"step" => "x"}
    assert info.names == %{"0" => %{"step" => "stage"}}
  end

  test "maps nothing for an attribute renamed and back" do
    ops = [@rename_stage, %{op: :rename_attribute, entity: Task, from: :phase, to: :stage}]

    assert {:ok, %{"writes" => [translated]}, info} =
             translate(batch([update(%{"stage" => "x"})]), steps(ops))

    assert translated["data"] == %{"stage" => "x"}
    assert info.names == %{}
  end

  test "names a renamed field for a write of its type that doesn't carry it" do
    assert {:ok, %{"writes" => [translated]}, info} =
             translate(batch([update(%{"signed_by" => "ann"})]), steps([@rename_stage]))

    assert translated["data"] == %{"signed_by" => "ann"}
    assert info.names == %{"0" => %{"phase" => "stage"}}
  end

  test "leaves a write of another type alone" do
    write = update(%{"stage" => "x"}, type: "Hologram.Test.Fixtures.Policy.Module60")

    assert {:ok, %{"writes" => [^write]}, info} =
             translate(batch([write]), steps([@rename_stage]))

    assert info.names == %{}
  end

  test "leaves a write carrying both names as it came, for the parse to refuse" do
    write = update(%{"stage" => "x", "phase" => "y"})

    assert {:ok, %{"writes" => [^write]}, _info} =
             translate(batch([write]), steps([@rename_stage]))
  end

  test "renames a to-one's reference field" do
    op = %{op: :rename_relationship, entity: Task, from: :board, to: :project}
    write = update(%{"board_id" => "7"}, based_on: %{"board_id" => 2})

    assert {:ok, %{"writes" => [translated]}, info} = translate(batch([write]), steps([op]))

    assert translated["data"] == %{"project_id" => "7"}
    assert translated["based_on"] == %{"project_id" => 2}
    assert info.names == %{"0" => %{"project" => "board", "project_id" => "board_id"}}
  end

  test "renames a to-many in the edges naming it" do
    op = %{op: :rename_relationship, entity: Task, from: :tags, to: :labels}

    edge = %{
      "op" => "add_relationship",
      "type" => @label,
      "id" => "1",
      "relationship" => "tags",
      "target_id" => "2"
    }

    assert {:ok, %{"writes" => [translated]}, info} = translate(batch([edge]), steps([op]))

    assert translated == %{edge | "relationship" => "labels"}
    assert info.names == %{"0" => %{"labels" => "tags"}}
  end

  test "keeps each write at its place" do
    writes = [update(%{"stage" => "a"}), update(%{"stage" => "b"})]

    assert {:ok, _raw, %{positions: [0, 1]}} = translate(batch(writes), steps([@rename_stage]))
  end

  test "passes a malformed batch through for the parse to refuse" do
    raw = %{"model_hash" => "0ld", "writes" => "nope"}

    assert translate(raw, steps([@rename_stage])) ==
             {:ok, raw, %{left_out: %{}, names: %{}, positions: []}}

    malformed = batch([1, %{"type" => 2}])

    assert {:ok, ^malformed, _info} = translate(malformed, steps([@rename_stage]))
  end
end
