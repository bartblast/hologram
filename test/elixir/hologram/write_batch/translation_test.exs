defmodule Hologram.WriteBatch.TranslationTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.WriteBatch.Translation

  alias Hologram.Auth.RoleGrant
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Entity.Validator
  alias Hologram.Migration.History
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
               %{op: :create_entity_type, entity_type: Label},
               %{op: :create_entity_type, entity_type: Task},
               %{op: :create_entity_type, entity_type: @old_task},
               %{op: :add_attribute, entity_type: Task, name: :stage, type: :string, opts: []},
               %{
                 op: :add_attribute,
                 entity_type: Task,
                 name: :signed_by,
                 type: :string,
                 opts: []
               },
               %{
                 op: :add_attribute,
                 entity_type: Task,
                 name: :state,
                 type: :enum,
                 opts: [values: [:open, :shut]]
               },
               %{
                 op: :add_attribute,
                 entity_type: @old_task,
                 name: :stage,
                 type: :string,
                 opts: []
               },
               %{op: :add_relationship, entity_type: Task, name: :board, type: Label, opts: []},
               %{op: :add_relationship, entity_type: Task, name: :tags, type: [Label], opts: []},
               %{op: :add_role, entity_type: Task, name: :helper, opts: []},
               %{op: :add_role, entity_type: @old_task, name: :helper, opts: []},
               %{op: :create_role, role: @old_role, opts: []}
             ])

  # The steps from the old model, each with the model before and after it, and as a chunk of its own.
  defp steps(ops, model \\ @old_model) do
    {steps, _model} =
      Enum.map_reduce(ops, model, fn op, pre_model ->
        post_model = Model.fold_op(pre_model, op)

        {{op, pre_model, post_model, post_model}, post_model}
      end)

    steps
  end

  defp translate(raw, steps), do: translate(raw, steps, nil)

  defp batch(writes), do: %{"data_model_digest" => "0ld", "seq" => 1, "writes" => writes}

  defp update(new_data, opts \\ []) do
    %{
      "op" => "update",
      "entity_type" => Keyword.get(opts, :type, @label),
      "entity_id" => Keyword.get(opts, :id, "1"),
      "new_data" => new_data,
      "base_revisions" => Keyword.get(opts, :base_revisions, %{}),
      "attribute_ops" => Keyword.get(opts, :attribute_ops),
      "stamp" => 5,
      "old_data" => Keyword.get(opts, :old_data)
    }
  end

  defp row_delete(base_revisions, opts \\ []) do
    %{
      "op" => "delete",
      "entity_type" => Keyword.get(opts, :type, @label),
      "entity_id" => "1",
      "base_revisions" => base_revisions,
      "stamp" => 5
    }
  end

  @rename_stage %{op: :rename_attribute, entity_type: Task, from: :stage, to: :phase}

  @rename_old_task %{
    op: :rename_entity_type,
    from: @old_task,
    to: Hologram.Test.Fixtures.Policy.NewTask
  }

  # A grant as a browser sends it, under the id its labels derive.
  defp grant(op, entity_type, role, opts \\ []) do
    user_id = Entity.generate_id()
    entity_id = Entity.generate_id()

    %{
      "op" => op,
      "entity_type" => @grant_label,
      "entity_id" =>
        Keyword.get_lazy(opts, :id, fn ->
          RoleGrant.derive_id_from_labels(user_id, entity_type, entity_id, role)
        end),
      grant_part(op) => %{
        "entity_id" => entity_id,
        "entity_type" => entity_type,
        "role" => role,
        "user_id" => user_id
      },
      "stamp" => 5
    }
  end

  # A grant's create carries it as new values and a revocation as old ones.
  defp grant_part("create"), do: "new_data"

  defp grant_part("delete"), do: "old_data"

  defp derived_id(%{"op" => op} = write) do
    grant = write[grant_part(op)]

    RoleGrant.derive_id_from_labels(
      grant["user_id"],
      grant["entity_type"],
      grant["entity_id"],
      grant["role"]
    )
  end

  test "renames an attribute in a write's values, amounts and revisions" do
    write =
      update(%{"stage" => "review"},
        base_revisions: %{"stage" => 3},
        attribute_ops: %{"stage" => %{"increment" => 1}}
      )

    assert {:ok, %{"writes" => [translated]} = raw, info} =
             translate(batch([write]), steps([@rename_stage]))

    assert translated["new_data"] == %{"phase" => "review"}
    assert translated["attribute_ops"] == %{"phase" => %{"increment" => 1}}
    assert translated["base_revisions"] == %{"phase" => 3}
    assert translated["stamp"] == 5
    assert raw["data_model_digest"] == "0ld"

    assert info == %{
             filled: %{},
             holds: %{},
             late_edits: [],
             leads: %{},
             logged: %{},
             logs_elsewhere?: false,
             made: %{},
             made_for: %{},
             moved: %{},
             names: %{"0" => %{"phase" => "stage"}},
             next_ways: %{},
             positions: [0],
             settled: %{},
             superseded: %{},
             unchanged: %{},
             untranslated_values: %{},
             unwritten: %{},
             ways: nil
           }
  end

  test "keeps the writer's copy" do
    raw =
      [update(%{"stage" => "x"})]
      |> batch()
      |> Map.put("copy", "c1.abc")

    assert {:ok, %{"copy" => "c1.abc"}, _info} = translate(raw, steps([@rename_stage]))
  end

  test "keeps the batches whose answers the writer had" do
    raw =
      [update(%{"stage" => "x"})]
      |> batch()
      |> Map.put("answered_through", 3)

    assert {:ok, %{"answered_through" => 3}, _info} = translate(raw, steps([@rename_stage]))
  end

  test "follows a chain of renames to the name the write spelled" do
    ops = [@rename_stage, %{op: :rename_attribute, entity_type: Task, from: :phase, to: :step}]

    assert {:ok, %{"writes" => [translated]}, info} =
             translate(batch([update(%{"stage" => "x"})]), steps(ops))

    assert translated["new_data"] == %{"step" => "x"}
    assert info.names == %{"0" => %{"step" => "stage"}}
  end

  test "maps nothing for an attribute renamed and back" do
    ops = [@rename_stage, %{op: :rename_attribute, entity_type: Task, from: :phase, to: :stage}]

    assert {:ok, %{"writes" => [translated]}, info} =
             translate(batch([update(%{"stage" => "x"})]), steps(ops))

    assert translated["new_data"] == %{"stage" => "x"}
    assert info.names == %{}
  end

  test "names a renamed field for a write of its type that doesn't carry it" do
    assert {:ok, %{"writes" => [translated]}, info} =
             translate(batch([update(%{"signed_by" => "ann"})]), steps([@rename_stage]))

    assert translated["new_data"] == %{"signed_by" => "ann"}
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
    op = %{op: :rename_relationship, entity_type: Task, from: :board, to: :project}
    write = update(%{"board_id" => "7"}, base_revisions: %{"board_id" => 2})

    assert {:ok, %{"writes" => [translated]}, info} = translate(batch([write]), steps([op]))

    assert translated["new_data"] == %{"project_id" => "7"}
    assert translated["base_revisions"] == %{"project_id" => 2}
    assert info.names == %{"0" => %{"project" => "board", "project_id" => "board_id"}}
  end

  test "renames a to-many in the edges naming it" do
    op = %{op: :rename_relationship, entity_type: Task, from: :tags, to: :labels}

    edge = %{
      "op" => "add_relationship",
      "entity_type" => @label,
      "entity_id" => "1",
      "relationship" => "tags",
      "stamp" => 5,
      "target_id" => "2"
    }

    assert {:ok, %{"writes" => [translated]}, info} = translate(batch([edge]), steps([op]))

    assert translated == %{edge | "relationship" => "labels"}
    assert info.names == %{"0" => %{"labels" => "tags"}}
  end

  test "relabels a write of a renamed type and keeps what its fields were called" do
    ops = [
      %{op: :rename_attribute, entity_type: @old_task, from: :stage, to: :phase},
      @rename_old_task
    ]

    write = update(%{"stage" => "x"}, type: @old_task_label)

    assert {:ok, %{"writes" => [translated]}, info} = translate(batch([write]), steps(ops))

    assert translated == %{
             write
             | "entity_type" => "Hologram.Test.Fixtures.Policy.NewTask",
               "new_data" => %{"phase" => "x"}
           }

    assert info.names == %{"0" => %{"phase" => "stage"}}
  end

  test "relabels every entry of a call of a renamed type, its marker kept" do
    edge = %{
      "op" => "add_relationship",
      "entity_type" => @old_task_label,
      "entity_id" => "1",
      "relationship" => "tags",
      "stamp" => 5,
      "target_id" => "2",
      "same_call" => true
    }

    writes = [update(%{"stage" => "x"}, type: @old_task_label), edge]

    assert {:ok, %{"writes" => [first, second]}, %{positions: [0, 1]}} =
             translate(batch(writes), steps([@rename_old_task]))

    assert first["entity_type"] == "Hologram.Test.Fixtures.Policy.NewTask"
    assert second == %{edge | "entity_type" => "Hologram.Test.Fixtures.Policy.NewTask"}
  end

  test "renames an enum value a write sets" do
    op = %{op: :rename_enum_value, entity_type: Task, attribute: :state, from: :shut, to: :closed}

    writes = [update(%{"state" => "shut"}), update(%{"state" => "open"})]

    assert {:ok, %{"writes" => [renamed, kept]}, _info} = translate(batch(writes), steps([op]))

    assert renamed["new_data"] == %{"state" => "closed"}
    assert kept["new_data"] == %{"state" => "open"}
  end

  test "renames an enum value under the name the walk has reached" do
    ops = [
      %{op: :rename_attribute, entity_type: Task, from: :state, to: :status},
      %{op: :rename_enum_value, entity_type: Task, attribute: :status, from: :shut, to: :closed}
    ]

    assert {:ok, %{"writes" => [translated]}, _info} =
             translate(batch([update(%{"state" => "shut"})]), steps(ops))

    assert translated["new_data"] == %{"status" => "closed"}
  end

  test "refuses a deleted enum value another was renamed to since" do
    rename_attribute = %{op: :rename_attribute, entity_type: Task, from: :state, to: :status}

    reuse = fn attribute ->
      [
        %{op: :delete_enum_value, entity_type: Task, attribute: attribute, value: :shut},
        %{op: :rename_enum_value, entity_type: Task, attribute: attribute, from: :open, to: :shut}
      ]
    end

    for ops <- [reuse.(:state), [rename_attribute | reuse.(:status)]] do
      writes = [update(%{"state" => "open"}), update(%{"state" => "shut"})]

      assert translate(batch(writes), steps(ops)) ==
               {:rejected, 1, %{state: [{:values, [:open]}]}}
    end

    # One renamed away first is no deleted one.
    swap =
      for {from, to} <- [open: :held, shut: :open, held: :shut],
          do: %{op: :rename_enum_value, entity_type: Task, attribute: :state, from: from, to: to}

    writes = [update(%{"state" => "open"}), update(%{"state" => "shut"})]

    assert {:ok, %{"writes" => [opened, shut]}, _info} = translate(batch(writes), steps(swap))

    assert opened["new_data"] == %{"state" => "shut"}
    assert shut["new_data"] == %{"state" => "open"}
  end

  test "relabels a grant scoped to a renamed type and gives it the id its new labels derive" do
    for op <- ["create", "delete"] do
      write = grant(op, @old_task_label, "helper")

      assert {:ok, %{"writes" => [translated]}, _info} =
               translate(batch([write]), steps([@rename_old_task]))

      assert translated[grant_part(op)]["entity_type"] == "Hologram.Test.Fixtures.Policy.NewTask"
      assert translated["entity_id"] == derived_id(translated)
      assert translated["entity_id"] != write["entity_id"]
    end
  end

  test "relabels a grant of a renamed role of its own type only" do
    rename = %{op: :rename_role, entity_type: Task, from: :helper, to: :aide}

    for op <- ["create", "delete"] do
      own = grant(op, @label, "helper")
      other = grant(op, @old_task_label, "helper")

      assert {:ok, %{"writes" => [relabeled, ^other]}, _info} =
               translate(batch([own, other]), steps([rename]))

      assert relabeled[grant_part(op)]["role"] == "aide"
      assert relabeled["entity_id"] == derived_id(relabeled)
    end
  end

  test "relabels a grant of a renamed global role" do
    op = %{op: :rename_role, from: @old_role, to: Hologram.Test.Fixtures.Role.Module1}

    write = grant("create", @label, "Hologram.Test.Fixtures.Role.OldRole")

    assert {:ok, %{"writes" => [translated]}, _info} = translate(batch([write]), steps([op]))

    assert translated["new_data"]["role"] == "Hologram.Test.Fixtures.Role.Module1"
    assert translated["entity_id"] == derived_id(translated)
  end

  test "leaves a grant id its old labels don't derive, for the parse to refuse" do
    write = grant("create", @old_task_label, "helper", id: Entity.generate_id())

    assert {:ok, %{"writes" => [translated]}, _info} =
             translate(batch([write]), steps([@rename_old_task]))

    assert translated["new_data"]["entity_type"] == "Hologram.Test.Fixtures.Policy.NewTask"
    assert translated["entity_id"] == write["entity_id"]
  end

  defp edge(op, opts \\ []) do
    entry = %{
      "op" => op,
      "entity_type" => Keyword.get(opts, :type, @label),
      "entity_id" => "1",
      "relationship" => Keyword.get(opts, :relationship, "tags"),
      "stamp" => 5,
      "target_id" => "2"
    }

    if opts[:same_call], do: Map.put(entry, "same_call", true), else: entry
  end

  @delete_signed_by %{op: :delete_attribute, entity_type: Task, name: :signed_by}

  test "leaves out a deleted attribute's value, amount and revision, as the write spelled them" do
    ops = [
      %{op: :rename_attribute, entity_type: Task, from: :signed_by, to: :signer},
      %{@delete_signed_by | name: :signer}
    ]

    write =
      update(%{"signed_by" => "ann", "stage" => "x"},
        base_revisions: %{"signed_by" => 3, "stage" => 2},
        attribute_ops: %{"signed_by" => %{"increment" => 1}}
      )

    assert {:ok, %{"writes" => [translated]}, info} = translate(batch([write]), steps(ops))

    assert translated["new_data"] == %{"stage" => "x"}
    assert translated["attribute_ops"] == %{}
    assert translated["base_revisions"] == %{"stage" => 2}

    assert info.untranslated_values == %{
             "0" => %{
               "signed_by" => "ann",
               "$attribute_ops" => %{"signed_by" => %{"increment" => 1}}
             }
           }

    assert info.names == %{}
  end

  test "leaves out a deleted to-one's reference" do
    op = %{op: :delete_relationship, entity_type: Task, name: :board}
    write = update(%{"board_id" => "7", "stage" => "x"}, base_revisions: %{"board_id" => 2})

    assert {:ok, %{"writes" => [translated]}, info} = translate(batch([write]), steps([op]))

    assert translated["new_data"] == %{"stage" => "x"}
    assert translated["base_revisions"] == %{}
    assert info.untranslated_values == %{"0" => %{"board_id" => "7"}}
  end

  test "drops an update left with nothing, and keeps the places of the writes after it" do
    writes = [update(%{"signed_by" => "ann"}), update(%{"stage" => "x"})]

    assert {:ok, %{"writes" => [translated]}, info} =
             translate(batch(writes), steps([@delete_signed_by]))

    assert translated["new_data"] == %{"stage" => "x"}
    assert info.positions == [1]
    assert info.untranslated_values == %{"0" => %{"signed_by" => "ann"}}
  end

  test "drops an edge of a deleted to-many, leaving out the target a link would have added" do
    op = %{op: :delete_relationship, entity_type: Task, name: :tags}

    writes = [edge("add_relationship"), edge("delete_relationship"), update(%{"stage" => "x"})]

    assert {:ok, %{"writes" => [_update]}, info} = translate(batch(writes), steps([op]))

    assert info.positions == [2]
    assert info.untranslated_values == %{"0" => %{"tags" => "2"}}
    assert info.unwritten == %{"1" => %{"tags" => "2"}}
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

  test "leaves the call marker of a write that is no edge, its leading write dropped, for the parse to refuse" do
    marked =
      %{"stage" => "x"}
      |> update()
      |> Map.put("same_call", true)

    writes = [update(%{"signed_by" => "ann"}), marked]

    assert {:ok, %{"writes" => [^marked]}, %{positions: [1], leads: %{0 => 0}}} =
             translate(batch(writes), steps([@delete_signed_by]))
  end

  test "leaves a call marker with nothing before it for the parse to refuse" do
    write = edge("add_relationship", same_call: true)

    assert {:ok, %{"writes" => [^write]}, %{leads: leads}} =
             translate(batch([write]), steps([@delete_signed_by]))

    assert leads == %{}
  end

  test "renames the type of a cancel" do
    cancel = %{"op" => "cancel", "entity_type" => @old_task_label, "entity_id" => "1"}

    assert {:ok, %{"writes" => [translated]}, %{positions: [0]}} =
             translate(batch([cancel]), steps([@rename_old_task]))

    assert translated == %{cancel | "entity_type" => "Hologram.Test.Fixtures.Policy.NewTask"}
  end

  test "drops a cancel of a deleted type" do
    op = %{op: :delete_entity_type, entity_type: @old_task}
    cancel = %{"op" => "cancel", "entity_type" => @old_task_label, "entity_id" => "1"}

    assert {:ok, %{"writes" => [_update]},
            %{untranslated_values: untranslated_values, positions: [1]}} =
             translate(batch([cancel, update(%{"stage" => "x"})]), steps([op]))

    assert untranslated_values == %{}
  end

  test "drops a delete of a deleted type and refuses any other write of it" do
    op = %{op: :delete_entity_type, entity_type: @old_task}

    delete = %{
      "op" => "delete",
      "entity_type" => @old_task_label,
      "entity_id" => "1",
      "stamp" => 5
    }

    assert {:ok, %{"writes" => [_update]}, %{positions: [1]}} =
             translate(batch([delete, update(%{"stage" => "x"})]), steps([op]))

    for write <- [
          update(%{"stage" => "x"}, type: @old_task_label),
          edge("add_relationship", type: @old_task_label)
        ] do
      assert translate(batch([delete, write]), steps([op])) ==
               {:rejected, 1, :deleted_entity_type}
    end
  end

  test "refuses a write of a deleted type under the place its call starts at" do
    op = %{op: :delete_entity_type, entity_type: @old_task}

    writes = [
      update(%{"stage" => "x"}),
      edge("delete_relationship", type: @old_task_label),
      edge("add_relationship", type: @old_task_label, same_call: true)
    ]

    assert translate(batch(writes), steps([op])) == {:rejected, 1, :deleted_entity_type}
  end

  test "drops a revocation of a deleted type's role and refuses a grant of it" do
    op = %{op: :delete_entity_type, entity_type: @old_task}

    assert {:ok, %{"writes" => []}, _info} =
             translate(batch([grant("delete", @old_task_label, "helper")]), steps([op]))

    assert translate(batch([grant("create", @old_task_label, "helper")]), steps([op])) ==
             {:rejected, 0, :deleted_role}
  end

  test "names nothing renamed for a type of a deleted type's name created after it" do
    ops = [
      %{op: :rename_attribute, entity_type: @old_task, from: :stage, to: :phase},
      %{op: :delete_entity_type, entity_type: @old_task},
      %{op: :rename_entity_type, from: Task, to: @old_task}
    ]

    write = update(%{"stage" => "x"})

    assert {:ok, %{"writes" => [translated]}, info} = translate(batch([write]), steps(ops))

    assert translated["entity_type"] == @old_task_label
    assert info.names == %{}
  end

  test "drops a revocation of a deleted role of its own type and refuses a grant of it" do
    op = %{op: :delete_role, entity_type: Task, name: :helper}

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
      %{op: :update_attribute, entity_type: Task, name: :phase, changes: [server_only: true]}
    ]

    writes = [update(%{"stage" => "x", "signed_by" => "ann"}), update(%{"stage" => "y"})]

    assert {:ok, %{"writes" => [translated]}, info} = translate(batch(writes), steps(ops))

    assert translated["new_data"] == %{"signed_by" => "ann"}
    assert info.positions == [0]
    assert info.untranslated_values == %{"0" => %{"stage" => "x"}, "1" => %{"stage" => "y"}}
  end

  test "takes the revision of an attribute made server-only since out of a delete" do
    ops = [
      @rename_stage,
      %{op: :update_attribute, entity_type: Task, name: :phase, changes: [server_only: true]}
    ]

    delete = row_delete(%{"stage" => 3, "signed_by" => 4})

    assert {:ok, %{"writes" => [translated]}, info} =
             translate(batch([delete]), steps(ops))

    assert translated == %{delete | "base_revisions" => %{"signed_by" => 4}}
    assert info.positions == [0]
    assert info.untranslated_values == %{}
  end

  test "takes the revision of an attribute made server-only since, all a write names of it, out of it" do
    ops = [
      %{op: :update_attribute, entity_type: Task, name: :stage, changes: [server_only: true]}
    ]

    update = update(%{"signed_by" => "ann"}, base_revisions: %{"stage" => 3, "signed_by" => 4})
    create = %{update | "op" => "create"}

    assert {:ok, %{"writes" => translated}, info} =
             translate(batch([update, create]), steps(ops))

    assert translated == [
             %{update | "base_revisions" => %{"signed_by" => 4}},
             %{create | "base_revisions" => %{"signed_by" => 4}}
           ]

    assert info.untranslated_values == %{}
  end

  test "leaves the revision of an attribute server-only already at the batch's point for the parse" do
    [_made_server_only | later] =
      steps([
        %{op: :update_attribute, entity_type: Task, name: :stage, changes: [server_only: true]},
        %{op: :rename_attribute, entity_type: Task, from: :signed_by, to: :signer}
      ])

    delete = row_delete(%{"stage" => 3})
    update = update(%{"state" => "open"}, base_revisions: %{"stage" => 3})

    assert {:ok, %{"writes" => [^delete, ^update]}, %{untranslated_values: untranslated_values}} =
             translate(batch([delete, update]), later)

    assert untranslated_values == %{}
  end

  test "leaves a value of an attribute server-only already at the batch's point for the parse" do
    [_made_server_only | later] =
      steps([
        %{op: :update_attribute, entity_type: Task, name: :stage, changes: [server_only: true]},
        %{op: :rename_attribute, entity_type: Task, from: :signed_by, to: :signer}
      ])

    write = update(%{"stage" => "x"})

    assert {:ok, %{"writes" => [^write]}, %{untranslated_values: untranslated_values}} =
             translate(batch([write]), later)

    assert untranslated_values == %{}
  end

  test "refuses the first write the batch sent, whichever step refuses it" do
    ops = [
      %{op: :delete_entity_type, entity_type: @old_task},
      %{op: :delete_role, entity_type: Task, name: :helper}
    ]

    writes = [grant("create", @label, "helper"), update(%{"stage" => "x"}, type: @old_task_label)]

    assert translate(batch(writes), steps(ops)) == {:rejected, 0, :deleted_role}
  end

  @job Hologram.Test.Fixtures.Job.Module1
  @job_label "Hologram.Test.Fixtures.Job.Module1"

  @job_attributes [
    %{op: :add_attribute, entity_type: @job, name: :actor_kind, type: :string, opts: []},
    %{op: :add_attribute, entity_type: @job, name: :attempt, type: :integer, opts: []},
    %{op: :add_attribute, entity_type: @job, name: :ended_at, type: :datetime, opts: []},
    %{
      op: :add_attribute,
      entity_type: @job,
      name: :error,
      type: :string,
      opts: [server_only: true]
    },
    %{
      op: :add_attribute,
      entity_type: @job,
      name: :node,
      type: :string,
      opts: [server_only: true]
    },
    %{op: :add_attribute, entity_type: @job, name: :scheduled_at, type: :datetime, opts: []},
    %{op: :add_attribute, entity_type: @job, name: :started_at, type: :datetime, opts: []}
  ]

  @job_actor %{
    op: :add_relationship,
    entity_type: @job,
    name: :actor,
    type: Hologram.Test.Fixtures.Entity.Module14,
    opts: [optional: true]
  }

  @job_status %{op: :add_attribute, entity_type: @job, name: :status, type: :string, opts: []}

  test "leaves a job's own framework field from the batch's point for the parse" do
    point =
      Model.fold(Model.empty(), [
        %{op: :create_entity_type, entity_type: @job},
        @job_status | @job_attributes
      ])

    write = update(%{"status" => "done"}, type: @job_label)

    assert {:ok, %{"writes" => [^write]}, %{untranslated_values: untranslated_values}} =
             translate(batch([write]), steps([%{op: :delete_role_grants}], point))

    assert untranslated_values == %{}
  end

  test "leaves out a field of a type made a job since, which the framework now writes" do
    point =
      Model.fold(Model.empty(), [%{op: :create_entity_type, entity_type: @job}, @job_status])

    write = update(%{"status" => "done"}, type: @job_label)

    assert {:ok, %{"writes" => []}, %{untranslated_values: untranslated_values}} =
             translate(batch([write]), steps(@job_attributes, point))

    assert untranslated_values == %{"0" => %{"status" => "done"}}
  end

  test "leaves a job's own actor reference from the batch's point for the parse" do
    point =
      Model.fold(Model.empty(), [
        %{op: :create_entity_type, entity_type: @job},
        @job_actor,
        @job_status | @job_attributes
      ])

    write = update(%{"actor_id" => "8"}, type: @job_label)

    assert {:ok, %{"writes" => [^write]}, %{untranslated_values: untranslated_values}} =
             translate(batch([write]), steps([%{op: :delete_role_grants}], point))

    assert untranslated_values == %{}
  end

  test "leaves the actor reference of a job with no user entity at the batch's point for the parse" do
    point =
      Model.fold(Model.empty(), [
        %{op: :create_entity_type, entity_type: @job},
        @job_status | @job_attributes
      ])

    write = update(%{"actor_id" => "8"}, type: @job_label)

    assert {:ok, %{"writes" => [^write]}, %{untranslated_values: untranslated_values}} =
             translate(batch([write]), steps([@job_actor], point))

    assert untranslated_values == %{}
  end

  test "leaves out a reference of a type made a job since, which the framework now writes" do
    point = Model.fold(Model.empty(), [%{op: :create_entity_type, entity_type: @job}, @job_actor])
    write = update(%{"actor_id" => "8"}, type: @job_label)

    assert {:ok, %{"writes" => []}, %{untranslated_values: untranslated_values}} =
             translate(batch([write]), steps([@job_status | @job_attributes], point))

    assert untranslated_values == %{"0" => %{"actor_id" => "8"}}
  end

  test "leaves out what a reference the framework now writes was, with the reference" do
    point =
      Model.fold(Model.empty(), [
        %{op: :create_entity_type, entity_type: @job},
        %{op: :add_attribute, entity_type: @job, name: :label, type: :string, opts: []},
        @job_actor
      ])

    write =
      update(%{"actor_id" => "8", "label" => "a"},
        type: @job_label,
        old_data: %{"actor_id" => "7"}
      )

    assert {:ok, %{"writes" => [updated]}, %{untranslated_values: untranslated_values}} =
             translate(batch([write]), steps([@job_status | @job_attributes], point))

    assert updated["new_data"] == %{"label" => "a"}
    assert updated["old_data"] == %{}
    assert untranslated_values == %{"0" => %{"actor_id" => "8"}}
  end

  test "leaves out an attribute under the actor reference's name of a type made a job since" do
    point =
      Model.fold(Model.empty(), [
        %{op: :create_entity_type, entity_type: @job},
        %{
          op: :add_attribute,
          entity_type: @job,
          name: :actor_id,
          type: :id,
          opts: [optional: true]
        }
      ])

    ops = [
      %{op: :delete_attribute, entity_type: @job, name: :actor_id},
      @job_actor,
      @job_status | @job_attributes
    ]

    write = update(%{"actor_id" => "8"}, type: @job_label)

    assert {:ok, %{"writes" => []}, %{untranslated_values: untranslated_values}} =
             translate(batch([write]), steps(ops, point))

    assert untranslated_values == %{"0" => %{"actor_id" => "8"}}
  end

  test "keeps a reference of a job's own" do
    parent = %{@job_actor | name: :parent}

    point =
      Model.fold(Model.empty(), [
        %{op: :create_entity_type, entity_type: @job},
        parent,
        @job_status | @job_attributes
      ])

    write = update(%{"parent_id" => "8"}, type: @job_label)

    assert {:ok, %{"writes" => [^write]}, %{untranslated_values: untranslated_values}} =
             translate(batch([write]), steps([%{op: :delete_role_grants}], point))

    assert untranslated_values == %{}
  end

  test "takes the revision of a field the framework now writes out of a delete of a type made a job since" do
    point =
      Model.fold(Model.empty(), [%{op: :create_entity_type, entity_type: @job}, @job_status])

    delete = row_delete(%{"status" => 3}, type: @job_label)

    assert {:ok, %{"writes" => [translated]}, info} =
             translate(batch([delete]), steps(@job_attributes, point))

    assert translated == %{delete | "base_revisions" => %{}}
    assert info.untranslated_values == %{}
  end

  defp retype(name, type, entity \\ Task),
    do: %{op: :update_attribute, entity_type: entity, name: name, changes: [type: type]}

  test "casts a value of a retyped attribute at its step, so the steps after it read the cast" do
    ops = [retype(:stage, :integer), @rename_stage, %{retype(:phase, :float) | name: :phase}]

    assert {:ok, %{"writes" => [translated]}, _info} =
             translate(batch([update(%{"stage" => " 42 "})]), steps(ops))

    assert translated["new_data"] == %{"phase" => 42.0}
  end

  test "casts an enum value to its label" do
    assert {:ok, %{"writes" => [translated]}, _info} =
             translate(batch([update(%{"state" => "shut"})]), steps([retype(:state, :string)]))

    assert translated["new_data"] == %{"state" => "shut"}
  end

  test "refuses an enum value the attribute's values didn't hold" do
    assert translate(batch([update(%{"state" => "gone"})]), steps([retype(:state, :string)])) ==
             {:rejected, 0, %{state: [{:cast, :string}]}}
  end

  test "leaves out a value no cast took when a later step deletes its field" do
    ops = [retype(:stage, :integer), %{op: :delete_attribute, entity_type: Task, name: :stage}]
    writes = [update(%{"signed_by" => "ann"}), update(%{"stage" => "4x", "signed_by" => "bo"})]

    assert {:ok, %{"writes" => [_first, translated]}, info} =
             translate(batch(writes), steps(ops))

    assert translated["new_data"] == %{"signed_by" => "bo"}
    assert info.untranslated_values == %{"1" => %{"stage" => "4x"}}
  end

  test "refuses a value no cast took when a field added since under its old name is deleted" do
    ops = [
      retype(:state, :string),
      %{op: :rename_attribute, entity_type: Task, from: :state, to: :status},
      %{op: :add_attribute, entity_type: Task, name: :state, type: :string, opts: []},
      %{op: :delete_attribute, entity_type: Task, name: :state}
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
        entity_type: Task,
        name: :tally,
        type: :integer,
        opts: []
      })

    write = update(%{"tally" => 3}, attribute_ops: %{"tally" => %{"increment" => 1}})

    assert translate(batch([write]), steps([retype(:tally, :float)], model)) ==
             {:rejected, 0, %{tally: [{:not_incrementable, :float}]}}
  end

  test "refuses a counter moved on an attribute retyped twice, naming the first type" do
    model = Model.fold_op(@old_model, add(:tally, :integer, []))
    write = update(%{}, attribute_ops: %{"tally" => %{"increment" => 1}})
    steps = steps([retype(:tally, :float), retype(:tally, :string)], model)

    assert translate(batch([write]), steps) ==
             {:rejected, 0, %{tally: [{:not_incrementable, :float}]}}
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

  defp create(new_data, opts \\ []) do
    %{
      "op" => "create",
      "entity_type" => Keyword.get(opts, :type, @label),
      "entity_id" => Keyword.get(opts, :id, "1"),
      "new_data" => new_data,
      "stamp" => 5
    }
  end

  defp link(relationship, target_id) do
    %{
      "op" => "add_relationship",
      "entity_type" => @label,
      "entity_id" => "1",
      "relationship" => relationship,
      "stamp" => 5,
      "target_id" => target_id
    }
  end

  defp joined_link(relationship, target_id) do
    relationship
    |> link(target_id)
    |> Map.put("same_call", true)
  end

  defp add(name, type, opts),
    do: %{op: :add_attribute, entity_type: Task, name: name, type: type, opts: opts, line: 1}

  defp computed(term), do: %Value{term: term}

  defp delete(name), do: %{op: :delete_attribute, entity_type: Task, name: name}

  test "fills an old create with a constant backfill and leaves an old update as it came" do
    writes = [create(%{"stage" => "a"}), update(%{"stage" => "b"})]
    ops = [add(:tier, :string, backfill: "basic")]

    assert {:ok, %{"writes" => [created, updated]}, info} = translate(batch(writes), steps(ops))

    assert created["new_data"] == %{"stage" => "a", "tier" => "basic"}
    assert updated == Enum.at(writes, 1)
    assert info.untranslated_values == %{}
  end

  test "fills an old create from its own values, as the model at the op names them" do
    ops = [
      @rename_stage,
      add(:title, :string, backfill: computed({:concat, [name: [:phase], value: "!"]}))
    ]

    assert {:ok, %{"writes" => [created]}, _info} =
             translate(batch([create(%{"stage" => "draft"})]), steps(ops))

    assert created["new_data"] == %{"phase" => "draft", "title" => "draft!"}
  end

  test "fills an old create's to-one added since with the entity of another" do
    add_owner = %{
      op: :add_relationship,
      entity_type: Task,
      line: 1,
      name: :owner,
      type: Label,
      opts: [backfill: computed({:name, [:board]})]
    }

    assert {:ok, %{"writes" => [created]}, _info} =
             translate(batch([create(%{"board_id" => "7"})]), steps([add_owner]))

    assert created["new_data"] == %{"board_id" => "7", "owner_id" => "7"}
  end

  test "fills an old create with what an Elixir fn backfill returns" do
    ops = [add(:title, :string, backfill: computed({:function, String, :upcase, [:stage]}))]

    assert {:ok, %{"writes" => [created]}, _info} =
             translate(batch([create(%{"stage" => "draft"})]), steps(ops))

    assert created["new_data"]["title"] == "DRAFT"
  end

  test "refuses an old create whose fill raises" do
    ops = [add(:size, :integer, backfill: computed({:function, String, :to_integer, [:stage]}))]

    assert translate(batch([create(%{"stage" => "many"})]), steps(ops)) ==
             {:rejected, 0, :backfill_failed}
  end

  test "lands an old create whose fill raised when a later one gives it the required field" do
    size = add(:size, :integer, backfill: computed({:function, String, :to_integer, [:stage]}))
    rename = %{op: :rename_attribute, entity_type: Task, from: :size, to: :weight}

    update_op = fn name, changes ->
      %{op: :update_attribute, entity_type: Task, line: 1, name: name, changes: changes}
    end

    required_again = fn name ->
      [
        update_op.(name, optional: true),
        update_op.(name, optional: false, backfill: 7)
      ]
    end

    write = create(%{"stage" => "many"})

    for {field, ops} <- [
          {"size", [size | required_again.(:size)]},
          {"weight", [size, rename | required_again.(:weight)]}
        ] do
      assert {:ok, %{"writes" => [created]}, _info} = translate(batch([write]), steps(ops))

      assert created["new_data"] == %{"stage" => "many", field => 7}
    end

    # Filled again for nothing, it still lacks the field.
    failed = update_op.(:size, optional: false, backfill: size.opts[:backfill])
    ops = [size, update_op.(:size, optional: true), failed]

    assert translate(batch([write]), steps(ops)) == {:rejected, 0, :backfill_failed}
  end

  test "refuses a batch for its first write, whether a fill or a deleted type refuses it" do
    ops = [
      add(:size, :integer, backfill: computed({:function, String, :to_integer, [:stage]})),
      %{op: :delete_entity_type, entity_type: Label}
    ]

    task = create(%{"stage" => "many"})
    label = create_label(%{}, "9")

    assert translate(batch([task, label]), steps(ops, titled_model())) ==
             {:rejected, 0, :backfill_failed}

    assert translate(batch([label, task]), steps(ops, titled_model())) ==
             {:rejected, 0, :deleted_entity_type}
  end

  test "fills an old create with the declared default of a required attribute added since" do
    ops = [
      add(:level, :integer, default: 3),
      add(:rank, :integer, default: 1, optional: true),
      add(:mood, :enum, values: [:calm, :busy], default: :calm)
    ]

    assert {:ok, %{"writes" => [created]}, _info} = translate(batch([create(%{})]), steps(ops))

    assert created["new_data"] == %{"level" => 3, "mood" => "calm"}
  end

  test "fills a nil an old create or update sets an attribute made required since to" do
    model = Model.fold_op(@old_model, add(:memo, :string, optional: true))

    tighten = %{
      op: :update_attribute,
      entity_type: Task,
      line: 1,
      name: :memo,
      changes: [optional: false, backfill: computed({:name, [:stage]})]
    }

    writes = [
      create(%{"stage" => "a", "memo" => nil}),
      update(%{"stage" => "b", "memo" => nil}, id: "2", base_revisions: %{"memo" => 2}),
      update(%{"stage" => "c"}, id: "3"),
      create(%{"stage" => "d", "memo" => "kept"}, id: "4")
    ]

    assert {:ok, %{"writes" => [created, updated, untouched, kept]}, _info} =
             translate(batch(writes), steps([tighten], model))

    assert created["new_data"]["memo"] == "a"
    assert updated["new_data"]["memo"] == "b"
    assert updated["base_revisions"] == %{"memo" => 2}
    assert untouched == Enum.at(writes, 2)
    assert kept == Enum.at(writes, 3)
  end

  test "counts the links the batch adds to an old create for a count of its own to-many" do
    ops = [add(:tag_count, :integer, backfill: computed({:count, {:relationship, [:tags]}}))]

    writes = [
      create(%{}),
      create_label(%{}, "7"),
      create_label(%{}, "8"),
      create_label(%{}, "9"),
      link("tags", "7"),
      link("tags", "8"),
      link("board", "9")
    ]

    assert {:ok, %{"writes" => [created | _writes]}, _info} = translate(batch(writes), steps(ops))

    assert created["new_data"]["tag_count"] == 2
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
      update(%{"stage" => "Ada Lovelace"}, base_revisions: %{"stage" => 3}),
      update(%{"signed_by" => "ann"})
    ]

    assert {:ok, %{"writes" => [split, untouched]}, info} = translate(batch(writes), steps(ops))

    assert split["new_data"] == %{"first" => "Ada", "last" => "Lovelace"}
    assert split["base_revisions"] == %{}
    assert split["stamp"] == 5
    assert untouched["new_data"] == %{"signed_by" => "ann"}
    assert info.untranslated_values == %{}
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

    assert merged["new_data"] == %{"credit" => "draft by ann"}
    assert info.untranslated_values == %{}
  end

  # A fill reads a row at rest, which is why it needs the database.
  @tag :database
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

    assert info.untranslated_values == %{"0" => %{"stage" => "draft"}}
  end

  @label_type "Hologram.Test.Fixtures.Policy.Module60"

  # The old model with a label `title` and `size`, which the steps can take away.
  defp titled_model(ops \\ []) do
    Enum.reduce(
      [
        %{add(:title, :string, []) | entity_type: Label},
        %{add(:size, :integer, []) | entity_type: Label}
        | ops
      ],
      @old_model,
      &Model.fold_op(&2, &1)
    )
  end

  defp create_label(new_data, id), do: create(new_data, type: @label_type, id: id)

  defp update_label(new_data, id, opts \\ []),
    do: update(new_data, Keyword.merge(opts, type: @label_type, id: id))

  defp delete_entry(type, id),
    do: %{"op" => "delete", "entity_type" => type, "entity_id" => id, "stamp" => 6}

  # The values the first of the given writes has once the given term filled `copy`, with the label's
  # `title` and `size` deleted after it.
  defp copied(term, type, writes, opts \\ []) do
    before = Keyword.get(opts, :before, [])

    ops = [
      add(:copy, type, optional: true, backfill: computed(term)),
      %{delete(:title) | entity_type: Label},
      %{delete(:size) | entity_type: Label}
    ]

    model = titled_model(Keyword.get(opts, :model, []))

    assert {:ok, %{"writes" => [filled | _rest]}, _info} =
             translate(batch(writes), steps(Enum.concat(before, ops), model))

    filled["new_data"]
  end

  test "fills an old create from a row the batch creates, as the whole batch leaves it" do
    term = {:name, [:board, :title]}
    task = create(%{"board_id" => "9"})
    board = create_label(%{"title" => "new"}, "9")

    assert copied(term, :string, [task, board])["copy"] == "new"

    updates = [update_label(%{"title" => "later"}, "9"), update_label(%{"size" => 2}, "9")]

    assert copied(term, :string, [task, board | updates])["copy"] == "later"
  end

  test "fills an old create from the amounts a batch moves a row it creates by" do
    term = {:coalesce, [name: [:board, :size], value: 0]}

    size = fn writes ->
      copied(term, :integer, [create(%{"board_id" => "9"}) | writes])["copy"]
    end

    move = fn amount ->
      update_label(%{}, "9", attribute_ops: %{"size" => %{"increment" => amount}})
    end

    assert size.([create_label(%{"size" => 2}, "9"), move.(3), move.(-1)]) == 4

    assert size.([create_label(%{"size" => 2}, "9"), move.("9007199254740993")]) ==
             "9007199254740995"

    assert size.([create_label(%{}, "9"), move.(3)]) == 0
    assert size.([create_label(%{}, "9"), move.(3), update_label(%{"size" => 7}, "9")]) == 7
  end

  test "fills no old create from an amount no cast took, until the batch sets the field" do
    ops = [
      %{op: :update_attribute, entity_type: Label, name: :size, changes: [type: :string]},
      add(:copy, :string, backfill: computed({:name, [:board, :size]})),
      %{delete(:size) | entity_type: Label}
    ]

    writes = [
      create(%{"board_id" => "9"}),
      create_label(%{"size" => 2}, "9"),
      update_label(%{}, "9", attribute_ops: %{"size" => %{"increment" => 1}})
    ]

    assert translate(batch(writes), steps(ops, titled_model())) ==
             {:rejected, 0, :backfill_failed}

    set = update_label(%{"size" => 7}, "9")

    assert {:ok, %{"writes" => [filled | _rest]}, _info} =
             translate(batch(Enum.concat(writes, [set])), steps(ops, titled_model()))

    assert filled["new_data"]["copy"] == "7"
  end

  test "fills an old create from a later write of a row the batch creates before it" do
    ops = [add(:copy, :string, backfill: computed({:name, [:board, :title]}))]

    writes = [
      create_label(%{"title" => "new"}, "9"),
      create(%{"board_id" => "9"}),
      update_label(%{"title" => "later"}, "9")
    ]

    assert {:ok, %{"writes" => [_board, task, _update]}, _info} =
             translate(batch(writes), steps(ops, titled_model()))

    assert task["new_data"]["copy"] == "later"
  end

  test "fills an old create with nil from what the batch gives no value of a row it creates" do
    assert copied({:coalesce, [name: [:board, :title], value: "none"]}, :string, [
             create(%{"board_id" => "9"}),
             create_label(%{"size" => 1}, "9")
           ])["copy"] == "none"
  end

  test "fills an old create from its own later values in the batch" do
    assert copied({:concat, [name: [:stage], name: [:signed_by]]}, :string, [
             create(%{"stage" => "a", "signed_by" => "ann"}),
             update(%{"stage" => "b"})
           ])["copy"] == "bann"
  end

  test "fills an old create through references of rows the batch creates, as it leaves them" do
    parent = %{op: :add_relationship, entity_type: Label, name: :parent, type: Label, opts: []}

    assert copied(
             {:name, [:board, :parent, :title]},
             :string,
             [
               create(%{"board_id" => "8"}),
               create_label(%{"parent_id" => "7"}, "8"),
               create_label(%{"title" => "first"}, "7"),
               create_label(%{"title" => "second"}, "9"),
               update_label(%{"parent_id" => "9"}, "8")
             ],
             model: [parent]
           )["copy"] == "second"
  end

  test "fills an old create from a row the batch creates under names and types it had at the fill" do
    before = [
      %{op: :rename_attribute, entity_type: Label, from: :title, to: :heading},
      %{op: :update_attribute, entity_type: Label, name: :size, changes: [type: :string]}
    ]

    ops = [
      add(:copy, :string,
        optional: true,
        backfill: computed({:concat, [name: [:board, :heading], name: [:board, :size]]})
      ),
      %{op: :update_attribute, entity_type: Label, name: :size, changes: [type: :integer]},
      %{op: :rename_attribute, entity_type: Label, from: :heading, to: :caption}
    ]

    writes = [create(%{"board_id" => "9"}), create_label(%{"title" => "new", "size" => 3}, "9")]

    assert {:ok, %{"writes" => [task, board]}, _info} =
             translate(batch(writes), steps(Enum.concat(before, ops), titled_model()))

    assert task["new_data"]["copy"] == "new3"
    assert board["new_data"] == %{"caption" => "new", "size" => 3}
  end

  test "fills an old create from a row the batch creates of a type renamed before the fill" do
    new_label = Hologram.Test.Fixtures.Policy.RenamedLabel

    ops = [
      %{op: :rename_entity_type, from: Label, to: new_label},
      add(:copy, :string, optional: true, backfill: computed({:name, [:board, :title]}))
    ]

    writes = [create(%{"board_id" => "9"}), create_label(%{"title" => "new"}, "9")]

    assert {:ok, %{"writes" => [task, _board]}, _info} =
             translate(batch(writes), steps(ops, titled_model()))

    assert task["new_data"]["copy"] == "new"
  end

  test "fills an old create as a row of the batch was before the op, which retypes it" do
    tighten = %{
      op: :update_attribute,
      entity_type: Task,
      line: 1,
      name: :memo,
      changes: [
        type: :integer,
        optional: false,
        backfill: computed({:count, {:referencing, Task, :parent}})
      ]
    }

    parent = %{op: :add_relationship, entity_type: Task, name: :parent, type: Task, opts: []}
    model = titled_model([add(:memo, :string, optional: true), parent])

    writes = [
      create(%{"memo" => nil}),
      create(%{"memo" => "4", "parent_id" => "1"}, id: "2")
    ]

    assert {:ok, %{"writes" => [filled, cast]}, _info} =
             translate(batch(writes), steps([tighten], model))

    assert filled["new_data"]["memo"] == 1
    assert cast["new_data"]["memo"] == 4
  end

  test "fills no old create from a row the batch deletes" do
    ops = [add(:copy, :string, backfill: computed({:name, [:board, :title]}))]

    writes = [
      create_label(%{"title" => "new"}, "9"),
      create(%{"board_id" => "9"}),
      delete_entry(@label_type, "9")
    ]

    assert translate(batch(writes), steps(ops, titled_model())) ==
             {:rejected, 1, :backfill_failed}
  end

  test "fills an old create from a row the batch deletes and creates again" do
    assert copied({:coalesce, [name: [:board, :title], value: "none"]}, :string, [
             create(%{"board_id" => "9"}),
             create_label(%{"title" => "first"}, "9"),
             delete_entry(@label_type, "9"),
             create_label(%{"size" => 1}, "9")
           ])["copy"] == "none"
  end

  test "fills an old create the batch deletes from what it and the rows deleted with it were" do
    assert copied({:name, [:board, :title]}, :string, [
             create(%{"board_id" => "9"}),
             create_label(%{"title" => "new"}, "9"),
             delete_entry(@label, "1"),
             delete_entry(@label_type, "9")
           ])["copy"] == "new"
  end

  test "fills no old create from a value of another row of the batch no cast took" do
    model = titled_model()

    ops = [
      %{op: :update_attribute, entity_type: Label, name: :title, changes: [type: :integer]},
      add(:copy, :integer, optional: true, backfill: computed({:name, [:board, :title]})),
      %{delete(:title) | entity_type: Label}
    ]

    writes = [create(%{"board_id" => "9"}), create_label(%{"title" => "many"}, "9")]

    assert {:ok, %{"writes" => [task, _board]}, _info} =
             translate(batch(writes), steps(ops, model))

    assert task["new_data"] == %{"board_id" => "9"}
  end

  test "leaves an old create whose fill reads a malformed value of another row for the parse" do
    ops = [
      add(:copy, :integer, backfill: computed({:name, [:board, :size]})),
      %{delete(:size) | entity_type: Label}
    ]

    for new_data <- [%{"size" => "x"}, nil, []] do
      writes = [
        create(%{"board_id" => "9"}),
        create_label(new_data, "9"),
        %{"op" => "create"},
        nil
      ]

      assert {:ok, %{"writes" => _writes}, _info} =
               translate(batch(writes), steps(ops, titled_model()))
    end
  end

  test "leaves an old create whose fill reads a malformed operation of the batch for the parse" do
    ops = [
      add(:copy, :integer, backfill: computed({:name, [:board, :size]})),
      %{delete(:size) | entity_type: Label}
    ]

    for op <- [
          %{"increment" => nil},
          %{"increment" => "x"},
          %{"increment" => 1.5},
          %{"increment" => true},
          %{"increment" => []},
          %{"multiply" => 2},
          %{"increment" => 1, "multiply" => 2},
          %{},
          1,
          nil
        ] do
      writes = [
        create(%{"board_id" => "9"}),
        create_label(%{"size" => 2}, "9"),
        update_label(%{"title" => "kept"}, "9", attribute_ops: %{"size" => op})
      ]

      assert {:ok, %{"writes" => [task | _writes]}, _info} =
               translate(batch(writes), steps(ops, titled_model()))

      assert task["new_data"] == %{"board_id" => "9"}
    end
  end

  test "merges an old update of a row the batch creates from the values it was created with" do
    ops = [
      add(:credit, :string,
        optional: true,
        backfill: computed({:concat, [name: [:stage], value: " by ", name: [:signed_by]]})
      ),
      delete(:stage),
      delete(:signed_by)
    ]

    writes = [
      create(%{"stage" => "draft", "signed_by" => "ann"}),
      update(%{"stage" => "final"})
    ]

    assert {:ok, %{"writes" => [created, updated]}, info} = translate(batch(writes), steps(ops))

    assert created["new_data"] == %{"credit" => "final by ann"}
    assert updated["new_data"] == %{"credit" => "final by ann"}
    assert info.untranslated_values == %{}
  end

  test "counts the rows of the batch pointing at the row an old create makes" do
    parent = %{op: :add_relationship, entity_type: Task, name: :parent, type: Task, opts: []}
    term = {:count, {:referencing, Task, :parent}}

    child = fn id, parent_id -> create(%{"parent_id" => parent_id}, id: id) end

    writes = [
      create(%{}),
      child.("2", "1"),
      child.("3", "1"),
      child.("4", "9"),
      child.("5", "1"),
      child.("6", "1"),
      child.("7", "9"),
      update(%{"parent_id" => "9"}, id: "5"),
      delete_entry(@label, "6"),
      update(%{"parent_id" => "1"}, id: "7")
    ]

    assert copied(term, :integer, writes, model: [parent])["copy"] == 3
  end

  test "ranks what the rows of the batch pointing at the row an old create makes hold" do
    parent = %{op: :add_relationship, entity_type: Task, name: :parent, type: Task, opts: []}
    term = {:most_common, {:referencing, Task, :parent}, :stage}

    writes = [
      create(%{}),
      create(%{"parent_id" => "1", "stage" => "a"}, id: "2"),
      create(%{"parent_id" => "1", "stage" => "b"}, id: "3"),
      create(%{"parent_id" => "1", "stage" => "b"}, id: "4")
    ]

    assert copied(term, :string, writes, model: [parent])["copy"] == "b"
  end

  test "ranks what the rows of the batch an old create is linked to hold, without the deleted ones" do
    term = {:most_common, {:relationship, [:tags]}, :title}

    writes = [
      create(%{}),
      link("tags", "7"),
      link("tags", "8"),
      link("tags", "9"),
      create_label(%{"title" => "a"}, "7"),
      create_label(%{"title" => "b"}, "8"),
      create_label(%{"title" => "a"}, "9"),
      update_label(%{"title" => "c"}, "9")
    ]

    assert copied(term, :string, writes)["copy"] == "a"

    deletes = [delete_entry(@label_type, "7")]

    assert copied(term, :string, Enum.concat(writes, deletes))["copy"] == "b"

    assert copied({:count, {:relationship, [:tags]}}, :integer, Enum.concat(writes, deletes))[
             "copy"
           ] == 2
  end

  test "fills a nil an old create sets an attribute made required since to with its declared default" do
    model = Model.fold_op(@old_model, add(:memo, :string, optional: true))

    tighten = %{
      op: :update_attribute,
      entity_type: Task,
      line: 1,
      name: :memo,
      changes: [optional: false, default: "none"]
    }

    assert {:ok, %{"writes" => [created]}, _info} =
             translate(batch([create(%{"memo" => nil})]), steps([tighten], model))

    assert created["new_data"]["memo"] == "none"
  end

  test "fills the default the chunk leaves on an old create when an op on the way declares another" do
    model = Model.fold_op(@old_model, add(:rank, :integer, optional: true))

    ops =
      for {line, changes} <- [
            {1, [type: :float]},
            {2, [optional: false, default: 1.5]},
            {3, [type: :integer, default: 7]}
          ] do
        %{op: :update_attribute, entity_type: Task, line: line, name: :rank, changes: changes}
      end

    {steps, _chunk_model} = History.chunk_steps(ops, model)

    assert {:ok, %{"writes" => [created]}, _info} =
             translate(batch([create(%{"rank" => nil})]), steps)

    assert created["new_data"]["rank"] == 7
  end

  test "fills no default on an old create from an op that retypes and tightens what its chunk loosens again" do
    model = Model.fold_op(@old_model, add(:city, :string, optional: true))

    ops = [
      %{
        op: :update_attribute,
        entity_type: Task,
        line: 1,
        name: :city,
        changes: [type: :integer, optional: false, default: 7]
      },
      %{
        op: :update_attribute,
        entity_type: Task,
        line: 2,
        name: :city,
        changes: [type: :string, optional: true, default: nil]
      }
    ]

    {steps, _chunk_model} = History.chunk_steps(ops, model)

    assert {:ok, %{"writes" => [created]}, _info} =
             translate(batch([create(%{"city" => nil})]), steps)

    assert %{"city" => nil} = created["new_data"]
  end

  test "fills the default the chunk leaves on an old create when an op on the way retypes it and back" do
    model = Model.fold_op(@old_model, add(:city, :string, optional: true))

    ops =
      for {line, changes} <- [
            {1, [type: :integer, optional: false, default: 7]},
            {2, [type: :string, default: "Paris"]}
          ] do
        %{op: :update_attribute, entity_type: Task, line: line, name: :city, changes: changes}
      end

    {steps, _chunk_model} = History.chunk_steps(ops, model)

    assert {:ok, %{"writes" => [created]}, _info} =
             translate(batch([create(%{"city" => nil})]), steps)

    assert created["new_data"]["city"] == "Paris"
  end

  test "fills no default on an old create for a uuid made a required id that its chunk retypes again" do
    model = Model.fold_op(@old_model, add(:memo, :uuid, optional: true))

    tighten = %{
      op: :update_attribute,
      entity_type: Task,
      line: 1,
      name: :memo,
      changes: [type: :id, optional: false, default: "035AcivUdKQvzL2LKLOpVu"]
    }

    retype = %{
      op: :update_attribute,
      entity_type: Task,
      line: 2,
      name: :memo,
      changes: [type: :string]
    }

    {steps, _chunk_model} = History.chunk_steps([tighten, retype], model)

    assert {:ok, %{"writes" => [created]}, _info} =
             translate(batch([create(%{"memo" => nil})]), steps)

    assert %{"memo" => nil} = created["new_data"]
  end

  test "counts only the links the batch leaves on an old create" do
    ops = [add(:tag_count, :integer, backfill: computed({:count, {:relationship, [:tags]}}))]
    unlink = %{link("tags", "7") | "op" => "delete_relationship"}

    writes = [
      create(%{}),
      create_label(%{}, "7"),
      create_label(%{}, "8"),
      link("tags", "7"),
      link("tags", "8"),
      unlink
    ]

    assert {:ok, %{"writes" => [created | _writes]}, _info} = translate(batch(writes), steps(ops))

    assert created["new_data"]["tag_count"] == 1
  end

  test "answers nothing for a field filled on an old create and deleted since" do
    ops = [add(:copy, :string, backfill: computed({:name, [:stage]})), delete(:copy)]

    assert {:ok, %{"writes" => [created]}, info} =
             translate(batch([create(%{"stage" => "a"})]), steps(ops))

    assert created["new_data"] == %{"stage" => "a"}
    assert info.untranslated_values == %{}
  end

  test "answers the value an old create sent under a name a filled field took since" do
    ops = [
      @rename_stage,
      add(:stage, :string, backfill: "x"),
      %{delete(:phase) | name: :phase}
    ]

    assert {:ok, %{"writes" => [created]}, info} =
             translate(batch([create(%{"stage" => "draft"})]), steps(ops))

    assert created["new_data"] == %{"stage" => "x"}
    assert info.untranslated_values == %{"0" => %{"stage" => "draft"}}
  end

  test "refuses an old create whose Elixir fn backfill returns what the field can't hold" do
    ops = [add(:due, :date, backfill: computed({:function, String, :upcase, [:stage]}))]

    assert translate(batch([create(%{"stage" => "soon"})]), steps(ops)) ==
             {:rejected, 0, :backfill_failed}
  end

  test "leaves out the values of an old update whose split raises" do
    ops = [
      add(:size, :integer, backfill: computed({:function, String, :to_integer, [:stage]})),
      delete(:stage)
    ]

    assert {:ok, %{"writes" => []}, info} =
             translate(batch([update(%{"stage" => "many"})]), steps(ops))

    assert info.untranslated_values == %{"0" => %{"stage" => "many"}}
  end

  # The steps as one chunk of their file.
  defp one_chunk(steps) do
    {_op, _pre_model, chunk_model, _chunk_model} = List.last(steps)

    Enum.map(steps, &put_elem(&1, 3, chunk_model))
  end

  defp update_level_op(changes),
    do: %{op: :update_attribute, entity_type: Task, name: :level, changes: changes}

  test "fills an old create with the default an attribute's chunk of its file leaves it" do
    ops = [add(:level, :integer, default: 3), update_level_op(default: 7)]

    assert {:ok, %{"writes" => [created]}, _info} =
             translate(batch([create(%{})]), one_chunk(steps(ops)))

    assert created["new_data"] == %{"level" => 7}
  end

  test "fills no default of an attribute its chunk of the file leaves optional or unique" do
    for changes <- [[optional: true], [unique: true]] do
      ops = [add(:level, :integer, default: 3), update_level_op(changes)]

      assert {:ok, %{"writes" => [created]}, _info} =
               translate(batch([create(%{})]), one_chunk(steps(ops)))

      assert created["new_data"] == %{}
    end
  end

  test "fills an old create with the default its chunk leaves an attribute it adds and retypes" do
    chunk =
      steps([
        add(:level, :integer, default: 3),
        update_level_op(type: :string, default: "8")
      ])

    assert {:ok, %{"writes" => [created]}, _info} =
             translate(batch([create(%{})]), one_chunk(chunk))

    assert created["new_data"] == %{"level" => "8"}

    # A chunk after it casts the value.
    {_op, _pre_model, retyped, _chunk_model} = List.last(chunk)

    steps = one_chunk(chunk) ++ steps([update_level_op(type: :integer, default: 1)], retyped)

    assert {:ok, %{"writes" => [cast]}, _info} = translate(batch([create(%{})]), steps)
    assert cast["new_data"] == %{"level" => 8}
  end

  test "casts a value once per chunk, from the type at its start to the one it leaves" do
    write = update(%{"stage" => "007", "signed_by" => "1.5"})

    chunk = [
      retype(:stage, :integer),
      retype(:signed_by, :integer),
      retype(:stage, :string),
      retype(:signed_by, :float)
    ]

    assert {:ok, %{"writes" => [translated]}, _info} =
             translate(batch([write]), one_chunk(steps(chunk)))

    assert translated["new_data"] == %{"stage" => "007", "signed_by" => 1.5}

    # Each op a chunk of its own casts it at each.
    assert {:ok, %{"writes" => [translated]}, _info} =
             translate(
               batch([update(%{"stage" => "007"})]),
               steps([retype(:stage, :integer), retype(:stage, :string)])
             )

    assert translated["new_data"] == %{"stage" => "7"}
  end

  test "casts a nil filled between two type changes of its chunk to the type the chunk leaves" do
    chunk = [
      retype(:stage, :integer),
      %{
        op: :update_attribute,
        entity_type: Task,
        line: 1,
        name: :stage,
        changes: [optional: true]
      },
      %{
        op: :update_attribute,
        entity_type: Task,
        line: 1,
        name: :stage,
        changes: [optional: false, default: 7]
      },
      retype(:stage, :string)
    ]

    assert {:ok, %{"writes" => [translated]}, _info} =
             translate(batch([update(%{"stage" => nil})]), one_chunk(steps(chunk)))

    assert translated["new_data"] == %{"stage" => "7"}
  end

  test "moves a counter its chunk leaves an integer" do
    tally = %{op: :add_attribute, entity_type: Task, name: :tally, type: :integer, opts: []}
    write = update(%{"tally" => 3}, attribute_ops: %{"tally" => %{"increment" => 1}})

    chunk =
      steps([retype(:tally, :float), retype(:tally, :integer)], Model.fold_op(@old_model, tally))

    assert {:ok, %{"writes" => [^write]}, _info} = translate(batch([write]), one_chunk(chunk))
  end

  test "casts a value of an attribute deleted and added again under its name after a cast in the chunk" do
    update_op = fn changes ->
      %{op: :update_attribute, entity_type: Task, line: 1, name: :stage, changes: changes}
    end

    chunk = [
      retype(:stage, :integer),
      delete(:stage),
      add(:stage, :integer, optional: true),
      update_op.(optional: false, default: 5),
      update_op.(type: :string, optional: true, default: nil)
    ]

    assert {:ok, %{"writes" => [created]}, _info} =
             translate(batch([create(%{"stage" => "007"})]), one_chunk(steps(chunk)))

    assert created["new_data"] == %{"stage" => "5"}
  end

  test "casts no default filled in the type its chunk leaves, retyped away from and back in the chunk" do
    ops = [
      add(:level, :string, default: "low"),
      update_level_op(type: :integer, default: 1),
      update_level_op(type: :string, default: "low")
    ]

    assert {:ok, %{"writes" => [created]}, _info} =
             translate(batch([create(%{})]), one_chunk(steps(ops)))

    assert created["new_data"] == %{"level" => "low"}
  end

  # A fill reads a row at rest, which is why it needs the database.
  @tag :database
  test "lands an old create without an optional value whose fill reads a field of another row gone since" do
    model = Model.fold_op(@old_model, %{add(:title, :string, []) | entity_type: Label})

    ops = [
      add(:board_title, :string, optional: true, backfill: computed({:name, [:board, :title]})),
      %{delete(:title) | entity_type: Label},
      %{op: :delete_relationship, entity_type: Task, name: :board}
    ]

    write = create(%{"board_id" => "9", "stage" => "a"})

    assert {:ok, %{"writes" => [created]}, info} =
             translate(batch([write]), steps(ops, model))

    assert created["new_data"] == %{"stage" => "a"}
    assert info.untranslated_values == %{"0" => %{"board_id" => "9"}}
  end

  test "fills an old create holding no reference whose fill reads a field through it gone since" do
    model = Model.fold_op(@old_model, %{add(:title, :string, []) | entity_type: Label})

    ops = [
      add(:board_title, :string,
        backfill: computed({:coalesce, [name: [:board, :title], name: [:stage]]})
      ),
      %{delete(:title) | entity_type: Label}
    ]

    assert {:ok, %{"writes" => [created]}, _info} =
             translate(batch([create(%{"stage" => "a"})]), steps(ops, model))

    assert created["new_data"]["board_title"] == "a"
  end

  test "lands an old create without an optional value whose fill raises" do
    ops = [
      add(:size, :integer,
        optional: true,
        backfill: computed({:function, String, :to_integer, [:stage]})
      ),
      delete(:stage)
    ]

    write = create(%{"stage" => "many", "signed_by" => "ann"})

    assert {:ok, %{"writes" => [created]}, info} = translate(batch([write]), steps(ops))

    assert created["new_data"] == %{"signed_by" => "ann"}
    assert info.untranslated_values == %{"0" => %{"stage" => "many"}}
  end

  test "refuses an old create whose fill raises only for a member required then and now" do
    size = fn opts ->
      add(:size, :integer, [
        {:backfill, computed({:function, String, :to_integer, [:stage]})} | opts
      ])
    end

    update_op = fn name, changes ->
      %{op: :update_attribute, entity_type: Task, name: name, changes: changes}
    end

    rename = %{op: :rename_attribute, entity_type: Task, from: :size, to: :weight}

    for ops <- [
          [size.([]), rename, update_op.(:weight, optional: true)],
          [size.(optional: true), update_op.(:size, optional: false)],
          [size.([]), rename, delete(:weight)]
        ] do
      assert {:ok, %{"writes" => [created]}, _info} =
               translate(batch([create(%{"stage" => "many"})]), steps(ops))

      assert created["new_data"] == %{"stage" => "many"}
    end

    assert translate(batch([create(%{"stage" => "many"})]), steps([size.([]), rename])) ==
             {:rejected, 0, :backfill_failed}
  end

  test "fills no old update from a reference widened since, all it carries" do
    ops = [
      add(:board_copy, :id, optional: true, backfill: computed({:name, [:board_id]})),
      widen(:board),
      %{op: :rename_relationship, entity_type: Task, from: :board, to: :boards}
    ]

    assert {:ok, %{"writes" => [link]}, info} =
             translate(batch([update(%{"board_id" => "9"})]), steps(ops))

    assert link == link("boards", "9")
    assert info.untranslated_values == %{}
  end

  # The fixture has no server-only attribute, so each is made one by the model alone.
  defp server_only(name, type, opts), do: add(name, type, [{:server_only, true} | opts])

  test "fills a server-only field of an old create for the later fills, and takes it from the write" do
    ops = [
      server_only(:score, :integer, default: 3),
      server_only(:code, :string, backfill: computed({:concat, [name: [:stage], value: "!"]})),
      add(:note, :string, backfill: computed({:concat, [name: [:code], value: "?"]}))
    ]

    assert {:ok, %{"writes" => [created]}, info} =
             translate(batch([create(%{"stage" => "a"})]), steps(ops))

    assert created["new_data"] == %{"note" => "a!?", "stage" => "a"}
    assert info.untranslated_values == %{}
  end

  test "says which fields a fill gave an old write and what each of its fields holds of it" do
    both = computed({:concat, [name: [:stage], name: [:signed_by]]})
    ops = [add(:note, :string, backfill: both), delete(:stage)]

    write = update(%{"signed_by" => "b", "stage" => "a"})

    assert {:ok, _raw, info} = translate(batch([write]), steps(ops))
    assert info.filled == %{"0" => ["note"]}

    assert info.holds == %{
             "0" => %{"note" => ["signed_by", "stage"], "signed_by" => ["signed_by"]}
           }
  end

  test "takes nothing from an old write when a field added since under its field's old name is deleted" do
    ops = [@rename_stage, add(:stage, :string, backfill: "x"), delete(:stage)]

    assert {:ok, %{"writes" => [created]}, info} =
             translate(batch([create(%{"stage" => "Hello"})]), steps(ops))

    assert created["new_data"] == %{"phase" => "Hello"}
    assert info.untranslated_values == %{}
  end

  test "says a field of an old write holds nothing a link of the write holds" do
    linked = computed({:function, Path, :join, [:stage, :board_id]})
    ops = [add(:note, :string, backfill: linked), delete(:stage), widen(:board)]

    write = update(%{"board_id" => "9", "stage" => "a"})

    assert {:ok, _raw, info} = translate(batch([write]), steps(ops))
    assert info.holds == %{"0" => %{"note" => ["stage"]}}
  end

  test "takes a field added since for no field an old write sent under its name" do
    both = computed({:concat, [name: [:phase], name: [:signed_by]]})
    ops = [@rename_stage, add(:stage, :string, backfill: both), delete(:signed_by)]

    write = update(%{"signed_by" => "b", "stage" => "a"})

    assert {:ok, %{"writes" => [updated]}, info} = translate(batch([write]), steps(ops))

    assert updated["new_data"] == %{"phase" => "a", "stage" => "ab"}
    assert info.filled == %{"0" => ["stage"]}
    assert info.holds == %{"0" => %{"phase" => ["stage"], "stage" => ["signed_by", "stage"]}}
  end

  test "reads no links of another row of an old batch that came of a hidden reference" do
    add_to_one = fn name, type, opts ->
      %{op: :add_relationship, entity_type: Task, line: 1, name: name, type: type, opts: opts}
    end

    # The first task's `owner` is what its hidden `code` says.
    model = Model.fold_op(@old_model, add_to_one.(:peer, Task, optional: true))
    source = computed({:function, Function, :identity, [:code]})

    ops = fn code_opts ->
      [
        add(:code, :string, code_opts),
        add_to_one.(:owner, Label, optional: true, backfill: source),
        widen(:owner),
        add(:total, :integer,
          optional: true,
          backfill: computed({:count, {:relationship, [:peer, :owner]}})
        )
      ]
    end

    writes = [
      create(%{"stage" => "9"}, id: "1"),
      create(%{"peer_id" => "1"}, id: "2"),
      create(%{}, id: "9", type: inspect(Label))
    ]

    total = fn code_opts ->
      assert {:ok, %{"writes" => written}, _info} =
               translate(batch(writes), steps(ops.(code_opts), model))

      Enum.find_value(written, fn write ->
        write["op"] == "create" and write["entity_id"] == "2" and write["new_data"]["total"]
      end)
    end

    for backfill <- ["9", computed({:concat, [name: [:stage], value: ""]})] do
      assert total.(backfill: backfill) == 1
      assert total.(backfill: backfill, server_only: true) == nil
    end
  end

  # An optional `peer` task, whose fields the fills below read.
  defp peer_model do
    Model.fold_op(@old_model, %{
      op: :add_relationship,
      entity_type: Task,
      name: :peer,
      opts: [optional: true],
      type: Task
    })
  end

  # The values the writes of a batch have after the steps, by the ids of their rows.
  defp values_by_id(writes, steps) do
    assert {:ok, %{"writes" => written}, _info} = translate(batch(writes), steps)

    for %{"new_data" => new_data} = write <- written,
        into: %{},
        do: {write["entity_id"], new_data}
  end

  # Adds a task's `code`, which no other row's fill may read when it's server-only.
  defp code(opts), do: add(:code, :string, [{:backfill, computed({:name, [:stage]})} | opts])

  # Makes the attribute required, its nils filled.
  defp fill_nils(name, term) do
    %{
      op: :update_attribute,
      entity_type: Task,
      line: 1,
      name: name,
      changes: [optional: false, backfill: computed(term)]
    }
  end

  test "reads no value of another row of an old batch made from links that came of a hidden reference" do
    ops = fn code_opts ->
      [
        code(code_opts),
        %{
          op: :add_relationship,
          entity_type: Task,
          line: 1,
          name: :owner,
          opts: [
            optional: true,
            backfill: computed({:function, Function, :identity, [:code]})
          ],
          type: Label
        },
        widen(:owner),
        add(:total, :integer,
          optional: true,
          backfill: computed({:count, {:relationship, [:owner]}})
        ),
        add(:peer_total, :integer, optional: true, backfill: computed({:name, [:peer, :total]}))
      ]
    end

    writes = [
      create(%{"stage" => "9"}, id: "1"),
      create(%{"peer_id" => "1"}, id: "2"),
      create_label(%{}, "9")
    ]

    for {code_opts, peer_total} <- [{[], 1}, {[server_only: true], nil}] do
      values = values_by_id(writes, steps(ops.(code_opts), peer_model()))

      assert values["1"]["total"] == 1
      assert values["2"]["peer_total"] == peer_total
    end
  end

  test "reads a field of another row of an old batch added again since a hidden one of its name was deleted" do
    ops = [
      code(server_only: true),
      add(:note, :string, optional: true, backfill: computed({:name, [:code]})),
      delete(:note),
      add(:note, :string, optional: true),
      add(:peer_note, :string,
        optional: true,
        backfill: computed({:coalesce, [name: [:peer, :note], value: "none"]})
      )
    ]

    writes = [create(%{"stage" => "a"}, id: "1"), create(%{"peer_id" => "1"}, id: "2")]

    assert values_by_id(writes, steps(ops, peer_model()))["2"]["peer_note"] == "none"
  end

  test "reads a field of another row of an old batch filled from a hidden one and then from what any row may read" do
    ops = fn source ->
      [
        server_only(:code, :string, optional: true, backfill: computed({:name, [:signed_by]})),
        add(:note, :string, optional: true, backfill: computed({:name, [:code]})),
        fill_nils(:note, source),
        add(:peer_note, :string, optional: true, backfill: computed({:name, [:peer, :note]}))
      ]
    end

    writes = [create(%{"stage" => "a"}, id: "1"), create(%{"peer_id" => "1"}, id: "2")]

    for {source, peer_note} <- [
          {{:coalesce, [name: [:stage], value: "none"]}, "a"},
          {{:coalesce, [name: [:code], value: "none"]}, nil}
        ] do
      values = values_by_id(writes, steps(ops.(source), peer_model()))

      assert values["1"]["note"] != nil
      assert values["2"]["peer_note"] == peer_note
    end
  end

  test "reads a field of another row of an old batch as it was before the op that fills it from a hidden one" do
    model = Model.fold_op(peer_model(), add(:note, :string, optional: true))

    ops = [
      code(server_only: true),
      fill_nils(:note, {:coalesce, [name: [:peer, :note], name: [:code]]})
    ]

    writes = [
      create(%{"stage" => "a"}, id: "1"),
      create(%{"peer_id" => "1", "stage" => "b"}, id: "2")
    ]

    values = values_by_id(writes, steps(ops, model))

    assert values["1"]["note"] == "a"
    assert values["2"]["note"] == "b"
  end

  test "leaves a sender's own value of a server-only field for the parse" do
    write = create(%{"score" => 9, "stage" => "a"})

    assert {:ok, %{"writes" => [created]}, _info} =
             translate(batch([write]), steps([server_only(:score, :integer, default: 3)]))

    assert created["new_data"] == %{"score" => 9, "stage" => "a"}
  end

  test "leaves out a field deleted since that only a server-only field was filled from" do
    ops = [
      server_only(:code, :string, backfill: computed({:concat, [name: [:stage], value: "!"]})),
      delete(:stage)
    ]

    writes = [create(%{"stage" => "a"}), update(%{"stage" => "b"})]

    assert {:ok, %{"writes" => [created]}, info} = translate(batch(writes), steps(ops))

    assert created["new_data"] == %{}
    assert info.untranslated_values == %{"0" => %{"stage" => "a"}, "1" => %{"stage" => "b"}}
  end

  test "fills a server-only field of an old update for the later fills, and takes it from the write" do
    ops = [
      server_only(:code, :string, backfill: computed({:concat, [name: [:stage], value: "!"]})),
      add(:note, :string, backfill: computed({:concat, [name: [:code], name: [:stage]]})),
      %{op: :rename_attribute, entity_type: Task, from: :code, to: :key},
      delete(:stage)
    ]

    assert {:ok, %{"writes" => [updated]}, info} =
             translate(batch([update(%{"stage" => "a"})]), steps(ops))

    assert updated["new_data"] == %{"note" => "a!a"}
    assert info.untranslated_values == %{}
  end

  test "takes a filled field made server-only since, under the name it has now" do
    ops = [
      add(:code, :string, backfill: "x"),
      %{op: :rename_attribute, entity_type: Task, from: :code, to: :key},
      %{op: :update_attribute, entity_type: Task, name: :key, changes: [server_only: true]}
    ]

    assert {:ok, %{"writes" => [created]}, info} =
             translate(batch([create(%{"stage" => "a"})]), steps(ops))

    assert created["new_data"] == %{"stage" => "a"}
    assert info.untranslated_values == %{}
  end

  test "fills a field an old update has a value of one made server-only since for" do
    ops = [
      add(:note, :string, backfill: computed({:concat, [name: [:stage], value: "!"]})),
      %{op: :update_attribute, entity_type: Task, name: :stage, changes: [server_only: true]}
    ]

    assert {:ok, %{"writes" => [updated]}, info} =
             translate(batch([update(%{"stage" => "a"})]), steps(ops))

    assert updated["new_data"] == %{"note" => "a!"}
    assert info.untranslated_values == %{}
  end

  test "fills a field an old update has a value of one the framework now writes for" do
    point =
      Model.fold(Model.empty(), [%{op: :create_entity_type, entity_type: @job}, @job_status])

    note = %{
      add(:note, :string, backfill: computed({:concat, [name: [:status], value: "!"]}))
      | entity_type: @job
    }

    write = update(%{"status" => "done"}, type: @job_label)

    assert {:ok, %{"writes" => [updated]}, info} =
             translate(batch([write]), steps([note | @job_attributes], point))

    assert updated["new_data"] == %{"note" => "done!"}
    assert info.untranslated_values == %{}
  end

  test "leaves out what an old update carried once every field filled from it is gone" do
    copy = add(:copy, :string, backfill: computed({:name, [:stage]}))

    chain = [
      copy,
      delete(:stage),
      server_only(:code, :string, backfill: computed({:name, [:copy]})),
      delete(:copy)
    ]

    renamed = [
      copy,
      delete(:stage),
      %{op: :rename_attribute, entity_type: Task, from: :copy, to: :draft},
      delete(:draft)
    ]

    for ops <- [[copy, delete(:stage), delete(:copy)], chain, renamed] do
      assert {:ok, %{"writes" => []}, info} =
               translate(batch([update(%{"stage" => "a"})]), steps(ops))

      assert info.untranslated_values == %{"0" => %{"stage" => "a"}}
    end
  end

  test "leaves out nothing of what a field filled through one gone since holds" do
    ops = [
      add(:copy, :string, backfill: computed({:name, [:stage]})),
      delete(:stage),
      %{op: :rename_attribute, entity_type: Task, from: :copy, to: :draft},
      add(:note, :string, backfill: computed({:name, [:draft]})),
      delete(:draft),
      %{op: :rename_attribute, entity_type: Task, from: :note, to: :body}
    ]

    assert {:ok, %{"writes" => [updated]}, info} =
             translate(batch([update(%{"stage" => "a"})]), steps(ops))

    assert updated["new_data"] == %{"body" => "a"}
    assert info.untranslated_values == %{}
  end

  test "lands an old create whose server-only fill no cast takes or raises" do
    size = fn opts, source ->
      server_only(:size, :string, [{:backfill, computed(source)} | opts])
    end

    for ops <- [
          [size.([], {:name, [:stage]}), retype(:size, :integer)],
          [size.([default: "x"], {:function, String, :to_integer, [:stage]})]
        ] do
      assert {:ok, %{"writes" => [created]}, _info} =
               translate(batch([create(%{"stage" => "many"})]), steps(ops))

      assert created["new_data"] == %{"stage" => "many"}
    end
  end

  test "runs the fills that don't read a value no cast took" do
    server_only_size = [
      server_only(:size, :string, backfill: computed({:name, [:stage]})),
      retype(:size, :integer),
      add(:title, :string, backfill: computed({:name, [:stage]})),
      delete(:stage)
    ]

    assert {:ok, %{"writes" => [created]}, info} =
             translate(batch([create(%{"stage" => "abc"})]), steps(server_only_size))

    assert created["new_data"] == %{"title" => "abc"}
    assert info.untranslated_values == %{}

    sent_stage = [
      retype(:stage, :integer),
      add(:title, :string, backfill: computed({:name, [:signed_by]})),
      delete(:stage)
    ]

    write = create(%{"signed_by" => "ann", "stage" => "abc"})

    assert {:ok, %{"writes" => [created]}, info} =
             translate(batch([write]), steps(sent_stage))

    assert created["new_data"] == %{"signed_by" => "ann", "title" => "ann"}
    assert info.untranslated_values == %{"0" => %{"stage" => "abc"}}
  end

  @size_or_zero {:coalesce, [name: [:size], value: 0]}

  # A fill of the `rank` of an old create from `size`, or a fallback.
  defp rank(opts), do: add(:rank, :integer, [{:backfill, computed(@size_or_zero)} | opts])

  # The `size` of an old create whose fill raises.
  defp failed_size(opts \\ []) do
    add(
      :size,
      :integer,
      [{:backfill, computed({:function, String, :to_integer, [:stage]})}] ++
        Keyword.put_new(opts, :optional, true)
    )
  end

  test "fills nothing from a value no cast took" do
    uncast = [
      server_only(:size, :string, backfill: computed({:name, [:stage]})),
      retype(:size, :integer)
    ]

    write = create(%{"stage" => "abc"})

    for term <- [{:name, [:size]}, @size_or_zero] do
      rank = fn opts -> add(:rank, :integer, [{:backfill, computed(term)} | opts]) end

      assert translate(batch([write]), steps(Enum.concat(uncast, [rank.([])]))) ==
               {:rejected, 0, :backfill_failed}

      assert {:ok, %{"writes" => [created]}, _info} =
               translate(batch([write]), steps(Enum.concat(uncast, [rank.(optional: true)])))

      assert created["new_data"] == %{"stage" => "abc"}
    end

    # A value the sender sent.
    ops = [
      @rename_stage,
      retype(:phase, :integer),
      add(:rank, :integer, optional: true, backfill: computed({:name, [:phase]})),
      delete(:phase)
    ]

    assert {:ok, %{"writes" => [created]}, info} = translate(batch([write]), steps(ops))

    assert created["new_data"] == %{}
    assert info.untranslated_values == %{"0" => %{"stage" => "abc"}}
  end

  test "fills from a field added since under the name of one holding a value no cast took" do
    ops = [
      retype(:stage, :integer),
      @rename_stage,
      add(:stage, :string, backfill: "x"),
      add(:title, :string, backfill: computed({:name, [:stage]})),
      delete(:phase)
    ]

    assert {:ok, %{"writes" => [created]}, _info} =
             translate(batch([create(%{"stage" => "abc"})]), steps(ops))

    assert created["new_data"] == %{"stage" => "x", "title" => "x"}
  end

  test "fills nothing from a field a fill couldn't give an old create" do
    write = create(%{"stage" => "many"})

    rename = %{op: :rename_attribute, entity_type: Task, from: :size, to: :mass}
    back = %{op: :rename_attribute, entity_type: Task, from: :mass, to: :size}

    middle = [
      add(:middle, :integer, optional: true, backfill: computed({:name, [:size]})),
      delete(:size),
      %{op: :rename_attribute, entity_type: Task, from: :middle, to: :size}
    ]

    for failed <- [
          [failed_size()],
          [failed_size(optional: false, server_only: true)],
          [failed_size(), rename, back],
          [failed_size() | middle]
        ] do
      assert translate(batch([write]), steps(Enum.concat(failed, [rank([])]))) ==
               {:rejected, 0, :backfill_failed}

      assert {:ok, %{"writes" => [created]}, _info} =
               translate(batch([write]), steps(Enum.concat(failed, [rank(optional: true)])))

      assert created["new_data"] == %{"stage" => "many"}
    end
  end

  test "fills from a field once a fill couldn't give it and a later step does, or another takes its name" do
    tighten = %{
      op: :update_attribute,
      entity_type: Task,
      name: :size,
      changes: [optional: false, default: 3]
    }

    read = add(:copy, :integer, backfill: computed({:name, [:size]}))
    write = create(%{"stage" => "many"})

    assert {:ok, %{"writes" => [created]}, _info} =
             translate(batch([write]), steps([failed_size(), tighten, read]))

    assert created["new_data"] == %{"copy" => 3, "size" => 3, "stage" => "many"}

    ops = [failed_size(), delete(:size), add(:size, :integer, optional: true), rank([])]

    assert {:ok, %{"writes" => [created]}, _info} = translate(batch([write]), steps(ops))
    assert created["new_data"] == %{"stage" => "many", "rank" => 0}
  end

  # A backfill giving nothing.
  @doc false
  @spec no_size(String.t()) :: nil
  def no_size(_stage), do: nil

  test "fills the fallback for a field filled with nil, or not filled" do
    filled =
      add(:size, :integer,
        optional: true,
        backfill: computed({:function, __MODULE__, :no_size, [:stage]})
      )

    assert {:ok, %{"writes" => [created]}, _info} =
             translate(batch([create(%{"stage" => "a"})]), steps([filled, rank([])]))

    assert created["new_data"] == %{"size" => nil, "stage" => "a", "rank" => 0}

    unfilled = add(:size, :integer, optional: true)

    assert {:ok, %{"writes" => [created]}, _info} =
             translate(batch([create(%{"stage" => "a"})]), steps([unfilled, rank([])]))

    assert created["new_data"] == %{"stage" => "a", "rank" => 0}
  end

  # A fill reads a row at rest, which is why it needs the database.
  @tag :database
  test "fills nothing through a reference a fill couldn't give an old create" do
    model =
      Enum.reduce(
        [
          %{op: :add_relationship, entity_type: Label, name: :parent, type: Label, opts: []},
          %{add(:title, :string, []) | entity_type: Label}
        ],
        @old_model,
        &Model.fold_op(&2, &1)
      )

    failed = %{
      op: :add_relationship,
      entity_type: Task,
      line: 1,
      name: :owner,
      type: Label,
      opts: [optional: true, backfill: computed({:name, [:board, :parent_id]})]
    }

    gone = %{op: :delete_relationship, entity_type: Label, name: :parent}

    rename = fn from, to ->
      %{op: :rename_relationship, entity_type: Task, from: from, to: to}
    end

    through = fn name ->
      {:coalesce, [name: [name, :title], value: "none"]}
    end

    reads = fn {type, term}, opts -> add(:note, type, [{:backfill, computed(term)} | opts]) end

    for {ops, read} <- [
          {[failed], {:string, through.(:owner)}},
          {[failed], {:id, {:coalesce, [name: [:owner_id], name: [:board_id]]}}},
          {[failed, rename.(:owner, :keeper)], {:string, through.(:keeper)}},
          {[failed, widen(:owner)], {:integer, {:count, {:relationship, [:owner]}}}},
          {[failed, widen(:owner), rename.(:owner, :keepers)],
           {:integer, {:count, {:relationship, [:keepers]}}}}
        ] do
      write = create(%{"board_id" => "9"})

      assert translate(batch([write]), steps(ops ++ [reads.(read, []), gone], model)) ==
               {:rejected, 0, :backfill_failed}

      assert {:ok, %{"writes" => [created]}, _info} =
               translate(
                 batch([write]),
                 steps(ops ++ [reads.(read, optional: true), gone], model)
               )

      assert created["new_data"] == %{"board_id" => "9"}
    end
  end

  test "keeps a sender's value under the name a filled field was renamed to, beside a link" do
    ops = [
      widen(:board),
      add(:code, :string, backfill: "x"),
      %{op: :rename_attribute, entity_type: Task, from: :code, to: :key},
      %{op: :update_attribute, entity_type: Task, name: :key, changes: [server_only: true]}
    ]

    write = create(%{"board_id" => "9", "key" => "mine"})

    assert {:ok, %{"writes" => [created, _link]}, _info} = translate(batch([write]), steps(ops))
    assert created["new_data"]["key"] == "mine"
  end

  test "takes a filled field the framework writes since" do
    point = Model.fold(Model.empty(), [%{op: :create_entity_type, entity_type: @job}])
    status = %{@job_status | opts: [default: "new"]}

    assert {:ok, %{"writes" => [created]}, info} =
             translate(
               batch([create(%{}, type: @job_label)]),
               steps([status | @job_attributes], point)
             )

    assert created["new_data"] == %{}
    assert info.untranslated_values == %{}
  end

  test "takes a filled reference the framework writes since" do
    point = Model.fold(Model.empty(), [%{op: :create_entity_type, entity_type: @job}])
    actor = Map.put(%{@job_actor | opts: [backfill: "9"]}, :line, 1)

    assert {:ok, %{"writes" => [created]}, info} =
             translate(
               batch([create(%{}, type: @job_label)]),
               steps([actor, @job_status | @job_attributes], point)
             )

    assert created["new_data"] == %{}
    assert info.untranslated_values == %{}
  end

  test "fills a reference of a type made a job since that is the app's own" do
    point = Model.fold(Model.empty(), [%{op: :create_entity_type, entity_type: @job}])
    parent = Map.put(%{@job_actor | name: :parent, opts: [backfill: "9"]}, :line, 1)

    assert {:ok, %{"writes" => [created]}, _info} =
             translate(
               batch([create(%{}, type: @job_label)]),
               steps([parent, @job_status | @job_attributes], point)
             )

    assert created["new_data"] == %{"parent_id" => "9"}
  end

  test "fills an old update holding no reference whose fill reads a field through it gone since" do
    model = Model.fold_op(@old_model, %{add(:title, :string, []) | entity_type: Label})

    ops = [
      add(:board_title, :string,
        backfill: computed({:coalesce, [name: [:board, :title], name: [:stage]]})
      ),
      %{delete(:title) | entity_type: Label},
      delete(:stage)
    ]

    assert {:ok, %{"writes" => [updated]}, _info} =
             translate(
               batch([update(%{"board_id" => nil, "stage" => "a"})]),
               steps(ops, model)
             )

    assert updated["new_data"] == %{"board_id" => nil, "board_title" => "a"}
  end

  # A fill reads a row at rest, which is why it needs the database.
  @tag :database
  test "lands an old create without a to-one its fill can't read, named as a required attribute" do
    model =
      Model.fold_op(@old_model, %{
        op: :add_relationship,
        entity_type: Label,
        name: :parent,
        type: Label,
        opts: []
      })

    ops = [
      %{
        op: :add_relationship,
        entity_type: Task,
        line: 1,
        name: :stage,
        type: Label,
        opts: [optional: true, backfill: computed({:name, [:board, :parent_id]})]
      },
      %{op: :rename_attribute, entity_type: Task, from: :stage, to: :phase},
      %{op: :delete_relationship, entity_type: Label, name: :parent}
    ]

    assert {:ok, %{"writes" => [created]}, _info} =
             translate(
               batch([create(%{"board_id" => "9", "stage" => "a"})]),
               steps(ops, model)
             )

    assert created["new_data"] == %{"board_id" => "9", "phase" => "a"}
  end

  defp widen(name, target \\ Label), do: update_relationship(name, type: [target])

  defp update_relationship(name, changes),
    do: %{op: :update_relationship, entity_type: Task, name: name, changes: changes}

  test "turns an old create setting a to-one widened since into the create and a link" do
    writes = [create(%{"board_id" => "7", "stage" => "a"}), update(%{"stage" => "b"})]

    assert {:ok, %{"writes" => [created, link, updated]}, info} =
             translate(batch(writes), steps([widen(:board)]))

    assert created == create(%{"stage" => "a"})
    assert link == joined_link("board", "7")
    assert updated == Enum.at(writes, 1)

    assert info == %{
             filled: %{},
             holds: %{},
             late_edits: [],
             leads: %{},
             logged: %{},
             logs_elsewhere?: false,
             made: %{},
             made_for: %{},
             moved: %{},
             names: %{
               "0" => %{"board" => "board_id"},
               "1" => %{"board" => "board_id"}
             },
             next_ways: %{},
             positions: [0, 0, 1],
             settled: %{},
             superseded: %{},
             unchanged: %{},
             untranslated_values: %{},
             unwritten: %{},
             ways: nil
           }
  end

  test "keeps the links of an old create in its call, before the one a fill gave it" do
    owner = %{
      op: :add_relationship,
      entity_type: Task,
      line: 1,
      name: :owner,
      type: Label,
      opts: [backfill: computed({:name, [:board_id]})]
    }

    writes = [create(%{"board_id" => "7"}), joined_link("tags", "2")]

    assert {:ok, %{"writes" => [created, sent, own, filled]}, info} =
             translate(batch(writes), steps([owner, widen(:board), widen(:owner)]))

    assert created == create(%{})
    assert sent == joined_link("board", "7")
    assert own == joined_link("tags", "2")
    assert filled == link("owner", "7")
    assert info.leads == %{}
    assert info.positions == [0, 0, 1, 0]
  end

  test "turns an old update setting a to-one widened since into the update and a link of its call" do
    writes = [
      update(%{"board_id" => "7", "stage" => "a"},
        base_revisions: %{"board_id" => 2, "stage" => 3}
      ),
      edge("add_relationship", same_call: true)
    ]

    assert {:ok, %{"writes" => [updated, link, follower]}, info} =
             translate(batch(writes), steps([widen(:board)]))

    assert updated["new_data"] == %{"stage" => "a"}
    assert updated["base_revisions"] == %{"stage" => 3}
    assert link == joined_link("board", "7")
    assert follower == Enum.at(writes, 1)
    assert info.positions == [0, 0, 1]
    assert info.untranslated_values == %{}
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
    assert info.untranslated_values == %{}
  end

  test "keeps the update of a link whose amounts still move" do
    write = update(%{"board_id" => "7"}, attribute_ops: %{"tally" => %{"increment" => 1}})

    assert {:ok, %{"writes" => [updated, link]}, _info} =
             translate(batch([write]), steps([widen(:board)]))

    assert updated["attribute_ops"] == %{"tally" => %{"increment" => 1}}
    assert link["same_call"] == true
  end

  test "drops an old update emptied by a later step, its link opening the call" do
    write = update(%{"board_id" => "7", "stage" => "a"})

    assert {:ok, %{"writes" => [link]}, info} =
             translate(batch([write]), steps([widen(:board), delete(:stage)]))

    assert link == link("board", "7")
    assert info.positions == [0]
    assert info.untranslated_values == %{"0" => %{"stage" => "a"}}
  end

  test "turns an old update setting only two to-ones widened since into the links of one call" do
    board_2 = %{op: :add_relationship, entity_type: Task, name: :board_2, type: Label, opts: []}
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
      update(%{"board_id" => nil}, base_revisions: %{"board_id" => 2})
    ]

    assert {:ok, %{"writes" => [created, updated]}, info} =
             translate(batch(writes), steps([widen(:board)]))

    assert created["new_data"] == %{"stage" => "a"}
    assert updated["new_data"] == %{"stage" => "b"}
    assert info.positions == [0, 1]

    assert info.untranslated_values == %{"1" => %{"board_id" => nil}, "2" => %{"board_id" => nil}}
  end

  test "leaves out no nil an old create sent of a deleted or withheld field" do
    ops = [
      @rename_stage,
      delete(:phase),
      %{
        op: :update_attribute,
        entity_type: Task,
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

    assert created["new_data"] == %{}
    assert updated["new_data"] == %{"state" => "open"}

    assert info.untranslated_values == %{
             "1" => %{"signed_by" => "ann"},
             "2" => %{"signed_by" => nil, "stage" => nil}
           }
  end

  test "judges the nil an old create sent by the value it sent, not by what a fill made of it" do
    ops = [
      %{
        op: :update_attribute,
        entity_type: Task,
        name: :stage,
        changes: [optional: false, backfill: "filled"],
        line: 1
      },
      delete(:stage)
    ]

    model =
      Model.fold_op(@old_model, %{
        op: :update_attribute,
        entity_type: Task,
        name: :stage,
        changes: [optional: true]
      })

    assert {:ok, %{"writes" => [created]}, info} =
             translate(batch([create(%{"stage" => nil})]), steps(ops, model))

    assert created["new_data"] == %{}
    assert info.untranslated_values == %{}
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
        base_revisions: %{"board_id" => 2},
        old_data: %{"board_id" => "7"}
      ),
      edge("add_relationship", same_call: true)
    ]

    assert {:ok, %{"writes" => [updated, link, removal, follower]}, info} =
             translate(batch(writes), steps([widen(:board)]))

    assert updated["new_data"] == %{"stage" => "a"}
    assert updated["base_revisions"] == %{}
    assert updated["old_data"] == %{}
    assert link == joined_link("board", "8")
    assert removal == joined_removal("board", "7")
    assert follower == Enum.at(writes, 1)

    assert info == %{
             filled: %{},
             holds: %{},
             late_edits: [],
             leads: %{},
             logged: %{},
             logs_elsewhere?: false,
             made: %{},
             made_for: %{},
             moved: %{},
             names: %{"0" => %{"board" => "board_id"}, "1" => %{"board" => "board_id"}},
             next_ways: %{},
             positions: [0, 0, 0, 1],
             settled: %{},
             superseded: %{},
             unchanged: %{},
             untranslated_values: %{},
             unwritten: %{},
             ways: nil
           }
  end

  test "turns an old update only moving a to-one widened since into the link leading the removal" do
    write = update(%{"board_id" => "8"}, old_data: %{"board_id" => "7"})

    assert {:ok, %{"writes" => [link, removal]}, info} =
             translate(batch([write]), steps([widen(:board)]))

    assert link == link("board", "8")
    assert removal == joined_removal("board", "7")
    assert info.leads == %{}
    assert info.positions == [0, 0]
  end

  test "turns an old update clearing a to-one widened since into the removal" do
    writes = [
      update(%{"board_id" => nil}, old_data: %{"board_id" => "7"}),
      edge("add_relationship", same_call: true),
      update(%{"board_id" => nil, "stage" => "a"}, old_data: %{"board_id" => "8"})
    ]

    assert {:ok, %{"writes" => [removal_1, follower, updated, removal_2]}, info} =
             translate(batch(writes), steps([widen(:board)]))

    assert removal_1 == removal("board", "7")
    assert follower == Enum.at(writes, 1)
    assert updated["new_data"] == %{"stage" => "a"}
    assert removal_2 == joined_removal("board", "8")
    assert info.leads == %{}
    assert info.untranslated_values == %{}
    assert info.positions == [0, 1, 2, 2]
  end

  test "stamps the edges of a to-one widened since as the old write they come from" do
    writes = [
      %{create(%{"board_id" => "7"}) | "stamp" => 6},
      %{update(%{"board_id" => "8"}) | "stamp" => 7},
      %{update(%{"board_id" => "9"}, old_data: %{"board_id" => "8"}) | "stamp" => 8}
    ]

    assert {:ok, %{"writes" => [_created | edges]}, _info} =
             translate(batch(writes), steps([widen(:board)]))

    assert Enum.map(edges, &{&1["op"], &1["target_id"], &1["stamp"]}) == [
             {"add_relationship", "7", 6},
             {"add_relationship", "8", 7},
             {"add_relationship", "9", 8},
             {"delete_relationship", "8", 8}
           ]
  end

  test "removes no target an old update of a to-one widened since doesn't move it off" do
    writes = [
      update(%{"board_id" => "7"}, old_data: %{"board_id" => "7"}),
      update(%{"board_id" => "7"}, old_data: %{"board_id" => nil}),
      update(%{"board_id" => nil}, old_data: %{"board_id" => nil})
    ]

    assert {:ok, %{"writes" => [link_1, link_2]}, info} =
             translate(batch(writes), steps([widen(:board)]))

    assert link_1 == link("board", "7")
    assert link_2 == link("board", "7")
    assert info.untranslated_values == %{}
    assert info.positions == [0, 1]
    assert info.unwritten == %{"2" => %{"board_id" => nil}}
  end

  test "spells what an old batch sent that writes nothing the way it spelled it" do
    ops = [
      %{op: :rename_relationship, entity_type: Task, from: :board, to: :panel},
      widen(:panel),
      %{op: :rename_relationship, entity_type: Task, from: :tags, to: :labels},
      %{op: :delete_relationship, entity_type: Task, name: :labels}
    ]

    writes = [
      update(%{"board_id" => nil}, old_data: %{"board_id" => nil}),
      removal("tags", "7")
    ]

    assert {:ok, %{"writes" => []}, info} = translate(batch(writes), steps(ops))

    assert info.untranslated_values == %{}
    assert info.unwritten == %{"0" => %{"board_id" => nil}, "1" => %{"tags" => "7"}}
  end

  test "keeps the writes joined to an old update clearing a to-one widened since that held nothing" do
    writes = [
      update(%{"board_id" => nil}, old_data: %{"board_id" => nil}),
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
      update(%{"board_id" => "8"}, old_data: %{"board_id" => "7"}),
      update(%{"board_id" => "9"}, old_data: %{"board_id" => "8"})
    ]

    assert {:ok, %{"writes" => [_created | edges]}, _info} =
             translate(batch(writes), steps([widen(:board)]))

    assert edges == [
             joined_link("board", "7"),
             link("board", "8"),
             joined_removal("board", "7"),
             link("board", "9"),
             joined_removal("board", "8")
           ]
  end

  test "takes the previous target of a to-one through the renames before and after its widen" do
    ops = [
      %{op: :rename_relationship, entity_type: Task, from: :board, to: :panel},
      %{op: :rename_relationship, entity_type: Task, from: :panel, to: :pane},
      widen(:pane),
      %{op: :rename_relationship, entity_type: Task, from: :pane, to: :sheets}
    ]

    write = update(%{"board_id" => "8"}, old_data: %{"board_id" => "7"})

    assert {:ok, %{"writes" => [link, removal]}, info} = translate(batch([write]), steps(ops))

    assert link == link("sheets", "8")
    assert removal == joined_removal("sheets", "7")
    assert info.names == %{"0" => %{"sheets" => "board_id"}}

    assert {:ok, %{"writes" => [renamed]}, _info} =
             translate(batch([write]), steps(Enum.take(ops, 2)))

    assert renamed["new_data"] == %{"pane_id" => "8"}
    assert renamed["old_data"] == %{"pane_id" => "7"}
  end

  test "takes the previous target of a to-one with the field when it's deleted" do
    delete_board = %{op: :delete_relationship, entity_type: Task, name: :board}

    writes = [
      update(%{"board_id" => "8", "stage" => "a"}, old_data: %{"board_id" => "7"}),
      update(%{"board_id" => nil}, old_data: %{"board_id" => "7"})
    ]

    assert {:ok, %{"writes" => [updated]}, info} =
             translate(batch(writes), steps([delete_board]))

    assert updated["new_data"] == %{"stage" => "a"}
    assert updated["old_data"] == %{}
    assert info.untranslated_values == %{"0" => %{"board_id" => "8"}, "1" => %{"board_id" => nil}}
  end

  test "leaves out what an old update set a to-one widened and deleted since to, not what it was" do
    ops = [widen(:board), %{op: :delete_relationship, entity_type: Task, name: :board}]

    writes = [
      update(%{"board_id" => "8"}, old_data: %{"board_id" => "7"}),
      update(%{"board_id" => nil}, old_data: %{"board_id" => "7"}),
      update(%{"board_id" => nil, "stage" => "a"}, old_data: %{"board_id" => nil})
    ]

    assert {:ok, %{"writes" => [updated]}, info} = translate(batch(writes), steps(ops))

    assert updated["new_data"] == %{"stage" => "a"}
    assert info.untranslated_values == %{"0" => %{"board_id" => "8"}, "1" => %{"board_id" => nil}}
  end

  test "leaves out no nil of a to-one widened and deleted since that a fill read" do
    ops = [
      %{
        op: :add_relationship,
        entity_type: Task,
        line: 1,
        name: :owner,
        type: Label,
        opts: [optional: true, backfill: computed({:name, [:board_id]})]
      },
      widen(:board),
      %{op: :delete_relationship, entity_type: Task, name: :board}
    ]

    write = update(%{"board_id" => nil}, old_data: %{"board_id" => "7"})

    assert {:ok, %{"writes" => [updated]}, info} = translate(batch([write]), steps(ops))

    assert updated["new_data"] == %{"owner_id" => nil}
    assert info.untranslated_values == %{}
  end

  test "leaves out a reference only read by fills of links gone since" do
    copy = %{
      op: :add_relationship,
      entity_type: Task,
      line: 1,
      name: :copy,
      type: Label,
      opts: [optional: true, backfill: computed({:name, [:board_id]})]
    }

    delete = fn name -> %{op: :delete_relationship, entity_type: Task, name: name} end
    rename = %{op: :rename_relationship, entity_type: Task, from: :copy, to: :twin}

    for ops <- [
          [copy, delete.(:board), widen(:copy), delete.(:copy)],
          [copy, delete.(:board), widen(:copy), rename, delete.(:twin)],
          [copy, widen(:board), delete.(:board), delete.(:copy)],
          [copy, widen(:board), delete.(:board), widen(:copy), delete.(:copy)]
        ] do
      assert {:ok, %{"writes" => [created]}, info} =
               translate(batch([create(%{"board_id" => "9", "stage" => "a"})]), steps(ops))

      assert created["new_data"] == %{"stage" => "a"}
      assert info.untranslated_values == %{"0" => %{"board_id" => "9"}}

      assert {:ok, %{"writes" => []}, info} =
               translate(batch([update(%{"board_id" => "9"})]), steps(ops))

      assert info.untranslated_values == %{"0" => %{"board_id" => "9"}}
    end

    # The nil an update cleared the reference with goes the same way.
    write = update(%{"board_id" => nil}, old_data: %{"board_id" => "7"})
    gone_ops = [copy, widen(:board), delete.(:board), delete.(:copy)]

    assert {:ok, %{"writes" => []}, info} = translate(batch([write]), steps(gone_ops))
    assert info.untranslated_values == %{"0" => %{"board_id" => nil}}

    # One the links of a widened relationship still hold isn't left out.
    kept_ops = [copy, widen(:board), delete.(:board), widen(:copy)]

    assert {:ok, %{"writes" => [_created, link]}, info} =
             translate(batch([create(%{"board_id" => "9"})]), steps(kept_ops))

    assert link == link("copy", "9")
    assert info.untranslated_values == %{}
  end

  test "links an old update's nil filled since to what it was filled with, off its previous target" do
    model = Model.fold_op(@old_model, update_relationship(:board, optional: true))

    tighten =
      :board
      |> update_relationship(optional: false, backfill: "9")
      |> Map.put(:line, 1)

    write = update(%{"board_id" => nil}, old_data: %{"board_id" => "7"})

    assert {:ok, %{"writes" => [link, removal]}, info} =
             translate(batch([write]), steps([tighten, widen(:board)], model))

    assert link == link("board", "9")
    assert removal == joined_removal("board", "7")
    assert info.untranslated_values == %{}
  end

  test "refuses an old update moving a to-one widened since of a type deleted since" do
    writes = [
      update(%{"stage" => "a"}, type: @old_task_label),
      update(%{"board_id" => "8", "stage" => "a"}, old_data: %{"board_id" => "7"})
    ]

    assert translate(
             batch(writes),
             steps([widen(:board), %{op: :delete_entity_type, entity_type: Task}])
           ) ==
             {:rejected, 1, :deleted_entity_type}
  end

  test "keeps the previous target of a to-one an old update sets that isn't widened" do
    board_2 = %{op: :add_relationship, entity_type: Task, name: :board_2, type: Label, opts: []}
    model = Model.fold_op(@old_model, board_2)

    write =
      update(%{"board_id" => "8", "board_2_id" => "6"},
        old_data: %{"board_id" => "7", "board_2_id" => "5"}
      )

    assert {:ok, %{"writes" => [updated, _link, _removal]}, _info} =
             translate(batch([write]), steps([widen(:board)], model))

    assert updated["new_data"] == %{"board_2_id" => "6"}
    assert updated["old_data"] == %{"board_2_id" => "5"}
  end

  test "leaves malformed previous targets for the parse to refuse" do
    delete_board = %{op: :delete_relationship, entity_type: Task, name: :board}
    rename_board = %{op: :rename_relationship, entity_type: Task, from: :board, to: :panel}

    for old_data <- ["nope", 5, ["board_id"], %{"stage" => "7"}, %{"tags_id" => "7"}, %{1 => 2}],
        ops <- [
          [widen(:board)],
          [widen(:board), delete(:stage)],
          [delete_board],
          [rename_board, widen(:panel)]
        ] do
      write = update(%{"board_id" => nil}, old_data: old_data)

      assert {:ok, %{"writes" => [%{"old_data" => ^old_data, "op" => "update"}]}, _info} =
               translate(batch([write]), steps(ops))
    end
  end

  test "leaves a previous target no update setting the reference carries for the parse to refuse" do
    delete_board = %{op: :delete_relationship, entity_type: Task, name: :board}
    not_setting = update(%{"stage" => "a"}, old_data: %{"board_id" => "7"})

    for op <- [widen(:board), delete_board, delete(:stage)] do
      assert {:ok, %{"writes" => [%{"old_data" => %{"board_id" => "7"}, "op" => "update"}]},
              _info} =
               translate(batch([not_setting]), steps([op]))
    end

    created =
      %{"board_id" => "8"}
      |> create()
      |> Map.put("old_data", %{"board_id" => "7"})

    assert {:ok, %{"writes" => [%{"old_data" => %{"board_id" => "7"}, "op" => "create"}, _link]},
            _info} =
             translate(batch([created]), steps([widen(:board)]))
  end

  test "leaves a previous target neither text nor nil for the parse to refuse" do
    delete_board = %{op: :delete_relationship, entity_type: Task, name: :board}
    write = update(%{"board_id" => nil}, old_data: %{"board_id" => 5})

    for op <- [widen(:board), delete_board] do
      assert {:ok,
              %{"writes" => [%{"old_data" => %{"board_id" => 5}, "op" => "update"} | _edges]},
              _info} = translate(batch([write]), steps([op]))
    end
  end

  test "turns an old update moving two to-ones widened since into the edges of one call" do
    board_2 = %{op: :add_relationship, entity_type: Task, name: :board_2, type: Label, opts: []}
    model = Model.fold_op(@old_model, board_2)

    write =
      update(%{"board_id" => "8", "board_2_id" => nil},
        old_data: %{"board_id" => "7", "board_2_id" => "5"}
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
      "entity_type" => @label,
      "entity_id" => "1",
      "base_revisions" => %{"board_id" => 2, "stage" => 3},
      "stamp" => 5
    }

    assert {:ok, %{"writes" => [deleted]}, info} =
             translate(batch([write]), steps([widen(:board)]))

    assert deleted["base_revisions"] == %{"stage" => 3}
    assert info.untranslated_values == %{}
  end

  test "names the reference field for a relationship renamed before and after it was widened" do
    ops = [
      %{op: :rename_relationship, entity_type: Task, from: :board, to: :panel},
      widen(:panel),
      %{op: :rename_relationship, entity_type: Task, from: :panel, to: :sheets}
    ]

    assert {:ok, %{"writes" => [link]}, info} =
             translate(batch([update(%{"board_id" => "7"})]), steps(ops))

    assert link == link("sheets", "7")
    assert info.names == %{"0" => %{"sheets" => "board_id"}}
  end

  test "leaves out a reference an old write set of a relationship widened and deleted since" do
    ops = [
      %{op: :rename_relationship, entity_type: Task, from: :board, to: :panel},
      widen(:panel),
      %{op: :delete_relationship, entity_type: Task, name: :panel}
    ]

    writes = [update(%{"board_id" => "7"}), create(%{"board_id" => "8", "stage" => "a"}, id: "2")]

    assert {:ok, %{"writes" => [created]}, info} = translate(batch(writes), steps(ops))

    assert created["new_data"] == %{"stage" => "a"}
    assert info.names == %{}

    assert info.untranslated_values == %{"0" => %{"board_id" => "7"}, "1" => %{"board_id" => "8"}}
  end

  test "links an old create to what a to-one added and widened since was filled with" do
    add_owner = %{
      op: :add_relationship,
      entity_type: Task,
      line: 1,
      name: :owner,
      type: Label,
      opts: [backfill: computed({:name, [:board_id]})]
    }

    writes = [create(%{"board_id" => "7"})]

    assert {:ok, %{"writes" => [created, link]}, _info} =
             translate(batch(writes), steps([add_owner, widen(:owner)]))

    assert created["new_data"] == %{"board_id" => "7"}
    assert link == link("owner", "7")

    # The write sent nothing for it, so nothing of the write's goes with it.
    delete_owner = %{op: :delete_relationship, entity_type: Task, name: :owner}

    assert {:ok, %{"writes" => [_created]}, info} =
             translate(batch(writes), steps([add_owner, widen(:owner), delete_owner]))

    assert info.untranslated_values == %{}
  end

  test "relabels the link of an old write whose type is renamed after a widen" do
    new_task = Hologram.Test.Fixtures.Policy.NewTask
    ops = [widen(:board), %{op: :rename_entity_type, from: Task, to: new_task}]

    assert {:ok, %{"writes" => [created, link]}, _info} =
             translate(batch([create(%{"board_id" => "7"})]), steps(ops))

    assert created["entity_type"] == inspect(new_task)
    assert link["entity_type"] == inspect(new_task)
  end

  test "keeps the reference an old write sets of a to-one retargeted or made optional since" do
    writes = [update(%{"board_id" => "7"})]

    ops = [
      update_relationship(:board, type: Task),
      update_relationship(:board, optional: true)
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

  test "leaves a malformed call marker on an old update, its reference linked, for the parse to refuse" do
    marked =
      %{"board_id" => "7"}
      |> update()
      |> Map.put("same_call", false)

    assert {:ok, %{"writes" => [%{"op" => "update", "same_call" => false}, _link]}, _info} =
             translate(batch([marked]), steps([widen(:board)]))
  end

  test "keeps an old update with a call marker that writes nothing, for the parse to refuse" do
    emptied = [
      {update(%{"board_id" => nil}, old_data: %{"board_id" => nil}), widen(:board)},
      {update(%{"signed_by" => "Ada"}), @delete_signed_by}
    ]

    for marker <- [true, false], {write, op} <- emptied do
      marked = Map.put(write, "same_call", marker)

      assert {:ok,
              %{"writes" => [%{"new_data" => %{}, "op" => "update", "same_call" => ^marker}]},
              _info} = translate(batch([marked]), steps([op]))

      assert {:ok, %{"writes" => []}, _info} = translate(batch([write]), steps([op]))
    end
  end

  # The old model with the attributes a place has, whose rows the moves below make from the tasks'.
  defp place_model(ops \\ []) do
    attributes =
      for name <- [:street, :city] do
        %{
          op: :add_attribute,
          entity_type: Label,
          name: name,
          type: :string,
          opts: [optional: true]
        }
      end

    Enum.reduce(attributes ++ ops, @old_model, &Model.fold_op(&2, &1))
  end

  # The ops moving a task's `stage` to a place of its own, as its street.
  defp move_stage(opts \\ [optional: true], given \\ [street: {:name, [:stage]}]),
    do: move_stage_then([], opts, given)

  # The same, with the given ops after them.
  defp move_stage_then(ops, opts \\ [optional: true], given \\ [street: {:name, [:stage]}]),
    do: [add_place(opts, given), delete(:stage) | ops]

  defp add_place(opts, given) do
    %{
      op: :add_relationship,
      entity_type: Task,
      line: 1,
      name: :place,
      opts: [{:backfill, computed({:create, given})} | opts],
      type: Label
    }
  end

  defp update_label_op(name, changes),
    do: %{op: :update_attribute, entity_type: Label, line: 1, name: name, changes: changes}

  defp add_label_relationship(name, opts) do
    %{op: :add_relationship, entity_type: Label, line: 1, name: name, opts: opts, type: Task}
  end

  defp delete_relationship(name, entity \\ Task),
    do: %{op: :delete_relationship, entity_type: entity, name: name}

  test "makes the row fields of an old create moved to, and points the created one at it" do
    for opts <- [[], [optional: true]] do
      steps = steps(move_stage(opts), place_model())
      writes = [update(%{"signed_by" => "Ada"}), create(%{"stage" => "Main"}, id: "2")]

      assert {:ok, %{"writes" => [_update, place, task]}, info} =
               translate(batch(writes), steps)

      assert %{"entity_id" => place_id, "new_data" => %{"street" => "Main"}, "stamp" => 5} = place
      assert %{"entity_type" => @label_type, "op" => "create"} = place
      assert task == create(%{"place_id" => place_id}, id: "2")

      assert Validator.attribute_value_valid?(place_id, :id)

      assert info.filled == %{"1" => ["place_id"]}
      assert info.untranslated_values == %{}
      assert info.made == %{1 => %{"street" => "stage"}}
      assert info.positions == [0, 1, 1]
    end
  end

  test "makes the row of an old create whose moved fields the file keeps" do
    ops = [add_place([], street: {:name, [:stage]})]

    assert {:ok, %{"writes" => [place, task]}, %{untranslated_values: untranslated_values}} =
             translate(batch([create(%{"stage" => "Main"})]), steps(ops, place_model()))

    assert place["new_data"] == %{"street" => "Main"}
    assert task["new_data"] == %{"place_id" => place["entity_id"], "stage" => "Main"}
    assert untranslated_values == %{}
  end

  test "makes the same row each time a batch is translated, and another for any other write" do
    steps = steps(move_stage(), place_model())
    writes = [create(%{"stage" => "Main"}), create(%{"stage" => "Main"}, id: "2")]

    # The place each task points at, every one a row made right before it.
    places = fn batch_id ->
      {:ok, %{"writes" => writes}, _info} =
        writes
        |> batch()
        |> Map.put("batch_id", batch_id)
        |> translate(steps)

      assert [
               %{"entity_id" => first, "entity_type" => @label_type},
               %{"entity_id" => "1", "new_data" => %{"place_id" => first}},
               %{"entity_id" => second, "entity_type" => @label_type},
               %{"entity_id" => "2", "new_data" => %{"place_id" => second}}
             ] = writes

      [first, second]
    end

    [batch_id, other_id] = [Entity.generate_id(), Entity.generate_id()]
    made = places.(batch_id)

    assert places.(batch_id) == made
    assert length(Enum.uniq(made ++ places.(other_id))) == 4
  end

  test "makes no row of an old create for an optional to-one when every value it's given is nil" do
    model = place_model([update_label_op(:city, default: "Oslo")])

    for new_data <- [%{}, %{"stage" => nil}] do
      assert {:ok, %{"writes" => [task]}, %{untranslated_values: untranslated_values}} =
               translate(batch([create(new_data)]), steps(move_stage(), model))

      assert task == create(%{})
      assert untranslated_values == %{}

      # A required one always makes one.
      assert {:ok, %{"writes" => [place, required]}, _info} =
               translate(batch([create(new_data)]), steps(move_stage([]), model))

      assert place["new_data"] == %{"city" => "Oslo", "street" => nil}
      assert required == create(%{"place_id" => place["entity_id"]})
    end
  end

  test "makes no row of an old update" do
    assert {:ok, %{"writes" => []}, %{untranslated_values: %{"0" => %{"stage" => "Main"}}}} =
             translate(
               batch([update(%{"stage" => "Main"})]),
               steps(move_stage(), place_model())
             )
  end

  test "makes no row a member its type requires would have no value in" do
    create = create(%{"stage" => "Main"})
    given = [street: {:name, [:stage]}, city: {:name, [:signed_by]}]

    required = update_label_op(:city, optional: false, backfill: "none")
    model = place_model([%{required | changes: [optional: false]}])

    # One given nil, one a later file makes required with nothing to fill it, and a to-one.
    cases = [
      {move_stage([optional: true], given), model},
      {move_stage_then([%{required | changes: [optional: false]}]), place_model()},
      {move_stage_then([add_label_relationship(:task, [])]), place_model()}
    ]

    for {ops, model} <- cases do
      assert {:ok, %{"writes" => [task]}, %{untranslated_values: untranslated_values, made: made}} =
               translate(batch([create]), steps(ops, model))

      assert task == create(%{})
      assert untranslated_values == %{"0" => %{"stage" => "Main"}}
      assert made == %{}

      [%{opts: opts} = add | rest] = ops
      needed = [%{add | opts: Keyword.delete(opts, :optional)} | rest]

      assert translate(batch([update(%{"signed_by" => "Bob"}), create]), steps(needed, model)) ==
               {:rejected, 1, :backfill_failed}
    end

    # One a later file fills is whole.
    assert {:ok, %{"writes" => [place, _task]}, %{untranslated_values: untranslated_values}} =
             translate(batch([create]), steps(move_stage_then([required]), place_model()))

    assert untranslated_values == %{}

    assert place["new_data"] == %{"city" => "none", "street" => "Main"}
  end

  test "makes no row whose only value can't be read" do
    given = [street: {:name, [:board, :street]}]
    missing_id = Entity.generate_id()
    create = create(%{"stage" => "Main"})

    ops = fn opts -> [add_place(opts, given)] end
    model = place_model()

    assert {:ok, %{"writes" => [^create]}, %{untranslated_values: untranslated_values}} =
             translate(batch([create]), steps(ops.(optional: true), model))

    assert untranslated_values == %{}

    board = create_label(%{"street" => "Main"}, missing_id)
    gone = delete_entry(@label_type, missing_id)
    pointing = create(%{"board_id" => missing_id})

    assert {:ok, %{"writes" => [_board, ^pointing, _gone]},
            %{untranslated_values: untranslated_values}} =
             translate(batch([board, pointing, gone]), steps(ops.(optional: true), model))

    assert untranslated_values == %{}
  end

  test "makes no row of an old create the batch deletes, unless its to-one is required" do
    writes = [create(%{"stage" => "Main"}), delete_entry(@label, "1")]

    assert {:ok, %{"writes" => [task, _delete]}, %{positions: [0, 1]}} =
             translate(batch(writes), steps(move_stage(), place_model()))

    assert task == create(%{})

    assert {:ok, %{"writes" => [_place, _task, _delete]}, %{positions: [0, 0, 1]}} =
             translate(batch(writes), steps(move_stage([]), place_model()))
  end

  test "makes the row naming an old create after it when the to-one was temporary" do
    given = [street: {:name, [:stage]}, task_id: {:name, [:id]}]
    ops = move_stage_then([delete_relationship(:place)], [], given)
    model = place_model([add_label_relationship(:task, [])])

    writes = [create(%{"stage" => "Main"}), link("tags", "7")]

    assert {:ok, %{"writes" => [task, place, link]}, info} =
             translate(batch(writes), steps(ops, model))

    assert task == create(%{})
    assert place["new_data"] == %{"street" => "Main", "task_id" => "1"}
    assert link == link("tags", "7")

    assert info.untranslated_values == %{}
    assert info.made == %{1 => %{"street" => "stage"}}
    assert info.positions == [0, 0, 1]
  end

  test "points an old create and the row made for it at each other by an update of either" do
    given = [street: {:name, [:stage]}, task_id: {:name, [:id]}]
    writes = batch([create(%{"stage" => "Main"})])

    model = fn opts -> place_model([add_label_relationship(:task, opts)]) end

    # The created row's reference is the one set later, when it can be.
    for opts <- [[], [optional: true]] do
      assert {:ok, %{"writes" => [task, place, set]},
              %{untranslated_values: untranslated_values, positions: [0, 0, 0]}} =
               translate(writes, steps(move_stage([optional: true], given), model.(opts)))

      assert untranslated_values == %{}

      assert task == create(%{})
      assert place["new_data"] == %{"street" => "Main", "task_id" => "1"}

      assert set == %{
               "entity_id" => "1",
               "entity_type" => @label,
               "new_data" => %{"place_id" => place["entity_id"]},
               "op" => "update",
               "stamp" => 6
             }
    end

    assert {:ok, %{"writes" => [place, task, set]}, %{untranslated_values: untranslated_values}} =
             translate(writes, steps(move_stage([], given), model.(optional: true)))

    assert untranslated_values == %{}

    assert place["new_data"] == %{"street" => "Main"}
    assert task == create(%{"place_id" => place["entity_id"]})
    assert %{"entity_type" => @label_type, "new_data" => %{"task_id" => "1"}, "stamp" => 6} = set
    assert set["entity_id"] == place["entity_id"]

    assert translate(writes, steps(move_stage([], given), model.([]))) ==
             {:rejected, 0, :backfill_failed}
  end

  test "keeps the links of an old create right after it when the row made for it names it back" do
    given = [street: {:name, [:stage]}, task_id: {:name, [:id]}]
    ops = move_stage_then([widen(:board)], [optional: true], given)
    model = place_model([add_label_relationship(:task, [])])

    writes = [create(%{"board_id" => "7", "stage" => "Main"}), joined_link("tags", "2")]

    assert {:ok, %{"writes" => [task, widened, own, place, set]}, info} =
             translate(batch(writes), steps(ops, model))

    assert task == create(%{})
    assert widened == joined_link("board", "7")
    assert own == joined_link("tags", "2")
    assert place["new_data"] == %{"street" => "Main", "task_id" => "1"}
    assert set["new_data"] == %{"place_id" => place["entity_id"]}
    assert info.leads == %{}
    assert info.positions == [0, 0, 1, 0, 0]
  end

  test "makes a link of an old create to a row made after it a call of its own" do
    given = [street: {:name, [:stage]}, task_id: {:name, [:id]}]
    ops = move_stage_then([delete_relationship(:place)], [], given)
    steps = steps(ops, place_model([add_label_relationship(:task, [])]))
    write = create(%{"stage" => "Main"})

    assert {:ok, %{"writes" => [_task, %{"entity_id" => place_id}]}, _info} =
             translate(batch([write]), steps)

    writes = [write, joined_link("tags", place_id), joined_link("tags", "2")]

    assert {:ok, %{"writes" => [_task, joined, place, led]}, info} =
             translate(batch(writes), steps)

    assert joined == joined_link("tags", "2")
    assert place["entity_id"] == place_id
    assert led == link("tags", place_id)

    # A refusal of it is still answered under the create.
    assert info.leads == %{3 => 0}
    assert info.positions == [0, 2, 0, 1]
  end

  test "keeps a link of an old create in its call when a row of another type made after it has the same id" do
    given = [street: {:name, [:stage]}, task_id: {:name, [:id]}]
    ops = move_stage_then([delete_relationship(:place)], [], given)

    peers = %{op: :add_relationship, entity_type: Task, name: :peers, opts: [], type: [Task]}
    steps = steps(ops, place_model([add_label_relationship(:task, []), peers]))

    write = create(%{"stage" => "Main"})

    assert {:ok, %{"writes" => [_task, %{"entity_id" => place_id}]}, _info} =
             translate(batch([write]), steps)

    link = joined_link("peers", place_id)

    assert {:ok, %{"writes" => [_task, ^link, %{"entity_id" => ^place_id}]}, info} =
             translate(batch([write, link]), steps)

    assert info.leads == %{}
  end

  test "leaves the reference of rows naming each other to a later write setting it when the update would beat it" do
    place = %{
      op: :add_relationship,
      entity_type: Task,
      name: :place,
      opts: [optional: true, unique: true],
      type: Label
    }

    tighten =
      :place
      |> update_relationship(
        optional: false,
        backfill: computed({:create, [street: {:name, [:stage]}, task_id: {:name, [:id]}]})
      )
      |> Map.put(:line, 1)

    model = place_model([place, add_label_relationship(:task, optional: true)])
    steps = steps([tighten, update_relationship(:place, optional: true)], model)

    writes = fn stamp ->
      [create(%{"stage" => "Main"}), %{update(%{"place_id" => "7"}) | "stamp" => stamp}]
    end

    for stamp <- [5, 6] do
      assert {:ok, %{"writes" => [task, made, later]}, _info} =
               translate(batch(writes.(stamp)), steps)

      assert task == create(%{"stage" => "Main"})
      assert %{"street" => "Main", "task_id" => "1"} = made["new_data"]
      assert later["new_data"] == %{"place_id" => "7"}
    end

    # One with a higher stamp wins anyway, and the writes before it can need the reference.
    assert {:ok, %{"writes" => [_task, made, set, _later]}, _info} =
             translate(batch(writes.(7)), steps)

    assert %{"entity_id" => "1", "new_data" => new_data, "stamp" => 6} = set
    assert new_data == %{"place_id" => made["entity_id"]}
  end

  test "makes the row of an old create whose to-one a create backfill filled when it was made required" do
    optional = %{
      op: :add_relationship,
      entity_type: Task,
      name: :place,
      opts: [optional: true],
      type: Label
    }

    changes = [backfill: computed({:create, [street: {:name, [:stage]}]}), optional: false]

    fill =
      :place
      |> update_relationship(changes)
      |> Map.put(:line, 1)

    model = place_model([optional])
    steps = steps([fill, delete(:stage)], model)

    for new_data <- [%{}, %{"place_id" => nil}] do
      write = create(Map.put(new_data, "stage", "Main"))

      assert {:ok, %{"writes" => [place, task]}, %{untranslated_values: untranslated_values}} =
               translate(batch([write]), steps)

      assert untranslated_values == %{}

      assert place["new_data"] == %{"street" => "Main"}
      assert task == create(%{"place_id" => place["entity_id"]})
    end

    # One pointing at a place makes none, and what it sent has nowhere to go.
    write = create(%{"place_id" => "7", "stage" => "Main"})

    assert {:ok, %{"writes" => [task]}, %{untranslated_values: %{"0" => %{"stage" => "Main"}}}} =
             translate(batch([write]), steps)

    assert task == create(%{"place_id" => "7"})

    # One added since fills the same way.
    assert {:ok, %{"writes" => [%{"new_data" => %{"street" => "Main"}}, _task]}, _info} =
             translate(
               batch([create(%{"stage" => "Main"})]),
               steps([optional, fill, delete(:stage)], place_model())
             )
  end

  test "walks the row made for an old create through the ops after it" do
    ops =
      move_stage() ++
        [
          %{op: :rename_attribute, entity_type: Label, from: :street, to: :road},
          %{op: :rename_relationship, entity_type: Task, from: :place, to: :spot},
          %{
            op: :add_attribute,
            entity_type: Label,
            line: 1,
            name: :sign,
            opts: [backfill: computed({:concat, [value: "To ", name: [:road]]})],
            type: :string
          },
          %{op: :delete_attribute, entity_type: Label, name: :city}
        ]

    assert {:ok, %{"writes" => [place, task]},
            %{untranslated_values: untranslated_values, made: made}} =
             translate(batch([create(%{"stage" => "Main"})]), steps(ops, place_model()))

    assert untranslated_values == %{}

    assert place["new_data"] == %{"road" => "Main", "sign" => "To Main"}
    assert task["new_data"] == %{"spot_id" => place["entity_id"]}
    assert made == %{0 => %{"road" => "stage", "sign" => "stage"}}
  end

  test "makes the rows a row made for an old create moved its fields to" do
    again = %{
      op: :add_relationship,
      entity_type: Label,
      line: 1,
      name: :area,
      opts: [backfill: computed({:create, [stage: {:name, [:street]}]}), optional: true],
      type: @old_task
    }

    drop = %{op: :delete_attribute, entity_type: Label, name: :street}
    create = create(%{"stage" => "Main"})

    assert {:ok, %{"writes" => [area, place, task]}, info} =
             translate(
               batch([create]),
               steps(move_stage_then([again, drop]), place_model())
             )

    assert %{"entity_type" => @old_task_label, "new_data" => %{"stage" => "Main"}} = area
    assert place["new_data"] == %{"area_id" => area["entity_id"]}
    assert task["new_data"] == %{"place_id" => place["entity_id"]}
    assert %{untranslated_values: untranslated_values, positions: [0, 0, 0]} = info

    assert untranslated_values == %{}

    assert info.made == %{0 => %{"stage" => "stage"}, 1 => %{}}

    # One of them that can't be whole takes with it only what requires it.
    partial = fn opts ->
      size = %{op: :add_attribute, entity_type: @old_task, name: :size, type: :integer, opts: []}
      required = %{again | opts: opts ++ Keyword.delete(again.opts, :optional)}

      translate(
        batch([create]),
        steps(move_stage_then([required, drop, size]), place_model())
      )
    end

    assert {:ok, %{"writes" => [place, _task]}, info} = partial.(optional: true)
    assert place["new_data"] == %{}
    assert info.untranslated_values == %{"0" => %{"stage" => "Main"}}

    assert {:ok, %{"writes" => [task]}, info} = partial.([])
    assert task == create(%{})
    assert info.untranslated_values == %{"0" => %{"stage" => "Main"}}
  end

  test "leaves out no value of an old create moved to another row and back" do
    back = add(:phase, :string, backfill: computed({:name, [:place, :street]}), optional: true)
    ops = move_stage_then([back, delete_relationship(:place)])

    assert {:ok, %{"writes" => [_place, task]}, %{untranslated_values: untranslated_values}} =
             translate(batch([create(%{"stage" => "Main"})]), steps(ops, place_model()))

    assert untranslated_values == %{}

    assert task["new_data"] == %{"phase" => "Main"}
  end

  test "leaves out a value of an old create once the field it moved to is gone" do
    ops = move_stage_then([%{op: :delete_attribute, entity_type: Label, name: :street}])

    assert {:ok, %{"writes" => [_place, _task]},
            %{untranslated_values: %{"0" => %{"stage" => "Main"}}}} =
             translate(batch([create(%{"stage" => "Main"})]), steps(ops, place_model()))

    # And once the type is, a row of which refuses nothing.
    gone = [delete_relationship(:place), %{op: :delete_entity_type, entity_type: @old_task}]
    given = [stage: {:name, [:stage]}]
    undone = [%{add_place([], given) | type: @old_task}, delete(:stage) | gone]

    assert {:ok, %{"writes" => [task]}, %{untranslated_values: %{"0" => %{"stage" => "Main"}}}} =
             translate(batch([create(%{"stage" => "Main"})]), steps(undone))

    assert task == create(%{})
  end

  test "leaves out a value of an old create whose field in the row made for it turned server-only" do
    ops = move_stage_then([update_label_op(:street, server_only: true)])

    assert {:ok, %{"writes" => [place, _task]}, %{untranslated_values: untranslated_values}} =
             translate(batch([create(%{"stage" => "Main"})]), steps(ops, place_model()))

    assert place["new_data"] == %{}
    assert untranslated_values == %{"0" => %{"stage" => "Main"}}
  end

  test "refuses a value of a row made for an old create no cast takes, under the field it came from" do
    ops = move_stage_then([update_label_op(:street, type: :integer)])
    writes = [update(%{"signed_by" => "Ada"}), create(%{"stage" => "Main"})]

    assert translate(batch(writes), steps(ops, place_model())) ==
             {:rejected, 1, %{stage: [{:cast, :integer}]}}
  end

  test "links an old create to the row made for it once the to-one is widened" do
    ops = move_stage_then([widen(:place)])

    assert {:ok, %{"writes" => [place, task, link]},
            %{untranslated_values: untranslated_values, positions: [0, 0, 0]}} =
             translate(batch([create(%{"stage" => "Main"})]), steps(ops, place_model()))

    assert untranslated_values == %{}

    assert place["new_data"] == %{"street" => "Main"}
    assert task == create(%{})
    assert link == link("place", place["entity_id"])

    # The link goes with a row that isn't made.
    partial = move_stage_then([widen(:place), update_label_op(:city, optional: false)])

    assert {:ok, %{"writes" => [^task]}, %{untranslated_values: %{"0" => %{"stage" => "Main"}}}} =
             translate(batch([create(%{"stage" => "Main"})]), steps(partial, place_model()))
  end

  test "makes no row of an old create a later write of the batch points at another" do
    optional = %{
      op: :add_relationship,
      entity_type: Task,
      name: :place,
      opts: [optional: true],
      type: Label
    }

    changes = [backfill: computed({:create, [street: {:name, [:stage]}]}), optional: false]

    fill =
      :place
      |> update_relationship(changes)
      |> Map.put(:line, 1)

    steps = steps([fill, delete(:stage)], place_model([optional]))
    update = update(%{"place_id" => "7"})

    for new_data <- [%{}, %{"place_id" => nil}] do
      writes = [create(Map.put(new_data, "stage", "Main")), update]

      assert {:ok, %{"writes" => [task, ^update]},
              %{untranslated_values: untranslated_values, made: made}} =
               translate(batch(writes), steps)

      assert task == create(%{"place_id" => "7"})
      assert untranslated_values == %{"0" => %{"stage" => "Main"}}
      assert made == %{}
    end

    # One the batch makes is named from the start when it's there by then.
    place = create_label(%{"street" => "Side"}, "7")
    create = create(%{"stage" => "Main"})

    assert {:ok, %{"writes" => [^place, %{"new_data" => %{"place_id" => "7"}}, ^update]}, _info} =
             translate(batch([place, create, update]), steps)

    # One the batch makes later can't be, so the task needs its own.
    assert {:ok, %{"writes" => [made, task, ^place, ^update]}, %{positions: [0, 0, 1, 2]}} =
             translate(batch([create, place, update]), steps)

    assert task == create(%{"place_id" => made["entity_id"]})

    # One set to nil later still has its own.
    unset = update(%{"place_id" => nil})

    assert {:ok, %{"writes" => [made, task, _unset]}, _info} =
             translate(batch([create, unset]), steps)

    assert task == create(%{"place_id" => made["entity_id"]})
  end

  # An optional `place`, and the op requiring it, made from a task's `stage`.
  defp place_required_later do
    optional = %{
      op: :add_relationship,
      entity_type: Task,
      name: :place,
      opts: [optional: true],
      type: Label
    }

    changes = [backfill: computed({:create, [street: {:name, [:stage]}]}), optional: false]

    fill =
      :place
      |> update_relationship(changes)
      |> Map.put(:line, 1)

    {optional, fill}
  end

  test "leaves an old create's reference to a row made later to the write setting it, when it may" do
    {optional, fill} = place_required_later()
    ops = [fill, delete(:stage), update_relationship(:place, optional: true)]

    place = create_label(%{"street" => "Side"}, "7")
    update = update(%{"place_id" => "7"})

    assert {:ok, %{"writes" => [task, ^place, ^update]}, info} =
             translate(
               batch([create(%{"stage" => "Main"}), place, update]),
               steps(ops, place_model([optional]))
             )

    assert task == create(%{})
    assert info.untranslated_values == %{"0" => %{"stage" => "Main"}}
    assert info.made == %{}
  end

  test "makes the row of an old create whose unique reference a later write sets to one made later" do
    {optional, fill} = place_required_later()
    unique = %{optional | opts: [optional: true, unique: true]}

    place = create_label(%{"street" => "Side"}, "7")
    update = update(%{"place_id" => "7"})

    assert {:ok, %{"writes" => [made, task, ^place, ^update]}, _info} =
             translate(
               batch([create(%{"stage" => "Main"}), place, update]),
               steps([fill, delete(:stage)], place_model([unique]))
             )

    assert task == create(%{"place_id" => made["entity_id"]})
  end

  # The ops moving a task's `board` to a `place` of the same type.
  defp move_board(opts \\ [optional: true]) do
    place = %{
      op: :add_relationship,
      entity_type: Task,
      line: 1,
      name: :place,
      opts: [{:backfill, computed({:name, [:board]})} | opts],
      type: Label
    }

    [place, delete_relationship(:board)]
  end

  # The same for a label's `about`, a task, moved to `task`.
  defp move_about(opts) do
    task =
      add_label_relationship(:task, [{:backfill, computed({:name, [:about]})} | opts])

    [task, delete_relationship(:about, Label)]
  end

  defp move_about_then(ops, opts) do
    opts
    |> move_about()
    |> Enum.concat(ops)
  end

  test "makes a row before the old create a fill had name it" do
    label = create_label(%{}, "7")
    other = update_label(%{"street" => "Side"}, "6")
    update = update(%{"board_id" => "7"})

    # Every other write keeps its order.
    writes = [other, create(%{"stage" => "a"}), other, label, other, update]

    assert {:ok, %{"writes" => [^other, ^label, task, ^other, ^other, moved]}, info} =
             translate(batch(writes), steps(move_board()))

    assert task == create(%{"place_id" => "7", "stage" => "a"})
    assert moved == update(%{"place_id" => "7"})

    assert info.positions == [0, 3, 1, 2, 4, 5]
    assert info.filled == %{"1" => ["place_id"], "5" => ["place_id"]}

    # It is made first by the sender too.
    assert {:ok, %{"writes" => [^label, ^task, ^moved]}, %{positions: [0, 1, 2]}} =
             translate(batch([label, create(%{"stage" => "a"}), update]), steps(move_board()))
  end

  test "makes a row before the old create whose made row names it" do
    lead = %{op: :add_relationship, entity_type: Task, name: :lead, opts: [], type: Task}
    given = [street: {:name, [:stage]}, task: {:name, [:lead]}]

    ops = move_stage_then([delete_relationship(:lead)], [], given)
    model = place_model([lead, add_label_relationship(:task, optional: true)])

    writes = [
      create(%{"stage" => "Main"}),
      create(%{"stage" => "Side"}, id: "2"),
      update(%{"lead_id" => "2"})
    ]

    assert {:ok, %{"writes" => [side, lead, place, task]}, info} =
             translate(batch(writes), steps(ops, model))

    assert side["new_data"] == %{"street" => "Side", "task_id" => nil}
    assert lead["entity_id"] == "2"
    assert place["new_data"] == %{"street" => "Main", "task_id" => "2"}
    assert task == create(%{"place_id" => place["entity_id"]})
    assert info.positions == [1, 1, 0, 0]
  end

  test "makes a chain of rows before the old creates fills had name them" do
    near = fn name, opts ->
      %{op: :add_relationship, entity_type: Label, line: 1, name: name, opts: opts, type: Label}
    end

    ops =
      move_board() ++
        [
          near.(:near, backfill: computed({:name, [:by]}), optional: true),
          delete_relationship(:by, Label)
        ]

    writes = [
      create(%{}),
      create_label(%{}, "7"),
      create_label(%{}, "8"),
      update(%{"board_id" => "7"}),
      update_label(%{"by_id" => "8"}, "7")
    ]

    model = Model.fold_op(@old_model, near.(:by, optional: true))

    assert {:ok, %{"writes" => [last, label, task, _set, _label_set]}, info} =
             translate(batch(writes), steps(ops, model))

    assert last == create_label(%{"near_id" => nil}, "8")
    assert label == create_label(%{"near_id" => "8"}, "7")
    assert task == create(%{"place_id" => "7"})
    assert info.positions == [2, 1, 0, 3, 4]
  end

  test "makes an old create without a reference a fill gave it when the row it names needs it too" do
    model = Model.fold_op(@old_model, add_label_relationship(:about, []))

    writes = [
      create(%{}),
      create_label(%{}, "7"),
      update_label(%{"about_id" => "1"}, "7"),
      update(%{"board_id" => "7"})
    ]

    translated = fn task_opts, label_opts ->
      translate(batch(writes), steps(move_board(task_opts) ++ move_about(label_opts), model))
    end

    # The write setting the reference is there already.
    label_set = update_label(%{"task_id" => "1"}, "7")
    set = update(%{"place_id" => "7"})

    assert {:ok, %{"writes" => [label, task, ^label_set, ^set]}, %{positions: [1, 0, 2, 3]}} =
             translated.([], optional: true)

    assert label == create_label(%{}, "7")
    assert task == create(%{"place_id" => "7"})

    # Nothing moves when the create sent first can do without.
    for label_opts <- [[], [optional: true]] do
      assert {:ok, %{"writes" => [task, label, ^label_set, ^set]}, %{positions: [0, 1, 2, 3]}} =
               translated.([optional: true], label_opts)

      assert task == create(%{})
      assert label == create_label(%{"task_id" => "1"}, "7")
    end

    assert translated.([], []) == {:rejected, 0, :backfill_failed}
  end

  test "takes a link out of an old create's call when the row it names needs the created one first" do
    model = Model.fold_op(@old_model, add_label_relationship(:about, []))
    label = create_label(%{}, "7")
    label_set = update_label(%{"about_id" => "1"}, "7")

    # A link the sender set itself is answered under the create it was sent with.
    cases = [
      {[create(%{"board_id" => "7"})], "board", [1, 0, 1, 2], %{}},
      {[create(%{}), joined_link("tags", "7")], "tags", [1, 0, 2, 3], %{2 => 1}}
    ]

    for {call, relationship, positions, leads} <- cases do
      writes = Enum.concat([[label], call, [label_set]])
      ops = move_about_then([widen(:board)], [])

      assert {:ok, %{"writes" => [task, made, link, _set]}, info} =
               translate(batch(writes), steps(ops, model))

      assert task == create(%{})
      assert made == create_label(%{"task_id" => "1"}, "7")
      assert link == link(relationship, "7")
      assert info.leads == leads
      assert info.positions == positions
    end
  end

  test "keeps a link in an old create's call when the row it names can do without a filled reference to the created one" do
    model = Model.fold_op(@old_model, add_label_relationship(:about, []))
    ops = move_about_then([widen(:board)], optional: true)
    label = create_label(%{}, "7")
    label_set = update_label(%{"about_id" => "1"}, "7")

    cases = [
      {[create(%{"board_id" => "7"})], "board", [0, 1, 1, 2]},
      {[create(%{}), joined_link("tags", "7")], "tags", [0, 1, 2, 3]}
    ]

    for {call, relationship, positions} <- cases do
      writes = Enum.concat([[label], call, [label_set]])

      assert {:ok, %{"writes" => [^label, task, link, set]}, info} =
               translate(batch(writes), steps(ops, model))

      assert task == create(%{})
      assert link == joined_link(relationship, "7")
      assert set == update_label(%{"task_id" => "1"}, "7")
      assert info.leads == %{}
      assert info.positions == positions
    end
  end

  test "leaves a link at the place of an old create moved ahead when the row it names needs the created one first" do
    model = Model.fold_op(@old_model, add_label_relationship(:about, []))
    ops = move_about_then([widen(:board)], [])
    label = create_label(%{}, "7")
    other = update_label(%{"street" => "Side"}, "6")
    label_set = update_label(%{"about_id" => "1"}, "7")

    cases = [
      {[create(%{"board_id" => "7"})], "board", %{}},
      {[create(%{}), joined_link("tags", "7")], "tags", %{3 => 2}}
    ]

    for {call, relationship, leads} <- cases do
      writes = Enum.concat([[label, other], call, [label_set]])

      assert {:ok, %{"writes" => [task, made, ^other, link, _set]}, info} =
               translate(batch(writes), steps(ops, model))

      assert task == create(%{})
      assert made == create_label(%{"task_id" => "1"}, "7")
      assert link == link(relationship, "7")
      assert info.leads == leads
    end
  end

  test "leaves a link behind beside a reference of the create to the same row, set by an update" do
    spot = %{
      op: :add_relationship,
      entity_type: Task,
      name: :spot,
      opts: [optional: true],
      type: Label
    }

    model =
      @old_model
      |> Model.fold_op(add_label_relationship(:about, []))
      |> Model.fold_op(spot)

    writes = [
      create_label(%{}, "7"),
      create(%{"spot_id" => "7"}),
      joined_link("tags", "7"),
      update_label(%{"about_id" => "1"}, "7")
    ]

    assert {:ok, %{"writes" => [task, made, spot_set, link, _set]}, info} =
             translate(batch(writes), steps(move_about([]), model))

    assert task == create(%{})
    assert made == create_label(%{"task_id" => "1"}, "7")
    assert %{"new_data" => %{"spot_id" => "7"}, "op" => "update"} = spot_set
    assert link == link("tags", "7")
    assert info.leads == %{3 => 1}
  end

  test "leaves an old create with malformed values and a link left behind as it is, for the parse to refuse" do
    model = Model.fold_op(@old_model, add_label_relationship(:about, []))
    label_set = update_label(%{"about_id" => "1"}, "7")

    created = create(%{})

    creates = [
      Map.delete(created, "new_data"),
      %{created | "new_data" => nil},
      %{created | "new_data" => "nope"}
    ]

    for create <- creates do
      writes = [create_label(%{}, "7"), create, joined_link("tags", "7"), label_set]

      assert {:ok, %{"writes" => [^create, _made, _link, _set]}, _info} =
               translate(batch(writes), steps(move_about([]), model))
    end
  end

  test "leaves behind only those links of an old create moved ahead whose rows need it first" do
    model = Model.fold_op(@old_model, add_label_relationship(:about, []))

    writes = [
      create_label(%{}, "7"),
      create_label(%{}, "8"),
      create_label(%{"about_id" => "5"}, "9"),
      create(%{}),
      joined_link("tags", "7"),
      joined_link("tags", "9"),
      joined_link("tags", "8"),
      joined_link("tags", "6"),
      update_label(%{"about_id" => "1"}, "7"),
      update_label(%{"about_id" => "1"}, "8")
    ]

    assert {:ok, %{"writes" => translated}, info} =
             translate(batch(writes), steps(move_about([]), model))

    assert Enum.take(translated, 8) == [
             create_label(%{"task_id" => "5"}, "9"),
             create(%{}),
             joined_link("tags", "9"),
             joined_link("tags", "6"),
             create_label(%{"task_id" => "1"}, "7"),
             create_label(%{"task_id" => "1"}, "8"),
             link("tags", "7"),
             link("tags", "8")
           ]

    assert info.leads == %{6 => 3, 7 => 3}
  end

  test "takes out a reference of a circle no link alone closes, with the link going along" do
    spot = %{op: :add_relationship, entity_type: Task, name: :spot, opts: [], type: Label}

    model =
      @old_model
      |> Model.fold_op(add_label_relationship(:about, []))
      |> Model.fold_op(spot)

    writes = [
      create_label(%{}, "7"),
      create(%{"spot_id" => "7"}),
      joined_link("tags", "7"),
      update_label(%{"about_id" => "1"}, "7")
    ]

    assert {:ok, %{"writes" => [made, task, link, _set]}, info} =
             translate(batch(writes), steps(move_about(optional: true), model))

    assert made == create_label(%{}, "7")
    assert task == create(%{"spot_id" => "7"})
    assert link == joined_link("tags", "7")
    assert info.leads == %{}
  end

  test "moves the creates of the rows its links name ahead with an old create" do
    model = Model.fold_op(@old_model, add_label_relationship(:about, []))
    ops = move_about_then([widen(:board)], [])
    linked = create_label(%{"about_id" => "5"}, "8")
    other = update_label(%{"street" => "Side"}, "6")

    cases = [
      {[create(%{"board_id" => "8"})], "board"},
      {[create(%{}), joined_link("tags", "8")], "tags"}
    ]

    for {call, relationship} <- cases do
      writes =
        Enum.concat([
          [create_label(%{}, "9"), other, linked],
          call,
          [update_label(%{"about_id" => "1"}, "9")]
        ])

      assert {:ok, %{"writes" => [made, task, link, awaiting, ^other, _set]}, info} =
               translate(batch(writes), steps(ops, model))

      assert made == create_label(%{"task_id" => "5"}, "8")
      assert task == create(%{})
      assert link == joined_link(relationship, "8")
      assert awaiting == create_label(%{"task_id" => "1"}, "9")
      assert info.leads == %{}
    end
  end

  test "leaves a link at the place of an old create moved ahead when a write before it deletes the row it names" do
    model = Model.fold_op(@old_model, add_label_relationship(:about, []))
    ops = move_about_then([widen(:board)], [])
    awaiting = create_label(%{}, "9")
    awaiting_set = update_label(%{"about_id" => "1"}, "9")
    linked = create_label(%{"about_id" => "5"}, "8")
    linked_made = create_label(%{"task_id" => "5"}, "8")
    deleted = delete_entry(@label_type, "8")

    calls = [
      {[create(%{"board_id" => "8"})], "board"},
      {[create(%{}), joined_link("tags", "8")], "tags"}
    ]

    befores = [
      {[deleted], [deleted]},
      {[deleted, linked], [deleted, linked_made]},
      {[linked, deleted], [linked_made, deleted]}
    ]

    for {call, relationship} <- calls, {before, kept_before} <- befores do
      writes = Enum.concat([[awaiting], before, call, [awaiting_set]])

      assert {:ok, %{"writes" => [task, made | kept]}, _info} =
               translate(batch(writes), steps(ops, model))

      assert task == create(%{})
      assert made == create_label(%{"task_id" => "1"}, "9")
      assert Enum.drop(kept, -1) == Enum.concat(kept_before, [link(relationship, "8")])
    end
  end

  # A known gap: the create rule sees the row as it was before the write.
  test "leaves an earlier write changing the row a link names behind an old create moved ahead" do
    model = Model.fold_op(@old_model, add_label_relationship(:about, []))
    ops = move_about_then([widen(:board)], [])
    changed = update_label(%{"street" => "Side"}, "8")

    calls = [
      {[create(%{"board_id" => "8"})], "board"},
      {[create(%{}), joined_link("tags", "8")], "tags"}
    ]

    for {call, relationship} <- calls do
      writes =
        Enum.concat([
          [create_label(%{}, "9"), changed],
          call,
          [update_label(%{"about_id" => "1"}, "9")]
        ])

      assert {:ok, %{"writes" => [task, link, _awaiting, ^changed, _set]}, _info} =
               translate(batch(writes), steps(ops, model))

      assert task == create(%{})
      assert link == joined_link(relationship, "8")
    end
  end

  test "leaves the marker of another row's edge after an old create moved ahead, for the parse to refuse" do
    model = Model.fold_op(@old_model, add_label_relationship(:about, []))
    foreign = %{joined_link("tags", "7") | "entity_id" => "2"}

    writes = [
      create_label(%{}, "7"),
      create(%{}),
      foreign,
      update_label(%{"about_id" => "1"}, "7")
    ]

    assert {:ok, %{"writes" => [task, ^foreign, _made, _set]}, info} =
             translate(batch(writes), steps(move_about([]), model))

    assert task == create(%{})
    assert info.leads == %{}
  end

  test "moves an old create ahead with its links to rows no write before it makes" do
    model = Model.fold_op(@old_model, add_label_relationship(:about, []))
    ops = move_about_then([widen(:board)], [])

    writes = [
      create_label(%{}, "9"),
      create(%{"board_id" => "8"}),
      joined_link("tags", "6"),
      update_label(%{"about_id" => "1"}, "9")
    ]

    assert {:ok, %{"writes" => [task, board, tags, made, _set]}, info} =
             translate(batch(writes), steps(ops, model))

    assert task == create(%{})
    assert board == joined_link("board", "8")
    assert tags == joined_link("tags", "6")
    assert made == create_label(%{"task_id" => "1"}, "9")
    assert info.leads == %{}
  end

  test "moves no row for an old create that ends up made without its reference" do
    cover = %{
      op: :add_relationship,
      entity_type: Task,
      name: :cover,
      opts: [optional: true],
      type: Label
    }

    model =
      @old_model
      |> Model.fold_op(add_label_relationship(:task, optional: true))
      |> Model.fold_op(cover)

    # The task needs the last label, which needs task 3, and that one the two labels before it, the second
    # of which needs the task.
    writes = [
      create(%{}),
      update_label(%{"street" => "Side"}, "6"),
      create(%{}, id: "2"),
      create_label(%{"task_id" => "2"}, "8"),
      create_label(%{"task_id" => "1"}, "9"),
      create(%{"board_id" => "9", "cover_id" => "8"}, id: "3"),
      create_label(%{"task_id" => "3"}, "7"),
      update(%{"board_id" => "7"})
    ]

    assert {:ok, %{"writes" => translated}, %{positions: [0, 1, 2, 3, 4, 5, 6, 7]}} =
             translate(batch(writes), steps(move_board(), model))

    assert List.first(translated) == create(%{})
    assert List.last(translated) == update(%{"place_id" => "7"})
  end

  test "orders old writes a broken client marked as part of the call before them" do
    granted =
      "create"
      |> grant(@label, "helper")
      |> Map.put("same_call", true)

    label =
      %{"task_id" => "1"}
      |> create_label("7")
      |> Map.put("same_call", true)

    model = Model.fold_op(@old_model, add_label_relationship(:task, optional: true))

    for earlier <- ["malformed", update_label(%{}, "6"), delete_entry(@label_type, "6")] do
      writes = [create(%{}), earlier, granted, earlier, label, update(%{"board_id" => "7"})]

      assert {:ok, %{"writes" => translated}, %{positions: [2, 4, 0, 4, 1, 3, 5]}} =
               translate(batch(writes), steps(move_board([]), model))

      assert [^granted, _label, _task, _label_set, ^earlier, ^earlier, _set] = translated
    end
  end

  test "sets the reference a sender gave an old create by an update when a fill needs the row first" do
    model = Model.fold_op(@old_model, add_label_relationship(:task, optional: true))
    copy = add(:phase, :string, backfill: computed({:name, [:stage]}), optional: true)
    ops = move_board([]) ++ [copy, delete(:stage)]

    writes = [
      create(%{"board_id" => "6", "stage" => "a"}),
      create_label(%{"task_id" => "1"}, "7"),
      update(%{"board_id" => "7"})
    ]

    assert {:ok, %{"writes" => [label, task, label_set, _set]}, %{positions: [1, 0, 1, 2]}} =
             translate(batch(writes), steps(ops, model))

    assert label == create_label(%{}, "7")
    assert task == create(%{"phase" => "a", "place_id" => "7"})

    assert label_set == %{
             "entity_id" => "7",
             "entity_type" => @label_type,
             "new_data" => %{"task_id" => "1"},
             "op" => "update",
             "stamp" => 6
           }

    # A later write setting it is left to set it alone when its stamp is no higher.
    later = update_label(%{"task_id" => "2"}, "7")

    assert {:ok, %{"writes" => [^label, ^task, _set, ^later]}, %{positions: [1, 0, 2, 3]}} =
             translate(batch(Enum.concat(writes, [later])), steps(ops, model))

    # One with a higher stamp wins anyway, and the writes before it can need the reference.
    between = update_label(%{"street" => "Side"}, "7")
    newer = %{later | "stamp" => 7}

    assert {:ok, %{"writes" => [^label, ^task, ^label_set, _set, ^between, ^newer]}, _info} =
             translate(batch(Enum.concat(writes, [between, newer])), steps(ops, model))

    # One setting it on the row made again isn't of the one deleted.
    again = [delete_entry(@label_type, "7"), create_label(%{}, "7"), later]

    assert {:ok, %{"writes" => [^label, ^task, ^label_set, _set | ^again]}, _info} =
             translate(batch(Enum.concat(writes, again)), steps(ops, model))
  end

  test "tells every field a fill gave an old create whose reference is set by an update" do
    given = [street: {:name, [:stage]}, task_id: {:name, [:id]}]
    copy = add(:phase, :string, backfill: computed({:name, [:stage]}), optional: true)
    ops = [copy | move_stage([optional: true], given)]
    model = place_model([add_label_relationship(:task, [])])

    assert {:ok, %{"writes" => [task, _place, _set]}, info} =
             translate(batch([create(%{"stage" => "Main"})]), steps(ops, model))

    assert task == create(%{"phase" => "Main"})
    assert info.filled == %{"0" => ["phase", "place_id"]}
    assert %{"0" => %{"phase" => ["stage"], "place_id" => _held}} = info.holds
  end

  test "keeps the removal of an old link before the delete of its target, made again later" do
    deleted = delete_entry(@label_type, "7")
    label = create_label(%{}, "7")
    write = update(%{"board_id" => "8"}, old_data: %{"board_id" => "7"})

    assert {:ok, %{"writes" => translated}, _info} =
             translate(batch([write, deleted, label]), steps([widen(:board)]))

    assert List.last(translated) == label
    assert Enum.at(translated, -2) == deleted
    assert Enum.any?(translated, &(&1["op"] == "delete_relationship"))
  end

  test "refuses the first of two old creates, whichever comes first once one waits for a row" do
    cast = %{op: :update_attribute, entity_type: Task, name: :stage, changes: [type: :integer]}
    ops = Enum.concat(move_board(), [cast])

    writes = [
      create(%{"stage" => "x"}),
      create(%{"stage" => "y"}, id: "2"),
      create_label(%{}, "7"),
      update(%{"board_id" => "7"})
    ]

    assert translate(batch(writes), steps(ops)) ==
             {:rejected, 0, %{stage: [{:cast, :integer}]}}
  end

  test "makes no row before the old create a fill had name it when the batch deletes it in between" do
    deleted = delete_entry(@label_type, "7")
    writes = [create(%{}), deleted, create_label(%{}, "7"), update(%{"board_id" => "7"})]

    assert {:ok, _raw, %{positions: [0, 1, 2, 3]}} =
             translate(batch(writes), steps(move_board()))
  end

  test "makes with the row of an old create those it names and the grants sent before it" do
    model = Model.fold_op(@old_model, add_label_relationship(:task, optional: true))

    grant_on = fn task_id ->
      write = put_in(grant("create", @label, "helper"), ["new_data", "entity_id"], task_id)

      %{write | "entity_id" => derived_id(write)}
    end

    granted = grant_on.("5")
    {grant_data, rest} = Map.pop!(granted, "new_data")
    revocation = Map.merge(rest, %{"op" => "delete", "old_data" => grant_data})

    writes = [
      create(%{}),
      update_label(%{"street" => "Side"}, "6"),
      grant_on.("5"),
      create(%{}, id: "3"),
      grant_on.("3"),
      grant_on.("1"),
      granted,
      revocation,
      create_label(%{"task_id" => "3"}, "7"),
      update(%{"board_id" => "7"})
    ]

    # A grant naming a row that waits stays, and so does one revoked before the row.
    assert {:ok, _raw, %{positions: [2, 3, 4, 8, 0, 1, 5, 6, 7, 9]}} =
             translate(batch(writes), steps(move_board(), model))
  end

  test "makes a row before the link a fill had name it" do
    label = create_label(%{}, "7")
    ops = Enum.concat(move_board(), [widen(:place)])

    assert {:ok, %{"writes" => [task, ^label, link | _set]}, %{positions: [0, 1, 0 | _last]}} =
             translate(batch([create(%{}), label, update(%{"board_id" => "7"})]), steps(ops))

    assert task == create(%{})
    assert link == link("place", "7")
  end

  test "keeps the order of old writes naming no row made later by a fill" do
    writes = [
      create_label(%{}, "7"),
      create(%{"board_id" => "7"}),
      create(%{"board_id" => "6"}, id: "2"),
      create_label(%{}, "8"),
      update(%{"signed_by" => "Ada"})
    ]

    assert {:ok, _raw, %{positions: [0, 1, 2, 3, 4]}} =
             translate(batch(writes), steps(move_board()))

    # A reference the sender set moves nothing.
    sent = [create(%{"board_id" => "7"}), create_label(%{}, "7")]

    assert {:ok, %{"writes" => ^sent}, %{positions: [0, 1]}} =
             translate(batch(sent), steps([@rename_stage]))
  end

  test "tells the rows made for an old create apart when a value is read back from one" do
    work = %{add_place([optional: true], street: {:name, [:signed_by]}) | name: :work}
    back = add(:phase, :string, backfill: computed({:name, [:place, :street]}), optional: true)
    gone = %{op: :delete_attribute, entity_type: Label, name: :street}
    write = create(%{"signed_by" => "Work", "stage" => "Home"})

    ops = [
      add_place([optional: true], street: {:name, [:stage]}),
      work,
      delete(:stage),
      delete(:signed_by),
      back,
      gone
    ]

    assert {:ok, %{"writes" => writes}, %{untranslated_values: untranslated_values}} =
             translate(batch([write]), steps(ops, place_model()))

    assert %{"phase" => "Home"} = List.last(writes)["new_data"]
    assert untranslated_values == %{"0" => %{"signed_by" => "Work"}}
  end

  test "makes the row of an old create a later write points at another by a unique to-one" do
    optional = %{
      op: :add_relationship,
      entity_type: Task,
      name: :place,
      opts: [optional: true],
      type: Label
    }

    changes = [backfill: computed({:create, [street: {:name, [:stage]}]}), optional: false]

    fill =
      :place
      |> update_relationship(changes)
      |> Map.put(:line, 1)

    create = create(%{"stage" => "Main"})
    freed = update(%{"place_id" => "8"}, id: "2")
    update = update(%{"place_id" => "7"})

    # Unique alone, and with another field.
    for unique <- [
          update_relationship(:place, unique: true),
          %{op: :add_unique, entity_type: Task, fields: [:place, :signed_by], opts: []}
        ] do
      steps = steps([fill, delete(:stage), unique], place_model([optional]))

      assert {:ok, %{"writes" => [made, task, ^freed, ^update]}, _info} =
               translate(batch([create, freed, update]), steps)

      assert made["new_data"] == %{"street" => "Main"}
      assert task == create(%{"place_id" => made["entity_id"]})
    end
  end

  test "tells an old create's value from a field of that name in the row made for it" do
    read = {:coalesce, [name: [:place, :city], name: [:place, :street]]}

    ops = [
      add_place([optional: true], street: {:name, [:signed_by]}),
      delete(:signed_by),
      add(:phase, :string, backfill: computed(read), optional: true),
      delete(:city)
    ]

    city = %{op: :add_attribute, entity_type: Task, name: :city, type: :string, opts: []}
    write = create(%{"city" => "Oslo", "signed_by" => "Main"})

    assert {:ok, %{"writes" => [_place, task]}, info} =
             translate(batch([write]), steps(ops, place_model([city])))

    assert task["new_data"]["phase"] == "Main"
    assert info.holds["0"]["phase"] == ["signed_by"]
    assert info.untranslated_values == %{"0" => %{"city" => "Oslo"}}
  end

  test "leaves out no value read back for an old create whose row the batch makes again" do
    ops =
      move_stage_then(
        [
          add(:phase, :string, backfill: computed({:name, [:place, :street]}), optional: true),
          %{op: :delete_attribute, entity_type: Label, name: :street}
        ],
        []
      )

    writes = [
      create(%{"stage" => "Home"}),
      delete_entry(@label, "1"),
      create(%{"stage" => "Work"})
    ]

    assert {:ok, %{"writes" => translated}, %{untranslated_values: untranslated_values}} =
             translate(batch(writes), steps(ops, place_model()))

    assert untranslated_values == %{}

    phases = for %{"new_data" => %{"phase" => phase}} <- translated, do: phase

    assert phases == ["Home", "Work"]
  end

  test "keeps the row an old create's values went on to once the type between is gone" do
    area = %{
      op: :add_relationship,
      entity_type: Label,
      line: 1,
      name: :area,
      opts: [backfill: computed({:create, [stage: {:name, [:street]}]}), optional: true],
      type: @old_task
    }

    skip = %{
      op: :add_relationship,
      entity_type: Task,
      line: 1,
      name: :area,
      opts: [backfill: computed({:name, [:place, :area_id]})],
      type: @old_task
    }

    gone = [delete_relationship(:place), %{op: :delete_entity_type, entity_type: Label}]
    board = delete_relationship(:board)
    tags = delete_relationship(:tags)
    ops = move_stage_then([area, skip, board, tags | gone])

    assert {:ok, %{"writes" => [area, task]}, %{untranslated_values: untranslated_values}} =
             translate(batch([create(%{"stage" => "Main"})]), steps(ops, place_model()))

    assert untranslated_values == %{}

    assert %{"entity_type" => @old_task_label, "new_data" => %{"stage" => "Main"}} = area
    assert task == create(%{"area_id" => area["entity_id"]})
  end

  test "names a value moved from a field spelled like a reference by the field" do
    model =
      place_model([%{op: :rename_attribute, entity_type: Task, from: :stage, to: :stripe_id}])

    ops = [add_place([], street: {:name, [:stripe_id]}), delete(:stripe_id)]

    assert {:ok, _raw, %{made: %{0 => %{"street" => "stripe_id"}}}} =
             translate(batch([create(%{"stripe_id" => "a"})]), steps(ops, model))
  end

  test "makes a row for each to-one of a name an old create had in turn" do
    again = [add_place([optional: true], street: {:name, [:signed_by]})]
    ops = move_stage_then([delete_relationship(:place) | again])
    write = create(%{"signed_by" => "Ada", "stage" => "Main"})

    assert {:ok, %{"writes" => writes}, %{untranslated_values: untranslated_values}} =
             translate(batch([write]), steps(ops, place_model()))

    assert untranslated_values == %{}

    streets =
      for %{"entity_type" => @label_type, "new_data" => new_data} = row <- writes,
          do: {row["entity_id"], new_data}

    ids = Map.new(streets, fn {id, %{"street" => street}} -> {street, id} end)

    assert %{"Ada" => place_id, "Main" => earlier_id} = ids
    assert place_id != earlier_id
    assert List.last(writes)["new_data"] == %{"place_id" => place_id, "signed_by" => "Ada"}
  end

  describe "translate/4 - values sent back unchanged" do
    test "takes the given ones out with their revisions and previous targets" do
      write =
        %{"board_id" => "2", "signed_by" => "Ada", "stage" => "a"}
        |> update()
        |> Map.merge(%{
          "base_revisions" => %{"board_id" => 1, "signed_by" => 1, "stage" => 1},
          "old_data" => %{"board_id" => "3"}
        })

      unchanged = %{"0" => ["board_id", "stage"]}

      assert {:ok, %{"writes" => [translated]}, info} =
               translate(batch([write]), steps([@rename_stage]), nil, unchanged)

      assert translated ==
               Map.merge(write, %{
                 "base_revisions" => %{"signed_by" => 1},
                 "new_data" => %{"signed_by" => "Ada"},
                 "old_data" => %{}
               })

      assert info.unchanged == unchanged
      assert info.untranslated_values == %{}
    end

    test "drops an update left with nothing, and opens the call of the edge after it" do
      raw = batch([update(%{"stage" => "a"}), edge("add_relationship", same_call: true)])

      assert {:ok, %{"writes" => [translated]}, %{positions: [1]}} =
               translate(raw, steps([@rename_stage]), nil, %{"0" => ["stage"]})

      assert translated == edge("add_relationship")
    end

    test "casts and fills nothing for them" do
      ops = [
        add(:phase, :string, backfill: computed({:name, [:stage]})),
        %{op: :update_attribute, entity_type: Task, name: :signed_by, changes: [type: :integer]}
      ]

      write = update(%{"signed_by" => "n/a", "stage" => "a", "state" => "open"})

      assert {:ok, %{"writes" => [%{"new_data" => new_data}]},
              %{untranslated_values: untranslated_values}} =
               translate(batch([write]), steps(ops), nil, %{"0" => ["signed_by", "stage"]})

      assert new_data == %{"state" => "open"}
      assert untranslated_values == %{}
    end

    test "passes over what is no update's value" do
      for entry <- [1, create(%{"stage" => "a"}), %{"op" => "update", "new_data" => "nope"}] do
        raw = batch([entry])

        assert {:ok, ^raw, _info} = translate(raw, [], nil, %{"0" => ["stage"]})
      end
    end
  end

  # The batch's client knew of the places `stage` moved to, whose street old clients get for it now.
  defp translate_moved(
         writes,
         ops,
         moved \\ [add_place([optional: true], street: {:name, [:stage]})]
       ) do
    model = place_model()
    point = Enum.reduce(moved, model, &Model.fold_op(&2, &1))

    translate(batch(writes), steps(ops, point), nil, %{}, fn -> steps(moved, model) end)
  end

  defp delete_given(kind, name, path) do
    %{
      op: kind,
      entity_type: Task,
      line: 1,
      name: name,
      opts: [old_clients_get: computed({:name, path})]
    }
  end

  defp delete_moved_stage, do: delete_given(:delete_attribute, :stage, [:place, :street])

  # A place and a task at it, as the batch makes them.
  defp placed_task(place_id),
    do: [create_label(%{"street" => "Main"}, place_id), create(%{"place_id" => place_id})]

  test "makes an old update's moved value an update of the row it lives in now" do
    place_id = Entity.generate_id()
    [place, task] = placed_task(place_id)

    write =
      update(%{"signed_by" => "Ada", "stage" => "Side"},
        base_revisions: %{"signed_by" => 2, "stage" => 3}
      )

    ops = [
      delete_moved_stage(),
      %{op: :rename_attribute, entity_type: Label, from: :street, to: :road}
    ]

    assert {:ok, %{"writes" => [_place, ^task, moved, rest]}, info} =
             translate_moved([place, task, write], ops)

    assert moved == %{
             "base_revisions" => %{"road" => 3},
             "entity_id" => place_id,
             "entity_type" => @label_type,
             "new_data" => %{"road" => "Side"},
             "op" => "update",
             "stamp" => 5
           }

    assert rest == update(%{"signed_by" => "Ada"}, base_revisions: %{"signed_by" => 2})

    assert info.untranslated_values == %{}
    assert info.made == %{2 => %{"road" => "stage"}}
    assert info.moved == %{"2" => %{"road" => ["stage"]}}
    assert info.positions == [0, 1, 2, 2]

    # Nothing is left of one carrying nothing else.
    assert {:ok, %{"writes" => [_place, _task, %{"new_data" => %{"road" => "Side"}}]}, info} =
             translate_moved([place, task, update(%{"stage" => "Side"})], ops)

    assert info.positions == [0, 1, 2]
  end

  test "opens the call of an old update that only made a row with its first link" do
    writes = [create(%{}), update(%{"board_id" => "7", "stage" => "Side"})]

    assert {:ok, %{"writes" => [task, made, place, board]}, info} =
             translate_moved(writes, [delete_moved_stage(), widen(:board), widen(:place)])

    assert task == create(%{})
    assert %{"new_data" => %{"street" => "Side"}, "op" => "create"} = made
    assert place == link("place", made["entity_id"])
    assert board == joined_link("board", "7")
    assert info.leads == %{}
    assert info.positions == [0, 1, 1, 1]
  end

  test "moves no value of an old update with a call marker, for the parse to refuse" do
    [place, task] = placed_task(Entity.generate_id())

    for marker <- [true, false] do
      write =
        %{"signed_by" => "Ada", "stage" => "Side"}
        |> update()
        |> Map.put("same_call", marker)

      assert {:ok, %{"writes" => [^place, ^task, marked]}, %{moved: moved}} =
               translate_moved([place, task, write], [delete_moved_stage()])

      assert %{"op" => "update", "same_call" => ^marker} = marked
      assert moved == %{}
    end
  end

  test "tells of no reference at rest for the row made for a task the batch makes itself" do
    place = add_place([optional: true], street: {:name, [:stage]})
    writes = [create(%{"stage" => "Main"})]

    assert {:ok, %{"writes" => [made, _task]}, %{made_for: made_for}} =
             translate(batch(writes), steps([place], place_model()))

    assert %{"entity_type" => @label_type, "op" => "create"} = made
    assert made_for == %{}
  end

  test "walks an old update's moved value through the ops after the move" do
    place_id = Entity.generate_id()

    writes = fn value ->
      [create_label(%{"street" => "1"}, place_id), create(%{"place_id" => place_id})] ++
        [update(%{"signed_by" => "Ada"}), update(%{"stage" => value})]
    end

    retype = [delete_moved_stage(), retype(:street, :integer, Label)]

    assert {:ok, %{"writes" => [_place, _task, _update, %{"new_data" => %{"street" => 12}}]},
            _info} =
             translate_moved(writes.("12"), retype)

    assert {:rejected, 3, %{stage: [{:cast, :integer}]}} =
             translate_moved(writes.("x"), retype)

    # One whose new field goes too is left out, as the write spelled it.
    drop = [delete_moved_stage(), %{op: :delete_attribute, entity_type: Label, name: :street}]

    assert {:ok, %{"writes" => [_place, _task, _update]}, info} =
             translate_moved(writes.("12"), drop)

    assert info.untranslated_values["3"] == %{"stage" => "12"}

    # One server-only now is none an old tab may set.
    hide = [delete_moved_stage(), update_label_op(:street, server_only: true)]

    assert {:ok, %{"writes" => [_place, _task, _update]}, info} =
             translate_moved(writes.("12"), hide)

    assert info.untranslated_values["3"] == %{"stage" => "12"}
  end

  test "links the row an old update's reference moved to when the to-one it's in is widened" do
    [place_id, home_id, former_id] = for _nth <- 1..3, do: Entity.generate_id()

    home = fn opts ->
      %{op: :add_relationship, entity_type: Label, line: 1, name: :home, opts: opts, type: Label}
    end

    moved = [home.(optional: true), add_place([optional: true], home: {:name, [:board]})]

    ops = [
      delete_given(:delete_relationship, :board, [:place, :home]),
      %{op: :update_relationship, entity_type: Label, name: :home, changes: [type: [Label]]}
    ]

    writes = [
      create_label(%{}, place_id),
      create(%{"place_id" => place_id}),
      update(%{"board_id" => home_id}, old_data: %{"board_id" => former_id})
    ]

    assert {:ok, %{"writes" => [_place, _task, link, removal]}, info} =
             translate_moved(writes, ops, moved)

    assert %{"op" => "add_relationship", "relationship" => "home"} = link

    assert %{"entity_id" => ^place_id, "entity_type" => @label_type, "target_id" => ^home_id} =
             link

    refute Map.has_key?(link, "same_call")

    assert %{"op" => "delete_relationship", "same_call" => true} = removal
    assert removal["target_id"] == former_id

    assert info.untranslated_values == %{}
    assert info.made == %{2 => %{"home" => "board_id"}, 3 => %{"home" => "board_id"}}
    assert info.moved == %{"2" => %{"home" => ["board_id"]}, "3" => %{"home" => ["board_id"]}}
    assert info.positions == [0, 1, 2, 2]
  end

  test "moves no old update's value of an enum whose values the one it moved to doesn't share" do
    place_id = Entity.generate_id()

    grade = fn entity_type ->
      %{add(:grade, :enum, values: [:low, :high], optional: true) | entity_type: entity_type}
    end

    new_value = fn entity_type ->
      %{op: :add_enum_value, entity_type: entity_type, attribute: :grade, value: :top, opts: []}
    end

    moved = [grade.(Task), grade.(Label), add_place([optional: true], grade: {:name, [:grade]})]
    delete_grade = delete_given(:delete_attribute, :grade, [:place, :grade])
    [place, task] = placed_task(place_id)
    writes = [place, task, update(%{"grade" => "top"})]

    assert {:ok, %{"writes" => [_place, _task]}, info} =
             translate_moved(writes, [delete_grade], Enum.concat(moved, [new_value.(Task)]))

    assert info.untranslated_values == %{"2" => %{"grade" => "top"}}

    both = moved ++ [new_value.(Task), new_value.(Label)]

    assert {:ok, %{"writes" => [_place, _task, %{"new_data" => %{"grade" => "top"}}]}, info} =
             translate_moved(writes, [delete_grade], both)

    assert info.untranslated_values == %{}
  end

  test "copies an enum value to the row made for an old update as the row's own enum calls it now" do
    grade = fn entity_type ->
      %{
        add(:grade, :enum, values: [:low, :mid, :high, :top], optional: true)
        | entity_type: entity_type
      }
    end

    change = fn kind, entity_type, opts ->
      Map.merge(%{op: kind, entity_type: entity_type, attribute: :grade}, opts)
    end

    moved = [
      grade.(Task),
      grade.(Label),
      add_place([optional: true], street: {:name, [:stage]}, grade: {:name, [:grade]}),
      change.(:rename_enum_value, Label, %{from: :low, to: :poor}),
      change.(:rename_enum_value, Task, %{from: :mid, to: :fair}),
      change.(:delete_enum_value, Label, %{value: :high}),
      change.(:add_enum_value, Task, %{value: :new, opts: []}),
      change.(:add_enum_value, Label, %{value: :new, opts: []}),
      change.(:add_enum_value, Task, %{value: :odd, opts: []})
    ]

    again = fn entity_type ->
      [
        change.(:delete_enum_value, entity_type, %{value: :high}),
        change.(:add_enum_value, entity_type, %{value: :high, opts: []})
      ]
    end

    unshared = Enum.take(moved, 3) ++ Enum.take(moved, -1)

    made_grade = fn grade, moved ->
      writes = [create(%{"grade" => grade}), update(%{"stage" => "Side"})]

      assert {:ok, %{"writes" => [_task, made, _update]}, _info} =
               translate_moved(writes, [delete_moved_stage()], moved)

      assert %{"op" => "create", "new_data" => %{"street" => "Side"} = new_data} = made

      new_data["grade"]
    end

    assert Enum.map(["low", "fair", "high", "top", "new", "odd", nil], &made_grade.(&1, moved)) ==
             ["poor", "mid", nil, "top", "new", nil, nil]

    for entity_type <- [Task, Label] do
      assert made_grade.("high", Enum.take(moved, 3) ++ again.(entity_type)) == "high"
    end

    # A value can be false, renamed to on one side or added on both.
    to_false = change.(:rename_enum_value, Label, %{from: :low, to: false})
    add_false = &change.(:add_enum_value, &1, %{value: false, opts: []})

    for {value, ops} <- [{"low", [to_false]}, {"false", [add_false.(Task), add_false.(Label)]}] do
      assert made_grade.(value, Enum.take(moved, 3) ++ ops) == "false"
    end

    # The places at rest still hold the value when one chunk deletes it and adds it again.
    rename = change.(:rename_enum_value, Task, %{from: :high, to: :best})

    added_again =
      moved
      |> Enum.take(3)
      |> Enum.concat([rename | again.(Label)])

    for {one_chunk?, expected} <- [{true, "high"}, {false, nil}] do
      {earlier, [delete, add]} =
        added_again
        |> steps(place_model())
        |> Enum.split(-2)

      {_op, _pre_model, point, _chunk_model} = add
      last_steps = if one_chunk?, do: one_chunk([delete, add]), else: [delete, add]
      writes = [create(%{"grade" => "best"}), update(%{"stage" => "Side"})]

      assert {:ok, %{"writes" => [_task, %{"new_data" => made}, _update]}, _info} =
               translate(batch(writes), steps([delete_moved_stage()], point), nil, %{}, fn ->
                 earlier ++ last_steps
               end)

      assert made["grade"] == expected
    end

    # One the row can't hold is told of as left out.
    writes = [create(%{}), update(%{"grade" => "odd", "stage" => "Side"})]
    ops = [delete_moved_stage(), delete_given(:delete_attribute, :grade, [:place, :grade])]

    assert {:ok, %{"writes" => [_task, %{"new_data" => %{"grade" => nil}}, _update]}, info} =
             translate_moved(writes, ops, unshared)

    assert info.untranslated_values == %{"1" => %{"grade" => "odd"}}

    # A field server-only now is none a write may name, with a nil either.
    hide = [delete_moved_stage(), update_label_op(:grade, server_only: true)]

    assert {:ok, %{"writes" => [_task, %{"new_data" => made}, _update]}, _info} =
             translate_moved(writes, hide, unshared)

    assert made == %{"street" => "Side"}
  end

  test "leaves a value that can't be read to the default of the field requiring one in the row made for an old update" do
    grade = fn entity_type, opts ->
      %{add(:grade, :enum, [{:values, [:low, :high]} | opts]) | entity_type: entity_type}
    end

    new_value = %{
      op: :add_enum_value,
      entity_type: Task,
      attribute: :grade,
      value: :top,
      opts: []
    }

    writes = [create(%{"grade" => "top"}), update(%{"stage" => "Side"})]

    translate_graded = fn opts ->
      moved = [
        grade.(Task, optional: true),
        grade.(Label, opts),
        add_place([optional: true], street: {:name, [:stage]}, grade: {:name, [:grade]}),
        new_value
      ]

      translate_moved(writes, [delete_moved_stage()], moved)
    end

    assert {:ok, %{"writes" => [_task, place, _link]},
            %{untranslated_values: untranslated_values}} =
             translate_graded.(default: :low)

    assert %{"op" => "create", "new_data" => %{"street" => "Side"} = new_data} = place
    refute Map.has_key?(new_data, "grade")
    assert untranslated_values == %{}

    # Without a default there's nothing to make the row with.
    assert {:ok, %{"writes" => [_task]}, %{untranslated_values: %{"1" => %{"stage" => "Side"}}}} =
             translate_graded.([])
  end

  test "moves no old update's value by a create backfill that only made rows for nils" do
    add_place = %{
      op: :add_relationship,
      entity_type: Task,
      name: :place,
      opts: [optional: true],
      type: Label
    }

    tighten =
      :place
      |> update_relationship(
        optional: false,
        backfill: computed({:create, [street: {:name, [:stage]}]})
      )
      |> Map.put(:line, 1)

    place_id = Entity.generate_id()
    [place, task] = placed_task(place_id)
    writes = [place, task, update(%{"stage" => "Side"})]

    assert {:ok, %{"writes" => [_place, _task]}, info} =
             translate_moved(writes, [delete_moved_stage()], [add_place, tighten])

    assert info.untranslated_values == %{"2" => %{"stage" => "Side"}}
  end

  test "leaves out a later old update's value with the field of the row made for an earlier one" do
    id = Entity.generate_id()
    update = &update(%{"stage" => &1}, id: id)
    writes = [create(%{}, id: id), update.("Main"), update.("Side")]
    translated = &translate_moved(writes, [delete_moved_stage() | &1])

    assert {:ok, %{"writes" => [_task, place, _link]}, info} =
             translated.([%{op: :rename_attribute, entity_type: Label, from: :street, to: :road}])

    assert %{"op" => "create", "new_data" => %{"road" => "Side"}} = place
    assert info.untranslated_values == %{}
    assert info.made == %{1 => %{"road" => "stage"}}

    untranslated_values = %{"1" => %{"stage" => "Main"}, "2" => %{"stage" => "Side"}}

    for op <- [
          %{op: :delete_attribute, entity_type: Label, name: :street},
          update_label_op(:street, server_only: true)
        ] do
      assert {:ok, _translated, %{untranslated_values: ^untranslated_values}} = translated.([op])
    end

    # What another row is made from that field holds it too.
    deeper = [
      %{
        op: :add_relationship,
        entity_type: Label,
        line: 1,
        name: :home,
        opts: [backfill: computed({:create, city: {:name, [:street]}}), optional: true],
        type: Label
      },
      %{op: :delete_attribute, entity_type: Label, name: :street}
    ]

    assert {:ok, %{"writes" => writes}, info} = translated.(deeper)
    assert Enum.any?(writes, &match?(%{"op" => "create", "new_data" => %{"city" => "Side"}}, &1))
    assert info.untranslated_values == %{}
  end

  test "keeps a later old update's value with what was filled from the row made before the value moved" do
    id = Entity.generate_id()
    update = &update(%{"stage" => &1}, id: id)
    writes = [create(%{}, id: id), update.("Main"), update.("Side")]

    add_home = %{
      op: :add_relationship,
      entity_type: Label,
      line: 1,
      name: :home,
      opts: [backfill: computed({:create, city: {:name, [:street]}}), optional: true],
      type: Label
    }

    add_road = %{
      op: :add_attribute,
      entity_type: Label,
      line: 1,
      name: :road,
      opts: [backfill: computed({:name, [:street]}), optional: true],
      type: :string
    }

    place = add_place([optional: true], street: {:name, [:stage]})
    delete_street = %{op: :delete_attribute, entity_type: Label, name: :street}

    for {fill, field} <- [{add_home, "city"}, {add_road, "road"}] do
      assert {:ok, %{"writes" => writes}, info} =
               translate_moved(writes, [place, fill, delete_moved_stage(), delete_street], [])

      assert Enum.any?(
               writes,
               &match?(%{"op" => "create", "new_data" => %{^field => "Side"}}, &1)
             )

      assert info.untranslated_values == %{}
    end

    # Nothing made from it is left.
    assert {:ok, _translated, %{untranslated_values: untranslated_values}} =
             translate_moved(writes, [place, delete_moved_stage(), delete_street], [])

    assert untranslated_values == %{"1" => %{"stage" => "Main"}, "2" => %{"stage" => "Side"}}
  end

  test "knows a later old update's value in the row made for an earlier one however it's spelled" do
    float = fn entity, name ->
      %{op: :add_attribute, entity_type: entity, name: name, type: :float, opts: [optional: true]}
    end

    model = place_model([float.(Task, :rate), float.(Label, :price)])
    moved = [add_place([optional: true], price: {:name, [:rate]}, street: {:name, [:stage]})]
    point = Enum.reduce(moved, model, &Model.fold_op(&2, &1))

    ops = [delete_given(:delete_attribute, :rate, [:place, :price]), delete_moved_stage()]
    id = Entity.generate_id()

    # A browser sends 2.0 as 2.
    for {earlier, later} <- [{1, 2}, {1.0, 2.0}] do
      writes = [
        create(%{}, id: id),
        update(%{"stage" => "Main"}, id: id),
        update(%{"rate" => earlier}, id: id),
        update(%{"rate" => later}, id: id)
      ]

      assert {:ok, %{"writes" => [_task, place, _link]},
              %{untranslated_values: untranslated_values}} =
               translate(batch(writes), steps(ops, point), nil, %{}, fn -> steps(moved, model) end)

      assert %{"op" => "create", "new_data" => %{"price" => 2.0, "street" => "Main"}} = place
      assert untranslated_values == %{}
    end
  end

  test "asks for the steps before an old batch's point only for an update and a member given by a path" do
    earlier = fn -> flunk("asked for") end

    for {write, op} <- [
          {update(%{"stage" => "a"}), delete(:stage)},
          {update(%{"stage" => "a"}), delete_given(:delete_attribute, :stage, [:signed_by])},
          {create(%{"stage" => "a"}), delete_given(:delete_attribute, :stage, [:board, :street])}
        ] do
      assert {:ok, _translated, %{moved: moved}} =
               translate(batch([write]), steps([op], place_model()), nil, %{}, earlier)

      assert moved == %{}
    end
  end

  test "keeps each write at its place" do
    writes = [update(%{"stage" => "a"}), update(%{"stage" => "b"})]

    assert {:ok, _raw, %{positions: [0, 1]}} = translate(batch(writes), steps([@rename_stage]))
  end

  test "passes a malformed batch through for the parse to refuse" do
    raw = %{"data_model_digest" => "0ld", "writes" => "nope"}

    assert translate(raw, steps([@rename_stage])) ==
             {:ok, raw,
              %{
                filled: %{},
                holds: %{},
                late_edits: [],
                leads: %{},
                logged: %{},
                logs_elsewhere?: false,
                made: %{},
                made_for: %{},
                moved: %{},
                names: %{},
                next_ways: %{},
                positions: [],
                settled: %{},
                superseded: %{},
                unchanged: %{},
                untranslated_values: %{},
                unwritten: %{},
                ways: nil
              }}

    malformed = batch([1, %{"entity_type" => 2}])

    assert {:ok, ^malformed, _info} = translate(malformed, steps([@rename_stage]))
  end
end
