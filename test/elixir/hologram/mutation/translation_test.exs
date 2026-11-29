defmodule Hologram.Mutation.TranslationTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Mutation.Translation

  alias Hologram.Auth.RoleGrant
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Test.Fixtures.Policy.Module59, as: Task
  alias Hologram.Test.Fixtures.Policy.Module60, as: Label

  @grant_label "Hologram.Auth.RoleGrant"
  @label "Hologram.Test.Fixtures.Policy.Module59"
  @old_task Hologram.Test.Fixtures.Policy.OldTask
  @old_task_label "Hologram.Test.Fixtures.Policy.OldTask"
  @old_role Hologram.Test.Fixtures.Role.OldRole

  # The model a batch was built against: a task with a `stage` and a `signed_by`, a `board` to-one,
  # a `tags` to-many, a `state` enum and a `helper` role, a global role, and a type since renamed.
  @old_model Model.fold(Model.empty(), [
               %{op: :create_entity, entity: Label},
               %{op: :create_entity, entity: Task},
               %{op: :create_entity, entity: @old_task},
               %{op: :add_attribute, entity: Task, name: :stage, type: :string, opts: []},
               %{op: :add_attribute, entity: Task, name: :signed_by, type: :string, opts: []},
               %{
                 op: :add_attribute,
                 entity: Task,
                 name: :state,
                 type: :enum,
                 opts: [values: [:open, :shut]]
               },
               %{op: :add_attribute, entity: @old_task, name: :stage, type: :string, opts: []},
               %{op: :add_relationship, entity: Task, name: :board, type: Label, opts: []},
               %{op: :add_relationship, entity: Task, name: :tags, type: [Label], opts: []},
               %{op: :add_role, entity: Task, name: :helper, opts: []},
               %{op: :add_role, entity: @old_task, name: :helper, opts: []},
               %{op: :add_role, role: @old_role, opts: []}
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

  @rename_old_task %{
    op: :rename_entity,
    from: @old_task,
    to: Hologram.Test.Fixtures.Policy.NewTask
  }

  # A grant as a browser sends it, under the id its labels derive.
  defp grant(op, entity_type, role, opts \\ []) do
    user_id = Entity.generate_id()
    entity_id = Entity.generate_id()

    %{
      "op" => op,
      "type" => @grant_label,
      "id" =>
        Keyword.get_lazy(opts, :id, fn ->
          RoleGrant.derive_id_from_labels(user_id, entity_type, entity_id, role)
        end),
      "data" => %{
        "entity_id" => entity_id,
        "entity_type" => entity_type,
        "role" => role,
        "user_id" => user_id
      },
      "stamp" => 5
    }
  end

  defp derived_id(%{"data" => data}) do
    RoleGrant.derive_id_from_labels(
      data["user_id"],
      data["entity_type"],
      data["entity_id"],
      data["role"]
    )
  end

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

  test "relabels a write of a renamed type and keeps what its fields were called" do
    ops = [
      %{op: :rename_attribute, entity: @old_task, from: :stage, to: :phase},
      @rename_old_task
    ]

    write = update(%{"stage" => "x"}, type: @old_task_label)

    assert {:ok, %{"writes" => [translated]}, info} = translate(batch([write]), steps(ops))

    assert translated == %{
             write
             | "type" => "Hologram.Test.Fixtures.Policy.NewTask",
               "data" => %{"phase" => "x"}
           }

    assert info.names == %{"0" => %{"phase" => "stage"}}
  end

  test "relabels every entry of a call of a renamed type, its marker kept" do
    edge = %{
      "op" => "add_relationship",
      "type" => @old_task_label,
      "id" => "1",
      "relationship" => "tags",
      "target_id" => "2",
      "same_call" => true
    }

    writes = [update(%{"stage" => "x"}, type: @old_task_label), edge]

    assert {:ok, %{"writes" => [first, second]}, %{positions: [0, 1]}} =
             translate(batch(writes), steps([@rename_old_task]))

    assert first["type"] == "Hologram.Test.Fixtures.Policy.NewTask"
    assert second == %{edge | "type" => "Hologram.Test.Fixtures.Policy.NewTask"}
  end

  test "renames an enum value a write sets" do
    op = %{op: :rename_enum_value, entity: Task, attribute: :state, from: :shut, to: :closed}

    writes = [update(%{"state" => "shut"}), update(%{"state" => "open"})]

    assert {:ok, %{"writes" => [renamed, kept]}, _info} = translate(batch(writes), steps([op]))

    assert renamed["data"] == %{"state" => "closed"}
    assert kept["data"] == %{"state" => "open"}
  end

  test "renames an enum value under the name the walk has reached" do
    ops = [
      %{op: :rename_attribute, entity: Task, from: :state, to: :status},
      %{op: :rename_enum_value, entity: Task, attribute: :status, from: :shut, to: :closed}
    ]

    assert {:ok, %{"writes" => [translated]}, _info} =
             translate(batch([update(%{"state" => "shut"})]), steps(ops))

    assert translated["data"] == %{"status" => "closed"}
  end

  test "relabels a grant scoped to a renamed type and gives it the id its new labels derive" do
    for op <- ["create", "delete"] do
      write = grant(op, @old_task_label, "helper")

      assert {:ok, %{"writes" => [translated]}, _info} =
               translate(batch([write]), steps([@rename_old_task]))

      assert translated["data"]["entity_type"] == "Hologram.Test.Fixtures.Policy.NewTask"
      assert translated["id"] == derived_id(translated)
      assert translated["id"] != write["id"]
    end
  end

  test "relabels a grant of a renamed role of its own type only" do
    op = %{op: :rename_role, entity: Task, from: :helper, to: :aide}

    own = grant("create", @label, "helper")
    other = grant("create", @old_task_label, "helper")

    assert {:ok, %{"writes" => [relabeled, ^other]}, _info} =
             translate(batch([own, other]), steps([op]))

    assert relabeled["data"]["role"] == "aide"
    assert relabeled["id"] == derived_id(relabeled)
  end

  test "relabels a grant of a renamed global role" do
    op = %{op: :rename_role, from: @old_role, to: Hologram.Test.Fixtures.Role.Module1}

    write = grant("create", @label, "Hologram.Test.Fixtures.Role.OldRole")

    assert {:ok, %{"writes" => [translated]}, _info} = translate(batch([write]), steps([op]))

    assert translated["data"]["role"] == "Hologram.Test.Fixtures.Role.Module1"
    assert translated["id"] == derived_id(translated)
  end

  test "leaves a grant id its old labels don't derive, for the parse to refuse" do
    write = grant("create", @old_task_label, "helper", id: Entity.generate_id())

    assert {:ok, %{"writes" => [translated]}, _info} =
             translate(batch([write]), steps([@rename_old_task]))

    assert translated["data"]["entity_type"] == "Hologram.Test.Fixtures.Policy.NewTask"
    assert translated["id"] == write["id"]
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
