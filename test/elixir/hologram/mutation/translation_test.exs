defmodule Hologram.Mutation.TranslationTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Mutation.Translation

  alias Hologram.Auth.RoleGrant
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Migration.Value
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
      "id" => Keyword.get(opts, :id, "1"),
      "data" => data,
      "based_on" => Keyword.get(opts, :based_on, %{}),
      "deltas" => Keyword.get(opts, :deltas),
      "stamp" => 5,
      "was" => Keyword.get(opts, :was)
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

  defp create(data, opts \\ []) do
    %{
      "op" => "create",
      "type" => Keyword.get(opts, :type, @label),
      "id" => Keyword.get(opts, :id, "1"),
      "data" => data,
      "stamp" => 5
    }
  end

  defp link(relationship, target_id) do
    %{
      "op" => "add_relationship",
      "type" => @label,
      "id" => "1",
      "relationship" => relationship,
      "target_id" => target_id
    }
  end

  defp joined_link(relationship, target_id) do
    relationship
    |> link(target_id)
    |> Map.put("same_call", true)
  end

  defp add(name, type, opts),
    do: %{op: :add_attribute, entity: Task, name: name, type: type, opts: opts, line: 1}

  defp computed(term), do: %Value{term: term}

  defp delete(name), do: %{op: :delete_attribute, entity: Task, name: name}

  test "fills an old create with a constant backfill and leaves an old update as it came" do
    writes = [create(%{"stage" => "a"}), update(%{"stage" => "b"})]
    ops = [add(:tier, :string, backfill: "basic")]

    assert {:ok, %{"writes" => [created, updated]}, info} = translate(batch(writes), steps(ops))

    assert created["data"] == %{"stage" => "a", "tier" => "basic"}
    assert updated == Enum.at(writes, 1)
    assert info.left_out == %{}
  end

  test "fills an old create from its own values, as the model at the op names them" do
    ops = [
      @rename_stage,
      add(:title, :string, backfill: computed({:concat, [name: [:phase], value: "!"]}))
    ]

    assert {:ok, %{"writes" => [created]}, _info} =
             translate(batch([create(%{"stage" => "draft"})]), steps(ops))

    assert created["data"] == %{"phase" => "draft", "title" => "draft!"}
  end

  test "fills an old create with what an Elixir fn backfill returns" do
    ops = [add(:title, :string, backfill: computed({:function, String, :upcase, [:stage]}))]

    assert {:ok, %{"writes" => [created]}, _info} =
             translate(batch([create(%{"stage" => "draft"})]), steps(ops))

    assert created["data"]["title"] == "DRAFT"
  end

  test "refuses an old create whose fill raises" do
    ops = [add(:size, :integer, backfill: computed({:function, String, :to_integer, [:stage]}))]

    assert translate(batch([create(%{"stage" => "many"})]), steps(ops)) ==
             {:rejected, 0, :unfillable}
  end

  test "fills an old create with the declared default of a required attribute added since" do
    ops = [
      add(:level, :integer, default: 3),
      add(:rank, :integer, default: 1, optional: true),
      add(:mood, :enum, values: [:calm, :busy], default: :calm)
    ]

    assert {:ok, %{"writes" => [created]}, _info} = translate(batch([create(%{})]), steps(ops))

    assert created["data"] == %{"level" => 3, "mood" => "calm"}
  end

  test "fills a nil an old create or update sets an attribute made required since to" do
    model = Model.fold_op(@old_model, add(:memo, :string, optional: true))

    tighten = %{
      op: :change_attribute,
      entity: Task,
      line: 1,
      name: :memo,
      changes: [optional: false, backfill: computed({:name, [:stage]})]
    }

    writes = [
      create(%{"stage" => "a", "memo" => nil}),
      update(%{"stage" => "b", "memo" => nil}, based_on: %{"memo" => 2}),
      update(%{"stage" => "c"}),
      create(%{"stage" => "d", "memo" => "kept"}, id: "2")
    ]

    assert {:ok, %{"writes" => [created, updated, untouched, kept]}, _info} =
             translate(batch(writes), steps([tighten], model))

    assert created["data"]["memo"] == "a"
    assert updated["data"]["memo"] == "b"
    assert updated["based_on"] == %{}
    assert untouched == Enum.at(writes, 2)
    assert kept == Enum.at(writes, 3)
  end

  test "counts the links the batch adds to an old create for a count of its own to-many" do
    ops = [add(:tag_count, :integer, backfill: computed({:count, {:relationship, [:tags]}}))]
    writes = [create(%{}), link("tags", "7"), link("tags", "8"), link("board", "9")]

    assert {:ok, %{"writes" => [created | _links]}, _info} = translate(batch(writes), steps(ops))

    assert created["data"]["tag_count"] == 2
  end

  test "splits an old update of a field deleted since into the fields filled from it" do
    part = fn position ->
      computed({:at, {:split, {:name, [:stage]}, {:value, " "}}, {:value, position}})
    end

    ops = [
      add(:first, :string, backfill: part.(0)),
      add(:last, :string, backfill: part.(1)),
      delete(:stage)
    ]

    writes = [
      update(%{"stage" => "Ada Lovelace"}, based_on: %{"stage" => 3}),
      update(%{"signed_by" => "ann"})
    ]

    assert {:ok, %{"writes" => [split, untouched]}, info} = translate(batch(writes), steps(ops))

    assert split["data"] == %{"first" => "Ada", "last" => "Lovelace"}
    assert split["based_on"] == %{}
    assert split["stamp"] == 5
    assert untouched["data"] == %{"signed_by" => "ann"}
    assert info.left_out == %{}
  end

  test "merges an old update of the fields deleted since into the field filled from them" do
    ops = [
      add(:credit, :string,
        backfill: computed({:concat, [name: [:stage], value: " by ", name: [:signed_by]]})
      ),
      delete(:stage),
      delete(:signed_by)
    ]

    writes = [update(%{"stage" => "draft", "signed_by" => "ann"})]

    assert {:ok, %{"writes" => [merged]}, info} = translate(batch(writes), steps(ops))

    assert merged["data"] == %{"credit" => "draft by ann"}
    assert info.left_out == %{}
  end

  test "leaves out the values of an old update whose fill reads a field gone since it doesn't carry" do
    ops = [
      add(:credit, :string,
        backfill: computed({:concat, [name: [:stage], value: " by ", name: [:signed_by]]})
      ),
      delete(:stage),
      delete(:signed_by)
    ]

    assert {:ok, %{"writes" => []}, info} =
             translate(batch([update(%{"stage" => "draft"})]), steps(ops))

    assert info.left_out == %{"0" => %{"stage" => "draft"}}
  end

  test "refuses an old create whose fill reads a field of another row gone since" do
    model = Model.fold_op(@old_model, %{add(:title, :string, []) | entity: Label})

    ops = [
      add(:board_title, :string, backfill: computed({:name, [:board, :title]})),
      %{delete(:title) | entity: Label}
    ]

    writes = [update(%{"stage" => "a"}), create(%{"board_id" => "9"})]

    assert translate(batch(writes), steps(ops, model)) == {:rejected, 1, :unfillable}
  end

  test "fills a nil an old create sets an attribute made required since to with its declared default" do
    model = Model.fold_op(@old_model, add(:memo, :string, optional: true))

    tighten = %{
      op: :change_attribute,
      entity: Task,
      line: 1,
      name: :memo,
      changes: [optional: false, default: "none"]
    }

    assert {:ok, %{"writes" => [created]}, _info} =
             translate(batch([create(%{"memo" => nil})]), steps([tighten], model))

    assert created["data"]["memo"] == "none"
  end

  test "counts only the links the batch leaves on an old create" do
    ops = [add(:tag_count, :integer, backfill: computed({:count, {:relationship, [:tags]}}))]
    unlink = %{link("tags", "7") | "op" => "delete_relationship"}
    writes = [create(%{}), link("tags", "7"), link("tags", "8"), unlink]

    assert {:ok, %{"writes" => [created | _edges]}, _info} = translate(batch(writes), steps(ops))

    assert created["data"]["tag_count"] == 1
  end

  test "answers nothing for a field filled on an old create and deleted since" do
    ops = [add(:copy, :string, backfill: computed({:name, [:stage]})), delete(:copy)]

    assert {:ok, %{"writes" => [created]}, info} =
             translate(batch([create(%{"stage" => "a"})]), steps(ops))

    assert created["data"] == %{"stage" => "a"}
    assert info.left_out == %{}
  end

  test "answers the value an old create sent under a name a filled field took since" do
    ops = [
      @rename_stage,
      add(:stage, :string, backfill: "x"),
      %{delete(:phase) | name: :phase}
    ]

    assert {:ok, %{"writes" => [created]}, info} =
             translate(batch([create(%{"stage" => "draft"})]), steps(ops))

    assert created["data"] == %{"stage" => "x"}
    assert info.left_out == %{"0" => %{"stage" => "draft"}}
  end

  test "refuses an old create whose Elixir fn backfill returns what the field can't hold" do
    ops = [add(:due, :date, backfill: computed({:function, String, :upcase, [:stage]}))]

    assert translate(batch([create(%{"stage" => "soon"})]), steps(ops)) ==
             {:rejected, 0, :unfillable}
  end

  test "leaves out the values of an old update whose split raises" do
    ops = [
      add(:size, :integer, backfill: computed({:function, String, :to_integer, [:stage]})),
      delete(:stage)
    ]

    assert {:ok, %{"writes" => []}, info} =
             translate(batch([update(%{"stage" => "many"})]), steps(ops))

    assert info.left_out == %{"0" => %{"stage" => "many"}}
  end

  defp widen(name, target \\ Label), do: change_relationship(name, type: [target])

  defp change_relationship(name, changes),
    do: %{op: :change_relationship, entity: Task, name: name, changes: changes}

  test "turns an old create setting a to-one widened since into the create and a link" do
    writes = [create(%{"board_id" => "7", "stage" => "a"}), update(%{"stage" => "b"})]

    assert {:ok, %{"writes" => [created, link, updated]}, info} =
             translate(batch(writes), steps([widen(:board)]))

    assert created == create(%{"stage" => "a"})
    assert link == link("board", "7")
    assert updated == Enum.at(writes, 1)

    assert info == %{
             leads: %{},
             left_out: %{},
             names: %{
               "0" => %{"board" => "board_id"},
               "1" => %{"board" => "board_id"}
             },
             positions: [0, 0, 1]
           }
  end

  test "turns an old update setting a to-one widened since into the update and a link of its call" do
    writes = [
      update(%{"board_id" => "7", "stage" => "a"}, based_on: %{"board_id" => 2, "stage" => 3}),
      edge("add_relationship", same_call: true)
    ]

    assert {:ok, %{"writes" => [updated, link, follower]}, info} =
             translate(batch(writes), steps([widen(:board)]))

    assert updated["data"] == %{"stage" => "a"}
    assert updated["based_on"] == %{"stage" => 3}
    assert link == joined_link("board", "7")
    assert follower == Enum.at(writes, 1)
    assert info.positions == [0, 0, 1]
    assert info.left_out == %{}
  end

  test "turns an old update setting only a to-one widened since into the link alone" do
    writes = [
      update(%{"stage" => "a"}),
      update(%{"board_id" => "7"}),
      edge("add_relationship", same_call: true)
    ]

    assert {:ok, %{"writes" => [_updated, link, follower]}, info} =
             translate(batch(writes), steps([widen(:board)]))

    assert link == link("board", "7")
    assert follower == Enum.at(writes, 2)
    assert info.positions == [0, 1, 2]
    assert info.leads == %{}
    assert info.left_out == %{}
  end

  test "keeps the update of a link whose amounts still move" do
    write = update(%{"board_id" => "7"}, deltas: %{"tally" => 1})

    assert {:ok, %{"writes" => [updated, link]}, _info} =
             translate(batch([write]), steps([widen(:board)]))

    assert updated["deltas"] == %{"tally" => 1}
    assert link["same_call"] == true
  end

  test "drops an old update emptied by a later step, its link opening the call" do
    write = update(%{"board_id" => "7", "stage" => "a"})

    assert {:ok, %{"writes" => [link]}, info} =
             translate(batch([write]), steps([widen(:board), delete(:stage)]))

    assert link == link("board", "7")
    assert info.positions == [0]
    assert info.left_out == %{"0" => %{"stage" => "a"}}
  end

  test "turns an old update setting only two to-ones widened since into the links of one call" do
    board_2 = %{op: :add_relationship, entity: Task, name: :board_2, type: Label, opts: []}
    model = Model.fold_op(@old_model, board_2)
    write = update(%{"board_id" => "7", "board_2_id" => "8"})

    assert {:ok, %{"writes" => [first, second]}, info} =
             translate(batch([write]), steps([widen(:board), widen(:board_2)], model))

    assert first == link("board_2", "8")
    assert second == joined_link("board", "7")
    assert info.positions == [0, 0]
  end

  test "leaves out the nil an old write sets a to-one widened since to" do
    writes = [
      create(%{"board_id" => nil, "stage" => "a"}),
      update(%{"board_id" => nil, "stage" => "b"}),
      update(%{"board_id" => nil}, based_on: %{"board_id" => 2})
    ]

    assert {:ok, %{"writes" => [created, updated]}, info} =
             translate(batch(writes), steps([widen(:board)]))

    assert created["data"] == %{"stage" => "a"}
    assert updated["data"] == %{"stage" => "b"}
    assert info.positions == [0, 1]

    assert info.left_out == %{"1" => %{"board_id" => nil}, "2" => %{"board_id" => nil}}
  end

  test "leaves out no nil an old create sent of a deleted or withheld field" do
    ops = [
      @rename_stage,
      delete(:phase),
      %{
        op: :change_attribute,
        entity: Task,
        name: :signed_by,
        changes: [server_only: true]
      }
    ]

    writes = [
      create(%{"signed_by" => nil, "stage" => nil}),
      create(%{"signed_by" => "ann", "stage" => nil}),
      update(%{"signed_by" => nil, "stage" => nil, "state" => "open"})
    ]

    assert {:ok, %{"writes" => [created, _created, updated]}, info} =
             translate(batch(writes), steps(ops))

    assert created["data"] == %{}
    assert updated["data"] == %{"state" => "open"}

    assert info.left_out == %{
             "1" => %{"signed_by" => "ann"},
             "2" => %{"signed_by" => nil, "stage" => nil}
           }
  end

  test "judges the nil an old create sent by the value it sent, not by what a fill made of it" do
    ops = [
      %{
        op: :change_attribute,
        entity: Task,
        name: :stage,
        changes: [optional: false, backfill: "filled"],
        line: 1
      },
      delete(:stage)
    ]

    model =
      Model.fold_op(@old_model, %{
        op: :change_attribute,
        entity: Task,
        name: :stage,
        changes: [optional: true]
      })

    assert {:ok, %{"writes" => [created]}, info} =
             translate(batch([create(%{"stage" => nil})]), steps(ops, model))

    assert created["data"] == %{}
    assert info.left_out == %{}
  end

  defp removal(relationship, target_id),
    do: %{link(relationship, target_id) | "op" => "delete_relationship"}

  defp joined_removal(relationship, target_id) do
    relationship
    |> removal(target_id)
    |> Map.put("same_call", true)
  end

  test "turns an old update moving a to-one widened since into the link and the removal of its call" do
    writes = [
      update(%{"board_id" => "8", "stage" => "a"},
        based_on: %{"board_id" => 2},
        was: %{"board_id" => "7"}
      ),
      edge("add_relationship", same_call: true)
    ]

    assert {:ok, %{"writes" => [updated, link, removal, follower]}, info} =
             translate(batch(writes), steps([widen(:board)]))

    assert updated["data"] == %{"stage" => "a"}
    assert updated["based_on"] == %{}
    assert updated["was"] == %{}
    assert link == joined_link("board", "8")
    assert removal == joined_removal("board", "7")
    assert follower == Enum.at(writes, 1)

    assert info == %{
             leads: %{},
             left_out: %{},
             names: %{"0" => %{"board" => "board_id"}, "1" => %{"board" => "board_id"}},
             positions: [0, 0, 0, 1]
           }
  end

  test "turns an old update only moving a to-one widened since into the link leading the removal" do
    write = update(%{"board_id" => "8"}, was: %{"board_id" => "7"})

    assert {:ok, %{"writes" => [link, removal]}, info} =
             translate(batch([write]), steps([widen(:board)]))

    assert link == link("board", "8")
    assert removal == joined_removal("board", "7")
    assert info.leads == %{}
    assert info.positions == [0, 0]
  end

  test "turns an old update clearing a to-one widened since into the removal" do
    writes = [
      update(%{"board_id" => nil}, was: %{"board_id" => "7"}),
      edge("add_relationship", same_call: true),
      update(%{"board_id" => nil, "stage" => "a"}, was: %{"board_id" => "8"})
    ]

    assert {:ok, %{"writes" => [removal_1, follower, updated, removal_2]}, info} =
             translate(batch(writes), steps([widen(:board)]))

    assert removal_1 == removal("board", "7")
    assert follower == Enum.at(writes, 1)
    assert updated["data"] == %{"stage" => "a"}
    assert removal_2 == joined_removal("board", "8")
    assert info.leads == %{}
    assert info.left_out == %{}
    assert info.positions == [0, 1, 2, 2]
  end

  test "removes no target an old update of a to-one widened since doesn't move it off" do
    writes = [
      update(%{"board_id" => "7"}, was: %{"board_id" => "7"}),
      update(%{"board_id" => "7"}, was: %{"board_id" => nil}),
      update(%{"board_id" => nil}, was: %{"board_id" => nil})
    ]

    assert {:ok, %{"writes" => [link_1, link_2]}, info} =
             translate(batch(writes), steps([widen(:board)]))

    assert link_1 == link("board", "7")
    assert link_2 == link("board", "7")
    assert info.left_out == %{}
    assert info.positions == [0, 1]
  end

  test "keeps the writes joined to an old update clearing a to-one widened since that held nothing" do
    writes = [
      update(%{"board_id" => nil}, was: %{"board_id" => nil}),
      edge("add_relationship", same_call: true)
    ]

    assert {:ok, %{"writes" => [follower]}, info} =
             translate(batch(writes), steps([widen(:board)]))

    assert follower == edge("add_relationship")
    assert info.leads == %{0 => 0}
    assert info.positions == [1]
  end

  test "moves the link of a to-one widened since with each old update of a batch moving it" do
    writes = [
      create(%{"board_id" => "7"}),
      update(%{"board_id" => "8"}, was: %{"board_id" => "7"}),
      update(%{"board_id" => "9"}, was: %{"board_id" => "8"})
    ]

    assert {:ok, %{"writes" => [_created | edges]}, _info} =
             translate(batch(writes), steps([widen(:board)]))

    assert edges == [
             link("board", "7"),
             link("board", "8"),
             joined_removal("board", "7"),
             link("board", "9"),
             joined_removal("board", "8")
           ]
  end

  test "takes the previous target of a to-one through the renames before and after its widen" do
    ops = [
      %{op: :rename_relationship, entity: Task, from: :board, to: :panel},
      %{op: :rename_relationship, entity: Task, from: :panel, to: :pane},
      widen(:pane),
      %{op: :rename_relationship, entity: Task, from: :pane, to: :sheets}
    ]

    write = update(%{"board_id" => "8"}, was: %{"board_id" => "7"})

    assert {:ok, %{"writes" => [link, removal]}, info} = translate(batch([write]), steps(ops))

    assert link == link("sheets", "8")
    assert removal == joined_removal("sheets", "7")
    assert info.names == %{"0" => %{"sheets" => "board_id"}}

    assert {:ok, %{"writes" => [renamed]}, _info} =
             translate(batch([write]), steps(Enum.take(ops, 2)))

    assert renamed["data"] == %{"pane_id" => "8"}
    assert renamed["was"] == %{"pane_id" => "7"}
  end

  test "takes the previous target of a to-one with the field when it's deleted" do
    delete_board = %{op: :delete_relationship, entity: Task, name: :board}

    writes = [
      update(%{"board_id" => "8", "stage" => "a"}, was: %{"board_id" => "7"}),
      update(%{"board_id" => nil}, was: %{"board_id" => "7"})
    ]

    assert {:ok, %{"writes" => [updated]}, info} =
             translate(batch(writes), steps([delete_board]))

    assert updated["data"] == %{"stage" => "a"}
    assert updated["was"] == %{}
    assert info.left_out == %{"0" => %{"board_id" => "8"}, "1" => %{"board_id" => nil}}
  end

  test "leaves out what an old update set a to-one widened and deleted since to, not what it was" do
    ops = [widen(:board), %{op: :delete_relationship, entity: Task, name: :board}]

    writes = [
      update(%{"board_id" => "8"}, was: %{"board_id" => "7"}),
      update(%{"board_id" => nil}, was: %{"board_id" => "7"}),
      update(%{"board_id" => nil, "stage" => "a"}, was: %{"board_id" => nil})
    ]

    assert {:ok, %{"writes" => [updated]}, info} = translate(batch(writes), steps(ops))

    assert updated["data"] == %{"stage" => "a"}
    assert info.left_out == %{"0" => %{"board_id" => "8"}, "1" => %{"board_id" => nil}}
  end

  test "leaves out no nil of a to-one widened and deleted since that a fill read" do
    ops = [
      %{
        op: :add_relationship,
        entity: Task,
        line: 1,
        name: :owner,
        type: Label,
        opts: [optional: true, backfill: computed({:name, [:board_id]})]
      },
      widen(:board),
      %{op: :delete_relationship, entity: Task, name: :board}
    ]

    write = update(%{"board_id" => nil}, was: %{"board_id" => "7"})

    assert {:ok, %{"writes" => [updated]}, info} = translate(batch([write]), steps(ops))

    assert updated["data"] == %{"owner_id" => nil}
    assert info.left_out == %{}
  end

  test "links an old update's nil filled since to what it was filled with, off its previous target" do
    model = Model.fold_op(@old_model, change_relationship(:board, optional: true))

    tighten =
      :board
      |> change_relationship(optional: false, backfill: "9")
      |> Map.put(:line, 1)

    write = update(%{"board_id" => nil}, was: %{"board_id" => "7"})

    assert {:ok, %{"writes" => [link, removal]}, info} =
             translate(batch([write]), steps([tighten, widen(:board)], model))

    assert link == link("board", "9")
    assert removal == joined_removal("board", "7")
    assert info.left_out == %{}
  end

  test "refuses an old update moving a to-one widened since of a type deleted since" do
    writes = [
      update(%{"stage" => "a"}, type: @old_task_label),
      update(%{"board_id" => "8", "stage" => "a"}, was: %{"board_id" => "7"})
    ]

    assert translate(batch(writes), steps([widen(:board), %{op: :delete_entity, entity: Task}])) ==
             {:rejected, 1, :deleted_type}
  end

  test "keeps the previous target of a to-one an old update sets that isn't widened" do
    board_2 = %{op: :add_relationship, entity: Task, name: :board_2, type: Label, opts: []}
    model = Model.fold_op(@old_model, board_2)

    write =
      update(%{"board_id" => "8", "board_2_id" => "6"},
        was: %{"board_id" => "7", "board_2_id" => "5"}
      )

    assert {:ok, %{"writes" => [updated, _link, _removal]}, _info} =
             translate(batch([write]), steps([widen(:board)], model))

    assert updated["data"] == %{"board_2_id" => "6"}
    assert updated["was"] == %{"board_2_id" => "5"}
  end

  test "leaves malformed previous targets for the parse to refuse" do
    delete_board = %{op: :delete_relationship, entity: Task, name: :board}
    rename_board = %{op: :rename_relationship, entity: Task, from: :board, to: :panel}

    for was <- ["nope", 5, ["board_id"], %{"stage" => "7"}, %{"tags_id" => "7"}, %{1 => 2}],
        ops <- [
          [widen(:board)],
          [widen(:board), delete(:stage)],
          [delete_board],
          [rename_board, widen(:panel)]
        ] do
      write = update(%{"board_id" => nil}, was: was)

      assert {:ok, %{"writes" => [%{"op" => "update", "was" => ^was}]}, _info} =
               translate(batch([write]), steps(ops))
    end
  end

  test "leaves a previous target no update setting the reference carries for the parse to refuse" do
    delete_board = %{op: :delete_relationship, entity: Task, name: :board}
    not_setting = update(%{"stage" => "a"}, was: %{"board_id" => "7"})

    for op <- [widen(:board), delete_board, delete(:stage)] do
      assert {:ok, %{"writes" => [%{"op" => "update", "was" => %{"board_id" => "7"}}]}, _info} =
               translate(batch([not_setting]), steps([op]))
    end

    created =
      %{"board_id" => "8"}
      |> create()
      |> Map.put("was", %{"board_id" => "7"})

    assert {:ok, %{"writes" => [%{"op" => "create", "was" => %{"board_id" => "7"}}, _link]},
            _info} =
             translate(batch([created]), steps([widen(:board)]))
  end

  test "leaves a previous target neither text nor nil for the parse to refuse" do
    delete_board = %{op: :delete_relationship, entity: Task, name: :board}
    write = update(%{"board_id" => nil}, was: %{"board_id" => 5})

    for op <- [widen(:board), delete_board] do
      assert {:ok, %{"writes" => [%{"op" => "update", "was" => %{"board_id" => 5}} | _edges]},
              _info} = translate(batch([write]), steps([op]))
    end
  end

  test "turns an old update moving two to-ones widened since into the edges of one call" do
    board_2 = %{op: :add_relationship, entity: Task, name: :board_2, type: Label, opts: []}
    model = Model.fold_op(@old_model, board_2)

    write =
      update(%{"board_id" => "8", "board_2_id" => nil},
        was: %{"board_id" => "7", "board_2_id" => "5"}
      )

    assert {:ok, %{"writes" => edges}, info} =
             translate(batch([write]), steps([widen(:board), widen(:board_2)], model))

    assert edges == [
             removal("board_2", "5"),
             joined_link("board", "8"),
             joined_removal("board", "7")
           ]

    assert info.leads == %{}
    assert info.positions == [0, 0, 0]
  end

  test "takes the revision of a to-one widened since from an old delete" do
    write = %{
      "op" => "delete",
      "type" => @label,
      "id" => "1",
      "based_on" => %{"board_id" => 2, "stage" => 3},
      "stamp" => 5
    }

    assert {:ok, %{"writes" => [deleted]}, info} =
             translate(batch([write]), steps([widen(:board)]))

    assert deleted["based_on"] == %{"stage" => 3}
    assert info.left_out == %{}
  end

  test "names the reference field for a relationship renamed before and after it was widened" do
    ops = [
      %{op: :rename_relationship, entity: Task, from: :board, to: :panel},
      widen(:panel),
      %{op: :rename_relationship, entity: Task, from: :panel, to: :sheets}
    ]

    assert {:ok, %{"writes" => [link]}, info} =
             translate(batch([update(%{"board_id" => "7"})]), steps(ops))

    assert link == link("sheets", "7")
    assert info.names == %{"0" => %{"sheets" => "board_id"}}
  end

  test "leaves out a reference an old write set of a relationship widened and deleted since" do
    ops = [
      %{op: :rename_relationship, entity: Task, from: :board, to: :panel},
      widen(:panel),
      %{op: :delete_relationship, entity: Task, name: :panel}
    ]

    writes = [update(%{"board_id" => "7"}), create(%{"board_id" => "8", "stage" => "a"}, id: "2")]

    assert {:ok, %{"writes" => [created]}, info} = translate(batch(writes), steps(ops))

    assert created["data"] == %{"stage" => "a"}
    assert info.names == %{}

    assert info.left_out == %{"0" => %{"board_id" => "7"}, "1" => %{"board_id" => "8"}}
  end

  test "links an old create to what a to-one added and widened since was filled with" do
    add_owner = %{
      op: :add_relationship,
      entity: Task,
      line: 1,
      name: :owner,
      type: Label,
      opts: [backfill: computed({:name, [:board_id]})]
    }

    writes = [create(%{"board_id" => "7"})]

    assert {:ok, %{"writes" => [created, link]}, _info} =
             translate(batch(writes), steps([add_owner, widen(:owner)]))

    assert created["data"] == %{"board_id" => "7"}
    assert link == link("owner", "7")

    # The write sent nothing for it, so nothing of the write's goes with it.
    delete_owner = %{op: :delete_relationship, entity: Task, name: :owner}

    assert {:ok, %{"writes" => [_created]}, info} =
             translate(batch(writes), steps([add_owner, widen(:owner), delete_owner]))

    assert info.left_out == %{}
  end

  test "relabels the link of an old write whose type is renamed after a widen" do
    new_task = Hologram.Test.Fixtures.Policy.NewTask
    ops = [widen(:board), %{op: :rename_entity, from: Task, to: new_task}]

    assert {:ok, %{"writes" => [created, link]}, _info} =
             translate(batch([create(%{"board_id" => "7"})]), steps(ops))

    assert created["type"] == inspect(new_task)
    assert link["type"] == inspect(new_task)
  end

  test "keeps the reference an old write sets of a to-one retargeted or made optional since" do
    writes = [update(%{"board_id" => "7"})]

    ops = [
      change_relationship(:board, type: Task),
      change_relationship(:board, optional: true)
    ]

    assert {:ok, %{"writes" => ^writes}, %{positions: [0]}} =
             translate(batch(writes), steps(ops))
  end

  test "leaves a call marker on an old update, its reference linked, for the parse to refuse" do
    write = update(%{"board_id" => "7"})
    marked = Map.put(write, "same_call", true)

    assert {:ok, %{"writes" => [_lead, %{"op" => "update", "same_call" => true}, _link]}, _info} =
             translate(batch([update(%{"stage" => "a"}), marked]), steps([widen(:board)]))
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
