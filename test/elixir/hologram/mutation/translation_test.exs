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
  defp steps(ops, model \\ @old_model) do
    {steps, _model} =
      Enum.map_reduce(ops, model, fn op, pre_model ->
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

    assert info == %{
             leads: %{},
             left_out: %{},
             names: %{"0" => %{"phase" => "stage"}},
             positions: [0]
           }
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

  defp edge(op, opts \\ []) do
    entry = %{
      "op" => op,
      "type" => Keyword.get(opts, :type, @label),
      "id" => "1",
      "relationship" => Keyword.get(opts, :relationship, "tags"),
      "target_id" => "2"
    }

    if opts[:same_call], do: Map.put(entry, "same_call", true), else: entry
  end

  @delete_signed_by %{op: :delete_attribute, entity: Task, name: :signed_by}

  test "leaves out a deleted attribute's value, amount and revision, as the write spelled them" do
    ops = [
      %{op: :rename_attribute, entity: Task, from: :signed_by, to: :signer},
      %{@delete_signed_by | name: :signer}
    ]

    write =
      update(%{"signed_by" => "ann", "stage" => "x"},
        based_on: %{"signed_by" => 3, "stage" => 2},
        deltas: %{"signed_by" => 1}
      )

    assert {:ok, %{"writes" => [translated]}, info} = translate(batch([write]), steps(ops))

    assert translated["data"] == %{"stage" => "x"}
    assert translated["deltas"] == %{}
    assert translated["based_on"] == %{"stage" => 2}

    assert info.left_out == %{"0" => %{"signed_by" => "ann", "$deltas" => %{"signed_by" => 1}}}
    assert info.names == %{}
  end

  test "leaves out a deleted to-one's reference" do
    op = %{op: :delete_relationship, entity: Task, name: :board}
    write = update(%{"board_id" => "7", "stage" => "x"}, based_on: %{"board_id" => 2})

    assert {:ok, %{"writes" => [translated]}, info} = translate(batch([write]), steps([op]))

    assert translated["data"] == %{"stage" => "x"}
    assert translated["based_on"] == %{}
    assert info.left_out == %{"0" => %{"board_id" => "7"}}
  end

  test "drops an update left with nothing, and keeps the places of the writes after it" do
    writes = [update(%{"signed_by" => "ann"}), update(%{"stage" => "x"})]

    assert {:ok, %{"writes" => [translated]}, info} =
             translate(batch(writes), steps([@delete_signed_by]))

    assert translated["data"] == %{"stage" => "x"}
    assert info.positions == [1]
    assert info.left_out == %{"0" => %{"signed_by" => "ann"}}
  end

  test "drops an edge of a deleted to-many, leaving out the target a link would have added" do
    op = %{op: :delete_relationship, entity: Task, name: :tags}

    writes = [edge("add_relationship"), edge("delete_relationship"), update(%{"stage" => "x"})]

    assert {:ok, %{"writes" => [_update]}, info} = translate(batch(writes), steps([op]))

    assert info.positions == [2]
    assert info.left_out == %{"0" => %{"tags" => "2"}}
  end

  test "opens a call whose leading write was dropped with the first of its writes left" do
    writes = [
      update(%{"signed_by" => "ann"}),
      edge("add_relationship", same_call: true),
      edge("delete_relationship", same_call: true),
      update(%{"stage" => "x"})
    ]

    assert {:ok, %{"writes" => [first, second, _update]}, info} =
             translate(batch(writes), steps([@delete_signed_by]))

    refute Map.has_key?(first, "same_call")
    assert second["same_call"] == true
    assert info.positions == [1, 2, 3]
    assert info.leads == %{0 => 0}
  end

  test "leaves a call marker with nothing before it for the parse to refuse" do
    write = edge("add_relationship", same_call: true)

    assert {:ok, %{"writes" => [^write]}, %{leads: leads}} =
             translate(batch([write]), steps([@delete_signed_by]))

    assert leads == %{}
  end

  test "drops a delete of a deleted type and refuses any other write of it" do
    op = %{op: :delete_entity, entity: @old_task}
    delete = %{"op" => "delete", "type" => @old_task_label, "id" => "1", "stamp" => 5}

    assert {:ok, %{"writes" => [_update]}, %{positions: [1]}} =
             translate(batch([delete, update(%{"stage" => "x"})]), steps([op]))

    for write <- [
          update(%{"stage" => "x"}, type: @old_task_label),
          edge("add_relationship", type: @old_task_label)
        ] do
      assert translate(batch([delete, write]), steps([op])) == {:rejected, 1, :deleted_type}
    end
  end

  test "refuses a write of a deleted type under the place its call starts at" do
    op = %{op: :delete_entity, entity: @old_task}

    writes = [
      update(%{"stage" => "x"}),
      edge("delete_relationship", type: @old_task_label),
      edge("add_relationship", type: @old_task_label, same_call: true)
    ]

    assert translate(batch(writes), steps([op])) == {:rejected, 1, :deleted_type}
  end

  test "drops a revocation of a deleted type's role and refuses a grant of it" do
    op = %{op: :delete_entity, entity: @old_task}

    assert {:ok, %{"writes" => []}, _info} =
             translate(batch([grant("delete", @old_task_label, "helper")]), steps([op]))

    assert translate(batch([grant("create", @old_task_label, "helper")]), steps([op])) ==
             {:rejected, 0, :deleted_role}
  end

  test "names nothing renamed for a type of a deleted type's name created after it" do
    ops = [
      %{op: :rename_attribute, entity: @old_task, from: :stage, to: :phase},
      %{op: :delete_entity, entity: @old_task},
      %{op: :rename_entity, from: Task, to: @old_task}
    ]

    write = update(%{"stage" => "x"})

    assert {:ok, %{"writes" => [translated]}, info} = translate(batch([write]), steps(ops))

    assert translated["type"] == @old_task_label
    assert info.names == %{}
  end

  test "drops a revocation of a deleted role of its own type and refuses a grant of it" do
    op = %{op: :delete_role, entity: Task, name: :helper}

    other = grant("delete", @old_task_label, "helper")

    assert {:ok, %{"writes" => [^other]}, %{positions: [1]}} =
             translate(batch([grant("delete", @label, "helper"), other]), steps([op]))

    assert translate(batch([other, grant("create", @label, "helper")]), steps([op])) ==
             {:rejected, 1, :deleted_role}
  end

  test "drops a revocation of a deleted global role and refuses a grant of it" do
    op = %{op: :delete_role, role: @old_role}
    label = "Hologram.Test.Fixtures.Role.OldRole"

    assert {:ok, %{"writes" => []}, _info} =
             translate(batch([grant("delete", @label, label)]), steps([op]))

    assert translate(batch([grant("create", @label, label)]), steps([op])) ==
             {:rejected, 0, :deleted_role}
  end

  test "drops every revocation from before the grant store was emptied and refuses every grant" do
    op = %{op: :delete_role_grants}

    assert {:ok, %{"writes" => [_update]}, _info} =
             translate(
               batch([grant("delete", @label, "helper"), update(%{"stage" => "x"})]),
               steps([op])
             )

    assert translate(batch([grant("create", @label, "helper")]), steps([op])) ==
             {:rejected, 0, :deleted_role}
  end

  test "leaves out a value of an attribute made server-only since, as the write spelled it" do
    ops = [
      @rename_stage,
      %{op: :change_attribute, entity: Task, name: :phase, changes: [server_only: true]}
    ]

    writes = [update(%{"stage" => "x", "signed_by" => "ann"}), update(%{"stage" => "y"})]

    assert {:ok, %{"writes" => [translated]}, info} = translate(batch(writes), steps(ops))

    assert translated["data"] == %{"signed_by" => "ann"}
    assert info.positions == [0]
    assert info.left_out == %{"0" => %{"stage" => "x"}, "1" => %{"stage" => "y"}}
  end

  test "leaves a value of an attribute server-only already at the batch's point for the parse" do
    [_made_server_only | later] =
      steps([
        %{op: :change_attribute, entity: Task, name: :stage, changes: [server_only: true]},
        %{op: :rename_attribute, entity: Task, from: :signed_by, to: :signer}
      ])

    write = update(%{"stage" => "x"})

    assert {:ok, %{"writes" => [^write]}, %{left_out: left_out}} =
             translate(batch([write]), later)

    assert left_out == %{}
  end

  test "refuses the first write the batch sent, whichever step refuses it" do
    ops = [
      %{op: :delete_entity, entity: @old_task},
      %{op: :delete_role, entity: Task, name: :helper}
    ]

    writes = [grant("create", @label, "helper"), update(%{"stage" => "x"}, type: @old_task_label)]

    assert translate(batch(writes), steps(ops)) == {:rejected, 0, :deleted_role}
  end

  @job Hologram.Test.Fixtures.Job.Module1
  @job_label "Hologram.Test.Fixtures.Job.Module1"

  @job_attributes [
    %{op: :add_attribute, entity: @job, name: :actor_id, type: :id, opts: [optional: true]},
    %{op: :add_attribute, entity: @job, name: :attempt, type: :integer, opts: []},
    %{op: :add_attribute, entity: @job, name: :error, type: :string, opts: [server_only: true]},
    %{op: :add_attribute, entity: @job, name: :run_as_server, type: :boolean, opts: []},
    %{op: :add_attribute, entity: @job, name: :scheduled_at, type: :datetime, opts: []}
  ]

  @job_status %{op: :add_attribute, entity: @job, name: :status, type: :string, opts: []}

  test "leaves a job's own framework field from the batch's point for the parse" do
    point =
      Model.fold(Model.empty(), [
        %{op: :create_entity, entity: @job},
        @job_status | @job_attributes
      ])

    write = update(%{"status" => "done"}, type: @job_label)

    assert {:ok, %{"writes" => [^write]}, %{left_out: left_out}} =
             translate(batch([write]), steps([%{op: :delete_role_grants}], point))

    assert left_out == %{}
  end

  test "leaves out a field of a type made a job since, which the framework now writes" do
    point = Model.fold(Model.empty(), [%{op: :create_entity, entity: @job}, @job_status])
    write = update(%{"status" => "done"}, type: @job_label)

    assert {:ok, %{"writes" => []}, %{left_out: left_out}} =
             translate(batch([write]), steps(@job_attributes, point))

    assert left_out == %{"0" => %{"status" => "done"}}
  end

  defp retype(name, type, entity \\ Task),
    do: %{op: :change_attribute, entity: entity, name: name, changes: [type: type]}

  test "casts a value of a retyped attribute at its step, so the steps after it read the cast" do
    ops = [retype(:stage, :integer), @rename_stage, %{retype(:phase, :float) | name: :phase}]

    assert {:ok, %{"writes" => [translated]}, _info} =
             translate(batch([update(%{"stage" => " 42 "})]), steps(ops))

    assert translated["data"] == %{"phase" => 42.0}
  end

  test "casts an enum value to its label" do
    assert {:ok, %{"writes" => [translated]}, _info} =
             translate(batch([update(%{"state" => "shut"})]), steps([retype(:state, :string)]))

    assert translated["data"] == %{"state" => "shut"}
  end

  test "refuses an enum value the attribute's values didn't hold" do
    assert translate(batch([update(%{"state" => "gone"})]), steps([retype(:state, :string)])) ==
             {:rejected, 0, %{state: [{:cast, :string}]}}
  end

  test "leaves out a value no cast took when a later step deletes its field" do
    ops = [retype(:stage, :integer), %{op: :delete_attribute, entity: Task, name: :stage}]
    writes = [update(%{"signed_by" => "ann"}), update(%{"stage" => "4x", "signed_by" => "bo"})]

    assert {:ok, %{"writes" => [_first, translated]}, info} =
             translate(batch(writes), steps(ops))

    assert translated["data"] == %{"signed_by" => "bo"}
    assert info.left_out == %{"1" => %{"stage" => "4x"}}
  end

  test "refuses a value no cast took when a field added since under its old name is deleted" do
    ops = [
      retype(:state, :string),
      %{op: :rename_attribute, entity: Task, from: :state, to: :status},
      %{op: :add_attribute, entity: Task, name: :state, type: :string, opts: []},
      %{op: :delete_attribute, entity: Task, name: :state}
    ]

    assert translate(batch([update(%{"state" => "gone"})]), steps(ops)) ==
             {:rejected, 0, %{state: [{:cast, :string}]}}
  end

  test "leaves a nil, and a write not carrying the retyped attribute, as they came" do
    writes = [update(%{"stage" => nil}), update(%{"signed_by" => "ann"})]

    assert {:ok, %{"writes" => ^writes}, _info} =
             translate(batch(writes), steps([retype(:stage, :integer)]))
  end

  test "refuses a value the cast refuses, naming the field as the write spelled it" do
    ops = [@rename_stage, retype(:phase, :integer)]
    writes = [update(%{"signed_by" => "ann"}), update(%{"stage" => "4x"})]

    assert translate(batch(writes), steps(ops)) == {:rejected, 1, %{stage: [{:cast, :integer}]}}
  end

  test "refuses a counter moved on an attribute no longer an integer" do
    model =
      Model.fold_op(@old_model, %{
        op: :add_attribute,
        entity: Task,
        name: :tally,
        type: :integer,
        opts: []
      })

    write = update(%{"tally" => 3}, deltas: %{"tally" => 1})

    assert translate(batch([write]), steps([retype(:tally, :float)], model)) ==
             {:rejected, 0, %{tally: [{:counter, :float}]}}
  end

  test "refuses the first write the batch sent that a cast refuses, under the place its call starts at" do
    call_entry =
      %{"stage" => "x"}
      |> update()
      |> Map.put("same_call", true)

    writes = [
      update(%{"signed_by" => "ann"}),
      call_entry,
      update(%{"stage" => "y"})
    ]

    assert translate(batch(writes), steps([retype(:stage, :integer)])) ==
             {:rejected, 0, %{stage: [{:cast, :integer}]}}
  end

  test "keeps each write at its place" do
    writes = [update(%{"stage" => "a"}), update(%{"stage" => "b"})]

    assert {:ok, _raw, %{positions: [0, 1]}} = translate(batch(writes), steps([@rename_stage]))
  end

  test "passes a malformed batch through for the parse to refuse" do
    raw = %{"model_hash" => "0ld", "writes" => "nope"}

    assert translate(raw, steps([@rename_stage])) ==
             {:ok, raw, %{leads: %{}, left_out: %{}, names: %{}, positions: []}}

    malformed = batch([1, %{"type" => 2}])

    assert {:ok, ^malformed, _info} = translate(malformed, steps([@rename_stage]))
  end
end
