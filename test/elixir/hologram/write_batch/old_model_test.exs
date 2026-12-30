defmodule Hologram.WriteBatch.OldModelTest do
  # async: false - the migration history is kept in persistent terms, shared by the whole node.
  use Hologram.Test.FixtureDatabaseCase, async: false

  import ExUnit.CaptureLog
  import Hologram.WriteBatch

  alias Hologram.Auth
  alias Hologram.Auth.Context
  alias Hologram.Auth.RoleGrant
  alias Hologram.DB
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.EntityOperations
  alias Hologram.DB.ModelHistory
  alias Hologram.DB.Oplog
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Migration.History
  alias Hologram.Migration.Value
  alias Hologram.Runtime.Serializer
  alias Hologram.Server
  alias Hologram.Sync.Cursor
  alias Hologram.Sync.Lens
  alias Hologram.Test.Fixtures.Entity.Module1
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Entity.Module15, as: Tag
  alias Hologram.Test.Fixtures.Entity.Module19
  alias Hologram.Test.Fixtures.Entity.Module21
  alias Hologram.Test.Fixtures.Entity.Module26, as: Channel
  alias Hologram.Test.Fixtures.Entity.Module27, as: Topic
  alias Hologram.Test.Fixtures.Entity.Module67, as: Note
  alias Hologram.Test.Fixtures.Entity.Module68
  alias Hologram.Test.Fixtures.Job.Module1, as: Job
  alias Hologram.Test.Fixtures.Job.Module4, as: Upload
  alias Hologram.Test.Fixtures.Job.Module5, as: Export
  alias Hologram.Test.Fixtures.Policy.Module2, as: Shared
  alias Hologram.Test.Fixtures.Policy.Module38, as: Room
  alias Hologram.Test.Fixtures.Policy.Module46, as: Workshop
  alias Hologram.Test.Fixtures.Policy.Module53, as: Bin
  alias Hologram.Test.Fixtures.Policy.Module59, as: Task
  alias Hologram.Test.Fixtures.Policy.Module60, as: Label
  alias Hologram.Test.Fixtures.Policy.Module61, as: Board
  alias Hologram.Test.Fixtures.Policy.Module69, as: Notice
  alias Hologram.Test.Fixtures.Policy.Module70, as: Labelled
  alias Hologram.Test.Fixtures.WriteBatch.Module10, as: Trip
  alias Hologram.Test.Fixtures.WriteBatch.Module11, as: Tour
  alias Hologram.Test.Fixtures.WriteBatch.Module12, as: Stop
  alias Hologram.Test.Fixtures.WriteBatch.Module13, as: Visit
  alias Hologram.Test.Fixtures.WriteBatch.Module14, as: Project
  alias Hologram.Test.Fixtures.WriteBatch.Module15, as: Todo
  alias Hologram.Test.Fixtures.WriteBatch.Module16, as: Subtask
  alias Hologram.Test.Fixtures.WriteBatch.Module6, as: Ticket
  alias Hologram.Test.Fixtures.WriteBatch.Module9, as: Place
  alias Hologram.WriteBatch.Record
  alias Hologram.WriteBatch.Translation

  @old_digest "0123456789abcdef0123456789abcdef"

  # The names a type renamed since had at the batch's point.
  @old_gone Hologram.Test.Fixtures.Entity.OldGone
  @old_export Hologram.Test.Fixtures.Job.OldExport
  @old_job Hologram.Test.Fixtures.Job.OldJob
  @old_note Hologram.Test.Fixtures.Entity.OldNote
  @old_shared Hologram.Test.Fixtures.Policy.OldShared
  @old_ticket Hologram.Test.Fixtures.WriteBatch.OldTicket
  @old_version "20260101000000000"

  # What a bundle built at the batch's point sends (see `History.client_digest/2`).
  @old_client_digest History.client_digest(@old_digest, [@old_version])
  @current_version "20260201000000000"

  setup do
    Lens.reset_cache()
    on_exit(&Lens.reset_cache/0)

    stand_history()

    :ok
  end

  # The history as the migration table and the release's migrations give it, stood in the
  # history's cache: the batch's point has a task whose `phase`, `signer`, `count` and `labels` are
  # called `stage`, `signed_by`, `tally` and `tags`, a shared row type whose `member` role is called
  # `associate`, a note type whose `kind` :x is called :ex, and a job and a ticket type, each of
  # the four types under another name - and the file after it renames them all. A history with
  # deletes is served no lens, so the deletes are stood only where asked for (see
  # `stand_deletes/0`).
  defp stand_history(
         recorded \\ %{@old_version => @old_digest, @current_version => Model.digest()},
         deletes \\ {[], []},
         applied \\ %{}
       ) do
    {added, deleted} = deletes

    migrations = [
      %{
        ops: [
          %{op: :create_entity_type, entity_type: Label},
          %{op: :create_entity_type, entity_type: Task},
          %{op: :add_attribute, entity_type: Task, name: :stage, type: :string, opts: []},
          %{op: :add_attribute, entity_type: Task, name: :signed_by, type: :string, opts: []},
          %{op: :add_attribute, entity_type: Task, name: :tally, type: :integer, opts: []},
          %{op: :add_relationship, entity_type: Task, name: :tags, type: [Label], opts: []},
          %{op: :create_entity_type, entity_type: @old_shared},
          %{
            op: :add_attribute,
            entity_type: @old_shared,
            name: :public,
            type: :boolean,
            opts: []
          },
          %{op: :add_role, entity_type: @old_shared, name: :associate, opts: []},
          %{op: :create_entity_type, entity_type: @old_note},
          %{
            op: :add_attribute,
            entity_type: @old_note,
            name: :kind,
            type: :enum,
            opts: [values: [:ex, :y]]
          },
          %{op: :create_entity_type, entity_type: @old_job},
          %{op: :create_entity_type, entity_type: Tag},
          %{op: :create_entity_type, entity_type: @old_ticket},
          %{op: :add_attribute, entity_type: @old_ticket, name: :status, type: :string, opts: []},
          %{op: :add_relationship, entity_type: @old_ticket, name: :tags, type: [Tag], opts: []}
          | added
        ],
        version: @old_version
      },
      %{
        ops: [
          %{op: :rename_attribute, entity_type: Task, from: :stage, to: :phase},
          %{op: :rename_attribute, entity_type: Task, from: :signed_by, to: :signer},
          %{op: :rename_attribute, entity_type: Task, from: :tally, to: :count},
          %{op: :rename_relationship, entity_type: Task, from: :tags, to: :labels},
          %{op: :rename_entity_type, from: @old_shared, to: Shared},
          %{op: :rename_role, entity_type: Shared, from: :associate, to: :member},
          %{op: :rename_entity_type, from: @old_note, to: Note},
          %{op: :rename_enum_value, entity_type: Note, attribute: :kind, from: :ex, to: :x},
          %{op: :rename_entity_type, from: @old_job, to: Job},
          %{op: :rename_entity_type, from: @old_ticket, to: Ticket}
          | deleted
        ],
        version: @current_version
      }
    ]

    # Folding to the running model, as a consistent release's files do.
    history = %{History.build(recorded, migrations, applied) | data_model_digest: Model.digest()}

    :persistent_term.put({History, :history, Model.digest()}, {:ok, history})
  end

  # The batch's point has a task and a ticket `memo` and a type since deleted, and the file after it
  # deletes them.
  defp stand_deletes do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :add_attribute, entity_type: Task, name: :memo, type: :string, opts: []},
         %{op: :add_attribute, entity_type: @old_ticket, name: :memo, type: :string, opts: []},
         %{op: :create_entity_type, entity_type: @old_gone}
       ],
       [
         %{op: :delete_attribute, entity_type: Task, name: :memo},
         %{op: :delete_attribute, entity_type: Ticket, name: :memo},
         %{op: :delete_entity_type, entity_type: @old_gone}
       ]}
    )
  end

  defp create_user(email) do
    %{email: email}
    |> Module14.new()
    |> DB.create!()
  end

  defp create_task(values \\ %{phase: "draft"}) do
    values
    |> Task.new()
    |> DB.create!()
  end

  defp envelope(writes, opts \\ []) do
    %{
      "batch_id" => Entity.generate_id(),
      "instance_id" => "i1",
      "replica_id" => Keyword.get(opts, :replica_id, UUID.uuid4()),
      "data_model_digest" => Keyword.get(opts, :data_model_digest, @old_client_digest),
      "seq" => 1,
      "writes" => writes
    }
  end

  defp rejected(index, reason) do
    {:ok,
     %{
       "rejection_reason" => Serializer.serialize!(reason),
       "rejection_write_index" => index,
       "status" => "rejected"
     }}
  end

  # A grant on the given row as an old tab sends it: under the type and role labels its model had,
  # and the id those labels derive.
  defp old_grant(op, user_id, resource, role, stamp \\ System.os_time(:microsecond)) do
    entity_type = Codec.encode_enum_value(@old_shared)
    grant_part = if op == "delete", do: "old_data", else: "new_data"
    role = Atom.to_string(role)

    %{
      "op" => op,
      "entity_type" => inspect(RoleGrant),
      "entity_id" => RoleGrant.derive_id_from_labels(user_id, entity_type, resource.id, role),
      grant_part => %{
        "entity_id" => resource.id,
        "entity_type" => entity_type,
        "role" => role,
        "user_id" => user_id
      },
      "stamp" => stamp
    }
  end

  defp server(user_id \\ nil), do: %Server{user_id: user_id}

  defp stamp_above(row) do
    highest =
      row.__meta__.revisions
      |> Map.values()
      |> Enum.max()

    max(System.os_time(:microsecond), highest + 1)
  end

  defp update_write(row, new_data, opts \\ []) do
    %{
      "op" => "update",
      "entity_type" => inspect(Task),
      "entity_id" => row.id,
      "new_data" => new_data,
      "base_revisions" => Keyword.get(opts, :base_revisions),
      "stamp" => Keyword.get(opts, :stamp, stamp_above(row)),
      "old_data" => Keyword.get(opts, :old_data)
    }
  end

  test "lands an old update of a renamed attribute under its current name" do
    task = create_task()

    assert run(envelope([update_write(task, %{"stage" => "review"})]), server()) ==
             {:ok,
              %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}}

    assert EntityOperations.get(Task, task.id).phase == "review"
  end

  # A tab built before a migration whose file swaps a task's phase and signer through a temporary
  # name, ending at a model of the same digest: its batch names the running model's digest itself,
  # and the running build's client digest is another, as its files are more.
  test "lands the update of a tab built before a swap ending at the same model under the swapped name" do
    Lens.reset_cache()

    swap =
      for {from, to} <- [phase: :middle, signer: :phase, middle: :signer],
          do: %{op: :rename_attribute, entity_type: Task, from: from, to: to}

    migrations = [
      %{
        ops: [
          %{op: :create_entity_type, entity_type: Task},
          %{op: :add_attribute, entity_type: Task, name: :phase, type: :string, opts: []},
          %{op: :add_attribute, entity_type: Task, name: :signer, type: :string, opts: []}
        ],
        version: @old_version
      },
      %{ops: swap, version: @current_version}
    ]

    history = %{
      History.build(%{}, migrations)
      | data_model_digest: Model.digest(),
        positions: %{Model.digest() => [@old_version]}
    }

    :persistent_term.put({History, :history, Model.digest()}, {:ok, history})

    :persistent_term.put(
      {History, :client_digest, Model.digest()},
      History.client_digest(Model.digest(), [@old_version, @current_version])
    )

    task = create_task()
    batch = envelope([update_write(task, %{"phase" => "ann"})], data_model_digest: Model.digest())

    assert {:ok, %{"status" => "confirmed"}} = run(batch, server())

    assert %{phase: "draft", signer: "ann"} = EntityOperations.get(Task, task.id)
  end

  # A bundle of a Hologram from before client digests sends the bare digest of its model.
  test "lands an old update from a bundle built before client digests under its current name" do
    task = create_task()
    batch = envelope([update_write(task, %{"stage" => "review"})], data_model_digest: @old_digest)

    assert {:ok, %{"status" => "confirmed"}} = run(batch, server())

    assert EntityOperations.get(Task, task.id).phase == "review"
  end

  # Its bare digest is the running model's, and a bundle of either point sends it, one with a
  # task's phase and signer the other way around.
  test "refuses the batch of a bundle built before client digests whose digest two points have" do
    swap =
      for {from, to} <- [phase: :middle, signer: :phase, middle: :signer],
          do: %{op: :rename_attribute, entity_type: Task, from: from, to: to}

    migrations = [
      %{
        ops: [
          %{op: :create_entity_type, entity_type: Task},
          %{op: :add_attribute, entity_type: Task, name: :phase, type: :string, opts: []},
          %{op: :add_attribute, entity_type: Task, name: :signer, type: :string, opts: []}
        ],
        version: @old_version
      },
      %{ops: swap, version: @current_version}
    ]

    recorded = %{@old_version => Model.digest(), @current_version => Model.digest()}
    history = %{History.build(recorded, migrations) | data_model_digest: Model.digest()}

    :persistent_term.put({History, :history, Model.digest()}, {:ok, history})

    :persistent_term.put(
      {History, :client_digest, Model.digest()},
      History.client_digest(Model.digest(), [@old_version, @current_version])
    )

    task = create_task()
    batch = envelope([update_write(task, %{"phase" => "ann"})], data_model_digest: Model.digest())

    assert run(batch, server()) == rejected(nil, :unknown_data_model)

    assert EntityOperations.get(Task, task.id).phase == "draft"
  end

  test "lands an old edge of a renamed relationship under its current name" do
    task = create_task()
    label = DB.create!(Label.new())

    edge = %{
      "op" => "add_relationship",
      "entity_type" => inspect(Task),
      "entity_id" => task.id,
      "relationship" => "tags",
      "stamp" => System.os_time(:microsecond),
      "target_id" => label.id
    }

    assert {:ok, %{"status" => "confirmed"}} = run(envelope([edge]), server())

    statement =
      ~s|SELECT count(*) FROM "hologram_data"."#{DB.join_table_name(Task, :labels)}" | <>
        ~s|WHERE "source_id" = $1 AND "target_id" = $2|

    params = [Codec.encode(task.id, :id), Codec.encode(label.id, :id)]

    assert {:ok, %Postgrex.Result{rows: [[1]]}} = Connection.query(statement, params)
  end

  test "carries the stamp of an old update to the renamed column" do
    task = create_task()
    newer = task.__meta__.revisions.phase + 1_000_000

    set_revisions(Task, task.id, %{"phase" => newer})

    write =
      update_write(task, %{"stage" => "review"},
        base_revisions: %{"stage" => newer},
        stamp: newer + 1
      )

    assert run(envelope([write]), server()) ==
             {:ok,
              %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}}

    row = EntityOperations.get(Task, task.id)

    assert row.phase == "review"
    assert row.__meta__.revisions.phase == newer + 1
  end

  # A stamp not above a revision the write was based on is refused, and lost when it was based on none.
  test "carries the revision an old update was based on to the renamed column" do
    task = create_task()
    newer = task.__meta__.revisions.phase + 1_000_000

    set_revisions(Task, task.id, %{"phase" => newer})

    write =
      update_write(task, %{"stage" => "review"},
        base_revisions: %{"stage" => newer},
        stamp: newer - 1
      )

    assert run(envelope([write]), server()) == rejected(0, :invalid_stamp)
  end

  # Settled 1: what stands goes back through the lens the old tab is served by.
  test "answers what an old update lost and what stands under the names it spelled them by" do
    task = create_task()
    seen = task.__meta__.revisions.phase
    newer = seen + 1_000_000

    set_revisions(Task, task.id, %{"phase" => newer})

    write =
      update_write(task, %{"stage" => "review"},
        base_revisions: %{"stage" => seen},
        stamp: newer - 1
      )

    assert {:ok, answer} = run(envelope([write]), server())

    assert answer["overridden_values"] == %{"0" => %{"stage" => "review"}}
    assert answer["replacement_values"]["0"]["stage"] == "draft"
    assert answer["replacement_values"]["0"]["$revisions"] == %{"stage" => newer}
    refute Map.has_key?(answer["replacement_values"]["0"], "phase")

    assert EntityOperations.get(Task, task.id).phase == "draft"
  end

  test "lands an old create of a renamed type with a renamed enum value" do
    id = Entity.generate_id()

    write = %{
      "op" => "create",
      "entity_type" => inspect(@old_note),
      "entity_id" => id,
      "new_data" => %{"kind" => "ex", "title" => "old"},
      "stamp" => System.os_time(:microsecond)
    }

    assert run(envelope([write]), server()) ==
             {:ok,
              %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}}

    assert %Note{kind: :x, title: "old"} = EntityOperations.get(Note, id)
  end

  test "lands an old job create under its renamed job type" do
    user = create_user("old-job@example.com")
    id = Entity.generate_id()

    write = %{
      "op" => "create",
      "entity_type" => inspect(@old_job),
      "entity_id" => id,
      "new_data" => %{},
      "stamp" => System.os_time(:microsecond)
    }

    assert run(envelope([write]), server(user.id)) ==
             {:ok,
              %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}}

    assert %Job{status: :queued, actor_id: actor_id} = EntityOperations.get(Job, id)
    assert actor_id == user.id
  end

  test "lands an old job cancel under its renamed job type, answering its status and when it ended" do
    Lens.reset_cache()

    statuses = [:queued, :running, :done, :failed, :cancelled]

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :create_entity_type, entity_type: @old_export},
         %{
           op: :add_attribute,
           entity_type: @old_export,
           name: :ended_at,
           type: :datetime,
           opts: []
         },
         %{
           op: :add_attribute,
           entity_type: @old_export,
           name: :status,
           type: :enum,
           opts: [values: statuses]
         }
       ], [%{op: :rename_entity_type, from: @old_export, to: Export}]}
    )

    user = create_user("old-job-cancel@example.com")
    job = Context.with_actor(user.id, fn -> Hologram.Job.create!(Export) end)
    task = create_task()

    writes = [
      update_write(task, %{"stage" => "review"}),
      %{"op" => "cancel", "entity_type" => inspect(@old_export), "entity_id" => job.id}
    ]

    assert {:ok, %{"status" => "confirmed", "replacement_values" => replacement_values}} =
             run(envelope(writes), server(user.id))

    assert %{status: :cancelled, __meta__: %{revisions: revisions}} =
             row = EntityOperations.get(Export, job.id)

    assert replacement_values == %{
             "1" => %{
               "$revisions" => %{"ended_at" => revisions.ended_at, "status" => revisions.status},
               "ended_at" => Codec.encode_wire(row.ended_at, :datetime),
               "status" => "cancelled"
             }
           }
  end

  test "lands an old grant under a renamed type and role, under the id its new labels derive" do
    member = create_user("old-grant-member@example.com")
    user = create_user("old-grant-user@example.com")
    resource = DB.create!(Shared.new())

    Auth.grant_role(member, :member, resource)

    write = old_grant("create", user.id, resource, :associate)

    assert run(envelope([write]), server(member.id)) ==
             {:ok,
              %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}}

    id = RoleGrant.derive_id(user.id, Shared, resource.id, :member)

    assert id != write["entity_id"]
    assert %RoleGrant{role: :member, user_id: user_id} = EntityOperations.get(RoleGrant, id)
    assert user_id == user.id
  end

  test "revokes the grant an old revocation under a renamed type and role states" do
    member = create_user("old-revoke-member@example.com")
    user = create_user("old-revoke-user@example.com")
    resource = DB.create!(Shared.new())

    Auth.grant_role(member, :member, resource)
    Auth.grant_role(user, :member, resource)

    id = RoleGrant.derive_id(user.id, Shared, resource.id, :member)

    grant = EntityOperations.get(RoleGrant, id)

    write = old_grant("delete", user.id, resource, :associate, stamp_above(grant))

    assert {:ok, %{"status" => "confirmed"}} = run(envelope([write]), server(member.id))

    assert EntityOperations.get(RoleGrant, id) == nil
  end

  test "answers what a stale old revocation lost under the labels it sent" do
    member = create_user("old-stale-revoke-member@example.com")
    user = create_user("old-stale-revoke-user@example.com")
    resource = DB.create!(Shared.new())

    Auth.grant_role(member, :member, resource)
    Auth.grant_role(user, :member, resource)

    id = RoleGrant.derive_id(user.id, Shared, resource.id, :member)

    write = old_grant("delete", user.id, resource, :associate, 1)

    assert {:ok, %{"status" => "confirmed", "overridden_values" => %{"0" => lost}}} =
             run(envelope([write]), server(member.id))

    assert Map.take(lost, Map.keys(write["old_data"])) == write["old_data"]

    assert %RoleGrant{} = EntityOperations.get(RoleGrant, id)
  end

  test "lands an old call of a renamed type whole" do
    ticket =
      [status: "open"]
      |> Ticket.new()
      |> DB.create!()

    tag =
      %{label: "plain", token: "t"}
      |> Tag.new()
      |> DB.create!()

    writes = [
      %{
        "op" => "update",
        "entity_type" => inspect(@old_ticket),
        "entity_id" => ticket.id,
        "new_data" => %{"status" => "closed"},
        "stamp" => stamp_above(ticket)
      },
      %{
        "op" => "add_relationship",
        "entity_type" => inspect(@old_ticket),
        "entity_id" => ticket.id,
        "relationship" => "tags",
        "stamp" => stamp_above(ticket),
        "target_id" => tag.id,
        "same_call" => true
      }
    ]

    assert run(envelope(writes), server()) ==
             {:ok,
              %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}}

    assert EntityOperations.get(Ticket, ticket.id).status == "closed"

    statement =
      ~s|SELECT count(*) FROM "hologram_data"."#{DB.join_table_name(Ticket, :tags)}" | <>
        ~s|WHERE "source_id" = $1 AND "target_id" = $2|

    params = [Codec.encode(ticket.id, :id), Codec.encode(tag.id, :id)]

    assert {:ok, %Postgrex.Result{rows: [[1]]}} = Connection.query(statement, params)
  end

  test "leaves out an old write's value of a deleted attribute and lands the rest" do
    stand_deletes()

    task = create_task()
    raw = envelope([update_write(task, %{"stage" => "review", "memo" => "private words"})])

    log =
      capture_log(fn ->
        assert run(raw, server()) ==
                 {:ok,
                  %{
                    "status" => "confirmed",
                    "overridden_values" => %{"0" => %{"memo" => "private words"}},
                    "replacement_values" => %{},
                    "untranslated_values" => %{"0" => %{"memo" => "private words"}}
                  }}
      end)

    assert log =~ "left out memo of an older build's write to #{inspect(Task)}"
    refute log =~ "private words"

    assert EntityOperations.get(Task, task.id).phase == "review"

    # The record keeps what was left out with the answer.
    assert Record.find(raw["replica_id"], 1, raw["batch_id"]).result["untranslated_values"] == %{
             "0" => %{"memo" => "private words"}
           }
  end

  test "drops an old update left with nothing and answers the writes after it at their places" do
    stand_deletes()

    task = create_task()
    seen = task.__meta__.revisions.phase
    newer = seen + 1_000_000

    set_revisions(Task, task.id, %{"phase" => newer})

    writes = [
      update_write(task, %{"memo" => "x"}),
      update_write(task, %{"stage" => "review"},
        base_revisions: %{"stage" => seen},
        stamp: newer - 1
      )
    ]

    {{:ok, answer}, _log} = with_log(fn -> run(envelope(writes), server()) end)

    assert answer["overridden_values"] == %{
             "0" => %{"memo" => "x"},
             "1" => %{"stage" => "review"}
           }

    # No lens serves a model a delete has passed, so what stands is left out.
    assert answer["replacement_values"] == %{}
    assert answer["untranslated_values"] == %{"0" => %{"memo" => "x"}}
  end

  test "drops an old value left out beside one the same write lost" do
    stand_deletes()

    task = create_task()
    seen = task.__meta__.revisions.phase
    newer = seen + 1_000_000

    set_revisions(Task, task.id, %{"phase" => newer})

    write =
      update_write(task, %{"memo" => "x", "stage" => "review"},
        base_revisions: %{"stage" => seen},
        stamp: newer - 1
      )

    {{:ok, answer}, _log} = with_log(fn -> run(envelope([write]), server()) end)

    assert answer["overridden_values"] == %{"0" => %{"memo" => "x", "stage" => "review"}}
  end

  test "drops no left out value of an old create" do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[%{op: :add_attribute, entity_type: @old_note, name: :memo, type: :string, opts: []}],
       [%{op: :delete_attribute, entity_type: Note, name: :memo}]}
    )

    write = old_note_create(%{"kind" => "ex", "memo" => "private words", "title" => "old"})

    {answer, _log} = with_log(fn -> run(envelope([write]), server()) end)

    assert answer ==
             {:ok,
              %{
                "status" => "confirmed",
                "overridden_values" => %{},
                "replacement_values" => %{},
                "untranslated_values" => %{"0" => %{"memo" => "private words"}}
              }}
  end

  test "drops the left out amount and edge of old writes, and again for a resend" do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :add_attribute, entity_type: Task, name: :score, type: :integer, opts: []},
         %{op: :add_relationship, entity_type: Task, name: :watchers, type: [Label], opts: []}
       ],
       [
         %{op: :delete_attribute, entity_type: Task, name: :score},
         %{op: :delete_relationship, entity_type: Task, name: :watchers}
       ]}
    )

    task = create_task()
    target_id = Entity.generate_id()

    amount =
      task
      |> update_write(%{"stage" => "review"})
      |> Map.put("attribute_ops", %{"score" => %{"increment" => 2}})

    edge = %{
      "op" => "add_relationship",
      "entity_type" => inspect(Task),
      "entity_id" => task.id,
      "relationship" => "watchers",
      "target_id" => target_id
    }

    raw = envelope([amount, edge, %{edge | "op" => "delete_relationship"}])

    untranslated_values = %{
      "0" => %{"$attribute_ops" => %{"score" => %{"increment" => 2}}},
      "1" => %{"watchers" => target_id}
    }

    # A removal loses no value, so it's dropped without being left out.
    overridden_values = Map.put(untranslated_values, "2", %{"watchers" => target_id})

    {answer, _log} = with_log(fn -> run(raw, server()) end)

    assert answer ==
             {:ok,
              %{
                "status" => "confirmed",
                "overridden_values" => overridden_values,
                "replacement_values" => %{},
                "untranslated_values" => untranslated_values
              }}

    assert EntityOperations.get(Task, task.id).phase == "review"
    assert run(raw, server()) == answer
  end

  test "answers the moves of a dropped old update under their old names, with the left out ones" do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[%{op: :add_attribute, entity_type: Task, name: :score, type: :integer, opts: []}],
       [%{op: :delete_attribute, entity_type: Task, name: :score}]}
    )

    task = create_task(%{phase: "draft", count: 0})
    {entry, _run} = Oplog.last_entry_through(Oplog.last_serial())

    copy =
      entry
      |> Oplog.place()
      |> Cursor.encode(Oplog.sync_tokens_digest(), "0", "0", 0)

    deleted_stamp = stamp_above(task)
    :ok = EntityOperations.delete(Task, task.id, stamp: deleted_stamp)

    write =
      task
      |> update_write(%{"stage" => "review"}, stamp: deleted_stamp)
      |> Map.put("attribute_ops", %{
        "score" => %{"increment" => 2},
        "tally" => %{"increment" => 1}
      })

    raw =
      [write]
      |> envelope()
      |> Map.put("copy", copy)

    {answer, _log} = with_log(fn -> run(raw, server()) end)

    untranslated_values = %{"0" => %{"$attribute_ops" => %{"score" => %{"increment" => 2}}}}

    assert answer ==
             {:ok,
              %{
                "status" => "confirmed",
                "overridden_values" => %{
                  "0" => %{
                    "$attribute_ops" => %{
                      "score" => %{"increment" => 2},
                      "tally" => %{"increment" => 1}
                    },
                    "stage" => "review"
                  }
                },
                "replacement_values" => %{},
                "untranslated_values" => untranslated_values
              }}

    assert EntityOperations.get(Task, task.id) == nil
  end

  test "confirms an old batch whose left out value holds a NUL, and answers a resend" do
    stand_deletes()

    task = create_task()
    raw = envelope([update_write(task, %{"memo" => "a\0b", "stage" => "review"})])

    {answers, _log} = with_log(fn -> for _index <- 1..2, do: run(raw, server()) end)

    # The record can't hold a NUL.
    for {answer, memo} <- Enum.zip(answers, ["a\0b", "a\uFFFDb"]) do
      untranslated_values = %{"0" => %{"memo" => memo}}

      assert answer ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => untranslated_values,
                  "replacement_values" => %{},
                  "untranslated_values" => untranslated_values
                }}
    end

    assert EntityOperations.get(Task, task.id).phase == "review"
  end

  test "confirms an old removal from a deleted to-many whose target holds a NUL, and answers a resend" do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[%{op: :add_relationship, entity_type: Task, name: :watchers, type: [Label], opts: []}],
       [%{op: :delete_relationship, entity_type: Task, name: :watchers}]}
    )

    task = create_task()

    removal = %{
      "op" => "delete_relationship",
      "entity_type" => inspect(Task),
      "entity_id" => task.id,
      "relationship" => "watchers",
      "target_id" => "a\0b"
    }

    raw = envelope([update_write(task, %{"stage" => "review"}), removal])

    # The record can't hold a NUL.
    for target_id <- ["a\0b", "a\uFFFDb"] do
      assert run(raw, server()) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{"1" => %{"watchers" => target_id}},
                  "replacement_values" => %{}
                }}
    end

    assert EntityOperations.get(Task, task.id).phase == "review"
  end

  test "refuses an old write of a deleted type and keeps its writes as they arrived" do
    stand_deletes()

    user = create_user("old-gone@example.com")
    task = create_task()

    create = %{
      "op" => "create",
      "entity_type" => inspect(@old_gone),
      "entity_id" => Entity.generate_id(),
      "new_data" => %{},
      "stamp" => System.os_time(:microsecond)
    }

    raw = envelope([update_write(task, %{"stage" => "review"}), create])

    assert run(raw, server(user.id)) == rejected(1, :deleted_entity_type)
    assert recorded_writes(raw["replica_id"]) == raw["writes"]
    assert EntityOperations.get(Task, task.id).phase == "draft"

    # Answered the same from the record.
    assert run(raw, server(user.id)) == rejected(1, :deleted_entity_type)
  end

  test "answers an old batch with a bad header as a bad request before refusing a deleted type" do
    stand_deletes()

    create = %{
      "op" => "create",
      "entity_type" => inspect(@old_gone),
      "entity_id" => Entity.generate_id(),
      "new_data" => %{},
      "stamp" => System.os_time(:microsecond)
    }

    raw =
      [create]
      |> envelope()
      |> Map.delete("instance_id")

    user = create_user("old-header@example.com")

    assert {:invalid, _message} = run(raw, server(user.id))
    assert Record.find(raw["replica_id"], 1, raw["batch_id"]) == nil
  end

  test "drops an old delete of a deleted type" do
    stand_deletes()

    task = create_task()

    delete = %{
      "op" => "delete",
      "entity_type" => inspect(@old_gone),
      "entity_id" => Entity.generate_id(),
      "stamp" => System.os_time(:microsecond)
    }

    assert run(envelope([delete, update_write(task, %{"stage" => "review"})]), server()) ==
             {:ok,
              %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}}

    assert EntityOperations.get(Task, task.id).phase == "review"
  end

  test "drops an old cancel of a deleted type" do
    stand_deletes()

    task = create_task()

    cancel = %{
      "op" => "cancel",
      "entity_type" => inspect(@old_gone),
      "entity_id" => Entity.generate_id()
    }

    assert run(envelope([cancel, update_write(task, %{"stage" => "review"})]), server()) ==
             {:ok,
              %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}}

    assert EntityOperations.get(Task, task.id).phase == "review"
  end

  defp ticket_call(ticket, tag) do
    [
      %{
        "op" => "update",
        "entity_type" => inspect(@old_ticket),
        "entity_id" => ticket.id,
        "new_data" => %{"memo" => "x"},
        "stamp" => stamp_above(ticket)
      },
      %{
        "op" => "add_relationship",
        "entity_type" => inspect(@old_ticket),
        "entity_id" => ticket.id,
        "relationship" => "tags",
        "stamp" => stamp_above(ticket),
        "target_id" => tag.id,
        "same_call" => true
      }
    ]
  end

  defp create_ticket_and_tag(status) do
    ticket =
      [status: status]
      |> Ticket.new()
      |> DB.create!()

    tag =
      %{label: "plain", token: "t"}
      |> Tag.new()
      |> DB.create!()

    {ticket, tag}
  end

  test "lands the rest of an old call whose leading write was dropped" do
    stand_deletes()

    {ticket, tag} = create_ticket_and_tag("open")

    {result, _log} = with_log(fn -> run(envelope(ticket_call(ticket, tag)), server()) end)

    assert result ==
             {:ok,
              %{
                "status" => "confirmed",
                "overridden_values" => %{"0" => %{"memo" => "x"}},
                "replacement_values" => %{},
                "untranslated_values" => %{"0" => %{"memo" => "x"}}
              }}

    statement =
      ~s|SELECT count(*) FROM "hologram_data"."#{DB.join_table_name(Ticket, :tags)}" | <>
        ~s|WHERE "source_id" = $1 AND "target_id" = $2|

    params = [Codec.encode(ticket.id, :id), Codec.encode(tag.id, :id)]

    assert {:ok, %Postgrex.Result{rows: [[1]]}} = Connection.query(statement, params)
  end

  test "refuses an old call whose leading write was dropped under the place it started at" do
    stand_deletes()

    {ticket, tag} = create_ticket_and_tag("closed")
    task = create_task()

    writes = [update_write(task, %{"stage" => "review"}) | ticket_call(ticket, tag)]

    {result, _log} = with_log(fn -> run(envelope(writes), server()) end)

    assert {:ok, %{"status" => "rejected", "rejection_write_index" => 1}} = result
    assert EntityOperations.get(Task, task.id).phase == "draft"
  end

  test "refuses an old call whose leading write was dropped under the place it started at when the parse refuses the rest" do
    stand_deletes()

    {ticket, tag} = create_ticket_and_tag("open")
    [lead, link] = ticket_call(ticket, tag)
    writes = [update_write(create_task(), %{"stage" => "review"}), lead, %{link | "stamp" => 0}]

    {result, _log} = with_log(fn -> run(envelope(writes), server()) end)

    assert result ==
             rejected(1, {:untranslatable, "write 1: stamp must be a positive integer"})
  end

  # The batch's point has a task `tally` held as text and a ticket `status` held as an enum, and
  # the file after it retypes them to the types they have now.
  defp stand_type_changes do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :update_attribute, entity_type: Task, name: :tally, changes: [type: :string]},
         %{
           op: :update_attribute,
           entity_type: @old_ticket,
           name: :status,
           changes: [type: :enum, values: [:open, :shut]]
         }
       ],
       [
         %{op: :update_attribute, entity_type: Task, name: :count, changes: [type: :integer]},
         %{op: :update_attribute, entity_type: Ticket, name: :status, changes: [type: :string]}
       ]}
    )
  end

  test "lands an old update's number text in an attribute retyped to an integer as the number" do
    stand_type_changes()

    task = create_task()

    assert {:ok, %{"status" => "confirmed"}} =
             run(envelope([update_write(task, %{"tally" => "7"})]), server())

    assert EntityOperations.get(Task, task.id).count == 7
  end

  test "refuses an old update's text no integer reads from, naming the field as the write spelled it" do
    stand_type_changes()

    task = create_task()

    raw =
      envelope([
        update_write(task, %{"stage" => "review"}),
        update_write(task, %{"tally" => "seven"})
      ])

    assert run(raw, server()) == rejected(1, %{tally: [{:cast, :integer}]})
    assert EntityOperations.get(Task, task.id).phase == "draft"
  end

  test "lands an old update's enum value in an attribute retyped to a string as its label" do
    stand_type_changes()

    {ticket, _tag} = create_ticket_and_tag("open")

    write = %{
      "op" => "update",
      "entity_type" => inspect(@old_ticket),
      "entity_id" => ticket.id,
      "new_data" => %{"status" => "shut"},
      "stamp" => stamp_above(ticket)
    }

    assert {:ok, %{"status" => "confirmed"}} = run(envelope([write]), server())
    assert EntityOperations.get(Ticket, ticket.id).status == "shut"
  end

  test "fills an old create's required value added since from the row its reference points at" do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :create_entity_type, entity_type: Channel},
         %{op: :add_attribute, entity_type: Channel, name: :name, type: :string, opts: []},
         %{op: :create_entity_type, entity_type: Topic},
         %{
           op: :add_attribute,
           entity_type: Topic,
           name: :code,
           type: :string,
           opts: [optional: true, unique: true]
         },
         %{
           op: :add_relationship,
           entity_type: Topic,
           name: :channel,
           type: Channel,
           opts: [optional: true, unique: true]
         }
       ],
       [
         %{
           op: :add_attribute,
           entity_type: Topic,
           line: 1,
           name: :summary,
           type: :string,
           opts: [backfill: %Value{term: {:name, [:channel, :name]}}]
         }
       ]}
    )

    channel =
      %{name: "general"}
      |> Channel.new()
      |> DB.create!()

    id = Entity.generate_id()

    write = %{
      "op" => "create",
      "entity_type" => inspect(Topic),
      "entity_id" => id,
      "new_data" => %{"channel_id" => channel.id},
      "stamp" => System.os_time(:microsecond)
    }

    assert {:ok, %{"status" => "confirmed"}} = run(envelope([write]), server())
    assert EntityOperations.get(Topic, id).summary == "general"
  end

  test "merges an old update into a value added since from the value it carries and the one at rest" do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :add_attribute, entity_type: @old_note, name: :first, type: :string, opts: []},
         %{
           op: :add_attribute,
           entity_type: @old_note,
           name: :c,
           type: :string,
           opts: [optional: true]
         }
       ],
       [
         %{
           op: :add_attribute,
           entity_type: Note,
           line: 1,
           name: :title,
           type: :string,
           opts: [
             optional: true,
             backfill: %Value{term: {:concat, [name: [:first], value: " ", name: [:c]]}}
           ]
         },
         %{op: :delete_attribute, entity_type: Note, name: :first}
       ]}
    )

    note =
      %{c: "Lovelace"}
      |> Note.new()
      |> DB.create!()

    write = %{
      "op" => "update",
      "entity_type" => inspect(@old_note),
      "entity_id" => note.id,
      "new_data" => %{"first" => "Ada"},
      "stamp" => stamp_above(note)
    }

    assert {:ok, answer} = run(envelope([write]), server())
    assert answer["status"] == "confirmed"
    refute Map.has_key?(answer, "untranslated_values")
    assert EntityOperations.get(Note, note.id).title == "Ada Lovelace"
  end

  # A backfill reading a system field the update doesn't carry.
  @doc false
  @spec dated(String.t(), DateTime.t()) :: String.t()
  def dated(first, created_at), do: "#{first} #{Date.to_iso8601(DateTime.to_date(created_at))}"

  test "merges an old update into a value added since from a system field at rest" do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[%{op: :add_attribute, entity_type: @old_note, name: :first, type: :string, opts: []}],
       [
         %{
           op: :add_attribute,
           entity_type: Note,
           line: 1,
           name: :title,
           type: :string,
           opts: [
             optional: true,
             backfill: %Value{term: {:function, __MODULE__, :dated, [:first, :created_at]}}
           ]
         },
         %{op: :delete_attribute, entity_type: Note, name: :first}
       ]}
    )

    note =
      %{}
      |> Note.new()
      |> DB.create!()

    write = %{
      "op" => "update",
      "entity_type" => inspect(@old_note),
      "entity_id" => note.id,
      "new_data" => %{"first" => "Ada"},
      "stamp" => stamp_above(note)
    }

    assert {:ok, %{"status" => "confirmed"}} = run(envelope([write]), server())

    assert EntityOperations.get(Note, note.id).title ==
             dated("Ada", EntityOperations.get(Note, note.id).created_at)
  end

  test "leaves an old create whose fill reads through a malformed reference for the parse" do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :create_entity_type, entity_type: Channel},
         %{op: :add_attribute, entity_type: Channel, name: :name, type: :string, opts: []},
         %{op: :create_entity_type, entity_type: Topic},
         %{
           op: :add_relationship,
           entity_type: Topic,
           name: :channel,
           type: Channel,
           opts: [optional: true, unique: true]
         }
       ],
       [
         %{
           op: :add_attribute,
           entity_type: Topic,
           name: :code,
           type: :string,
           opts: [optional: true, unique: true]
         },
         %{
           op: :add_attribute,
           entity_type: Topic,
           line: 1,
           name: :summary,
           type: :string,
           opts: [backfill: %Value{term: {:name, [:channel, :name]}}]
         }
       ]}
    )

    write = %{
      "op" => "create",
      "entity_type" => inspect(Topic),
      "entity_id" => Entity.generate_id(),
      "new_data" => %{"channel_id" => "x-y"},
      "stamp" => System.os_time(:microsecond)
    }

    assert {:ok, %{"status" => "rejected", "rejection_write_index" => 0}} =
             run(envelope([write]), server())
  end

  # The batch's point has a note's `channel` to-one, and the file after it fills the note's `title`
  # by the given term and deletes the to-one, between the given ops.
  defp stand_title_fill(term, ops \\ [before: [], after: []]) do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :create_entity_type, entity_type: Channel},
         %{op: :add_attribute, entity_type: Channel, name: :name, type: :string, opts: []},
         %{op: :create_entity_type, entity_type: Topic},
         %{op: :add_attribute, entity_type: Topic, name: :summary, type: :string, opts: []},
         %{op: :add_attribute, entity_type: @old_note, name: :first, type: :string, opts: []},
         %{op: :add_attribute, entity_type: @old_note, name: :c, type: :integer, opts: []},
         %{
           op: :add_relationship,
           entity_type: @old_note,
           name: :channel,
           type: Channel,
           opts: [optional: true]
         }
       ],
       Enum.concat([
         ops[:before],
         [
           %{
             op: :add_attribute,
             entity_type: Note,
             line: 1,
             name: :title,
             type: :string,
             opts: [optional: true, backfill: %Value{term: term}]
           }
         ],
         ops[:after],
         [
           %{op: :delete_relationship, entity_type: Note, name: :channel},
           %{op: :delete_attribute, entity_type: Note, name: :first}
         ]
       ])}
    )
  end

  defp create_channel(name) do
    %{name: name}
    |> Channel.new()
    |> DB.create!()
  end

  defp create_note(values) do
    values
    |> Note.new()
    |> DB.create!()
  end

  defp old_note_create(new_data, id \\ Entity.generate_id()) do
    %{
      "op" => "create",
      "entity_type" => inspect(@old_note),
      "entity_id" => id,
      "new_data" => new_data,
      "stamp" => System.os_time(:microsecond)
    }
  end

  defp old_note_update(note, new_data) do
    %{
      "op" => "update",
      "entity_type" => inspect(@old_note),
      "entity_id" => note.id,
      "new_data" => new_data,
      "stamp" => stamp_above(note)
    }
  end

  test "fills an old create from the row a reference deleted since pointed at" do
    stand_title_fill({:name, [:channel, :name]})

    write = old_note_create(%{"channel_id" => create_channel("general").id})

    assert {:ok, %{"status" => "confirmed"} = answer} = run(envelope([write]), server())
    refute Map.has_key?(answer, "untranslated_values")
    assert EntityOperations.get(Note, write["entity_id"]).title == "general"
  end

  test "fills an old update from the row a reference deleted since, which it carries, pointed at" do
    stand_title_fill({:name, [:channel, :name]})

    note = create_note(%{title: "old"})
    write = old_note_update(note, %{"channel_id" => create_channel("general").id})

    assert {:ok, %{"status" => "confirmed"} = answer} = run(envelope([write]), server())
    refute Map.has_key?(answer, "untranslated_values")
    assert EntityOperations.get(Note, note.id).title == "general"
  end

  test "leaves out what an old update's fill reads beside a reference deleted since it doesn't carry" do
    stand_title_fill({:concat, [name: [:first], name: [:channel, :name]]})

    note = create_note(%{title: "old"})
    write = old_note_update(note, %{"first" => "Ada"})

    capture_log(fn ->
      assert {:ok, %{"status" => "confirmed"} = answer} = run(envelope([write]), server())
      assert answer["untranslated_values"] == %{"0" => %{"first" => "Ada"}}
    end)

    assert EntityOperations.get(Note, note.id).title == "old"
  end

  test "lands an old create without an optional value whose source isn't at rest" do
    stand_title_fill({:coalesce, [name: [:channel, :name], value: "none"]})

    channel_id = Entity.generate_id()
    write = old_note_create(%{"channel_id" => channel_id, "first" => "Ada"})

    capture_log(fn ->
      assert {:ok, %{"status" => "confirmed"} = answer} = run(envelope([write]), server())

      assert answer["untranslated_values"] == %{
               "0" => %{"channel_id" => channel_id, "first" => "Ada"}
             }
    end)

    assert EntityOperations.get(Note, write["entity_id"]).title == nil
  end

  test "fills an old create from the type its reference pointed at, retargeted since" do
    stand_title_fill({:name, [:channel, :name]},
      before: [],
      after: [
        %{op: :update_relationship, entity_type: Note, name: :channel, changes: [type: Topic]}
      ]
    )

    write = old_note_create(%{"channel_id" => create_channel("general").id})

    assert {:ok, %{"status" => "confirmed"}} = run(envelope([write]), server())
    assert EntityOperations.get(Note, write["entity_id"]).title == "general"
  end

  test "fills an old create from the type its reference points at after a retarget before the fill" do
    stand_title_fill({:name, [:channel, :summary]},
      before: [
        %{op: :update_relationship, entity_type: Note, name: :channel, changes: [type: Topic]}
      ],
      after: []
    )

    topic =
      %{summary: "news"}
      |> Topic.new()
      |> DB.create!()

    write = old_note_create(%{"channel_id" => topic.id})

    assert {:ok, %{"status" => "confirmed"}} = run(envelope([write]), server())
    assert EntityOperations.get(Note, write["entity_id"]).title == "news"
  end

  # The batch's point has a topic without the `summary` the file after it fills from the name of the
  # topic's channel, a channel's `spare` it deletes, and a channel's `total` it makes required,
  # filled with the number of topics pointing at the channel.
  defp stand_topic_fill(source \\ :name) do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :create_entity_type, entity_type: Channel},
         %{op: :add_attribute, entity_type: Channel, name: :name, type: :string, opts: []},
         %{op: :add_attribute, entity_type: Channel, name: :spare, type: :string, opts: []},
         %{
           op: :add_attribute,
           entity_type: Channel,
           name: :total,
           type: :integer,
           opts: [optional: true]
         },
         %{op: :create_entity_type, entity_type: Topic},
         %{
           op: :add_relationship,
           entity_type: Topic,
           name: :channel,
           type: Channel,
           opts: [optional: true]
         }
       ],
       [
         %{
           op: :add_attribute,
           entity_type: Topic,
           line: 1,
           name: :summary,
           type: :string,
           opts: [backfill: %Value{term: {:name, [:channel, source]}}]
         },
         %{
           op: :update_attribute,
           entity_type: Channel,
           line: 1,
           name: :total,
           changes: [
             optional: false,
             backfill: %Value{term: {:count, {:referencing, Topic, :channel}}}
           ]
         },
         %{op: :delete_attribute, entity_type: Channel, name: :spare}
       ]}
    )
  end

  defp create_topic(values) do
    values
    |> Map.put(:summary, "stored")
    |> Topic.new()
    |> DB.create!()
  end

  # A topic no one may read.
  defp create_hidden_topic do
    %{summary: "hidden"}
    |> Topic.new()
    |> DB.create!()
  end

  defp typed_write(op, entity_type, id, new_data, opts \\ []) do
    %{
      "op" => op,
      "entity_type" => inspect(entity_type),
      "entity_id" => id,
      "new_data" => new_data,
      "base_revisions" => Keyword.get(opts, :base_revisions, %{}),
      "stamp" => Keyword.get_lazy(opts, :stamp, fn -> System.os_time(:microsecond) end)
    }
  end

  defp channel_update(channel, new_data) do
    typed_write("update", Channel, channel.id, new_data, stamp: stamp_above(channel))
  end

  test "refuses an old create whose fill reads a field gone since of a row at rest, not of the batch" do
    stand_topic_fill(:spare)

    stored = create_channel("general")
    channel_id = Entity.generate_id()

    create_topic = fn id ->
      typed_write("create", Topic, Entity.generate_id(), %{"channel_id" => id})
    end

    assert translated([create_topic.(stored.id)]) == {:rejected, 0, :backfill_failed}

    assert {:ok, [created, _channel], _untranslated_values} =
             translated([
               create_topic.(channel_id),
               typed_write("create", Channel, channel_id, %{"spare" => "kept"})
             ])

    assert created["new_data"]["summary"] == "kept"

    assert {:ok, [changed], _untranslated_values} =
             translated([
               create_topic.(stored.id),
               typed_write("update", Channel, stored.id, %{"spare" => "set"},
                 stamp: stamp_above(stored)
               )
             ])

    assert changed["new_data"]["summary"] == "set"
  end

  test "fills an old create from a row at rest the batch changes, where the change wins its merge" do
    stand_topic_fill()

    channel = create_channel("general")
    revision = channel.__meta__.revisions.name

    topic = typed_write("create", Topic, Entity.generate_id(), %{"channel_id" => channel.id})

    rename = fn name, opts ->
      typed_write("update", Channel, channel.id, %{"name" => name}, opts)
    end

    summary = fn writes ->
      {:ok, [created | _updates], _untranslated_values} = translated([topic | writes])

      created["new_data"]["summary"]
    end

    newer = [stamp: revision + 1]
    older = [stamp: revision - 1]

    assert summary.([rename.("new", newer)]) == "new"
    assert summary.([rename.("new", older)]) == "general"
    assert summary.([rename.("new", [{:base_revisions, %{"name" => revision}} | older])]) == "new"

    # The first update leaves the revision its stamp, which the second's isn't above.
    assert summary.([rename.("new", newer), rename.("last", newer)]) == "new"
    assert summary.([rename.("new", newer), rename.("last", stamp: revision + 2)]) == "last"
  end

  test "fills an old create from a field gone since once the batch sets it after moving it" do
    stand_topic_fill(:spare)

    channel = create_channel("general")

    writes = [
      typed_write("create", Topic, Entity.generate_id(), %{"channel_id" => channel.id}),
      channel
      |> channel_update(%{})
      |> Map.put("attribute_ops", %{"spare" => %{"increment" => 1}})
    ]

    assert translated(writes) == {:rejected, 0, :backfill_failed}

    set = %{
      channel_update(channel, %{"spare" => "set"})
      | "stamp" => stamp_above(channel) + 1_000
    }

    assert {:ok, [created], _untranslated_values} = translated(Enum.concat(writes, [set]))
    assert created["new_data"]["summary"] == "set"
  end

  test "fills an old create from the row a batch moves a row at rest to point at" do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :create_entity_type, entity_type: Channel},
         %{op: :add_attribute, entity_type: Channel, name: :name, type: :string, opts: []},
         %{op: :create_entity_type, entity_type: Topic},
         %{
           op: :add_relationship,
           entity_type: Topic,
           name: :channel,
           type: Channel,
           opts: [optional: true]
         },
         %{
           op: :add_relationship,
           entity_type: @old_note,
           name: :topic,
           type: Topic,
           opts: [optional: true]
         }
       ],
       [
         %{
           op: :add_attribute,
           entity_type: Note,
           line: 1,
           name: :title,
           type: :string,
           opts: [optional: true, backfill: %Value{term: {:name, [:topic, :channel, :name]}}]
         },
         %{op: :delete_relationship, entity_type: Note, name: :topic}
       ]}
    )

    [general, other] = [create_channel("general"), create_channel("other")]
    topic = create_topic(%{channel_id: general.id})
    note = old_note_create(%{"topic_id" => topic.id})

    title = fn writes ->
      assert {:ok, [filled | _writes], _untranslated_values} = translated([note | writes])

      filled["new_data"]["title"]
    end

    move =
      typed_write("update", Topic, topic.id, %{"channel_id" => other.id},
        stamp: stamp_above(topic)
      )

    assert title.([]) == "general"
    assert title.([channel_update(general, %{"name" => "renamed"})]) == "renamed"
    assert title.([move]) == "other"
    assert title.([channel_update(other, %{"name" => "renamed"}), move]) == "renamed"
  end

  test "leaves an old create whose fill reads a change with a malformed stamp for the parse" do
    stand_topic_fill()

    channel = create_channel("general")

    writes = [
      typed_write("create", Topic, Entity.generate_id(), %{"channel_id" => channel.id}),
      typed_write("update", Channel, channel.id, %{"name" => "new"}, stamp: "now")
    ]

    assert {:ok, [created, _update], _untranslated_values} = translated(writes)
    refute Map.has_key?(created["new_data"], "summary")
  end

  test "fills an old create the batch deletes from a row at rest it changes, then deletes" do
    stand_topic_fill()

    channel = create_channel("general")
    topic_id = Entity.generate_id()

    delete = fn type, id ->
      %{
        "op" => "delete",
        "entity_type" => inspect(type),
        "entity_id" => id,
        "stamp" => stamp_above(channel)
      }
    end

    writes = [
      typed_write("create", Topic, topic_id, %{"channel_id" => channel.id}),
      channel_update(channel, %{"name" => "renamed"}),
      delete.(Channel, channel.id),
      delete.(Topic, topic_id)
    ]

    assert {:ok, [created | _writes], _untranslated_values} = translated(writes)
    assert created["new_data"]["summary"] == "renamed"
  end

  test "fills an old create from no row at rest the batch deletes" do
    stand_topic_fill()

    channel = create_channel("general")

    writes = [
      typed_write("create", Topic, Entity.generate_id(), %{"channel_id" => channel.id}),
      %{
        "op" => "delete",
        "entity_type" => inspect(Channel),
        "entity_id" => channel.id,
        "stamp" => stamp_above(channel)
      }
    ]

    assert translated(writes) == {:rejected, 0, :backfill_failed}
  end

  test "counts the rows pointing at a row at rest once an old batch moved them" do
    stand_topic_fill()

    [channel, other] = [create_channel("general"), create_channel("other")]
    topic = create_topic(%{channel_id: channel.id})
    moved = create_topic(%{channel_id: other.id})

    count = fn writes ->
      update =
        typed_write("update", Channel, channel.id, %{"total" => nil}, stamp: stamp_above(channel))

      {:ok, [filled | _writes], _untranslated_values} = translated([update | writes])

      filled["new_data"]["total"]
    end

    point = fn row, id ->
      typed_write("update", Topic, row.id, %{"channel_id" => id}, stamp: stamp_above(row))
    end

    created = typed_write("create", Topic, Entity.generate_id(), %{"channel_id" => channel.id})

    assert count.([]) == 1
    assert count.([created]) == 2
    assert count.([point.(topic, nil)]) == 0
    assert count.([point.(moved, channel.id)]) == 2
    assert count.([point.(topic, other.id), point.(moved, channel.id), created]) == 2

    lost = %{point.(topic, nil) | "stamp" => 1}
    assert count.([lost]) == 1
  end

  test "counts the links of a row at rest as an old batch leaves them" do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{
           op: :add_attribute,
           entity_type: Task,
           name: :size,
           type: :integer,
           opts: [optional: true]
         }
       ],
       [
         %{
           op: :update_attribute,
           entity_type: Task,
           line: 1,
           name: :size,
           changes: [
             optional: false,
             backfill: %Value{term: {:count, {:relationship, [:labels]}}}
           ]
         }
       ]}
    )

    [first, second, third] =
      for _index <- 1..3 do
        %{}
        |> Label.new()
        |> DB.create!()
      end

    task = create_task()
    EntityOperations.add_relationship(Task, task.id, :labels, first.id)
    EntityOperations.add_relationship(Task, task.id, :labels, second.id)

    edge = fn op, label ->
      %{
        "op" => op,
        "entity_type" => inspect(Task),
        "entity_id" => task.id,
        "relationship" => "tags",
        "stamp" => System.os_time(:microsecond),
        "target_id" => label.id
      }
    end

    count = fn writes ->
      {:ok, [filled | _writes], _untranslated_values} =
        translated([update_write(task, %{"size" => nil}) | writes])

      filled["new_data"]["size"]
    end

    added = edge.("add_relationship", third)
    removed = edge.("delete_relationship", first)

    assert count.([]) == 2
    assert count.([added]) == 3
    assert count.([added, removed]) == 2
    assert count.([edge.("add_relationship", first)]) == 2
    assert count.([added, delete_write(Label, second)]) == 2
  end

  test "lands an old create filled from a row its batch creates" do
    stand_title_fill({:name, [:channel, :summary]},
      before: [
        %{op: :update_relationship, entity_type: Note, name: :channel, changes: [type: Topic]}
      ],
      after: []
    )

    topic_id = Entity.generate_id()
    topic = typed_write("create", Topic, topic_id, %{"summary" => "news"})
    note = old_note_create(%{"channel_id" => topic_id})

    assert {:ok, %{"status" => "confirmed"}} =
             run(envelope([Map.delete(topic, "base_revisions"), note]), server())

    assert EntityOperations.get(Note, note["entity_id"]).title == "news"
  end

  # The batch's point has a note's `user`, `room` and `topics` the file after it deletes, once the
  # given ops are done and its given fields are filled. A user's `secret` and a topic's `code` are made
  # server-only last, the user's under another name.
  defp stand_linked_fills(fills, ops \\ []) do
    Lens.reset_cache()

    to_one = fn name, type ->
      %{
        op: :add_relationship,
        entity_type: @old_note,
        name: name,
        type: type,
        opts: [optional: true]
      }
    end

    filled =
      for {name, type, term, opts} <- fills do
        %{
          op: :add_attribute,
          entity_type: Note,
          line: 1,
          name: name,
          type: type,
          opts: [{:backfill, %Value{term: term}} | opts]
        }
      end

    deleted =
      for name <- [:user, :room, :topics] do
        %{op: :delete_relationship, entity_type: Note, name: name}
      end

    hidden = [
      %{op: :rename_attribute, entity_type: Module14, from: :secret, to: :password_hash},
      %{
        op: :update_attribute,
        entity_type: Module14,
        name: :password_hash,
        changes: [server_only: true]
      },
      %{op: :update_attribute, entity_type: Topic, name: :code, changes: [server_only: true]}
    ]

    optional = fn type, name ->
      %{op: :add_attribute, entity_type: type, name: name, type: :string, opts: [optional: true]}
    end

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :create_entity_type, entity_type: Module14},
         %{op: :add_attribute, entity_type: Module14, name: :email, type: :string, opts: []},
         optional.(Module14, :secret),
         optional.(Module14, :copy),
         optional.(Module14, :label),
         %{op: :create_entity_type, entity_type: Room},
         %{
           op: :add_relationship,
           entity_type: Room,
           name: :owner,
           type: Module14,
           opts: [optional: true]
         },
         %{op: :create_entity_type, entity_type: Topic},
         %{op: :add_attribute, entity_type: Topic, name: :summary, type: :string, opts: []},
         to_one.(:user, Module14),
         to_one.(:room, Room),
         optional.(Topic, :code),
         %{op: :add_relationship, entity_type: @old_note, name: :topics, type: [Topic], opts: []}
       ], Enum.concat([ops, filled, deleted, hidden])}
    )
  end

  test "fills an optional value of an old create only from a row its sender may read" do
    stand_linked_fills([
      {:title, :string, {:coalesce, [name: [:user, :email], value: "none"]}, [optional: true]}
    ])

    [user, other] = [create_user("read@example.com"), create_user("other@example.com")]
    write = old_note_create(%{"user_id" => user.id})
    untranslated_values = %{"0" => %{"user_id" => user.id}}

    assert {:ok, [filled], %{}} = translated([write], user.id)
    assert filled["new_data"] == %{"title" => "read@example.com"}

    # Another user, and a signed-out visitor.
    for actor_id <- [other.id, nil] do
      assert {:ok, [bare], ^untranslated_values} = translated([write], actor_id)
      assert bare["new_data"] == %{}
    end

    # A row that is nowhere gives the same outcome.
    missing_id = Entity.generate_id()
    missing = old_note_create(%{"user_id" => missing_id})

    assert {:ok, [bare], %{"0" => %{"user_id" => ^missing_id}}} = translated([missing], user.id)
    assert bare["new_data"] == %{}
  end

  test "refuses an old create whose required value is filled from a row its sender may not read" do
    stand_linked_fills([{:title, :string, {:name, [:user, :email]}, []}])

    [user, other] = [create_user("read@example.com"), create_user("other@example.com")]
    write = old_note_create(%{"user_id" => user.id})

    assert {:ok, [%{"new_data" => %{"title" => "read@example.com"}}], %{}} =
             translated([write], user.id)

    assert translated([write], other.id) == {:rejected, 0, :backfill_failed}
    assert translated([write]) == {:rejected, 0, :backfill_failed}
  end

  test "lands an old create with nothing of a row its sender forged a reference deleted since to" do
    stand_linked_fills([{:title, :string, {:name, [:user, :email]}, [optional: true]}])

    [user, sender] = [create_user("read@example.com"), create_user("sender@example.com")]

    for session <- [server(sender.id), server()] do
      write = old_note_create(%{"user_id" => user.id})

      capture_log(fn ->
        assert {:ok, %{"status" => "confirmed"} = answer} = run(envelope([write]), session)
        assert answer["untranslated_values"] == %{"0" => %{"user_id" => user.id}}
      end)

      assert EntityOperations.get(Note, write["entity_id"]).title == nil
    end

    own = old_note_create(%{"user_id" => sender.id})

    assert {:ok, %{"status" => "confirmed"}} = run(envelope([own]), server(sender.id))
    assert EntityOperations.get(Note, own["entity_id"]).title == "sender@example.com"
  end

  test "fills an old create through no second hop its sender may not read" do
    stand_linked_fills([{:title, :string, {:name, [:room, :owner, :email]}, [optional: true]}])

    [owner, other] = [create_user("owner@example.com"), create_user("other@example.com")]

    room =
      %{owner_id: owner.id}
      |> Room.new()
      |> DB.create!()

    write = old_note_create(%{"room_id" => room.id})

    assert {:ok, [%{"new_data" => %{"title" => "owner@example.com"}}], %{}} =
             translated([write], owner.id)

    assert {:ok, [bare], _untranslated_values} = translated([write], other.id)
    assert bare["new_data"] == %{}
  end

  test "fills an old update from no row its sender may not read" do
    stand_linked_fills([{:title, :string, {:name, [:user, :email]}, [optional: true]}])

    [user, other] = [create_user("read@example.com"), create_user("other@example.com")]
    write = old_note_update(create_note(%{title: "old"}), %{"user_id" => user.id})

    assert {:ok, [%{"new_data" => %{"title" => "read@example.com"}}], %{}} =
             translated([write], user.id)

    untranslated_values = %{"0" => %{"user_id" => user.id}}

    assert translated([write], other.id) == {:ok, [], untranslated_values}
  end

  test "reads no to-many target an old create's sender may not read" do
    stand_linked_fills([
      {:total, :integer, {:count, {:relationship, [:topics]}}, [optional: true]},
      {:title, :string, {:most_common, {:relationship, [:topics]}, :summary}, [optional: true]}
    ])

    news = create_topic(%{})
    [hidden, other_hidden] = [create_hidden_topic(), create_hidden_topic()]

    note_id = Entity.generate_id()

    filled = fn ids ->
      edges =
        for id <- ids do
          %{
            "op" => "add_relationship",
            "entity_type" => inspect(@old_note),
            "entity_id" => note_id,
            "relationship" => "topics",
            "stamp" => System.os_time(:microsecond),
            "target_id" => id
          }
        end

      assert {:ok, [created], _untranslated_values} =
               translated([old_note_create(%{}, note_id) | edges])

      created["new_data"]
    end

    assert filled.([news.id]) == %{"total" => 1, "title" => "stored"}

    assert filled.([news.id, hidden.id, other_hidden.id]) ==
             %{"total" => 1, "title" => "stored"}

    # A row that is nowhere counts as little.
    assert filled.([hidden.id])["total"] == 0
    assert filled.([Entity.generate_id()])["total"] == 0
  end

  test "counts no row pointing at a row at rest an old update's sender may not read" do
    stand_topic_fill()

    channel = create_channel("general")
    topic = create_topic(%{channel_id: channel.id})

    total = fn ->
      {:ok, [filled], _untranslated_values} =
        translated([channel_update(channel, %{"total" => nil})])

      filled["new_data"]["total"]
    end

    assert total.() == 1

    DB.update!(Topic, topic.id, %{summary: "hidden"})

    assert total.() == 0
  end

  test "reads no linked row at rest an old update's sender may not read" do
    Lens.reset_cache()

    optional = fn name, type ->
      %{op: :add_attribute, entity_type: Stop, name: name, type: type, opts: [optional: true]}
    end

    fill = fn name, term ->
      %{
        op: :update_attribute,
        entity_type: Stop,
        line: 1,
        name: name,
        changes: [optional: false, backfill: %Value{term: term}]
      }
    end

    helpers = {:relationship, [:helpers]}

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :create_entity_type, entity_type: Module14},
         %{op: :add_attribute, entity_type: Module14, name: :email, type: :string, opts: []},
         %{op: :create_entity_type, entity_type: Stop},
         %{op: :add_relationship, entity_type: Stop, name: :helpers, type: [Module14], opts: []},
         optional.(:label, :string),
         optional.(:size, :integer)
       ],
       [
         fill.(:label, {:most_common, helpers, :email}),
         fill.(:size, {:count, helpers})
       ]}
    )

    user = create_user("read@example.com")

    # Two of them, so theirs would be the most common email.
    hidden = for _index <- 1..2, do: create_user("hidden@example.com")

    stop =
      %{}
      |> Stop.new()
      |> DB.create!()

    for helper <- [user | hidden] do
      EntityOperations.add_relationship(Stop, stop.id, :helpers, helper.id)
    end

    write =
      typed_write("update", Stop, stop.id, %{"label" => nil, "size" => nil},
        stamp: stamp_above(stop)
      )

    assert {:ok, [filled], %{}} = translated([write], user.id)
    assert filled["new_data"] == %{"label" => "read@example.com", "size" => 1}
  end

  # The batch's point has notes linked to a type the file after it deletes, once it filled the nils of
  # their `size` with the count of those links.
  defp stand_gone_links do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :create_entity_type, entity_type: @old_gone},
         %{
           op: :add_attribute,
           entity_type: @old_note,
           name: :size,
           type: :integer,
           opts: [optional: true]
         },
         %{
           op: :add_relationship,
           entity_type: @old_note,
           name: :links,
           type: [@old_gone],
           opts: []
         }
       ],
       [
         %{
           op: :update_attribute,
           entity_type: Note,
           line: 1,
           name: :size,
           changes: [
             optional: false,
             backfill: %Value{term: {:count, {:relationship, [:links]}}}
           ]
         },
         %{op: :delete_relationship, entity_type: Note, name: :links},
         %{op: :delete_entity_type, entity_type: @old_gone}
       ]}
    )
  end

  # Nothing tells how many there were, so the nil stays instead of becoming a zero.
  test "counts no links at rest to rows of a deleted type for an old update" do
    stand_gone_links()

    write = old_note_update(create_note(%{title: "a"}), %{"size" => nil})

    assert {:ok, [%{"new_data" => %{"size" => nil}}], %{}} = translated([write])
  end

  test "counts no links an old batch makes to rows at rest of a deleted type" do
    stand_gone_links()

    note = old_note_create(%{"size" => nil})

    link = %{
      "op" => "add_relationship",
      "entity_type" => inspect(@old_note),
      "entity_id" => note["entity_id"],
      "relationship" => "links",
      "stamp" => System.os_time(:microsecond),
      "target_id" => Entity.generate_id()
    }

    assert {:ok, [%{"new_data" => %{"size" => 0}}], %{}} = translated([note])

    # A count without the row would be wrong, and the size is required.
    assert translated([note, link]) == {:rejected, 0, :backfill_failed}
  end

  # The batch's point has a note's `source` pointing at the given type, and the file after it fills the
  # note's `flag` from the given boolean of the row there and deletes the reference.
  defp stand_flag_fill(old_type, name, added) do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{
           op: :add_relationship,
           entity_type: @old_note,
           name: :source,
           type: old_type,
           opts: [optional: true]
         }
         | added
       ],
       [
         %{
           op: :add_attribute,
           entity_type: Note,
           line: 1,
           name: :flag,
           type: :boolean,
           opts: [optional: true, backfill: %Value{term: {:name, [:source, name]}}]
         },
         %{op: :delete_relationship, entity_type: Note, name: :source}
       ]}
    )
  end

  # The flag an old create pointing at the given row lands with, sent by the given user.
  defp landed_flag(source, user_id) do
    write = old_note_create(%{"source_id" => source.id})

    capture_log(fn ->
      assert {:ok, %{"status" => "confirmed"}} = run(envelope([write]), server(user_id))
    end)

    EntityOperations.get(Note, write["entity_id"]).flag
  end

  test "fills an old create from a row only a role lets its sender read" do
    stand_flag_fill(@old_shared, :public, [])

    [member, other] = [create_user("member@example.com"), create_user("other@example.com")]
    shared = DB.create!(Shared.new())

    Auth.grant_role(member, :member, shared)

    assert landed_flag(shared, member.id) == false
    assert landed_flag(shared, other.id) == nil
  end

  test "fills an old create from a row only a related row lets its sender read" do
    stand_flag_fill(Bin, :visible, [
      %{op: :create_entity_type, entity_type: Bin},
      %{op: :add_attribute, entity_type: Bin, name: :visible, type: :boolean, opts: []}
    ])

    [member, other] = [create_user("member@example.com"), create_user("other@example.com")]
    workshop = DB.create!(Workshop.new())

    bin =
      %{workshop_id: workshop.id}
      |> Bin.new()
      |> DB.create!()

    Auth.grant_role(member, :member, workshop)

    assert landed_flag(bin, member.id) == false
    assert landed_flag(bin, other.id) == nil
  end

  # An app's own serial id, which no user entity can have, so it reads as a signed-out visitor.
  test "fills an old create of a sender with an integer user id only from a row anyone may read" do
    stand_flag_fill(Notice, :public, [
      %{op: :create_entity_type, entity_type: Notice},
      %{op: :add_attribute, entity_type: Notice, name: :public, type: :boolean, opts: []}
    ])

    user = create_user("read@example.com")

    [public, members_only] =
      for public? <- [true, false] do
        %{public: public?}
        |> Notice.new()
        |> DB.create!()
      end

    assert landed_flag(public, 7) == true
    assert landed_flag(members_only, 7) == nil
    assert landed_flag(members_only, user.id) == false
  end

  test "judges a row at rest an old batch changes as it stands there, and one it creates not at all" do
    stand_title_fill({:name, [:channel, :summary]},
      before: [
        %{op: :update_relationship, entity_type: Note, name: :channel, changes: [type: Topic]}
      ],
      after: []
    )

    title = fn id, writes ->
      assert {:ok, [filled | _writes], _untranslated_values} =
               translated([old_note_create(%{"channel_id" => id}) | writes])

      filled["new_data"]["title"]
    end

    change = fn topic, summary ->
      typed_write("update", Topic, topic.id, %{"summary" => summary}, stamp: stamp_above(topic))
    end

    readable = create_topic(%{})
    hidden = create_hidden_topic()

    assert title.(readable.id, [change.(readable, "hidden")]) == "hidden"
    assert title.(hidden.id, [change.(hidden, "shown")]) == nil

    id = Entity.generate_id()
    created = typed_write("create", Topic, id, %{"summary" => "hidden"})

    assert title.(id, [created]) == "hidden"
  end

  test "fills an old update from its own row whether its sender may read it or not" do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :create_entity_type, entity_type: Topic},
         %{op: :add_attribute, entity_type: Topic, name: :summary, type: :string, opts: []},
         %{
           op: :add_attribute,
           entity_type: Topic,
           name: :code,
           type: :string,
           opts: [optional: true]
         }
       ],
       [
         %{
           op: :update_attribute,
           entity_type: Topic,
           line: 1,
           name: :code,
           changes: [optional: false, backfill: %Value{term: {:name, [:summary]}}]
         }
       ]}
    )

    hidden = create_hidden_topic()
    write = typed_write("update", Topic, hidden.id, %{"code" => nil}, stamp: stamp_above(hidden))

    assert {:ok, [%{"new_data" => %{"code" => "hidden"}}], %{}} = translated([write])
  end

  defp create_secret_user do
    %{email: "secret@example.com", password_hash: "hash"}
    |> Module14.new()
    |> DB.create!()
  end

  test "fills an old create from no field of another row that is server-only now" do
    stand_linked_fills([
      {:a, :string, {:name, [:user, :secret]}, [optional: true]},
      {:b, :string, {:coalesce, [name: [:user, :secret], value: "none"]}, [optional: true]},
      {:c, :string, {:name, [:room, :owner, :secret]}, [optional: true]},
      {:d, :string, {:most_common, {:relationship, [:topics]}, :code}, [optional: true]},
      {:title, :string, {:name, [:user, :email]}, [optional: true]}
    ])

    user = create_secret_user()
    topic = create_topic(%{code: "hash"})

    room =
      %{owner_id: user.id}
      |> Room.new()
      |> DB.create!()

    write = old_note_create(%{"user_id" => user.id, "room_id" => room.id})

    link = %{
      "op" => "add_relationship",
      "entity_type" => inspect(@old_note),
      "entity_id" => write["entity_id"],
      "relationship" => "topics",
      "stamp" => System.os_time(:microsecond),
      "target_id" => topic.id
    }

    assert {:ok, [filled], _untranslated_values} = translated([write, link], user.id)
    assert filled["new_data"] == %{"title" => "secret@example.com"}
  end

  test "fills an old create through no server-only field of its own from one of another row" do
    stand_linked_fills([
      {:hidden, :string, {:name, [:user, :secret]}, [optional: true, server_only: true]},
      {:title, :string, {:name, [:hidden]}, [optional: true]},
      {:a, :string, {:coalesce, [name: [:hidden], value: "none"]}, [optional: true]}
    ])

    user = create_secret_user()
    write = old_note_create(%{"user_id" => user.id})

    assert {:ok, [bare], %{"0" => _user_id}} = translated([write], user.id)
    assert bare["new_data"] == %{}
  end

  test "refuses an old create whose required value is filled from a server-only field of another row" do
    stand_linked_fills([{:title, :string, {:name, [:user, :secret]}, []}])

    user = create_secret_user()
    write = old_note_create(%{"user_id" => user.id})

    assert translated([write], user.id) == {:rejected, 0, :backfill_failed}
  end

  test "fills an old create from a server-only field of another row as its sender set it" do
    stand_linked_fills([{:title, :string, {:name, [:user, :secret]}, [optional: true]}])

    user = create_secret_user()

    title = fn new_data, stamp ->
      update = typed_write("update", Module14, user.id, new_data, stamp: stamp)
      create = old_note_create(%{"user_id" => user.id})

      assert {:ok, [created | _writes], _untranslated_values} =
               translated([create, update], user.id)

      created["new_data"]["title"]
    end

    above = stamp_above(user)

    assert title.(%{"secret" => "sent"}, above) == "sent"
    assert title.(%{"email" => "sent@example.com"}, above) == nil

    # One that would lose its merge is read too, so that nothing tells when the field last changed.
    assert title.(%{"secret" => "sent"}, 1) == "sent"

    id = Entity.generate_id()
    created = typed_write("create", Module14, id, %{"secret" => "sent"})
    create = old_note_create(%{"user_id" => id})

    assert {:ok, [filled | _writes], _untranslated_values} = translated([create, created])
    assert filled["new_data"] == %{"title" => "sent"}
  end

  # The batch's point has a note's `account`, whose `balance` isn't server-only yet, and the file after it
  # fills the note's `size` from that.
  defp stand_balance_fill do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :create_entity_type, entity_type: Module21},
         %{op: :add_attribute, entity_type: Module21, name: :balance, type: :integer, opts: []},
         %{
           op: :add_relationship,
           entity_type: @old_note,
           name: :account,
           type: Module21,
           opts: [optional: true]
         }
       ],
       [
         %{
           op: :add_attribute,
           entity_type: Note,
           line: 1,
           name: :size,
           type: :integer,
           opts: [optional: true, backfill: %Value{term: {:name, [:account, :balance]}}]
         },
         %{op: :delete_relationship, entity_type: Note, name: :account},
         %{
           op: :update_attribute,
           entity_type: Module21,
           name: :balance,
           changes: [server_only: true]
         }
       ]}
    )
  end

  # The size an old create gets from the given account, which the given writes of its batch change.
  defp filled_size(account, writes) do
    create = old_note_create(%{"account_id" => account.id})

    assert {:ok, [created | _writes], _untranslated_values} = translated([create | writes])

    created["new_data"]["size"]
  end

  test "fills an old create from another row's server-only counter set after an amount moved it" do
    stand_balance_fill()

    account = create_account("a")
    above = stamp_above(account)

    moved =
      "update"
      |> typed_write(Module21, account.id, %{}, stamp: above)
      |> Map.put("attribute_ops", %{"balance" => %{"increment" => 1}})

    set = typed_write("update", Module21, account.id, %{"balance" => 7}, stamp: above + 1)

    assert filled_size(account, [moved]) == nil
    assert filled_size(account, [moved, set]) == 7
  end

  # What it lost to isn't read, so that nothing tells when the counter last changed.
  test "fills an old create from a lost value of another row's server-only counter" do
    stand_balance_fill()

    account = create_account("a")
    lost = typed_write("update", Module21, account.id, %{"balance" => 7}, stamp: 1)

    assert filled_size(account, [lost]) == 7
  end

  test "fills an old create from no field of another row a fill made from a server-only one" do
    # The user's `copy`, of `secret`, goes on to `label` through a rename and a fill of its own.
    ops = [
      %{
        op: :update_attribute,
        entity_type: Module14,
        line: 1,
        name: :copy,
        changes: [optional: false, backfill: %Value{term: {:name, [:secret]}}]
      },
      %{op: :rename_attribute, entity_type: Module14, from: :copy, to: :copied},
      %{
        op: :update_attribute,
        entity_type: Module14,
        line: 1,
        name: :label,
        changes: [optional: false, backfill: %Value{term: {:name, [:copied]}}]
      }
    ]

    stand_linked_fills(
      [
        {:a, :string, {:name, [:user, :copied]}, [optional: true]},
        {:b, :string, {:name, [:user, :label]}, [optional: true]}
      ],
      ops
    )

    user = create_secret_user()

    filled_at = fn writes ->
      updates =
        for {new_data, stamp} <- writes do
          typed_write("update", Module14, user.id, new_data, stamp: stamp)
        end

      create = old_note_create(%{"user_id" => user.id})

      assert {:ok, [created, updated | _writes], _untranslated_values} =
               translated([create | updates], user.id)

      {updated["new_data"], created["new_data"]}
    end

    above = stamp_above(user)

    filled = fn datas ->
      datas
      |> Enum.with_index(above)
      |> filled_at.()
    end

    nils = %{"copy" => nil, "label" => nil}

    # The user's own row is filled from its own hidden field.
    assert filled.([nils]) == {%{"copied" => "hash", "label" => "hash"}, %{}}

    # What its sender set the field to is passed on.
    sent = Map.put(nils, "secret", "sent")

    assert {%{"copied" => "sent", "label" => "sent"}, %{"a" => "sent", "b" => "sent"}} =
             filled.([sent])

    # It is whether an earlier update setting it would win its merge or not.
    for stamp <- [1, above] do
      assert {_updated, %{"a" => "sent", "b" => "sent"}} =
               filled_at.([{%{"secret" => "sent"}, stamp}, {nils, above + 1}])
    end

    # So is a value set over the fill's later in the batch, and what a fill makes from it.
    assert {%{"copied" => "hash", "label" => "later"}, %{"a" => "later", "b" => "later"}} =
             filled.([nils, %{"copy" => "later"}])
  end

  test "fills an old create alike whether the server-only field an amount names holds a value or nil" do
    copy = %{
      op: :update_attribute,
      entity_type: Module14,
      line: 1,
      name: :copy,
      changes: [optional: false, backfill: %Value{term: {:name, [:secret]}}]
    }

    stand_linked_fills([{:a, :string, {:name, [:user, :copy]}, [optional: true]}], [copy])

    for hash <- ["hash", nil] do
      user =
        %{email: "secret@example.com", password_hash: hash}
        |> Module14.new()
        |> DB.create!()

      above = stamp_above(user)
      moved = typed_write("update", Module14, user.id, %{}, stamp: above)

      writes = [
        old_note_create(%{"user_id" => user.id}),
        Map.put(moved, "attribute_ops", %{"secret" => %{"increment" => 1}}),
        typed_write("update", Module14, user.id, %{"secret" => "sent"}, stamp: above + 1),
        typed_write("update", Module14, user.id, %{"copy" => nil}, stamp: above + 2)
      ]

      assert {:ok, [created | _updates], _untranslated_values} = translated(writes, user.id)
      assert created["new_data"] == %{"a" => "sent"}
    end
  end

  test "fills an old create from no server-only field a fill gave another row of the batch" do
    pin = %{
      op: :add_attribute,
      entity_type: Module14,
      line: 1,
      name: :pin,
      type: :string,
      opts: [backfill: "1234", server_only: true]
    }

    mark = %{
      op: :add_attribute,
      entity_type: Module14,
      line: 1,
      name: :mark,
      type: :string,
      opts: [optional: true, backfill: %Value{term: {:name, [:pin]}}]
    }

    stand_linked_fills(
      [
        {:a, :string, {:name, [:user, :pin]}, [optional: true]},
        {:b, :string, {:name, [:user, :mark]}, [optional: true]}
      ],
      [pin, mark]
    )

    id = Entity.generate_id()

    writes = [
      typed_write("create", Module14, id, %{"email" => "a"}),
      old_note_create(%{"user_id" => id})
    ]

    assert {:ok, [user, note], _untranslated_values} = translated(writes)
    assert user["new_data"] == %{"email" => "a", "mark" => "1234"}
    assert note["new_data"] == %{}
  end

  # The batch's point has a topic's `lead` to-one the file after it deletes, once it filled the topic's
  # `copy` with the summary of its lead.
  defp stand_lead_fill do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :create_entity_type, entity_type: Topic},
         %{op: :add_attribute, entity_type: Topic, name: :summary, type: :string, opts: []},
         %{
           op: :add_attribute,
           entity_type: Topic,
           name: :code,
           type: :string,
           opts: [optional: true]
         },
         %{
           op: :add_relationship,
           entity_type: Topic,
           name: :lead,
           type: Topic,
           opts: [optional: true]
         }
       ],
       [
         %{
           op: :add_attribute,
           entity_type: Topic,
           line: 1,
           name: :copy,
           type: :string,
           opts: [optional: true, backfill: %Value{term: {:name, [:lead, :summary]}}]
         },
         %{op: :delete_relationship, entity_type: Topic, name: :lead}
       ]}
    )
  end

  test "fills an old update through a reference back to its own row, which its sender may not read" do
    stand_lead_fill()

    hidden = create_hidden_topic()

    write =
      typed_write("update", Topic, hidden.id, %{"lead_id" => hidden.id},
        stamp: stamp_above(hidden)
      )

    assert {:ok, [%{"new_data" => %{"copy" => "hidden"}}], %{}} = translated([write])
  end

  test "reads no row at rest an old create took the id of unless its sender may" do
    stand_lead_fill()

    copy = fn topic ->
      create = typed_write("create", Topic, topic.id, %{"lead_id" => topic.id})
      update = typed_write("update", Topic, topic.id, %{"code" => "a"}, stamp: stamp_above(topic))

      assert {:ok, [created | _writes], _untranslated_values} =
               translated([create, delete_write(Topic, topic), update])

      created["new_data"]["copy"]
    end

    [readable, hidden] = [create_topic(%{}), create_hidden_topic()]

    assert copy.(readable) == "stored"
    assert copy.(hidden) == nil
  end

  test "reads no row at rest deleted with an old create unless its sender may" do
    stand_lead_fill()

    copy = fn topic ->
      id = Entity.generate_id()
      create = typed_write("create", Topic, id, %{"lead_id" => topic.id})

      assert {:ok, [created | _writes], _untranslated_values} =
               translated([
                 create,
                 delete_write(Topic, topic),
                 %{delete_write(Topic, topic) | "entity_id" => id}
               ])

      created["new_data"]["copy"]
    end

    [readable, hidden] = [create_topic(%{}), create_hidden_topic()]

    assert copy.(readable) == "stored"
    assert copy.(hidden) == nil
  end

  test "counts no row an old batch points at its own row unless its sender may read it" do
    stand_topic_fill()

    channel = create_channel("general")

    total = fn topic ->
      move =
        typed_write("update", Topic, topic.id, %{"channel_id" => channel.id},
          stamp: stamp_above(topic)
        )

      {:ok, [filled | _writes], _untranslated_values} =
        translated([channel_update(channel, %{"total" => nil}), move])

      filled["new_data"]["total"]
    end

    [readable, hidden] = [create_topic(%{}), create_hidden_topic()]

    assert total.(readable) == 1
    assert total.(hidden) == 0
  end

  test "answers a resent old batch from its record once its sender may no longer read what filled it" do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :create_entity_type, entity_type: Topic},
         %{
           op: :add_attribute,
           entity_type: Topic,
           name: :code,
           type: :string,
           opts: [optional: true]
         },
         %{
           op: :add_attribute,
           entity_type: Topic,
           name: :summary,
           type: :string,
           opts: [optional: true]
         },
         %{
           op: :add_relationship,
           entity_type: Topic,
           name: :lead,
           type: Topic,
           opts: [optional: true]
         }
       ],
       [
         %{
           op: :update_attribute,
           entity_type: Topic,
           line: 1,
           name: :summary,
           changes: [optional: false, backfill: %Value{term: {:name, [:lead, :summary]}}]
         },
         %{op: :delete_relationship, entity_type: Topic, name: :lead}
       ]}
    )

    lead = create_topic(%{})

    write =
      "create"
      |> typed_write(Topic, Entity.generate_id(), %{"code" => "a", "lead_id" => lead.id})
      |> Map.delete("base_revisions")

    batch = envelope([write])

    assert {:ok, %{"status" => "confirmed"}} = first = run(batch, server())

    DB.update!(Topic, lead.id, %{summary: "hidden"})

    assert translated([write]) == {:rejected, 0, :backfill_failed}
    assert run(batch, server()) == first
    assert EntityOperations.get(Topic, write["entity_id"]).summary == "stored"
  end

  # The batch's point has a note's `owner` pointing at a channel, and the file after it fills the
  # note's `title` by the given term before giving `owner` the given type.
  defp stand_owner_change(term, type) do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :create_entity_type, entity_type: Module1},
         %{op: :create_entity_type, entity_type: Channel},
         %{op: :add_attribute, entity_type: Channel, name: :name, type: :string, opts: []},
         %{op: :add_attribute, entity_type: @old_note, name: :first, type: :string, opts: []},
         %{
           op: :add_relationship,
           entity_type: @old_note,
           name: :owner,
           type: Channel,
           opts: [optional: true]
         }
       ],
       [
         %{
           op: :add_attribute,
           entity_type: Note,
           line: 1,
           name: :title,
           type: :string,
           opts: [optional: true, backfill: %Value{term: term}]
         },
         %{op: :update_relationship, entity_type: Note, name: :owner, changes: [type: type]},
         %{op: :delete_attribute, entity_type: Note, name: :first}
       ]}
    )
  end

  test "leaves out what an old update's fill reads beside a stored reference retargeted or widened since" do
    owner =
      %{}
      |> Module1.new()
      |> DB.create!()

    for type <- [Module1, [Module1]] do
      stand_owner_change({:concat, [name: [:first], name: [:owner, :name]]}, type)

      note = create_note(%{owner_id: owner.id, title: "old"})
      write = old_note_update(note, %{"first" => "Ada"})

      capture_log(fn ->
        assert {:ok, %{"status" => "confirmed"} = answer} = run(envelope([write]), server())
        assert answer["untranslated_values"] == %{"0" => %{"first" => "Ada"}}
      end)

      assert EntityOperations.get(Note, note.id).title == "old"
    end
  end

  # A backfill reading a number the column has since held as text.
  @doc false
  @spec counted(String.t(), integer) :: String.t()
  def counted(first, count), do: "#{first} #{count + 1}"

  test "casts a stored value back to the type it had when an old update's fill read it" do
    stand_title_fill({:function, __MODULE__, :counted, [:first, :c]},
      before: [],
      after: [%{op: :update_attribute, entity_type: Note, name: :c, changes: [type: :string]}]
    )

    note = create_note(%{c: "7"})
    uncast = create_note(%{c: "many", title: "old"})

    writes = [
      old_note_update(note, %{"first" => "Ada"}),
      old_note_update(uncast, %{"first" => "Bob"})
    ]

    capture_log(fn ->
      assert {:ok, %{"status" => "confirmed"} = answer} = run(envelope(writes), server())
      assert answer["untranslated_values"] == %{"1" => %{"first" => "Bob"}}
    end)

    assert EntityOperations.get(Note, note.id).title == "Ada 8"
    assert EntityOperations.get(Note, uncast.id).title == "old"
  end

  test "fills no old update from a stored reference retargeted or widened since" do
    owner =
      %{}
      |> Module1.new()
      |> DB.create!()

    note = create_note(%{owner_id: owner.id})

    to_one = fn type, name, opts ->
      %{op: :add_relationship, entity_type: type, line: 1, name: name, type: Channel, opts: opts}
    end

    backfill = %Value{term: {:coalesce, [name: [:primary_id], name: [:owner_id]]}}

    for type <- [Module1, [Module1]] do
      Lens.reset_cache()

      stand_history(
        %{@old_version => @old_digest, @current_version => Model.digest()},
        {[
           %{op: :create_entity_type, entity_type: Module1},
           %{op: :create_entity_type, entity_type: Channel},
           to_one.(@old_note, :owner, optional: true),
           to_one.(@old_note, :primary, optional: true)
         ],
         [
           to_one.(Note, :chan, optional: true, backfill: backfill),
           %{op: :update_relationship, entity_type: Note, name: :owner, changes: [type: type]},
           %{op: :delete_relationship, entity_type: Note, name: :primary}
         ]}
      )

      {:ok, steps} = History.steps_since(@old_client_digest)

      assert {:ok, %{"writes" => []}, %{untranslated_values: %{"0" => %{"primary_id" => nil}}}} =
               [old_note_update(note, %{"primary_id" => nil})]
               |> envelope()
               |> Translation.translate(steps, nil)
    end
  end

  # A backfill spelling what it's given.
  @doc false
  @spec spelled(String.t(), any) :: String.t()
  def spelled(first, value), do: "#{first} #{inspect(value)}"

  # The ops around a fill reading the attribute `crew_id`, next to a to-many `crew` the given op
  # changes after it.
  defp beside_to_many(op) do
    rename = fn from, to -> %{op: :rename_attribute, entity_type: Note, from: from, to: to} end

    [
      before: [
        rename.(:c, :crew_id),
        %{op: :add_relationship, entity_type: Note, name: :crew, type: [Channel], opts: []}
      ],
      after: [op, rename.(:crew_id, :c)]
    ]
  end

  @to_many_changes [
    %{op: :delete_relationship, entity_type: Note, name: :crew},
    %{op: :rename_relationship, entity_type: Note, from: :crew, to: :staff}
  ]

  test "fills an old update from a stored attribute called as the reference of a to-many changed since" do
    note = create_note(%{c: "7", title: "old"})

    for op <- @to_many_changes do
      stand_title_fill({:function, __MODULE__, :spelled, [:first, :crew_id]}, beside_to_many(op))

      assert {:ok, [updated], untranslated_values} =
               translated([old_note_update(note, %{"first" => "Ada"})])

      assert updated["new_data"] == %{"title" => ~s(Ada "7")}
      assert untranslated_values == %{}
    end
  end

  test "fills no old update from an attribute it still lands, called as the reference of a to-many changed since" do
    note = create_note(%{c: "7", title: "old"})

    for op <- @to_many_changes do
      stand_title_fill({:function, Kernel, :inspect, [:crew_id]}, beside_to_many(op))

      assert {:ok, [updated], _untranslated_values} =
               translated([old_note_update(note, %{"c" => 8})])

      assert updated["new_data"] == %{"c" => 8}
    end
  end

  test "refuses no old create filled from a related row's attribute called as the reference of a to-many changed since" do
    parent = create_note(%{c: "7"})

    for op <- @to_many_changes do
      Lens.reset_cache()

      [before: before_ops, after: after_ops] = beside_to_many(op)

      stand_history(
        %{@old_version => @old_digest, @current_version => Model.digest()},
        {[
           %{op: :create_entity_type, entity_type: Channel},
           %{op: :create_entity_type, entity_type: Tour},
           %{op: :add_attribute, entity_type: @old_note, name: :c, type: :string, opts: []},
           %{op: :add_relationship, entity_type: Tour, name: :note, type: @old_note, opts: []}
         ],
         Enum.concat([
           before_ops,
           [
             %{
               op: :add_attribute,
               entity_type: Tour,
               line: 1,
               name: :code,
               type: :string,
               opts: [backfill: %Value{term: {:name, [:note, :crew_id]}}]
             }
           ],
           after_ops,
           [
             %{op: :rename_attribute, entity_type: Tour, from: :code, to: :relationship},
             %{op: :delete_relationship, entity_type: Tour, name: :note}
           ]
         ])}
      )

      write = typed_write("create", Tour, Entity.generate_id(), %{"note_id" => parent.id})

      assert {:ok, [created], _untranslated_values} = translated([write])
      assert created["new_data"] == %{"relationship" => "7"}
    end
  end

  test "fills no old update from a stored value in place of one no cast took" do
    for term <- [
          {:function, __MODULE__, :spelled, [:first, :c]},
          {:coalesce, [name: [:c], value: 3]}
        ] do
      type = if match?({:coalesce, _terms}, term), do: :integer, else: :string

      stand_title_fill({:name, [:first]},
        before: [
          %{op: :rename_attribute, entity_type: Note, from: :c, to: :d},
          %{op: :update_attribute, entity_type: Note, name: :d, changes: [type: :string]},
          %{op: :rename_attribute, entity_type: Note, from: :d, to: :c},
          %{op: :update_attribute, entity_type: Note, name: :c, changes: [type: :integer]},
          %{
            op: :add_attribute,
            entity_type: Note,
            line: 1,
            name: :e,
            type: type,
            opts: [optional: true, backfill: %Value{term: term}]
          }
        ],
        after: [%{op: :delete_attribute, entity_type: Note, name: :c}]
      )

      note = create_note(%{c: "7", e: "old"})
      write = old_note_update(note, %{"c" => "many", "first" => "Ada"})

      assert {:ok, [updated], untranslated_values} = translated([write])

      assert updated["new_data"] == %{"title" => "Ada"}
      assert untranslated_values == %{"0" => %{"c" => "many"}}
    end
  end

  test "fills no old update from a stored value in place of one a fill couldn't give it" do
    failing = fn name, term ->
      %{
        op: :add_attribute,
        entity_type: Note,
        line: 1,
        name: name,
        type: :string,
        opts: [optional: true, backfill: %Value{term: term}]
      }
    end

    failed = failing.(:a, {:function, String, :to_existing_atom, [:first]})
    read = failing.(:e, {:concat, [name: [:first], name: [:a]]})

    chain = [
      failing.(:mid, {:function, String, :to_existing_atom, [:first]}),
      failing.(:a, {:name, [:mid]}),
      %{op: :delete_attribute, entity_type: Note, name: :mid}
    ]

    renamed = [
      %{failed | name: :b},
      %{op: :rename_attribute, entity_type: Note, from: :b, to: :a}
    ]

    for ops <- [[failed], chain, renamed] do
      stand_title_fill({:name, [:first]}, before: Enum.concat(ops, [read]), after: [])

      note = create_note(%{a: "stored", e: "old"})

      assert {:ok, [updated], _untranslated_values} =
               translated([old_note_update(note, %{"first" => "no such atom here"})])

      assert updated["new_data"] == %{"title" => "no such atom here"}
    end

    # With no fill tried, the row's own value is read.
    stand_title_fill({:name, [:first]},
      before: [%{failed | opts: [optional: true]}, read],
      after: []
    )

    note = create_note(%{a: "stored", e: "old"})

    assert {:ok, [updated], _untranslated_values} =
             translated([old_note_update(note, %{"first" => "Ada "})])

    assert updated["new_data"] == %{"e" => "Ada stored", "title" => "Ada "}
  end

  # The given writes of the given acting user rewritten along the stood history, with what is left
  # out of them.
  defp translated(writes, actor_id \\ nil) do
    {:ok, steps} = History.steps_since(@old_client_digest)

    with {:ok, %{"writes" => writes}, info} <-
           writes
           |> envelope()
           |> Translation.translate(steps, actor_id) do
      {:ok, writes, info.untranslated_values}
    end
  end

  test "fills an old update from a stored enum value as the model there spelled it" do
    rename = fn attribute, from, to ->
      %{op: :rename_enum_value, entity_type: Note, attribute: attribute, from: from, to: to}
    end

    rename_attribute = fn from, to ->
      %{op: :rename_attribute, entity_type: Note, from: from, to: to}
    end

    stand_title_fill({:function, __MODULE__, :spelled, [:first, :kind]},
      before: [
        rename.(:kind, :x, :aa),
        %{op: :delete_enum_value, entity_type: Note, attribute: :kind, value: :y}
      ],
      after: [
        rename.(:kind, :aa, :bb),
        rename_attribute.(:kind, :sort),
        rename.(:sort, :bb, :x),
        %{op: :add_enum_value, entity_type: Note, attribute: :sort, value: :y, opts: []},
        rename_attribute.(:sort, :kind)
      ]
    )

    [renamed, added, none] =
      for kind <- [:x, :y, nil], do: create_note(%{kind: kind, title: "old"})

    writes = Enum.map([renamed, added, none], &old_note_update(&1, %{"first" => "Ada"}))

    assert {:ok, [renamed, none], untranslated_values} = translated(writes)

    assert renamed["new_data"] == %{"title" => "Ada :aa"}
    assert none["new_data"] == %{"title" => "Ada nil"}
    assert untranslated_values == %{"1" => %{"first" => "Ada"}}
  end

  test "fills an old update from no stored enum value added since under a label renamed since" do
    stand_title_fill({:function, __MODULE__, :spelled, [:first, :kind]},
      before: [],
      after: [
        %{op: :rename_enum_value, entity_type: Note, attribute: :kind, from: :x, to: :z},
        %{op: :delete_enum_value, entity_type: Note, attribute: :kind, value: :y},
        %{op: :rename_enum_value, entity_type: Note, attribute: :kind, from: :z, to: :y},
        %{op: :add_enum_value, entity_type: Note, attribute: :kind, value: :x, opts: []}
      ]
    )

    [added, renamed] = for kind <- [:x, :y], do: create_note(%{kind: kind})
    writes = Enum.map([added, renamed], &old_note_update(&1, %{"first" => "Ada"}))

    assert {:ok, [renamed], untranslated_values} = translated(writes)

    assert renamed["new_data"] == %{"title" => "Ada :x"}
    assert untranslated_values == %{"0" => %{"first" => "Ada"}}
  end

  test "fills an old update from no stored enum value added since under a label deleted since" do
    stand_title_fill({:function, __MODULE__, :spelled, [:first, :kind]},
      before: [],
      after: [
        %{op: :delete_enum_value, entity_type: Note, attribute: :kind, value: :y},
        %{op: :rename_attribute, entity_type: Note, from: :kind, to: :sort},
        %{op: :rename_attribute, entity_type: Note, from: :sort, to: :kind},
        %{op: :add_enum_value, entity_type: Note, attribute: :kind, value: :y, opts: []}
      ]
    )

    [kept, added] = for kind <- [:x, :y], do: create_note(%{kind: kind})
    writes = Enum.map([kept, added], &old_note_update(&1, %{"first" => "Ada"}))

    assert {:ok, [kept], untranslated_values} = translated(writes)

    assert kept["new_data"] == %{"title" => "Ada :x"}
    assert untranslated_values == %{"1" => %{"first" => "Ada"}}
  end

  test "fills an old update from a stored enum value whose label one chunk deletes and keeps" do
    delete_label = fn attribute ->
      %{op: :delete_enum_value, entity_type: Note, attribute: attribute, value: :y}
    end

    add_label = &%{op: :add_enum_value, entity_type: Note, attribute: :kind, value: &1, opts: []}

    stand_title_fill({:function, __MODULE__, :spelled, [:first, :kind]},
      before: [],
      after: [delete_label.(:kind), add_label.(:y)]
    )

    write = old_note_update(create_note(%{kind: :y}), %{"first" => "Ada"})

    assert {:ok, [updated], %{}} = translated([write])
    assert updated["new_data"] == %{"title" => "Ada :y"}

    # One turned to text in the chunk deleting it, and one the chunk adds before.
    to_text = %{op: :update_attribute, entity_type: Note, name: :a, changes: [type: :string]}

    for label_ops <- [
          [delete_label.(:a)],
          [delete_label.(:a), %{add_label.(:y) | attribute: :a}],
          [%{add_label.(:new) | attribute: :a}, %{delete_label.(:a) | value: :new}]
        ] do
      stand_title_fill({:function, __MODULE__, :spelled, [:first, :a]},
        before: [
          %{
            op: :add_attribute,
            entity_type: Note,
            line: 1,
            name: :a,
            type: :enum,
            opts: [values: [:ex, :y], optional: true]
          }
        ],
        after: Enum.concat(label_ops, [to_text])
      )

      [kept, added] = for a <- ["y", "new"], do: create_note(%{a: a})
      writes = Enum.map([kept, added], &old_note_update(&1, %{"first" => "Ada"}))

      assert {:ok, [kept], untranslated_values} = translated(writes)
      assert kept["new_data"] == %{"title" => "Ada :y"}
      assert untranslated_values == %{"1" => %{"first" => "Ada"}}
    end
  end

  test "fills an old update from a stored enum value by the label its enum has around a chunk" do
    update_op = fn attribute, changes ->
      %{op: :update_attribute, entity_type: Note, name: attribute, changes: changes}
    end

    delete_label = %{op: :delete_enum_value, entity_type: Note, attribute: :a, value: :y}

    # A type the chunk only names again, and one it turns to text and back, take the label away.
    for changes <- [
          [delete_label, update_op.(:a, type: :enum)],
          [
            delete_label,
            update_op.(:a, type: :string),
            update_op.(:a, type: :enum, values: [:ex])
          ],
          [update_op.(:a, type: :string), update_op.(:a, type: :enum, values: [:ex])]
        ] do
      stand_title_fill({:function, __MODULE__, :spelled, [:first, :a]},
        before: [
          %{
            op: :add_attribute,
            entity_type: Note,
            line: 1,
            name: :a,
            type: :enum,
            opts: [values: [:ex, :y], optional: true]
          }
        ],
        after:
          Enum.concat(changes, [
            %{op: :rename_attribute, entity_type: Note, from: :a, to: :b},
            %{op: :rename_attribute, entity_type: Note, from: :b, to: :a},
            update_op.(:a, type: :string)
          ])
      )

      write = old_note_update(create_note(%{a: "y"}), %{"first" => "Ada"})

      assert {:ok, [], untranslated_values} = translated([write])
      assert untranslated_values == %{"0" => %{"first" => "Ada"}}
    end

    # One added again in the chunk that turned the enum to text and back without it.
    stand_title_fill({:function, __MODULE__, :spelled, [:first, :kind]},
      before: [],
      after: [
        update_op.(:kind, type: :string),
        update_op.(:kind, type: :enum, values: [:x]),
        %{op: :add_enum_value, entity_type: Note, attribute: :kind, value: :y, opts: []}
      ]
    )

    write = old_note_update(create_note(%{kind: :y}), %{"first" => "Ada"})

    assert {:ok, [updated], %{}} = translated([write])
    assert updated["new_data"] == %{"title" => "Ada :y"}

    # One that stood through text.
    rename_label = fn from, to ->
      %{op: :rename_enum_value, entity_type: Note, attribute: :kind, from: from, to: to}
    end

    stand_title_fill({:function, __MODULE__, :spelled, [:first, :kind]},
      before: [rename_label.(:y, :w)],
      after: [
        update_op.(:kind, type: :string),
        %{op: :rename_attribute, entity_type: Note, from: :kind, to: :sort},
        %{op: :rename_attribute, entity_type: Note, from: :sort, to: :kind},
        update_op.(:kind, type: :enum, values: [:x, :w]),
        rename_label.(:w, :y)
      ]
    )

    assert {:ok, [renamed], %{}} = translated([write])
    assert renamed["new_data"] == %{"title" => "Ada :w"}
  end

  test "fills an old update from a stored enum value turned to text since, as the model there spelled it" do
    stand_title_fill({:function, __MODULE__, :spelled, [:first, :a]},
      before: [
        %{
          op: :add_attribute,
          entity_type: Note,
          line: 1,
          name: :a,
          type: :enum,
          opts: [values: [:ex, :y], optional: true]
        }
      ],
      after: [
        %{op: :rename_enum_value, entity_type: Note, attribute: :a, from: :ex, to: :x},
        %{op: :update_attribute, entity_type: Note, name: :a, changes: [type: :string]}
      ]
    )

    notes = for a <- ["x", "y", "ex", "other", nil], do: create_note(%{a: a})
    writes = Enum.map(notes, &old_note_update(&1, %{"first" => "Ada"}))

    assert {:ok, filled, untranslated_values} = translated(writes)

    assert Enum.map(filled, & &1["new_data"]["title"]) == ["Ada :ex", "Ada :y", "Ada nil"]
    assert untranslated_values == %{"2" => %{"first" => "Ada"}, "3" => %{"first" => "Ada"}}
  end

  test "fills an old create from a related row's enum value as the model there spelled it" do
    Lens.reset_cache()

    kind = fn name, opts ->
      %{op: :add_attribute, entity_type: Note, line: 1, name: name, type: :enum, opts: opts}
    end

    backfill = %Value{term: {:coalesce, [name: [:parent, :kind], value: :y]}}

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{
           op: :add_relationship,
           entity_type: @old_note,
           name: :parent,
           type: @old_note,
           opts: [optional: true]
         }
       ],
       [
         %{op: :rename_enum_value, entity_type: Note, attribute: :kind, from: :x, to: :aa},
         kind.(:copy, values: [:aa, :y], optional: true, backfill: backfill),
         %{op: :rename_enum_value, entity_type: Note, attribute: :kind, from: :aa, to: :x},
         %{op: :delete_relationship, entity_type: Note, name: :parent}
       ]}
    )

    for {kind, copy} <- [{:x, "aa"}, {:y, "y"}, {nil, "y"}] do
      parent = create_note(%{kind: kind})

      assert {:ok, [created], %{}} = translated([old_note_create(%{"parent_id" => parent.id})])
      assert created["new_data"] == %{"copy" => copy}
    end
  end

  # What the fill by the given term, through a note's `parent` and `second` to-ones deleted since,
  # gives a create holding the given data, its `a` and `c` retyped from
  # numbers since.
  defp filled_from_notes(term, new_data) do
    Lens.reset_cache()

    to_one = fn name ->
      %{op: :add_relationship, entity_type: Note, name: name, type: Note, opts: [optional: true]}
    end

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :add_attribute, entity_type: @old_note, name: :a, type: :integer, opts: []},
         %{op: :add_attribute, entity_type: @old_note, name: :c, type: :integer, opts: []},
         %{to_one.(:parent) | entity_type: @old_note, type: @old_note},
         %{to_one.(:second) | entity_type: @old_note, type: @old_note}
       ],
       [
         %{
           op: :add_attribute,
           entity_type: Note,
           line: 1,
           name: :total,
           type: :integer,
           opts: [optional: true, backfill: %Value{term: term}]
         },
         %{op: :update_attribute, entity_type: Note, name: :a, changes: [type: :string]},
         %{op: :update_attribute, entity_type: Note, name: :c, changes: [type: :string]},
         %{op: :delete_relationship, entity_type: Note, name: :parent},
         %{op: :delete_relationship, entity_type: Note, name: :second}
       ]}
    )

    {:ok, steps} = History.steps_since(@old_client_digest)

    assert {:ok, %{"writes" => [created]}, _info} =
             [old_note_create(new_data)]
             |> envelope()
             |> Translation.translate(steps, nil)

    created["new_data"]["total"]
  end

  test "casts a value of a row an old create refers to back to the type it had" do
    cast = create_note(%{c: "7"})
    uncast = create_note(%{c: "many"})

    assert filled_from_notes({:name, [:parent, :c]}, %{"parent_id" => cast.id}) == 7
    assert filled_from_notes({:name, [:parent, :c]}, %{"parent_id" => uncast.id}) == nil
  end

  test "casts back only the values an old create's fill reads of each row it refers to" do
    parent = create_note(%{a: "5", c: "many"})
    second = create_note(%{c: "7"})

    term = {:coalesce, [name: [:parent, :a], name: [:second, :c]]}
    new_data = %{"parent_id" => parent.id, "second_id" => second.id}

    assert filled_from_notes(term, new_data) == 5
  end

  test "leaves an old create with a malformed id whose fill reads through a to-one widened since for the parse" do
    Lens.reset_cache()

    copy = %{
      op: :add_attribute,
      entity_type: Task,
      line: 1,
      name: :copy,
      type: :boolean,
      opts: [optional: true, backfill: %Value{term: {:name, [:labels, :blocked]}}]
    }

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :update_relationship, entity_type: Task, name: :tags, changes: [type: Label]},
         %{op: :add_attribute, entity_type: Label, name: :blocked, type: :boolean, opts: []}
       ],
       [
         copy,
         %{op: :update_relationship, entity_type: Task, name: :labels, changes: [type: [Label]]},
         %{op: :delete_attribute, entity_type: Task, name: :copy}
       ]}
    )

    label =
      %{}
      |> Label.new()
      |> DB.create!()

    write = %{
      "op" => "create",
      "entity_type" => inspect(Task),
      "entity_id" => "x-y",
      "new_data" => %{"tags_id" => label.id},
      "stamp" => System.os_time(:microsecond)
    }

    assert {:ok, %{"status" => "rejected", "rejection_write_index" => 0}} =
             run(envelope([write]), server())
  end

  test "fills no old update from what a reference widened since, all it carries, points at" do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :update_relationship, entity_type: Task, name: :tags, changes: [type: Label]},
         %{op: :add_attribute, entity_type: Label, name: :blocked, type: :boolean, opts: []}
       ],
       [
         %{
           op: :add_attribute,
           entity_type: Task,
           line: 1,
           name: :copy,
           type: :boolean,
           opts: [optional: true, backfill: %Value{term: {:name, [:labels, :blocked]}}]
         },
         %{op: :update_relationship, entity_type: Task, name: :labels, changes: [type: [Label]]}
       ]}
    )

    task = create_task()

    label =
      %{}
      |> Label.new()
      |> DB.create!()

    write = %{
      "op" => "update",
      "entity_type" => inspect(Task),
      "entity_id" => task.id,
      "new_data" => %{"tags_id" => label.id},
      "stamp" => stamp_above(task)
    }

    {:ok, steps} = History.steps_since(@old_client_digest)

    assert {:ok, %{"writes" => [%{"op" => "add_relationship"}]}, _info} =
             [write]
             |> envelope()
             |> Translation.translate(steps, nil)
  end

  test "fills no old update from a reference it still lands as a link, widened and renamed since" do
    Lens.reset_cache()

    rename = fn from, to ->
      %{op: :rename_relationship, entity_type: Task, from: from, to: to}
    end

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[%{op: :update_relationship, entity_type: Task, name: :tags, changes: [type: Label]}],
       [
         %{
           op: :add_attribute,
           entity_type: Task,
           line: 1,
           name: :note,
           type: :string,
           opts: [
             optional: true,
             backfill: %Value{term: {:function, Kernel, :inspect, [:labels_id]}}
           ]
         },
         %{op: :update_relationship, entity_type: Task, name: :labels, changes: [type: [Label]]},
         rename.(:labels, :marks),
         rename.(:marks, :labels)
       ]}
    )

    task = create_task()

    write = %{
      "op" => "update",
      "entity_type" => inspect(Task),
      "entity_id" => task.id,
      "new_data" => %{"tags_id" => Entity.generate_id()},
      "stamp" => stamp_above(task)
    }

    assert {:ok, [%{"op" => "add_relationship"}], _untranslated_values} = translated([write])
  end

  test "refuses an old create whose required server-only field only a backfill fills" do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :create_entity_type, entity_type: Module21},
         %{op: :add_attribute, entity_type: Module21, name: :label, type: :string, opts: []}
       ],
       [
         %{
           op: :add_attribute,
           entity_type: Module21,
           line: 1,
           name: :balance,
           type: :integer,
           opts: [backfill: 5, server_only: true]
         }
       ]}
    )

    write = %{
      "op" => "create",
      "entity_type" => inspect(Module21),
      "entity_id" => Entity.generate_id(),
      "new_data" => %{"label" => "a"},
      "stamp" => System.os_time(:microsecond)
    }

    assert {:ok,
            %{"status" => "rejected", "rejection_write_index" => 0, "rejection_reason" => reason}} =
             run(envelope([write]), server())

    assert reason == Serializer.serialize!(%{balance: [:required]})
  end

  # The batch's point has a `total` its clients may write, and the file after it renames it to the
  # `balance` it makes server-only.
  defp stand_server_only do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :create_entity_type, entity_type: Module21},
         %{op: :add_attribute, entity_type: Module21, name: :label, type: :string, opts: []},
         %{op: :add_attribute, entity_type: Module21, name: :total, type: :integer, opts: []}
       ],
       [
         %{op: :rename_attribute, entity_type: Module21, from: :total, to: :balance},
         %{
           op: :update_attribute,
           entity_type: Module21,
           name: :balance,
           changes: [server_only: true]
         }
       ]}
    )
  end

  defp create_account(label) do
    %{balance: 5, label: label}
    |> Module21.new()
    |> DB.create!()
  end

  # A delete as an old tab sends it, with every revision the row it held had.
  defp account_delete(account, opts \\ []) do
    revisions = account.__meta__.revisions

    %{
      "op" => "delete",
      "entity_type" => inspect(Module21),
      "entity_id" => account.id,
      "base_revisions" => %{"label" => revisions.label, "total" => revisions.balance},
      "stamp" => Keyword.get(opts, :stamp, stamp_above(account))
    }
  end

  test "lands an old delete based on a revision of an attribute made server-only since" do
    stand_server_only()

    account = create_account("gone")
    other = create_account("old")

    update =
      typed_write("update", Module21, other.id, %{"label" => "new"}, stamp: stamp_above(other))

    assert run(envelope([account_delete(account), update]), server()) ==
             {:ok,
              %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}}

    assert EntityOperations.get(Module21, account.id) == nil
    assert EntityOperations.get(Module21, other.id).label == "new"
  end

  # The delete no longer says it saw the attribute, so only its stamp speaks for that one.
  test "lands an old delete stamped above a later revision of an attribute made server-only since" do
    stand_server_only()

    account = create_account("a")
    later = account.__meta__.revisions.balance + 1_000_000

    set_revisions(Module21, account.id, %{
      "balance" => later,
      "label" => account.__meta__.revisions.label
    })

    assert run(envelope([account_delete(account, stamp: later + 1)]), server()) ==
             {:ok,
              %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}}

    assert EntityOperations.get(Module21, account.id) == nil
  end

  test "keeps the row of an old delete once the server changed an attribute made server-only since after it" do
    stand_server_only()

    account = create_account("a")
    delete = account_delete(account)

    set_revisions(Module21, account.id, %{
      "balance" => delete["stamp"] + 1,
      "label" => account.__meta__.revisions.label
    })

    assert {:ok, %{"status" => "confirmed", "overridden_values" => %{"0" => _lost}}} =
             run(envelope([delete]), server())

    assert EntityOperations.get(Module21, account.id).balance == 5
  end

  @widened "tags"

  # The batch's point has a task's `tags` as a to-one, and the file after it widens it, renamed, to
  # the `labels` it has now.
  defp stand_widen do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[%{op: :update_relationship, entity_type: Task, name: :tags, changes: [type: Label]}],
       [%{op: :update_relationship, entity_type: Task, name: :labels, changes: [type: [Label]]}]}
    )
  end

  defp linked_label_ids(task_id), do: linked_ids(Task, :labels, task_id)

  defp linked_ids(entity_type, relationship, id) do
    statement =
      ~s|SELECT "target_id" FROM "hologram_data"."#{DB.join_table_name(entity_type, relationship)}" | <>
        ~s|WHERE "source_id" = $1|

    {:ok, %Postgrex.Result{rows: rows}} = Connection.query(statement, [Codec.encode(id, :id)])

    rows
    |> Enum.map(fn [target_id] -> Codec.decode(target_id, :id) end)
    |> Enum.sort()
  end

  test "lands an old update's reference of a to-one widened since as a link beside the others" do
    stand_widen()

    task = create_task()
    held = DB.create!(Label.new())
    added = DB.create!(Label.new())

    :ok = EntityOperations.add_relationship(Task, task.id, :labels, held.id)

    write = update_write(task, %{"stage" => "review", "tags_id" => added.id})

    assert run(envelope([write]), server()) ==
             {:ok,
              %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}}

    assert EntityOperations.get(Task, task.id).phase == "review"
    assert linked_label_ids(task.id) == Enum.sort([held.id, added.id])
  end

  test "lands an old update setting only a to-one widened since as a link" do
    stand_widen()

    task = create_task()
    label = DB.create!(Label.new())

    assert run(envelope([update_write(task, %{"tags_id" => label.id})]), server()) ==
             {:ok,
              %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}}

    assert linked_label_ids(task.id) == [label.id]
  end

  defp create_write(new_data) do
    %{
      "op" => "create",
      "entity_type" => inspect(Task),
      "entity_id" => Entity.generate_id(),
      "new_data" => new_data,
      "stamp" => System.os_time(:microsecond)
    }
  end

  defp delete_write(entity_type, row) do
    %{
      "op" => "delete",
      "entity_type" => inspect(entity_type),
      "entity_id" => row.id,
      "stamp" => stamp_above(row)
    }
  end

  test "moves the link of a to-one widened since an old update moves, beside the others" do
    stand_widen()

    task = create_task()
    previous = DB.create!(Label.new())
    other = DB.create!(Label.new())
    target = DB.create!(Label.new())

    :ok = EntityOperations.add_relationship(Task, task.id, :labels, previous.id)
    :ok = EntityOperations.add_relationship(Task, task.id, :labels, other.id)

    write =
      update_write(task, %{"stage" => "review", "tags_id" => target.id},
        old_data: %{"tags_id" => previous.id}
      )

    batch = envelope([write])

    answer =
      {:ok, %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}}

    assert run(batch, server()) == answer
    assert EntityOperations.get(Task, task.id).phase == "review"
    assert linked_label_ids(task.id) == Enum.sort([other.id, target.id])

    # A batch sent again answers the same and writes nothing.
    :ok = EntityOperations.add_relationship(Task, task.id, :labels, previous.id)

    assert run(batch, server()) == answer
    assert linked_label_ids(task.id) == Enum.sort([previous.id, other.id, target.id])
  end

  test "removes the link of a to-one widened since an old update clears" do
    stand_widen()

    task = create_task()
    label = DB.create!(Label.new())
    :ok = EntityOperations.add_relationship(Task, task.id, :labels, label.id)

    write = update_write(task, %{"tags_id" => nil}, old_data: %{"tags_id" => label.id})

    assert run(envelope([write]), server()) ==
             {:ok,
              %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}}

    assert linked_label_ids(task.id) == []
  end

  test "deletes the target an old batch cleared or moved a to-one widened since off" do
    stand_widen()

    cleared = create_task()
    moved = create_task()
    left = DB.create!(Label.new())
    target = DB.create!(Label.new())

    for task <- [cleared, moved] do
      :ok = EntityOperations.add_relationship(Task, task.id, :labels, left.id)
    end

    writes = [
      update_write(cleared, %{"tags_id" => nil}, old_data: %{"tags_id" => left.id}),
      update_write(moved, %{"tags_id" => target.id}, old_data: %{"tags_id" => left.id}),
      delete_write(Label, left)
    ]

    assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes), server())

    assert EntityOperations.get(Label, left.id) == nil
    assert linked_label_ids(cleared.id) == []
    assert linked_label_ids(moved.id) == [target.id]
  end

  test "deletes the target an earlier old batch cleared a to-one widened since off" do
    stand_widen()

    task = create_task()
    label = DB.create!(Label.new())
    :ok = EntityOperations.add_relationship(Task, task.id, :labels, label.id)

    clear = update_write(task, %{"tags_id" => nil}, old_data: %{"tags_id" => label.id})

    assert {:ok, %{"status" => "confirmed"}} = run(envelope([clear]), server())

    assert {:ok, %{"status" => "confirmed"}} =
             run(envelope([delete_write(Label, label)]), server())

    assert EntityOperations.get(Label, label.id) == nil
  end

  test "lands only the last target of an old batch setting a to-one widened since over and over" do
    stand_widen()

    task = create_task()
    [first, second, last] = for _index <- 1..3, do: DB.create!(Label.new())

    # The first update sets a reference that was nil, and moves nothing.
    writes = [
      update_write(task, %{"tags_id" => first.id}, old_data: %{"tags_id" => nil}),
      update_write(task, %{"tags_id" => second.id}, old_data: %{"tags_id" => first.id}),
      update_write(task, %{"tags_id" => second.id}, old_data: %{"tags_id" => second.id}),
      update_write(task, %{"tags_id" => last.id}, old_data: %{"tags_id" => second.id})
    ]

    assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes), server())
    assert linked_label_ids(task.id) == [last.id]
  end

  test "removes nothing when the previous target of a to-one widened since was moved off already" do
    stand_widen()

    task = create_task()
    newer = DB.create!(Label.new())
    stale = DB.create!(Label.new())
    :ok = EntityOperations.add_relationship(Task, task.id, :labels, newer.id)

    write = update_write(task, %{"tags_id" => nil}, old_data: %{"tags_id" => stale.id})

    assert {:ok, %{"status" => "confirmed"}} = run(envelope([write]), server())
    assert linked_label_ids(task.id) == [newer.id]
  end

  # Other saves' effects on the same links, one of each kind, are none of the batch's.
  test "drops an old pick or clear of a to-one widened since that changed no link" do
    stand_widen()

    task = create_task()
    [held, other, gone] = for _index <- 1..3, do: DB.create!(Label.new())

    for label <- [held, other, gone] do
      :ok = EntityOperations.add_relationship(Task, task.id, :labels, label.id)
    end

    :ok = EntityOperations.delete_relationship(Task, task.id, :labels, gone.id)

    writes = [
      update_write(task, %{"stage" => "review", "tags_id" => held.id}),
      update_write(task, %{"tags_id" => held.id}, old_data: %{"tags_id" => gone.id}),
      update_write(task, %{"tags_id" => nil}, old_data: %{"tags_id" => gone.id})
    ]

    for {write, target_id} <- Enum.zip(writes, [held.id, held.id, nil]) do
      raw = envelope([write])

      answer =
        {:ok,
         %{
           "status" => "confirmed",
           "overridden_values" => %{"0" => %{"tags_id" => target_id}},
           "replacement_values" => %{}
         }}

      assert run(raw, server()) == answer
      assert run(raw, server()) == answer
    end

    assert EntityOperations.get(Task, task.id).phase == "review"
    assert linked_label_ids(task.id) == Enum.sort([held.id, other.id])
  end

  test "drops an old clear of a to-one widened since that was clear before" do
    stand_widen()

    task = create_task()
    [held, gone] = for _index <- 1..2, do: DB.create!(Label.new())

    for label <- [held, gone] do
      :ok = EntityOperations.add_relationship(Task, task.id, :labels, label.id)
    end

    :ok = EntityOperations.delete_relationship(Task, task.id, :labels, gone.id)

    cleared = update_write(task, %{"tags_id" => nil}, old_data: %{"tags_id" => nil})

    batches = [
      [cleared],
      [
        update_write(task, %{"stage" => "review", "tags_id" => nil},
          old_data: %{"tags_id" => nil}
        )
      ],
      # The first clear changes no link either.
      [update_write(task, %{"tags_id" => nil}, old_data: %{"tags_id" => gone.id}), cleared]
    ]

    for writes <- batches do
      raw = envelope(writes)

      overridden_values =
        for index <- 0..(length(writes) - 1),
            into: %{},
            do: {Integer.to_string(index), %{"tags_id" => nil}}

      answer =
        {:ok,
         %{
           "status" => "confirmed",
           "overridden_values" => overridden_values,
           "replacement_values" => %{}
         }}

      assert run(raw, server()) == answer
      assert run(raw, server()) == answer
    end

    assert EntityOperations.get(Task, task.id).phase == "review"
    assert linked_label_ids(task.id) == [held.id]
  end

  test "drops no old pick or clear of a to-one widened since that changed a link" do
    stand_widen()

    task = create_task()
    [held, previous, added] = for _index <- 1..3, do: DB.create!(Label.new())

    for label <- [held, previous] do
      :ok = EntityOperations.add_relationship(Task, task.id, :labels, label.id)
    end

    # The labels linked after each write stand next to it.
    writes = [
      # Adds no link, but removes one.
      {update_write(task, %{"tags_id" => held.id}, old_data: %{"tags_id" => previous.id}),
       [held.id]},
      # Removes no link, but adds one.
      {update_write(task, %{"tags_id" => added.id}, old_data: %{"tags_id" => previous.id}),
       Enum.sort([added.id, held.id])},
      {update_write(task, %{"tags_id" => nil}, old_data: %{"tags_id" => added.id}), [held.id]}
    ]

    for {write, label_ids} <- writes do
      assert run(envelope([write]), server()) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{},
                  "replacement_values" => %{}
                }}

      assert linked_label_ids(task.id) == label_ids
    end
  end

  test "drops an old pick that changed no link only on the row the batch changed none of" do
    stand_widen()

    [moved, unmoved] = for _index <- 1..2, do: create_task()
    [held, other, added] = for _index <- 1..3, do: DB.create!(Label.new())

    # A task with several labels gives the tab no one label, so no pick is one sent back unchanged.
    for task <- [moved, unmoved], label <- [held, other] do
      :ok = EntityOperations.add_relationship(Task, task.id, :labels, label.id)
    end

    writes = [
      update_write(moved, %{"tags_id" => held.id}),
      update_write(moved, %{"tags_id" => added.id}),
      update_write(unmoved, %{"tags_id" => held.id})
    ]

    assert run(envelope(writes), server()) ==
             {:ok,
              %{
                "status" => "confirmed",
                "overridden_values" => %{"2" => %{"tags_id" => held.id}},
                "replacement_values" => %{}
              }}

    assert linked_label_ids(moved.id) == Enum.sort([added.id, held.id, other.id])
    assert linked_label_ids(unmoved.id) == Enum.sort([held.id, other.id])
  end

  test "takes no attribute called relationship for a changed link of an old pick" do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :create_entity_type, entity_type: Place},
         %{op: :create_entity_type, entity_type: Tour},
         %{op: :add_attribute, entity_type: Tour, name: :relationship, type: :string, opts: []},
         %{op: :add_relationship, entity_type: Tour, name: :places, type: Place, opts: []}
       ],
       [%{op: :update_relationship, entity_type: Tour, name: :places, changes: [type: [Place]]}]}
    )

    tour = DB.create!(Tour.new())

    # A tour with several places gives the tab no one place, so the pick isn't one sent back unchanged.
    [place, _other] =
      for street <- ["Quay", "Pier"] do
        place =
          [street: street]
          |> Place.new()
          |> DB.create!()

        :ok = EntityOperations.add_relationship(Tour, tour.id, :places, place.id)

        place
      end

    write =
      tour
      |> update_write(%{"places_id" => place.id, "relationship" => "places"})
      |> Map.put("entity_type", inspect(Tour))

    assert run(envelope([write]), server()) ==
             {:ok,
              %{
                "status" => "confirmed",
                "overridden_values" => %{"0" => %{"places_id" => place.id}},
                "replacement_values" => %{}
              }}

    assert EntityOperations.get(Tour, tour.id).relationship == "places"
  end

  test "leaves out an old update's clear of a to-one widened since not saying what it was" do
    stand_widen()

    task = create_task()
    label = DB.create!(Label.new())
    :ok = EntityOperations.add_relationship(Task, task.id, :labels, label.id)

    assert {:ok,
            %{
              "status" => "confirmed",
              "overridden_values" => %{"0" => %{"tags_id" => nil}},
              "untranslated_values" => %{"0" => %{"tags_id" => nil}}
            }} = run(envelope([update_write(task, %{"tags_id" => nil})]), server())

    assert linked_label_ids(task.id) == [label.id]
  end

  test "moves the link of a to-one widened since of an old update whose other values lose" do
    stand_widen()

    task = create_task()
    previous = DB.create!(Label.new())
    target = DB.create!(Label.new())
    :ok = EntityOperations.add_relationship(Task, task.id, :labels, previous.id)

    seen = task.__meta__.revisions.phase
    newer = seen + 1_000_000
    set_revisions(Task, task.id, %{"phase" => newer})

    write =
      update_write(task, %{"stage" => "review", "tags_id" => target.id},
        base_revisions: %{"stage" => seen},
        stamp: newer - 1,
        old_data: %{"tags_id" => previous.id}
      )

    assert {:ok,
            %{"status" => "confirmed", "overridden_values" => %{"0" => %{"stage" => "review"}}}} =
             run(envelope([write]), server())

    assert EntityOperations.get(Task, task.id).phase == "draft"
    assert linked_label_ids(task.id) == [target.id]
  end

  test "judges the removal of an old update's previous target together with the rest of its call" do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :create_entity_type, entity_type: Room},
         %{op: :add_relationship, entity_type: Room, name: :owner, type: Module14, opts: []},
         %{op: :add_relationship, entity_type: Room, name: :tags, type: Tag, opts: []}
       ], [%{op: :update_relationship, entity_type: Room, name: :tags, changes: [type: [Tag]]}]}
    )

    owner = create_user("owner@example.com")
    heir = create_user("heir@example.com")

    tag =
      [token: "t"]
      |> Tag.new()
      |> DB.create!()

    # Only its owner may update an archived room.
    room =
      [archived: true, owner_id: owner.id]
      |> Room.new()
      |> DB.create!()

    :ok = EntityOperations.add_relationship(Room, room.id, :tags, tag.id)

    write = %{
      update_write(room, %{"owner_id" => heir.id, "tags_id" => nil},
        old_data: %{"owner_id" => owner.id, "tags_id" => tag.id}
      )
      | "entity_type" => inspect(Room)
    }

    assert {:ok, %{"status" => "rejected", "rejection_write_index" => 0}} =
             run(envelope([write]), server(heir.id))

    assert EntityOperations.get(Room, room.id).owner_id == owner.id
    assert linked_ids(Room, :tags, room.id) == [tag.id]

    assert {:ok, %{"status" => "confirmed"}} = run(envelope([write]), server(owner.id))

    assert EntityOperations.get(Room, room.id).owner_id == heir.id
    assert linked_ids(Room, :tags, room.id) == []
  end

  test "answers nothing left out for an old create not setting a to-one widened since" do
    stand_widen()

    write = create_write(%{"stage" => "draft", "tags_id" => nil})

    refute capture_log(fn ->
             assert {:ok, answer} = run(envelope([write]), server())
             refute Map.has_key?(answer, "untranslated_values")
           end) =~ "tags_id"
  end

  # The fixture's update rule asks for a blocked label, so it would refuse this link.
  test "lands an old create's reference of a to-one widened since by its create rule alone" do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :create_entity_type, entity_type: Labelled},
         %{op: :add_attribute, entity_type: Labelled, name: :rule, type: :string, opts: []},
         %{op: :add_relationship, entity_type: Labelled, name: :labels, type: Label, opts: []}
       ],
       [
         %{
           op: :update_relationship,
           entity_type: Labelled,
           name: :labels,
           changes: [type: [Label]]
         }
       ]}
    )

    label = DB.create!(Label.new())
    id = Entity.generate_id()

    write = %{
      "op" => "create",
      "entity_type" => inspect(Labelled),
      "entity_id" => id,
      "new_data" => %{"labels_id" => label.id, "rule" => "none"},
      "stamp" => System.os_time(:microsecond)
    }

    assert run(envelope([write]), server()) ==
             {:ok,
              %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}}

    assert linked_ids(Labelled, :labels, id) == [label.id]
  end

  # The create rule wants a peer the batch creates itself, and the fill has the created row go first.
  test "judges an old create moved ahead by its create rule with the link to a row of its batch" do
    label =
      %{blocked: true}
      |> Label.new()
      |> DB.create!()

    parent = %{op: :add_relationship, entity_type: Labelled, type: Labelled, opts: []}

    widened = %{
      op: :update_relationship,
      entity_type: Labelled,
      name: :peers,
      changes: [type: [Labelled]]
    }

    # The to-one widened since, and the links the batch sends itself.
    for {peers_type, widening} <- [{Labelled, [widened]}, {[Labelled], []}] do
      Lens.reset_cache()

      stand_history(
        %{@old_version => @old_digest, @current_version => Model.digest()},
        {[
           %{op: :create_entity_type, entity_type: Labelled},
           %{op: :add_attribute, entity_type: Labelled, name: :name, type: :string, opts: []},
           %{op: :add_attribute, entity_type: Labelled, name: :rule, type: :string, opts: []},
           %{
             op: :add_relationship,
             entity_type: Labelled,
             name: :labels,
             type: [Label],
             opts: []
           },
           %{
             op: :add_relationship,
             entity_type: Labelled,
             name: :peers,
             type: peers_type,
             opts: []
           },
           Map.merge(parent, %{name: :about, opts: [optional: true]})
         ],
         [
           Map.merge(parent, %{
             line: 1,
             name: :parent,
             opts: [optional: true, backfill: %Value{term: {:name, [:about]}}]
           }),
           %{op: :delete_relationship, entity_type: Labelled, name: :about}
           | widening
         ]}
      )

      [awaiting_id, id, peer_id] = for _nth <- 1..3, do: Entity.generate_id()
      stamp = System.os_time(:microsecond)

      create = fn id, new_data ->
        typed_write("create", Labelled, id, new_data, stamp: stamp)
      end

      link = fn id, relationship, target_id ->
        %{
          "op" => "add_relationship",
          "entity_type" => inspect(Labelled),
          "entity_id" => id,
          "relationship" => relationship,
          "target_id" => target_id,
          "stamp" => stamp
        }
      end

      joined = &Map.put(&1, "same_call", true)
      awaiting = %{"name" => "awaiting", "rule" => "any"}
      labelled = link.(awaiting_id, "labels", label.id)
      awaiting_link = joined.(labelled)
      peer = create.(peer_id, %{"name" => "peer", "rule" => "all"})
      created = create.(id, %{"name" => "created", "rule" => "peers"})
      peer_link = link.(id, "peers", peer_id)

      # With the link left behind, the rule sees no peer.
      left_behind = [
        created,
        create.(awaiting_id, Map.put(awaiting, "parent_id", id)),
        awaiting_link,
        peer,
        peer_link
      ]

      assert {:ok, %{"status" => "rejected", "rejection_write_index" => 0}} =
               run(envelope(left_behind, data_model_digest: Model.digest()), server())

      call =
        if widening == [],
          do: [created, joined.(peer_link)],
          else: [put_in(created, ["new_data", "peers_id"], peer_id)]

      set =
        typed_write("update", Labelled, awaiting_id, %{"about_id" => id}, stamp: stamp + 1)

      writes = Enum.concat([[create.(awaiting_id, awaiting), awaiting_link, peer], call, [set]])

      assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes), server())
      assert linked_ids(Labelled, :peers, id) == [peer_id]
      assert EntityOperations.get(Labelled, awaiting_id).parent_id == id

      # The fill has the peer itself name the created row, which it can do without until both are there.
      [circled_id, circled_peer_id] = for _nth <- 1..2, do: Entity.generate_id()

      circled_peer = create.(circled_peer_id, %{"name" => "peer", "rule" => "any"})
      circled_labelled = link.(circled_peer_id, "labels", label.id)
      circled_label = joined.(circled_labelled)
      circled = create.(circled_id, %{"name" => "created", "rule" => "peers"})

      circled_link = link.(circled_id, "peers", circled_peer_id)

      circled_call =
        if widening == [],
          do: [circled, joined.(circled_link)],
          else: [put_in(circled, ["new_data", "peers_id"], circled_peer_id)]

      circled_set =
        typed_write("update", Labelled, circled_peer_id, %{"about_id" => circled_id},
          stamp: stamp + 1
        )

      circled_writes = Enum.concat([[circled_peer, circled_label], circled_call, [circled_set]])

      assert {:ok, %{"status" => "confirmed"}} = run(envelope(circled_writes), server())
      assert linked_ids(Labelled, :peers, circled_id) == [circled_peer_id]
      assert EntityOperations.get(Labelled, circled_peer_id).parent_id == circled_id
    end
  end

  test "refuses an old update whose reference of a to-one widened since its policy refuses" do
    stand_widen()

    task = create_task()

    blocked =
      [blocked: true]
      |> Label.new()
      |> DB.create!()

    writes = [
      update_write(task, %{"stage" => "review"}),
      update_write(task, %{"stage" => "done", "tags_id" => blocked.id}),
      update_write(task, %{"stage" => "signed"})
    ]

    assert {:ok, %{"status" => "rejected", "rejection_write_index" => 1}} =
             run(envelope(writes), server())

    assert EntityOperations.get(Task, task.id).phase == "draft"
    assert linked_label_ids(task.id) == []
  end

  test "answers the writes after a link's at the places they had" do
    stand_widen()

    task = create_task()
    label = DB.create!(Label.new())

    writes = [
      update_write(task, %{"stage" => "review", "tags_id" => label.id}),
      update_write(task, %{"signed_by" => "far too long a name"})
    ]

    assert {:ok, %{"status" => "rejected", "rejection_write_index" => 1}} =
             run(envelope(writes), server())
  end

  test "refuses a malformed reference of a to-one widened since, naming the field it was set by" do
    stand_widen()

    task = create_task()

    writes = [
      update_write(task, %{"tags_id" => "nope"}),
      update_write(task, %{"tags_id" => nil}, old_data: %{"tags_id" => "nope"})
    ]

    for write <- writes do
      answer = run(envelope([write]), server())

      # Built after the run, as the refusal can't count on any module naming the old field's atom.
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      field = :"#{@widened}_id"

      assert answer == rejected(0, %{field => [{:type, :id}]})
    end
  end

  test "refuses a malformed previous target of a to-one widened since" do
    stand_widen()

    task = create_task()

    for old_data <- [5, "nope", %{"tags_id" => 5}, %{"stage" => "x"}, %{"nope" => nil}] do
      write = update_write(task, %{"stage" => "review", "tags_id" => nil}, old_data: old_data)

      assert {:ok,
              %{
                "status" => "rejected",
                "rejection_reason" => reason,
                "rejection_write_index" => 0
              }} =
               run(envelope([write]), server())

      assert reason =~ "untranslatable"
    end

    assert EntityOperations.get(Task, task.id).phase == "draft"
  end

  test "still refuses a batch built against a model the history can't place" do
    replica_id = UUID.uuid4()
    task = create_task()

    raw =
      envelope([update_write(task, %{"phase" => "x"})],
        replica_id: replica_id,
        data_model_digest: "fedcba9876543210fedcba9876543210"
      )

    assert run(raw, server()) == rejected(nil, :unknown_data_model)
    assert Record.find(replica_id, 1, raw["batch_id"]) == nil
  end

  test "answers an old batch whose replica id is malformed with what is wrong" do
    task = create_task()
    write = update_write(task, %{"stage" => "review"})

    assert run(envelope([write], replica_id: Entity.generate_id()), server()) ==
             {:invalid, "replica_id must be a lowercase UUID"}

    assert EntityOperations.get(Task, task.id).phase == "draft"
  end

  # A write of a deleted type is refused before the batch is parsed, so only the header is parsed.
  test "answers an old batch of a deleted type whose replica id is malformed with what is wrong" do
    stand_deletes()

    create = %{
      "op" => "create",
      "entity_type" => inspect(@old_gone),
      "entity_id" => Entity.generate_id(),
      "new_data" => %{},
      "stamp" => System.os_time(:microsecond)
    }

    assert run(envelope([create]), server()) == rejected(0, :deleted_entity_type)

    assert run(envelope([create], replica_id: Entity.generate_id()), server()) ==
             {:invalid, "replica_id must be a lowercase UUID"}
  end

  test "refuses an old write by a current constraint, naming the field as the write spelled it" do
    task = create_task()
    long = "far too long a name"

    {:error, violations} = Entity.validate(Task, %{signer: long})

    writes = [
      update_write(task, %{"stage" => "review"}),
      update_write(task, %{"signed_by" => long})
    ]

    assert run(envelope(writes), server()) ==
             rejected(1, %{signed_by: Map.fetch!(violations, :signer)})

    assert EntityOperations.get(Task, task.id).phase == "draft"
  end

  test "judges an old write's permission on the write it translates to" do
    task = create_task(%{count: 0})

    assert {:ok, %{"status" => "rejected", "rejection_write_index" => 0}} =
             run(envelope([update_write(task, %{"tally" => 50})]), server())

    assert {:ok, %{"status" => "confirmed"}} =
             run(envelope([update_write(task, %{"tally" => 5})]), server())

    assert EntityOperations.get(Task, task.id).count == 5
  end

  test "answers a resent old batch from its record" do
    task = create_task()
    seen = task.__meta__.revisions.phase
    newer = seen + 1_000_000

    set_revisions(Task, task.id, %{"phase" => newer})

    write =
      update_write(task, %{"stage" => "review"},
        base_revisions: %{"stage" => seen},
        stamp: newer - 1
      )

    batch = envelope([write])

    assert {:ok, %{"overridden_values" => %{"0" => _lost}}} = first = run(batch, server())

    # The record keeps the answer as the rewritten writes got it.
    assert %{"overridden_values" => %{"0" => %{"phase" => "review"}}} =
             Record.find(batch["replica_id"], 1, batch["batch_id"]).result

    assert run(batch, server()) == first
  end

  test "answers an old batch resent under another replica from its record" do
    task = create_task()
    batch = envelope([update_write(task, %{"stage" => "review"})])

    assert {:ok, %{"status" => "confirmed"} = first} = run(batch, server())

    resent = %{batch | "replica_id" => UUID.uuid4(), "seq" => 2}

    assert run(resent, server()) == {:ok, Map.put(first, "other_replica", true)}
  end

  test "refuses an old batch under a number another batch of its replica has" do
    task = create_task()
    batch = envelope([update_write(task, %{"stage" => "review"})])

    assert {:ok, %{"status" => "confirmed"}} = run(batch, server())

    assert run(%{batch | "batch_id" => Entity.generate_id()}, server()) ==
             rejected(nil, :seq_taken)
  end

  test "refuses an old write for its clock at its place in the batch as sent" do
    task = create_task()
    ahead = (System.os_time(:millisecond) + 1_000) * 1000
    batch = envelope([update_write(task, %{"stage" => "review"}, stamp: ahead)])

    assert run(batch, server(), clock_allowance_ms: -30_000) == rejected(0, :invalid_stamp)
  end

  # The batch's point has `first` as the text a note's and a board's title were split from, and the
  # file after it renames it, fills the given fields of the type from it and then deletes it.
  defp stand_dropped_fills(entity_type, fills) do
    Lens.reset_cache()

    filled =
      for {name, term} <- fills do
        %{
          op: :add_attribute,
          entity_type: entity_type,
          line: 1,
          name: name,
          type: :string,
          opts: [optional: true, backfill: %Value{term: term}]
        }
      end

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :create_entity_type, entity_type: Board},
         %{op: :add_attribute, entity_type: Board, name: :first, type: :string, opts: []},
         %{op: :add_attribute, entity_type: @old_note, name: :first, type: :string, opts: []},
         %{op: :add_attribute, entity_type: @old_note, name: :b, type: :string, opts: []}
       ],
       Enum.concat([
         [%{op: :rename_attribute, entity_type: entity_type, from: :first, to: :lead}],
         filled,
         [%{op: :delete_attribute, entity_type: entity_type, name: :lead}]
       ])}
    )
  end

  # The answer to an old update of a row whose given fields a newer edit set, and to a resend of it.
  defp overridden_values(entity_type, row, newer, new_data) do
    stamp = stamp_above(row)

    set_revisions(entity_type, row.id, Map.new(newer, &{&1, stamp + 1_000_000}))

    label = if entity_type == Note, do: @old_note, else: entity_type
    batch = envelope([typed_write("update", label, row.id, new_data, stamp: stamp)])

    {answer, _log} =
      with_log(fn ->
        assert {:ok, %{"status" => "confirmed"}} = answer = run(batch, server())
        assert run(batch, server()) == answer

        record_under_earlier_model(batch["replica_id"])

        assert {:ok, %{"overridden_values" => overridden_values}} = run(batch, server())
        assert overridden_values == elem(answer, 1)["overridden_values"]

        elem(answer, 1)
      end)

    assert answer["untranslated_values"] == nil

    answer["overridden_values"]
  end

  test "answers a lost value a fill gave an old update by the value it was made from" do
    term = {:concat, [name: [:lead], value: "!"]}

    # A user who may read the row, and one who may only update it.
    stand_dropped_fills(Note, title: term)
    note = create_note(%{title: "newer"})

    assert overridden_values(Note, note, ["title"], %{"first" => "old"}) == %{
             "0" => %{"first" => "old"}
           }

    assert EntityOperations.get(Note, note.id).title == "newer"

    stand_dropped_fills(Board, title: term)

    board =
      %{title: "newer"}
      |> Board.new()
      |> DB.create!()

    assert overridden_values(Board, board, ["title"], %{"first" => "old"}) ==
             %{"0" => %{"first" => "old"}}
  end

  test "answers no value of an old update something made from it landed of" do
    stand_dropped_fills(Note, title: {:name, [:lead]}, a: {:name, [:lead]})

    new_data = %{"first" => "old"}

    one = create_note(%{title: "newer"})
    assert overridden_values(Note, one, ["title"], new_data) == %{}

    both = create_note(%{a: "newer", title: "newer"})
    assert overridden_values(Note, both, ["a", "title"], new_data) == %{"0" => new_data}

    none = create_note(%{a: "x"})
    assert overridden_values(Note, none, [], new_data) == %{}
  end

  test "answers a value of an old update a fill read only once the field it was sent under is lost" do
    stand_dropped_fills(Note, title: {:concat, [name: [:lead], name: [:b]]})

    new_data = %{"first" => "old", "b" => "B"}

    standing = create_note(%{b: "newer", title: "newer"})
    assert overridden_values(Note, standing, ["title"], new_data) == %{"0" => %{"first" => "old"}}

    lost = create_note(%{b: "newer", title: "newer"})
    assert overridden_values(Note, lost, ["b", "title"], new_data) == %{"0" => new_data}

    landed = create_note(%{b: "newer"})
    assert overridden_values(Note, landed, ["b"], new_data) == %{"0" => %{"b" => "B"}}
  end

  test "answers a value of an old update through a field filled from one filled from it" do
    stand_dropped_fills(Note,
      title: {:name, [:lead]},
      a: {:concat, [name: [:title], name: [:lead]]}
    )

    new_data = %{"first" => "old"}

    note = create_note(%{a: "newer", title: "newer"})
    assert overridden_values(Note, note, ["title"], new_data) == %{}

    both = create_note(%{a: "newer", title: "newer"})
    assert overridden_values(Note, both, ["a", "title"], new_data) == %{"0" => new_data}
  end

  test "answers a resent old batch from its record after a further deploy" do
    task = create_task()
    batch = envelope([update_write(task, %{"stage" => "review"})])

    assert {:ok, %{"status" => "confirmed"}} = first = run(batch, server())

    DB.update!(Task, task.id, %{phase: "moved on"})

    # The history no longer places the batch's model.
    Lens.reset_cache()
    stand_history(%{@current_version => Model.digest()})

    assert run(batch, server()) == first
    assert EntityOperations.get(Task, task.id).phase == "moved on"
  end

  # The running model can't change under a test, so the record is made to say it was taken under
  # an earlier one.
  test "leaves out the rows of a resent old batch's answer recorded under an earlier model" do
    task = create_task()
    seen = task.__meta__.revisions.phase
    newer = seen + 1_000_000

    set_revisions(Task, task.id, %{"phase" => newer})

    write =
      update_write(task, %{"stage" => "review"},
        base_revisions: %{"stage" => seen},
        stamp: newer - 1
      )

    batch = envelope([write])

    assert {:ok, %{"replacement_values" => %{"0" => _row}} = first} = run(batch, server())

    record_under_earlier_model(batch["replica_id"])

    assert run(batch, server()) == {:ok, %{first | "replacement_values" => %{}}}
  end

  # A node on a newer model rewrote the batch and recorded its answer, and a node whose model the
  # batch was built against finds that record: its rows are spelled in the newer model's names. One
  # model can't stand for both nodes, so only the rows are asserted on.
  test "leaves out the rows of a rewritten answer recorded under another model for a current batch" do
    task = create_task()
    seen = task.__meta__.revisions.phase
    newer = seen + 1_000_000

    set_revisions(Task, task.id, %{"phase" => newer})

    write =
      update_write(task, %{"stage" => "review"},
        base_revisions: %{"stage" => seen},
        stamp: newer - 1
      )

    batch = envelope([write])

    assert {:ok, %{"replacement_values" => %{"0" => _row}}} = run(batch, server())

    record_under_earlier_model(batch["replica_id"])

    current = %{
      batch
      | "data_model_digest" => Model.digest(),
        "writes" => [
          %{write | "new_data" => %{"phase" => "review"}, "base_revisions" => %{"phase" => seen}}
        ]
    }

    assert {:ok, %{"status" => "confirmed", "replacement_values" => replacement_values}} =
             run(current, server())

    assert replacement_values == %{}
  end

  test "reads a grant again for a resent old batch whose answer its own model recorded" do
    member = create_user("native-member@example.com")
    user = create_user("native-user@example.com")
    resource = DB.create!(Shared.new())

    Auth.grant_role(member, :member, resource)
    Auth.grant_role(user, :member, resource)

    id = RoleGrant.derive_id(user.id, Shared, resource.id, :member)

    write = %{
      "op" => "create",
      "entity_type" => inspect(RoleGrant),
      "entity_id" => id,
      "new_data" => %{
        "entity_id" => resource.id,
        "entity_type" => inspect(Shared),
        "role" => "member",
        "user_id" => user.id
      },
      "stamp" => System.os_time(:microsecond)
    }

    # Answered by a node running the model the batch was built against: the grant is held already.
    batch = envelope([write], data_model_digest: Model.digest())

    assert {:ok, %{"replacement_values" => %{"0" => %{"id" => ^id}}}} =
             run(batch, server(member.id))

    Auth.revoke_role(user, :member, resource)

    assert {:ok, %{"replacement_values" => %{"0" => %{"$withheld" => true}}}} =
             run(%{batch | "data_model_digest" => @old_client_digest}, server(member.id))
  end

  # The running build's digest names its migration files with its model, so a tab of the build
  # resending a batch is answered as one of the build, whose writes are read as they arrived.
  test "answers a grant made again since for a resent revocation of a build whose migrations make its digest" do
    on_exit(&History.reset_cache/0)

    client_digest = History.client_digest(Model.digest(), [@old_version, @current_version])
    :persistent_term.put({History, :client_digest, Model.digest()}, client_digest)

    member = create_user("client-digest-revoke-member@example.com")
    user = create_user("client-digest-revoke-user@example.com")
    resource = DB.create!(Shared.new())

    Auth.grant_role(member, :member, resource)
    Auth.grant_role(user, :member, resource)

    id = RoleGrant.derive_id(user.id, Shared, resource.id, :member)
    grant = EntityOperations.get(RoleGrant, id)

    write = %{
      "op" => "delete",
      "entity_type" => inspect(RoleGrant),
      "entity_id" => id,
      "old_data" => %{
        "entity_id" => resource.id,
        "entity_type" => inspect(Shared),
        "role" => "member",
        "user_id" => user.id
      },
      "stamp" => stamp_above(grant)
    }

    batch = envelope([write], data_model_digest: client_digest)

    assert {:ok, %{"status" => "confirmed", "replacement_values" => %{}}} =
             run(batch, server(member.id))

    Auth.grant_role(user, :member, resource)

    assert {:ok, %{"replacement_values" => %{"0" => row}}} = run(batch, server(member.id))

    assert row["id"] == id
    assert row["role"] == "member"
  end

  test "answers a grant made again since for a resent old revocation its own model recorded" do
    member = create_user("native-revoke-member@example.com")
    user = create_user("native-revoke-user@example.com")
    resource = DB.create!(Shared.new())

    Auth.grant_role(member, :member, resource)
    Auth.grant_role(user, :member, resource)

    id = RoleGrant.derive_id(user.id, Shared, resource.id, :member)
    grant = EntityOperations.get(RoleGrant, id)

    write = %{
      "op" => "delete",
      "entity_type" => inspect(RoleGrant),
      "entity_id" => id,
      "old_data" => %{
        "entity_id" => resource.id,
        "entity_type" => inspect(Shared),
        "role" => "member",
        "user_id" => user.id
      },
      "stamp" => stamp_above(grant)
    }

    # Answered by a node running the model the batch was built against.
    batch = envelope([write], data_model_digest: Model.digest())

    assert {:ok, %{"status" => "confirmed", "replacement_values" => replacement_values}} =
             run(batch, server(member.id))

    assert replacement_values == %{}
    assert EntityOperations.get(RoleGrant, id) == nil

    Auth.grant_role(user, :member, resource)

    # The resend as the old tab spells it: under the labels its model had and the id they derive.
    resend = %{
      batch
      | "data_model_digest" => @old_client_digest,
        "writes" => [old_grant("delete", user.id, resource, :associate)]
    }

    assert {:ok, %{"replacement_values" => %{"0" => row}}} = run(resend, server(member.id))

    assert row["id"] == id
    assert row["user_id"] == user.id
    assert row["entity_type"] == inspect(@old_shared)
    assert row["role"] == "associate"
  end

  test "keeps a withheld row in a resent old batch's answer recorded under an earlier model" do
    task = create_task()
    batch = envelope([update_write(task, %{"stage" => "review"})])

    assert {:ok, %{"status" => "confirmed"} = first} = run(batch, server())

    record_under_earlier_model(batch["replica_id"], %{"0" => %{"$withheld" => true}})

    assert run(batch, server()) ==
             {:ok, %{first | "replacement_values" => %{"0" => %{"$withheld" => true}}}}
  end

  test "refuses an old batch resent by another session" do
    task = create_task()
    batch = envelope([update_write(task, %{"stage" => "review"})])

    assert {:ok, %{"status" => "confirmed"}} = run(batch, server())

    assert run(batch, server(Entity.generate_id())) == rejected(nil, :taken_by_another_actor)
  end

  test "refuses an old write the parse refuses once translated, under the write's own place" do
    user =
      %{email: "old-build@example.com"}
      |> Module14.new()
      |> DB.create!()

    task = create_task()

    writes = [
      update_write(task, %{"stage" => "review"}),
      update_write(task, %{"stage" => 5})
    ]

    raw = envelope(writes)

    assert run(raw, server(user.id)) ==
             rejected(1, {:untranslatable, ~s(write 1: "phase" is not a valid string)})

    # Kept as it arrived, in the names it spelled.
    assert recorded_writes(raw["replica_id"]) == raw["writes"]

    # A history that no longer places the batch's model, so only the record can answer the same.
    Lens.reset_cache()
    stand_history(%{@current_version => Model.digest()})

    assert run(raw, server(user.id)) ==
             rejected(1, {:untranslatable, ~s(write 1: "phase" is not a valid string)})
  end

  # The batch's point has a trip's `street`, `city` and `author`, and the file after it moves them to a
  # place of its own, given the options of its to-one and the members of the place made from others. What
  # old clients get of the fields moved is left unsaid when the move isn't served.
  defp stand_place_move(opts \\ []) do
    Lens.reset_cache()

    given =
      Keyword.merge(
        [street: {:name, [:street]}, city: {:name, [:city]}, author: {:name, [:author]}],
        Keyword.get(opts, :given, [])
      )

    old_value = fn path ->
      if Keyword.get(opts, :served, true),
        do: %{opts: [old_clients_get: %Value{term: {:name, path}}]},
        else: %{}
    end

    to_one = fn entity, name, type ->
      %{
        op: :add_relationship,
        entity_type: entity,
        name: name,
        opts: [optional: true],
        type: type
      }
    end

    text = fn entity, name, opts ->
      %{op: :add_attribute, entity_type: entity, name: name, opts: opts, type: :string}
    end

    delete = fn kind, name, path ->
      Map.merge(%{op: kind, entity_type: Trip, line: 2, name: name}, old_value.(path))
    end

    added = [
      %{op: :create_entity_type, entity_type: Module14},
      text.(Module14, :email, []),
      %{op: :create_entity_type, entity_type: Trip},
      text.(Trip, :street, optional: true),
      text.(Trip, :city, optional: true),
      text.(Trip, :title, optional: true),
      to_one.(Trip, :author, Module14)
    ]

    moved = [
      %{op: :create_entity_type, entity_type: Place},
      text.(Place, :street, []),
      text.(Place, :city, optional: true),
      to_one.(Place, :author, Module14),
      to_one.(Place, :trip, Trip),
      %{
        op: :add_relationship,
        entity_type: Trip,
        line: 1,
        name: :place,
        opts: [
          {:backfill, %Value{term: {:create, given}}}
          | Keyword.get(opts, :place, optional: true)
        ],
        type: Place
      },
      delete.(:delete_attribute, :street, [:place, :street]),
      delete.(:delete_attribute, :city, [:place, :city]),
      delete.(:delete_relationship, :author, [:place, :author])
    ]

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {added, moved ++ Keyword.get(opts, :after, [])}
    )
  end

  defp trip_create(new_data), do: typed_write("create", Trip, Entity.generate_id(), new_data)

  defp places, do: DB.read(Place)

  test "makes the place an old create's fields moved to, whether or not its tab had to reload" do
    user = create_user("old-place@example.com")

    for {served, place} <- [{true, [optional: true]}, {true, []}, {false, [optional: true]}] do
      stand_place_move(place: place, served: served)

      write =
        trip_create(%{
          "author_id" => user.id,
          "city" => "Oslo",
          "street" => "Main",
          "title" => "Fjords"
        })

      assert run(envelope([write]), server(user.id)) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{},
                  "replacement_values" => %{}
                }}

      assert %Trip{place_id: place_id, title: "Fjords"} =
               EntityOperations.get(Trip, write["entity_id"])

      assert %Place{city: "Oslo", street: "Main", trip_id: nil} =
               place = EntityOperations.get(Place, place_id)

      assert place.author_id == user.id
    end
  end

  test "makes no place of an old create whose moved fields are nil" do
    stand_place_move()

    write = trip_create(%{"street" => nil, "title" => "Fjords"})

    assert {:ok, %{"status" => "confirmed"}} = run(envelope([write]), server())
    assert %Trip{place_id: nil, title: "Fjords"} = EntityOperations.get(Trip, write["entity_id"])
    assert places() == []
  end

  test "refuses an old create whose place its sender may not create, with the whole batch" do
    [user, other] = [create_user("place@example.com"), create_user("place-other@example.com")]

    stand_place_move()

    writes = [
      trip_create(%{"title" => "Plain"}),
      trip_create(%{"author_id" => user.id, "street" => "Main"})
    ]

    assert {:ok, %{"status" => "rejected", "rejection_write_index" => 1}} =
             run(envelope(writes), server(other.id))

    assert places() == []
    assert EntityOperations.get(Trip, hd(writes)["entity_id"]) == nil

    assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes), server(user.id))
    assert [%Place{street: "Main"}] = places()
  end

  test "refuses an old create by a constraint of its place, naming the field as the write spelled it" do
    stand_place_move(given: [city: {:name, [:street]}, street: {:name, [:city]}])

    long = "far too long a street"
    {:error, violations} = Entity.validate(Place, %{street: long})

    writes = [trip_create(%{}), trip_create(%{"city" => long})]

    assert run(envelope(writes), server()) ==
             rejected(1, %{city: Map.fetch!(violations, :street)})
  end

  test "makes no place missing what it requires, and refuses an old create requiring it" do
    write = trip_create(%{"city" => "Oslo", "title" => "Fjords"})

    stand_place_move(place: [])

    assert run(envelope([write]), server()) == rejected(0, :backfill_failed)

    stand_place_move()

    capture_log(fn ->
      assert {:ok, %{"status" => "confirmed"} = answer} = run(envelope([write]), server())
      assert answer["untranslated_values"] == %{"0" => %{"city" => "Oslo"}}
    end)

    assert %Trip{place_id: nil, title: "Fjords"} = EntityOperations.get(Trip, write["entity_id"])
    assert places() == []
  end

  test "makes the place naming an old create once the trip's own to-one is deleted" do
    stand_place_move(
      after: [%{op: :delete_relationship, entity_type: Trip, name: :place}],
      given: [trip_id: {:name, [:id]}],
      place: [],
      served: false
    )

    write = trip_create(%{"street" => "Main"})

    assert {:ok, %{"status" => "confirmed"} = answer} = run(envelope([write]), server())
    refute Map.has_key?(answer, "untranslated_values")

    assert %Trip{place_id: nil} = EntityOperations.get(Trip, write["entity_id"])
    assert [%Place{street: "Main", trip_id: trip_id}] = places()
    assert trip_id == write["entity_id"]
  end

  test "makes the place and the old create naming each other, when its sender may update it" do
    stand_place_move(given: [trip_id: {:name, [:id]}])

    write = trip_create(%{"street" => "Main", "title" => "open"})

    assert run(envelope([write]), server()) ==
             {:ok,
              %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}}

    assert [%Place{id: place_id, trip_id: trip_id}] = places()
    assert trip_id == write["entity_id"]
    assert EntityOperations.get(Trip, write["entity_id"]).place_id == place_id

    closed = trip_create(%{"street" => "Main"})

    assert {:ok, %{"status" => "rejected", "rejection_write_index" => 0}} =
             run(envelope([closed]), server())

    assert [%Place{id: ^place_id}] = places()
  end

  test "makes no second place of a resent old create" do
    stand_place_move()

    batch = envelope([trip_create(%{"street" => "Main"})])

    assert {:ok, %{"status" => "confirmed"}} = first = run(batch, server())
    assert run(batch, server()) == first
    assert [%Place{street: "Main"}] = places()
  end

  # The batch's point has a trip's `street`, and its `lead`, another trip, and `spot`, a place. The file after it
  # has the given ops.
  defp stand_trip_change(ops) do
    Lens.reset_cache()

    to_one = fn entity, name, type ->
      %{
        op: :add_relationship,
        entity_type: entity,
        name: name,
        opts: [optional: true],
        type: type
      }
    end

    text = fn entity, name, opts ->
      %{op: :add_attribute, entity_type: entity, name: name, opts: opts, type: :string}
    end

    added = [
      %{op: :create_entity_type, entity_type: Module14},
      text.(Module14, :email, []),
      %{op: :create_entity_type, entity_type: Place},
      %{op: :create_entity_type, entity_type: Trip},
      text.(Place, :street, []),
      text.(Place, :city, optional: true),
      to_one.(Place, :author, Module14),
      to_one.(Place, :trip, Trip),
      text.(Trip, :street, optional: true),
      text.(Trip, :title, optional: true),
      to_one.(Trip, :gate, Place),
      to_one.(Trip, :lead, Trip),
      to_one.(Trip, :spot, Place)
    ]

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {added, ops}
    )
  end

  defp add_trip_place(term) do
    %{
      op: :add_relationship,
      entity_type: Trip,
      line: 1,
      name: :place,
      opts: [backfill: %Value{term: term}, optional: true],
      type: Place
    }
  end

  defp delete_trip_relationship(name),
    do: %{op: :delete_relationship, entity_type: Trip, name: name}

  defp stand_spot_move do
    delete =
      :spot
      |> delete_trip_relationship()
      |> Map.merge(%{line: 2, opts: [old_clients_get: %Value{term: {:name, [:place]}}]})

    stand_trip_change([add_trip_place({:name, [:spot]}), delete])
  end

  defp place_create(new_data), do: typed_write("create", Place, Entity.generate_id(), new_data)

  # An update stamped above the given write, as a browser stamps a later one.
  defp trip_update(id, new_data, earlier),
    do: typed_write("update", Trip, id, new_data, stamp: earlier["stamp"] + 1)

  test "makes a place before the old create a backfill had name it, for a resent batch too" do
    stand_spot_move()

    trip = trip_create(%{"title" => "open"})
    place = place_create(%{"street" => "Main"})

    batch =
      envelope([
        trip_create(%{"title" => "Plain"}),
        trip,
        place,
        trip_update(trip["entity_id"], %{"spot_id" => place["entity_id"]}, place)
      ])

    confirmed =
      {:ok, %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}}

    assert run(batch, server()) == confirmed
    assert EntityOperations.get(Trip, trip["entity_id"]).place_id == place["entity_id"]

    assert run(batch, server()) == confirmed
    assert [%Place{street: "Main"}] = places()
  end

  test "makes a trip before the place made for an old create names it" do
    stand_trip_change([
      add_trip_place({:create, [street: {:name, [:street]}, trip: {:name, [:lead]}]}),
      %{op: :delete_attribute, entity_type: Trip, name: :street},
      delete_trip_relationship(:lead)
    ])

    trip = trip_create(%{"street" => "Main"})
    lead = trip_create(%{"title" => "Lead"})

    writes = [
      trip_create(%{"title" => "Plain"}),
      trip,
      lead,
      trip_update(trip["entity_id"], %{"lead_id" => lead["entity_id"]}, lead)
    ]

    assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes), server())

    assert [place] = Enum.filter(places(), &(&1.street == "Main"))
    assert place.trip_id == lead["entity_id"]
    assert EntityOperations.get(Trip, trip["entity_id"]).place_id == place.id
  end

  test "refuses old writes made in another order under the places they had" do
    stand_spot_move()

    user = create_user("moved-place@example.com")

    writes = fn title, place_data ->
      trip = trip_create(%{"title" => title})
      place = place_create(Map.put(place_data, "street", "Main"))

      [
        trip_create(%{"title" => "Plain"}),
        trip,
        place,
        trip_update(trip["entity_id"], %{"spot_id" => place["entity_id"]}, place)
      ]
    end

    assert {:ok, %{"status" => "rejected", "rejection_write_index" => 2}} =
             run(envelope(writes.("open", %{"author_id" => user.id})), server())

    assert {:ok, %{"status" => "rejected", "rejection_write_index" => 3}} =
             run(envelope(writes.("shut", %{})), server())

    assert places() == []
  end

  test "makes a place before the old update a backfill had name it" do
    stand_spot_move()

    trip =
      %{title: "open"}
      |> Trip.new()
      |> DB.create!()

    earlier =
      %{street: "Side"}
      |> Place.new()
      |> DB.create!()

    place = place_create(%{"street" => "Main"})
    first = trip_update(trip.id, %{"spot_id" => earlier.id}, %{"stamp" => stamp_above(trip)})

    writes = [first, place, trip_update(trip.id, %{"spot_id" => place["entity_id"]}, first)]

    assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes), server())
    assert EntityOperations.get(Trip, trip.id).place_id == place["entity_id"]
  end

  test "answers a grant made again since for a resent old batch its own model recorded in another order" do
    member = create_user("moved-revoke-member@example.com")
    user = create_user("moved-revoke-user@example.com")
    resource = DB.create!(Shared.new())

    Auth.grant_role(member, :member, resource)
    Auth.grant_role(user, :member, resource)

    id = RoleGrant.derive_id(user.id, Shared, resource.id, :member)
    grant = EntityOperations.get(RoleGrant, id)

    revocation = %{
      "op" => "delete",
      "entity_type" => inspect(RoleGrant),
      "entity_id" => id,
      "old_data" => %{
        "entity_id" => resource.id,
        "entity_type" => inspect(Shared),
        "role" => "member",
        "user_id" => user.id
      },
      "stamp" => stamp_above(grant)
    }

    trip = trip_create(%{"title" => "open"})
    place = place_create(%{"street" => "Main"})

    writes = fn revocation, field ->
      [
        trip,
        revocation,
        place,
        trip_update(trip["entity_id"], %{field => place["entity_id"]}, place)
      ]
    end

    # Answered by a node running the model the batch was built against.
    batch = envelope(writes.(revocation, "place_id"), data_model_digest: Model.digest())

    assert {:ok, %{"status" => "confirmed", "replacement_values" => replacement_values}} =
             run(batch, server(member.id))

    assert replacement_values == %{}

    Auth.grant_role(user, :member, resource)
    stand_spot_move()

    old_revocation = old_grant("delete", user.id, resource, :associate)

    resend = %{
      batch
      | "data_model_digest" => @old_client_digest,
        "writes" => writes.(old_revocation, "spot_id")
    }

    assert {:ok, %{"replacement_values" => %{"1" => %{"id" => ^id}}}} =
             run(resend, server(member.id))
  end

  test "answers a grant made again since for a resent old batch with another write that becomes two" do
    member = create_user("split-revoke-member@example.com")
    user = create_user("split-revoke-user@example.com")
    resource = DB.create!(Shared.new())
    task = create_task()
    label = DB.create!(Label.new())

    Auth.grant_role(member, :member, resource)
    Auth.grant_role(user, :member, resource)

    id = RoleGrant.derive_id(user.id, Shared, resource.id, :member)
    grant = EntityOperations.get(RoleGrant, id)

    revocation = %{
      "op" => "delete",
      "entity_type" => inspect(RoleGrant),
      "entity_id" => id,
      "old_data" => %{
        "entity_id" => resource.id,
        "entity_type" => inspect(Shared),
        "role" => "member",
        "user_id" => user.id
      },
      "stamp" => stamp_above(grant)
    }

    # Answered by a node running the model the batch was built against.
    writes = [update_write(task, %{"phase" => "review"}), revocation]
    native = envelope(writes, data_model_digest: Model.digest())

    assert {:ok, %{"status" => "confirmed", "replacement_values" => replacement_values}} =
             run(native, server(member.id))

    assert replacement_values == %{}

    Auth.grant_role(user, :member, resource)
    stand_widen()

    update = update_write(task, %{"stage" => "review", "tags_id" => label.id})

    resend = %{
      native
      | "data_model_digest" => @old_client_digest,
        "writes" => [update, revocation]
    }

    assert {:ok, %{"replacement_values" => %{"1" => %{"id" => ^id}} = resent}} =
             run(resend, server(member.id))

    assert map_size(resent) == 1
  end

  # The ops moving a trip's `street` to a required `place`, and those after them.
  defp require_trip_place(after_ops) do
    place_change = fn changes ->
      %{op: :update_relationship, changes: changes, entity_type: Trip, line: 1, name: :place}
    end

    create = %Value{term: {:create, [street: {:name, [:street]}]}}

    Enum.concat(
      [
        %{
          op: :add_relationship,
          entity_type: Trip,
          name: :place,
          opts: [optional: true],
          type: Place
        },
        place_change.(backfill: create, optional: false),
        %{op: :delete_attribute, entity_type: Trip, name: :street}
      ],
      Enum.map(after_ops, place_change)
    )
  end

  test "leaves over no place of an old create whose optional to-one is pointed at one made later" do
    stand_trip_change(require_trip_place([[optional: true]]))

    trip = trip_create(%{"street" => "Main", "title" => "open"})
    place = place_create(%{"street" => "Side"})

    writes = [
      trip,
      place,
      trip_update(trip["entity_id"], %{"place_id" => place["entity_id"]}, place)
    ]

    assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes), server())
    assert EntityOperations.get(Trip, trip["entity_id"]).place_id == place["entity_id"]
    assert [%Place{street: "Side"}] = places()
  end

  # A trip may be created while its gate is open.
  defp create_gate(city) do
    %{city: city, street: "Gate"}
    |> Place.new()
    |> DB.create!()
  end

  defp gate_update(gate, new_data),
    do: typed_write("update", Place, gate.id, new_data, stamp: stamp_above(gate))

  defp stand_place_naming_trip do
    given = [street: {:name, [:street]}, trip_id: {:name, [:id]}]

    stand_trip_change([
      add_trip_place({:create, given}),
      %{op: :delete_attribute, entity_type: Trip, name: :street}
    ])
  end

  test "keeps an old create a fill makes a place for before the write closing its gate" do
    stand_place_naming_trip()

    gate = create_gate("open")
    trip = trip_create(%{"gate_id" => gate.id, "street" => "Main", "title" => "open"})

    assert {:ok, %{"status" => "confirmed"}} =
             run(envelope([trip, gate_update(gate, %{"city" => "shut"})]), server())

    assert [place] = Enum.filter(places(), &(&1.street == "Main"))
    assert place.trip_id == trip["entity_id"]
    assert EntityOperations.get(Trip, trip["entity_id"]).place_id == place.id
    assert EntityOperations.get(Place, gate.id).city == "shut"
  end

  test "keeps the write opening a gate between the old create it names and the one it's for" do
    stand_place_naming_trip()

    gate = create_gate("shut")
    trip = trip_create(%{"street" => "Main", "title" => "open"})
    guarded = trip_create(%{"gate_id" => gate.id, "street" => "Side", "title" => "open"})

    writes = [
      trip,
      gate_update(gate, %{"city" => "open", "trip_id" => trip["entity_id"]}),
      guarded
    ]

    assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes), server())
    assert EntityOperations.get(Place, gate.id).trip_id == trip["entity_id"]
    assert EntityOperations.get(Trip, guarded["entity_id"]).gate_id == gate.id
  end

  test "keeps an old create pointed at a place made later before the write closing its gate" do
    stand_trip_change(require_trip_place([]))

    gate = create_gate("open")
    trip = trip_create(%{"gate_id" => gate.id, "street" => "Main", "title" => "open"})
    place = place_create(%{"street" => "Side"})

    writes = [
      trip,
      gate_update(gate, %{"city" => "shut"}),
      place,
      trip_update(trip["entity_id"], %{"place_id" => place["entity_id"]}, place)
    ]

    assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes), server())
    assert EntityOperations.get(Trip, trip["entity_id"]).place_id == place["entity_id"]
    assert EntityOperations.get(Place, gate.id).city == "shut"
  end

  # The batch's point has a task whose `status` is :approved or :rejected, and the file after it adds
  # :pending, which old tabs get as :rejected.
  defp add_old_status(values) do
    %{op: :add_attribute, entity_type: Task, name: :status, type: :enum, opts: [values: values]}
  end

  defp stand_mapped_status(later_ops \\ []) do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[add_old_status([:approved, :rejected])],
       [
         %{
           op: :add_enum_value,
           entity_type: Task,
           attribute: :status,
           opts: [old_clients_get: :rejected],
           value: :pending
         }
         | later_ops
       ]}
    )
  end

  # The batch's point has the given text fields of a note, and the file after it runs the given ops.
  defp stand_note_change(fields, ops) do
    Lens.reset_cache()

    added =
      for name <- fields do
        %{
          op: :add_attribute,
          entity_type: @old_note,
          name: name,
          opts: [optional: true],
          type: :string
        }
      end

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {added, ops}
    )
  end

  defp add_note_text(name, term) do
    %{
      op: :add_attribute,
      entity_type: Note,
      line: 1,
      name: name,
      opts: [optional: true, backfill: %Value{term: term}],
      type: :string
    }
  end

  defp delete_note_text(name, term) do
    %{
      op: :delete_attribute,
      entity_type: Note,
      line: 2,
      name: name,
      opts: [old_clients_get: %Value{term: term}]
    }
  end

  # A note's `first` split into `a` and `b`.
  defp stand_split do
    stand_note_change([:first], [
      add_note_text(:a, {:name, [:first]}),
      add_note_text(:b, {:concat, [name: [:first], value: "!"]}),
      delete_note_text(:first, {:concat, [name: [:a], value: " ", name: [:b]]})
    ])
  end

  # A note's `first` and `last` merged into `title`.
  defp stand_merge do
    stand_note_change([:a, :first, :last], [
      add_note_text(:title, {:concat, [name: [:first], value: " ", name: [:last]]}),
      delete_note_text(:first, {:name, [:title]}),
      delete_note_text(:last, {:concat, [name: [:a], value: ""]})
    ])
  end

  defp confirmed(overridden_values),
    do:
      {:ok,
       %{
         "status" => "confirmed",
         "overridden_values" => overridden_values,
         "replacement_values" => %{}
       }}

  # What the rewriting of the given writes of the given acting user takes for sent back unchanged.
  defp unchanged(writes, actor_id \\ nil) do
    {:ok, steps} = History.steps_since(@old_client_digest)

    {:ok, _translated, info} =
      writes
      |> envelope()
      |> Translation.translate(steps, actor_id)

    info.unchanged
  end

  # An anonymous user may change no task's status, so a status written would refuse the batch.
  test "keeps an enum value an old update sends back as the older one standing in for it" do
    stand_mapped_status()

    task = create_task(%{phase: "draft", status: :pending})
    write = update_write(task, %{"stage" => "review", "status" => "rejected"})

    assert run(envelope([write]), server()) == confirmed(%{"0" => %{"status" => "rejected"}})
    assert %Task{phase: "review", status: :pending} = EntityOperations.get(Task, task.id)

    changed = update_write(task, %{"stage" => "done", "status" => "approved"})

    assert {:ok, %{"status" => "rejected"}} = run(envelope([changed]), server())
  end

  # A write of the deleted value would refuse the batch.
  test "keeps an enum value an old update sends back as the deleted one it stood in for" do
    stand_mapped_status([
      %{op: :delete_enum_value, entity_type: Task, attribute: :status, value: :rejected}
    ])

    task = create_task(%{phase: "draft", status: :pending})
    write = update_write(task, %{"stage" => "review", "status" => "rejected"})

    assert run(envelope([write]), server()) == confirmed(%{"0" => %{"status" => "rejected"}})
    assert %Task{phase: "review", status: :pending} = EntityOperations.get(Task, task.id)
  end

  # The batch's "pending" is the value renamed and deleted since.
  test "keeps an enum value an old update sends back under a name taken again since" do
    Lens.reset_cache()

    change = &Map.merge(%{op: &1, entity_type: Task, attribute: :status}, &2)

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[add_old_status([:pending, :approved])],
       [
         change.(:rename_enum_value, %{from: :pending, to: :stale}),
         change.(:add_enum_value, %{value: :pending, opts: [old_clients_get: :stale]}),
         change.(:delete_enum_value, %{value: :stale})
       ]}
    )

    task = create_task(%{phase: "draft", status: :pending})
    write = update_write(task, %{"stage" => "review", "status" => "pending"})

    assert run(envelope([write]), server()) == confirmed(%{"0" => %{"status" => "pending"}})
    assert %Task{phase: "review", status: :pending} = EntityOperations.get(Task, task.id)
  end

  # The note is compared, so the tab is served, and the status next to it isn't.
  test "compares no enum value an old update sends back when no op changed the enum" do
    stand = fn added, ops ->
      Lens.reset_cache()

      stand_history(
        %{@old_version => @old_digest, @current_version => Model.digest()},
        {[add_old_status([:pending, :approved, :rejected]) | added], ops}
      )

      {:ok, lens} = Lens.for_digest(@old_client_digest)

      lens
      |> Lens.computed_fields(Task)
      |> Map.keys()
    end

    task = create_task(%{phase: "draft", note: "same", status: :approved})

    assert stand.([], []) == []
    assert unchanged([update_write(task, %{"status" => "approved"})]) == %{}

    memo = %{
      op: :add_attribute,
      entity_type: Task,
      name: :memo,
      type: :string,
      opts: [optional: true]
    }

    delete = %{
      op: :delete_attribute,
      entity_type: Task,
      line: 1,
      name: :memo,
      opts: [old_clients_get: %Value{term: {:name, [:note]}}]
    }

    note = %{memo | name: :note}
    write = update_write(task, %{"memo" => "same", "status" => "approved"})

    assert stand.([memo, note], [delete]) == ["memo"]
    assert unchanged([write]) == %{"0" => ["memo"]}
  end

  test "lands another enum value an old update picks over the one standing in" do
    stand_mapped_status()

    user = create_user("status@example.com")
    task = create_task(%{phase: "draft", status: :pending})
    Auth.grant_role(user, :admin, task)

    write = update_write(task, %{"status" => "approved"})

    assert run(envelope([write]), server(user.id)) == confirmed(%{})
    assert EntityOperations.get(Task, task.id).status == :approved
  end

  test "keeps what a field was split into when an old update sends it back, and fills it when changed" do
    stand_split()

    note = create_note(%{a: "Ada", b: "King", c: "x"})
    write = old_note_update(note, %{"c" => "y", "first" => "Ada King"})

    log =
      capture_log(fn ->
        assert run(envelope([write]), server()) == confirmed(%{"0" => %{"first" => "Ada King"}})
      end)

    assert log == ""

    assert %Note{a: "Ada", b: "King", c: "y"} =
             stored =
             EntityOperations.get(Note, note.id)

    changed = old_note_update(stored, %{"first" => "Eve"})

    assert {:ok, %{"status" => "confirmed"}} = run(envelope([changed]), server())
    assert %Note{a: "Eve", b: "Eve!"} = EntityOperations.get(Note, note.id)
  end

  test "keeps what fields were merged into when an old update sends them all back" do
    stand_merge()

    note = create_note(%{a: "King", title: "Ada of King"})
    new_data = %{"first" => "Ada of King", "last" => "King"}

    assert run(envelope([old_note_update(note, new_data)]), server()) ==
             confirmed(%{"0" => new_data})

    assert EntityOperations.get(Note, note.id).title == "Ada of King"
  end

  test "fills what fields were merged into from the one an old update changed and the one it sent back" do
    stand_merge()

    note = create_note(%{a: "King", title: "Ada of King"})
    write = old_note_update(note, %{"first" => "Eve", "last" => "King"})

    assert {:ok, %{"status" => "confirmed", "overridden_values" => %{"0" => %{"last" => "King"}}}} =
             run(envelope([write]), server())

    assert EntityOperations.get(Note, note.id).title == "Eve King"
  end

  # `last` became `a` on the way to the title.
  test "fills from what a value sent back was made into, when that's gone too" do
    stand_note_change([:b, :c, :first, :last], [
      add_note_text(:a, {:name, [:last]}),
      delete_note_text(:last, {:name, [:b]}),
      add_note_text(:title, {:concat, [name: [:first], value: " ", name: [:a]]}),
      delete_note_text(:first, {:name, [:c]}),
      %{op: :delete_attribute, entity_type: Note, name: :a}
    ])

    note = create_note(%{title: "Ann King", b: "King", c: "Ann"})

    unchanged = old_note_update(note, %{"first" => "Ann", "last" => "King"})

    assert run(envelope([unchanged]), server()) ==
             confirmed(%{"0" => %{"first" => "Ann", "last" => "King"}})

    assert EntityOperations.get(Note, note.id).title == "Ann King"

    changed = old_note_update(note, %{"first" => "Eve", "last" => "King"})

    assert {:ok, %{"status" => "confirmed"}} = run(envelope([changed]), server())
    assert EntityOperations.get(Note, note.id).title == "Eve King"
  end

  # `last` was filled from `extra`, which the write doesn't send, when it became required.
  test "fills from no nil an old update sends back that a fill it can't make was to replace" do
    fill_last = %{
      op: :update_attribute,
      entity_type: Note,
      line: 1,
      name: :last,
      changes: [optional: false, backfill: %Value{term: {:name, [:extra]}}]
    }

    stand_note_change([:b, :c, :d, :extra, :first, :last], [
      fill_last,
      add_note_text(:title, {:concat, [name: [:first], value: " ", name: [:last]]}),
      delete_note_text(:first, {:name, [:c]}),
      delete_note_text(:last, {:name, [:b]}),
      delete_note_text(:extra, {:name, [:d]})
    ])

    note = create_note(%{title: "Ann King", c: "Ann", d: "King"})
    new_data = %{"first" => "Eve", "last" => nil}

    capture_log(fn ->
      assert {:ok,
              %{"status" => "confirmed", "untranslated_values" => %{"0" => %{"first" => "Eve"}}}} =
               run(envelope([old_note_update(note, new_data)]), server())
    end)

    assert EntityOperations.get(Note, note.id).title == "Ann King"

    filled = old_note_update(note, Map.put(new_data, "extra", "King"))

    assert {:ok, %{"status" => "confirmed"}} = run(envelope([filled]), server())
    assert EntityOperations.get(Note, note.id).title == "Eve King"
  end

  # The user's email was made from `login`, or with none from the password hash, which is server-only.
  test "fills another row from a field made from what an old update sends back, as it is at rest" do
    Lens.reset_cache()

    text = fn name, opts ->
      %{op: :add_attribute, entity_type: Module14, name: name, type: :string, opts: opts}
    end

    add_email = %{
      op: :add_attribute,
      entity_type: Module14,
      line: 1,
      name: :email,
      opts: [backfill: %Value{term: {:coalesce, [name: [:login], name: [:password_hash]]}}],
      type: :string
    }

    delete_login = %{
      op: :delete_attribute,
      entity_type: Module14,
      line: 1,
      name: :login,
      opts: [old_clients_get: %Value{term: {:name, [:email]}}]
    }

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :create_entity_type, entity_type: Module14},
         text.(:login, optional: true),
         text.(:password_hash, optional: true, server_only: true),
         %{
           op: :add_relationship,
           entity_type: @old_note,
           name: :user,
           type: Module14,
           opts: [optional: true]
         }
       ],
       [
         add_email,
         delete_login,
         add_note_text(:title, {:name, [:user, :email]}),
         %{
           op: :delete_relationship,
           entity_type: Note,
           name: :user,
           opts: [old_clients_get: nil]
         }
       ]}
    )

    user = create_secret_user()
    new_data = %{"login" => "secret@example.com"}

    writes = [
      typed_write("update", Module14, user.id, new_data, stamp: stamp_above(user)),
      old_note_create(%{"user_id" => user.id})
    ]

    assert unchanged(writes, user.id) == %{"0" => ["login"]}

    assert {:ok, [%{"new_data" => %{"title" => "secret@example.com"}}], _untranslated_values} =
             translated(writes, user.id)
  end

  # The user's `alias` made from `login` is hidden, as with no `login` it's made from the password hash, which
  # is server-only. The `alias` that was `nick` isn't.
  test "fills another row from what an old update sends back under the name of a hidden field deleted since" do
    text = fn name, opts ->
      %{op: :add_attribute, entity_type: Module14, line: 1, name: name, type: :string, opts: opts}
    end

    made_alias = [
      backfill: %Value{term: {:coalesce, [name: [:login], name: [:password_hash]]}},
      optional: true
    ]

    delete_alias = %{op: :delete_attribute, entity_type: Module14, name: :alias}

    user = create_secret_user()

    writes = [
      typed_write("update", Module14, user.id, %{"login" => "Eve", "nick" => "Ada"},
        stamp: stamp_above(user)
      ),
      old_note_create(%{"user_id" => user.id})
    ]

    renamed = [
      delete_alias,
      %{op: :rename_attribute, entity_type: Module14, from: :nick, to: :alias}
    ]

    for {ops, title} <- [{[], nil}, {renamed, "Ada"}] do
      Lens.reset_cache()

      stand_history(
        %{@old_version => @old_digest, @current_version => Model.digest()},
        {[
           %{op: :create_entity_type, entity_type: Module14},
           text.(:login, optional: true),
           text.(:nick, optional: true),
           text.(:password_hash, optional: true, server_only: true),
           %{
             op: :add_relationship,
             entity_type: @old_note,
             name: :user,
             type: Module14,
             opts: [optional: true]
           }
         ],
         [
           text.(:alias, made_alias),
           %{op: :delete_attribute, entity_type: Module14, name: :login}
         ] ++
           ops ++
           [
             add_note_text(:title, {:name, [:user, :alias]}),
             delete_alias,
             %{op: :delete_relationship, entity_type: Note, name: :user}
           ]}
      )

      {:ok, steps} = History.steps_since(@old_client_digest)

      assert {:ok, %{"writes" => translated}, _info} =
               writes
               |> envelope()
               |> Translation.translate(steps, user.id, %{"0" => ["login", "nick"]})

      assert %{"new_data" => new_data} = List.last(translated)
      assert new_data["title"] == title
    end
  end

  test "fills from a value sent back as it was renamed, relabeled and cast since, if the casts take it" do
    Lens.reset_cache()

    change = &Map.merge(%{op: &1, entity_type: Note}, Map.new(&2))
    retype = &change.(:update_attribute, name: &1, changes: [type: &2])

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :add_attribute, entity_type: @old_note, name: :first, opts: [], type: :string},
         %{op: :add_attribute, entity_type: @old_note, name: :size, opts: [], type: :string},
         %{
           op: :add_attribute,
           entity_type: @old_note,
           name: :state,
           opts: [values: [:open, :shut]],
           type: :enum
         }
       ],
       [
         change.(:rename_attribute, from: :state, to: :status),
         change.(:rename_enum_value, attribute: :status, from: :open, to: :active),
         retype.(:status, :string),
         retype.(:size, :integer),
         add_note_text(:a, {:concat, [name: [:first], name: [:status]]}),
         add_note_text(:b, {:concat, [name: [:first], value: "!"]}),
         change.(:update_attribute,
           name: :size,
           changes: [type: :string]
         ),
         add_note_text(:title, {:concat, [name: [:first], name: [:size]]}),
         change.(:delete_attribute, name: :first),
         change.(:delete_attribute, name: :size),
         change.(:delete_attribute, name: :status)
       ]}
    )

    {:ok, steps} = History.steps_since(@old_client_digest)

    note = create_note(%{title: "stored"})

    for {size, new_data} <- [
          {"07", %{"a" => "Ada active", "b" => "Ada !", "title" => "Ada 7"}},
          {"n/a", %{"a" => "Ada active", "b" => "Ada !"}}
        ] do
      write = old_note_update(note, %{"first" => "Ada ", "size" => size, "state" => "open"})

      assert {:ok, %{"writes" => [translated]}, _info} =
               [write]
               |> envelope()
               |> Translation.translate(steps, nil, %{"0" => ["size", "state"]})

      assert translated ==
               Map.merge(write, %{"entity_type" => inspect(Note), "new_data" => new_data})
    end
  end

  # A task's `tally` retyped from text to the number it's now, given the options of that op.
  defp stand_tally_change(opts \\ []) do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[%{op: :update_attribute, entity_type: Task, name: :tally, changes: [type: :string]}],
       [
         %{
           op: :update_attribute,
           entity_type: Task,
           line: 1,
           name: :count,
           changes: [{:type, :integer} | opts]
         }
       ]}
    )
  end

  test "takes the text a retyped number goes out as for unchanged, and any other for a change" do
    stand_tally_change()

    task = create_task(%{count: 7})

    assert run(envelope([update_write(task, %{"tally" => "7"})]), server()) ==
             confirmed(%{"0" => %{"tally" => "7"}})

    assert EntityOperations.get(Task, task.id).__meta__.revisions.count ==
             task.__meta__.revisions.count

    assert run(envelope([update_write(task, %{"tally" => "8"})]), server()) == confirmed(%{})
    assert EntityOperations.get(Task, task.id).count == 8
  end

  test "takes out a value old tabs are given that no current one can be made from" do
    stand_tally_change(old_clients_get: "n/a")

    task = create_task(%{count: 7, phase: "draft"})
    write = update_write(task, %{"stage" => "review", "tally" => "n/a"})

    assert run(envelope([write]), server()) == confirmed(%{"0" => %{"tally" => "n/a"}})
    assert %Task{count: 7, phase: "review"} = EntityOperations.get(Task, task.id)
  end

  test "keeps the link of a to-one widened since when an old update sends it back" do
    stand_widen()

    task = create_task()
    label = DB.create!(Label.new())
    :ok = EntityOperations.add_relationship(Task, task.id, :labels, label.id)

    write =
      update_write(task, %{"stage" => "review", "tags_id" => label.id},
        old_data: %{"tags_id" => label.id}
      )

    assert unchanged([write]) == %{"0" => ["tags_id"]}
    assert run(envelope([write]), server()) == confirmed(%{"0" => %{"tags_id" => label.id}})
    assert linked_label_ids(task.id) == [label.id]
  end

  test "compares no value of a row the acting user may not read" do
    stand_old_topic()

    for {topic, unchanged} <- [
          {create_topic(%{}), %{"0" => ["old"]}},
          {create_hidden_topic(), %{}}
        ] do
      write = typed_write("update", Topic, topic.id, %{"old" => topic.summary})

      assert unchanged([write]) == unchanged
    end
  end

  test "compares with what is made only from the related rows the acting user may read" do
    stand_old_topic()

    channel = create_channel("general")

    [channel_id: channel.id, summary: "hidden"]
    |> Topic.new()
    |> DB.create!()

    assert unchanged([channel_update(channel, %{"size" => 1})]) == %{}
    assert unchanged([channel_update(channel, %{"size" => 0})]) == %{"0" => ["size"]}
  end

  # The batch's point has a topic's `old` and a channel's `size`, and the file after it deletes them, old
  # tabs getting the topic's summary and the number of the channel's topics.
  defp stand_old_topic do
    Lens.reset_cache()

    add = fn entity_type, name, type ->
      %{op: :add_attribute, entity_type: entity_type, name: name, opts: [], type: type}
    end

    delete = fn entity_type, name, term ->
      %{
        op: :delete_attribute,
        entity_type: entity_type,
        line: 1,
        name: name,
        opts: [old_clients_get: %Value{term: term}]
      }
    end

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {[
         %{op: :create_entity_type, entity_type: Channel},
         add.(Channel, :size, :integer),
         %{op: :create_entity_type, entity_type: Topic},
         add.(Topic, :summary, :string),
         add.(Topic, :old, :string),
         %{
           op: :add_relationship,
           entity_type: Topic,
           name: :channel,
           type: Channel,
           opts: [optional: true]
         }
       ],
       [
         delete.(Topic, :old, {:name, [:summary]}),
         delete.(Channel, :size, {:count, {:referencing, Topic, :channel}})
       ]}
    )
  end

  test "takes a value an old batch set and set back for two changes" do
    stand_split()

    note = create_note(%{a: "Ada", b: "King"})
    write = &old_note_update(note, %{"first" => &1})

    assert unchanged([write.("Eve"), write.("Ada King")]) == %{}

    assert unchanged([write.("Ada King"), write.("Ada King"), write.("Eve"), write.("Ada King")]) ==
             %{"0" => ["first"], "1" => ["first"]}

    changed = write.("Eve")

    base_revisions = %{"first" => changed["stamp"]}

    back =
      "Ada King"
      |> write.()
      |> Map.merge(%{"base_revisions" => base_revisions, "stamp" => changed["stamp"] + 1})

    assert {:ok, %{"status" => "confirmed"}} = run(envelope([changed, back]), server())

    assert %Note{a: "Ada King", b: "Ada King!"} = EntityOperations.get(Note, note.id)
  end

  # It is no write a client sends, so the envelope is refused, as with any other value.
  test "takes no value for unchanged of an old update with a same_call marker" do
    stand_split()

    note = create_note(%{a: "Ada", b: "King"})
    write = old_note_update(note, %{"first" => "Ada King"})

    refusals = [
      {true, "same_call joins only an edge to the write before it"},
      {false, "same_call must be true when given"}
    ]

    for {marker, refusal} <- refusals do
      writes = [old_note_update(note, %{"c" => "x"}), Map.put(write, "same_call", marker)]

      assert unchanged(writes) == %{}

      assert {:ok,
              %{
                "status" => "rejected",
                "rejection_reason" => reason,
                "rejection_write_index" => 1
              }} =
               run(envelope(writes), server())

      assert reason =~ refusal
    end
  end

  test "takes no value for unchanged of an old update with a malformed stamp" do
    stand_split()

    note = create_note(%{a: "Ada", b: "King"})
    write = old_note_update(note, %{"first" => "Ada King"})

    malformed = [Map.delete(write, "stamp") | Enum.map([nil, 0, "5"], &%{write | "stamp" => &1})]

    for entry <- malformed do
      assert unchanged([entry]) == %{}

      assert {:ok,
              %{
                "status" => "rejected",
                "rejection_reason" => reason,
                "rejection_write_index" => 0
              }} =
               run(envelope([entry]), server())

      assert reason =~ "stamp must be a positive integer"
    end
  end

  test "takes no value for unchanged of an old update with a malformed revision" do
    stand_mapped_status()

    task = create_task(%{phase: "draft", status: :pending})
    write = update_write(task, %{"status" => "rejected"}, base_revisions: %{"status" => 1})

    assert unchanged([write]) == %{"0" => ["status"]}

    assert unchanged([%{write | "base_revisions" => %{"phase" => 1, "status" => 1}}]) == %{
             "0" => ["status"]
           }

    for base_revisions <- [
          5,
          false,
          %{"status" => "5"},
          %{"status" => 0},
          %{"status" => nil},
          %{"status" => 1, "phase" => 0},
          %{"phase" => "5"}
        ] do
      malformed = %{write | "base_revisions" => base_revisions}

      assert unchanged([malformed]) == %{}

      assert {:ok,
              %{
                "status" => "rejected",
                "rejection_reason" => reason,
                "rejection_write_index" => 0
              }} =
               run(envelope([malformed]), server())

      assert reason =~ "base_revisions"
    end
  end

  test "takes no value for unchanged of a row an old batch created or deleted before" do
    stand_split()

    note = create_note(%{a: "Ada", b: "King"})
    write = old_note_update(note, %{"first" => "Ada King"})

    for earlier <- [old_note_create(%{}, note.id), %{write | "op" => "delete", "new_data" => nil}] do
      assert unchanged([earlier, write]) == %{}
    end
  end

  test "keeps a value two old saves in a row send back, the second based on the first" do
    stand_split()

    note = create_note(%{a: "Ada", b: "King"})
    first = old_note_update(note, %{"c" => "x", "first" => "Ada King"})
    base_revisions = %{"c" => first["stamp"], "first" => first["stamp"]}

    second =
      note
      |> old_note_update(%{"c" => "y", "first" => "Ada King"})
      |> Map.merge(%{"base_revisions" => base_revisions, "stamp" => first["stamp"] + 1})

    for write <- [first, second] do
      assert run(envelope([write]), server()) == confirmed(%{"0" => %{"first" => "Ada King"}})
    end

    assert %Note{a: "Ada", b: "King", c: "y"} = EntityOperations.get(Note, note.id)
  end

  test "takes a stale value for unchanged when it's what the row gives now" do
    stand_split()

    note = create_note(%{a: "Eve", b: "King"})

    DB.update!(Note, note.id, a: "Ada")

    stale = old_note_update(note, %{"first" => "Ada King"})

    for write <- [stale, Map.merge(stale, %{"base_revisions" => %{"first" => 1}, "stamp" => 2})] do
      assert run(envelope([write]), server()) == confirmed(%{"0" => %{"first" => "Ada King"}})
    end

    assert %Note{a: "Ada", b: "King"} = EntityOperations.get(Note, note.id)
  end

  test "answers a resent old batch by what it sent back unchanged then, though the row changed since" do
    stand_split()

    note = create_note(%{a: "Ada", b: "King", c: "stored"})

    # The second write is older than the row, so the answer holds what the row kept.
    older =
      note
      |> old_note_update(%{"c" => "stale"})
      |> Map.merge(%{"base_revisions" => %{"c" => 1}, "stamp" => 2})

    raw = envelope([old_note_update(note, %{"first" => "Ada King"}), older])

    assert {:ok,
            %{
              "status" => "confirmed",
              "overridden_values" => overridden_values,
              "replacement_values" => replacement_values
            }} =
             answer = run(raw, server())

    assert overridden_values == %{"0" => %{"first" => "Ada King"}, "1" => %{"c" => "stale"}}
    assert Map.keys(replacement_values) == ["1"]

    DB.update!(Note, note.id, a: "Eve")

    assert run(raw, server()) == answer
    assert %Note{a: "Eve", b: "King"} = EntityOperations.get(Note, note.id)
  end

  # The batch's point has a visit's `city`, `keeper` and `title`, and the stops the given ops are about, and
  # the file after it has the other ops. A stop has every member of the running one but `city` and `keeper`.
  defp stand_visits(added, ops) do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {visit_base() ++ added, ops}
    )
  end

  defp visit_base do
    [
      %{op: :create_entity_type, entity_type: Module14},
      visit_member(Module14, :email, :string, []),
      %{op: :create_entity_type, entity_type: Stop},
      visit_member(Stop, :label, :string, optional: true),
      visit_member(Stop, :open, :boolean, default: true),
      visit_member(Stop, :area, Stop, optional: true),
      %{op: :create_entity_type, entity_type: Visit},
      visit_member(Visit, :city, :string, optional: true),
      visit_member(Visit, :open, :boolean, default: true),
      visit_member(Visit, :title, :string, optional: true),
      visit_member(Visit, :keeper, Module14, optional: true)
    ]
  end

  defp visit_member(entity_type, name, type, opts) do
    op = if type in [:boolean, :string], do: :add_attribute, else: :add_relationship

    %{op: op, entity_type: entity_type, line: 1, name: name, opts: opts, type: type}
  end

  defp add_stop_fields do
    [
      visit_member(Stop, :city, :string, optional: true),
      visit_member(Stop, :keeper, Module14, optional: true)
    ]
  end

  defp add_stop(given \\ [city: {:name, [:city]}, keeper: {:name, [:keeper]}]) do
    visit_member(Visit, :stop, Stop, backfill: %Value{term: {:create, given}}, optional: true)
  end

  defp add_stop_with_fields, do: Enum.concat(add_stop_fields(), [add_stop()])

  defp visit_delete(kind, entity_type, name, path) do
    %{
      op: kind,
      entity_type: entity_type,
      line: 2,
      name: name,
      opts: [old_clients_get: %Value{term: {:name, path}}]
    }
  end

  defp delete_visit_fields do
    [
      visit_delete(:delete_attribute, Visit, :city, [:stop, :city]),
      visit_delete(:delete_relationship, Visit, :keeper, [:stop, :keeper])
    ]
  end

  defp stand_stop_move,
    do: stand_visits([], add_stop_with_fields() ++ delete_visit_fields())

  # As it reads at rest, for a test to tell that nothing changed it.
  defp create_stop(values) do
    values
    |> Stop.new()
    |> DB.create!()
    |> stored_stop()
  end

  defp create_visit(values) do
    values
    |> Visit.new()
    |> DB.create!()
  end

  defp visit_update(visit, new_data, opts \\ []) do
    opts = Keyword.put_new_lazy(opts, :stamp, fn -> stamp_above(visit) end)

    typed_write("update", Visit, visit.id, new_data, opts)
  end

  defp stored_stop(%{id: id}), do: EntityOperations.get(Stop, id)

  defp stored_visit(%{id: id}), do: EntityOperations.get(Visit, id)

  # Runs the batch of an update nothing of the given data of which can land, with or without a title.
  defp assert_untranslated_values(visit, new_data, opts \\ []) do
    for title <- [%{}, %{"title" => Entity.generate_id()}] do
      write = visit_update(stored_visit(visit), Map.merge(new_data, title), opts)

      capture_log(fn ->
        assert {:ok, %{"status" => "confirmed", "untranslated_values" => %{"0" => ^new_data}}} =
                 run(envelope([write]), server())
      end)

      assert title == %{} or stored_visit(visit).title == title["title"]
    end
  end

  test "saves an old update's moved values in the row they live in now, beside other fields and alone" do
    stand_stop_move()

    user = create_user("keeper@example.com")
    stop = create_stop(%{city: "Oslo", label: "North"})
    visit = create_visit(%{stop_id: stop.id, title: "Old"})

    new_data = %{"city" => "Bergen", "keeper_id" => user.id, "title" => "New"}

    assert run(envelope([visit_update(visit, new_data)]), server()) == confirmed(%{})
    assert %Visit{title: "New"} = updated = stored_visit(visit)
    assert updated.stop_id == stop.id

    assert %Stop{city: "Bergen", label: "North"} = changed = stored_stop(stop)
    assert changed.keeper_id == user.id

    alone = visit_update(updated, %{"city" => "Moss", "keeper_id" => nil})

    assert run(envelope([alone]), server()) == confirmed(%{})
    assert %Stop{city: "Moss", keeper_id: nil} = stored_stop(stop)
    assert stored_visit(visit) == updated
  end

  test "saves an old update's value moved two to-ones away" do
    area = fn read ->
      visit_member(Stop, :place, Stop,
        backfill: %Value{term: {:create, [city: {:name, [read]}]}},
        optional: true
      )
    end

    town = visit_member(Stop, :town, :string, optional: true)
    to_area = %{op: :rename_relationship, entity_type: Stop, from: :place, to: :area}
    no_area = %{op: :delete_relationship, entity_type: Stop, name: :area}
    [add_city, _add_keeper] = add_stop_fields()

    moves = [no_area, add_city, town, add_stop(town: {:name, [:city]})]
    drop_town = visit_delete(:delete_attribute, Stop, :town, [:area, :city])

    # The field is given from where it went first, or from where it's now.
    for ops <- [
          [
            visit_delete(:delete_attribute, Visit, :city, [:stop, :town]),
            area.(:town),
            to_area,
            drop_town
          ],
          [
            area.(:town),
            to_area,
            visit_delete(:delete_attribute, Visit, :city, [:stop, :area, :city]),
            drop_town
          ]
        ] do
      stand_visits([], moves ++ ops)

      area = create_stop(%{city: "Oslo"})
      stop = create_stop(%{area_id: area.id, city: "Own"})
      visit = create_visit(%{stop_id: stop.id})

      assert run(envelope([visit_update(visit, %{"city" => "Moss"})]), server()) == confirmed(%{})
      assert stored_stop(area).city == "Moss"
      assert stored_stop(stop) == stop
    end
  end

  test "saves an old update's value most_common moved to the row its own points at" do
    term = {:most_common, {:referencing, Visit, :stop}, :city}

    stand_visits([visit_member(Visit, :stop, Stop, optional: true)], [
      visit_member(Stop, :city, :string, backfill: %Value{term: term}, optional: true),
      visit_delete(:delete_attribute, Visit, :city, [:stop, :city])
    ])

    stop = create_stop(%{city: "Oslo"})
    visit = create_visit(%{stop_id: stop.id})

    assert run(envelope([visit_update(visit, %{"city" => "Moss"})]), server()) == confirmed(%{})
    assert stored_stop(stop).city == "Moss"

    # No row is made, as nothing of the move made one.
    unset = create_visit(%{})

    assert_untranslated_values(unset, %{"city" => "Moss"})
    assert stored_visit(unset).stop_id == nil
  end

  test "saves an old update's value moved before its tab was built" do
    [delete_city, _delete_keeper] = delete_visit_fields()

    stand_visits(add_stop_with_fields(), [delete_city])

    stop = create_stop(%{city: "Oslo"})
    visit = create_visit(%{stop_id: stop.id})

    assert run(envelope([visit_update(visit, %{"city" => "Moss"})]), server()) == confirmed(%{})
    assert stored_stop(stop).city == "Moss"

    # It makes the row too.
    unset = create_visit(%{})

    assert run(envelope([visit_update(unset, %{"city" => "Bergen"})]), server()) == confirmed(%{})

    assert %Stop{city: "Bergen", keeper_id: nil} =
             stored_stop(%{id: stored_visit(unset).stop_id})
  end

  test "saves an old update's value whose field, to-one and types were renamed since the move" do
    old_stop = Hologram.Test.Fixtures.WriteBatch.OldStop

    added = [
      %{op: :create_entity_type, entity_type: old_stop},
      visit_member(old_stop, :town, :string, optional: true),
      visit_member(old_stop, :open, :boolean, default: true),
      visit_member(Visit, :halt, old_stop,
        backfill: %Value{term: {:create, [town: {:name, [:city]}]}},
        optional: true
      ),
      %{op: :rename_attribute, entity_type: Visit, from: :city, to: :place}
    ]

    ops = [
      %{op: :delete_entity_type, entity_type: Stop},
      %{op: :rename_entity_type, from: old_stop, to: Stop},
      %{op: :rename_attribute, entity_type: Stop, from: :town, to: :name},
      %{op: :rename_relationship, entity_type: Visit, from: :halt, to: :stop},
      visit_delete(:delete_attribute, Visit, :place, [:stop, :name]),
      %{op: :rename_attribute, entity_type: Stop, from: :name, to: :city}
    ]

    stand_visits(added, ops)

    stop = create_stop(%{city: "Oslo"})

    for visit <- [create_visit(%{stop_id: stop.id}), create_visit(%{})] do
      write = visit_update(visit, %{"place" => "Moss"})

      assert run(envelope([write]), server()) == confirmed(%{})
      assert stored_stop(%{id: stored_visit(visit).stop_id}).city == "Moss"
    end

    assert stored_stop(stop).city == "Moss"
  end

  test "leaves out an old update's value whose path only leads to a stand-in, or to one worked out from it" do
    worked_out =
      add_stop(city: {:concat, [name: [:city], value: "!"]}, keeper: {:name, [:keeper]})

    added = [visit_member(Visit, :stop, Stop, optional: true) | add_stop_fields()]
    user = create_user("stand-in@example.com")

    [delete_city, delete_keeper] = delete_visit_fields()

    for {added, ops, new_data} <- [
          {added, delete_visit_fields(), %{"city" => "Moss", "keeper_id" => user.id}},
          {[], add_stop_fields() ++ [worked_out, delete_city], %{"city" => "Moss"}},
          # The to-one the values went through is gone, and another has its name.
          {add_stop_fields() ++
             [
               add_stop(),
               %{op: :delete_relationship, entity_type: Visit, name: :stop},
               visit_member(Visit, :stop, Stop, optional: true)
             ], [delete_keeper], %{"keeper_id" => user.id}}
        ] do
      stand_visits(added, ops)

      stop = create_stop(%{city: "Oslo"})
      visit = create_visit(%{stop_id: stop.id})

      assert_untranslated_values(visit, new_data)
      assert stored_stop(stop) == stop

      unset = create_visit(%{})

      assert_untranslated_values(unset, new_data)
      assert stored_visit(unset).stop_id == nil
    end
  end

  test "answers an old update's moved value losing to a newer one under its old name, a resend too" do
    stand_stop_move()

    stop = create_stop(%{city: "Oslo"})
    visit = create_visit(%{stop_id: stop.id, title: "Old"})
    newer = stamp_above(visit) + 1_000_000

    set_revisions(Stop, stop.id, %{"city" => newer})

    for new_data <- [%{"city" => "Moss"}, %{"city" => "Moss", "title" => "New"}] do
      batch = envelope([visit_update(stored_visit(visit), new_data, stamp: newer - 1)])

      assert {:ok,
              %{
                "status" => "confirmed",
                "overridden_values" => overridden_values,
                "replacement_values" => replacement_values
              }} =
               answer = run(batch, server())

      assert overridden_values == %{"0" => %{"city" => "Moss"}}

      assert replacement_values == %{
               "0" => %{"$revisions" => %{"city" => newer}, "city" => "Oslo"}
             }

      assert run(batch, server()) == answer

      record_under_earlier_model(batch["replica_id"])

      assert {:ok, %{"overridden_values" => ^overridden_values}} = run(batch, server())
    end

    assert stored_stop(stop).city == "Oslo"
    assert stored_visit(visit).title == "New"
  end

  test "saves an old update's moved value made before the move, unless a newer one moved" do
    stand_stop_move()

    stop = create_stop(%{city: "Oslo"})
    visit = create_visit(%{stop_id: stop.id, title: "Old"})
    minute = 60 * 1_000_000
    edited = stamp_above(visit) - minute
    write = &visit_update(visit, %{"city" => &1}, base_revisions: %{"city" => &2}, stamp: edited)

    # As the migration leaves them: the city has the time it had, the added to-one the visit's created_at.
    set_created_at(Visit, visit.id, DateTime.from_unix!(edited - 2 * minute, :microsecond))
    set_revisions(Visit, visit.id, %{"title" => edited - minute})
    set_revisions(Stop, stop.id, %{"city" => edited + div(minute, 2)})

    assert {:ok, %{"overridden_values" => %{"0" => %{"city" => "Moss"}}}} =
             run(envelope([write.("Moss", edited - minute)]), server())

    assert stored_stop(stop).city == "Oslo"

    set_revisions(Stop, stop.id, %{"city" => edited - minute})

    assert run(envelope([write.("Moss", edited - minute)]), server()) == confirmed(%{})
    assert stored_stop(stop).city == "Moss"
  end

  # As two backfills leave them: each made a row at its own time, gave the city the time it had, and the
  # link of the row it was made for none.
  test "saves an old update's value made before the moves that took it two to-ones away" do
    [add_city, _add_keeper] = add_stop_fields()

    add_area =
      visit_member(Stop, :area, Stop,
        backfill: %Value{term: {:create, [city: {:name, [:city]}]}},
        optional: true
      )

    stand_visits([], [
      %{op: :delete_relationship, entity_type: Stop, name: :area},
      add_city,
      add_stop(city: {:name, [:city]}),
      add_area,
      visit_delete(:delete_attribute, Visit, :city, [:stop, :area, :city])
    ])

    area = create_stop(%{city: "Oslo"})
    stop = create_stop(%{area_id: area.id})
    visit = create_visit(%{stop_id: stop.id})
    minute = 60 * 1_000_000
    edited = stamp_above(visit) - 3 * minute

    set_created_at(Visit, visit.id, DateTime.from_unix!(edited - minute, :microsecond))
    set_created_at(Stop, stop.id, DateTime.from_unix!(edited + minute, :microsecond))
    set_created_at(Stop, area.id, DateTime.from_unix!(edited + 2 * minute, :microsecond))
    set_revisions(Stop, area.id, %{"city" => edited - minute})

    write = &visit_update(visit, %{"city" => &1}, stamp: edited)

    assert run(envelope([write.("Moss")]), server()) == confirmed(%{})
    assert stored_stop(area).city == "Moss"

    # The area was picked after the edit.
    set_revisions(Stop, stop.id, %{"area_id" => edited + 2 * minute})

    capture_log(fn ->
      assert {:ok, %{"untranslated_values" => %{"0" => %{"city" => "Bergen"}}}} =
               run(envelope([write.("Bergen")]), server())
    end)

    assert stored_stop(area).city == "Moss"
  end

  test "refuses an old update whose moved value its sender may not save, with the whole batch" do
    stand_place_move()

    place =
      %{city: "Oslo", street: "Main"}
      |> Place.new()
      |> DB.create!()
      |> then(&EntityOperations.get(Place, &1.id))

    trip =
      %{place_id: place.id, title: "open"}
      |> Trip.new()
      |> DB.create!()

    update = &typed_write("update", Trip, trip.id, &1, stamp: stamp_above(trip))
    writes = [trip_create(%{"title" => "Plain"}), update.(%{"street" => "Side"})]

    assert {:ok, %{"status" => "rejected", "rejection_write_index" => 1}} =
             run(envelope(writes), server())

    assert EntityOperations.get(Trip, hd(writes)["entity_id"]) == nil
    assert EntityOperations.get(Place, place.id) == place

    # They may change its city.
    assert run(envelope([update.(%{"city" => "Moss"})]), server()) == confirmed(%{})
    assert EntityOperations.get(Place, place.id).city == "Moss"
  end

  test "refuses an old update by a constraint of the row its value moved to, by the name it sent" do
    stand_stop_move()

    stop = create_stop(%{city: "Oslo"})
    long = "far too long a city"
    {:error, violations} = Entity.validate(Stop, %{city: long})

    for visit <- [create_visit(%{stop_id: stop.id}), create_visit(%{})] do
      writes = [visit_update(visit, %{"title" => "New"}), visit_update(visit, %{"city" => long})]

      assert run(envelope(writes), server()) == rejected(1, violations)
    end
  end

  test "leaves out an old update's moved value when its sender may not read the rows it goes through" do
    stand_stop_move()

    hidden = create_stop(%{city: "Oslo", open: false})
    visit = create_visit(%{stop_id: hidden.id})

    # The reference isn't nil, so no row is made.
    assert_untranslated_values(visit, %{"city" => "Moss"})
    assert stored_stop(hidden) == hidden
    assert stored_visit(visit).stop_id == hidden.id

    stop = create_stop(%{city: "Oslo"})
    hidden_visits = [create_visit(%{open: false, stop_id: stop.id}), create_visit(%{open: false})]

    for visit <- hidden_visits, do: assert_untranslated_values(visit, %{"city" => "Moss"})

    assert stored_stop(stop) == stop
    assert [_stop, _hidden_stop] = DB.read(Stop)
  end

  test "makes the row an old update's moved values have none of, and updates it by the writes after it" do
    stand_stop_move()

    user = create_user("made-stop@example.com")
    visit = create_visit(%{title: "Old"})
    first = visit_update(visit, %{"city" => "Moss", "title" => "New"})

    second =
      visit_update(visit, %{"city" => "Bergen", "keeper_id" => user.id},
        base_revisions: %{"city" => first["stamp"]},
        stamp: first["stamp"] + 1
      )

    batch = envelope([first, second])

    assert run(batch, server()) == confirmed(%{})
    assert %Visit{stop_id: stop_id, title: "New"} = updated = stored_visit(visit)

    assert [%Stop{city: "Bergen", id: ^stop_id, label: nil, open: true} = stop] = DB.read(Stop)
    assert stop.keeper_id == user.id

    assert run(batch, server()) == confirmed(%{})
    assert DB.read(Stop) == [stop]
    assert stored_visit(visit) == updated

    # Nothing is made for nils, which the row gives already.
    unset = create_visit(%{})
    nils = %{"city" => nil, "keeper_id" => nil}

    assert run(envelope([visit_update(unset, nils)]), server()) == confirmed(%{"0" => nils})
    assert stored_visit(unset).stop_id == nil
  end

  test "makes no row of an old update that can't be whole, and refuses none for it" do
    stand_place_move()

    trip =
      %{title: "open"}
      |> Trip.new()
      |> DB.create!()

    write = typed_write("update", Trip, trip.id, %{"city" => "Oslo"}, stamp: stamp_above(trip))

    capture_log(fn ->
      assert {:ok,
              %{"status" => "confirmed", "untranslated_values" => %{"0" => %{"city" => "Oslo"}}}} =
               run(envelope([write]), server())
    end)

    assert places() == []

    whole = put_in(write["new_data"]["street"], "Main")

    assert run(envelope([whole]), server()) == confirmed(%{})
    assert [%Place{city: "Oslo", street: "Main"} = place] = places()
    assert EntityOperations.get(Trip, trip.id).place_id == place.id
  end

  test "saves the rest of an old update moving its to-one to nil when the row to make can't be whole" do
    [delete_city, _delete_keeper] = delete_visit_fields()

    needed = %{op: :update_attribute, entity_type: Stop, name: :label, changes: [optional: false]}

    stand_visits(add_stop_with_fields(), [delete_city, needed])

    stop = create_stop(%{city: "Oslo", label: "North"})
    new_data = %{"city" => "Moss", "stop_id" => nil, "title" => "New"}

    # One whose to-one another tab cleared before, and one it clears itself.
    for {visit, unwritten} <- [
          {create_visit(%{}), %{"city" => "Moss", "stop_id" => nil}},
          {create_visit(%{stop_id: stop.id}), %{"city" => "Moss"}}
        ] do
      write =
        visit
        |> visit_update(new_data)
        |> Map.put("old_data", %{"stop_id" => stop.id})

      capture_log(fn ->
        assert {:ok,
                %{
                  "overridden_values" => %{"0" => ^unwritten},
                  "status" => "confirmed",
                  "untranslated_values" => %{"0" => %{"city" => "Moss"}}
                }} = run(envelope([write]), server())
      end)

      assert %Visit{stop_id: nil, title: "New"} = stored_visit(visit)
      assert DB.read(Stop) == [stop]
    end
  end

  test "refuses no old update for a value the row made for an earlier one of its batch has already" do
    stand_place_move()

    trip =
      %{title: "open"}
      |> Trip.new()
      |> DB.create!()

    stamp = stamp_above(trip)

    # No update of a place may change its street.
    writes = [
      typed_write("update", Trip, trip.id, %{"city" => "Oslo"}, stamp: stamp),
      typed_write("update", Trip, trip.id, %{"street" => "Main"}, stamp: stamp + 1)
    ]

    assert run(envelope(writes), server()) == confirmed(%{})
    assert [%Place{city: "Oslo", street: "Main"}] = places()
  end

  test "refuses no old update for a value the row made for an earlier one of its batch has a later one of" do
    stand_place_move()

    trip =
      %{title: "open"}
      |> Trip.new()
      |> DB.create!()

    stamp = stamp_above(trip)

    # No update of a place may change its street.
    writes =
      for {new_data, nth} <-
            Enum.with_index([
              %{"city" => "Oslo"},
              %{"street" => "Mai"},
              %{"city" => "Moss", "street" => "Main"}
            ]),
          do: typed_write("update", Trip, trip.id, new_data, stamp: stamp + nth)

    assert run(envelope(writes), server()) == confirmed(%{})
    assert [%Place{city: "Moss", street: "Main"} = place] = places()
    assert EntityOperations.get(Trip, trip.id).place_id == place.id
  end

  test "leaves out every value of an old batch the row that can't be whole would have had" do
    stand_place_move()

    trip =
      %{title: "open"}
      |> Trip.new()
      |> DB.create!()

    stamp = stamp_above(trip)

    writes =
      for {city, nth} <- Enum.with_index(["Oslo", "Moss"]),
          do: typed_write("update", Trip, trip.id, %{"city" => city}, stamp: stamp + nth)

    untranslated_values = %{"0" => %{"city" => "Oslo"}, "1" => %{"city" => "Moss"}}

    capture_log(fn ->
      assert {:ok,
              %{
                "status" => "confirmed",
                "overridden_values" => ^untranslated_values,
                "untranslated_values" => ^untranslated_values
              }} =
               run(envelope(writes), server())
    end)

    assert places() == []
  end

  test "keeps the row made for an old update when the ones after it send its to-one as nil too" do
    [delete_city, _delete_keeper] = delete_visit_fields()

    stand_visits(add_stop_with_fields(), [delete_city])

    visit = create_visit(%{})
    stamp = stamp_above(visit)

    writes =
      for {new_data, nth} <- Enum.with_index([%{"city" => "Mo"}, %{"city" => "Moss"}, %{}]),
          do: visit_update(visit, Map.put(new_data, "stop_id", nil), stamp: stamp + nth)

    nils = Map.new(0..2, &{Integer.to_string(&1), %{"stop_id" => nil}})

    assert run(envelope(writes), server()) == confirmed(nils)
    assert [%Stop{city: "Moss", id: stop_id}] = DB.read(Stop)
    assert stored_visit(visit).stop_id == stop_id
  end

  test "answers an old update's moved value as saved when its field had the name of the later to-one" do
    ops =
      add_stop_fields() ++
        [
          %{op: :rename_attribute, entity_type: Visit, from: :stop_id, to: :code},
          add_stop(city: {:name, [:code]}),
          visit_delete(:delete_attribute, Visit, :code, [:stop, :city])
        ]

    stand_visits([visit_member(Visit, :stop_id, :string, optional: true)], ops)

    visit = create_visit(%{})

    assert run(envelope([visit_update(visit, %{"stop_id" => "X1"})]), server()) == confirmed(%{})
    assert stored_stop(%{id: stored_visit(visit).stop_id}).city == "X1"
  end

  test "saves an old update's moved value beside a moved reference widened in between" do
    added = [
      visit_member(Visit, :helper, Module14, optional: true),
      visit_member(Stop, :city, :string, optional: true),
      visit_member(Stop, :helpers, Module14, optional: true),
      add_stop(city: {:name, [:city]}, helpers: {:name, [:helper]})
    ]

    [delete_city, _delete_keeper] = delete_visit_fields()

    ops = [
      visit_delete(:delete_relationship, Visit, :helper, [:stop, :helpers]),
      %{op: :update_relationship, entity_type: Stop, name: :helpers, changes: [type: [Module14]]},
      delete_city
    ]

    stand_visits(added, ops)

    user = create_user("helper@example.com")
    stop = create_stop(%{city: "Oslo"})

    for visit <- [create_visit(%{stop_id: stop.id}), create_visit(%{})] do
      write = visit_update(visit, %{"city" => "Moss", "helper_id" => user.id})

      assert run(envelope([write]), server()) == confirmed(%{})

      assert %Stop{city: "Moss", id: stop_id} = stored_stop(%{id: stored_visit(visit).stop_id})
      assert linked_ids(Stop, :helpers, stop_id) == [user.id]
    end
  end

  test "makes the row of an old update whose tab knew of the to-one and sent it as nil" do
    [delete_city, _delete_keeper] = delete_visit_fields()

    stand_visits(add_stop_with_fields(), [delete_city])

    visit = create_visit(%{})
    write = visit_update(visit, %{"city" => "Moss", "stop_id" => nil})

    # The nil is none the browser may file over the row made.
    assert run(envelope([write]), server()) == confirmed(%{"0" => %{"stop_id" => nil}})
    assert stored_stop(%{id: stored_visit(visit).stop_id}).city == "Moss"
  end

  test "makes the row of an old update with the id of its own one, whatever changed since the move" do
    text = &visit_member(&1, &2, :string, optional: true)

    added = [
      %{op: :create_entity_type, entity_type: Trip},
      text.(Trip, :street),
      text.(Trip, :title),
      %{op: :create_entity_type, entity_type: Place},
      text.(Place, :street),
      visit_member(Place, :trip, Trip, optional: true),
      visit_member(Trip, :place, Place,
        backfill: %Value{term: {:create, [street: {:name, [:street]}, trip_id: {:name, [:id]}]}},
        optional: true
      ),
      text.(Place, :city)
    ]

    stand_visits(added, [visit_delete(:delete_attribute, Trip, :street, [:place, :street])])

    trip =
      %{title: "open"}
      |> Trip.new()
      |> DB.create!()

    write = typed_write("update", Trip, trip.id, %{"street" => "Main"}, stamp: stamp_above(trip))

    assert run(envelope([write]), server()) == confirmed(%{})
    assert [%Place{id: place_id, street: "Main", trip_id: trip_id}] = places()
    assert trip_id == trip.id
    assert EntityOperations.get(Trip, trip.id).place_id == place_id
  end

  test "makes the row of an old update of a row its batch made with none" do
    [delete_city, _delete_keeper] = delete_visit_fields()

    stand_visits(add_stop_with_fields(), [delete_city])

    id = Entity.generate_id()
    create = typed_write("create", Visit, id, %{"title" => "New"})

    update =
      typed_write("update", Visit, id, %{"city" => "Moss"}, stamp: create["stamp"] + 1)

    assert run(envelope([create, update]), server()) == confirmed(%{})
    assert stored_stop(%{id: stored_visit(%{id: id}).stop_id}).city == "Moss"
  end

  test "saves an old update's moved value in the row the batch points its own at" do
    [delete_city, _delete_keeper] = delete_visit_fields()

    stand_visits(add_stop_with_fields(), [delete_city])

    [stop, other] = [create_stop(%{city: "Oslo"}), create_stop(%{city: "Voss"})]
    visit = create_visit(%{stop_id: stop.id})

    # In the same write, and in one before it.
    write = visit_update(visit, %{"city" => "Moss", "stop_id" => other.id})

    assert run(envelope([write]), server()) == confirmed(%{})
    assert stored_stop(other).city == "Moss"
    assert stored_stop(stop) == stop

    made = typed_write("create", Stop, Entity.generate_id(), %{"city" => "Bodø"})
    stamp = max(made["stamp"] + 1, stamp_above(stored_visit(visit)))
    point = visit_update(visit, %{"stop_id" => made["entity_id"]}, stamp: stamp)
    change = %{point | "new_data" => %{"city" => "Skien"}, "stamp" => stamp + 1}

    assert run(envelope([made, point, change]), server()) == confirmed(%{})
    assert stored_stop(%{id: made["entity_id"]}).city == "Skien"

    # A later write points it at nothing the value was typed for.
    back = %{point | "new_data" => %{"stop_id" => stop.id}, "stamp" => stamp + 3}
    last = %{change | "new_data" => %{"city" => "Hamar"}, "stamp" => stamp + 2}

    assert run(envelope([last, back]), server()) == confirmed(%{})
    assert stored_stop(%{id: made["entity_id"]}).city == "Hamar"
    assert stored_stop(stop) == stop
    assert stored_visit(visit).stop_id == stop.id
  end

  test "leaves out an old update's moved value when its row was pointed elsewhere after it" do
    stand_stop_move()

    stop = create_stop(%{city: "Oslo"})

    for visit <- [create_visit(%{stop_id: stop.id}), create_visit(%{})] do
      stamp = stamp_above(visit)
      set_revisions(Visit, visit.id, %{"stop_id" => stamp + 1})

      assert_untranslated_values(visit, %{"city" => "Moss"}, stamp: stamp)
      assert stored_visit(visit).stop_id == visit.stop_id
    end

    assert stored_stop(stop) == stop
    assert [^stop] = DB.read(Stop)
  end

  # The writes of two tabs of one visit, the keeper's the newer one, which both saw none of.
  defp older_and_newer(visit, user) do
    stamp = stamp_above(visit) + 1_000_000

    {visit_update(visit, %{"city" => "Moss"}, stamp: stamp),
     visit_update(visit, %{"keeper_id" => user.id}, stamp: stamp + 5_000_000)}
  end

  test "saves both of two old updates of other moved values, whichever comes first" do
    stand_stop_move()

    user = create_user("both@example.com")

    for order <- [& &1, &Enum.reverse/1] do
      visit = create_visit(%{})
      {older, newer} = older_and_newer(visit, user)

      for write <- order.([older, newer]),
          do: assert(run(envelope([write]), server()) == confirmed(%{}))

      assert %Stop{city: "Moss"} = stop = stored_stop(%{id: stored_visit(visit).stop_id})
      assert stop.keeper_id == user.id
    end
  end

  test "saves an older update's moved value beside one the newer update sent back unchanged" do
    stand_stop_move()

    user = create_user("unchanged@example.com")
    visit = create_visit(%{})
    {older, newer} = older_and_newer(visit, user)
    form = put_in(newer["new_data"]["city"], nil)

    assert run(envelope([form]), server()) == confirmed(%{"0" => %{"city" => nil}})

    made = stored_stop(%{id: stored_visit(visit).stop_id})

    assert made.keeper_id == user.id

    assert run(envelope([older]), server()) == confirmed(%{})
    assert stored_visit(visit).stop_id == made.id
    assert %Stop{city: "Moss"} = stop = stored_stop(made)
    assert stop.keeper_id == user.id
  end

  test "saves an older update's moved value in a row made together with another one" do
    area =
      visit_member(Stop, :area, Stop,
        backfill: %Value{term: {:create, [city: {:name, [:town]}]}},
        optional: true
      )

    stand_visits(
      [],
      Enum.concat([
        [%{op: :delete_relationship, entity_type: Stop, name: :area}],
        add_stop_fields(),
        [
          visit_member(Stop, :town, :string, optional: true),
          add_stop(town: {:name, [:city]}, keeper: {:name, [:keeper]}, label: {:value, "Stop"}),
          area,
          visit_delete(:delete_attribute, Visit, :city, [:stop, :area, :city]),
          visit_delete(:delete_attribute, Stop, :town, [:area, :city]),
          visit_delete(:delete_relationship, Visit, :keeper, [:stop, :keeper])
        ]
      ])
    )

    user = create_user("area@example.com")
    visit = create_visit(%{})
    cleared = stored_visit(visit).__meta__.revisions.stop_id
    stamp = stamp_above(visit) + 1_000_000
    newer = visit_update(visit, %{"city" => "Moss"}, stamp: stamp + 5_000_000)
    older = visit_update(visit, %{"keeper_id" => user.id}, stamp: stamp)

    assert run(envelope([newer]), server()) == confirmed(%{})

    stop = stored_stop(%{id: stored_visit(visit).stop_id})
    stop_area = stored_stop(%{id: stop.area_id})

    made = newer["stamp"]

    assert %{area_id: ^made, keeper_id: ^cleared, label: ^cleared} = stop.__meta__.revisions
    assert %{city: ^made, keeper_id: ^cleared} = stop_area.__meta__.revisions

    assert run(envelope([older]), server()) == confirmed(%{})
    assert stored_stop(stop).keeper_id == user.id
    assert stored_stop(stop_area) == stop_area
  end

  test "saves an older update's moved value past a row made with nothing but what the newer one sent" do
    area =
      visit_member(Stop, :area, Stop,
        backfill: %Value{term: {:create, [city: {:name, [:town]}, keeper: {:name, [:helper]}]}},
        optional: true
      )

    stand_visits(
      [],
      Enum.concat([
        [%{op: :delete_relationship, entity_type: Stop, name: :area}],
        add_stop_fields(),
        [
          visit_member(Stop, :town, :string, optional: true),
          visit_member(Stop, :helper, Module14, optional: true),
          add_stop(town: {:name, [:city]}, helper: {:name, [:keeper]}),
          area,
          visit_delete(:delete_attribute, Visit, :city, [:stop, :area, :city]),
          visit_delete(:delete_attribute, Stop, :town, [:area, :city]),
          visit_delete(:delete_relationship, Visit, :keeper, [:stop, :area, :keeper]),
          visit_delete(:delete_relationship, Stop, :helper, [:area, :keeper])
        ]
      ])
    )

    user = create_user("past@example.com")

    for later_edit <- [:none, :between] do
      visit = create_visit(%{})
      {older, newer} = older_and_newer(visit, user)

      assert run(envelope([newer]), server()) == confirmed(%{})

      stop = stored_stop(%{id: stored_visit(visit).stop_id})

      # As of a type with no other field than the to-one, or with others all edited between the two updates.
      other = if later_edit == :none, do: newer["stamp"], else: older["stamp"] + 1

      revisions =
        Map.new(stop.__meta__.revisions, fn {name, _revision} ->
          {name, if(name == :area_id, do: newer["stamp"], else: other)}
        end)

      set_revisions(Stop, stop.id, revisions)

      assert run(envelope([older]), server()) == confirmed(%{})

      assert %Stop{city: "Moss"} = stop_area = stored_stop(%{id: stop.area_id})
      assert stop_area.keeper_id == user.id
    end
  end

  test "keeps a newer moved value of the same field when its update made the row" do
    stand_stop_move()

    visit = create_visit(%{})
    stamp = stamp_above(visit) + 1_000_000
    newer = visit_update(visit, %{"city" => "Bergen"}, stamp: stamp + 5_000_000)
    older = visit_update(visit, %{"city" => "Moss"}, stamp: stamp)

    assert run(envelope([newer]), server()) == confirmed(%{})

    assert {:ok, %{"status" => "confirmed", "overridden_values" => %{"0" => %{"city" => "Moss"}}}} =
             run(envelope([older]), server())

    assert stored_stop(%{id: stored_visit(visit).stop_id}).city == "Bergen"
  end

  test "keeps a clearing between two old updates when the newer one made the row" do
    stand_stop_move()

    user = create_user("cleared@example.com")
    visit = create_visit(%{})
    {older, newer} = older_and_newer(visit, user)
    cleared = older["stamp"] + 1

    # As the migration leaves a to-one whose values were cleared.
    set_revisions(Visit, visit.id, %{"stop_id" => cleared})

    assert run(envelope([newer]), server()) == confirmed(%{})

    stop = stored_stop(%{id: stored_visit(visit).stop_id})

    assert stop.__meta__.revisions[:city] == cleared
    assert stop.__meta__.revisions[:keeper_id] == newer["stamp"]

    capture_log(fn ->
      assert {:ok,
              %{"status" => "confirmed", "overridden_values" => %{"0" => %{"city" => "Moss"}}}} =
               run(envelope([older]), server())
    end)

    assert stored_stop(stop) == stop
  end

  test "keeps a clearing between two old updates of one batch when the newer one made the row" do
    stand_stop_move()

    user = create_user("cleared-batch@example.com")
    visit = create_visit(%{})
    {older, newer} = older_and_newer(visit, user)
    cleared = older["stamp"] + 1

    set_revisions(Visit, visit.id, %{"stop_id" => cleared})

    log =
      capture_log(fn ->
        assert {:ok, %{"untranslated_values" => untranslated_values, "status" => "confirmed"}} =
                 run(envelope([older, newer]), server())

        assert untranslated_values == %{"0" => %{"city" => "Moss"}}
      end)

    assert log =~ "left out city"

    assert %Stop{city: nil} = stop = stored_stop(%{id: stored_visit(visit).stop_id})
    assert stop.keeper_id == user.id
    assert stop.__meta__.revisions[:city] == cleared
  end

  test "keeps a moved value cleared between the create of its row and the update that made the one it moved to" do
    stand_visits(add_stop_with_fields(), delete_visit_fields())

    user = create_user("cleared-create@example.com")
    id = Entity.generate_id()
    create = typed_write("create", Visit, id, %{"city" => "Moss"})
    stamp = create["stamp"]

    writes = [
      create,
      typed_write("update", Visit, id, %{"city" => nil}, stamp: stamp + 1),
      typed_write("update", Visit, id, %{"keeper_id" => user.id}, stamp: stamp + 2)
    ]

    capture_log(fn ->
      assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes), server())
    end)

    assert %Stop{city: nil} = stop = stored_stop(%{id: stored_visit(%{id: id}).stop_id})
    assert stop.keeper_id == user.id
  end

  test "keeps a moved value's clearing in the batch that made the row from an edit older than it" do
    stand_stop_move()

    user = create_user("cleared-twice@example.com")
    visit = create_visit(%{})
    stamp = stamp_above(visit) + 1_000_000

    set_revisions(Visit, visit.id, %{"stop_id" => stamp + 1})

    writes = [
      visit_update(visit, %{"city" => "Moss"}, stamp: stamp),
      visit_update(visit, %{"city" => nil}, stamp: stamp + 3),
      visit_update(visit, %{"keeper_id" => user.id}, stamp: stamp + 4)
    ]

    between = visit_update(visit, %{"city" => "Bergen"}, stamp: stamp + 2)

    capture_log(fn ->
      assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes), server())
    end)

    stop = stored_stop(%{id: stored_visit(visit).stop_id})

    assert %Stop{city: nil} = stop
    assert stop.__meta__.revisions[:city] == stamp + 4

    capture_log(fn ->
      assert {:ok,
              %{"overridden_values" => %{"0" => %{"city" => "Bergen"}}, "status" => "confirmed"}} =
               run(envelope([between]), server())
    end)

    assert stored_stop(stop) == stop
  end

  test "makes the row of an old update's moved value when the batch's own to-one loses to a newer clearing" do
    stand_stop_move()

    stop = create_stop(%{city: "Oslo"})
    visit = create_visit(%{})
    stamp = stamp_above(visit) + 1_000_000

    set_revisions(Visit, visit.id, %{"stop_id" => stamp + 1})

    writes = [
      visit_update(visit, %{"stop_id" => stop.id}, stamp: stamp),
      visit_update(visit, %{"city" => "Moss"}, stamp: stamp + 2)
    ]

    assert {:ok, %{"status" => "confirmed"} = answer} = run(envelope(writes), server())
    refute Map.has_key?(answer, "untranslated_values")

    assert %Stop{city: "Moss"} = made = stored_stop(%{id: stored_visit(visit).stop_id})
    assert made.id != stop.id
    assert stored_stop(stop) == stop
  end

  test "keeps a newer moved value sent after the update of its batch that made the row" do
    stand_stop_move()

    user = create_user("later@example.com")
    visit = create_visit(%{})
    stamp = stamp_above(visit) + 1_000_000

    writes = [
      visit_update(visit, %{"keeper_id" => user.id}, stamp: stamp),
      visit_update(visit, %{"city" => "Bergen"}, stamp: stamp + 2)
    ]

    between = visit_update(visit, %{"city" => "Moss"}, stamp: stamp + 1)

    assert run(envelope(writes), server()) == confirmed(%{})

    stop = stored_stop(%{id: stored_visit(visit).stop_id})

    assert {:ok, %{"overridden_values" => %{"0" => %{"city" => "Moss"}}, "status" => "confirmed"}} =
             run(envelope([between]), server())

    assert %Stop{city: "Bergen"} = stored_stop(stop)
  end

  test "gives a moved value the time of the row made when its write saw a later one than its own" do
    stand_stop_move()

    user = create_user("ahead@example.com")

    for {seen, offset} <- [
          {%{}, 2},
          {%{"city" => 1}, 2},
          {%{"city" => 2}, 0},
          {%{"city" => 3}, 0}
        ] do
      visit = create_visit(%{})
      stamp = stamp_above(visit) + 1_000_000
      base_revisions = Map.new(seen, fn {name, seen_offset} -> {name, stamp + seen_offset} end)

      writes = [
        visit_update(visit, %{"keeper_id" => user.id}, stamp: stamp),
        visit_update(visit, %{"city" => "Moss"}, base_revisions: base_revisions, stamp: stamp + 2)
      ]

      assert run(envelope(writes), server()) == confirmed(%{})

      stop = stored_stop(%{id: stored_visit(visit).stop_id})

      assert stop.city == "Moss"
      assert stop.__meta__.revisions[:city] == stamp + offset
    end
  end

  test "leaves out an old update's moved value when its row was pointed at another one after the row made" do
    stand_stop_move()

    user = create_user("repointed@example.com")
    visit = create_visit(%{})
    {older, newer} = older_and_newer(visit, user)

    assert run(envelope([newer]), server()) == confirmed(%{})

    made = stored_stop(%{id: stored_visit(visit).stop_id})
    stop = create_stop(%{city: "Oslo"})

    set_revisions(Visit, visit.id, %{"stop_id" => newer["stamp"] + 5_000_000})
    point_visit(visit, stop.id)

    assert_untranslated_values(visit, %{"city" => "Moss"}, stamp: older["stamp"])
    assert stored_stop(stop) == stop
    assert stored_stop(made) == made
  end

  test "leaves out an old update's moved value when a newer one pointed its row at one it made whole" do
    stand_stop_move()

    visit = create_visit(%{})
    stamp = stamp_above(visit) + 1_000_000
    later = stamp + 5_000_000
    id = Entity.generate_id()

    writes = [
      typed_write("create", Stop, id, %{"city" => "Oslo"}, stamp: later),
      visit_update(visit, %{"stop_id" => id}, stamp: later + 1)
    ]

    assert run(envelope(writes, data_model_digest: Model.digest()), server()) == confirmed(%{})

    stop = stored_stop(%{id: id})

    assert_untranslated_values(visit, %{"city" => "Moss"}, stamp: stamp)
    assert stored_stop(stop) == stop
  end

  defp point_visit(visit, stop_id) do
    statement = ~s|UPDATE "hologram_data"."#{visit_table()}" SET "stop_id" = $1 WHERE "id" = $2|

    {:ok, %{num_rows: 1}} =
      Connection.query(statement, [Codec.encode(stop_id, :id), Codec.encode(visit.id, :id)])
  end

  defp visit_table, do: Map.fetch!(DB.mapping(), Visit).table

  test "saves no moved value an old update sends back unchanged" do
    stand_stop_move()

    stop = create_stop(%{city: "Oslo"})
    visit = create_visit(%{stop_id: stop.id, title: "Old"})
    write = visit_update(visit, %{"city" => "Oslo", "keeper_id" => nil, "title" => "New"})

    assert run(envelope([write]), server()) ==
             confirmed(%{"0" => %{"city" => "Oslo", "keeper_id" => nil}})

    assert stored_visit(visit).title == "New"
    assert stored_stop(stop) == stop
  end

  test "answers a resent old update of a moved value without saving it again" do
    stand_stop_move()

    stop = create_stop(%{city: "Oslo"})
    visit = create_visit(%{stop_id: stop.id})
    batch = envelope([visit_update(visit, %{"city" => "Moss", "title" => "New"})])

    assert run(batch, server()) == confirmed(%{})
    assert stored_stop(stop).city == "Moss"

    DB.update!(Stop, stop.id, city: "Voss")

    assert run(batch, server()) == confirmed(%{})
    assert stored_stop(stop).city == "Voss"
  end

  # The oplog starts three hours ago, the batch's point is right after, and the file after it ran ten minutes
  # ago.
  defp stand_logged(added, ops) do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_digest, @current_version => Model.digest()},
      {added, ops},
      %{@old_version => minutes_ago(170), @current_version => minutes_ago(10)}
    )

    ModelHistory.record_model(@old_digest, Model.empty(), "0.5.0")
    insert_oplog_row(%{server_written_at: minutes_ago(180)})
  end

  # A visit's `city`, which the file after the batch's point makes the title from.
  defp stand_logged_title(term, city_opts \\ [optional: true]) do
    base =
      for op <- visit_base(), op[:name] not in [:keeper, :title] do
        if op[:name] == :city, do: %{op | opts: city_opts}, else: op
      end

    stand_logged(
      Enum.concat(base, [visit_member(Visit, :stop, Stop, optional: true)]),
      [
        visit_member(Visit, :title, :string, backfill: %Value{term: term}, optional: true),
        %{op: :delete_attribute, entity_type: Visit, name: :city}
      ]
    )
  end

  defp minutes_ago(minutes), do: DateTime.add(DateTime.utc_now(), -minutes, :minute)

  defp stamp_ago(minutes) do
    minutes
    |> minutes_ago()
    |> DateTime.to_unix(:microsecond)
  end

  # `Oplog.append/1` writes under the running model alone.
  defp log_old_edit(entity_type, id, minutes, new_data) do
    insert_oplog_row(%{
      authority: "rules",
      data_model_id: ModelHistory.model_id(@old_digest),
      entity_id: id,
      entity_type: entity_type,
      new_data: new_data,
      op: "update",
      server_written_at: minutes_ago(minutes),
      written_at: minutes_ago(minutes)
    })
  end

  # What the file after the batch's point removed of the row.
  defp log_removal(entity_type, id, old_data, digest \\ @old_digest) do
    effect = %{
      entity_id: id,
      entity_type: entity_type,
      new_data: %{},
      old_data: old_data,
      op: :update,
      server_written_at: minutes_ago(10),
      written_at: minutes_ago(10)
    }

    Oplog.append_encoded([effect], digest)
  end

  # Last edited an hour ago, by the revisions the migration left it with.
  defp create_migrated_visit(values) do
    visit = create_visit(values)
    set_revisions(Visit, visit.id, %{"stop_id" => stamp_ago(60), "title" => stamp_ago(60)})

    visit
  end

  test "leaves out an old update's value of a deleted field a newer edit had replaced, a resend too" do
    for term <- [
          {:name, [:city]},
          {:concat, [name: [:city], value: "!"]},
          {:concat, [name: [:city], name: [:stop, :label]]}
        ] do
      stand_logged_title(term)

      stop = create_stop(%{label: "North"})
      visit = create_migrated_visit(%{title: "Oslo"})
      log_old_edit(Visit, visit.id, 20, %{"city" => "Oslo"})

      for other <- [%{}, %{"stop_id" => stop.id}] do
        write = visit_update(visit, Map.put(other, "city", "Moss"), stamp: stamp_ago(30))
        batch = envelope([write])
        answer = confirmed(%{"0" => %{"city" => "Moss"}})

        log =
          capture_log(fn ->
            assert run(batch, server()) == answer
            assert run(batch, server()) == answer

            record_under_earlier_model(batch["replica_id"])
            assert run(batch, server()) == answer
          end)

        assert log == ""
      end

      assert %Visit{title: "Oslo"} = stored = stored_visit(visit)
      assert stored.stop_id == stop.id
    end
  end

  test "lands an old update's value of a deleted field unless the oplog has a newer edit of it" do
    stand_logged_title({:name, [:city]})

    # With no edit in the log, and with an older one, a newer one of another field and one of another row.
    unlogged = create_migrated_visit(%{title: "Oslo"})
    older = create_migrated_visit(%{title: "Oslo"})

    log_old_edit(Visit, older.id, 40, %{"city" => "Oslo"})
    log_old_edit(Visit, older.id, 20, %{"open" => true})
    log_old_edit(Visit, unlogged.id, 40, %{"open" => true})

    for visit <- [unlogged, older] do
      write = visit_update(visit, %{"city" => "Moss"}, stamp: stamp_ago(30))

      assert run(envelope([write]), server()) == confirmed(%{})
      assert stored_visit(visit).title == "Moss"
    end
  end

  test "keeps an old update's value of a deleted field in a row its batch makes" do
    stand_logged_title({:name, [:city]})

    id = Entity.generate_id()
    log_old_edit(Visit, id, 20, %{"city" => "Oslo"})

    writes = [
      typed_write("create", Visit, id, %{}, stamp: stamp_ago(31)),
      typed_write("update", Visit, id, %{"city" => "Moss"}, stamp: stamp_ago(30))
    ]

    assert run(envelope(writes), server()) == confirmed(%{})
    assert EntityOperations.get(Visit, id).title == "Moss"
  end

  # Whether the value lands would tell when the field last changed.
  test "lands an old update's value of a deleted field its sender may not read whatever the oplog has" do
    for {city_opts, open?} <- [{[optional: true], false}, {[server_only: true], true}] do
      stand_logged_title({:name, [:city]}, city_opts)

      visit = create_migrated_visit(%{open: open?, title: "Oslo"})
      log_old_edit(Visit, visit.id, 20, %{"city" => "Oslo"})
      write = visit_update(visit, %{"city" => "Moss"}, stamp: stamp_ago(30))

      assert run(envelope([write]), server()) == confirmed(%{})
      assert stored_visit(visit).title == "Moss"
    end
  end

  # A stop's `code` and `street`, which the file after the batch's point deletes once it made the visits' title
  # from the given term.
  defp stand_logged_stop_title(opts \\ []) do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :title]))
    term = Keyword.get(opts, :term, {:name, [:stop, :code]})
    delete = %{op: :delete_attribute, entity_type: Stop, name: :code}

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :code, :string, Keyword.get(opts, :code_opts, optional: true)),
        visit_member(Stop, :street, :string, optional: true),
        visit_member(Visit, :stop, Stop, optional: true)
      ]),
      [
        visit_member(Visit, :title, :string,
          backfill: %Value{term: term},
          optional: Keyword.get(opts, :optional, true)
        ),
        Map.merge(delete, Keyword.get(opts, :delete, %{})),
        Map.merge(%{delete | name: :street}, Keyword.get(opts, :delete, %{}))
      ]
    )
  end

  defp visit_create(id, stop, minutes \\ 29),
    do: typed_write("create", Visit, id, %{"stop_id" => stop.id}, stamp: stamp_ago(minutes))

  defp stop_update(stop, new_data, minutes \\ 30),
    do: typed_write("update", Stop, stop.id, new_data, stamp: stamp_ago(minutes))

  # The title the given writes leave a visit they create with, under the given stop.
  defp created_title(writes, stop) do
    id = Entity.generate_id()

    capture_log(fn ->
      assert {:ok, %{"status" => "confirmed"}} =
               run(envelope(Enum.concat(writes, [visit_create(id, stop)])), server())
    end)

    EntityOperations.get(Visit, id).title
  end

  test "fills an old create from what another row's field held when it was deleted" do
    for optional <- [false, true] do
      stand_logged_stop_title(optional: optional)

      stop = create_stop(%{label: "North"})
      log_removal(Stop, stop.id, %{"code" => "N1"})

      # Edited after the create was made, and before the deploy.
      edited = create_stop(%{label: "South"})
      log_old_edit(Stop, edited.id, 20, %{"code" => "S2"})
      log_removal(Stop, edited.id, %{"code" => "S2"})

      assert created_title([], stop) == "N1"
      assert created_title([], edited) == "S2"
    end
  end

  test "fills an old create from a deleted field the batch sets in another row, and one it doesn't" do
    term = {:concat, [name: [:stop, :street], value: " ", name: [:stop, :code]]}
    stand_logged_stop_title(optional: false, term: term)

    stop = create_stop(%{label: "North"})
    log_removal(Stop, stop.id, %{"code" => "N1", "street" => "Kai"})

    assert created_title([stop_update(stop, %{"street" => "Allé"})], stop) == "Allé N1"
  end

  test "fills an old create from the value that replaced another row's of a deleted field" do
    stand_logged_stop_title()

    stop = create_stop(%{label: "North"})
    log_old_edit(Stop, stop.id, 20, %{"code" => "new"})
    log_removal(Stop, stop.id, %{"code" => "new"})

    assert created_title([stop_update(stop, %{"code" => "old"})], stop) == "new"

    # The batch's own newer value wins, and the older one after it loses to that.
    winner = stop_update(stop, %{"code" => "newest"}, 15)

    assert created_title([winner], stop) == "newest"
    assert created_title([winner, stop_update(stop, %{"code" => "old"})], stop) == "newest"
  end

  # No removal is logged, so the log has the newer edit without what the field held when it was deleted.
  test "fills an old create from another row's replaced value of a deleted field when the log has no other" do
    for optional <- [false, true] do
      stand_logged_stop_title(optional: optional)

      stop = create_stop(%{label: "North"})
      log_old_edit(Stop, stop.id, 20, %{"code" => "new"})

      assert created_title([stop_update(stop, %{"code" => "old"})], stop) == "old"
    end
  end

  @doc false
  @spec counted(integer) :: String.t()
  def counted(count), do: "#{count}"

  test "fills an old create from another row's deleted counter as the batch's sets and increments leave it" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :title]))
    integer = %{op: :add_attribute, line: 1, type: :integer}
    code = %{entity_type: Stop, name: :code, opts: [optional: true]}
    tally = %{entity_type: Visit, name: :tally}
    opts = [backfill: %Value{term: {:name, [:stop, :code]}}, optional: true]
    term = {:function, __MODULE__, :counted, [:tally]}

    stand_logged(
      Enum.concat(base, [
        Map.merge(integer, code),
        visit_member(Visit, :stop, Stop, optional: true)
      ]),
      [
        integer
        |> Map.merge(tally)
        |> Map.put(:opts, opts),
        visit_member(Visit, :title, :string, backfill: %Value{term: term}, optional: true),
        Map.put(tally, :op, :delete_attribute),
        %{op: :delete_attribute, entity_type: Stop, name: :code}
      ]
    )

    set = &stop_update(&1, %{"code" => &2}, &3)

    increment = fn stop ->
      stop
      |> stop_update(%{}, 31)
      |> Map.put("attribute_ops", %{"code" => %{"increment" => 1}})
    end

    # The log knows only of the newer edit in the first stop, and what the second one's field held too.
    [unknown, known] = for label <- ["North", "South"], do: create_stop(%{label: label})
    for stop <- [unknown, known], do: log_old_edit(Stop, stop.id, 20, %{"code" => 7})
    log_removal(Stop, known.id, %{"code" => 7})

    for {stop, title} <- [{unknown, "8"}, {known, "8"}] do
      # The last value set is read when none is known to have won.
      last = if stop == unknown, do: 8, else: 5

      assert created_title([set.(stop, 5, 32), increment.(stop), set.(stop, last, 30)], stop) ==
               title
    end

    writes = [increment.(unknown), set.(unknown, 8, 30), set.(unknown, 9, 30)]

    assert created_title(writes, unknown) == "9"
  end

  # Without what the oplog says, the first update's value would land over the newer edit.
  test "leaves out a replaced value beside a write whose required fill would get a deleted field's nil" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:keeper, :title]))
    term = {:coalesce, [name: [:city], name: [:stop, :code]]}

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :code, :string, optional: true),
        visit_member(Stop, :street, :string, optional: true),
        visit_member(Visit, :stop, Stop, optional: true)
      ]),
      [
        visit_member(Visit, :title, :string, backfill: %Value{term: term}),
        %{op: :delete_attribute, entity_type: Visit, name: :city},
        %{op: :delete_attribute, entity_type: Stop, name: :code},
        %{op: :delete_attribute, entity_type: Stop, name: :street}
      ]
    )

    # The file logged the stop without a code, so it had none.
    stop = create_stop(%{label: "North"})
    log_removal(Stop, stop.id, %{"street" => "Kai"})

    replaced = create_migrated_visit(%{title: "Oslo"})
    log_old_edit(Visit, replaced.id, 20, %{"city" => "Oslo"})

    edited = create_visit(%{stop_id: stop.id, title: "Edited"})

    writes = [
      visit_update(replaced, %{"city" => "Moss"}, stamp: stamp_ago(30)),
      visit_update(edited, %{"city" => nil}, stamp: stamp_ago(29))
    ]

    capture_log(fn ->
      assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes), server())
    end)

    assert stored_visit(replaced).title == "Oslo"
    assert stored_visit(edited).title == "Edited"
  end

  # The tab is given the stop's label for the code, edited since the deploy.
  test "fills an old create from what another row's deleted field held, not from what the tab is given for it" do
    stand_logged_stop_title(
      delete: %{line: 2, opts: [old_clients_get: %Value{term: {:name, [:label]}}]}
    )

    stop = create_stop(%{label: "Edited"})
    log_removal(Stop, stop.id, %{"code" => "N1"})

    assert created_title([stop_update(stop, %{"code" => "Edited"})], stop) == "N1"
  end

  test "fills an old update's nil from what another row's field held when it was deleted" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper]))

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :code, :string, optional: true),
        visit_member(Visit, :stop, Stop, optional: true)
      ]),
      [
        %{
          op: :update_attribute,
          entity_type: Visit,
          line: 1,
          name: :title,
          changes: [optional: false, backfill: %Value{term: {:name, [:stop, :code]}}]
        },
        %{op: :delete_attribute, entity_type: Stop, name: :code}
      ]
    )

    stop = create_stop(%{label: "North"})
    log_old_edit(Stop, stop.id, 20, %{"code" => "new"})
    log_removal(Stop, stop.id, %{"code" => "new"})

    for earlier <- [[], [stop_update(stop, %{"code" => "old"})]] do
      visit = create_migrated_visit(%{stop_id: stop.id, title: "stored"})
      write = visit_update(visit, %{"title" => nil}, stamp: stamp_ago(29))

      capture_log(fn ->
        assert {:ok, %{"status" => "confirmed"}} =
                 run(envelope(Enum.concat(earlier, [write])), server())
      end)

      assert stored_visit(visit).title == "new"
    end
  end

  # The tab is given the stop's label for the code, edited since the deploy, and sends it back before a value
  # that loses to an edit made before it.
  test "fills an old update's nil from what replaced another row's value, not from what the tab is given" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper]))
    given = [old_clients_get: %Value{term: {:name, [:label]}}]

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :code, :string, optional: true),
        visit_member(Visit, :stop, Stop, optional: true)
      ]),
      [
        %{
          op: :update_attribute,
          entity_type: Visit,
          line: 1,
          name: :title,
          changes: [optional: false, backfill: %Value{term: {:name, [:stop, :code]}}]
        },
        %{op: :delete_attribute, entity_type: Stop, line: 2, name: :code, opts: given}
      ]
    )

    stop = create_stop(%{label: "Edited"})
    log_old_edit(Stop, stop.id, 20, %{"code" => "new"})
    log_removal(Stop, stop.id, %{"code" => "new"})
    visit = create_migrated_visit(%{stop_id: stop.id, title: "stored"})

    writes = [
      stop_update(stop, %{"code" => "Edited"}, 32),
      stop_update(stop, %{"code" => "old"}, 31),
      visit_update(visit, %{"title" => nil}, stamp: stamp_ago(29))
    ]

    capture_log(fn ->
      assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes), server())
    end)

    assert stored_visit(visit).title == "new"
  end

  @doc false
  @spec label_length(String.t()) :: non_neg_integer
  def label_length(label), do: String.length(label)

  # A stop's counter `code`, given to old tabs as its label's length. The file fills the nils of the visits'
  # `tally` from it, makes their title from that, and deletes both counters.
  defp stand_logged_counter do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :title]))
    counter = %{op: :add_attribute, line: 1, opts: [optional: true], type: :integer}
    deleted = %{op: :delete_attribute, line: 2}
    given = %Value{term: {:function, __MODULE__, :label_length, [:label]}}
    title = %Value{term: {:function, __MODULE__, :counted, [:tally]}}

    stand_logged(
      Enum.concat(base, [
        Map.merge(counter, %{entity_type: Stop, name: :code}),
        Map.merge(counter, %{entity_type: Visit, name: :tally}),
        visit_member(Visit, :stop, Stop, optional: true)
      ]),
      [
        %{
          op: :update_attribute,
          entity_type: Visit,
          line: 1,
          name: :tally,
          changes: [optional: false, backfill: %Value{term: {:name, [:stop, :code]}}]
        },
        visit_member(Visit, :title, :string, backfill: title, optional: true),
        Map.merge(deleted, %{
          entity_type: Visit,
          name: :tally,
          opts: [old_clients_get: %Value{term: {:value, 0}}]
        }),
        Map.merge(deleted, %{entity_type: Stop, name: :code, opts: [old_clients_get: given]})
      ]
    )
  end

  defp stop_increment(id, minutes) do
    "update"
    |> typed_write(Stop, id, %{}, stamp: stamp_ago(minutes))
    |> Map.put("attribute_ops", %{"code" => %{"increment" => 1}})
  end

  test "fills an old update's nil from the counter another row's value lost to, as the batch moves it" do
    stand_logged_counter()

    stop = create_stop(%{label: "North"})
    log_old_edit(Stop, stop.id, 20, %{"code" => 7})
    log_removal(Stop, stop.id, %{"code" => 7})

    sent = stop_update(stop, %{"code" => 5}, 33)
    lost = stop_update(stop, %{"code" => 9}, 31)

    # Without a value that lost, what the tab is given is moved.
    for {earlier, title} <- [
          {[sent, stop_increment(stop.id, 32)], "6"},
          {[sent, stop_increment(stop.id, 32), lost], "8"},
          {[sent, lost, stop_increment(stop.id, 30)], "8"}
        ] do
      visit = create_migrated_visit(%{stop_id: stop.id, title: "stored"})
      write = visit_update(visit, %{"tally" => nil}, stamp: stamp_ago(29))

      capture_log(fn ->
        assert {:ok, %{"status" => "confirmed"}} =
                 run(envelope(Enum.concat(earlier, [write])), server())
      end)

      assert stored_visit(visit).title == title
    end
  end

  # The oplog can't be asked about the id, and has nothing of a row the batch makes.
  test "refuses an old batch that moves a deleted counter of a row it makes under a malformed id" do
    stand_logged_counter()

    writes = [
      typed_write("create", Stop, "a-b", %{"label" => "North"}, stamp: stamp_ago(32)),
      stop_increment("a-b", 31),
      typed_write("create", Visit, Entity.generate_id(), %{"stop_id" => "a-b", "tally" => nil},
        stamp: stamp_ago(30)
      )
    ]

    capture_log(fn ->
      assert {:ok,
              %{
                "status" => "rejected",
                "rejection_write_index" => 0,
                "rejection_reason" => reason
              }} = run(envelope(writes), server())

      # The parse's, for the create's id.
      assert reason =~ ~s|["atype","aid"]|
    end)
  end

  test "fills no old create from another row's deleted field its sender may not read, or the log can't tell" do
    for {code_opts, open?, minutes} <- [
          {[optional: true], false, 29},
          {[optional: true, server_only: true], true, 29},
          {[optional: true], true, 179}
        ],
        optional <- [false, true] do
      stand_logged_stop_title(code_opts: code_opts, optional: optional)

      stop = create_stop(%{label: "North", open: open?})
      log_removal(Stop, stop.id, %{"code" => "N1"})
      id = Entity.generate_id()

      capture_log(fn ->
        answer = run(envelope([visit_create(id, stop, minutes)]), server())

        if optional do
          assert {:ok, %{"status" => "confirmed"}} = answer
          assert EntityOperations.get(Visit, id).title == nil
        else
          assert answer == rejected(0, :backfill_failed)
          assert EntityOperations.get(Visit, id) == nil
        end
      end)
    end
  end

  # The stop's `city` the batch knows was server-only, and the one there now is another field.
  defp stand_logged_city_again do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :title]))

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :city, :string, optional: true, server_only: true),
        visit_member(Visit, :stop, Stop, optional: true)
      ]),
      [
        visit_member(Visit, :title, :string,
          backfill: %Value{term: {:name, [:stop, :city]}},
          optional: true
        ),
        %{op: :delete_attribute, entity_type: Stop, name: :city},
        visit_member(Stop, :city, :string, optional: true)
      ]
    )
  end

  test "fills no old create from another row's deleted server-only field added again under its name" do
    stand_logged_city_again()

    stop = create_stop(%{city: "Voss"})
    log_removal(Stop, stop.id, %{"city" => "Oslo"})

    assert created_title([], stop) == nil
  end

  test "lands no old update's value of a deleted server-only field in the one added again under its name" do
    stand_logged_city_again()

    stop = create_stop(%{city: "Voss"})

    # Above the revision of the new field, so only the delete keeps the value out.
    write =
      typed_write("update", Stop, stop.id, %{"city" => "Oslo", "label" => "North"},
        stamp: stamp_above(stop)
      )

    assert_left_out(write, %{"city" => "Oslo"})
    assert %Stop{city: "Voss", label: "North"} = stored_stop(stop)
  end

  # Its access rules went with the type.
  test "refuses an old create whose required field is filled from a row of a deleted type" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :title]))

    stand_logged(
      Enum.concat(base, [
        %{op: :create_entity_type, entity_type: Module21},
        visit_member(Module21, :code, :string, optional: true),
        visit_member(Visit, :spot, Module21, optional: true)
      ]),
      [
        visit_member(Visit, :title, :string, backfill: %Value{term: {:name, [:spot, :code]}}),
        %{op: :delete_relationship, entity_type: Visit, name: :spot},
        %{op: :delete_entity_type, entity_type: Module21}
      ]
    )

    spot_id = Entity.generate_id()
    log_removal(Module21, spot_id, %{"code" => "N1"})

    write =
      typed_write("create", Visit, Entity.generate_id(), %{"spot_id" => spot_id},
        stamp: stamp_ago(29)
      )

    capture_log(fn ->
      assert run(envelope([write]), server()) == rejected(0, :backfill_failed)
    end)
  end

  # The visits' title is made from the code of the stop their `spot` pointed at, both deleted by the file.
  defp stand_logged_spot_title do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :title]))

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :code, :string, optional: true),
        visit_member(Visit, :spot, Stop, optional: true)
      ]),
      [
        visit_member(Visit, :title, :string,
          backfill: %Value{term: {:name, [:spot, :code]}},
          optional: true
        ),
        %{op: :delete_attribute, entity_type: Stop, name: :code},
        %{op: :delete_relationship, entity_type: Visit, name: :spot}
      ]
    )
  end

  test "fills an old update of a deleted reference from its row's deleted field unless a newer edit was made" do
    stand_logged_spot_title()

    [north, south] = for label <- ["North", "South"], do: create_stop(%{label: label})
    log_removal(Stop, north.id, %{"code" => "N1"})
    log_removal(Stop, south.id, %{"code" => "S2"})

    for {newer?, title} <- [{true, "S2"}, {false, "Edited"}] do
      visit = create_migrated_visit(%{title: "N1"})
      log_removal(Visit, visit.id, %{"spot_id" => north.id})
      log_fill(Visit, visit.id, %{"title" => "N1"})
      DB.update!(Visit, visit.id, title: "Edited")

      stamp = if newer?, do: stamp_above(stored_visit(visit)), else: stamp_ago(30)
      write = visit_update(visit, %{"spot_id" => south.id}, stamp: stamp)

      capture_log(fn ->
        assert {:ok, %{"status" => "confirmed"}} = run(envelope([write]), server())
      end)

      assert stored_visit(visit).title == title
    end
  end

  test "fills an old create through another row's reference deleted since, from a deleted field" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :title]))

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :code, :string, optional: true),
        visit_member(Stop, :zone, Stop, optional: true),
        visit_member(Visit, :stop, Stop, optional: true)
      ]),
      [
        visit_member(Visit, :title, :string,
          backfill: %Value{term: {:name, [:stop, :zone, :code]}}
        ),
        %{op: :delete_attribute, entity_type: Stop, name: :code},
        %{op: :delete_relationship, entity_type: Stop, name: :zone}
      ]
    )

    zone = create_stop(%{label: "Zone"})
    log_removal(Stop, zone.id, %{"code" => "Z9"})
    stop = create_stop(%{label: "North"})
    log_removal(Stop, stop.id, %{"code" => "N1", "zone_id" => zone.id})

    assert created_title([], stop) == "Z9"
  end

  test "fills the row made for an old create from another row's deleted field" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper]))
    [add_city, _add_keeper] = add_stop_fields()

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :code, :string, optional: true),
        visit_member(Visit, :spot, Stop, optional: true)
      ]),
      [
        add_city,
        add_stop(city: {:name, [:spot, :code]}),
        %{op: :delete_attribute, entity_type: Stop, name: :code},
        %{op: :delete_relationship, entity_type: Visit, name: :spot}
      ]
    )

    spot = create_stop(%{label: "North"})
    log_removal(Stop, spot.id, %{"code" => "N1"})
    id = Entity.generate_id()
    write = typed_write("create", Visit, id, %{"spot_id" => spot.id}, stamp: stamp_ago(29))

    capture_log(fn ->
      assert {:ok, %{"status" => "confirmed"}} = run(envelope([write]), server())
    end)

    assert made_id = EntityOperations.get(Visit, id).stop_id
    assert made_id != spot.id
    assert stored_stop(%{id: made_id}).city == "N1"
  end

  test "answers a resend of an old create filled from another row's deleted field as first" do
    stand_logged_stop_title(optional: false)

    stop = create_stop(%{label: "North"})
    log_removal(Stop, stop.id, %{"code" => "N1"})
    id = Entity.generate_id()
    batch = envelope([visit_create(id, stop)])

    capture_log(fn ->
      assert {:ok, %{"status" => "confirmed"}} = first = run(batch, server())
      assert EntityOperations.get(Visit, id).title == "N1"

      DB.update!(Visit, id, title: "Edited")
      assert run(batch, server()) == first

      # Trimmed since, the oplog has no value for the title, which a create is refused without.
      {:ok, _result} = Connection.query(~s|DELETE FROM "hologram_system"."oplog"|, [])

      assert run(envelope([visit_create(Entity.generate_id(), stop)]), server()) ==
               rejected(0, :backfill_failed)

      assert run(batch, server()) == first
    end)

    assert EntityOperations.get(Visit, id).title == "Edited"
  end

  # The stop's area is made from its code, and the title, which is required, from the area.
  test "fills an old create from a field made from a value a newer edit had replaced" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :title]))

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :code, :string, optional: true),
        visit_member(Visit, :stop, Stop, optional: true)
      ]),
      [
        visit_member(Stop, :area, :string,
          backfill: %Value{term: {:name, [:code]}},
          optional: true
        ),
        %{op: :delete_attribute, entity_type: Stop, name: :code},
        visit_member(Visit, :title, :string, backfill: %Value{term: {:name, [:stop, :area]}}),
        %{op: :delete_attribute, entity_type: Stop, name: :area}
      ]
    )

    stop = create_stop(%{label: "North"})
    log_old_edit(Stop, stop.id, 20, %{"code" => "new"})
    id = Entity.generate_id()

    writes = [
      typed_write("update", Stop, stop.id, %{"code" => "old"}, stamp: stamp_ago(30)),
      typed_write("create", Visit, id, %{"stop_id" => stop.id}, stamp: stamp_ago(29))
    ]

    capture_log(fn ->
      assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes), server())
    end)

    assert EntityOperations.get(Visit, id).title == "old"
  end

  # A stop's city, which holds eight characters, is made under the given name from the code of its area,
  # deleted by the same file.
  defp stand_logged_city(name, later \\ []) do
    base = Enum.reject(visit_base(), &(&1[:name] == :city))
    fill = %Value{term: {:name, [:area, :code]}}

    stand_logged(
      Enum.concat(base, [visit_member(Stop, :code, :string, optional: true)]),
      [
        visit_member(Stop, name, :string, backfill: fill, optional: true),
        %{op: :delete_attribute, entity_type: Stop, name: :code}
        | later
      ]
    )
  end

  # The answer to an old create of a stop in the given area, and the stop.
  defp answer_city(area) do
    id = Entity.generate_id()
    write = typed_write("create", Stop, id, %{"area_id" => area.id}, stamp: stamp_ago(29))

    {answer, _log} = with_log(fn -> run(envelope([write]), server()) end)

    {answer, stored_stop(%{id: id})}
  end

  # The oplog knows nothing of the second area, so its stop is what a batch gets with no value from the log.
  test "lands an old create without another row's deleted value that breaks the filled field's rules" do
    stand_logged_city(:city)

    [long, unknown, short] = for label <- ["A", "B", "C"], do: create_stop(%{label: label})
    log_removal(Stop, long.id, %{"code" => "Longer than eight"})
    log_removal(Stop, short.id, %{"code" => "Oslo"})

    assert {answer, %Stop{city: nil}} = answer_city(long)
    assert {^answer, %Stop{city: nil}} = answer_city(unknown)
    assert answer == confirmed(%{})
    assert {^answer, %Stop{city: "Oslo"}} = answer_city(short)
  end

  test "judges another row's deleted value by the rules of the field it's in once the later steps ran" do
    stand_logged_city(:town, [
      %{op: :rename_attribute, entity_type: Stop, from: :town, to: :city}
    ])

    area = create_stop(%{label: "North"})
    log_removal(Stop, area.id, %{"code" => "Longer than eight"})

    assert {answer, %Stop{city: nil}} = answer_city(area)
    assert answer == confirmed(%{})
  end

  test "lands an old create without a value made in two steps from another row's deleted one" do
    base = Enum.reject(visit_base(), &(&1[:name] == :city))

    stand_logged(
      Enum.concat(base, [visit_member(Stop, :code, :string, optional: true)]),
      [
        visit_member(Stop, :draft, :string,
          backfill: %Value{term: {:name, [:area, :code]}},
          optional: true
        ),
        visit_member(Stop, :city, :string,
          backfill: %Value{term: {:name, [:draft]}},
          optional: true
        ),
        %{op: :delete_attribute, entity_type: Stop, name: :draft},
        %{op: :delete_attribute, entity_type: Stop, name: :code}
      ]
    )

    [long, unknown, short] = for label <- ["A", "B", "C"], do: create_stop(%{label: label})
    log_removal(Stop, long.id, %{"code" => "Longer than eight"})
    log_removal(Stop, short.id, %{"code" => "Oslo"})

    assert {answer, %Stop{city: nil}} = answer_city(long)
    assert {^answer, %Stop{city: nil}} = answer_city(unknown)
    assert {^answer, %Stop{city: "Oslo"}} = answer_city(short)
  end

  test "refuses an old create whose required field another row's deleted value breaks the rules of" do
    base = Enum.reject(visit_base(), &(&1[:name] == :city))

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :city, :string, optional: true),
        visit_member(Stop, :code, :string, optional: true),
        %{op: :create_entity_type, entity_type: Place},
        visit_member(Place, :city, :string, optional: true),
        visit_member(Place, :spot, Stop, optional: true)
      ]),
      [
        visit_member(Place, :street, :string, backfill: %Value{term: {:name, [:spot, :code]}}),
        %{op: :delete_attribute, entity_type: Stop, name: :code},
        %{op: :delete_relationship, entity_type: Place, name: :spot}
      ]
    )

    [long, unknown, short] = for label <- ["A", "B", "C"], do: create_stop(%{label: label})
    log_removal(Stop, long.id, %{"code" => "Longer than eight"})
    log_removal(Stop, short.id, %{"code" => "Main"})

    answer = fn spot ->
      id = Entity.generate_id()
      write = typed_write("create", Place, id, %{"spot_id" => spot.id}, stamp: stamp_ago(29))
      {answer, _log} = with_log(fn -> run(envelope([write]), server()) end)

      {answer, EntityOperations.get(Place, id)}
    end

    assert answer.(long) == {rejected(0, :backfill_failed), nil}
    assert answer.(unknown) == answer.(long)
    assert {{:ok, %{"status" => "confirmed"}}, %Place{street: "Main"}} = answer.(short)
  end

  test "lands the row made for an old create without another row's deleted value that breaks its rules" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper]))
    [add_city, add_keeper] = add_stop_fields()

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :code, :string, optional: true),
        visit_member(Visit, :spot, Stop, optional: true)
      ]),
      [
        add_city,
        add_keeper,
        visit_member(Visit, :stop, Stop,
          backfill: %Value{
            term: {:create, [city: {:name, [:spot, :code]}, label: {:name, [:title]}]}
          },
          optional: true
        ),
        %{op: :delete_attribute, entity_type: Stop, name: :code},
        %{op: :delete_relationship, entity_type: Visit, name: :spot}
      ]
    )

    [long, unknown] = for label <- ["A", "B"], do: create_stop(%{label: label})
    log_removal(Stop, long.id, %{"code" => "Longer than eight"})

    [made, same] =
      for spot <- [long, unknown] do
        id = Entity.generate_id()
        new_data = %{"spot_id" => spot.id, "title" => "North"}
        write = typed_write("create", Visit, id, new_data, stamp: stamp_ago(29))

        {answer, _log} = with_log(fn -> run(envelope([write]), server()) end)
        assert {:ok, %{"status" => "confirmed"}} = answer

        made_id = EntityOperations.get(Visit, id).stop_id

        %{id: made_id}
        |> stored_stop()
        |> Map.take([:city, :label])
      end

    assert made == %{city: nil, label: "North"}
    assert same == made
  end

  # The note is made from another row's deleted code, so the oplog is asked.
  test "refuses an old create whose own row's value breaks the rules of the field filled from it" do
    base = Enum.reject(visit_base(), &(&1[:name] == :city))
    deleted = &%{op: :delete_attribute, entity_type: Stop, name: &1}

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :code, :string, optional: true),
        visit_member(Stop, :first, :string, optional: true),
        visit_member(Visit, :stop, Stop, optional: true)
      ]),
      [
        visit_member(Stop, :city, :string,
          backfill: %Value{term: {:name, [:first]}},
          optional: true
        ),
        visit_member(Visit, :note, :string,
          backfill: %Value{term: {:name, [:stop, :code]}},
          optional: true
        ),
        %{op: :delete_attribute, entity_type: Visit, name: :note},
        deleted.(:code),
        deleted.(:first)
      ]
    )

    write =
      typed_write("create", Stop, Entity.generate_id(), %{"first" => "Longer than eight"},
        stamp: stamp_ago(29)
      )

    {:error, violations} = Entity.validate(Stop, %{city: "Longer than eight"})

    capture_log(fn -> assert run(envelope([write]), server()) == rejected(0, violations) end)
  end

  # The visits' note, made from the stop's deleted code, has the oplog asked about other rows. The city made is
  # too long, so the batch is translated again without settling it.
  test "leaves out an old update's value too long for the field it settles, other rows' fields read or not" do
    base = Enum.reject(visit_base(), &(&1[:name] == :city))
    deleted = &%{op: :delete_attribute, entity_type: &1, name: &2}
    full = {:concat, [name: [:first], value: " ", name: [:last]]}
    note = %Value{term: {:name, [:stop, :code]}}

    from_other_row = [
      visit_member(Visit, :note, :string, backfill: note, optional: true),
      deleted.(Visit, :note)
    ]

    for ops <- [[], from_other_row] do
      stand_logged(
        Enum.concat(base, [
          visit_member(Stop, :code, :string, optional: true),
          visit_member(Stop, :first, :string, optional: true),
          visit_member(Stop, :last, :string, optional: true),
          visit_member(Visit, :stop, Stop, optional: true)
        ]),
        Enum.concat([
          [visit_member(Stop, :city, :string, backfill: %Value{term: full}, optional: true)],
          ops,
          Enum.map([:code, :first, :last], &deleted.(Stop, &1))
        ])
      )

      [short, long] =
        for first <- ["Bo", "Maximilian"] do
          stop = create_stop(%{city: "Ann Lee"})
          set_revisions(Stop, stop.id, %{"city" => stamp_ago(10)})
          log_removal(Stop, stop.id, %{"first" => "Ann", "last" => "Lee"})
          log_fill(Stop, stop.id, %{"city" => "Ann Lee"})

          write = stop_update(stop, %{"first" => first})
          batch = envelope([write])
          {answer, _log} = with_log(fn -> run(batch, server()) end)

          assert run(batch, server()) == answer
          {answer, stored_stop(stop).city}
        end

      # A value within the rules settles the city.
      assert short == {confirmed(%{}), "Bo Lee"}

      left_out = %{"0" => %{"first" => "Maximilian"}}
      assert {{:ok, answer}, "Ann Lee"} = long

      assert %{
               "overridden_values" => ^left_out,
               "status" => "confirmed",
               "untranslated_values" => ^left_out
             } = answer
    end
  end

  # An old create's answer and the row it left, the first time and sent again.
  defp answer_twice(entity_type, new_data, server) do
    id = Entity.generate_id()
    batch = envelope([typed_write("create", entity_type, id, new_data, stamp: stamp_ago(29))])

    {answer, _log} =
      with_log(fn ->
        first = run(batch, server)
        assert run(batch, server) == first

        first
      end)

    {answer, EntityOperations.get(entity_type, id), batch}
  end

  defp logs_elsewhere(batch) do
    %{translation: translation} =
      Record.find(batch["replica_id"], batch["seq"], batch["batch_id"])

    translation["logs_elsewhere"]
  end

  # A stop's keeper is made from the host of its area, a reference the same file deletes.
  defp stand_logged_keeper(added \\ [], ops \\ [], deleted \\ []) do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper]))

    stand_logged(
      Enum.concat([base, [visit_member(Stop, :host, Module14, optional: true)], added]),
      Enum.concat([
        [
          visit_member(Stop, :keeper, Module14,
            backfill: %Value{term: {:name, [:area, :host]}},
            optional: true
          )
        ],
        ops,
        [%{op: :delete_relationship, entity_type: Stop, name: :host} | deleted]
      ])
    )
  end

  # The oplog knows nothing of the last area in each of the tests below, so its row is what a batch gets with
  # no value from the log.
  test "lands an old create without another row's deleted reference to a row gone since" do
    stand_logged_keeper()

    keeper = create_user("keeper@example.com")
    [gone, there, unknown] = for label <- ["A", "B", "C"], do: create_stop(%{label: label})
    log_removal(Stop, gone.id, %{"host_id" => Entity.generate_id()})
    log_removal(Stop, there.id, %{"host_id" => keeper.id})

    assert {answer, %Stop{keeper_id: nil}, batch} =
             answer_twice(Stop, %{"area_id" => gone.id}, server())

    assert {^answer, %Stop{keeper_id: nil}, _batch} =
             answer_twice(Stop, %{"area_id" => unknown.id}, server())

    assert answer == confirmed(%{})
    refute logs_elsewhere(batch)

    keeper_id = keeper.id

    assert {^answer, %Stop{keeper_id: ^keeper_id}, batch} =
             answer_twice(Stop, %{"area_id" => there.id}, server())

    assert logs_elsewhere(batch)
  end

  # Rewritten with the oplog's value, the batch would have a write more, for the stop made, and the resend's
  # answer would be given without the title that won.
  test "answers a resend of an old batch landed without another row's deleted reference as first" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper]))
    given = [keeper: {:name, [:spot, :host]}]

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :host, Module14, optional: true),
        visit_member(Visit, :spot, Stop, optional: true)
      ]),
      [
        visit_member(Stop, :keeper, Module14, optional: true),
        visit_member(Visit, :stop, Stop,
          backfill: %Value{term: {:create, given}},
          optional: true
        ),
        visit_delete(:delete_relationship, Stop, :host, [:keeper]),
        visit_delete(:delete_relationship, Visit, :spot, [:stop])
      ]
    )

    spot = create_stop(%{label: "A"})
    log_removal(Stop, spot.id, %{"host_id" => Entity.generate_id()})

    edited = create_visit(%{title: "New"})
    id = Entity.generate_id()

    batch =
      envelope([
        typed_write("create", Visit, id, %{"spot_id" => spot.id}, stamp: stamp_ago(29)),
        visit_update(edited, %{"title" => "Old"}, stamp: stamp_ago(29))
      ])

    capture_log(fn ->
      assert {:ok, %{"replacement_values" => %{"1" => %{"title" => "New"}}}} =
               first = run(batch, server())

      assert run(batch, server()) == first

      # A record of an older version says nothing of the oplog's part.
      statement =
        ~s(UPDATE "hologram_system"."write_batch" SET "translation" = "translation" - $1)

      assert {:ok, _result} = Connection.query(statement, ["logs_elsewhere"])
      assert logs_elsewhere(batch) == nil
      assert run(batch, server()) == first
    end)

    assert EntityOperations.get(Visit, id).stop_id == nil
  end

  test "lands an old create without another row's deleted value an access rule denies" do
    stand_logged(
      [
        %{op: :create_entity_type, entity_type: Module14},
        visit_member(Module14, :email, :string, []),
        %{op: :create_entity_type, entity_type: Trip},
        visit_member(Trip, :host, Module14, optional: true),
        %{op: :create_entity_type, entity_type: Place},
        visit_member(Place, :street, :string, []),
        visit_member(Place, :trip, Trip, optional: true)
      ],
      [
        visit_member(Place, :author, Module14,
          backfill: %Value{term: {:name, [:trip, :host]}},
          optional: true
        ),
        %{op: :delete_relationship, entity_type: Trip, name: :host}
      ]
    )

    [sender, other] =
      for email <- ["sender@example.com", "other@example.com"], do: create_user(email)

    [others, own, unknown] =
      for title <- ["A", "B", "C"] do
        %{title: title}
        |> Trip.new()
        |> DB.create!()
      end

    log_removal(Trip, others.id, %{"host_id" => other.id})
    log_removal(Trip, own.id, %{"host_id" => sender.id})

    answer = &answer_twice(Place, %{"street" => "Main", "trip_id" => &1.id}, server(sender.id))

    assert {first, %Place{author_id: nil, street: "Main"}, _batch} = answer.(others)
    assert {^first, %Place{author_id: nil}, _batch} = answer.(unknown)
    assert first == confirmed(%{})

    sender_id = sender.id
    assert {^first, %Place{author_id: ^sender_id}, _batch} = answer.(own)
  end

  # A row's given unique field is made from the code of the stop it points at.
  defp stand_logged_unique(field, opts) do
    others = Enum.reject([:code, :slug], &(&1 == field))

    stand_logged(
      Enum.concat([
        visit_base(),
        [
          visit_member(Stop, :code, :string, optional: true),
          %{op: :create_entity_type, entity_type: Module19},
          visit_member(Module19, :spot, Stop, optional: true)
        ],
        Enum.map(others, &visit_member(Module19, &1, :string, optional: true))
      ]),
      [
        visit_member(Module19, field, :string, [
          {:backfill, %Value{term: {:name, [:spot, :code]}}} | opts
        ]),
        %{op: :delete_attribute, entity_type: Stop, name: :code},
        %{op: :delete_relationship, entity_type: Module19, name: :spot}
      ]
    )

    [taken, free, unknown] = for label <- ["A", "B", "C"], do: create_stop(%{label: label})
    log_removal(Stop, taken.id, %{"code" => "N1"})
    log_removal(Stop, free.id, %{"code" => "N2"})

    %{code: "N1", slug: "N1"}
    |> Module19.new()
    |> DB.create!()

    {taken, free, unknown}
  end

  test "lands an old create without another row's deleted value taken in a unique field" do
    {taken, free, unknown} = stand_logged_unique(:code, optional: true)
    answer = &answer_twice(Module19, %{"slug" => &2, "spot_id" => &1.id}, server())

    assert {{:ok, %{"status" => "confirmed"}}, %Module19{code: nil, slug: "a"}, _batch} =
             answer.(taken, "a")

    assert {{:ok, %{"status" => "confirmed"}}, %Module19{code: nil, slug: "b"}, _batch} =
             answer.(unknown, "b")

    assert {{:ok, %{"status" => "confirmed"}}, %Module19{code: "N2"}, _batch} = answer.(free, "c")
  end

  test "refuses an old create whose required field would hold another row's deleted value taken since" do
    {taken, free, unknown} = stand_logged_unique(:slug, [])
    answer = &answer_twice(Module19, %{"spot_id" => &1.id}, server())

    assert {refusal, nil, _batch} = answer.(taken)
    assert {^refusal, nil, _batch} = answer.(unknown)
    assert refusal == rejected(0, :backfill_failed)
    assert {{:ok, %{"status" => "confirmed"}}, %Module19{slug: "N2"}, _batch} = answer.(free)
  end

  # A visit's title and a row's code, which is unique, are made from the code of the stop each points at, a stop's
  # city from its first and last name, and a project's code, unique too, from its nick.
  defp stand_logged_clash(title_opts \\ [optional: true]) do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :title]))
    optional = &visit_member(&1, &2, &3, optional: true)
    code = {:backfill, %Value{term: {:name, [:spot, :code]}}}
    full = %Value{term: {:concat, [name: [:first], value: " ", name: [:last]]}}
    nick = %Value{term: {:name, [:nick]}}

    stand_logged(
      Enum.concat(base, [
        optional.(Stop, :code, :string),
        optional.(Stop, :first, :string),
        optional.(Stop, :last, :string),
        %{op: :create_entity_type, entity_type: Project},
        optional.(Project, :nick, :string),
        optional.(Visit, :spot, Stop),
        %{op: :create_entity_type, entity_type: Module19},
        visit_member(Module19, :slug, :string, []),
        optional.(Module19, :spot, Stop)
      ]),
      [
        visit_member(Stop, :city, :string, backfill: full, optional: true),
        visit_member(Project, :code, :string, backfill: nick, optional: true),
        visit_member(Module19, :code, :string, [code, {:optional, true}]),
        visit_member(Visit, :title, :string, [code | title_opts]),
        %{op: :delete_attribute, entity_type: Stop, name: :code},
        %{op: :delete_attribute, entity_type: Stop, name: :first},
        %{op: :delete_attribute, entity_type: Stop, name: :last},
        %{op: :delete_attribute, entity_type: Project, name: :nick},
        %{op: :delete_relationship, entity_type: Module19, name: :spot},
        %{op: :delete_relationship, entity_type: Visit, name: :spot}
      ]
    )
  end

  defp create_coded(code) do
    %{code: code, slug: code}
    |> Module19.new()
    |> DB.create!()
  end

  # A stop with what the file removed of it.
  defp create_removed_stop(old_data, values \\ %{}) do
    stop = create_stop(values)
    log_removal(Stop, stop.id, old_data)

    stop
  end

  defp coded_create(id, stop) do
    new_data = %{"slug" => id, "spot_id" => stop.id}

    typed_write("create", Module19, id, new_data, stamp: stamp_ago(29))
  end

  defp stored_code(id), do: EntityOperations.get(Module19, id).code

  # The batch the given writes landed in, answered the same when sent again.
  defp land_twice(writes, server \\ server()) do
    batch = envelope(writes)

    capture_log(fn ->
      assert {:ok, %{"status" => "confirmed"}} = first = run(batch, server)
      assert run(batch, server) == first
    end)

    batch
  end

  defp recorded_ways(batch) do
    %{translation: translation} =
      Record.find(batch["replica_id"], batch["seq"], batch["batch_id"])

    translation["ways"]
  end

  test "keeps another row's deleted value in an old create beside one whose own is taken in a unique field" do
    for title_opts <- [[], [optional: true]], place <- ["0", "1"] do
      stand_logged_clash(title_opts)

      code = Entity.generate_id()
      create_coded(code)

      stop = create_removed_stop(%{"code" => code})
      [clashing, filled] = [Entity.generate_id(), Entity.generate_id()]
      writes = [coded_create(clashing, stop), spot_create(filled, stop)]
      batch = land_twice(if place == "0", do: writes, else: Enum.reverse(writes))

      assert stored_code(clashing) == nil
      assert EntityOperations.get(Visit, filled).title == code
      assert recorded_ways(batch) == %{place => "log"}
    end
  end

  test "keeps another row's deleted value in an old create beside one whose own an access rule denies" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :title]))
    to_trip = &visit_member(&1, :trip, Trip, optional: true)

    stand_logged(
      Enum.concat(base, [
        %{op: :create_entity_type, entity_type: Trip},
        visit_member(Trip, :code, :string, optional: true),
        visit_member(Trip, :host, Module14, optional: true),
        %{op: :create_entity_type, entity_type: Place},
        visit_member(Place, :street, :string, []),
        to_trip.(Place),
        to_trip.(Visit)
      ]),
      [
        visit_member(Place, :author, Module14,
          backfill: %Value{term: {:name, [:trip, :host]}},
          optional: true
        ),
        visit_member(Visit, :title, :string,
          backfill: %Value{term: {:name, [:trip, :code]}},
          optional: true
        ),
        %{op: :delete_attribute, entity_type: Trip, name: :code},
        %{op: :delete_relationship, entity_type: Trip, name: :host},
        %{op: :delete_relationship, entity_type: Visit, name: :trip}
      ]
    )

    [sender, other] =
      for email <- ["sender@example.com", "other@example.com"], do: create_user(email)

    trip =
      %{title: "A"}
      |> Trip.new()
      |> DB.create!()

    log_removal(Trip, trip.id, %{"code" => "N1", "host_id" => other.id})
    [denied, filled] = [Entity.generate_id(), Entity.generate_id()]
    new_data = %{"trip_id" => trip.id}

    land_twice(
      [
        typed_write("create", Place, denied, Map.put(new_data, "street", "Main"),
          stamp: stamp_ago(29)
        ),
        typed_write("create", Visit, filled, new_data, stamp: stamp_ago(29))
      ],
      server(sender.id)
    )

    assert %Place{author_id: nil, street: "Main"} = EntityOperations.get(Place, denied)
    assert EntityOperations.get(Visit, filled).title == "N1"
  end

  test "lands the first of two old creates with the same deleted value in a unique field with it" do
    stand_logged_clash()

    ids = [Entity.generate_id(), Entity.generate_id()]
    stops = for _id <- ids, do: create_removed_stop(%{"code" => "N2"})

    ids
    |> Enum.zip_with(stops, &coded_create/2)
    |> land_twice()

    assert Enum.map(ids, &stored_code/1) == ["N2", nil]
  end

  test "keeps other rows' deleted values in an old create beside two whose own are taken in a unique field" do
    stand_logged_clash()

    [one, two] =
      for code <- ["N1", "N2"] do
        create_coded(code)
        create_removed_stop(%{"code" => code})
      end

    [first, second, filled] = for _place <- 1..3, do: Entity.generate_id()

    batch =
      land_twice([coded_create(first, one), spot_create(filled, one), coded_create(second, two)])

    assert Enum.map([first, second], &stored_code/1) == [nil, nil]
    assert EntityOperations.get(Visit, filled).title == "N1"
    assert recorded_ways(batch) == %{"0" => "log", "2" => "log"}
  end

  # A stop whose city the file made from its names, newer than the updates below.
  defp create_full_stop(values \\ %{}) do
    stop = create_stop(Map.put(values, :city, "Ann Lee"))
    set_revisions(Stop, stop.id, %{"city" => stamp_ago(10)})
    log_removal(Stop, stop.id, %{"code" => "N1", "first" => "Ann", "last" => "Lee"})
    log_fill(Stop, stop.id, %{"city" => "Ann Lee"})

    stop
  end

  test "keeps what the oplog gives an old batch's writes beside one that settles a value too long" do
    stand_logged_clash()

    [long, short] = [create_full_stop(), create_full_stop()]
    filled = Entity.generate_id()

    batch =
      land_twice([
        stop_update(long, %{"first" => "Maximilian"}),
        stop_update(short, %{"first" => "Bo"}),
        spot_create(filled, short)
      ])

    assert stored_stop(long).city == "Ann Lee"
    assert stored_stop(short).city == "Bo Lee"
    assert EntityOperations.get(Visit, filled).title == "N1"
    assert recorded_ways(batch) == %{"0" => "settling"}
  end

  # The code goes to the row settled or not. Settled it's taken, and otherwise it loses to the one the file made.
  test "keeps what the oplog gives an old batch's writes beside one that settles a value taken in a unique field" do
    stand_logged_clash()

    [_taken, project] =
      for code <- ["a", "b"] do
        project =
          %{code: code}
          |> Project.new()
          |> DB.create!()

        set_revisions(Project, project.id, %{"code" => stamp_ago(10)})
        log_removal(Project, project.id, %{"nick" => code})
        log_fill(Project, project.id, %{"code" => code})

        project
      end

    stop = create_full_stop()
    filled = Entity.generate_id()

    batch =
      land_twice([
        typed_write("update", Project, project.id, %{"nick" => "a"}, stamp: stamp_ago(30)),
        stop_update(stop, %{"first" => "Bo"}),
        spot_create(filled, stop)
      ])

    assert EntityOperations.get(Project, project.id).code == "b"
    assert stored_stop(stop).city == "Bo Lee"
    assert EntityOperations.get(Visit, filled).title == "N1"
    assert recorded_ways(batch) == %{"0" => "settling"}
  end

  # A batch gets five moves, and each create here takes one. Settling nothing for it changes nothing, so that
  # isn't counted.
  test "keeps other rows' deleted values in an old batch with up to five values taken in a unique field" do
    stand_logged_clash()
    create_coded("N1")

    for {count, title, ways} <- [{5, "N1", Map.new(1..5, &{"#{&1}", "log"})}, {6, nil, nil}] do
      stop = create_removed_stop(%{"code" => "N1"})
      filled = Entity.generate_id()
      clashing = for _place <- 1..count, do: Entity.generate_id()

      batch =
        land_twice([spot_create(filled, stop) | Enum.map(clashing, &coded_create(&1, stop))])

      assert Enum.map(clashing, &stored_code/1) == List.duplicate(nil, count)
      assert EntityOperations.get(Visit, filled).title == title
      assert recorded_ways(batch) == ways
    end
  end

  # A stop's city is made from the code of its area and a visit's title from the code of its stop. The given ops can
  # fill a field from that city.
  defp stand_copied_code(added, ops) do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :title]))
    filled = &visit_member(&1, &2, :string, backfill: %Value{term: {:name, &3}}, optional: true)

    stand_logged(
      Enum.concat([
        base,
        [
          visit_member(Stop, :code, :string, optional: true),
          visit_member(Visit, :spot, Stop, optional: true)
        ],
        added
      ]),
      Enum.concat([
        [filled.(Stop, :city, [:area, :code]), filled.(Visit, :title, [:spot, :code])],
        ops,
        [
          %{op: :delete_attribute, entity_type: Stop, name: :code},
          %{op: :delete_relationship, entity_type: Visit, name: :spot}
        ]
      ])
    )
  end

  # The given field of a type is made from the city of the stop its row points at.
  defp stand_copied_field(entity_type, name, added, opts) do
    copied = %Value{term: {:name, [:spot, :city]}}
    created = %{op: :create_entity_type, entity_type: entity_type}

    stand_copied_code(
      [created, visit_member(entity_type, :spot, Stop, optional: true) | added],
      [
        visit_member(entity_type, name, :string, [{:backfill, copied} | opts]),
        %{op: :delete_relationship, entity_type: entity_type, name: :spot}
      ]
    )
  end

  defp area_create(id, area),
    do: typed_write("create", Stop, id, %{"area_id" => area.id}, stamp: stamp_ago(29))

  test "keeps other rows' deleted values in an old batch beside a copy of one that is taken in a unique field" do
    for taken? <- [true, false] do
      slug = visit_member(Module19, :slug, :string, [])
      stand_copied_field(Module19, :code, [slug], optional: true)

      code = String.slice(Entity.generate_id(), -8, 8)
      if taken?, do: create_coded(code)

      area = create_removed_stop(%{"code" => code})
      [stop, row, visit] = for _place <- 1..3, do: Entity.generate_id()

      batch =
        land_twice([
          area_create(stop, area),
          coded_create(row, %{id: stop}),
          spot_create(visit, area)
        ])

      assert EntityOperations.get(Stop, stop).city == code
      assert stored_code(row) == if(taken?, do: nil, else: code)
      assert EntityOperations.get(Visit, visit).title == code
      assert recorded_ways(batch) == if(taken?, do: %{"1" => "copies"}, else: %{})
    end
  end

  test "keeps other rows' deleted values in an old batch beside a row made with a copy of one that is taken" do
    copied = {:create, [code: {:name, [:spot, :city]}]}

    stand_copied_code(
      [
        %{op: :create_entity_type, entity_type: Project},
        visit_member(Project, :code, :string, optional: true),
        %{op: :create_entity_type, entity_type: Todo},
        visit_member(Todo, :spot, Stop, optional: true)
      ],
      [
        visit_member(Todo, :project, Project, backfill: %Value{term: copied}, optional: true),
        %{op: :delete_relationship, entity_type: Todo, name: :spot}
      ]
    )

    %{code: "N1"}
    |> Project.new()
    |> DB.create!()

    area = create_removed_stop(%{"code" => "N1"})
    [stop, todo, visit] = for _place <- 1..3, do: Entity.generate_id()

    batch =
      land_twice([
        area_create(stop, area),
        typed_write("create", Todo, todo, %{"spot_id" => stop}, stamp: stamp_ago(29)),
        spot_create(visit, area)
      ])

    assert EntityOperations.get(Stop, stop).city == "N1"
    assert EntityOperations.get(Todo, todo).project_id == nil
    assert EntityOperations.get(Visit, visit).title == "N1"
    assert recorded_ways(batch) == %{"1" => "copies"}
  end

  # A stop's city, which takes eight characters, is made from the label of its area.
  test "keeps other rows' deleted values in an old batch beside a copy of one that is too long for its field" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :label, :title]))
    filled = &visit_member(&1, &2, :string, backfill: %Value{term: {:name, &3}}, optional: true)

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :code, :string, optional: true),
        visit_member(Visit, :spot, Stop, optional: true)
      ]),
      [
        filled.(Stop, :label, [:area, :code]),
        filled.(Stop, :city, [:area, :label]),
        filled.(Visit, :title, [:spot, :code]),
        %{op: :delete_attribute, entity_type: Stop, name: :code},
        %{op: :delete_relationship, entity_type: Visit, name: :spot}
      ]
    )

    area = create_removed_stop(%{"code" => "Longer than eight"})
    [stop, inner, visit] = for _place <- 1..3, do: Entity.generate_id()

    batch =
      land_twice([
        area_create(stop, area),
        area_create(inner, %{id: stop}),
        spot_create(visit, area)
      ])

    assert EntityOperations.get(Stop, stop).label == "Longer than eight"
    assert EntityOperations.get(Stop, inner).city == nil
    assert EntityOperations.get(Visit, visit).title == "Longer than eight"
    assert recorded_ways(batch) == %{"1" => "copies"}
  end

  test "refuses an old batch with a copy of another row's deleted value that is taken in a required field" do
    stand_copied_field(Project, :code, [], [])

    %{code: "N1"}
    |> Project.new()
    |> DB.create!()

    area = create_removed_stop(%{"code" => "N1"})
    [stop, project] = for _place <- 1..2, do: Entity.generate_id()
    create = typed_write("create", Project, project, %{"spot_id" => stop}, stamp: stamp_ago(29))

    capture_log(fn ->
      assert {:ok, %{"rejection_write_index" => 1, "status" => "rejected"}} =
               run(envelope([area_create(stop, area), create]), server())
    end)

    assert EntityOperations.get(Stop, stop) == nil
  end

  # A stop's city is made of both its names, and a row's code and a visit's title from that city.
  defp stand_copied_merge do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :title]))
    optional = &visit_member(&1, &2, &3, optional: true)
    filled = &visit_member(&1, &2, :string, backfill: %Value{term: &3}, optional: true)

    stand_logged(
      Enum.concat(base, [
        optional.(Stop, :first, :string),
        optional.(Stop, :last, :string),
        optional.(Visit, :stop, Stop),
        %{op: :create_entity_type, entity_type: Module19},
        visit_member(Module19, :slug, :string, []),
        optional.(Module19, :spot, Stop)
      ]),
      [
        filled.(Stop, :city, {:concat, [name: [:first], value: " ", name: [:last]]}),
        filled.(Module19, :code, {:name, [:spot, :city]}),
        filled.(Visit, :title, {:name, [:stop, :city]}),
        %{op: :delete_attribute, entity_type: Stop, name: :first},
        %{op: :delete_attribute, entity_type: Stop, name: :last},
        %{op: :delete_relationship, entity_type: Module19, name: :spot}
      ]
    )
  end

  test "keeps what the oplog gives an old update beside a copy of it that is taken in a unique field" do
    stand_copied_merge()
    create_coded("Bo Lee")

    stop = create_full_stop()
    [row, visit] = for _place <- 1..2, do: Entity.generate_id()

    batch =
      land_twice([
        stop_update(stop, %{"first" => "Bo"}),
        coded_create(row, stop),
        visit_create(visit, stop)
      ])

    assert stored_stop(stop).city == "Bo Lee"
    assert stored_code(row) == nil
    assert EntityOperations.get(Visit, visit).title == "Bo Lee"
    assert recorded_ways(batch) == %{"1" => "copies"}
  end

  # The given ops make the unique fields of a type from the stop its row points at, for a create that sends them empty.
  # A visit's title is made from the code of its stop.
  defp stand_logged_sent_clash(entity_type, added, ops) do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :title]))
    optional = &visit_member(&1, &2, &3, optional: true)
    code = %Value{term: {:name, [:spot, :code]}}

    stand_logged(
      Enum.concat([
        base,
        [
          optional.(Stop, :code, :string),
          optional.(Visit, :spot, Stop),
          %{op: :create_entity_type, entity_type: entity_type},
          optional.(entity_type, :spot, Stop)
        ],
        added
      ]),
      Enum.concat([
        [visit_member(Visit, :title, :string, backfill: code, optional: true)],
        ops,
        [
          %{op: :delete_attribute, entity_type: Stop, name: :code},
          %{op: :delete_relationship, entity_type: entity_type, name: :spot},
          %{op: :delete_relationship, entity_type: Visit, name: :spot}
        ]
      ])
    )
  end

  # The field is made required, which fills it, and then optional again.
  defp fill_missing(op, entity_type, name, path) do
    change = %{op: op, entity_type: entity_type, line: 1, name: name}
    backfill = %Value{term: {:name, path}}

    [
      Map.put(change, :changes, optional: false, backfill: backfill),
      Map.put(change, :changes, optional: true)
    ]
  end

  test "lands a value an old batch sent in a unique field without the same one deleted from another row before it" do
    stand_logged_sent_clash(
      Module19,
      [
        visit_member(Module19, :code, :string, optional: true),
        visit_member(Module19, :slug, :string, [])
      ],
      fill_missing(:update_attribute, Module19, :code, [:spot, :code])
    )

    stop = create_removed_stop(%{"code" => "N1"})
    [logged, sent, filled] = for _place <- 1..3, do: Entity.generate_id()
    create = &typed_write("create", Module19, &1, Map.put(&2, "slug", &1), stamp: stamp_ago(29))

    batch =
      land_twice([
        create.(logged, %{"code" => nil, "spot_id" => stop.id}),
        spot_create(filled, stop),
        create.(sent, %{"code" => "N1", "spot_id" => nil})
      ])

    assert Enum.map([logged, sent], &stored_code/1) == [nil, "N1"]
    assert EntityOperations.get(Visit, filled).title == "N1"
    assert recorded_ways(batch) == %{"0" => "log"}
  end

  test "lands a value an old batch sent in a unique field renamed since without the same one deleted from another row" do
    rename = %{op: :rename_attribute, entity_type: Module19, from: :mark, to: :code}

    stand_logged_sent_clash(
      Module19,
      [
        visit_member(Module19, :mark, :string, optional: true),
        visit_member(Module19, :slug, :string, [])
      ],
      :update_attribute
      |> fill_missing(Module19, :mark, [:spot, :code])
      |> Enum.concat([rename])
    )

    stop = create_removed_stop(%{"code" => "N1"})
    [logged, sent, filled] = for _place <- 1..3, do: Entity.generate_id()
    create = &typed_write("create", Module19, &1, Map.put(&2, "slug", &1), stamp: stamp_ago(29))

    batch =
      land_twice([
        create.(logged, %{"mark" => nil, "spot_id" => stop.id}),
        spot_create(filled, stop),
        create.(sent, %{"mark" => "N1", "spot_id" => nil})
      ])

    assert Enum.map([logged, sent], &stored_code/1) == [nil, "N1"]
    assert EntityOperations.get(Visit, filled).title == "N1"
    assert recorded_ways(batch) == %{"0" => "log"}
  end

  # The first create's code comes from a stop of the batch, so it has nothing to go without.
  test "lands an old batch without another row's deleted value in a field sent empty when one before it has the same" do
    stand_logged_sent_clash(
      Module19,
      [
        visit_member(Module19, :code, :string, optional: true),
        visit_member(Module19, :slug, :string, [])
      ],
      fill_missing(:update_attribute, Module19, :code, [:spot, :code])
    )

    stop = create_removed_stop(%{"code" => "N1"})
    [sent_stop, kept, logged, filled] = for _place <- 1..4, do: Entity.generate_id()
    create = &typed_write("create", &1, &2, &3, stamp: stamp_ago(29))

    batch =
      land_twice([
        create.(Stop, sent_stop, %{"code" => "N1"}),
        create.(Module19, kept, %{"code" => nil, "slug" => kept, "spot_id" => sent_stop}),
        create.(Module19, logged, %{"code" => nil, "slug" => logged, "spot_id" => stop.id}),
        spot_create(filled, stop)
      ])

    assert Enum.map([kept, logged], &stored_code/1) == ["N1", nil]
    assert EntityOperations.get(Visit, filled).title == "N1"
    assert recorded_ways(batch) == %{"2" => "log"}
  end

  # The last create's code comes from a stop of the batch.
  test "keeps a value filled from what an old batch sent without the same one deleted from another row before it" do
    stand_logged_clash()

    stop = create_removed_stop(%{"code" => "N1"})
    [logged, visit, sent_stop, kept] = for _place <- 1..4, do: Entity.generate_id()

    batch =
      land_twice([
        coded_create(logged, stop),
        spot_create(visit, stop),
        typed_write("create", Stop, sent_stop, %{"code" => "N1"}, stamp: stamp_ago(29)),
        coded_create(kept, %{id: sent_stop})
      ])

    assert Enum.map([logged, kept], &stored_code/1) == [nil, "N1"]
    assert EntityOperations.get(Visit, visit).title == "N1"
    assert recorded_ways(batch) == %{"0" => "log"}
  end

  test "keeps a value filled from what an old batch sent without a copy of another row's deleted one before it" do
    slug = visit_member(Module19, :slug, :string, [])
    stand_copied_field(Module19, :code, [slug], optional: true)

    area = create_removed_stop(%{"code" => "N1"})

    [stop, copied, visit, sent_area, sent_stop, kept] =
      for _place <- 1..6, do: Entity.generate_id()

    batch =
      land_twice([
        area_create(stop, area),
        coded_create(copied, %{id: stop}),
        spot_create(visit, area),
        typed_write("create", Stop, sent_area, %{"code" => "N1"}, stamp: stamp_ago(29)),
        area_create(sent_stop, %{id: sent_area}),
        coded_create(kept, %{id: sent_stop})
      ])

    assert Enum.map([stop, sent_stop], &EntityOperations.get(Stop, &1).city) == ["N1", "N1"]
    assert Enum.map([copied, kept], &stored_code/1) == [nil, "N1"]
    assert EntityOperations.get(Visit, visit).title == "N1"
    assert recorded_ways(batch) == %{"1" => "copies"}
  end

  # The first update has the same code from the oplog, but a newer edit replaced it.
  test "keeps a deleted value filled in the row an old batch then sends a code another row before it has" do
    optional = &visit_member(Project, &1, :string, optional: true)

    stand_logged_sent_clash(
      Project,
      [optional.(:code), optional.(:name)],
      Enum.flat_map([:code, :name], &fill_missing(:update_attribute, Project, &1, [:spot, :code]))
    )

    project =
      %{code: "OLD"}
      |> Project.new()
      |> DB.create!()

    set_revisions(Project, project.id, %{"code" => stamp_ago(20), "name" => stamp_ago(60)})

    stop = create_removed_stop(%{"code" => "N1"})
    logged = Entity.generate_id()
    update = &typed_write("update", Project, project.id, &1, stamp: stamp_ago(&2))

    batch =
      land_twice([
        typed_write("create", Project, logged, %{"code" => nil, "spot_id" => stop.id},
          stamp: stamp_ago(31)
        ),
        update.(%{"code" => nil, "name" => nil, "spot_id" => stop.id}, 30),
        update.(%{"code" => "N1"}, 15)
      ])

    assert EntityOperations.get(Project, logged).code == nil
    assert %{code: "N1", name: "N1"} = EntityOperations.get(Project, project.id)
    assert recorded_ways(batch) == %{"0" => "other_rows"}
  end

  # The update has the same code from the oplog, but a newer edit replaced it, so the refused row doesn't clash with it.
  test "keeps a deleted value filled in a row of an old batch whose own code lost to a newer edit when others clash" do
    optional = &visit_member(Project, &1, :string, optional: true)

    stand_logged_sent_clash(
      Project,
      [optional.(:code), optional.(:name)],
      Enum.flat_map([:code, :name], &fill_missing(:update_attribute, Project, &1, [:spot, :code]))
    )

    project =
      %{code: "OLD"}
      |> Project.new()
      |> DB.create!()

    set_revisions(Project, project.id, %{"code" => stamp_ago(20), "name" => stamp_ago(60)})

    stop = create_removed_stop(%{"code" => "N1"})
    [logged, sent] = for _place <- 1..2, do: Entity.generate_id()
    create = &typed_write("create", Project, &1, &2, stamp: stamp_ago(&3))

    batch =
      land_twice([
        create.(logged, %{"code" => nil, "spot_id" => stop.id}, 31),
        typed_write(
          "update",
          Project,
          project.id,
          %{"code" => nil, "name" => nil, "spot_id" => stop.id},
          stamp: stamp_ago(30)
        ),
        create.(sent, %{"code" => "N1"}, 15)
      ])

    assert Enum.map([logged, sent], &EntityOperations.get(Project, &1).code) == [nil, "N1"]
    assert %{code: "OLD", name: "N1"} = EntityOperations.get(Project, project.id)
    assert recorded_ways(batch) == %{"0" => "other_rows"}
  end

  # The last create before the refused one has another number, so it isn't the one it clashes with.
  test "lands values an old batch sent in a key without the same one deleted from another row before them" do
    number = visit_member(Module68, :number, :string, optional: true)

    stand_logged_sent_clash(
      Module68,
      [
        visit_member(Stop, :hub, Module1, optional: true),
        %{number | type: :integer},
        visit_member(Module68, :workspace, Module1, optional: true)
      ],
      :update_relationship
      |> fill_missing(Module68, :workspace, [:spot, :hub])
      |> Enum.concat([%{op: :delete_relationship, entity_type: Stop, name: :hub}])
    )

    hub = DB.create!(Module1.new())
    hub_id = hub.id
    stop = create_removed_stop(%{"code" => "N1", "hub_id" => hub_id})
    [logged, other, sent, filled] = for _place <- 1..4, do: Entity.generate_id()
    create = &typed_write("create", Module68, &1, &2, stamp: stamp_ago(29))

    batch =
      land_twice([
        create.(logged, %{"number" => 1, "spot_id" => stop.id, "workspace_id" => nil}),
        create.(other, %{"number" => 2, "spot_id" => stop.id, "workspace_id" => nil}),
        spot_create(filled, stop),
        create.(sent, %{"number" => 1, "spot_id" => nil, "workspace_id" => hub_id})
      ])

    assert [nil, ^hub_id, ^hub_id] =
             Enum.map([logged, other, sent], &EntityOperations.get(Module68, &1).workspace_id)

    assert EntityOperations.get(Visit, filled).title == "N1"
    assert recorded_ways(batch) == %{"0" => "log"}
  end

  # A project's code is made from the first given path, and so is the code of the project made for a todo, from the
  # second one. A visit's title is made from the code of its stop.
  defp stand_made_project(project_path, todo_path, delete_tag) do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :title]))
    optional = &visit_member(&1, &2, &3, optional: true)
    filled = &visit_member(&1, &2, &3, backfill: %Value{term: &4}, optional: true)

    stand_logged(
      Enum.concat(base, [
        optional.(Stop, :code, :string),
        optional.(Visit, :spot, Stop),
        %{op: :create_entity_type, entity_type: Project},
        optional.(Project, :nick, :string),
        optional.(Project, :spot, Stop),
        %{op: :create_entity_type, entity_type: Todo},
        optional.(Todo, :tag, :string),
        optional.(Todo, :spot, Stop)
      ]),
      [
        filled.(Visit, :title, :string, {:name, [:spot, :code]}),
        filled.(Project, :code, :string, {:name, project_path}),
        filled.(Todo, :project, Project, {:create, [code: {:name, todo_path}]}),
        delete_tag,
        %{op: :delete_attribute, entity_type: Project, name: :nick},
        %{op: :delete_attribute, entity_type: Stop, name: :code},
        %{op: :delete_relationship, entity_type: Project, name: :spot},
        %{op: :delete_relationship, entity_type: Todo, name: :spot},
        %{op: :delete_relationship, entity_type: Visit, name: :spot}
      ]
    )
  end

  test "lands an old batch without a row made of another row's deleted value when one before it was sent the same" do
    delete_tag = %{op: :delete_attribute, entity_type: Todo, name: :tag}
    stand_made_project([:nick], [:spot, :code], delete_tag)

    stop = create_removed_stop(%{"code" => "N1"})
    [project, todo, filled] = for _place <- 1..3, do: Entity.generate_id()
    create = &typed_write("create", &1, &2, &3, stamp: stamp_ago(29))

    batch =
      land_twice([
        create.(Project, project, %{"nick" => "N1", "spot_id" => nil}),
        create.(Todo, todo, %{"spot_id" => stop.id, "tag" => nil}),
        spot_create(filled, stop)
      ])

    assert EntityOperations.get(Project, project).code == "N1"
    assert EntityOperations.get(Todo, todo).project_id == nil
    assert EntityOperations.get(Visit, filled).title == "N1"
    assert recorded_ways(batch) == %{"1" => "log"}
  end

  # Both todos have a project made, the last one with the code of a stop of the batch.
  test "keeps a row made of what an old batch sent without one made of the same value deleted from another row" do
    delete_tag = %{op: :delete_attribute, entity_type: Todo, name: :tag}
    stand_made_project([:nick], [:spot, :code], delete_tag)

    stop = create_removed_stop(%{"code" => "N1"})
    [logged, visit, sent_stop, kept] = for _place <- 1..4, do: Entity.generate_id()
    create = &typed_write("create", &1, &2, &3, stamp: stamp_ago(29))

    batch =
      land_twice([
        create.(Todo, logged, %{"spot_id" => stop.id, "tag" => nil}),
        spot_create(visit, stop),
        create.(Stop, sent_stop, %{"code" => "N1"}),
        create.(Todo, kept, %{"spot_id" => sent_stop, "tag" => nil})
      ])

    assert EntityOperations.get(Todo, logged).project_id == nil

    project_id = EntityOperations.get(Todo, kept).project_id
    assert EntityOperations.get(Project, project_id).code == "N1"

    assert EntityOperations.get(Visit, visit).title == "N1"
    assert recorded_ways(batch) == %{"0" => "log"}
  end

  test "lands a value an old batch sent for another row without the same one deleted from another row before it" do
    delete_tag = visit_delete(:delete_attribute, Todo, :tag, [:project, :code])
    stand_made_project([:spot, :code], [:tag], delete_tag)

    stop = create_removed_stop(%{"code" => "N1"})

    project =
      %{code: "OLD"}
      |> Project.new()
      |> DB.create!()

    set_revisions(Project, project.id, %{"code" => stamp_ago(60)})

    todo =
      %{project_id: project.id}
      |> Todo.new()
      |> DB.create!()

    [logged, filled] = for _place <- 1..2, do: Entity.generate_id()
    new_data = %{"nick" => nil, "spot_id" => stop.id}

    batch =
      land_twice([
        typed_write("create", Project, logged, new_data, stamp: stamp_ago(29)),
        typed_write("update", Todo, todo.id, %{"tag" => "N1"}, stamp: stamp_ago(29)),
        spot_create(filled, stop)
      ])

    assert EntityOperations.get(Project, logged).code == nil
    assert EntityOperations.get(Project, project.id).code == "N1"
    assert EntityOperations.get(Visit, filled).title == "N1"
    assert recorded_ways(batch) == %{"0" => "other_rows"}
  end

  test "lands a date an old batch sent for another row without the same one deleted from another row before it" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :title]))
    optional = &visit_member(&1, &2, &3, optional: true)
    date = &%{optional.(&1, &2, :string) | type: :date}
    filled = &visit_member(&1, &2, &3, backfill: %Value{term: &4}, optional: true)

    stand_logged(
      Enum.concat(base, [
        optional.(Stop, :code, :string),
        date.(Stop, :day),
        optional.(Visit, :spot, Stop),
        %{op: :create_entity_type, entity_type: Project},
        optional.(Project, :spot, Stop),
        %{op: :create_entity_type, entity_type: Todo},
        date.(Todo, :day)
      ]),
      [
        filled.(Visit, :title, :string, {:name, [:spot, :code]}),
        %{filled.(Project, :due_on, :string, {:name, [:spot, :day]}) | type: :date},
        filled.(Todo, :project, Project, {:create, [due_on: {:name, [:day]}]}),
        visit_delete(:delete_attribute, Todo, :day, [:project, :due_on]),
        %{op: :delete_attribute, entity_type: Stop, name: :code},
        %{op: :delete_attribute, entity_type: Stop, name: :day},
        %{op: :delete_relationship, entity_type: Project, name: :spot},
        %{op: :delete_relationship, entity_type: Visit, name: :spot}
      ]
    )

    stop = create_removed_stop(%{"code" => "N1", "day" => "2026-03-01"})

    project =
      %{due_on: ~D[2026-01-01]}
      |> Project.new()
      |> DB.create!()

    set_revisions(Project, project.id, %{"due_on" => stamp_ago(60)})

    todo =
      %{project_id: project.id}
      |> Todo.new()
      |> DB.create!()

    [logged, filled_visit] = for _place <- 1..2, do: Entity.generate_id()
    new_data = %{"spot_id" => stop.id}

    batch =
      land_twice([
        typed_write("create", Project, logged, new_data, stamp: stamp_ago(29)),
        typed_write("update", Todo, todo.id, %{"day" => "2026-03-01"}, stamp: stamp_ago(29)),
        spot_create(filled_visit, stop)
      ])

    assert EntityOperations.get(Project, logged).due_on == nil
    assert EntityOperations.get(Project, project.id).due_on == ~D[2026-03-01]
    assert EntityOperations.get(Visit, filled_visit).title == "N1"
    assert recorded_ways(batch) == %{"0" => "other_rows"}
  end

  # The todo's label is made of what it sent and the code of its stop, and moves to its project's code.
  test "lands an old batch without another row's deleted value in a moved one when a row before it has the same" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :title]))
    optional = &visit_member(&1, &2, &3, optional: true)
    filled = &visit_member(&1, &2, &3, backfill: %Value{term: &4}, optional: true)

    stand_logged(
      Enum.concat(base, [
        optional.(Stop, :code, :string),
        optional.(Visit, :spot, Stop),
        %{op: :create_entity_type, entity_type: Project},
        optional.(Project, :nick, :string),
        %{op: :create_entity_type, entity_type: Todo},
        optional.(Todo, :tag, :string),
        optional.(Todo, :spot, Stop)
      ]),
      [
        filled.(Visit, :title, :string, {:name, [:spot, :code]}),
        filled.(Project, :code, :string, {:name, [:nick]}),
        filled.(Todo, :label, :string, {:concat, [name: [:tag], name: [:spot, :code]]}),
        filled.(Todo, :project, Project, {:create, [code: {:name, [:label]}]}),
        %{op: :delete_attribute, entity_type: Todo, name: :tag},
        visit_delete(:delete_attribute, Todo, :label, [:project, :code]),
        %{op: :delete_attribute, entity_type: Project, name: :nick},
        %{op: :delete_attribute, entity_type: Stop, name: :code},
        %{op: :delete_relationship, entity_type: Todo, name: :spot},
        %{op: :delete_relationship, entity_type: Visit, name: :spot}
      ]
    )

    stop = create_removed_stop(%{"code" => "N1"})

    project =
      %{code: "OLD"}
      |> Project.new()
      |> DB.create!()

    set_revisions(Project, project.id, %{"code" => stamp_ago(60)})

    todo =
      %{project_id: project.id}
      |> Todo.new()
      |> DB.create!()

    [sent, filled_visit] = for _place <- 1..2, do: Entity.generate_id()
    new_data = %{"spot_id" => stop.id, "tag" => "A"}

    batch =
      land_twice([
        typed_write("create", Project, sent, %{"nick" => "AN1"}, stamp: stamp_ago(29)),
        typed_write("update", Todo, todo.id, new_data, stamp: stamp_ago(29)),
        spot_create(filled_visit, stop)
      ])

    assert EntityOperations.get(Project, sent).code == "AN1"
    assert EntityOperations.get(Project, project.id).code == "OLD"
    assert EntityOperations.get(Visit, filled_visit).title == "N1"
    assert recorded_ways(batch) == %{"1" => "other_rows"}
  end

  # Each create or update has the code of its stop, and the created one can't go without, so the rewriting that
  # has it do so comes back whole. The whole batch lands once the update no longer settles its code.
  test "lands an old batch as a whole when the write refused in it can't go without another row's deleted value" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :title]))
    optional = &visit_member(&1, &2, &3, optional: true)

    stand_logged(
      Enum.concat(base, [
        optional.(Stop, :code, :string),
        %{op: :create_entity_type, entity_type: Project},
        optional.(Project, :name, :string),
        optional.(Project, :spot, Stop)
      ]),
      [
        visit_member(Project, :code, :string, backfill: %Value{term: {:name, [:spot, :code]}}),
        %{op: :delete_attribute, entity_type: Stop, name: :code},
        %{op: :delete_relationship, entity_type: Project, name: :spot}
      ]
    )

    [kept, taken, same] =
      for code <- ["R0", "N2", "N2"], do: create_removed_stop(%{"code" => code})

    project =
      %{code: "R0"}
      |> Project.new()
      |> DB.create!()

    set_revisions(Project, project.id, %{"code" => stamp_ago(10)})
    log_removal(Project, project.id, %{"spot_id" => kept.id})
    log_fill(Project, project.id, %{"code" => "R0"})
    created = Entity.generate_id()

    batch =
      land_twice([
        typed_write("update", Project, project.id, %{"spot_id" => taken.id},
          stamp: stamp_ago(30)
        ),
        typed_write("create", Project, created, %{"name" => nil, "spot_id" => same.id},
          stamp: stamp_ago(29)
        )
      ])

    assert EntityOperations.get(Project, project.id).code == "R0"
    assert EntityOperations.get(Project, created).code == "N2"
    assert recorded_ways(batch) == nil
  end

  # The trip is refused for its gate's city, which the write before has from the oplog, and nothing says so of
  # that write.
  test "lands an old batch refused for what a rule reads in another write without other rows' deleted values" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :title]))
    optional = &visit_member(&1, &2, &3, optional: true)
    code = %Value{term: {:name, [:spot, :code]}}

    stand_logged(
      Enum.concat(base, [
        optional.(Stop, :code, :string),
        optional.(Visit, :spot, Stop),
        %{op: :create_entity_type, entity_type: Place},
        visit_member(Place, :street, :string, []),
        optional.(Place, :spot, Stop),
        %{op: :create_entity_type, entity_type: Trip},
        optional.(Trip, :gate, Place)
      ]),
      [
        visit_member(Place, :city, :string, backfill: code, optional: true),
        visit_member(Visit, :title, :string, backfill: code, optional: true),
        %{op: :delete_attribute, entity_type: Stop, name: :code},
        %{op: :delete_relationship, entity_type: Place, name: :spot},
        %{op: :delete_relationship, entity_type: Visit, name: :spot}
      ]
    )

    stop = create_removed_stop(%{"code" => "shut"})

    gate =
      %{city: "open", street: "Oak"}
      |> Place.new()
      |> DB.create!()

    set_revisions(Place, gate.id, %{"city" => stamp_ago(40)})
    [trip, filled] = [Entity.generate_id(), Entity.generate_id()]

    batch =
      land_twice([
        typed_write("update", Place, gate.id, %{"spot_id" => stop.id}, stamp: stamp_ago(30)),
        typed_write("create", Trip, trip, %{"gate_id" => gate.id}, stamp: stamp_ago(29)),
        spot_create(filled, stop)
      ])

    assert EntityOperations.get(Place, gate.id).city == "open"
    assert EntityOperations.get(Trip, trip).gate_id == gate.id
    assert EntityOperations.get(Visit, filled).title == nil
    assert recorded_ways(batch) == nil
  end

  # With the oplog's keeper, who is gone, the first visit would have a stop made, a write more. The answer's row
  # of the visit edited since goes with a resend only when it's rewritten to the same writes.
  test "answers a resend of an old batch only one write of which went without another row's deleted value as first" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :title]))
    optional = &visit_member(&1, &2, &3, optional: true)
    made = %Value{term: {:create, [keeper: {:name, [:spot, :host]}]}}
    code = %Value{term: {:name, [:spot, :code]}}

    stand_logged(
      Enum.concat(base, [
        optional.(Stop, :code, :string),
        optional.(Stop, :host, Module14),
        optional.(Visit, :spot, Stop)
      ]),
      [
        optional.(Stop, :keeper, Module14),
        visit_member(Visit, :stop, Stop, backfill: made, optional: true),
        visit_member(Visit, :title, :string, backfill: code, optional: true),
        visit_delete(:delete_attribute, Stop, :code, [:label]),
        visit_delete(:delete_relationship, Stop, :host, [:keeper]),
        visit_delete(:delete_relationship, Visit, :spot, [:stop])
      ]
    )

    gone = create_removed_stop(%{"code" => "N1", "host_id" => Entity.generate_id()})
    hostless = create_removed_stop(%{"code" => "N2", "host_id" => nil})
    edited = create_visit(%{open: true})
    [refused, filled] = [Entity.generate_id(), Entity.generate_id()]

    batch =
      envelope([
        spot_create(refused, gone),
        spot_create(filled, hostless),
        visit_update(edited, %{"open" => false}, stamp: stamp_ago(29))
      ])

    capture_log(fn ->
      assert {:ok, %{"replacement_values" => %{"2" => %{"open" => true}}}} =
               first = run(batch, server())

      assert run(batch, server()) == first
      assert recorded_ways(batch) == %{"0" => "log"}

      # A record of an older version doesn't say how each write went.
      statement =
        ~s(UPDATE "hologram_system"."write_batch" SET "translation" = "translation" - $1)

      assert {:ok, _result} = Connection.query(statement, ["ways"])

      assert {:ok, %{"replacement_values" => %{}, "status" => "confirmed"}} =
               run(batch, server())
    end)

    assert %Visit{stop_id: nil, title: nil} = EntityOperations.get(Visit, refused)
    assert EntityOperations.get(Visit, filled).title == "N2"
  end

  test "refuses an old batch for its own value, with another row's deleted value or without" do
    stand_logged_keeper()

    keeper = create_user("keeper@example.com")
    area = create_stop(%{label: "A"})
    log_removal(Stop, area.id, %{"host_id" => keeper.id})

    [filled, wrong] = ids = [Entity.generate_id(), Entity.generate_id()]

    batch =
      envelope([
        typed_write("create", Stop, filled, %{"area_id" => area.id}, stamp: stamp_ago(29)),
        typed_write("create", Stop, wrong, %{"area_id" => Entity.generate_id()},
          stamp: stamp_ago(29)
        )
      ])

    assert run(batch, server()) == rejected(1, %{area_id: [:not_found]})
    assert run(batch, server()) == rejected(1, %{area_id: [:not_found]})
    assert Enum.map(ids, &EntityOperations.get(Stop, &1)) == [nil, nil]
  end

  # The slug, which is required, is made from the label the update settles, so a batch creating a row with one
  # can't be rewritten with nothing settled.
  test "settles an old update's field when only another row's deleted value has the batch refused" do
    deleted = &%{op: :delete_attribute, entity_type: Stop, name: &1}
    full = %Value{term: {:concat, [name: [:first], value: " ", name: [:last]]}}

    stand_logged_keeper(
      [
        deleted.(:label),
        visit_member(Stop, :first, :string, optional: true),
        visit_member(Stop, :last, :string, optional: true),
        %{op: :create_entity_type, entity_type: Module19},
        visit_member(Module19, :spot, Stop, optional: true)
      ],
      [
        visit_member(Stop, :label, :string, backfill: full, optional: true),
        visit_member(Module19, :code, :string, optional: true),
        visit_member(Module19, :slug, :string, backfill: %Value{term: {:name, [:spot, :label]}}),
        %{op: :delete_relationship, entity_type: Module19, name: :spot}
      ],
      Enum.map([:first, :last], deleted)
    )

    for with_slug? <- [false, true] do
      area = create_stop(%{label: "Ann Lee"})
      set_revisions(Stop, area.id, %{"label" => stamp_ago(10)})
      host_id = Entity.generate_id()
      log_removal(Stop, area.id, %{"first" => "Ann", "host_id" => host_id, "last" => "Lee"})
      log_fill(Stop, area.id, %{"label" => "Ann Lee"})

      [id, slug_id] = [Entity.generate_id(), Entity.generate_id()]

      slug =
        typed_write("create", Module19, slug_id, %{"spot_id" => area.id}, stamp: stamp_ago(29))

      writes = [
        stop_update(area, %{"first" => "Bo"}),
        typed_write("create", Stop, id, %{"area_id" => area.id}, stamp: stamp_ago(29))
      ]

      batch = envelope(if with_slug?, do: Enum.concat(writes, [slug]), else: writes)

      capture_log(fn ->
        assert {:ok, %{"status" => "confirmed"}} = first = run(batch, server())
        assert run(batch, server()) == first
      end)

      assert stored_stop(area).label == "Bo Lee"
      assert %Stop{keeper_id: nil} = stored_stop(%{id: id})

      if with_slug?, do: assert(EntityOperations.get(Module19, slug_id).slug == "Bo Lee")
    end
  end

  # The given steps make a stop's city from the visits whose `spot` points at it, and the reference alone is
  # deleted of what they read.
  defp stand_logged_spot_set(steps) do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper]))

    stand_logged(
      Enum.concat(base, [
        visit_member(Visit, :spot, Stop, optional: true),
        visit_member(Visit, :stop, Stop, optional: true)
      ]),
      Enum.concat(steps, [%{op: :delete_relationship, entity_type: Visit, name: :spot}])
    )
  end

  test "fills an old create from the rows pointing at it, not those a newer edit had pointed elsewhere" do
    set = {:referencing, Visit, :spot}
    city = &visit_member(Stop, :city, :string, backfill: %Value{term: &1}, optional: true)

    tally = %{
      op: :add_attribute,
      entity_type: Stop,
      line: 1,
      name: :tally,
      opts: [backfill: %Value{term: {:count, set}}],
      type: :integer
    }

    for {steps, lost, won} <- [
          {[city.({:most_common, set, :title})], nil, "Moss"},
          {[
             tally,
             city.({:function, __MODULE__, :counted, [:tally]}),
             %{op: :delete_attribute, entity_type: Stop, name: :tally}
           ], "0", "1"}
        ] do
      stand_logged_spot_set(steps)

      other = create_stop(%{label: "Other"})

      for {newer_edit?, city} <- [{true, lost}, {false, won}] do
        visit = create_visit(%{title: "Moss"})

        if newer_edit? do
          log_old_edit(Visit, visit.id, 20, %{"spot_id" => other.id})
          log_removal(Visit, visit.id, %{"spot_id" => other.id})
        end

        id = Entity.generate_id()

        writes = [
          typed_write("create", Stop, id, %{"label" => "New"}, stamp: stamp_ago(31)),
          visit_update(visit, %{"spot_id" => id}, stamp: stamp_ago(30))
        ]

        capture_log(fn ->
          assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes), server())
        end)

        assert stored_stop(%{id: id}).city == city
      end
    end
  end

  # A label made required, its nils filled from the given field, between the given ops of the same file,
  # and the field deleted.
  defp stand_logged_label(source, ops \\ [], later \\ []) do
    first = %{op: :add_attribute, entity_type: Module21, name: :first, opts: [], type: :string}

    fill = %{
      op: :update_attribute,
      entity_type: Module21,
      line: 1,
      name: :label,
      changes: [optional: false, backfill: %Value{term: {:name, [source]}}]
    }

    stand_logged(
      [
        %{op: :create_entity_type, entity_type: Module21},
        %{first | name: :label, opts: [optional: true]},
        first,
        %{first | name: :last}
      ],
      Enum.concat([
        ops,
        [
          fill,
          %{op: :delete_attribute, entity_type: Module21, name: source},
          %{op: :delete_attribute, entity_type: Module21, name: :last}
        ],
        later
      ])
    )
  end

  # A row with a label older than the update, and a newer edit of its `first` in the log.
  defp create_labelled do
    row =
      %{balance: 1, label: "stored"}
      |> Module21.new()
      |> DB.create!()

    set_revisions(Module21, row.id, %{"label" => stamp_ago(60)})
    log_old_edit(Module21, row.id, 20, %{"first" => "Oslo"})

    row
  end

  defp stored_label(%{id: id}), do: EntityOperations.get(Module21, id).label

  test "fills an old update's nil from what the field held when deleted once its value is left out" do
    stand_logged_label(:first)

    # The value at the delete is known only of a row that was there, which nothing says of the second one.
    [known, unknown] = [create_labelled(), create_labelled()]
    log_removal(Module21, known.id, %{"first" => "Oslo"})

    new_data = %{"first" => "Moss", "label" => nil}

    for {row, overridden, label} <- [
          {known, %{"first" => "Moss"}, "Oslo"},
          {unknown, new_data, "stored"}
        ] do
      batch =
        envelope([typed_write("update", Module21, row.id, new_data, stamp: stamp_ago(30))])

      assert run(batch, server()) == confirmed(%{"0" => overridden})
      assert run(batch, server()) == confirmed(%{"0" => overridden})
      assert stored_label(row) == label
    end
  end

  test "fills an old update's nil so when an earlier update of its batch sent the value left out" do
    stand_logged_label(:first)

    row = create_labelled()
    log_removal(Module21, row.id, %{"first" => "Oslo"})

    writes = [
      typed_write("update", Module21, row.id, %{"first" => "Moss"}, stamp: stamp_ago(31)),
      typed_write("update", Module21, row.id, %{"label" => nil}, stamp: stamp_ago(30))
    ]

    capture_log(fn ->
      assert {:ok, %{"status" => "confirmed", "overridden_values" => overridden_values}} =
               run(envelope(writes), server())

      assert overridden_values == %{"0" => %{"first" => "Moss"}}
    end)

    assert stored_label(row) == "Oslo"
  end

  # `middle` is made from `first`, and the label from it.
  test "leaves out an old update's nil filled from a field made from a value left out" do
    text = %{op: :add_attribute, entity_type: Module21, line: 1, type: :string}

    middle =
      Map.merge(text, %{
        name: :middle,
        opts: [optional: true, backfill: %Value{term: {:name, [:first]}}]
      })

    stand_logged_label(:middle, [
      middle,
      %{op: :delete_attribute, entity_type: Module21, name: :first}
    ])

    row = create_labelled()
    new_data = %{"first" => "Moss", "label" => nil}
    write = typed_write("update", Module21, row.id, new_data, stamp: stamp_ago(30))

    assert run(envelope([write]), server()) == confirmed(%{"0" => new_data})
    assert stored_label(row) == "stored"
  end

  @doc false
  @spec open_title?(String.t() | nil) :: boolean | nil
  def open_title?(nil), do: nil

  def open_title?(title), do: title != "Closed"

  # The nils of the title are filled from the city, and then those of `open` from the title, which is
  # optional again at the end.
  test "leaves out an old update's nil filled from another nil whose value was left out" do
    base =
      for op <- visit_base(), op[:name] != :keeper do
        if op[:entity_type] == Visit and op[:name] == :open,
          do: %{op | opts: [optional: true]},
          else: op
      end

    fill = fn name, term ->
      %{
        op: :update_attribute,
        entity_type: Visit,
        line: 1,
        name: name,
        changes: [optional: false, backfill: %Value{term: term}]
      }
    end

    stand_logged(base, [
      fill.(:title, {:name, [:city]}),
      fill.(:open, {:function, __MODULE__, :open_title?, [:title]}),
      %{op: :delete_attribute, entity_type: Visit, name: :city},
      %{op: :update_attribute, entity_type: Visit, name: :title, changes: [optional: true]}
    ])

    # Last edited before the update, so only what the oplog says keeps the nils from being filled.
    visit = create_visit(%{})
    set_revisions(Visit, visit.id, %{"open" => stamp_ago(60), "title" => stamp_ago(60)})
    log_old_edit(Visit, visit.id, 20, %{"city" => "Oslo"})

    new_data = %{"city" => "Closed", "open" => nil, "title" => nil}
    write = visit_update(visit, new_data, stamp: stamp_ago(30))

    assert run(envelope([write]), server()) == confirmed(%{"0" => new_data})
    assert %Visit{open: true, title: nil} = stored_visit(visit)
  end

  # `middle` is made from `first`, which a newer edit replaced, and `last`, which none did. So whether it
  # would have been made is unknown, and the label is required.
  test "leaves out an old update's nil when a field it's filled from can't be made without a value left out" do
    middle = %{
      op: :add_attribute,
      entity_type: Module21,
      line: 1,
      name: :middle,
      opts: [
        optional: true,
        backfill: %Value{term: {:concat, [name: [:first], name: [:last]]}}
      ],
      type: :string
    }

    stand_logged_label(:middle, [
      middle,
      %{op: :delete_attribute, entity_type: Module21, name: :first}
    ])

    row = create_labelled()
    new_data = %{"first" => "Moss", "label" => nil, "last" => "y"}
    write = typed_write("update", Module21, row.id, new_data, stamp: stamp_ago(30))

    assert {:ok, %{"status" => "confirmed"}} = run(envelope([write]), server())
    assert stored_label(row) == "stored"
  end

  test "leaves out an old update's nil whose value was left out when the field is optional again" do
    optional = %{
      op: :update_attribute,
      entity_type: Module21,
      name: :label,
      changes: [optional: true]
    }

    stand_logged_label(:first, [], [optional])

    row = create_labelled()
    new_data = %{"first" => "Moss", "label" => nil}
    write = typed_write("update", Module21, row.id, new_data, stamp: stamp_ago(30))

    assert run(envelope([write]), server()) == confirmed(%{"0" => new_data})
    assert stored_label(row) == "stored"
  end

  # The title is made required from the city and the code, which the update doesn't send.
  test "keeps an old update's nil of a field optional again that its value left out couldn't fill either" do
    title = %{op: :update_attribute, entity_type: Visit, name: :title}
    term = {:concat, [name: [:city], name: [:code]]}

    stand_logged(
      Enum.concat(visit_base(), [visit_member(Visit, :code, :string, optional: true)]),
      [
        Map.merge(title, %{line: 1, changes: [optional: false, backfill: %Value{term: term}]}),
        %{op: :delete_attribute, entity_type: Visit, name: :city},
        %{op: :delete_attribute, entity_type: Visit, name: :code},
        Map.put(title, :changes, optional: true)
      ]
    )

    visit = create_migrated_visit(%{title: "stored"})
    log_old_edit(Visit, visit.id, 20, %{"city" => "Oslo"})
    write = visit_update(visit, %{"city" => "Moss", "title" => nil}, stamp: stamp_ago(30))

    capture_log(fn ->
      assert {:ok, %{"status" => "confirmed"}} = run(envelope([write]), server())
    end)

    assert stored_visit(visit).title == nil
  end

  # The area is made required from the code, and the title is made from the area.
  test "fills an old create from an old update's nil of a field gone since whose value a newer edit replaced" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :title]))

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :area, :string, optional: true),
        visit_member(Stop, :code, :string, optional: true),
        visit_member(Visit, :stop, Stop, optional: true)
      ]),
      [
        %{
          op: :update_attribute,
          entity_type: Stop,
          line: 1,
          name: :area,
          changes: [optional: false, backfill: %Value{term: {:name, [:code]}}]
        },
        %{op: :delete_attribute, entity_type: Stop, name: :code},
        visit_member(Visit, :title, :string,
          backfill: %Value{term: {:name, [:stop, :area]}},
          optional: true
        ),
        %{op: :delete_attribute, entity_type: Stop, name: :area}
      ]
    )

    stop = create_stop(%{label: "North"})
    log_old_edit(Stop, stop.id, 20, %{"code" => "new"})
    id = Entity.generate_id()
    new_data = %{"area" => nil, "code" => "old"}

    writes = [
      typed_write("update", Stop, stop.id, new_data, stamp: stamp_ago(30)),
      typed_write("create", Visit, id, %{"stop_id" => stop.id}, stamp: stamp_ago(29))
    ]

    capture_log(fn ->
      assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes), server())
    end)

    assert EntityOperations.get(Visit, id).title == "old"
  end

  # The visit's title is made from the city too, which goes to the stop.
  test "leaves an old update's moved value to its merge, and out of a fill once a newer edit replaced it" do
    title =
      visit_member(Visit, :title, :string,
        backfill: %Value{term: {:name, [:city]}},
        optional: true
      )

    stand_logged(
      Enum.reject(visit_base(), &(&1.op == :add_attribute and &1.name == :title)),
      Enum.concat([[title], add_stop_with_fields(), delete_visit_fields()])
    )

    for {stop_revision, city, overridden} <- [
          {60, "Moss", %{}},
          {20, "Oslo", %{"0" => %{"city" => "Moss"}}}
        ] do
      stop = create_stop(%{city: "Oslo"})
      visit = create_visit(%{stop_id: stop.id, title: "Oslo"})

      set_revisions(Stop, stop.id, %{"city" => stamp_ago(stop_revision)})
      set_revisions(Visit, visit.id, %{"stop_id" => stamp_ago(60), "title" => stamp_ago(60)})
      log_old_edit(Visit, visit.id, 20, %{"city" => "Oslo"})

      batch = envelope([visit_update(visit, %{"city" => "Moss"}, stamp: stamp_ago(30))])

      assert {:ok, %{"status" => "confirmed", "overridden_values" => ^overridden}} =
               answer = run(batch, server())

      assert run(batch, server()) == answer
      assert stored_stop(stop).city == city
      assert stored_visit(visit).title == "Oslo"
    end
  end

  test "makes the row of an old update's moved values without one a newer edit had replaced" do
    stand_logged(visit_base(), add_stop_with_fields() ++ delete_visit_fields())

    user = create_user("keeper@example.com")
    visit = create_visit(%{title: "Old"})
    set_revisions(Visit, visit.id, %{"stop_id" => stamp_ago(60), "title" => stamp_ago(60)})
    log_old_edit(Visit, visit.id, 20, %{"city" => nil})

    alone = visit_update(visit, %{"city" => "Moss"}, stamp: stamp_ago(31))

    assert run(envelope([alone]), server()) == confirmed(%{"0" => %{"city" => "Moss"}})
    assert stored_visit(visit).stop_id == nil

    new_data = %{"city" => "Moss", "keeper_id" => user.id}
    write = visit_update(visit, new_data, stamp: stamp_ago(30))

    assert run(envelope([write]), server()) == confirmed(%{"0" => %{"city" => "Moss"}})

    assert %Visit{stop_id: stop_id} = stored_visit(visit)
    assert %Stop{city: nil, keeper_id: keeper_id} = EntityOperations.get(Stop, stop_id)
    assert keeper_id == user.id
  end

  test "makes the row of an old update's moved values without a later update's a newer edit had replaced" do
    stand_logged(visit_base(), add_stop_with_fields() ++ delete_visit_fields())

    user = create_user("keeper@example.com")
    visit = create_visit(%{title: "Old"})
    set_revisions(Visit, visit.id, %{"stop_id" => stamp_ago(60), "title" => stamp_ago(60)})
    log_old_edit(Visit, visit.id, 20, %{"city" => nil})

    writes = [
      visit_update(visit, %{"keeper_id" => user.id}, stamp: stamp_ago(31)),
      visit_update(visit, %{"city" => "Moss"}, stamp: stamp_ago(30))
    ]

    capture_log(fn ->
      assert {:ok, %{"status" => "confirmed", "overridden_values" => overridden_values}} =
               run(envelope(writes), server())

      assert overridden_values == %{"1" => %{"city" => "Moss"}}
    end)

    assert %Stop{city: nil} = EntityOperations.get(Stop, stored_visit(visit).stop_id)
  end

  # What the file after the batch's point filled the row's given fields with.
  defp log_fill(entity_type, id, new_data) do
    effect = %{
      entity_id: id,
      entity_type: entity_type,
      new_data: new_data,
      old_data: nil,
      op: :update,
      server_written_at: minutes_ago(10),
      written_at: minutes_ago(10)
    }

    Oplog.append_encoded([effect], Model.digest())
  end

  # A visit's `city` and `code`, which the file after the batch's point merges into the title.
  defp stand_logged_merge(
         code_opts \\ [optional: true],
         title \\ :title,
         later \\ [],
         optional \\ true
       ) do
    base = Enum.reject(visit_base(), &(&1[:name] in [:keeper, :title]))
    term = {:concat, [name: [:city], value: " ", name: [:code]]}

    stand_logged(
      Enum.concat(base, [
        visit_member(Visit, :code, :string, code_opts),
        visit_member(Visit, :stop, Stop, optional: true)
      ]),
      Enum.concat([
        [
          visit_member(Visit, title, :string, backfill: %Value{term: term}, optional: optional),
          %{op: :delete_attribute, entity_type: Visit, name: :city},
          %{op: :delete_attribute, entity_type: Visit, name: :code}
        ],
        later
      ])
    )
  end

  # A visit whose city was Oslo and code N1, with a title newer than the updates below.
  defp create_merged_visit(values \\ %{}) do
    visit = create_visit(Map.put(values, :title, "Oslo N1"))
    set_revisions(Visit, visit.id, %{"title" => stamp_ago(10)})
    log_removal(Visit, visit.id, %{"city" => "Oslo", "code" => "N1"})
    log_fill(Visit, visit.id, %{"title" => "Oslo N1"})

    visit
  end

  defp assert_left_out(write, untranslated_values) do
    capture_log(fn ->
      assert {:ok, %{"status" => "confirmed", "untranslated_values" => values}} =
               run(envelope([write]), server())

      assert values == %{"0" => untranslated_values}
    end)
  end

  test "merges an old update of one deleted field with what the other one held, a resend too" do
    stand_logged_merge()

    visit = create_merged_visit()
    batch = envelope([visit_update(visit, %{"city" => "Moss"}, stamp: stamp_ago(30))])

    assert run(batch, server()) == confirmed(%{})
    assert stored_visit(visit).title == "Moss N1"

    DB.update!(Visit, visit.id, title: "Edited")

    assert run(batch, server()) == confirmed(%{})
    assert stored_visit(visit).title == "Edited"
  end

  test "merges an old update of one deleted field when a later file leaves the same model" do
    stand_logged_merge()

    stand_same_model_again(
      [visit_member(Visit, :note, :string, optional: true)],
      [%{op: :delete_attribute, entity_type: Visit, name: :note}]
    )

    visit = create_merged_visit()
    write = visit_update(visit, %{"city" => "Moss"}, stamp: stamp_ago(30))

    assert run(envelope([write]), server()) == confirmed(%{})
    assert stored_visit(visit).title == "Moss N1"
  end

  # The oplog can't tell which of the two files gave the title its value.
  test "leaves out an old update of one deleted field when a later file filling the merged one leaves the same model" do
    stand_logged_merge([optional: true], :title, [], false)

    change = fn changes ->
      %{op: :update_attribute, entity_type: Visit, name: :title, changes: changes, line: 3}
    end

    stand_same_model_again(
      [change.(optional: true)],
      [change.(optional: false, backfill: "none")]
    )

    visit = create_merged_visit()
    write = visit_update(visit, %{"city" => "Moss"}, stamp: stamp_ago(30))

    assert_left_out(write, %{"city" => "Moss"})
    assert stored_visit(visit).title == "Oslo N1"
  end

  test "rewrites a resend as first when a field it settled was edited since" do
    stand_logged_merge()

    visit = create_merged_visit()
    batch = envelope([visit_update(visit, %{"city" => "Moss"}, stamp: stamp_ago(30))])

    assert run(batch, server()) == confirmed(%{})
    assert stored_visit(visit).title == "Moss N1"

    DB.update!(Visit, visit.id, title: "Edited")

    {:ok, steps} = History.steps_since(@old_client_digest)
    points = fn -> History.points_since(@old_client_digest) end

    translate = fn as_filled ->
      {:ok, translated, info} =
        Translation.translate(batch, steps, nil, nil, fn -> [] end, points, as_filled: as_filled)

      {translated["writes"], info.positions}
    end

    capture_log(fn -> assert translate.(%{}) == {[], []} end)
    assert {[%{"new_data" => %{"title" => "Moss N1"}}], [0]} = translate.(%{"0" => ["title"]})
  end

  test "merges an old update of two deleted fields without the one a newer edit had replaced" do
    stand_logged_merge()

    visit = create_merged_visit()
    log_old_edit(Visit, visit.id, 20, %{"code" => "N1"})
    new_data = %{"city" => "Moss", "code" => "old"}
    write = visit_update(visit, new_data, stamp: stamp_ago(30))

    assert run(envelope([write]), server()) == confirmed(%{"0" => %{"code" => "old"}})
    assert stored_visit(visit).title == "Moss N1"
  end

  test "merges old updates of one row that each set one of two deleted fields" do
    stand_logged_merge()

    visit = create_merged_visit()

    writes = [
      visit_update(visit, %{"city" => "Moss"}, stamp: stamp_ago(31)),
      visit_update(visit, %{"code" => "S2"}, stamp: stamp_ago(30))
    ]

    assert run(envelope(writes), server()) == confirmed(%{})
    assert stored_visit(visit).title == "Moss S2"
  end

  test "keeps a merged field edited after the migration, or whose fill the oplog doesn't have" do
    stand_logged_merge()

    edited = create_merged_visit()
    DB.update!(Visit, edited.id, title: "Edited")

    unlogged = create_visit(%{title: "Edited"})
    log_removal(Visit, unlogged.id, %{"city" => "Oslo", "code" => "N1"})

    for visit <- [edited, unlogged] do
      write = visit_update(visit, %{"city" => "Moss"}, stamp: stamp_ago(30))

      assert_left_out(write, %{"city" => "Moss"})
      assert stored_visit(visit).title == "Edited"
    end
  end

  test "merges an old update into a merged field renamed since" do
    rename = %{op: :rename_attribute, entity_type: Visit, from: :heading, to: :title}
    stand_logged_merge([optional: true], :heading, [rename])

    visit = create_merged_visit()
    write = visit_update(visit, %{"city" => "Moss"}, stamp: stamp_ago(30))

    assert run(envelope([write]), server()) == confirmed(%{})
    assert stored_visit(visit).title == "Moss N1"
  end

  test "leaves out an old update of one deleted field in a row its sender may not read" do
    stand_logged_merge()

    visit = create_merged_visit(%{open: false})

    assert_left_out(visit_update(visit, %{"city" => "Moss"}, stamp: stamp_ago(30)), %{
      "city" => "Moss"
    })

    assert stored_visit(visit).title == "Oslo N1"
  end

  test "merges an old update with another row's deleted field only when its sender may read it" do
    for {code_opts, open?, title} <- [
          {[optional: true], true, "Moss N1"},
          {[optional: true], false, "Oslo N1"},
          {[optional: true, server_only: true], true, "Oslo N1"}
        ] do
      base = Enum.reject(visit_base(), &(&1[:name] in [:keeper, :title]))
      term = {:concat, [name: [:city], value: " ", name: [:stop, :code]]}

      stand_logged(
        Enum.concat(base, [
          visit_member(Stop, :code, :string, code_opts),
          visit_member(Visit, :stop, Stop, optional: true)
        ]),
        [
          visit_member(Visit, :title, :string, backfill: %Value{term: term}, optional: true),
          %{op: :delete_attribute, entity_type: Visit, name: :city},
          %{op: :delete_attribute, entity_type: Stop, name: :code}
        ]
      )

      stop = create_stop(%{label: "North", open: open?})
      log_removal(Stop, stop.id, %{"code" => "N1"})
      visit = create_merged_visit(%{stop_id: stop.id})
      write = visit_update(visit, %{"city" => "Moss"}, stamp: stamp_ago(30))

      if title == "Moss N1",
        do: assert(run(envelope([write]), server()) == confirmed(%{})),
        else: assert_left_out(write, %{"city" => "Moss"})

      assert stored_visit(visit).title == title
    end
  end

  # The label is made from the street and the code, and then the city from the area's label.
  test "keeps what an old update is merged with from another row's fill when it was server-only" do
    for {code_opts, city} <- [
          {[optional: true], "Kai N1"},
          {[optional: true, server_only: true], nil}
        ] do
      base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :label]))
      term = {:concat, [name: [:street], value: " ", name: [:code]]}
      area = {:name, [:area, :label]}

      stand_logged(
        Enum.concat(base, [
          visit_member(Stop, :street, :string, optional: true),
          visit_member(Stop, :code, :string, code_opts)
        ]),
        [
          visit_member(Stop, :label, :string, backfill: %Value{term: term}, optional: true),
          %{op: :delete_attribute, entity_type: Stop, name: :street},
          %{op: :delete_attribute, entity_type: Stop, name: :code},
          visit_member(Stop, :city, :string, backfill: %Value{term: area}, optional: true)
        ]
      )

      stop = create_stop(%{label: "Allé N1"})
      set_revisions(Stop, stop.id, %{"label" => stamp_ago(10)})
      log_removal(Stop, stop.id, %{"code" => "N1", "street" => "Allé"})
      log_fill(Stop, stop.id, %{"label" => "Allé N1"})
      id = Entity.generate_id()

      writes = [
        typed_write("update", Stop, stop.id, %{"street" => "Kai"}, stamp: stamp_ago(30)),
        typed_write("create", Stop, id, %{"area_id" => stop.id}, stamp: stamp_ago(29))
      ]

      assert run(envelope(writes), server()) == confirmed(%{})
      assert stored_stop(stop).label == "Kai N1"
      assert EntityOperations.get(Stop, id).city == city
    end
  end

  # The city is made from the street, gone since, and the label, which still stands.
  test "lets a newer merged field stand against an old update of a field the oplog doesn't judge" do
    base = Enum.reject(visit_base(), &(&1[:name] == :keeper))
    term = {:concat, [name: [:street], name: [:label]]}

    stand_logged(
      Enum.concat(base, [visit_member(Stop, :street, :string, optional: true)]),
      [
        visit_member(Stop, :city, :string, backfill: %Value{term: term}, optional: true),
        %{op: :delete_attribute, entity_type: Stop, name: :street}
      ]
    )

    stop = create_stop(%{city: "Kai 1", label: "1"})
    set_revisions(Stop, stop.id, %{"city" => stamp_ago(10), "label" => stamp_ago(20)})
    log_fill(Stop, stop.id, %{"city" => "Kai 1"})

    new_data = %{"label" => "2", "street" => "Allé"}
    write = typed_write("update", Stop, stop.id, new_data, stamp: stamp_ago(30))

    assert {:ok, %{"status" => "confirmed", "overridden_values" => %{"0" => ^new_data}}} =
             run(envelope([write]), server())

    assert %Stop{city: "Kai 1", label: "1"} = stored_stop(stop)
  end

  test "fills a field whose nils alone were filled from an old update that doesn't send it" do
    stand_logged_label(:first)

    [filled, unfilled] = [create_labelled(), create_labelled()]
    set_revisions(Module21, filled.id, %{"label" => stamp_ago(10)})
    log_fill(Module21, filled.id, %{"label" => "stored"})

    write = fn row, minutes ->
      typed_write("update", Module21, row.id, %{"first" => "Moss"}, stamp: stamp_ago(minutes))
    end

    # Older than the edit of `first` in the log, and newer.
    assert_left_out(write.(filled, 30), %{"first" => "Moss"})
    assert stored_label(filled) == "stored"

    assert run(envelope([write.(filled, 15)]), server()) == confirmed(%{})
    assert stored_label(filled) == "Moss"

    assert_left_out(write.(unfilled, 15), %{"first" => "Moss"})
    assert stored_label(unfilled) == "stored"
  end

  test "keeps a label an old batch sets itself from an update after it that doesn't send it" do
    stand_logged_label(:first)

    row = create_labelled()
    log_fill(Module21, row.id, %{"label" => "stored"})

    writes = [
      typed_write("update", Module21, row.id, %{"label" => "typed"}, stamp: stamp_ago(16)),
      typed_write("update", Module21, row.id, %{"first" => "Moss"}, stamp: stamp_ago(15))
    ]

    capture_log(fn ->
      assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes), server())
    end)

    assert stored_label(row) == "typed"
  end

  test "merges an old update by its revision when the oplog has a newer entry it can't read" do
    stand_logged_merge()

    # A model no point of the history has.
    unplaced = "00112233445566778899aabbccddeeff"
    ModelHistory.record_model(unplaced, Model.empty(), "0.5.0")

    visit = create_visit(%{title: "Bergen N1"})
    set_revisions(Visit, visit.id, %{"title" => stamp_ago(20)})

    insert_oplog_row(%{
      authority: "rules",
      data_model_id: ModelHistory.model_id(unplaced),
      entity_id: visit.id,
      entity_type: Visit,
      new_data: %{"city" => "Bergen"},
      op: "update",
      server_written_at: minutes_ago(20),
      written_at: minutes_ago(20)
    })

    log_removal(Visit, visit.id, %{"city" => "Bergen", "code" => "N1"})
    log_fill(Visit, visit.id, %{"title" => "Bergen N1"})

    new_data = %{"city" => "Moss", "code" => "N1"}
    write = visit_update(visit, new_data, stamp: stamp_ago(30))

    assert {:ok, %{"status" => "confirmed", "overridden_values" => %{"0" => ^new_data}}} =
             run(envelope([write]), server())

    assert stored_visit(visit).title == "Bergen N1"
  end

  # The code is made from the street, gone since, and the label, which stands, and the city from the code.
  test "lets a newer merged field stand against an old update of one it was made from on the way" do
    base = Enum.reject(visit_base(), &(&1[:name] == :keeper))
    term = {:concat, [name: [:street], name: [:label]]}

    stand_logged(
      Enum.concat(base, [visit_member(Stop, :street, :string, optional: true)]),
      [
        visit_member(Stop, :code, :string, backfill: %Value{term: term}, optional: true),
        %{op: :delete_attribute, entity_type: Stop, name: :street},
        visit_member(Stop, :city, :string,
          backfill: %Value{term: {:name, [:code]}},
          optional: true
        ),
        %{op: :delete_attribute, entity_type: Stop, name: :code}
      ]
    )

    stop = create_stop(%{city: "Kai 1", label: "1"})
    set_revisions(Stop, stop.id, %{"city" => stamp_ago(20), "label" => stamp_ago(20)})
    log_fill(Stop, stop.id, %{"city" => "Kai 1"})

    new_data = %{"label" => "2", "street" => "Allé"}
    write = typed_write("update", Stop, stop.id, new_data, stamp: stamp_ago(30))

    assert {:ok, %{"status" => "confirmed", "overridden_values" => %{"0" => ^new_data}}} =
             run(envelope([write]), server())

    assert %Stop{city: "Kai 1", label: "1"} = stored_stop(stop)
  end

  # A visit's title made required from its city and, unless it's gone too, another field.
  defp stand_logged_title_nils(other, deletes) do
    title = %{op: :update_attribute, entity_type: Visit, line: 1, name: :title}
    term = {:concat, [name: [:city], value: " ", name: other]}
    base = Enum.reject(visit_base(), &(&1[:name] == :keeper))

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :code, :string, optional: true),
        visit_member(Visit, :stop, Stop, optional: true)
      ]),
      [
        Map.put(title, :changes, optional: false, backfill: %Value{term: term}),
        %{op: :delete_attribute, entity_type: Visit, name: :city}
        | deletes
      ]
    )
  end

  test "refills a field without another row's value a newer edit had replaced" do
    stand_logged_title_nils([:stop, :code], [
      %{op: :delete_attribute, entity_type: Stop, name: :code}
    ])

    stop = create_stop(%{label: "North"})
    log_old_edit(Stop, stop.id, 20, %{"code" => "N1"})
    log_removal(Stop, stop.id, %{"code" => "N1"})
    visit = create_merged_visit(%{stop_id: stop.id})

    writes = [
      typed_write("update", Stop, stop.id, %{"code" => "old"}, stamp: stamp_ago(31)),
      visit_update(visit, %{"city" => "Moss"}, stamp: stamp_ago(30))
    ]

    capture_log(fn ->
      assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes), server())
    end)

    assert stored_visit(visit).title == "Moss N1"
  end

  # The reference still stands, and the update sets it too.
  test "refills no field from an old update of a field that still stands" do
    stand_logged_title_nils([:stop, :label], [])

    [stop, other] = [create_stop(%{label: "N1"}), create_stop(%{label: "S2"})]
    visit = create_merged_visit(%{stop_id: stop.id})
    set_revisions(Visit, visit.id, %{"stop_id" => stamp_ago(20), "title" => stamp_ago(60)})

    new_data = %{"city" => "Moss", "stop_id" => other.id}
    write = visit_update(visit, new_data, stamp: stamp_ago(30))

    assert_left_out(write, %{"city" => "Moss"})
    assert %Visit{stop_id: stop_id, title: "Oslo N1"} = stored_visit(visit)
    assert stop_id == stop.id
  end

  test "refills no required field with nil, and still judges the batch's other values" do
    stand_logged_label(:first)

    [cleared, stale] = [create_labelled(), create_labelled()]
    log_fill(Module21, cleared.id, %{"label" => "stored"})

    write = fn row, new_data, minutes ->
      typed_write("update", Module21, row.id, new_data, stamp: stamp_ago(minutes))
    end

    writes = [
      write.(cleared, %{"first" => nil}, 15),
      write.(stale, %{"first" => "Moss", "label" => nil}, 30)
    ]

    capture_log(fn ->
      assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes), server())
    end)

    assert stored_label(cleared) == "stored"
    assert stored_label(stale) == "stored"
  end

  test "settles no required field with nil, and still judges the batch's other values" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:keeper, :title]))
    term = {:concat, [name: [:city], name: [:code]]}

    stand_logged(
      Enum.concat(base, [visit_member(Visit, :code, :string, optional: true)]),
      [
        visit_member(Visit, :title, :string, backfill: %Value{term: term}),
        %{op: :delete_attribute, entity_type: Visit, name: :city},
        %{op: :delete_attribute, entity_type: Visit, name: :code}
      ]
    )

    cleared = create_merged_visit()
    stale = create_migrated_visit(%{title: "Bergen"})
    log_old_edit(Visit, stale.id, 20, %{"city" => "Berg", "code" => "en"})

    writes = [
      visit_update(cleared, %{"city" => nil}, stamp: stamp_ago(31)),
      visit_update(stale, %{"city" => "Mo", "code" => "ss"}, stamp: stamp_ago(30))
    ]

    capture_log(fn ->
      assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes), server())
    end)

    assert stored_visit(cleared).title == "Oslo N1"
    assert stored_visit(stale).title == "Bergen"
  end

  # The city is at most 8 characters.
  test "lands an old batch without what it merges when it's refused with it, a resend too" do
    base = Enum.reject(visit_base(), &(&1[:name] == :keeper))
    term = {:concat, [name: [:street], name: [:code]]}

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :code, :string, optional: true),
        visit_member(Stop, :street, :string, optional: true)
      ]),
      [
        visit_member(Stop, :city, :string, backfill: %Value{term: term}, optional: true),
        %{op: :delete_attribute, entity_type: Stop, name: :code},
        %{op: :delete_attribute, entity_type: Stop, name: :street}
      ]
    )

    stop = create_stop(%{city: "Kai 1", label: "North"})
    set_revisions(Stop, stop.id, %{"label" => stamp_ago(60)})
    log_removal(Stop, stop.id, %{"code" => " 1", "street" => "Kai"})
    log_fill(Stop, stop.id, %{"city" => "Kai 1"})

    # One whose values a newer edit had replaced is left out all the same.
    stale = create_stop(%{city: "Bryggen"})
    set_revisions(Stop, stale.id, %{"city" => stamp_ago(60)})
    log_old_edit(Stop, stale.id, 20, %{"code" => "en", "street" => "Brygg"})

    new_data = %{"label" => "South", "street" => "Storgata"}
    stale_data = %{"code" => "1", "street" => "Allé"}

    batch =
      envelope([
        typed_write("update", Stop, stop.id, new_data, stamp: stamp_ago(31)),
        typed_write("update", Stop, stale.id, stale_data, stamp: stamp_ago(30))
      ])

    capture_log(fn ->
      assert {:ok, %{"status" => "confirmed"} = answer} = run(batch, server())
      assert answer["untranslated_values"] == %{"0" => %{"street" => "Storgata"}}

      assert answer["overridden_values"] == %{
               "0" => %{"street" => "Storgata"},
               "1" => stale_data
             }

      assert run(batch, server()) == {:ok, answer}
    end)

    assert %Stop{city: "Kai 1", label: "South"} = stored_stop(stop)
    assert stored_stop(stale).city == "Bryggen"
  end

  test "merges old updates of two tabs, each of one deleted field, whichever comes first" do
    stand_logged_merge()

    city = {%{"city" => "Moss"}, 30}
    code = {%{"code" => "S2"}, 25}

    for edits <- [[city, code], [code, city]] do
      visit = create_merged_visit()

      for {new_data, minutes} <- edits do
        write = visit_update(visit, new_data, stamp: stamp_ago(minutes))

        assert run(envelope([write]), server()) == confirmed(%{})
      end

      assert stored_visit(visit).title == "Moss S2"
    end
  end

  test "keeps the newer of two old updates of one deleted field beside another one's, whatever the order" do
    stand_logged_merge()

    edits = [{%{"city" => "Moss"}, 30}, {%{"code" => "S2"}, 28}, {%{"city" => "Voss"}, 26}]

    for first <- edits, second <- edits -- [first], third <- edits -- [first, second] do
      visit = create_merged_visit()

      answers =
        for {new_data, minutes} <- [first, second, third], into: %{} do
          write = visit_update(visit, new_data, stamp: stamp_ago(minutes))
          {:ok, answer} = run(envelope([write]), server())

          {minutes, answer["overridden_values"]}
        end

      order = Enum.map([first, second, third], &elem(&1, 1))
      moss_late? = Enum.find_index(order, &(&1 == 30)) > Enum.find_index(order, &(&1 == 26))

      assert answers == %{
               26 => %{},
               28 => %{},
               30 => if(moss_late?, do: %{"0" => %{"city" => "Moss"}}, else: %{})
             }

      assert stored_visit(visit).title == "Voss S2"
    end
  end

  test "keeps a merged field edited after an old update landed in it" do
    stand_logged_merge()

    visit = create_merged_visit()
    write = visit_update(visit, %{"city" => "Moss"}, stamp: stamp_ago(30))
    assert run(envelope([write]), server()) == confirmed(%{})

    DB.update!(Visit, visit.id, title: "Edited")

    assert_left_out(visit_update(visit, %{"code" => "S2"}, stamp: stamp_ago(25)), %{
      "code" => "S2"
    })

    assert stored_visit(visit).title == "Edited"
  end

  # A visit's city and its stop's code, merged into the title.
  defp stand_logged_stop_merge do
    base = Enum.reject(visit_base(), &(&1[:name] in [:keeper, :title]))
    term = {:concat, [name: [:city], value: " ", name: [:stop, :code]]}

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :code, :string, optional: true),
        visit_member(Visit, :stop, Stop, optional: true)
      ]),
      [
        visit_member(Visit, :title, :string, backfill: %Value{term: term}, optional: true),
        %{op: :delete_attribute, entity_type: Visit, name: :city},
        %{op: :delete_attribute, entity_type: Stop, name: :code}
      ]
    )
  end

  test "merges an old update with another row's deleted field an earlier one landed with" do
    stand_logged_stop_merge()

    stop = create_stop(%{label: "North"})
    log_removal(Stop, stop.id, %{"code" => "N1"})
    visit = create_merged_visit(%{stop_id: stop.id})

    batches =
      for {city, code, minutes} <- [{"Moss", "S2", 30}, {"Voss", "old", 32}, {"Kai", nil, 25}] do
        stamp = [stamp: stamp_ago(minutes)]
        stop_write = typed_write("update", Stop, stop.id, %{"code" => code}, stamp)
        visit_write = visit_update(visit, %{"city" => city}, stamp)

        envelope(if(code, do: [stop_write, visit_write], else: [visit_write]))
      end

    titles =
      for batch <- batches do
        capture_log(fn -> assert {:ok, %{"status" => "confirmed"}} = run(batch, server()) end)

        stored_visit(visit).title
      end

    assert titles == ["Moss S2", "Moss S2", "Kai S2"]
  end

  test "rewrites a resend as first when a newer old update of its field landed since" do
    stand_logged_merge()

    visit = create_merged_visit()
    batch = envelope([visit_update(visit, %{"city" => "Moss"}, stamp: stamp_ago(30))])
    newer = envelope([visit_update(visit, %{"city" => "Voss"}, stamp: stamp_ago(25))])

    assert run(batch, server()) == confirmed(%{})
    assert stored_visit(visit).title == "Moss N1"

    assert run(newer, server()) == confirmed(%{})
    assert stored_visit(visit).title == "Voss N1"

    {:ok, steps} = History.steps_since(@old_client_digest)
    points = fn -> History.points_since(@old_client_digest) end

    translate = fn as_filled ->
      {:ok, %{"writes" => writes}, _info} =
        Translation.translate(batch, steps, nil, nil, fn -> [] end, points, as_filled: as_filled)

      writes
    end

    assert [%{"new_data" => %{"title" => "Moss N1"}}] = translate.(%{"0" => ["title"]})

    assert run(batch, server()) == confirmed(%{})
    assert stored_visit(visit).title == "Voss N1"
  end

  # Old tabs are given the city and the code as they were made here, whatever the title is.
  defp stand_logged_merge_given do
    base = Enum.reject(visit_base(), &(&1[:name] in [:keeper, :title]))
    term = {:concat, [name: [:city], value: " ", name: [:code]]}

    delete = fn name, given ->
      %{
        op: :delete_attribute,
        entity_type: Visit,
        line: 2,
        name: name,
        opts: [old_clients_get: %Value{term: {:value, given}}]
      }
    end

    stand_logged(
      Enum.concat(base, [visit_member(Visit, :code, :string, optional: true)]),
      [
        visit_member(Visit, :title, :string, backfill: %Value{term: term}, optional: true),
        delete.(:city, "Oslo"),
        delete.(:code, "N1")
      ]
    )
  end

  test "merges an old update with a late edit of a field it sent back unchanged" do
    stand_logged_merge_given()

    visit = create_merged_visit()

    for {new_data, minutes} <- [
          {%{"city" => "Moss"}, 30},
          {%{"city" => "Oslo", "code" => "S2"}, 25}
        ] do
      write = visit_update(visit, new_data, stamp: stamp_ago(minutes))
      assert {:ok, %{"status" => "confirmed"}} = run(envelope([write]), server())
    end

    assert stored_visit(visit).title == "Moss S2"
  end

  test "answers a resend of a merged old update under another replica as first" do
    stand_logged_merge_given()

    visit = create_merged_visit()
    set_revisions(Visit, visit.id, %{"open" => stamp_ago(10), "title" => stamp_ago(10)})

    batch =
      envelope([
        visit_update(visit, %{"city" => "Moss"}, stamp: stamp_ago(31)),
        visit_update(visit, %{"open" => false}, stamp: stamp_ago(30))
      ])

    assert {:ok, %{"replacement_values" => %{"1" => %{"open" => true}}} = first} =
             run(batch, server())

    resent = %{batch | "replica_id" => UUID.uuid4(), "seq" => 2}

    assert run(resent, server()) == {:ok, Map.put(first, "other_replica", true)}
  end

  # Nothing of the stop's update lands, so no clock check sees its stamp.
  test "settles no field from another row's edit with a stamp ahead of the clock" do
    stand_logged_stop_merge()

    stop = create_stop(%{label: "North"})
    log_removal(Stop, stop.id, %{"code" => "N1"})
    visit = create_merged_visit(%{stop_id: stop.id})

    titles =
      for {city, code, minutes, code_minutes} <- [{"Moss", "S2", 30, -600}, {"Kai", "S3", 25, 25}] do
        writes = [
          typed_write("update", Stop, stop.id, %{"code" => code}, stamp: stamp_ago(code_minutes)),
          visit_update(visit, %{"city" => city}, stamp: stamp_ago(minutes))
        ]

        capture_log(fn ->
          assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes), server())
        end)

        stored_visit(visit).title
      end

    assert titles == ["Oslo N1", "Kai S3"]
  end

  # One file makes the stop's tag from its code, and the next one the title from the city and the tag.
  test "settles no field from another row's one made since an old update landed with it" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:keeper, :title]))
    title = {:concat, [name: [:city], value: " ", name: [:stop, :tag]]}

    last = [
      visit_member(Visit, :title, :string, backfill: %Value{term: title}, optional: true),
      %{op: :delete_attribute, entity_type: Visit, name: :city},
      %{op: :delete_attribute, entity_type: Stop, name: :tag}
    ]

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :code, :string, optional: true),
        visit_member(Visit, :stop, Stop, optional: true)
      ]),
      [
        visit_member(Stop, :tag, :string,
          backfill: %Value{term: {:name, [:code]}},
          optional: true
        ),
        %{op: :delete_attribute, entity_type: Stop, name: :code} | last
      ]
    )

    middle_digest = split_last_file(length(last))

    stop = create_stop(%{label: "North"})
    log_removal(Stop, stop.id, %{"code" => "N1"})

    effect = %{
      entity_id: stop.id,
      entity_type: Stop,
      new_data: %{"tag" => "N1"},
      old_data: nil,
      op: :update,
      server_written_at: minutes_ago(15),
      written_at: minutes_ago(15)
    }

    Oplog.append_encoded([effect], middle_digest)

    visit = create_visit(%{stop_id: stop.id, title: "Oslo N1"})
    set_revisions(Visit, visit.id, %{"title" => stamp_ago(10)})
    log_removal(Visit, visit.id, %{"city" => "Oslo"})
    log_fill(Visit, visit.id, %{"title" => "Oslo N1"})

    titles =
      for {city, code, minutes, code_minutes} <- [{"Moss", "S2", 30, 30}, {"Kai", "old", 28, 40}] do
        writes = [
          typed_write("update", Stop, stop.id, %{"code" => code}, stamp: stamp_ago(code_minutes)),
          visit_update(visit, %{"city" => city}, stamp: stamp_ago(minutes))
        ]

        capture_log(fn ->
          assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes), server())
        end)

        stored_visit(visit).title
      end

    assert titles == ["Moss S2", "Moss S2"]
  end

  # A row created an hour ago, by the oplog, with a field the file after the batch's point gave a newer
  # revision than the delete below.
  defp create_filled(row, field \\ "label") do
    set_revisions(row.__struct__, row.id, %{field => stamp_ago(10)})

    {:ok, _result} =
      Connection.query(
        ~s|UPDATE "hologram_system"."oplog" SET "written_at" = $1 WHERE "entity_id" = $2|,
        [Codec.encode(minutes_ago(60), :datetime), Codec.encode(row.id, :id)]
      )

    row
  end

  defp old_delete(row), do: %{delete_write(row.__struct__, row) | "stamp" => stamp_ago(30)}

  test "lands an old delete of a row only a migration changed since, a resend too" do
    stand_logged_label(:first)

    filled = create_filled(create_account("Oslo"))
    log_fill(Module21, filled.id, %{"label" => "Oslo"})

    edited = create_filled(create_account("Oslo"))
    log_old_edit(Module21, edited.id, 40, %{"label" => "Oslo"})
    log_fill(Module21, edited.id, %{"label" => "Oslo"})

    for row <- [filled, edited] do
      batch = envelope([old_delete(row)])

      assert run(batch, server()) == confirmed(%{})
      assert EntityOperations.get(Module21, row.id) == nil
      assert run(batch, server()) == confirmed(%{})
    end
  end

  test "keeps the row of an old delete somebody changed since, or the oplog has no fill of" do
    stand_logged_label(:first)

    unlogged = create_filled(create_account("Oslo"))

    changed =
      for new_data <- [%{"first" => "Oslo"}, %{"label" => "Oslo"}] do
        row = create_filled(create_account("Oslo"))
        log_old_edit(Module21, row.id, 20, new_data)
        log_fill(Module21, row.id, %{"label" => "Oslo"})

        row
      end

    for row <- [unlogged | changed] do
      assert {:ok, %{"status" => "confirmed"}} = run(envelope([old_delete(row)]), server())
      assert stored_label(row) == "Oslo"
    end
  end

  test "lands an old delete after an older update that landed late" do
    stand_logged_label(:first)

    row = create_filled(create_account("Oslo"))
    log_removal(Module21, row.id, %{"first" => "Oslo"})
    log_fill(Module21, row.id, %{"label" => "Oslo"})

    update = typed_write("update", Module21, row.id, %{"first" => "Moss"}, stamp: stamp_ago(40))

    assert run(envelope([update]), server()) == confirmed(%{})
    assert stored_label(row) == "Moss"

    assert run(envelope([old_delete(row)]), server()) == confirmed(%{})
    assert EntityOperations.get(Module21, row.id) == nil
  end

  test "keeps a row only a migration changed since an old delete when another row points at it" do
    code = %{op: :add_attribute, entity_type: Todo, name: :code, opts: [], type: :string}

    stand_logged(
      [
        %{op: :create_entity_type, entity_type: Todo},
        code,
        %{op: :create_entity_type, entity_type: Subtask}
      ],
      [
        Map.merge(code, %{
          line: 1,
          name: :title,
          opts: [backfill: %Value{term: {:name, [:code]}}, optional: true]
        }),
        %{op: :delete_attribute, entity_type: Todo, name: :code}
      ]
    )

    [pointed_at, other] =
      for _nth <- 1..2 do
        todo =
          %{title: "N1"}
          |> Todo.new()
          |> DB.create!()
          |> create_filled("title")

        log_fill(Todo, todo.id, %{"title" => "N1"})

        todo
      end

    %{task_id: pointed_at.id}
    |> Subtask.new()
    |> DB.create!()

    assert {:ok, %{"status" => "confirmed"}} =
             run(envelope([old_delete(pointed_at), old_delete(other)]), server())

    assert EntityOperations.get(Todo, pointed_at.id).title == "N1"
    assert EntityOperations.get(Todo, other.id) == nil
  end

  test "lands an old delete of a job only the framework and a migration changed since" do
    code = %{op: :add_attribute, entity_type: Upload, name: :code, opts: [], type: :string}

    stand_logged(
      [%{op: :create_entity_type, entity_type: Upload}, code],
      [
        Map.merge(code, %{
          line: 1,
          name: :label,
          opts: [backfill: %Value{term: {:name, [:code]}}, optional: true]
        }),
        %{op: :delete_attribute, entity_type: Upload, name: :code}
      ]
    )

    user = create_user("old-job-delete@example.com")

    [left, edited] =
      for _nth <- 1..2 do
        job =
          Context.with_actor(user.id, fn -> Hologram.Job.create!(Upload, %{label: "N1"}) end)

        create_filled(job)
        log_old_edit(Upload, job.id, 20, %{"attempt" => 1, "status" => "queued"})
        log_fill(Upload, job.id, %{"label" => "N1"})

        job
      end

    log_old_edit(Upload, edited.id, 20, %{"label" => "N1", "status" => "queued"})

    for job <- [left, edited] do
      assert {:ok, %{"status" => "confirmed"}} =
               run(envelope([old_delete(job)]), server(user.id))
    end

    assert EntityOperations.get(Upload, left.id) == nil
    assert EntityOperations.get(Upload, edited.id).label == "N1"
  end

  # Moves the visits' city to the stop they point at.
  defp stand_logged_most_common(moved) do
    move = [
      visit_member(Stop, :city, :string,
        backfill: %Value{term: {:most_common, {:referencing, Visit, :stop}, :city}},
        optional: true
      )
    ]

    delete = [visit_delete(:delete_attribute, Visit, :city, [:stop, :city])]
    added = Enum.concat(visit_base(), [visit_member(Visit, :stop, Stop, optional: true)])

    if moved == :moved_before,
      do: stand_logged(added ++ move, delete),
      else: stand_logged(added, move ++ delete)

    stop = create_stop(%{city: "Oslo"})
    set_revisions(Stop, stop.id, %{"city" => stamp_ago(60)})

    visit = create_visit(%{stop_id: stop.id})
    set_revisions(Visit, visit.id, %{"stop_id" => stamp_ago(60)})

    {stop, visit}
  end

  defp last_copy do
    {entry, _run} = Oplog.last_entry_through(Oplog.last_serial())

    entry
    |> Oplog.place()
    |> Cursor.encode(Oplog.sync_tokens_digest(), "0", "0", 0)
  end

  # Another row of the type that stopped pointing at the stop.
  defp log_leaving(op, entity_type, minutes, old_data, new_data \\ nil) do
    insert_oplog_row(%{
      authority: "rules",
      data_model_id: ModelHistory.model_id(@old_digest),
      entity_type: entity_type,
      new_data: new_data,
      old_data: old_data,
      op: op,
      server_written_at: minutes_ago(minutes),
      written_at: minutes_ago(minutes)
    })
  end

  defp city_update(visit, copy) do
    [visit_update(visit, %{"city" => "Moss"}, stamp: stamp_ago(30))]
    |> envelope()
    |> Map.put("copy", copy)
  end

  test "leaves out an old update's value most_common moved to a row another row left since, a resend too" do
    for {op, new_stop} <- [{"delete", nil}, {"update", Entity.generate_id()}, {"update", :none}] do
      {stop, visit} = stand_logged_most_common(:moved_since)
      copy = last_copy()

      new_data =
        case new_stop do
          nil -> nil
          :none -> %{"stop_id" => nil}
          id -> %{"stop_id" => id}
        end

      log_leaving(op, Visit, 20, %{"stop_id" => stop.id}, new_data)
      log_fill(Stop, stop.id, %{"city" => "Oslo"})

      batch = city_update(visit, copy)

      capture_log(fn ->
        assert {:ok,
                %{
                  "status" => "confirmed",
                  "untranslated_values" => %{"0" => %{"city" => "Moss"}}
                }} = answer = run(batch, server())

        assert run(batch, server()) == answer
      end)

      assert stored_stop(stop).city == "Oslo"
    end
  end

  test "saves an old update's value most_common moved when no row is known to have left since" do
    leave = fn stop, minutes ->
      log_leaving("delete", Visit, minutes, %{"stop_id" => stop.id})
    end

    fill = fn stop -> log_fill(Stop, stop.id, %{"city" => "Oslo"}) end

    for {moved, copy?, log} <- [
          {:moved_since, true, fn stop -> {leave.(stop, 40), fill.(stop)} end},
          {:moved_since, true, fn stop -> {fill.(stop), leave.(stop, 5)} end},
          {:moved_since, true,
           fn stop -> {leave.(%{id: Entity.generate_id()}, 20), fill.(stop)} end},
          {:moved_since, false, fn stop -> {leave.(stop, 20), fill.(stop)} end},
          {:moved_before, true, fn stop -> leave.(stop, 20) end}
        ] do
      {stop, visit} = stand_logged_most_common(moved)
      copy = if copy?, do: last_copy()
      log.(stop)

      assert run(city_update(visit, copy), server()) == confirmed(%{})
      assert stored_stop(stop).city == "Moss"
    end
  end

  test "leaves out an old update's value a chain of most_common moved when a row left on the way" do
    for {left_type, field} <- [{Visit, "stop_id"}, {Stop, "area_id"}] do
      referencing = fn type, to_one, read ->
        %Value{term: {:most_common, {:referencing, type, to_one}, read}}
      end

      added = Enum.concat(visit_base(), [visit_member(Visit, :stop, Stop, optional: true)])

      stand_logged(added, [
        visit_member(Stop, :town, :string,
          backfill: referencing.(Visit, :stop, :city),
          optional: true
        ),
        visit_member(Stop, :city, :string,
          backfill: referencing.(Stop, :area, :town),
          optional: true
        ),
        visit_delete(:delete_attribute, Visit, :city, [:stop, :area, :city]),
        %{op: :delete_attribute, entity_type: Stop, name: :town}
      ])

      area = create_stop(%{city: "Oslo"})
      stop = create_stop(%{area_id: area.id})
      visit = create_visit(%{stop_id: stop.id})
      set_revisions(Stop, area.id, %{"city" => stamp_ago(60)})
      set_revisions(Stop, stop.id, %{"area_id" => stamp_ago(60)})
      set_revisions(Visit, visit.id, %{"stop_id" => stamp_ago(60)})

      copy = last_copy()
      left = if left_type == Visit, do: stop, else: area
      log_leaving("delete", left_type, 20, %{field => left.id})

      capture_log(fn ->
        assert {:ok, %{"status" => "confirmed"}} = run(city_update(visit, copy), server())
      end)

      assert stored_stop(area).city == "Oslo"
    end
  end

  # A visit's title, which is required, is made from the code of the stop it's at. The same file deletes the
  # code.
  defp stand_logged_spot do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :title]))
    code = %Value{term: {:name, [:spot, :code]}}

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :city, :string, optional: true),
        visit_member(Stop, :code, :string, optional: true),
        visit_member(Visit, :spot, Stop, optional: true)
      ]),
      [
        visit_member(Visit, :title, :string, backfill: code),
        %{op: :delete_attribute, entity_type: Stop, name: :code},
        %{op: :delete_relationship, entity_type: Visit, name: :spot}
      ]
    )

    [oslo, none] = for label <- ["Oslo", "None"], do: create_stop(%{label: label})
    log_removal(Stop, oslo.id, %{"code" => "Oslo"})
    log_removal(Stop, none.id, %{"open" => true})

    {oslo, none}
  end

  defp spot_create(id, stop),
    do: typed_write("create", Visit, id, %{"spot_id" => stop.id}, stamp: stamp_ago(29))

  # The title a visit created at the given stop lands with after the given write, whose sender's copy is the
  # given one.
  defp title_beside(write, stop, copy \\ nil) do
    id = Entity.generate_id()
    sent = envelope([write, spot_create(id, stop)])
    batch = if copy, do: Map.put(sent, "copy", copy), else: sent

    capture_log(fn ->
      assert {:ok, %{"status" => "confirmed"}} = run(batch, server())
    end)

    EntityOperations.get(Visit, id).title
  end

  # Deletes the row after its last copy, and answers the copy and a stamp of an edit made with it.
  defp delete_after_copy(%entity_type{id: id} = row) do
    copy = last_copy()
    stamp = stamp_above(row)
    :ok = EntityOperations.delete(entity_type, id, stamp: stamp)

    {copy, stamp}
  end

  test "fills an old create from the oplog beside an update it can't give a required value" do
    {oslo, none} = stand_logged_spot()
    visit = create_migrated_visit(%{title: "Kept"})
    write = visit_update(visit, %{"spot_id" => none.id}, stamp: stamp_ago(30))

    assert title_beside(write, oslo) == "Oslo"
    assert stored_visit(visit).title == "Kept"
  end

  test "fills an old create from the oplog beside an update of a row that is gone" do
    {oslo, none} = stand_logged_spot()
    gone = %Visit{id: Entity.generate_id()}
    write = visit_update(gone, %{"spot_id" => none.id}, stamp: stamp_ago(30))

    assert title_beside(write, oslo) == "Oslo"
    assert stored_visit(gone) == nil

    # Without its reference it has no title either.
    for spot_id <- [none.id, nil] do
      visit = stored_visit(create_visit(%{title: "Gone"}))
      {copy, stamp} = delete_after_copy(visit)

      assert title_beside(visit_update(visit, %{"spot_id" => spot_id}, stamp: stamp), oslo, copy) ==
               "Oslo"

      assert stored_visit(visit) == nil
    end
  end

  test "fills an old create from the oplog beside a value too long in a row that is gone" do
    {oslo, _none} = stand_logged_spot()
    stop = create_stop(%{label: "Gone"})
    {copy, stamp} = delete_after_copy(stop)
    write = typed_write("update", Stop, stop.id, %{"city" => "Longer than eight"}, stamp: stamp)

    assert title_beside(write, oslo, copy) == "Oslo"
    assert stored_stop(stop) == nil
  end

  test "refuses an old batch for the create the oplog can't give its required value" do
    {oslo, none} = stand_logged_spot()
    [filled, unfilled] = ids = [Entity.generate_id(), Entity.generate_id()]

    batch =
      envelope([
        typed_write("update", Stop, oslo.id, %{"label" => "Bergen"}, stamp: stamp_above(oslo)),
        spot_create(unfilled, none),
        spot_create(filled, oslo)
      ])

    assert run(batch, server()) == rejected(1, :backfill_failed)
    assert run(batch, server()) == rejected(1, :backfill_failed)
    assert Enum.map(ids, &EntityOperations.get(Visit, &1)) == [nil, nil]
    assert stored_stop(oslo).label == "Oslo"
  end

  # The oplog has a newer edit of the hub, so with it the update is left out and the stop keeps an area the
  # sender may not read. The visit then has no title, whatever it takes from the oplog itself. Without it the visit's
  # title is made from the hub sent, which still doesn't land over the newer edit.
  test "lands an old batch that only lands when none of its writes is filled from the oplog" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:area, :city, :keeper, :title]))
    title = %Value{term: {:name, [:spot, :area, :label]}}

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :hub, Stop, optional: true),
        visit_member(Visit, :spot, Stop, optional: true)
      ]),
      [
        visit_member(Stop, :area, Stop, backfill: %Value{term: {:name, [:hub]}}, optional: true),
        visit_member(Visit, :title, :string, backfill: title),
        %{op: :delete_relationship, entity_type: Stop, name: :hub},
        %{op: :delete_relationship, entity_type: Visit, name: :spot}
      ]
    )

    oslo = create_stop(%{label: "Oslo"})
    closed = create_stop(%{open: false})
    stop = create_stop(%{area_id: closed.id})
    set_revisions(Stop, stop.id, %{"area_id" => stamp_ago(60)})
    log_old_edit(Stop, stop.id, 20, %{"hub_id" => closed.id})

    write = stop_update(stop, %{"hub_id" => oslo.id})

    assert title_beside(write, stop) == "Oslo"
    assert stored_stop(stop).area_id == closed.id
  end

  # Each write gets what it does when sent alone. The visit would get a title of the outdated hub only if the batch
  # was refused otherwise, as in "lands an old batch that only lands when none of its writes is filled from the
  # oplog".
  test "leaves out an outdated old update beside a create with a nil the oplog can't fill" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:area, :city, :keeper, :title]))
    note = %Value{term: {:name, [:spot, :area, :label]}}

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :hub, Stop, optional: true),
        visit_member(Visit, :spot, Stop, optional: true),
        visit_member(Visit, :note, :string, optional: true)
      ]),
      [
        visit_member(Stop, :area, Stop, backfill: %Value{term: {:name, [:hub]}}, optional: true),
        %{
          op: :update_attribute,
          entity_type: Visit,
          line: 1,
          name: :note,
          changes: [backfill: note, optional: false]
        },
        visit_member(Visit, :title, :string,
          backfill: %Value{term: {:name, [:note]}},
          optional: true
        ),
        %{
          op: :delete_attribute,
          entity_type: Visit,
          line: 1,
          name: :note,
          opts: [old_clients_get: %Value{term: {:value, "N"}}]
        },
        %{op: :delete_relationship, entity_type: Stop, name: :hub},
        %{op: :delete_relationship, entity_type: Visit, name: :spot}
      ]
    )

    oslo = create_stop(%{label: "Oslo"})
    closed = create_stop(%{open: false})
    stop = create_stop(%{area_id: closed.id})
    set_revisions(Stop, stop.id, %{"area_id" => stamp_ago(60)})
    log_old_edit(Stop, stop.id, 20, %{"hub_id" => closed.id})

    id = Entity.generate_id()
    new_data = %{"note" => nil, "spot_id" => stop.id}
    update = stop_update(stop, %{"hub_id" => oslo.id})
    create = typed_write("create", Visit, id, new_data, stamp: stamp_ago(29))

    capture_log(fn ->
      assert {:ok, %{"status" => "confirmed", "overridden_values" => overridden_values}} =
               run(envelope([update, create]), server())

      assert overridden_values == %{"0" => %{"hub_id" => oslo.id}}
    end)

    assert stored_stop(stop).area_id == closed.id
    assert %Visit{title: nil} = EntityOperations.get(Visit, id)
  end

  # The update settles the city as nil, which leaves the visit without its title however the create itself is
  # rewritten. The next way no write settles a field, so the newer city stays, and the title still takes the code
  # from the oplog.
  test "lands an old batch that only lands when none of its writes settles a field" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :title]))
    title = %Value{term: {:concat, [name: [:spot, :city], value: " ", name: [:spot, :code]]}}
    names = [:code, :name]

    stand_logged(
      Enum.concat([
        base,
        Enum.map(names, &visit_member(Stop, &1, :string, optional: true)),
        [visit_member(Visit, :spot, Stop, optional: true)]
      ]),
      Enum.concat([
        [
          visit_member(Stop, :city, :string,
            backfill: %Value{term: {:name, [:name]}},
            optional: true
          ),
          visit_member(Visit, :title, :string, backfill: title)
        ],
        Enum.map(names, &%{op: :delete_attribute, entity_type: Stop, name: &1}),
        [%{op: :delete_relationship, entity_type: Visit, name: :spot}]
      ])
    )

    stop = create_stop(%{city: "Oslo"})
    set_revisions(Stop, stop.id, %{"city" => stamp_ago(10)})
    log_removal(Stop, stop.id, %{"code" => "N1", "name" => "Oslo"})
    log_fill(Stop, stop.id, %{"city" => "Oslo"})

    assert title_beside(stop_update(stop, %{"name" => nil}), stop) == "Oslo N1"
    assert stored_stop(stop).city == "Oslo"
  end

  # Rewritten as a whole, the second update has nothing left, so its stamp isn't checked.
  test "lands an old batch with a stamp too far ahead on a write that only holds what the oplog says" do
    {oslo, none} = stand_logged_spot()
    [first, second] = for title <- ["A", "B"], do: create_migrated_visit(%{title: title})

    batch =
      envelope([
        visit_update(first, %{"spot_id" => none.id}, stamp: stamp_ago(30)),
        visit_update(second, %{"spot_id" => oslo.id}, stamp: stamp_ago(-60))
      ])

    capture_log(fn -> assert {:ok, %{"status" => "confirmed"}} = run(batch, server()) end)

    assert stored_visit(first).title == "A"
    assert stored_visit(second).title == "B"
  end

  # No write is moved, as each lands with the title the oplog has for it. Only without that has the second update
  # nothing left, and neither its stamp nor its base revisions are checked. The first one goes without it too.
  test "lands an old batch no write of which was moved with one that is refused and only holds what the oplog says" do
    {oslo, _none} = stand_logged_spot()

    for {stamp, given} <- [
          {stamp_ago(-60), %{}},
          {stamp_ago(28), %{"base_revisions" => "x"}}
        ] do
      [first, second] = for title <- ["A", "B"], do: create_migrated_visit(%{title: title})
      set_revisions(Visit, first.id, Map.new(["open", "title"], &{&1, stamp_ago(60)}))
      named = visit_update(second, %{"spot_id" => oslo.id}, stamp: stamp)

      writes = [
        visit_update(first, %{"open" => false, "spot_id" => oslo.id}, stamp: stamp_ago(30)),
        Map.merge(named, given)
      ]

      capture_log(fn ->
        assert {["Oslo", "Oslo"], ways, _next_ways} = translate_by_ways(writes, [])
        assert ways == %{}
      end)

      land_twice(writes)

      assert %{open: false, title: "A"} = stored_visit(first)
      assert stored_visit(second).title == "B"
    end
  end

  # No fill reads another row, so all that's left to try is the batch rewritten as a whole, then without the oplog.
  test "refuses an old batch no write of which was moved for what each of its rewritings holds" do
    stand_logged_title({:name, [:city]})

    for {given, reason} <- [
          {%{"stamp" => stamp_ago(-60)}, :invalid_stamp},
          {%{"stamp" => 0}, {:untranslatable, "write 0: stamp must be a positive integer"}}
        ] do
      visit = create_migrated_visit(%{title: "Oslo"})
      write = visit_update(visit, %{"city" => "Moss"})
      batch = envelope([Map.merge(write, given)])

      capture_log(fn -> assert run(batch, server()) == rejected(0, reason) end)

      assert stored_visit(visit).title == "Oslo"
    end
  end

  # A visit's title is made from its city, a place's street from the title of the visit it saw, and a project's name
  # from the code of its spot. The title the first update settles is too long for the street, so the batch is
  # rewritten as a whole, settling nothing. Only without what the oplog says of other rows has the project nothing
  # left, and neither its stamp nor its base revisions are checked.
  test "lands an old batch rewritten as a whole with a write that is refused and only holds what the oplog says" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:keeper, :title]))
    from = &%Value{term: {:name, &1}}

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :code, :string, optional: true),
        %{op: :create_entity_type, entity_type: Project},
        visit_member(Project, :spot, Stop, optional: true),
        %{op: :create_entity_type, entity_type: Place},
        visit_member(Place, :seen, Visit, optional: true)
      ]),
      [
        visit_member(Visit, :title, :string, backfill: from.([:city]), optional: true),
        visit_member(Place, :street, :string, backfill: from.([:seen, :title])),
        visit_member(Project, :name, :string, backfill: from.([:spot, :code]), optional: true),
        %{op: :delete_attribute, entity_type: Visit, name: :city},
        %{op: :delete_attribute, entity_type: Stop, name: :code},
        %{op: :delete_relationship, entity_type: Place, name: :seen},
        %{op: :delete_relationship, entity_type: Project, name: :spot}
      ]
    )

    for {stamp, given} <- [
          {stamp_ago(-60), %{}},
          {stamp_ago(28), %{"base_revisions" => "x"}}
        ] do
      visit = create_visit(%{title: "Short"})
      set_revisions(Visit, visit.id, %{"title" => stamp_ago(10)})
      log_removal(Visit, visit.id, %{"city" => "Short"})
      log_fill(Visit, visit.id, %{"title" => "Short"})

      spot = create_removed_stop(%{"code" => "O1"})

      project =
        %{name: "B"}
        |> Project.new()
        |> DB.create!()

      set_revisions(Project, project.id, %{"name" => stamp_ago(60)})

      place_id = Entity.generate_id()
      named = typed_write("update", Project, project.id, %{"spot_id" => spot.id}, stamp: stamp)

      land_twice([
        visit_update(visit, %{"city" => "Longer than eight"}, stamp: stamp_ago(30)),
        typed_write("create", Place, place_id, %{"seen_id" => visit.id}, stamp: stamp_ago(29)),
        Map.merge(named, given)
      ])

      assert stored_visit(visit).title == "Short"
      assert EntityOperations.get(Place, place_id).street == "Short"
      assert EntityOperations.get(Project, project.id).name == "B"
    end
  end

  # A stop's city is made from its first and last name, which the same file deletes. A note is made required
  # from the city of the area, and then deleted.
  defp stand_logged_names do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper]))
    full = %Value{term: {:concat, [name: [:first], value: " ", name: [:last]]}}

    stand_logged(
      Enum.concat(
        base,
        for(name <- [:first, :last, :note], do: visit_member(Stop, name, :string, optional: true))
      ),
      Enum.concat(
        [
          visit_member(Stop, :city, :string, backfill: full, optional: true),
          %{
            op: :update_attribute,
            entity_type: Stop,
            line: 1,
            name: :note,
            changes: [backfill: %Value{term: {:name, [:area, :city]}}, optional: false]
          }
        ],
        for {name, given} <- [first: "Ann", last: "Lee", note: "N"] do
          %{
            op: :delete_attribute,
            entity_type: Stop,
            line: 1,
            name: name,
            opts: [old_clients_get: %Value{term: {:value, given}}]
          }
        end
      )
    )
  end

  defp create_named_stop(values \\ %{}) do
    stop = create_stop(Map.merge(%{city: "Ann Lee", label: "A"}, values))
    set_revisions(Stop, stop.id, %{"city" => stamp_ago(10)})
    log_removal(Stop, stop.id, %{"first" => "Ann", "last" => "Lee"})
    log_fill(Stop, stop.id, %{"city" => "Ann Lee"})

    stop
  end

  @doc false
  @spec agreed(String.t(), String.t()) :: String.t()
  def agreed(name, name), do: name

  # A stop's city is made from its first and last name. A hint is made required from the first name, what the stop
  # saw from the hint of its area, and a note from that and the first name, which only gives one when they're the
  # same. The file deletes all but the city.
  defp stand_chained_notes do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper]))
    names = [:first, :last, :hint, :seen, :note]
    full = {:concat, [name: [:first], value: " ", name: [:last]]}

    fills =
      for {name, term} <- [
            hint: {:name, [:first]},
            seen: {:name, [:area, :hint]},
            note: {:function, __MODULE__, :agreed, [:seen, :first]}
          ] do
        change_attribute(Stop, name, optional: false, backfill: %Value{term: term})
      end

    stand_logged(
      Enum.concat(
        base,
        for(name <- names, do: visit_member(Stop, name, :string, optional: true))
      ),
      Enum.concat([
        [visit_member(Stop, :city, :string, backfill: %Value{term: full}, optional: true)],
        fills,
        for(name <- names, do: %{op: :delete_attribute, entity_type: Stop, name: name})
      ])
    )
  end

  # The note of the first stop can't be made, as the hint sent for its area is "Old" and its first name "New" by the
  # oplog. Without the oplog it can, as its first name is the "Old" sent then, but so is its hint, and the next one's
  # note can't be made from that. So each one is only rewritten without the oplog once the one before it was.
  test "rewrites an old batch as a whole once too many of its writes wait on each other" do
    stand_chained_notes()

    for {count, city} <- [{1, "Bo Lee"}, {2, "Bo Lee"}, {3, "Ann Lee"}] do
      area = create_stop(%{label: "A"})
      stops = for _place <- 1..count, do: create_stop(%{city: "New Lee"})

      for stop <- stops do
        set_revisions(Stop, stop.id, Map.new(["area_id", "city"], &{&1, stamp_ago(60)}))
        log_old_edit(Stop, stop.id, 20, %{"first" => "New"})
        log_removal(Stop, stop.id, %{"first" => "New", "last" => "Lee"})
      end

      areas = [area | stops]

      noted =
        for {stop, place} <- Enum.with_index(stops) do
          nils = %{"hint" => nil, "note" => nil, "seen" => nil}
          new_data = Map.merge(nils, %{"area_id" => Enum.at(areas, place).id, "first" => "Old"})

          stop_update(stop, new_data, 40 - place)
        end

      other = create_named_stop()

      batch =
        envelope(
          Enum.concat([
            [stop_update(area, %{"hint" => "Old"}, 41)],
            noted,
            [stop_update(other, %{"first" => "Bo"})]
          ])
        )

      capture_log(fn ->
        assert {:ok, %{"status" => "confirmed"}} = run(batch, server())
      end)

      assert stored_stop(other).city == city
      assert Enum.map(stops, &stored_stop(&1).city) == List.duplicate("New Lee", count)
    end
  end

  # The label edited since wins, and its row goes with the answer only when the batch is rewritten to the same
  # writes again.
  defp assert_answers_resend(writes, edited) do
    stale = stop_update(edited, %{"label" => "Old"})
    place = "#{length(writes)}"

    batch =
      writes
      |> Enum.concat([stale])
      |> envelope()

    capture_log(fn ->
      assert {:ok, %{"replacement_values" => %{^place => %{"label" => "New"}}}} =
               first = run(batch, server())

      assert run(batch, server()) == first
    end)
  end

  test "lands an old batch without the value too long that it settles beside a write it can't fill, a resend too" do
    stand_logged_names()

    closed = create_stop(%{open: false})
    noted = create_named_stop(%{area_id: closed.id})
    [long, edited] = for label <- ["B", "New"], do: create_named_stop(%{label: label})

    assert_answers_resend(
      [
        stop_update(noted, %{"first" => "Kai", "note" => nil}),
        stop_update(long, %{"first" => "Longer than eight"})
      ],
      edited
    )

    assert stored_stop(long).city == "Ann Lee"
  end

  test "answers a resend of an old batch whose writes were filled apart as first" do
    stand_logged_names()

    closed = create_stop(%{open: false})
    noted = create_named_stop(%{area_id: closed.id})
    [named, edited] = for label <- ["B", "New"], do: create_named_stop(%{label: label})

    assert_answers_resend(
      [
        stop_update(noted, %{"first" => "Kai", "note" => nil}),
        stop_update(named, %{"first" => "Bo"})
      ],
      edited
    )

    assert stored_stop(noted).city == "Kai Lee"
    assert stored_stop(named).city == "Bo Lee"
  end

  # The stop's label needs its own last name from the oplog, but not the code of its area, which makes the
  # city too long. The second write can't be given a title whatever the oplog is asked.
  test "takes from the oplog what each write of an old batch can do with" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :label, :title]))
    member = &visit_member(&1, &2, :string, optional: true)
    delete = &%{op: :delete_attribute, entity_type: Stop, name: &1}
    full = %Value{term: {:concat, [name: [:first], value: " ", name: [:last]]}}

    stand_logged(
      Enum.concat([
        base,
        Enum.map([:code, :first, :last], &member.(Stop, &1)),
        [visit_member(Visit, :spot, Stop, optional: true)]
      ]),
      Enum.concat([
        [
          visit_member(Stop, :label, :string, backfill: full, optional: true),
          visit_member(Stop, :city, :string,
            backfill: %Value{term: {:name, [:area, :code]}},
            optional: true
          ),
          visit_member(Visit, :title, :string, backfill: %Value{term: {:name, [:spot, :code]}})
        ],
        Enum.map([:code, :first, :last], delete),
        [%{op: :delete_relationship, entity_type: Visit, name: :spot}]
      ])
    )

    [oslo, none, long, named] =
      for label <- ["O", "N", "L", "Ann Lee"], do: create_stop(%{label: label})

    log_removal(Stop, oslo.id, %{"code" => "Oslo"})
    log_removal(Stop, none.id, %{"open" => true})
    log_removal(Stop, long.id, %{"code" => "Longer than eight"})

    set_revisions(Stop, named.id, %{"area_id" => stamp_ago(60), "label" => stamp_ago(10)})
    log_removal(Stop, named.id, %{"first" => "Ann", "last" => "Lee"})
    log_fill(Stop, named.id, %{"label" => "Ann Lee"})

    visit = create_migrated_visit(%{title: "Kept"})
    id = Entity.generate_id()

    batch =
      envelope([
        stop_update(named, %{"area_id" => long.id, "first" => "Bo"}),
        visit_update(visit, %{"spot_id" => none.id}, stamp: stamp_ago(30)),
        spot_create(id, oslo)
      ])

    capture_log(fn -> assert {:ok, %{"status" => "confirmed"}} = run(batch, server()) end)

    assert %Stop{city: nil, label: "Bo Lee"} = stop = stored_stop(named)
    assert stop.area_id == long.id
    assert stored_visit(visit).title == "Kept"
    assert EntityOperations.get(Visit, id).title == "Oslo"
  end

  # The area's code is too long for the created stop's city, so other rows' deleted fields aren't read after
  # all. The update sets no deleted field itself, so the oplog has no say in it then, and a newer edit of the
  # draft, which only the migration made from the city sent, doesn't leave out the title made from it. Rewritten
  # each by its own way, only the create goes without what the oplog says.
  test "rewrites an old batch no longer read from other rows' deleted fields as one that never was" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:keeper, :title]))
    filled = &[backfill: %Value{term: {:name, &1}}, optional: true]

    last = [
      visit_member(Visit, :title, :string, filled.([:draft])),
      %{op: :delete_attribute, entity_type: Visit, name: :draft},
      %{op: :delete_attribute, entity_type: Stop, name: :code}
    ]

    stand_logged(
      Enum.concat(base, [visit_member(Stop, :code, :string, optional: true)]),
      Enum.concat(
        [
          %{
            op: :update_attribute,
            entity_type: Visit,
            name: :city,
            changes: [server_only: true]
          },
          visit_member(Visit, :draft, :string, filled.([:city])),
          visit_member(Stop, :city, :string, filled.([:area, :code]))
        ],
        last
      )
    )

    middle_digest = split_last_file(length(last))

    [long, short] = for label <- ["A", "B"], do: create_stop(%{label: label})
    log_removal(Stop, long.id, %{"code" => "Longer than eight"})
    log_removal(Stop, short.id, %{"code" => "Oslo"})

    visit = create_visit(%{title: "Bergen"})
    set_revisions(Visit, visit.id, %{"title" => stamp_ago(60)})

    insert_oplog_row(%{
      authority: "rules",
      data_model_id: ModelHistory.model_id(middle_digest),
      entity_id: visit.id,
      entity_type: Visit,
      new_data: %{"draft" => "Bergen"},
      op: "update",
      server_written_at: minutes_ago(12),
      written_at: minutes_ago(12)
    })

    {:ok, steps} = History.steps_since(@old_client_digest)
    points = fn -> History.points_since(@old_client_digest) end

    translate = fn area, opts ->
      new_data = %{"area_id" => area.id}

      writes = [
        visit_update(visit, %{"city" => "Moss"}, stamp: stamp_ago(29)),
        typed_write("create", Stop, Entity.generate_id(), new_data, stamp: stamp_ago(29))
      ]

      {:ok, %{"writes" => translated}, info} =
        writes
        |> envelope()
        |> Translation.translate(
          steps,
          nil,
          nil,
          fn -> [] end,
          points,
          opts
        )

      titles = for %{"op" => "update"} = write <- translated, do: write["new_data"]
      {titles, info.superseded, info.logs_elsewhere?}
    end

    assert {[], %{"0" => ["city"]}, true} = left_out = translate.(short, isolates?: false)

    assert {[%{"title" => "Moss"}], %{}, false} =
             answer = translate.(long, logs_elsewhere?: false)

    assert translate.(long, isolates?: false) == answer
    assert translate.(long, []) == left_out
  end

  # The values of the given field the given writes are rewritten with, nil for a write without one, and what the
  # rewriting says of the ways they went.
  defp translate_by_ways(writes, opts, field \\ "title") do
    {:ok, %{"writes" => translated}, info} = translate_whole(writes, opts)

    {Enum.map(translated, & &1["new_data"][field]), info.ways, info.next_ways}
  end

  defp translate_whole(writes, opts, unchanged \\ nil) do
    {:ok, steps} = History.steps_since(@old_client_digest)
    points = fn -> History.points_since(@old_client_digest) end

    writes
    |> envelope()
    |> Translation.translate(steps, nil, unchanged, fn -> [] end, points, opts)
  end

  # Two creates of a visit, each with a title the oplog has for it.
  defp logged_visit_creates do
    for code <- ["N1", "S2"] do
      stop = create_stop(%{label: code})
      log_removal(Stop, stop.id, %{"code" => code})

      visit_create(Entity.generate_id(), stop)
    end
  end

  test "rewrites a write of an old batch from the way it's given, and the others as they were" do
    stand_logged_stop_title()
    writes = logged_visit_creates()

    assert translate_by_ways(writes, []) ==
             {["N1", "S2"], %{}, %{"0" => "settling", "1" => "settling"}}

    assert translate_by_ways(writes, ways: %{"1" => "settling"}) ==
             {["N1", "S2"], %{"1" => "settling"}, %{"0" => "settling", "1" => "log"}}

    assert translate_by_ways(writes, ways: %{"1" => "log"}) ==
             {["N1", nil], %{"1" => "log"}, %{"0" => "settling"}}
  end

  test "rewrites a write of an old batch the first way that goes without as much as the given one" do
    stand_logged_stop_title()
    writes = logged_visit_creates()

    for name <- ["other_rows", "other_rows_and_settling"] do
      assert translate_by_ways(writes, ways: %{"0" => name}) ==
               {[nil, "S2"], %{"0" => "log"}, %{"1" => "settling"}}
    end
  end

  test "rewrites a write of an old batch further down than the way it's given when it can't do with that" do
    stand_logged(
      Enum.concat(visit_base(), [visit_member(Stop, :code, :string, optional: true)]),
      [
        visit_member(Stop, :city, :string,
          backfill: %Value{term: {:name, [:area, :code]}},
          optional: true
        ),
        %{op: :delete_attribute, entity_type: Stop, name: :code}
      ]
    )

    writes =
      for code <- ["Longer than eight", "Oslo"] do
        area = create_stop(%{label: "Area"})
        log_removal(Stop, area.id, %{"code" => code})
        new_data = %{"area_id" => area.id}

        typed_write("create", Stop, Entity.generate_id(), new_data, stamp: stamp_ago(29))
      end

    assert translate_by_ways(writes, [ways: %{"0" => "settling"}], "city") ==
             {[nil, "Oslo"], %{"0" => "log"}, %{"1" => "settling"}}
  end

  test "ignores a way of an old batch's write no way is called, or given to no write" do
    stand_logged_stop_title()
    writes = logged_visit_creates()

    assert translate_by_ways(writes, ways: %{"0" => "nope", "2" => "log", "x" => "log"}) ==
             translate_by_ways(writes, [])
  end

  test "ignores the ways given for an old batch rewritten as a whole" do
    stand_logged_stop_title()

    assert translate_by_ways(logged_visit_creates(), isolates?: false, ways: %{"1" => "log"}) ==
             {["N1", "S2"], nil, %{}}
  end

  test "offers a write of an old batch the way without the oplog when an update sets a deleted field" do
    stand_logged_stop_title()

    writes = [
      stop_update(create_stop(%{label: "West"}), %{"code" => "W3"}) | logged_visit_creates()
    ]

    capture_log(fn ->
      for {name, title, next} <- [
            {"settling", "S2", %{"2" => "other_rows"}},
            {"other_rows", nil, %{"2" => "other_rows_and_settling"}},
            {"other_rows_and_settling", nil, %{"2" => "log"}},
            {"log", nil, %{}}
          ] do
        assert {titles, %{"2" => ^name} = ways, next_ways} =
                 translate_by_ways(writes, ways: %{"2" => name})

        assert map_size(ways) == 1
        assert Enum.take(titles, -2) == ["N1", title]
        assert next_ways == Map.merge(%{"0" => "settling", "1" => "settling"}, next)
      end
    end)
  end

  test "rewrites a write of an old batch no longer read from other rows' deleted fields the way it's given" do
    stand_logged_stop_title()

    writes = [
      stop_update(create_stop(%{label: "West"}), %{"code" => "W3"}) | logged_visit_creates()
    ]

    capture_log(fn ->
      for {name, ways} <- [
            {"settling", %{"2" => "other_rows_and_settling"}},
            {"other_rows", %{}}
          ] do
        assert {_titles, ^ways, next_ways} =
                 translate_by_ways(writes, logs_elsewhere?: false, ways: %{"2" => name})

        next = Map.new(ways, fn {place, _way} -> {place, "log"} end)
        rest = Map.new(["0", "1", "2"], &{&1, "other_rows_and_settling"})
        assert next_ways == Map.merge(rest, next)
      end
    end)
  end

  test "offers a write of an old batch the way without copies only when it has a value from the oplog" do
    copied = %Value{term: {:name, [:stop, :city]}}
    stand_chained_city([visit_member(Visit, :title, :string, backfill: copied, optional: true)])
    writes = chained_creates()

    for {ways, values, next_ways} <- [
          {%{"1" => "log"}, ["N1", nil], %{"0" => "settling", "1" => "copies"}},
          {%{"1" => "copies"}, ["N1", nil], %{"0" => "settling"}},
          {%{"0" => "log", "1" => "log"}, [nil, nil], %{}}
        ] do
      assert translate_by_ways(writes, [ways: ways], "city") == {values, ways, next_ways}
    end

    assert {[nil, "N1"], _ways, _next_ways} = translate_by_ways(writes, ways: %{"1" => "log"})
    assert {[nil, nil], _ways, _next_ways} = translate_by_ways(writes, ways: %{"1" => "copies"})
  end

  test "offers a write of an old batch the way without copies when an update sets a deleted field" do
    stand_copied_merge()

    stop = create_full_stop()
    writes = [stop_update(stop, %{"first" => "Bo"}), visit_create(Entity.generate_id(), stop)]

    capture_log(fn ->
      for opts <- [[], [logs_elsewhere?: false]] do
        given = &translate_by_ways(writes, Keyword.put(opts, :ways, %{"1" => &1}))

        assert {[nil, "Bo Lee"], %{"1" => "other_rows_and_settling"}, %{"1" => "copies"}} =
                 given.("other_rows_and_settling")

        assert {[nil, nil], %{"1" => "copies"}, %{"1" => "log"}} = given.("copies")
      end
    end)
  end

  # A stop's label, sent empty, is made from the code of its area, and its city from the label of the stop it's near.
  test "goes no further than without copies in a write of an old batch left without a value it can land without" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :title]))
    optional = &visit_member(&1, &2, &3, optional: true)
    copied = %Value{term: {:name, [:near, :label]}}

    stand_logged(
      Enum.concat(base, [optional.(Stop, :code, :string), optional.(Stop, :near, Stop)]),
      :update_attribute
      |> fill_missing(Stop, :label, [:area, :code])
      |> Enum.concat([
        visit_member(Stop, :city, :string, backfill: copied, optional: true),
        %{op: :delete_attribute, entity_type: Stop, name: :code},
        %{op: :delete_relationship, entity_type: Stop, name: :near}
      ])
    )

    area = create_removed_stop(%{"code" => "Longer than eight"})
    near = Entity.generate_id()
    new_data = %{"area_id" => area.id, "label" => nil}
    create = &typed_write("create", Stop, &1, &2, stamp: stamp_ago(29))

    writes = [
      create.(near, new_data),
      create.(Entity.generate_id(), Map.put(new_data, "near_id", near)),
      stop_update(create_stop(%{label: "West"}), %{"code" => "W3"})
    ]

    capture_log(fn ->
      assert {["Longer than eight", nil | _rest], %{"1" => "copies"}, _next_ways} =
               translate_by_ways(writes, [], "label")

      assert {[nil, nil | _rest], %{"1" => "copies"}, _next_ways} =
               translate_by_ways(writes, [], "city")
    end)
  end

  # The second stop's city, sent empty, is made from the edit its code lost to, which is too long, and its `open`,
  # sent empty too, from the hint of the first one, which has that from the oplog. It needs `open`, and only going
  # without the oplog but with that copy gives it one, and leaves the city out, as its code lost.
  test "goes further than without copies in a write of an old batch left without a value it needs" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:keeper, :open, :title]))
    optional = &visit_member(&1, &2, &3, optional: true)
    hint = %Value{term: {:name, [:area, :was_open]}}

    stand_logged(
      Enum.concat(base, [
        optional.(Stop, :city, :string),
        optional.(Stop, :code, :string),
        optional.(Stop, :open, :boolean),
        optional.(Stop, :was_open, :boolean)
      ]),
      Enum.concat([
        fill_missing(:update_attribute, Stop, :city, [:code]),
        [
          visit_member(Stop, :hint, :boolean, backfill: hint, optional: true),
          %{
            op: :update_attribute,
            entity_type: Stop,
            line: 1,
            name: :open,
            changes: [optional: false, backfill: %Value{term: {:name, [:area, :hint]}}]
          }
        ],
        for name <- [:code, :was_open, :hint] do
          %{op: :delete_attribute, entity_type: Stop, name: name}
        end
      ])
    )

    area = create_removed_stop(%{"was_open" => false})
    first = Entity.generate_id()
    second = create_removed_stop(%{"code" => "Longer than eight"})

    set_revisions(Stop, second.id, Map.new(["area_id", "city", "open"], &{&1, stamp_ago(60)}))
    log_old_edit(Stop, second.id, 20, %{"code" => "Longer than eight"})

    writes = [
      typed_write("create", Stop, first, %{"area_id" => area.id, "open" => true},
        stamp: stamp_ago(31)
      ),
      stop_update(second, %{"area_id" => first, "city" => nil, "code" => "N1", "open" => nil})
    ]

    capture_log(fn ->
      assert {[true, false], %{"1" => "log"}, _next_ways} = translate_by_ways(writes, [], "open")
      assert {[nil, nil], %{"1" => "log"}, _next_ways} = translate_by_ways(writes, [], "city")

      # One given the way without copies keeps it, though the batch is refused so.
      assert {[true, nil], %{"1" => "copies"}, _next_ways} =
               translate_by_ways(writes, [ways: %{"1" => "copies"}], "open")
    end)

    land_twice(writes)

    assert %{city: nil, open: false} = EntityOperations.get(Stop, second.id)
  end

  # The visit's `open` is made nil at first, and the op that makes it required fills it.
  # The oplog is behind the nil, which the visit copies from its stop, so the visit goes down the ways for it.
  test "keeps a copied value in a write of an old batch whose nil a later step fills" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :open, :title]))
    optional = &visit_member(&1, &2, &3, optional: true)
    filled = &visit_member(&1, &2, &3, backfill: %Value{term: &4}, optional: true)

    stand_logged(
      Enum.concat(base, [
        optional.(Stop, :code, :string),
        optional.(Stop, :was_open, :boolean),
        visit_member(Stop, :open, :boolean, default: true),
        optional.(Visit, :stop, Stop)
      ]),
      [
        filled.(Stop, :city, :string, {:name, [:area, :code]}),
        filled.(Stop, :shut, :boolean, {:name, [:area, :was_open]}),
        filled.(Visit, :title, :string, {:name, [:stop, :city]}),
        filled.(Visit, :open, :boolean, {:name, [:stop, :shut]}),
        %{
          op: :update_attribute,
          entity_type: Visit,
          line: 1,
          name: :open,
          changes: [optional: false, backfill: true]
        },
        %{op: :delete_attribute, entity_type: Stop, name: :code},
        %{op: :delete_attribute, entity_type: Stop, name: :shut},
        %{op: :delete_attribute, entity_type: Stop, name: :was_open}
      ]
    )

    area = create_removed_stop(%{"code" => "N1", "was_open" => nil})
    stop = Entity.generate_id()
    writes = [area_create(stop, area), visit_create(Entity.generate_id(), %{id: stop})]

    capture_log(fn ->
      assert {[_open, true], %{"1" => "log"}, _next_ways} = translate_by_ways(writes, [], "open")
      assert {[nil, "N1"], %{"1" => "log"}, _next_ways} = translate_by_ways(writes, [], "title")
    end)
  end

  # The slug is made nil at first, from the label its stop doesn't have, and the op that makes it required fills it.
  test "keeps a deleted value of another row in an old create whose nil a later step fills" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :title]))
    optional = &visit_member(&1, &2, &3, optional: true)
    filled = &visit_member(Module19, &1, :string, backfill: %Value{term: &2}, optional: true)

    stand_logged(
      Enum.concat(base, [
        optional.(Stop, :code, :string),
        %{op: :create_entity_type, entity_type: Module19},
        optional.(Module19, :spot, Stop)
      ]),
      [
        filled.(:code, {:name, [:spot, :code]}),
        filled.(:slug, {:name, [:spot, :label]}),
        %{
          op: :update_attribute,
          entity_type: Module19,
          line: 1,
          name: :slug,
          changes: [optional: false, backfill: "none"]
        },
        %{op: :delete_attribute, entity_type: Stop, name: :code},
        %{op: :delete_relationship, entity_type: Module19, name: :spot}
      ]
    )

    stop = create_removed_stop(%{"code" => "N1"})
    id = Entity.generate_id()

    batch =
      land_twice([
        typed_write("create", Module19, id, %{"spot_id" => stop.id}, stamp: stamp_ago(29))
      ])

    assert %{code: "N1", slug: "none"} = EntityOperations.get(Module19, id)
    assert recorded_ways(batch) == %{}
  end

  # The visit's `open` is made nil at first, and the op that makes it required fills it.
  test "leaves out an old update's value a newer edit had replaced beside a nil a later step fills" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:keeper, :title] or &1 == visit_open()))
    filled = &visit_member(Visit, &1, &2, backfill: %Value{term: &3}, optional: true)

    stand_logged(
      Enum.concat(base, [visit_member(Visit, :was_open, :boolean, optional: true)]),
      [
        filled.(:title, :string, {:name, [:city]}),
        filled.(:open, :boolean, {:name, [:was_open]}),
        %{
          op: :update_attribute,
          entity_type: Visit,
          line: 1,
          name: :open,
          changes: [optional: false, backfill: true]
        },
        %{op: :delete_attribute, entity_type: Visit, name: :city},
        %{op: :delete_attribute, entity_type: Visit, name: :was_open}
      ]
    )

    visit = create_visit(%{title: "Newer"})
    set_revisions(Visit, visit.id, Map.new(["open", "title"], &{&1, stamp_ago(60)}))
    log_old_edit(Visit, visit.id, 20, %{"city" => "Newer"})
    new_data = %{"city" => "Older", "was_open" => nil}

    batch = land_twice([typed_write("update", Visit, visit.id, new_data, stamp: stamp_ago(30))])

    assert %{open: true, title: "Newer"} = stored_visit(visit)
    assert recorded_ways(batch) == %{}
  end

  defp visit_open, do: visit_member(Visit, :open, :boolean, default: true)

  # A visit's title is made from its city, which the file then deletes, with the given ops in between.
  defp stand_city_title(added, ops, opts \\ []) do
    left_out = Enum.map([Visit | Keyword.get(opts, :openless, [])], &{&1, :open})
    title = %Value{term: {:name, [:city]}}

    base =
      Enum.reject(
        visit_base(),
        &(&1[:name] in [:keeper, :title] or {&1[:entity_type], &1[:name]} in left_out)
      )

    stand_logged(
      Enum.concat(base, added),
      Enum.concat([
        [visit_member(Visit, :title, :string, backfill: title, optional: true)],
        ops,
        [%{op: :delete_attribute, entity_type: Visit, name: :city}]
      ])
    )
  end

  # A visit whose city was edited after the edits an old batch sends.
  defp create_newer_visit do
    visit = create_visit(%{title: "Newer"})
    set_revisions(Visit, visit.id, Map.new(["open", "stop_id", "title"], &{&1, stamp_ago(60)}))
    log_old_edit(Visit, visit.id, 20, %{"city" => "Newer"})

    visit
  end

  defp older_city(visit, new_data) do
    typed_write("update", Visit, visit.id, Map.put(new_data, "city", "Older"),
      stamp: stamp_ago(28)
    )
  end

  defp change_attribute(entity_type, name, changes),
    do: %{
      op: :update_attribute,
      entity_type: entity_type,
      line: 1,
      name: name,
      changes: changes
    }

  # The visit's `open` is copied from the stop the batch creates, which has a nil from the oplog.
  test "leaves out an old update's value a newer edit had replaced beside a nil copied from another write" do
    optional = &visit_member(&1, &2, &3, optional: true)
    filled = &visit_member(&1, &2, :boolean, backfill: %Value{term: {:name, &3}}, optional: true)

    stand_city_title(
      [optional.(Stop, :was_open, :boolean), optional.(Visit, :spot, Stop)],
      [
        filled.(Stop, :shut, [:area, :was_open]),
        filled.(Visit, :open, [:spot, :shut]),
        change_attribute(Visit, :open, optional: false, backfill: true),
        %{op: :delete_attribute, entity_type: Stop, name: :shut},
        %{op: :delete_attribute, entity_type: Stop, name: :was_open},
        %{op: :delete_relationship, entity_type: Visit, name: :spot}
      ]
    )

    visit = create_newer_visit()
    area = create_removed_stop(%{"was_open" => nil})
    stop = Entity.generate_id()

    land_twice([area_create(stop, area), older_city(visit, %{"spot_id" => stop})])

    assert %{open: true, title: "Newer"} = stored_visit(visit)
  end

  # The nil is to be filled from a stop that's nowhere, which the oplog doesn't change.
  test "leaves out an old update's value a newer edit had replaced beside a nil that can't be filled" do
    from_stop = [optional: false, backfill: %Value{term: {:name, [:stop, :open]}}]
    no_stop = %{op: :delete_relationship, entity_type: Visit, name: :stop}

    filled_later = [
      change_attribute(Visit, :open, from_stop),
      change_attribute(Visit, :open, optional: true),
      change_attribute(Visit, :open, optional: false, backfill: true),
      no_stop
    ]

    deleted_later = [
      visit_member(Visit, :open, :boolean, backfill: true),
      change_attribute(Visit, :was_open, from_stop),
      %{op: :delete_attribute, entity_type: Visit, name: :was_open},
      no_stop
    ]

    for {name, ops} <- [open: filled_later, was_open: deleted_later] do
      stand_city_title(
        [
          visit_member(Visit, name, :boolean, optional: true),
          visit_member(Visit, :stop, Stop, optional: true)
        ],
        ops
      )

      visit = create_newer_visit()

      land_twice([older_city(visit, %{"#{name}" => nil, "stop_id" => Entity.generate_id()})])

      assert %{open: true, title: "Newer"} = stored_visit(visit)
    end
  end

  test "leaves out an old update's value a newer edit had replaced beside a made row's nil a later step fills" do
    made = {:create, [label: {:name, [:tag]}, open: {:name, [:was_open]}]}

    stand_city_title(
      [
        visit_member(Visit, :tag, :string, optional: true),
        visit_member(Visit, :was_open, :boolean, optional: true)
      ],
      [
        visit_member(Stop, :open, :boolean, optional: true),
        visit_member(Visit, :open, :boolean, backfill: true),
        visit_member(Visit, :stop, Stop, backfill: %Value{term: made}, optional: true),
        change_attribute(Stop, :open, optional: false, backfill: true),
        visit_delete(:delete_attribute, Visit, :was_open, [:stop, :open]),
        visit_delete(:delete_attribute, Visit, :tag, [:stop, :label])
      ],
      openless: [Stop]
    )

    visit = create_newer_visit()

    land_twice([older_city(visit, %{"tag" => "Moss", "was_open" => nil})])

    assert %{stop_id: stop_id, title: "Newer"} = stored_visit(visit)
    assert %{label: "Moss", open: true} = EntityOperations.get(Stop, stop_id)
  end

  test "makes a row for an old update without the value a newer edit had replaced, without the oplog too" do
    base =
      Enum.reject(visit_base(), &(&1[:name] in [:area, :keeper, :title] or &1 == visit_open()))

    made = {:create, [label: {:name, [:city]}, open: {:value, true}]}

    for {edited?, label, superseded} <- [{true, nil, %{"0" => ["city"]}}, {false, "Older", %{}}] do
      stand_logged(base, [
        visit_member(Visit, :stop, Stop, backfill: %Value{term: made}, optional: true),
        visit_delete(:delete_attribute, Visit, :city, [:stop, :label])
      ])

      visit = create_visit(%{title: "Newer"})
      set_revisions(Visit, visit.id, %{"stop_id" => stamp_ago(60)})
      if edited?, do: log_old_edit(Visit, visit.id, 20, %{"city" => "Newer"})

      for opts <- [[], [ways: %{"0" => "log"}]] do
        capture_log(fn ->
          {:ok, %{"writes" => writes}, info} = translate_whole([older_city(visit, %{})], opts)

          assert [%{"label" => ^label, "open" => true}] =
                   for(%{"op" => "create", "new_data" => new_data} <- writes, do: new_data)

          assert info.superseded == superseded
        end)
      end
    end
  end

  # The title is made from the city, and lives in the visit's stop now.
  test "moves no old update's value a newer edit had replaced to another row, without the oplog too" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:keeper, :title]))
    made = {:create, [label: {:name, [:title]}, open: {:value, true}]}

    for {edited?, moved, superseded} <- [
          {true, [], %{"0" => ["city"]}},
          {false, [%{"label" => "Older"}], %{}}
        ] do
      stand_logged(base, [
        visit_member(Visit, :title, :string,
          backfill: %Value{term: {:name, [:city]}},
          optional: true
        ),
        visit_member(Visit, :stop, Stop, backfill: %Value{term: made}, optional: true),
        visit_delete(:delete_attribute, Visit, :title, [:stop, :label]),
        %{op: :delete_attribute, entity_type: Visit, name: :city}
      ])

      visit = create_visit(%{stop_id: create_stop(%{label: "North"}).id})
      if edited?, do: log_old_edit(Visit, visit.id, 20, %{"city" => "Newer"})

      for way <- ["other_rows", "log"] do
        {:ok, %{"writes" => writes}, info} =
          translate_whole([older_city(visit, %{})], ways: %{"0" => way})

        assert Enum.map(writes, & &1["new_data"]) == moved
        assert info.superseded == superseded
      end
    end
  end

  test "adds no link for an old update's reference a newer edit had replaced, widened since, without the oplog too" do
    for {edited?, count} <- [{true, 0}, {false, 1}], way <- ["other_rows", "log"] do
      stand_logged([visit_member(Task, :tag, Label, optional: true)], [
        visit_member(Task, :marks, Label,
          backfill: %Value{term: {:name, [:tag]}},
          optional: true
        ),
        %{op: :delete_relationship, entity_type: Task, name: :tag},
        %{
          op: :update_relationship,
          entity_type: Task,
          name: :marks,
          changes: [type: [Label]]
        }
      ])

      task =
        %{}
        |> Task.new()
        |> DB.create!()

      if edited?, do: log_old_edit(Task, task.id, 20, %{"tag_id" => Entity.generate_id()})

      write =
        typed_write("update", Task, task.id, %{"tag_id" => Entity.generate_id()},
          stamp: stamp_ago(28)
        )

      {:ok, %{"writes" => writes}, info} = translate_whole([write], ways: %{"0" => way})

      assert length(writes) == count
      assert info.superseded == if(edited?, do: %{"0" => ["tag_id"]}, else: %{})
    end
  end

  # Without the oplog a visit can be made a title of its own newer city and the stop's older code, but the way
  # before leaves it out.
  test "leaves out an old update's value made of another row's a newer edit had replaced, without the oplog too" do
    title = {:concat, [name: [:city], value: " ", name: [:stop, :code]]}
    base = Enum.reject(visit_base(), &(&1[:name] in [:keeper, :title]))

    for {edited?, kept} <- [{true, nil}, {false, "Mine OLD"}] do
      stand_logged(
        Enum.concat(base, [
          visit_member(Stop, :code, :string, optional: true),
          visit_member(Visit, :stop, Stop, optional: true)
        ]),
        [
          visit_member(Visit, :title, :string, backfill: %Value{term: title}, optional: true),
          %{op: :delete_attribute, entity_type: Visit, name: :city},
          %{op: :delete_attribute, entity_type: Stop, name: :code}
        ]
      )

      stop = create_stop(%{label: "North"})
      visit = create_migrated_visit(%{title: "Oslo S2", stop_id: stop.id})
      if edited?, do: log_old_edit(Stop, stop.id, 20, %{"code" => "S2"})

      created_id = Entity.generate_id()
      created = %{"city" => "New", "stop_id" => stop.id}

      writes = [
        stop_update(stop, %{"code" => "OLD"}),
        visit_update(visit, %{"city" => "Mine"}, stamp: stamp_ago(29)),
        typed_write("create", Visit, created_id, created, stamp: stamp_ago(28))
      ]

      capture_log(fn ->
        for way <- ["other_rows", "log"] do
          {:ok, %{"writes" => translated}, _info} =
            translate_whole(writes, ways: Map.new(0..2, &{"#{&1}", way}))

          titles =
            for %{"entity_id" => id, "new_data" => %{"title" => title}} <- translated,
                into: %{},
                do: {id, title}

          assert titles[visit.id] == kept
          assert titles[created_id] == "New OLD"
        end
      end)
    end
  end

  # The first city was typed before the visit's stop was last cleared, so the stop is made of the second one.
  test "makes a row for an old update beside an earlier one that set a reference widened since" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:keeper, :title]))
    made = {:create, [label: {:name, [:city]}]}
    widen = %{op: :update_relationship, entity_type: Visit, name: :spot, changes: [type: [Stop]]}

    for {ops, op} <- [{[], "update"}, {[widen], "add_relationship"}],
        way <- ["other_rows", "log"] do
      stand_logged(
        Enum.concat(base, [visit_member(Visit, :spot, Stop, optional: true)]),
        Enum.concat(ops, [
          visit_member(Visit, :stop, Stop, backfill: %Value{term: made}, optional: true),
          visit_delete(:delete_attribute, Visit, :city, [:stop, :label])
        ])
      )

      spot_id = create_stop(%{label: "Spot"}).id
      visit = create_visit(%{title: "Oslo"})
      set_revisions(Visit, visit.id, %{"stop_id" => stamp_ago(25)})

      writes = [
        visit_update(visit, %{"city" => "Moss", "spot_id" => spot_id}, stamp: stamp_ago(30)),
        visit_update(visit, %{"city" => "Mine"}, stamp: stamp_ago(20))
      ]

      # The running visit has no spot to compare the one sent with.
      {:ok, %{"writes" => [spot, stop, pointed]}, info} =
        translate_whole(writes, [ways: %{"0" => way, "1" => way}], %{})

      assert spot["op"] == op
      assert (spot["target_id"] || spot["new_data"]["spot_id"]) == spot_id

      assert %{"op" => "create", "entity_id" => stop_id, "new_data" => %{"label" => "Mine"}} =
               stop

      assert %{"op" => "update", "new_data" => %{"stop_id" => ^stop_id}} = pointed
      assert info.untranslated_values == %{"0" => %{"city" => "Moss"}}
    end
  end

  # What the given writes become on the way before the one without the oplog, and on that one, each with the
  # fields told as replaced.
  defp translate_last_ways(writes) do
    for way <- ["other_rows", "log"] do
      ways = Map.new(0..(length(writes) - 1), &{"#{&1}", way})
      {:ok, %{"writes" => translated}, info} = translate_whole(writes, ways: ways)

      values =
        for %{"new_data" => new_data} = write <- translated,
            do: {write["op"], Map.delete(new_data, "stop_id")}

      {values, info.superseded}
    end
  end

  # The title is made from a hint, which is made from the city. A newer edit had replaced the first city sent, but
  # not the second one.
  test "keeps an old update's value beside an earlier one a newer edit had replaced, without the oplog too" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:keeper, :title]))
    from = &%Value{term: {:name, [&1]}}

    stand_logged(base, [
      visit_member(Visit, :hint, :string, backfill: from.(:city), optional: true),
      visit_member(Visit, :title, :string, backfill: from.(:hint), optional: true),
      %{op: :delete_attribute, entity_type: Visit, name: :hint},
      %{op: :delete_attribute, entity_type: Visit, name: :city}
    ])

    visit = create_visit(%{title: "Newer"})
    log_old_edit(Visit, visit.id, 20, %{"city" => "Newer"})

    writes = [
      older_city(visit, %{}),
      visit_update(visit, %{"city" => "Mine"}, stamp: stamp_ago(12))
    ]

    capture_log(fn ->
      assert translate_last_ways(writes) ==
               List.duplicate({[{"update", %{"title" => "Mine"}}], %{"0" => ["city"]}}, 2)
    end)
  end

  # The hint of the stop is made from its code, and the visit's title from that. Only the create gets the title, where
  # the stop has the hint, whichever way the visit's update goes.
  test "leaves out an old update's value made of one held back in another row without the oplog" do
    title = {:concat, [name: [:city], value: " ", name: [:stop, :hint]]}
    base = Enum.reject(visit_base(), &(&1[:name] in [:keeper, :title]))
    filled = &visit_member(&1, &2, :string, backfill: %Value{term: &3}, optional: true)

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :code, :string, optional: true),
        visit_member(Visit, :stop, Stop, optional: true)
      ]),
      [
        filled.(Stop, :hint, {:name, [:code]}),
        filled.(Visit, :title, title),
        %{op: :delete_attribute, entity_type: Visit, name: :city},
        %{op: :delete_attribute, entity_type: Stop, name: :hint},
        %{op: :delete_attribute, entity_type: Stop, name: :code}
      ]
    )

    stop = create_stop(%{label: "North"})
    visit = create_migrated_visit(%{title: "Oslo S2", stop_id: stop.id})
    log_old_edit(Stop, stop.id, 20, %{"code" => "S2"})

    created = %{"city" => "New", "stop_id" => stop.id}

    writes = [
      stop_update(stop, %{"code" => "OLD"}),
      visit_update(visit, %{"city" => "Mine"}, stamp: stamp_ago(29)),
      typed_write("create", Visit, Entity.generate_id(), created, stamp: stamp_ago(28))
    ]

    capture_log(fn ->
      for way <- ["other_rows", "log"] do
        ways = %{"0" => "log", "1" => way, "2" => "log"}
        {:ok, %{"writes" => translated}, info} = translate_whole(writes, ways: ways)

        assert [%{"op" => "create", "new_data" => %{"title" => "New OLD"}}] = translated
        assert info.superseded == %{"0" => ["code"]}
        assert info.untranslated_values["1"] == %{"city" => "Mine"}
      end
    end)
  end

  # The hint is made from the memo, which the tab sent back unchanged, and the stop's city, which is made from its code.
  # The title is made from the hint and the visit's own city.
  test "leaves out an old update's value made of an unchanged one held back without the oplog" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:keeper, :title]))
    filled = &visit_member(&1, &2, :string, backfill: %Value{term: &3}, optional: true)

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :code, :string, optional: true),
        visit_member(Visit, :memo, :string, optional: true),
        visit_member(Visit, :stop, Stop, optional: true)
      ]),
      [
        filled.(Stop, :city, {:name, [:code]}),
        filled.(Visit, :hint, {:concat, [name: [:memo], value: "+", name: [:stop, :city]]}),
        %{op: :rename_attribute, entity_type: Visit, from: :hint, to: :note},
        filled.(Visit, :title, {:concat, [name: [:note], value: "/", name: [:city]]}),
        %{op: :delete_attribute, entity_type: Visit, name: :note},
        visit_delete(:delete_attribute, Visit, :memo, [:title]),
        %{op: :delete_attribute, entity_type: Visit, name: :city},
        %{op: :delete_attribute, entity_type: Stop, name: :code}
      ]
    )

    stop = create_stop(%{city: "Stored"})
    set_revisions(Stop, stop.id, %{"city" => stamp_ago(60)})
    visit = create_migrated_visit(%{title: "Same", stop_id: stop.id})
    log_old_edit(Stop, stop.id, 20, %{"code" => "S2"})

    writes = [
      stop_update(stop, %{"code" => "OLD"}),
      visit_update(visit, %{"city" => "Mine", "memo" => "Same"}, stamp: stamp_ago(29))
    ]

    capture_log(fn ->
      for {way, titles, untranslated_values} <- [
            {"other_rows", ["Same+Stored/Mine"], %{}},
            {"log", [], %{"1" => %{"city" => "Mine"}}}
          ] do
        {:ok, %{"writes" => translated}, info} =
          translate_whole(writes, [ways: %{"0" => way, "1" => way}], %{"1" => ["memo"]})

        assert Enum.map(translated, & &1["new_data"]["title"]) == titles
        assert info.superseded == %{"0" => ["code"]}
        assert info.untranslated_values == untranslated_values
      end
    end)
  end

  # The city sent for the stop loses to a newer one stored, which the visit's title is made of.
  test "keeps an old update's value made of a stored one that one held back loses to" do
    title = {:concat, [name: [:city], value: " ", name: [:stop, :city]]}
    base = Enum.reject(visit_base(), &(&1[:name] in [:keeper, :title]))
    filled = &visit_member(&1, &2, :string, backfill: %Value{term: &3}, optional: true)

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :code, :string, optional: true),
        visit_member(Visit, :stop, Stop, optional: true)
      ]),
      [
        filled.(Stop, :city, {:name, [:code]}),
        filled.(Visit, :title, title),
        %{op: :delete_attribute, entity_type: Visit, name: :city},
        %{op: :delete_attribute, entity_type: Stop, name: :code}
      ]
    )

    stop = create_stop(%{city: "Stored"})
    set_revisions(Stop, stop.id, %{"city" => stamp_ago(5)})
    visit = create_migrated_visit(%{title: "Oslo S2", stop_id: stop.id})
    log_old_edit(Stop, stop.id, 20, %{"code" => "S2"})

    writes = [
      stop_update(stop, %{"code" => "OLD"}),
      visit_update(visit, %{"city" => "Mine"}, stamp: stamp_ago(29))
    ]

    capture_log(fn ->
      for ways <- [%{"0" => "log"}, %{"0" => "log", "1" => "log"}] do
        {:ok, %{"writes" => translated}, info} = translate_whole(writes, ways: ways)

        assert [%{"op" => "update", "new_data" => %{"title" => "Mine Stored"}}] = translated
        assert info.superseded == %{"0" => ["code"]}
        assert info.untranslated_values == %{}
      end
    end)
  end

  test "makes an old update's row without the oplog as with it when a newer edit had replaced a value it's given" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:area, :keeper, :title]))
    kind = visit_member(Stop, :kind, :string, default: "any")
    filled_later = change_attribute(Stop, :label, optional: false, backfill: "Filled")
    computed = %Value{term: {:coalesce, [name: [:label], value: "Filled"]}}
    computed_later = change_attribute(Stop, :label, optional: false, backfill: computed)
    linked = {"update", %{}}

    for {field, added, ops, given, second, made} <- [
          # A required one takes its default.
          {:kind, [kind], [], [open: {:value, true}], [],
           [{"create", %{"open" => true}}, linked]},
          # A later step fills one left empty.
          {:label, [], [filled_later], [open: {:value, true}], [],
           [{"create", %{"label" => "Filled", "open" => true}}, linked]},
          # So does one that reads the field it fills.
          {:label, [], [computed_later], [open: {:value, true}], [],
           [{"create", %{"label" => "Filled", "open" => true}}, linked]},
          # No row is made for nothing else.
          {:label, [], [], [], [], []},
          # A newer value of the batch goes to the row.
          {:label, [], [], [open: {:value, true}], ["Mine"],
           [
             {"create", %{"label" => nil, "open" => true}},
             linked,
             {"update", %{"label" => "Mine"}}
           ]}
        ] do
      term = {:create, [{field, {:name, [:city]}} | given]}

      stand_logged(
        Enum.concat(base, added),
        Enum.concat([
          [visit_member(Visit, :stop, Stop, backfill: %Value{term: term}, optional: true)],
          ops,
          [visit_delete(:delete_attribute, Visit, :city, [:stop, field])]
        ])
      )

      visit = create_visit(%{title: "Newer"})
      set_revisions(Visit, visit.id, %{"stop_id" => stamp_ago(60)})
      log_old_edit(Visit, visit.id, 20, %{"city" => "Newer"})

      newer = for city <- second, do: visit_update(visit, %{"city" => city}, stamp: stamp_ago(12))

      capture_log(fn ->
        assert [{^made, superseded}, {^made, superseded}] =
                 translate_last_ways([older_city(visit, %{}) | newer])
      end)
    end
  end

  # The nil is to be filled from a stop that's nowhere, and nothing fills it later.
  test "refuses an old update for a required nil that can't be filled beside a value a newer edit had replaced" do
    stand_city_title(
      [
        visit_member(Visit, :open, :boolean, optional: true),
        visit_member(Visit, :stop, Stop, optional: true)
      ],
      [
        change_attribute(Visit, :open,
          optional: false,
          backfill: %Value{term: {:name, [:stop, :open]}}
        ),
        %{op: :delete_relationship, entity_type: Visit, name: :stop}
      ]
    )

    visit = create_newer_visit()
    write = older_city(visit, %{"open" => nil, "stop_id" => Entity.generate_id()})

    capture_log(fn ->
      assert {:ok, %{"rejection_write_index" => 0, "status" => "rejected"}} =
               run(envelope([write]), server())
    end)
  end

  test "tells of an old update's nil left out as a newer edit had replaced what it's filled from, without the oplog" do
    base = Enum.reject(visit_base(), &(&1[:name] == :keeper))
    filled = fill_missing(:update_attribute, Visit, :title, [:city])
    deleted = [%{op: :delete_attribute, entity_type: Visit, name: :city}]

    stand_logged(base, Enum.concat(filled, deleted))

    visit = create_newer_visit()

    capture_log(fn ->
      {:ok, %{"writes" => writes}, info} =
        translate_whole([older_city(visit, %{"title" => nil})], ways: %{"0" => "log"})

      assert writes == []
      assert Enum.sort(info.superseded["0"]) == ["city", "title"]
    end)
  end

  # The later city is newer than the edit that replaced the first one, or older than it too. One that clears the
  # city leaves nothing to fill the title from.
  test "fills an old update's nil from a later write no newer edit had replaced, without the oplog too" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:area, :keeper]))
    from = &%Value{term: {:name, [&1]}}
    hint = visit_member(Visit, :hint, :string, backfill: from.(:city), optional: true)
    delete = &%{op: :delete_attribute, entity_type: Visit, name: &1}
    title_from = &change_attribute(Visit, :title, optional: false, backfill: from.(&1))

    for ops <- [
          [title_from.(:city), delete.(:city)],
          # The same through a field made from the city.
          [hint, title_from.(:hint), delete.(:hint), delete.(:city)]
        ],
        {city, minutes, filled} <- [
          {"Mine", 12, [{"update", %{"title" => "Mine"}}]},
          {"Mine", 25, []},
          {nil, 12, []}
        ] do
      stand_logged(base, ops)

      visit = create_newer_visit()

      writes = [
        older_city(visit, %{"title" => nil}),
        visit_update(visit, %{"city" => city}, stamp: stamp_ago(minutes))
      ]

      capture_log(fn ->
        assert [{^filled, _superseded}, {^filled, _also_superseded}] = translate_last_ways(writes)
      end)
    end
  end

  # The title is made from a hint, which is made from the city. A newer edit had replaced each one sent, but for
  # those that clear the field.
  test "fills no old update's nil from values held back or replaced that look the same, without the oplog" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:area, :keeper]))
    from = &[optional: false, backfill: %Value{term: {:name, [&1]}}]

    stand_logged(Enum.concat(base, [visit_member(Visit, :hint, :string, optional: true)]), [
      change_attribute(Visit, :hint, from.(:city)),
      change_attribute(Visit, :title, from.(:hint)),
      %{op: :delete_attribute, entity_type: Visit, name: :hint},
      %{op: :delete_attribute, entity_type: Visit, name: :city}
    ])

    for {city_minutes, updates} <- [
          {10,
           [
             {28, %{"hint" => "Same", "title" => nil}},
             {12, %{"city" => "Same", "hint" => nil}}
           ]},
          {10,
           [
             {28, %{"hint" => "Same"}},
             {12, %{"city" => "Same", "hint" => nil, "title" => nil}}
           ]},
          # The hint and the city are cleared in the end, which leaves nothing to fill the title from.
          {20,
           [
             {28, %{"title" => nil}},
             {27, %{"city" => "Older", "hint" => nil}},
             {12, %{"city" => nil, "hint" => nil}}
           ]}
        ] do
      visit = create_visit(%{title: "Newer"})
      log_old_edit(Visit, visit.id, 20, %{"hint" => "Newer"})
      log_old_edit(Visit, visit.id, city_minutes, %{"city" => "Newer"})

      writes =
        for {minutes, new_data} <- updates,
            do: visit_update(visit, new_data, stamp: stamp_ago(minutes))

      capture_log(fn ->
        assert [_with_log, {[], _superseded}] = translate_last_ways(writes)
      end)
    end
  end

  # The title moved to the stop's label, which is then filled from the hint of its area, made from the area's code.
  test "tells of an old update's nil moved to another row and left out there under the name it was sent" do
    base = Enum.reject(visit_base(), &(&1[:name] == :keeper))

    hint =
      visit_member(Stop, :hint, :string, backfill: %Value{term: {:name, [:code]}}, optional: true)

    made = %Value{term: {:create, [label: {:name, [:title]}, area: {:name, [:region]}]}}

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :code, :string, optional: true),
        visit_member(Visit, :region, Stop, optional: true)
      ]),
      Enum.concat([
        [
          hint,
          visit_member(Visit, :stop, Stop, backfill: made, optional: true),
          visit_delete(:delete_attribute, Visit, :title, [:stop, :label]),
          visit_delete(:delete_relationship, Visit, :region, [:stop, :area])
        ],
        fill_missing(:update_attribute, Stop, :label, [:area, :hint]),
        [
          %{op: :delete_attribute, entity_type: Stop, name: :hint},
          %{op: :delete_attribute, entity_type: Stop, name: :code}
        ]
      ])
    )

    area = create_stop(%{label: "A"})
    log_old_edit(Stop, area.id, 20, %{"code" => "S2"})

    # The stop's area, which the nil's fill reads, is stored, or moved there by the same write.
    for {stored, sent, landed} <- [
          {%{label: "B", area_id: area.id}, %{}, []},
          {%{label: "B"}, %{"region_id" => area.id}, [%{"area_id" => area.id}]}
        ] do
      stop = create_stop(stored)
      visit = create_visit(%{stop_id: stop.id})

      writes = [
        stop_update(area, %{"code" => "OLD"}),
        visit_update(visit, Map.put(sent, "title", nil), stamp: stamp_ago(29))
      ]

      capture_log(fn ->
        {:ok, %{"writes" => translated}, info} =
          translate_whole(writes, ways: %{"0" => "log", "1" => "log"})

        assert Enum.map(translated, & &1["new_data"]) == landed
        assert info.superseded == %{"0" => ["code"], "1" => ["title"]}
        assert info.untranslated_values == %{}
      end)
    end
  end

  test "tells of an old update's nil reference left out and widened since, without the oplog as with it" do
    base = Enum.reject(visit_base(), &(&1[:name] == :keeper))
    references = for name <- [:spot, :stop], do: visit_member(Visit, name, Stop, optional: true)

    filled = fill_missing(:update_relationship, Visit, :stop, [:spot])

    widened = [
      %{op: :update_relationship, entity_type: Visit, name: :stop, changes: [type: [Stop]]},
      %{op: :delete_relationship, entity_type: Visit, name: :spot}
    ]

    stand_logged(Enum.concat(base, references), Enum.concat(filled, widened))

    [older, newer] = [create_stop(%{label: "Older"}), create_stop(%{label: "Newer"})]
    visit = create_visit(%{title: "Oslo"})
    log_old_edit(Visit, visit.id, 20, %{"spot_id" => newer.id})

    capture_log(fn ->
      for spot_id <- [older.id, nil],
          old <- [%{}, %{"old_data" => %{"spot_id" => nil, "stop_id" => nil}}],
          way <- ["other_rows", "log"] do
        write =
          visit
          |> visit_update(%{"spot_id" => spot_id, "stop_id" => nil}, stamp: stamp_ago(29))
          |> Map.merge(old)

        {:ok, %{"writes" => writes}, info} = translate_whole([write], ways: %{"0" => way})

        assert writes == []
        assert Enum.sort(info.superseded["0"]) == ["spot_id", "stop_id"]
        assert info.untranslated_values == %{}
        assert info.unwritten == %{}
      end
    end)
  end

  defp taken_project_fields do
    [
      %{op: :create_entity_type, entity_type: Project},
      visit_member(Project, :code, :string, optional: true),
      visit_member(Project, :name, :string, optional: true),
      visit_member(Project, :was, :string, optional: true)
    ]
  end

  defp fill_taken_code do
    :update_attribute
    |> fill_missing(Project, :code, [:was])
    |> Enum.concat([%{op: :delete_attribute, entity_type: Project, name: :was}])
  end

  # A project whose code is taken by another one when it's filled from what the oplog says the file deleted.
  defp create_taken_project(name) do
    [_other, project] =
      for code <- ["C#{name}", "P#{name}"] do
        %{code: code}
        |> Project.new()
        |> DB.create!()
      end

    set_revisions(Project, project.id, %{"code" => stamp_ago(60)})
    log_old_edit(Project, project.id, 20, %{"was" => "C#{name}"})
    log_removal(Project, project.id, %{"was" => "C#{name}"})

    project
  end

  defp emptied_code(project) do
    typed_write("update", Project, project.id, %{"code" => nil, "was" => "Old"},
      stamp: stamp_ago(30)
    )
  end

  # The stop's city is made from the code its area had, so the batch is tried as a whole too, and the project's code,
  # sent empty, from the one it had, which another project has. So only without the oplog can the batch land as a
  # whole.
  test "keeps newer edits in an old batch that lands as a whole only without the oplog" do
    base =
      Enum.reject(
        visit_base(),
        &(&1[:name] in [:keeper, :title] or &1 == visit_open() or
            {&1[:entity_type], &1[:name]} == {Stop, :city})
      )

    optional = &visit_member(&1, &2, &3, optional: true)
    filled = &visit_member(&1, &2, &3, backfill: %Value{term: {:name, &4}}, optional: true)

    stand_logged(
      Enum.concat(base, [
        optional.(Stop, :code, :string),
        optional.(Visit, :was_open, :boolean)
        | taken_project_fields()
      ]),
      Enum.concat([
        [
          filled.(Visit, :title, :string, [:city]),
          filled.(Visit, :open, :boolean, [:was_open]),
          change_attribute(Visit, :open, optional: false, backfill: true),
          %{op: :delete_attribute, entity_type: Visit, name: :was_open},
          %{op: :delete_attribute, entity_type: Visit, name: :city},
          filled.(Stop, :city, :string, [:area, :code]),
          %{op: :delete_attribute, entity_type: Stop, name: :code}
        ],
        fill_taken_code()
      ])
    )

    visit = create_newer_visit()
    area = create_removed_stop(%{"code" => "A1"})

    project = create_taken_project("1")

    land_twice([
      emptied_code(project),
      area_create(Entity.generate_id(), area),
      older_city(visit, %{"was_open" => nil})
    ])

    assert %{open: true, title: "Newer"} = stored_visit(visit)
    assert EntityOperations.get(Project, project.id).code == "P1"
  end

  # The stop's city is made from the code its area had, and the project's code, sent empty, from the one it had, which
  # another project has. The project goes without copies first, which changes nothing for it, and then without the
  # oplog.
  test "keeps a deleted value in an old batch beside a write that lands only without the oplog" do
    base =
      Enum.reject(
        visit_base(),
        &(&1[:name] in [:keeper, :title] or {&1[:entity_type], &1[:name]} == {Stop, :city})
      )

    code = %Value{term: {:name, [:area, :code]}}

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :code, :string, optional: true) | taken_project_fields()
      ]),
      Enum.concat([
        [
          visit_member(Stop, :city, :string, backfill: code, optional: true),
          %{op: :delete_attribute, entity_type: Stop, name: :code}
        ],
        fill_taken_code()
      ])
    )

    area = create_removed_stop(%{"code" => "A1"})
    project = create_taken_project("1")
    id = Entity.generate_id()

    batch = land_twice([emptied_code(project), area_create(id, area)])

    assert recorded_ways(batch) == %{"0" => "log"}
    assert EntityOperations.get(Stop, id).city == "A1"
    assert EntityOperations.get(Project, project.id).code == "P1"
  end

  # Each write can land only without the oplog. More of them than can go another way one by one have the batch
  # rewritten as a whole, and then without the oplog.
  test "lands an old batch refused with the oplog without it, though an update sets a deleted field" do
    for count <- [1, 7] do
      stand_logged(Enum.concat(visit_base(), taken_project_fields()), fill_taken_code())

      projects = for place <- 1..count, do: create_taken_project("#{count}#{place}")

      batch =
        projects
        |> Enum.map(&emptied_code/1)
        |> land_twice()

      assert recorded_ways(batch) == Map.new(0..(count - 1), &{"#{&1}", "log"})

      for project <- projects,
          do: assert(EntityOperations.get(Project, project.id).code == project.code)
    end
  end

  # The visit's `open` is made nil at first, and the op that makes it required fills it.
  test "keeps newer edits in an old batch that is refused as a whole with the oplog and lands without it" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:keeper, :title] or &1 == visit_open()))
    filled = &visit_member(Visit, &1, &2, backfill: %Value{term: {:name, &3}}, optional: true)

    stand_logged(
      Enum.concat([
        base,
        [visit_member(Visit, :was_open, :boolean, optional: true)],
        taken_project_fields()
      ]),
      Enum.concat(
        [
          filled.(:title, :string, [:city]),
          filled.(:open, :boolean, [:was_open]),
          change_attribute(Visit, :open, optional: false, backfill: true),
          %{op: :delete_attribute, entity_type: Visit, name: :was_open},
          %{op: :delete_attribute, entity_type: Visit, name: :city}
        ],
        fill_taken_code()
      )
    )

    visit = create_newer_visit()
    projects = for place <- 1..7, do: create_taken_project("#{place}")

    projects
    |> Enum.map(&emptied_code/1)
    |> Enum.concat([older_city(visit, %{"was_open" => nil})])
    |> land_twice()

    assert %{open: true, title: "Newer"} = stored_visit(visit)

    for project <- projects,
        do: assert(EntityOperations.get(Project, project.id).code == project.code)
  end

  # The project's code is taken, which has every other rewriting refused as it's applied. Only without the oplog does
  # the visit get the outdated hub as its stop, which has the write of its city go to that stop, with a stamp no write
  # may have.
  test "refuses an old batch for what only its last rewriting without the oplog holds" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:keeper, :title]))
    city = %Value{term: {:most_common, {:referencing, Visit, :stop}, :city}}
    from_area = %Value{term: {:name, [:spot, :area]}}

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :hub, Stop, optional: true),
        visit_member(Visit, :spot, Stop, optional: true),
        %{op: :create_entity_type, entity_type: Project},
        visit_member(Project, :code, :string, optional: true)
      ]),
      :update_relationship
      |> fill_missing(Stop, :area, [:hub])
      |> Enum.concat([
        visit_member(Visit, :stop, Stop, backfill: from_area, optional: true),
        visit_member(Stop, :city, :string, backfill: city, optional: true),
        visit_delete(:delete_attribute, Visit, :city, [:stop, :city]),
        %{op: :delete_relationship, entity_type: Stop, name: :hub},
        %{op: :delete_relationship, entity_type: Visit, name: :spot}
      ])
    )

    %{code: "C1"}
    |> Project.new()
    |> DB.create!()

    closed = create_stop(%{open: false})
    hub = create_stop(%{label: "Hub"})

    for {stamp, reason} <- [
          {0, {:untranslatable, "write 2: stamp must be a positive integer"}},
          {stamp_ago(-60), :invalid_stamp}
        ] do
      spot = create_stop(%{label: "Spot"})
      set_revisions(Stop, spot.id, %{"area_id" => stamp_ago(60)})
      log_old_edit(Stop, spot.id, 20, %{"hub_id" => closed.id})
      log_removal(Stop, spot.id, %{"hub_id" => closed.id})
      id = Entity.generate_id()

      writes = [
        stop_update(spot, %{"area_id" => nil, "hub_id" => hub.id}),
        typed_write("create", Visit, id, %{"spot_id" => spot.id}, stamp: stamp_ago(29)),
        typed_write("update", Visit, id, %{"city" => "Moss"}, stamp: stamp),
        typed_write("create", Project, Entity.generate_id(), %{"code" => "C1"},
          stamp: stamp_ago(28)
        )
      ]

      capture_log(fn -> assert run(envelope(writes), server()) == rejected(2, reason) end)
    end
  end

  # One file makes the title from the city and `open` from `was_open`, and the next one makes `open` required and
  # fills it. The row still holds what the first file gave it, so the update settles both fields, `open` with a nil,
  # whether it sends that or not.
  test "settles an old update's value beside a nil it settles too, which a later step fills" do
    filled = &visit_member(Visit, &1, &2, backfill: %Value{term: {:name, &3}}, optional: true)
    base = Enum.reject(visit_base(), &(&1[:name] in [:keeper, :title] or &1 == visit_open()))

    last = [
      change_attribute(Visit, :open, optional: false, backfill: true),
      %{op: :delete_attribute, entity_type: Visit, name: :city},
      %{op: :delete_attribute, entity_type: Visit, name: :was_open}
    ]

    for beside <- [%{}, %{"was_open" => nil}] do
      stand_logged(
        Enum.concat(base, [visit_member(Visit, :was_open, :boolean, optional: true)]),
        [filled.(:title, :string, [:city]), filled.(:open, :boolean, [:was_open]) | last]
      )

      middle_digest = split_last_file(length(last))

      visit = create_visit(%{title: "Oslo"})
      set_revisions(Visit, visit.id, Map.new(["open", "title"], &{&1, stamp_ago(15)}))

      effect = %{
        entity_id: visit.id,
        entity_type: Visit,
        new_data: %{"open" => nil, "title" => "Oslo"},
        old_data: nil,
        op: :update,
        server_written_at: minutes_ago(15),
        written_at: minutes_ago(15)
      }

      Oplog.append_encoded([effect], middle_digest)
      log_removal(Visit, visit.id, %{"city" => "Oslo", "was_open" => nil}, middle_digest)

      new_data = Map.put(beside, "city", "Moss")
      land_twice([visit_update(visit, new_data, stamp: stamp_ago(30))])

      assert %{open: true, title: "Moss"} = stored_visit(visit)
    end
  end

  # As above, but `open` is made from `shut`, which is made from `was_open`. So the nil a later step fills is made from
  # a settled one, which would be the same without the oplog.
  test "settles an old update's value beside a nil made from another one it settles" do
    filled = &visit_member(Visit, &1, &2, backfill: %Value{term: {:name, &3}}, optional: true)
    base = Enum.reject(visit_base(), &(&1[:name] in [:keeper, :title] or &1 == visit_open()))

    deleted =
      for name <- [:city, :shut, :was_open],
          do: %{op: :delete_attribute, entity_type: Visit, name: name}

    last = [change_attribute(Visit, :open, optional: false, backfill: true) | deleted]

    for beside <- [%{}, %{"was_open" => nil}] do
      stand_logged(
        Enum.concat(base, [visit_member(Visit, :was_open, :boolean, optional: true)]),
        [
          filled.(:title, :string, [:city]),
          filled.(:shut, :boolean, [:was_open]),
          filled.(:open, :boolean, [:shut]) | last
        ]
      )

      middle_digest = split_last_file(length(last))

      visit = create_visit(%{title: "Oslo"})
      set_revisions(Visit, visit.id, Map.new(["open", "title"], &{&1, stamp_ago(15)}))

      effect = %{
        entity_id: visit.id,
        entity_type: Visit,
        new_data: %{"open" => nil, "shut" => nil, "title" => "Oslo"},
        old_data: nil,
        op: :update,
        server_written_at: minutes_ago(15),
        written_at: minutes_ago(15)
      }

      Oplog.append_encoded([effect], middle_digest)

      removed = %{"city" => "Oslo", "shut" => nil, "was_open" => nil}
      log_removal(Visit, visit.id, removed, middle_digest)

      new_data = Map.put(beside, "city", "Moss")
      land_twice([visit_update(visit, new_data, stamp: stamp_ago(30))])

      assert %{open: true, title: "Moss"} = stored_visit(visit)
    end
  end

  # The update's `open` is made nil at first, and the op that makes it required fills it. The oplog isn't behind that
  # nil, so the batch keeps what the oplog says of the created visit's stop.
  test "keeps a deleted value in an old batch rewritten as a whole beside a nil a later step fills" do
    filled = &visit_member(Visit, &1, &2, backfill: %Value{term: {:name, &3}}, optional: true)
    base = Enum.reject(visit_base(), &(&1[:name] in [:keeper, :title] or &1 == visit_open()))

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :code, :string, optional: true),
        visit_member(Visit, :stop, Stop, optional: true),
        visit_member(Visit, :was_open, :boolean, optional: true)
      ]),
      [
        filled.(:title, :string, [:stop, :code]),
        filled.(:open, :boolean, [:was_open]),
        change_attribute(Visit, :open, optional: false, backfill: true),
        %{op: :delete_attribute, entity_type: Visit, name: :was_open},
        %{op: :delete_attribute, entity_type: Stop, name: :code}
      ]
    )

    visit = create_visit(%{title: "Oslo"})
    stop = create_removed_stop(%{"code" => "N1"})
    update = visit_update(visit, %{"was_open" => nil}, stamp: stamp_ago(30))
    create = visit_create(Entity.generate_id(), stop)

    for {writes, titles} <- [{[update, create], [nil, "N1"]}, {[create, update], ["N1", nil]}] do
      capture_log(fn ->
        assert {^titles, nil, _next_ways} = translate_by_ways(writes, isolates?: false)

        assert {[true, true], nil, _next_ways} =
                 translate_by_ways(writes, [isolates?: false], "open")
      end)
    end
  end

  # The stop made for the visit gets a nil `open`, which it needs, so it isn't made, and the visit can do without it.
  test "keeps a copied value in a write of an old batch whose made row is dropped for a nil" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:keeper, :title]))
    optional = &visit_member(&1, &2, &3, optional: true)
    filled = &visit_member(&1, &2, &3, backfill: %Value{term: &4}, optional: true)

    stand_logged(
      Enum.concat(base, [
        optional.(Stop, :code, :string),
        optional.(Visit, :spot, Stop),
        optional.(Visit, :was_open, :boolean)
      ]),
      [
        filled.(Stop, :city, :string, {:name, [:area, :code]}),
        filled.(Visit, :title, :string, {:name, [:spot, :city]}),
        filled.(
          Visit,
          :stop,
          Stop,
          {:create, [label: {:name, [:city]}, open: {:name, [:was_open]}]}
        ),
        %{op: :delete_attribute, entity_type: Stop, name: :code},
        %{op: :delete_attribute, entity_type: Visit, name: :city},
        %{op: :delete_attribute, entity_type: Visit, name: :was_open},
        %{op: :delete_relationship, entity_type: Visit, name: :spot}
      ]
    )

    area = create_removed_stop(%{"code" => "N1"})
    [stop, visit] = for _place <- 1..2, do: Entity.generate_id()
    new_data = %{"city" => "Moss", "spot_id" => stop, "was_open" => nil}

    writes = [
      area_create(stop, area),
      typed_write("create", Visit, visit, new_data, stamp: stamp_ago(29))
    ]

    # The two writes alone, so no row is made.
    capture_log(fn ->
      assert {[nil, "N1"], %{"1" => "log"}, _next_ways} =
               translate_by_ways(writes, [ways: %{"1" => "log"}], "title")
    end)

    land_twice(writes)

    assert %{stop_id: nil, title: "N1"} = EntityOperations.get(Visit, visit)
  end

  # As above, but the title is from the oplog, which the nil `open` has nothing to do with.
  test "keeps a deleted value in a write of an old batch whose made row is dropped for a nil it was sent" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:keeper, :title]))
    optional = &visit_member(&1, &2, &3, optional: true)
    filled = &visit_member(Visit, &1, &2, backfill: %Value{term: &3}, optional: true)
    made = {:create, [label: {:name, [:city]}, open: {:name, [:was_open]}]}

    stand_logged(
      Enum.concat(base, [
        optional.(Stop, :code, :string),
        optional.(Visit, :spot, Stop),
        optional.(Visit, :was_open, :boolean)
      ]),
      [
        filled.(:title, :string, {:name, [:spot, :code]}),
        filled.(:stop, Stop, made),
        %{op: :delete_attribute, entity_type: Stop, name: :code},
        visit_delete(:delete_attribute, Visit, :city, [:stop, :label]),
        %{op: :delete_attribute, entity_type: Visit, name: :was_open},
        %{op: :delete_relationship, entity_type: Visit, name: :spot}
      ]
    )

    spot = create_removed_stop(%{"code" => "N1"})
    visit = create_migrated_visit(%{title: "Oslo"})
    new_data = %{"city" => "Moss", "spot_id" => spot.id, "was_open" => nil}

    for {op, id} <- [{"create", Entity.generate_id()}, {"update", visit.id}] do
      write = typed_write(op, Visit, id, new_data, stamp: stamp_ago(29))

      capture_log(fn ->
        assert {["N1"], ways, _next_ways} = translate_by_ways([write], [])
        assert ways == %{}
      end)

      land_twice([write])

      assert %{stop_id: nil, title: "N1"} = EntityOperations.get(Visit, id)
    end
  end

  # The `open` of the stop made for the visit is read from a stop that's nowhere, so it isn't made, whatever the oplog
  # says.
  test "keeps a deleted value in a write of an old batch whose made row is dropped for one that can't be read" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:keeper, :title]))
    optional = &visit_member(&1, &2, &3, optional: true)
    filled = &visit_member(Visit, &1, &2, backfill: %Value{term: &3}, optional: true)
    made = {:create, [label: {:name, [:city]}, open: {:name, [:gone, :open]}]}

    stand_logged(
      Enum.concat(base, [
        optional.(Stop, :code, :string),
        optional.(Visit, :gone, Stop),
        optional.(Visit, :spot, Stop)
      ]),
      [
        filled.(:title, :string, {:name, [:spot, :code]}),
        filled.(:stop, Stop, made),
        %{op: :delete_attribute, entity_type: Stop, name: :code},
        %{op: :delete_attribute, entity_type: Visit, name: :city},
        %{op: :delete_relationship, entity_type: Visit, name: :gone},
        %{op: :delete_relationship, entity_type: Visit, name: :spot}
      ]
    )

    spot = create_removed_stop(%{"code" => "N1"})
    [gone, visit] = for _place <- 1..2, do: Entity.generate_id()
    new_data = %{"city" => "Moss", "gone_id" => gone, "spot_id" => spot.id}

    land_twice([typed_write("create", Visit, visit, new_data, stamp: stamp_ago(29))])

    assert %{stop_id: nil, title: "N1"} = EntityOperations.get(Visit, visit)
  end

  # The slug is made from a stop that isn't there, and the op that makes it required fills nothing.
  test "takes a write of an old batch without a field it needs down the ways, though no op refused it" do
    copied = %Value{term: {:name, [:spot, :city]}}
    missing = %Value{term: {:name, [:near, :label]}}

    stand_copied_code(
      [
        %{op: :create_entity_type, entity_type: Module19},
        visit_member(Module19, :near, Stop, optional: true),
        visit_member(Module19, :spot, Stop, optional: true)
      ],
      [
        visit_member(Module19, :code, :string, backfill: copied, optional: true),
        visit_member(Module19, :slug, :string, backfill: missing, optional: true),
        %{
          op: :update_attribute,
          entity_type: Module19,
          line: 1,
          name: :slug,
          changes: [optional: false]
        },
        %{op: :delete_relationship, entity_type: Module19, name: :near},
        %{op: :delete_relationship, entity_type: Module19, name: :spot}
      ]
    )

    area = create_removed_stop(%{"code" => "N1"})
    [stop, row, near] = for _place <- 1..3, do: Entity.generate_id()
    new_data = %{"near_id" => near, "spot_id" => stop}

    writes = [
      area_create(stop, area),
      typed_write("create", Module19, row, new_data, stamp: stamp_ago(29))
    ]

    capture_log(fn ->
      assert {[nil, nil], %{"1" => "copies"}, _next_ways} = translate_by_ways(writes, [], "slug")

      # No way gives it one, so the batch is refused all the same.
      assert {:ok, %{"rejection_write_index" => 1, "status" => "rejected"}} =
               run(envelope(writes), server())
    end)
  end

  # No stop is made for the visit, as the newer edit left its label empty, and the op that makes the reference
  # required makes none either. What the tab sent gives the label.
  test "goes further in a write of an old batch left without a row it needs" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :open, :title]))
    optional = &visit_member(&1, &2, &3, optional: true)
    made = %Value{term: {:create, [label: {:name, [:spot, :code]}]}}

    stand_logged(
      Enum.concat(base, [
        optional.(Stop, :code, :string),
        optional.(Visit, :spot, Stop)
      ]),
      [
        visit_member(Visit, :stop, Stop, backfill: made, optional: true),
        %{
          op: :update_relationship,
          entity_type: Visit,
          line: 1,
          name: :stop,
          changes: [optional: false]
        },
        %{op: :delete_attribute, entity_type: Stop, name: :code},
        %{op: :delete_relationship, entity_type: Visit, name: :spot}
      ]
    )

    spot = create_removed_stop(%{})
    log_old_edit(Stop, spot.id, 20, %{"code" => nil})
    visit = Entity.generate_id()

    writes = [
      stop_update(spot, %{"code" => "X"}),
      typed_write("create", Visit, visit, %{"spot_id" => spot.id}, stamp: stamp_ago(29))
    ]

    capture_log(fn ->
      assert {[_code, "" <> _made_id], %{"1" => "other_rows"}, _next_ways} =
               translate_by_ways(writes, [], "stop_id")
    end)

    land_twice(writes)

    assert %{stop_id: "" <> made_id} = EntityOperations.get(Visit, visit)
    assert %{label: "X"} = EntityOperations.get(Stop, made_id)
  end

  # Without the oplog the name can't be filled, which going without the copied code doesn't change.
  test "keeps a copied value in a write of an old batch left without another it can land without" do
    optional = &visit_member(&1, &2, &3, optional: true)
    copied = %Value{term: {:name, [:spot, :city]}}

    stand_copied_code(
      [
        %{op: :create_entity_type, entity_type: Project},
        optional.(Project, :name, :string),
        optional.(Project, :site, Stop),
        optional.(Project, :spot, Stop)
      ],
      Enum.concat([
        [visit_member(Project, :code, :string, backfill: copied, optional: true)],
        fill_missing(:update_attribute, Project, :name, [:site, :code]),
        [
          %{op: :delete_relationship, entity_type: Project, name: :site},
          %{op: :delete_relationship, entity_type: Project, name: :spot}
        ]
      ])
    )

    area = create_removed_stop(%{"code" => "N1"})
    stop = Entity.generate_id()
    new_data = %{"name" => nil, "site_id" => area.id, "spot_id" => stop}

    writes = [
      area_create(stop, area),
      typed_write("create", Project, Entity.generate_id(), new_data, stamp: stamp_ago(29))
    ]

    assert translate_by_ways(writes, [ways: %{"1" => "log"}], "code") ==
             {[nil, "N1"], %{"1" => "log"}, %{"0" => "settling", "1" => "copies"}}

    # An update that sets a deleted field has the way without copies come first.
    update = stop_update(create_stop(%{label: "West"}), %{"code" => "W3"})

    capture_log(fn ->
      assert {[nil, "N1" | _rest], %{"1" => "other_rows"}, _next_ways} =
               translate_by_ways(
                 Enum.concat(writes, [update]),
                 [ways: %{"1" => "other_rows"}],
                 "code"
               )
    end)
  end

  # The given field of each write the given writes are rewritten to, and the fields of them from the log.
  defp translate_logged(writes, field, opts \\ []) do
    {:ok, steps} = History.steps_since(@old_client_digest)
    points = fn -> History.points_since(@old_client_digest) end
    {given, translate_opts} = Keyword.split(opts, [:actor_id, :unchanged])

    {:ok, %{"writes" => translated}, info} =
      writes
      |> envelope()
      |> Translation.translate(
        steps,
        given[:actor_id],
        given[:unchanged],
        fn -> [] end,
        points,
        translate_opts
      )

    {Enum.map(translated, & &1["new_data"][field]), info.logged}
  end

  # The file after the batch's point makes a stop's city from the code of its area, by way of a `town`, which
  # is renamed, does the given ops and deletes the code.
  defp stand_chained_city(ops) do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :title]))
    code = %Value{term: {:name, [:area, :code]}}

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :code, :string, optional: true),
        visit_member(Visit, :stop, Stop, optional: true)
      ]),
      Enum.concat([
        [
          visit_member(Stop, :town, :string, backfill: code, optional: true),
          %{op: :rename_attribute, entity_type: Stop, from: :town, to: :city}
        ],
        ops,
        [%{op: :delete_attribute, entity_type: Stop, name: :code}]
      ])
    )
  end

  # Creates of a stop in an area whose code the log has, and of a visit at that stop.
  defp chained_creates do
    area = create_removed_stop(%{"code" => "N1"})
    stop = Entity.generate_id()
    new_data = %{"area_id" => area.id}

    [
      typed_write("create", Stop, stop, new_data, stamp: stamp_ago(29)),
      visit_create(Entity.generate_id(), %{id: stop})
    ]
  end

  test "tells an old batch's value read from the oplog, under the name it has now" do
    stand_chained_city([])

    assert translate_logged(chained_creates(), "city") == {["N1", nil], %{"0" => ["city"]}}
  end

  test "tells an old batch's value copied from another row's that is from the oplog, on any way" do
    stand_chained_city([
      visit_member(Visit, :title, :string,
        backfill: %Value{term: {:name, [:stop, :city]}},
        optional: true
      )
    ])

    writes = chained_creates()
    logged = %{"0" => ["city"], "1" => ["title"]}

    for opts <- [[], [ways: %{"1" => "log"}]] do
      assert translate_logged(writes, "title", opts) == {[nil, "N1"], logged}
    end

    assert translate_logged(writes, "title", ways: %{"0" => "log"}) == {[nil, nil], %{}}
  end

  test "tells an old batch's value copied from a copy of one that is from the oplog" do
    stand_chained_city([
      visit_member(Visit, :draft, :string,
        backfill: %Value{term: {:name, [:stop, :city]}},
        optional: true
      ),
      visit_member(Visit, :title, :string,
        backfill: %Value{term: {:name, [:draft]}},
        optional: true
      ),
      %{op: :delete_attribute, entity_type: Visit, name: :draft}
    ])

    writes = chained_creates()
    logged = %{"0" => ["city"], "1" => ["title"]}

    for opts <- [[], [ways: %{"1" => "log"}]] do
      assert translate_logged(writes, "title", opts) == {[nil, "N1"], logged}
    end
  end

  test "tells a value from the oplog in a row made for an old create" do
    delete_tag = %{op: :delete_attribute, entity_type: Todo, name: :tag}
    stand_made_project([:nick], [:spot, :code], delete_tag)

    stop = create_removed_stop(%{"code" => "N1"})
    new_data = %{"spot_id" => stop.id}
    write = typed_write("create", Todo, Entity.generate_id(), new_data, stamp: stamp_ago(29))

    assert translate_logged([write], "code") == {["N1", nil], %{"0" => ["code"]}}
  end

  test "tells an old update's value from the oplog moved to another row" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper]))
    term = {:concat, [name: [:draft], value: " ", name: [:spot, :code]]}

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :code, :string, optional: true),
        visit_member(Visit, :draft, :string, optional: true),
        visit_member(Visit, :spot, Stop, optional: true)
      ]),
      [
        visit_member(Visit, :city, :string, backfill: %Value{term: term}, optional: true),
        visit_member(Stop, :city, :string, optional: true),
        add_stop(city: {:name, [:city]}),
        visit_delete(:delete_attribute, Visit, :city, [:stop, :city]),
        %{op: :delete_attribute, entity_type: Stop, name: :code},
        %{op: :delete_attribute, entity_type: Visit, name: :draft},
        %{op: :delete_relationship, entity_type: Visit, name: :spot}
      ]
    )

    spot = create_removed_stop(%{"code" => "N1"})
    stop = create_stop(%{label: "Own"})
    visit = create_migrated_visit(%{stop_id: stop.id})
    new_data = %{"draft" => "Moss", "spot_id" => spot.id, "title" => "New"}
    write = visit_update(visit, new_data, stamp: stamp_ago(29))

    assert translate_logged([write], "city") == {["Moss N1", nil], %{"0" => ["city"]}}
  end

  test "tells an old update's value merged with one from the oplog" do
    stand_logged_merge()

    write = visit_update(create_merged_visit(), %{"city" => "Moss"}, stamp: stamp_ago(30))

    assert translate_logged([write], "title") == {["Moss N1"], %{"0" => ["title"]}}
  end

  test "tells an old create's link from the oplog" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :title]))
    host = %Value{term: {:name, [:area, :host]}}

    stand_logged(
      Enum.concat(base, [visit_member(Stop, :host, Module14, optional: true)]),
      [
        visit_member(Stop, :helpers, Module14, backfill: host, optional: true),
        %{
          op: :update_relationship,
          entity_type: Stop,
          name: :helpers,
          changes: [type: [Module14]]
        },
        %{op: :delete_relationship, entity_type: Stop, name: :host}
      ]
    )

    user = create_user("host@example.com")
    area = create_removed_stop(%{"host_id" => user.id})
    new_data = %{"area_id" => area.id}
    write = typed_write("create", Stop, Entity.generate_id(), new_data, stamp: stamp_ago(29))

    assert translate_logged([write], "helpers_id") == {[nil, nil], %{"1" => ["helpers"]}}
  end

  test "tells an old update's settled value, though it would be the same without the oplog" do
    stand_logged_merge()

    new_data = %{"city" => "Moss", "code" => "N2"}
    write = visit_update(create_merged_visit(), new_data, stamp: stamp_ago(30))

    assert translate_logged([write], "title") == {["Moss N2"], %{"0" => ["title"]}}
  end

  # A visit's title is made from its city and code, and a stop's city from the title of the visit it saw. An update
  # that sends the city alone has the code of its title from the oplog. One that sends both has nothing from it.
  test "tells a value copied from one an old update settles" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:keeper, :title] or &1[:name] == :city))
    optional = &visit_member(&1, &2, &3, optional: true)
    filled = &visit_member(&1, &2, :string, backfill: %Value{term: &3}, optional: true)

    stand_logged(
      Enum.concat(base, [
        optional.(Stop, :seen, Visit),
        optional.(Visit, :city, :string),
        optional.(Visit, :code, :string)
      ]),
      [
        filled.(Visit, :title, {:concat, [name: [:city], value: " ", name: [:code]]}),
        filled.(Stop, :city, {:name, [:seen, :title]}),
        %{op: :delete_attribute, entity_type: Visit, name: :city},
        %{op: :delete_attribute, entity_type: Visit, name: :code},
        %{op: :delete_relationship, entity_type: Stop, name: :seen}
      ]
    )

    for {sent, title} <- [{%{}, "Moss N1"}, {%{"code" => "N2"}, "Moss N2"}] do
      visit = create_merged_visit()

      writes = [
        visit_update(visit, Map.put(sent, "city", "Moss"), stamp: stamp_ago(30)),
        typed_write("create", Stop, Entity.generate_id(), %{"seen_id" => visit.id},
          stamp: stamp_ago(29)
        )
      ]

      assert translate_logged(writes, "city") ==
               {[nil, title], %{"0" => ["title"], "1" => ["city"]}}
    end
  end

  test "tells an old batch's value copied from a link that is from the oplog" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :title]))
    host = %Value{term: {:name, [:area, :host]}}
    count = %Value{term: {:count, {:relationship, [:spot, :helpers]}}}

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :host, Module14, optional: true),
        %{op: :create_entity_type, entity_type: Module68},
        visit_member(Module68, :spot, Stop, optional: true)
      ]),
      [
        visit_member(Stop, :helpers, Module14, backfill: host, optional: true),
        %{
          op: :update_relationship,
          entity_type: Stop,
          name: :helpers,
          changes: [type: [Module14]]
        },
        %{
          op: :add_attribute,
          entity_type: Module68,
          line: 1,
          name: :number,
          opts: [backfill: count, optional: true],
          type: :integer
        },
        %{op: :delete_relationship, entity_type: Stop, name: :host},
        %{op: :delete_relationship, entity_type: Module68, name: :spot}
      ]
    )

    user = create_user("host@example.com")
    area = create_removed_stop(%{"host_id" => user.id})
    stop = Entity.generate_id()

    writes = [
      typed_write("create", Stop, stop, %{"area_id" => area.id}, stamp: stamp_ago(29)),
      typed_write("create", Module68, Entity.generate_id(), %{"spot_id" => stop},
        stamp: stamp_ago(29)
      )
    ]

    assert translate_logged(writes, "number", actor_id: user.id) ==
             {[nil, nil, 1], %{"1" => ["helpers"], "2" => ["number"]}}
  end

  # An old create of a visit, whose stop is required and otherwise made, and an update pointing it at a stop the
  # oplog has. Comes with that stop, the visit's id and both writes.
  defp later_logged_reference do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper]))
    create = %Value{term: {:create, [label: {:name, [:title]}]}}

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :place, Stop, optional: true),
        visit_member(Visit, :spot, Stop, optional: true)
      ]),
      [
        visit_member(Visit, :stop, Stop,
          backfill: %Value{term: {:name, [:spot, :place]}},
          optional: true
        ),
        %{
          op: :update_relationship,
          entity_type: Visit,
          line: 2,
          name: :stop,
          changes: [optional: false, backfill: create]
        },
        %{op: :delete_relationship, entity_type: Stop, name: :place},
        %{op: :delete_relationship, entity_type: Visit, name: :spot}
      ]
    )

    place = create_stop(%{label: "Place"})
    spot = create_removed_stop(%{"place_id" => place.id})
    visit = Entity.generate_id()

    writes = [
      typed_write("create", Visit, visit, %{"title" => "New"}, stamp: stamp_ago(30)),
      typed_write("update", Visit, visit, %{"spot_id" => spot.id}, stamp: stamp_ago(29))
    ]

    {place, visit, writes}
  end

  test "tells an old create's reference taken from a later update that has it from the oplog" do
    {place, visit, writes} = later_logged_reference()

    assert translate_logged(writes, "stop_id", ways: %{"0" => "log"}) ==
             {[place.id, place.id], %{"0" => ["stop_id"], "1" => ["stop_id"]}}

    other = create_stop(%{label: "Other"})
    sent = typed_write("update", Visit, visit, %{"stop_id" => other.id}, stamp: stamp_ago(28))

    assert translate_logged(Enum.concat(writes, [sent]), "stop_id", ways: %{"0" => "log"}) ==
             {[other.id, place.id, other.id], %{"1" => ["stop_id"]}}
  end

  test "makes an old create's row on the way without copies when a later update has the reference from the oplog" do
    {%{id: place_id}, _visit, writes} = later_logged_reference()

    assert {[nil, made_id, ^place_id], %{"2" => ["stop_id"]}} =
             translate_logged(writes, "stop_id", ways: %{"0" => "copies"})

    assert made_id not in [nil, place_id]
  end

  test "tells a value from the oplog of a row an old batch deletes and creates again" do
    stand_chained_city([
      visit_member(Visit, :draft, :string,
        backfill: %Value{term: {:name, [:stop, :city]}},
        optional: true
      ),
      visit_member(Visit, :title, :string,
        backfill: %Value{term: {:name, [:draft]}},
        optional: true
      ),
      %{op: :delete_attribute, entity_type: Visit, name: :draft}
    ])

    [_stop, visit] = writes = chained_creates()
    delete = %{visit | "op" => "delete", "new_data" => nil}
    again = %{visit | "new_data" => %{}}

    assert translate_logged(Enum.concat(writes, [delete, again]), "title", ways: %{"1" => "log"}) ==
             {[nil, "N1", nil, nil], %{"0" => ["city"], "1" => ["title"]}}
  end

  test "tells no value an old batch sent under the name of a deleted field that had one from the oplog" do
    stand_chained_city([
      %{op: :delete_attribute, entity_type: Stop, name: :city},
      %{op: :rename_attribute, entity_type: Stop, from: :label, to: :city}
    ])

    [stop, visit] = chained_creates()
    labeled = put_in(stop, ["new_data", "label"], "North")

    assert translate_logged([labeled, visit], "city") == {["North", nil], %{}}
  end

  test "tells an old batch's value copied from one another row sent back unchanged and the oplog" do
    base = Enum.reject(visit_base(), &(&1[:name] in [:keeper, :title]))
    draft = %Value{term: {:concat, [name: [:city], value: " ", name: [:stop, :code]]}}
    title = %Value{term: {:name, [:prior, :draft]}}

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :code, :string, optional: true),
        visit_member(Visit, :prior, Visit, optional: true),
        visit_member(Visit, :stop, Stop, optional: true)
      ]),
      [
        visit_member(Visit, :draft, :string, backfill: draft, optional: true),
        visit_member(Visit, :title, :string, backfill: title, optional: true),
        %{op: :delete_attribute, entity_type: Visit, name: :city},
        %{op: :delete_attribute, entity_type: Stop, name: :code},
        %{op: :delete_attribute, entity_type: Visit, name: :draft},
        %{op: :delete_relationship, entity_type: Visit, name: :prior}
      ]
    )

    stop = create_removed_stop(%{"code" => "N1"})
    prior = create_migrated_visit(%{stop_id: stop.id})
    new_data = %{"prior_id" => prior.id}

    writes = [
      visit_update(prior, %{"city" => "Oslo", "open" => false}, stamp: stamp_ago(30)),
      typed_write("create", Visit, Entity.generate_id(), new_data, stamp: stamp_ago(29))
    ]

    assert translate_logged(writes, "title", unchanged: %{"0" => ["city"]}) ==
             {[nil, "Oslo N1"], %{"1" => ["title"]}}
  end

  test "tells no value of an old batch the oplog has no part in, though what it's from is deleted since" do
    stand_logged_stop_title()

    stop = Entity.generate_id()
    log_removal(Stop, stop, %{"code" => "N1"})

    writes = [
      typed_write("create", Stop, stop, %{"code" => "N1"}, stamp: stamp_ago(30)),
      visit_create(Entity.generate_id(), %{id: stop})
    ]

    assert translate_logged(writes, "title") == {[nil, "N1"], %{}}
  end

  # A stop's text `code`, which one file makes a number and the next one deletes, once it made the visits'
  # title from it, by way of a `tally`.
  defp stand_logged_number do
    base = Enum.reject(visit_base(), &(&1[:name] in [:city, :keeper, :title]))
    title = %Value{term: {:function, __MODULE__, :counted, [:tally]}}

    last = [
      %{
        op: :add_attribute,
        entity_type: Visit,
        line: 1,
        name: :tally,
        opts: [backfill: %Value{term: {:name, [:stop, :code]}}, optional: true],
        type: :integer
      },
      visit_member(Visit, :title, :string, backfill: title, optional: true),
      %{op: :delete_attribute, entity_type: Visit, name: :tally},
      %{op: :delete_attribute, entity_type: Stop, name: :code}
    ]

    stand_logged(
      Enum.concat(base, [
        visit_member(Stop, :code, :string, optional: true),
        visit_member(Visit, :stop, Stop, optional: true)
      ]),
      [
        %{
          op: :update_attribute,
          entity_type: Stop,
          line: 1,
          name: :code,
          changes: [type: :integer]
        }
        | last
      ]
    )

    split_last_file(length(last))
  end

  # A stop whose code was edited the given minutes ago, and was 7 when the file deleted it.
  defp create_numbered_stop(middle_digest, minutes) do
    stop = create_stop(%{label: "North"})
    log_old_edit(Stop, stop.id, minutes, %{"code" => "7"})
    log_removal(Stop, stop.id, %{"code" => 7}, middle_digest)

    stop
  end

  test "fills an old create from what another row's field held past an outdated value no cast took" do
    stop = create_numbered_stop(stand_logged_number(), 20)
    text = stop_update(stop, %{"code" => "abc"}, 33)
    number = stop_update(stop, %{"code" => "5"}, 31)
    later_text = stop_update(stop, %{"code" => "abc"}, 30)

    assert created_title([text], stop) == "7"
    assert created_title([text, number], stop) == "7"
    assert created_title([number, later_text], stop) == "7"
    assert created_title([text, stop_increment(stop.id, 32), number], stop) == "8"
  end

  test "fills no old create from another row's field past a value no cast took that isn't known to be outdated" do
    middle_digest = stand_logged_number()

    # The oplog has no edit newer than the text, or doesn't reach back to it.
    for {edited, minutes} <- [{40, 33}, {20, 182}] do
      stop = create_numbered_stop(middle_digest, edited)
      text = stop_update(stop, %{"code" => "abc"}, minutes)

      assert created_title([text], stop) == nil
      assert created_title([text, stop_increment(stop.id, minutes - 1)], stop) == nil
    end

    # The number is outdated, but what it lost to isn't known after the text.
    stop = create_numbered_stop(middle_digest, 20)
    text = stop_update(stop, %{"code" => "abc"}, 182)

    assert created_title([text, stop_update(stop, %{"code" => "5"}, 31)], stop) == "5"
  end

  # Makes the last ops of the history's last file a file of their own, and returns the digest of the model the
  # ones before them leave.
  defp split_last_file(count) do
    {:ok, history} = :persistent_term.get({History, :history, Model.digest()})
    [old, %{ops: ops}] = history.migrations
    {middle_ops, last_ops} = Enum.split(ops, -count)

    middle_version = "20260115000000000"
    middle_digest = "abcdef0123456789abcdef0123456789"
    ModelHistory.record_model(middle_digest, Model.empty(), "0.5.0")

    recorded = %{
      @old_version => @old_digest,
      middle_version => middle_digest,
      @current_version => Model.digest()
    }

    applied = %{
      @old_version => minutes_ago(170),
      middle_version => minutes_ago(15),
      @current_version => minutes_ago(10)
    }

    migrations = [
      old,
      %{ops: middle_ops, version: middle_version},
      %{ops: last_ops, version: @current_version}
    ]

    split = %{History.build(recorded, migrations, applied) | data_model_digest: Model.digest()}
    :persistent_term.put({History, :history, Model.digest()}, {:ok, split})

    middle_digest
  end

  # Two files with the given ops run after the history's last one, the second leaving the model the last one
  # did.
  defp stand_same_model_again(ops, undoing_ops) do
    {:ok, history} = :persistent_term.get({History, :history, Model.digest()})

    between_version = "20260202000000000"
    between_digest = "abcdef0123456789abcdef0123456789"
    last_version = "20260203000000000"
    ModelHistory.record_model(between_digest, Model.empty(), "0.5.0")

    recorded = %{
      @old_version => @old_digest,
      @current_version => Model.digest(),
      between_version => between_digest,
      last_version => Model.digest()
    }

    applied = %{
      @old_version => minutes_ago(170),
      @current_version => minutes_ago(10),
      between_version => minutes_ago(8),
      last_version => minutes_ago(6)
    }

    migrations =
      Enum.concat(history.migrations, [
        %{ops: ops, version: between_version},
        %{ops: undoing_ops, version: last_version}
      ])

    stood = %{History.build(recorded, migrations, applied) | data_model_digest: Model.digest()}
    :persistent_term.put({History, :history, Model.digest()}, {:ok, stood})
  end

  defp record_under_earlier_model(replica_id, replacement_values \\ nil) do
    statement = """
    UPDATE "hologram_system"."write_batch"
    SET
      "translation" = jsonb_set("translation", '{data_model_digest}', '"earlier"'),
      "replacement_values" = coalesce($2::jsonb, "replacement_values")
    WHERE "replica_id" = $1
    """

    {:ok, %Postgrex.Result{num_rows: 1}} =
      Connection.query(statement, [Codec.encode(replica_id, :uuid), replacement_values])
  end

  defp recorded_writes(replica_id) do
    statement =
      ~s(SELECT "rejected_writes" FROM "hologram_system"."write_batch" WHERE "replica_id" = $1)

    {:ok, %Postgrex.Result{rows: [[writes]]}} =
      Connection.query(statement, [Codec.encode(replica_id, :uuid)])

    writes
  end
end
