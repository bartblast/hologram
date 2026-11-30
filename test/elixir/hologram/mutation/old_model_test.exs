defmodule Hologram.Mutation.OldModelTest do
  # async: false - the migration history is kept in persistent terms, shared by the whole node.
  use Hologram.Test.DatabaseCase, async: false

  import ExUnit.CaptureLog
  import Hologram.Mutation

  alias Hologram.Auth
  alias Hologram.Auth.RoleGrant
  alias Hologram.DB
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.EntityOperations
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Migration.History
  alias Hologram.Migration.Value
  alias Hologram.Mutation.Record
  alias Hologram.Runtime.Serializer
  alias Hologram.Server
  alias Hologram.Sync.Lens
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Entity.Module15, as: Tag
  alias Hologram.Test.Fixtures.Entity.Module26, as: Channel
  alias Hologram.Test.Fixtures.Entity.Module27, as: Topic
  alias Hologram.Test.Fixtures.Entity.Module53, as: Note
  alias Hologram.Test.Fixtures.Job.Module1, as: Job
  alias Hologram.Test.Fixtures.Mutation.Module6, as: Ticket
  alias Hologram.Test.Fixtures.Policy.Module2, as: Shared
  alias Hologram.Test.Fixtures.Policy.Module38, as: Room
  alias Hologram.Test.Fixtures.Policy.Module59, as: Task
  alias Hologram.Test.Fixtures.Policy.Module60, as: Label

  @old_hash "0ld"

  # The names a type renamed since had at the batch's point.
  @old_gone Hologram.Test.Fixtures.Entity.OldGone
  @old_job Hologram.Test.Fixtures.Job.OldJob
  @old_note Hologram.Test.Fixtures.Entity.OldNote
  @old_shared Hologram.Test.Fixtures.Policy.OldShared
  @old_ticket Hologram.Test.Fixtures.Mutation.OldTicket
  @old_version "20260101000000"
  @current_version "20260201000000"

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
         recorded \\ %{@old_version => @old_hash, @current_version => Model.hash()},
         deletes \\ {[], []}
       ) do
    {added, deleted} = deletes

    migrations = [
      %{
        ops: [
          %{op: :create_entity, entity: Label},
          %{op: :create_entity, entity: Task},
          %{op: :add_attribute, entity: Task, name: :stage, type: :string, opts: []},
          %{op: :add_attribute, entity: Task, name: :signed_by, type: :string, opts: []},
          %{op: :add_attribute, entity: Task, name: :tally, type: :integer, opts: []},
          %{op: :add_relationship, entity: Task, name: :tags, type: [Label], opts: []},
          %{op: :create_entity, entity: @old_shared},
          %{op: :add_attribute, entity: @old_shared, name: :public, type: :boolean, opts: []},
          %{op: :add_role, entity: @old_shared, name: :associate, opts: []},
          %{op: :create_entity, entity: @old_note},
          %{
            op: :add_attribute,
            entity: @old_note,
            name: :kind,
            type: :enum,
            opts: [values: [:ex, :y]]
          },
          %{op: :create_entity, entity: @old_job},
          %{op: :create_entity, entity: Tag},
          %{op: :create_entity, entity: @old_ticket},
          %{op: :add_attribute, entity: @old_ticket, name: :status, type: :string, opts: []},
          %{op: :add_relationship, entity: @old_ticket, name: :tags, type: [Tag], opts: []}
          | added
        ],
        version: @old_version
      },
      %{
        ops: [
          %{op: :rename_attribute, entity: Task, from: :stage, to: :phase},
          %{op: :rename_attribute, entity: Task, from: :signed_by, to: :signer},
          %{op: :rename_attribute, entity: Task, from: :tally, to: :count},
          %{op: :rename_relationship, entity: Task, from: :tags, to: :labels},
          %{op: :rename_entity, from: @old_shared, to: Shared},
          %{op: :rename_role, entity: Shared, from: :associate, to: :member},
          %{op: :rename_entity, from: @old_note, to: Note},
          %{op: :rename_enum_value, entity: Note, attribute: :kind, from: :ex, to: :x},
          %{op: :rename_entity, from: @old_job, to: Job},
          %{op: :rename_entity, from: @old_ticket, to: Ticket}
          | deleted
        ],
        version: @current_version
      }
    ]

    # Folding to the running model, as a consistent release's files do.
    history = %{History.build(recorded, migrations) | model_hash: Model.hash()}

    :persistent_term.put({History, :history, Model.hash()}, {:ok, history})
  end

  # The batch's point has a task and a ticket `memo` and a type since deleted, and the file after it
  # deletes them.
  defp stand_deletes do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_hash, @current_version => Model.hash()},
      {[
         %{op: :add_attribute, entity: Task, name: :memo, type: :string, opts: []},
         %{op: :add_attribute, entity: @old_ticket, name: :memo, type: :string, opts: []},
         %{op: :create_entity, entity: @old_gone}
       ],
       [
         %{op: :delete_attribute, entity: Task, name: :memo},
         %{op: :delete_attribute, entity: Ticket, name: :memo},
         %{op: :delete_entity, entity: @old_gone}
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
      "instance_id" => "i1",
      "replica_id" => Keyword.get(opts, :replica_id, Entity.generate_id()),
      "model_hash" => Keyword.get(opts, :model_hash, @old_hash),
      "seq" => 1,
      "writes" => writes
    }
  end

  defp rejected(index, reason) do
    {:ok,
     %{
       "reason" => Serializer.serialize!(reason),
       "status" => "rejected",
       "write" => index
     }}
  end

  # A grant on the given row as an old tab sends it: under the type and role labels its model had,
  # and the id those labels derive.
  defp old_grant(op, user_id, resource, role) do
    entity_type = Codec.encode_enum_value(@old_shared)
    role = Atom.to_string(role)

    %{
      "op" => op,
      "type" => inspect(RoleGrant),
      "id" => RoleGrant.derive_id_from_labels(user_id, entity_type, resource.id, role),
      "data" => %{
        "entity_id" => resource.id,
        "entity_type" => entity_type,
        "role" => role,
        "user_id" => user_id
      },
      "stamp" => System.os_time(:millisecond) * 1024
    }
  end

  defp server(user_id \\ nil), do: %Server{user_id: user_id}

  defp stamp_above(row) do
    highest =
      row.__meta__.revisions
      |> Map.values()
      |> Enum.max()

    max(System.os_time(:millisecond) * 1024, highest + 1)
  end

  defp update_write(row, data, opts \\ []) do
    %{
      "op" => "update",
      "type" => inspect(Task),
      "id" => row.id,
      "data" => data,
      "based_on" => Keyword.get(opts, :based_on),
      "stamp" => Keyword.get(opts, :stamp, stamp_above(row)),
      "was" => Keyword.get(opts, :was)
    }
  end

  test "lands an old update of a renamed attribute under its current name" do
    task = create_task()

    assert run(envelope([update_write(task, %{"stage" => "review"})]), server()) ==
             {:ok, %{"status" => "confirmed", "dropped" => %{}, "kept" => %{}}}

    assert EntityOperations.get(Task, task.id).phase == "review"
  end

  test "lands an old edge of a renamed relationship under its current name" do
    task = create_task()
    label = DB.create!(Label.new())

    edge = %{
      "op" => "add_relationship",
      "type" => inspect(Task),
      "id" => task.id,
      "relationship" => "tags",
      "target_id" => label.id
    }

    assert {:ok, %{"status" => "confirmed"}} = run(envelope([edge]), server())

    statement =
      ~s|SELECT count(*) FROM "hologram_data"."#{DB.join_table_name(Task, :labels)}" | <>
        ~s|WHERE "source_id" = $1 AND "target_id" = $2|

    params = [Codec.encode(task.id, :id), Codec.encode(label.id, :id)]

    assert {:ok, %Postgrex.Result{rows: [[1]]}} = Connection.query(statement, params)
  end

  test "carries the revision an old update was based on and its stamp to the renamed column" do
    task = create_task()
    newer = task.__meta__.revisions.phase + 1_000_000

    set_revisions(Task, task.id, %{"phase" => newer})

    write =
      update_write(task, %{"stage" => "review"}, based_on: %{"stage" => newer}, stamp: newer + 1)

    assert run(envelope([write]), server()) ==
             {:ok, %{"status" => "confirmed", "dropped" => %{}, "kept" => %{}}}

    row = EntityOperations.get(Task, task.id)

    assert row.phase == "review"
    assert row.__meta__.revisions.phase == newer + 1
  end

  # Settled 1: what stands goes back through the lens the old tab is served by.
  test "answers what an old update lost and what stands under the names it spelled them by" do
    task = create_task()
    seen = task.__meta__.revisions.phase
    newer = seen + 1_000_000

    set_revisions(Task, task.id, %{"phase" => newer})

    write =
      update_write(task, %{"stage" => "review"}, based_on: %{"stage" => seen}, stamp: newer - 1)

    assert {:ok, answer} = run(envelope([write]), server())

    assert answer["dropped"] == %{"0" => %{"stage" => "review"}}
    assert answer["kept"]["0"]["stage"] == "draft"
    assert answer["kept"]["0"]["$revisions"] == %{"stage" => newer}
    refute Map.has_key?(answer["kept"]["0"], "phase")

    assert EntityOperations.get(Task, task.id).phase == "draft"
  end

  test "lands an old create of a renamed type with a renamed enum value" do
    id = Entity.generate_id()

    write = %{
      "op" => "create",
      "type" => inspect(@old_note),
      "id" => id,
      "data" => %{"kind" => "ex", "title" => "old"},
      "stamp" => System.os_time(:millisecond) * 1024
    }

    assert run(envelope([write]), server()) ==
             {:ok, %{"status" => "confirmed", "dropped" => %{}, "kept" => %{}}}

    assert %Note{kind: :x, title: "old"} = EntityOperations.get(Note, id)
  end

  test "lands an old job create under its renamed job type" do
    user = create_user("old-job@example.com")
    id = Entity.generate_id()

    write = %{
      "op" => "create",
      "type" => inspect(@old_job),
      "id" => id,
      "data" => %{},
      "stamp" => System.os_time(:millisecond) * 1024
    }

    assert run(envelope([write]), server(user.id)) ==
             {:ok, %{"status" => "confirmed", "dropped" => %{}, "kept" => %{}}}

    assert %Job{status: :queued, actor_id: actor_id} = EntityOperations.get(Job, id)
    assert actor_id == user.id
  end

  test "lands an old grant under a renamed type and role, under the id its new labels derive" do
    member = create_user("old-grant-member@example.com")
    user = create_user("old-grant-user@example.com")
    resource = DB.create!(Shared.new())

    Auth.grant_role(member, :member, resource)

    write = old_grant("create", user.id, resource, :associate)

    assert run(envelope([write]), server(member.id)) ==
             {:ok, %{"status" => "confirmed", "dropped" => %{}, "kept" => %{}}}

    id = RoleGrant.derive_id(user.id, Shared, resource.id, :member)

    assert id != write["id"]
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

    assert EntityOperations.get(RoleGrant, id) != nil

    write = old_grant("delete", user.id, resource, :associate)

    assert {:ok, %{"status" => "confirmed"}} = run(envelope([write]), server(member.id))

    assert EntityOperations.get(RoleGrant, id) == nil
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
        "type" => inspect(@old_ticket),
        "id" => ticket.id,
        "data" => %{"status" => "closed"},
        "stamp" => stamp_above(ticket)
      },
      %{
        "op" => "add_relationship",
        "type" => inspect(@old_ticket),
        "id" => ticket.id,
        "relationship" => "tags",
        "target_id" => tag.id,
        "same_call" => true
      }
    ]

    assert run(envelope(writes), server()) ==
             {:ok, %{"status" => "confirmed", "dropped" => %{}, "kept" => %{}}}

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
                    "dropped" => %{},
                    "kept" => %{},
                    "left_out" => %{"0" => %{"memo" => "private words"}}
                  }}
      end)

    assert log =~ "left out memo of an older build's write to #{inspect(Task)}"
    refute log =~ "private words"

    assert EntityOperations.get(Task, task.id).phase == "review"

    # The record keeps what was left out with the answer.
    assert Record.find(raw["replica_id"], 1).result["left_out"] == %{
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
      update_write(task, %{"stage" => "review"}, based_on: %{"stage" => seen}, stamp: newer - 1)
    ]

    {{:ok, answer}, _log} = with_log(fn -> run(envelope(writes), server()) end)

    assert answer["dropped"] == %{"1" => %{"stage" => "review"}}
    # No lens serves a model a delete has passed, so what stands is left out.
    assert answer["kept"] == %{}
    assert answer["left_out"] == %{"0" => %{"memo" => "x"}}
  end

  test "refuses an old write of a deleted type and keeps the batch as it arrived" do
    stand_deletes()

    user = create_user("old-gone@example.com")
    task = create_task()

    create = %{
      "op" => "create",
      "type" => inspect(@old_gone),
      "id" => Entity.generate_id(),
      "data" => %{},
      "stamp" => System.os_time(:millisecond) * 1024
    }

    raw = envelope([update_write(task, %{"stage" => "review"}), create])

    assert run(raw, server(user.id)) == rejected(1, :deleted_type)
    assert record_envelope(raw["replica_id"]) == raw
    assert EntityOperations.get(Task, task.id).phase == "draft"

    # Answered the same from the record.
    assert run(raw, server(user.id)) == rejected(1, :deleted_type)
  end

  test "answers an old batch with a bad header as a bad request before refusing a deleted type" do
    stand_deletes()

    create = %{
      "op" => "create",
      "type" => inspect(@old_gone),
      "id" => Entity.generate_id(),
      "data" => %{},
      "stamp" => System.os_time(:millisecond) * 1024
    }

    raw =
      [create]
      |> envelope()
      |> Map.delete("instance_id")

    user = create_user("old-header@example.com")

    assert {:invalid, _message} = run(raw, server(user.id))
    assert Record.find(raw["replica_id"], 1) == nil
  end

  test "drops an old delete of a deleted type" do
    stand_deletes()

    task = create_task()

    delete = %{
      "op" => "delete",
      "type" => inspect(@old_gone),
      "id" => Entity.generate_id(),
      "stamp" => System.os_time(:millisecond) * 1024
    }

    assert run(envelope([delete, update_write(task, %{"stage" => "review"})]), server()) ==
             {:ok, %{"status" => "confirmed", "dropped" => %{}, "kept" => %{}}}

    assert EntityOperations.get(Task, task.id).phase == "review"
  end

  defp ticket_call(ticket, tag) do
    [
      %{
        "op" => "update",
        "type" => inspect(@old_ticket),
        "id" => ticket.id,
        "data" => %{"memo" => "x"},
        "stamp" => stamp_above(ticket)
      },
      %{
        "op" => "add_relationship",
        "type" => inspect(@old_ticket),
        "id" => ticket.id,
        "relationship" => "tags",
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
                "dropped" => %{},
                "kept" => %{},
                "left_out" => %{"0" => %{"memo" => "x"}}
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

    assert {:ok, %{"status" => "rejected", "write" => 1}} = result
    assert EntityOperations.get(Task, task.id).phase == "draft"
  end

  # The batch's point has a task `tally` held as text and a ticket `status` held as an enum, and
  # the file after it retypes them to the types they have now.
  defp stand_type_changes do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_hash, @current_version => Model.hash()},
      {[
         %{op: :change_attribute, entity: Task, name: :tally, changes: [type: :string]},
         %{
           op: :change_attribute,
           entity: @old_ticket,
           name: :status,
           changes: [type: :enum, values: [:open, :shut]]
         }
       ],
       [
         %{op: :change_attribute, entity: Task, name: :count, changes: [type: :integer]},
         %{op: :change_attribute, entity: Ticket, name: :status, changes: [type: :string]}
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
      "type" => inspect(@old_ticket),
      "id" => ticket.id,
      "data" => %{"status" => "shut"},
      "stamp" => stamp_above(ticket)
    }

    assert {:ok, %{"status" => "confirmed"}} = run(envelope([write]), server())
    assert EntityOperations.get(Ticket, ticket.id).status == "shut"
  end

  test "fills an old create's required value added since from the row its reference points at" do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_hash, @current_version => Model.hash()},
      {[
         %{op: :create_entity, entity: Channel},
         %{op: :add_attribute, entity: Channel, name: :name, type: :string, opts: []},
         %{op: :create_entity, entity: Topic},
         %{
           op: :add_attribute,
           entity: Topic,
           name: :code,
           type: :string,
           opts: [optional: true, unique: true]
         },
         %{
           op: :add_relationship,
           entity: Topic,
           name: :channel,
           type: Channel,
           opts: [optional: true, unique: true]
         }
       ],
       [
         %{
           op: :add_attribute,
           entity: Topic,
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
      "type" => inspect(Topic),
      "id" => id,
      "data" => %{"channel_id" => channel.id},
      "stamp" => System.os_time(:millisecond) * 1024
    }

    assert {:ok, %{"status" => "confirmed"}} = run(envelope([write]), server())
    assert EntityOperations.get(Topic, id).summary == "general"
  end

  test "merges an old update into a value added since from the value it carries and the one at rest" do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_hash, @current_version => Model.hash()},
      {[
         %{op: :add_attribute, entity: @old_note, name: :first, type: :string, opts: []},
         %{op: :add_attribute, entity: @old_note, name: :c, type: :string, opts: [optional: true]}
       ],
       [
         %{
           op: :add_attribute,
           entity: Note,
           line: 1,
           name: :title,
           type: :string,
           opts: [
             optional: true,
             backfill: %Value{term: {:concat, [name: [:first], value: " ", name: [:c]]}}
           ]
         },
         %{op: :delete_attribute, entity: Note, name: :first}
       ]}
    )

    note =
      %{c: "Lovelace"}
      |> Note.new()
      |> DB.create!()

    write = %{
      "op" => "update",
      "type" => inspect(@old_note),
      "id" => note.id,
      "data" => %{"first" => "Ada"},
      "stamp" => stamp_above(note)
    }

    assert {:ok, answer} = run(envelope([write]), server())
    assert answer["status"] == "confirmed"
    refute Map.has_key?(answer, "left_out")
    assert EntityOperations.get(Note, note.id).title == "Ada Lovelace"
  end

  # A backfill reading a system field the update doesn't carry.
  @doc false
  @spec dated(String.t(), DateTime.t()) :: String.t()
  def dated(first, created_at), do: "#{first} #{Date.to_iso8601(DateTime.to_date(created_at))}"

  test "merges an old update into a value added since from a system field at rest" do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_hash, @current_version => Model.hash()},
      {[%{op: :add_attribute, entity: @old_note, name: :first, type: :string, opts: []}],
       [
         %{
           op: :add_attribute,
           entity: Note,
           line: 1,
           name: :title,
           type: :string,
           opts: [
             optional: true,
             backfill: %Value{term: {:function, __MODULE__, :dated, [:first, :created_at]}}
           ]
         },
         %{op: :delete_attribute, entity: Note, name: :first}
       ]}
    )

    note =
      %{}
      |> Note.new()
      |> DB.create!()

    write = %{
      "op" => "update",
      "type" => inspect(@old_note),
      "id" => note.id,
      "data" => %{"first" => "Ada"},
      "stamp" => stamp_above(note)
    }

    assert {:ok, %{"status" => "confirmed"}} = run(envelope([write]), server())

    assert EntityOperations.get(Note, note.id).title ==
             dated("Ada", EntityOperations.get(Note, note.id).created_at)
  end

  test "leaves an old create whose fill reads through a malformed reference for the parse" do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_hash, @current_version => Model.hash()},
      {[
         %{op: :create_entity, entity: Channel},
         %{op: :add_attribute, entity: Channel, name: :name, type: :string, opts: []},
         %{op: :create_entity, entity: Topic},
         %{
           op: :add_relationship,
           entity: Topic,
           name: :channel,
           type: Channel,
           opts: [optional: true, unique: true]
         }
       ],
       [
         %{
           op: :add_attribute,
           entity: Topic,
           name: :code,
           type: :string,
           opts: [optional: true, unique: true]
         },
         %{
           op: :add_attribute,
           entity: Topic,
           line: 1,
           name: :summary,
           type: :string,
           opts: [backfill: %Value{term: {:name, [:channel, :name]}}]
         }
       ]}
    )

    write = %{
      "op" => "create",
      "type" => inspect(Topic),
      "id" => Entity.generate_id(),
      "data" => %{"channel_id" => "x-y"},
      "stamp" => System.os_time(:millisecond) * 1024
    }

    assert {:ok, %{"status" => "rejected", "write" => 0}} = run(envelope([write]), server())
  end

  @widened "tags"

  # The batch's point has a task's `tags` as a to-one, and the file after it widens it, renamed, to
  # the `labels` it has now.
  defp stand_widen do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_hash, @current_version => Model.hash()},
      {[%{op: :change_relationship, entity: Task, name: :tags, changes: [type: Label]}],
       [%{op: :change_relationship, entity: Task, name: :labels, changes: [type: [Label]]}]}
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
             {:ok, %{"status" => "confirmed", "dropped" => %{}, "kept" => %{}}}

    assert EntityOperations.get(Task, task.id).phase == "review"
    assert linked_label_ids(task.id) == Enum.sort([held.id, added.id])
  end

  test "lands an old update setting only a to-one widened since as a link" do
    stand_widen()

    task = create_task()
    label = DB.create!(Label.new())

    assert run(envelope([update_write(task, %{"tags_id" => label.id})]), server()) ==
             {:ok, %{"status" => "confirmed", "dropped" => %{}, "kept" => %{}}}

    assert linked_label_ids(task.id) == [label.id]
  end

  defp create_write(data) do
    %{
      "op" => "create",
      "type" => inspect(Task),
      "id" => Entity.generate_id(),
      "data" => data,
      "stamp" => System.os_time(:millisecond) * 1024
    }
  end

  defp delete_write(entity_type, row) do
    %{
      "op" => "delete",
      "type" => inspect(entity_type),
      "id" => row.id,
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
        was: %{"tags_id" => previous.id}
      )

    batch = envelope([write])
    answer = {:ok, %{"status" => "confirmed", "dropped" => %{}, "kept" => %{}}}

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

    write = update_write(task, %{"tags_id" => nil}, was: %{"tags_id" => label.id})

    assert run(envelope([write]), server()) ==
             {:ok, %{"status" => "confirmed", "dropped" => %{}, "kept" => %{}}}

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
      update_write(cleared, %{"tags_id" => nil}, was: %{"tags_id" => left.id}),
      update_write(moved, %{"tags_id" => target.id}, was: %{"tags_id" => left.id}),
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

    clear = update_write(task, %{"tags_id" => nil}, was: %{"tags_id" => label.id})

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
      update_write(task, %{"tags_id" => first.id}, was: %{"tags_id" => nil}),
      update_write(task, %{"tags_id" => second.id}, was: %{"tags_id" => first.id}),
      update_write(task, %{"tags_id" => second.id}, was: %{"tags_id" => second.id}),
      update_write(task, %{"tags_id" => last.id}, was: %{"tags_id" => second.id})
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

    write = update_write(task, %{"tags_id" => nil}, was: %{"tags_id" => stale.id})

    assert run(envelope([write]), server()) ==
             {:ok, %{"status" => "confirmed", "dropped" => %{}, "kept" => %{}}}

    assert linked_label_ids(task.id) == [newer.id]
  end

  test "leaves out an old update's clear of a to-one widened since not saying what it was" do
    stand_widen()

    task = create_task()
    label = DB.create!(Label.new())
    :ok = EntityOperations.add_relationship(Task, task.id, :labels, label.id)

    assert {:ok, %{"status" => "confirmed", "left_out" => %{"0" => %{"tags_id" => nil}}}} =
             run(envelope([update_write(task, %{"tags_id" => nil})]), server())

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
        based_on: %{"stage" => seen},
        stamp: newer - 1,
        was: %{"tags_id" => previous.id}
      )

    assert {:ok, %{"status" => "confirmed", "dropped" => %{"0" => %{"stage" => "review"}}}} =
             run(envelope([write]), server())

    assert EntityOperations.get(Task, task.id).phase == "draft"
    assert linked_label_ids(task.id) == [target.id]
  end

  test "judges the removal of an old update's previous target together with the rest of its call" do
    Lens.reset_cache()

    stand_history(
      %{@old_version => @old_hash, @current_version => Model.hash()},
      {[
         %{op: :create_entity, entity: Room},
         %{op: :add_relationship, entity: Room, name: :owner, type: Module14, opts: []},
         %{op: :add_relationship, entity: Room, name: :tags, type: Tag, opts: []}
       ], [%{op: :change_relationship, entity: Room, name: :tags, changes: [type: [Tag]]}]}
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
        was: %{"owner_id" => owner.id, "tags_id" => tag.id}
      )
      | "type" => inspect(Room)
    }

    assert {:ok, %{"status" => "rejected", "write" => 0}} =
             run(envelope([write]), server(heir.id))

    assert {:ok, %{"status" => "confirmed"}} = run(envelope([write]), server(owner.id))

    assert EntityOperations.get(Room, room.id).owner_id == heir.id
    assert linked_ids(Room, :tags, room.id) == []
  end

  test "answers nothing left out for an old create not setting a to-one widened since" do
    stand_widen()

    write = create_write(%{"stage" => "draft", "tags_id" => nil})

    refute capture_log(fn ->
             assert {:ok, answer} = run(envelope([write]), server())
             refute Map.has_key?(answer, "left_out")
           end) =~ "tags_id"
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

    assert {:ok, %{"status" => "rejected", "write" => 1}} = run(envelope(writes), server())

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

    assert {:ok, %{"status" => "rejected", "write" => 1}} = run(envelope(writes), server())
  end

  test "refuses a malformed reference of a to-one widened since, naming the field it was set by" do
    stand_widen()

    task = create_task()

    writes = [
      update_write(task, %{"tags_id" => "nope"}),
      update_write(task, %{"tags_id" => nil}, was: %{"tags_id" => "nope"})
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

    for was <- [5, "nope", %{"tags_id" => 5}, %{"stage" => "x"}, %{"nope" => nil}] do
      write = update_write(task, %{"stage" => "review", "tags_id" => nil}, was: was)

      assert {:ok, %{"status" => "rejected", "reason" => reason, "write" => 0}} =
               run(envelope([write]), server())

      assert reason =~ "untranslatable"
    end

    assert EntityOperations.get(Task, task.id).phase == "draft"
  end

  test "still refuses a batch built against a model the history can't place" do
    replica_id = Entity.generate_id()
    task = create_task()

    raw =
      envelope([update_write(task, %{"phase" => "x"})],
        replica_id: replica_id,
        model_hash: "other"
      )

    assert run(raw, server()) == rejected(nil, :stale_build)
    assert Record.find(replica_id, 1) == nil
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

    assert {:ok, %{"status" => "rejected", "write" => 0}} =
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
      update_write(task, %{"stage" => "review"}, based_on: %{"stage" => seen}, stamp: newer - 1)

    batch = envelope([write])

    assert {:ok, %{"dropped" => %{"0" => _lost}}} = first = run(batch, server())

    # The record keeps the answer as the rewritten writes got it.
    assert %{"dropped" => %{"0" => %{"phase" => "review"}}} =
             Record.find(batch["replica_id"], 1).result

    assert run(batch, server()) == first
  end

  test "answers a resent old batch from its record after a further deploy" do
    task = create_task()
    batch = envelope([update_write(task, %{"stage" => "review"})])

    assert {:ok, %{"status" => "confirmed"}} = first = run(batch, server())

    DB.update!(Task, task.id, %{phase: "moved on"})

    # The history no longer places the batch's model.
    Lens.reset_cache()
    stand_history(%{@current_version => Model.hash()})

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
      update_write(task, %{"stage" => "review"}, based_on: %{"stage" => seen}, stamp: newer - 1)

    batch = envelope([write])

    assert {:ok, %{"kept" => %{"0" => _row}} = first} = run(batch, server())

    record_under_earlier_model(batch["replica_id"])

    assert run(batch, server()) == {:ok, %{first | "kept" => %{}}}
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
      update_write(task, %{"stage" => "review"}, based_on: %{"stage" => seen}, stamp: newer - 1)

    batch = envelope([write])

    assert {:ok, %{"kept" => %{"0" => _row}}} = run(batch, server())

    record_under_earlier_model(batch["replica_id"])

    current = %{
      batch
      | "model_hash" => Model.hash(),
        "writes" => [
          %{write | "data" => %{"phase" => "review"}, "based_on" => %{"phase" => seen}}
        ]
    }

    assert {:ok, %{"status" => "confirmed", "kept" => kept}} = run(current, server())
    assert kept == %{}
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
      "type" => inspect(RoleGrant),
      "id" => id,
      "data" => %{
        "entity_id" => resource.id,
        "entity_type" => inspect(Shared),
        "role" => "member",
        "user_id" => user.id
      },
      "stamp" => System.os_time(:millisecond) * 1024
    }

    # Answered by a node running the model the batch was built against: the grant is held already.
    batch = envelope([write], model_hash: Model.hash())

    assert {:ok, %{"kept" => %{"0" => %{"id" => ^id}}}} = run(batch, server(member.id))

    Auth.revoke_role(user, :member, resource)

    assert {:ok, %{"kept" => %{"0" => %{"$withheld" => true}}}} =
             run(%{batch | "model_hash" => @old_hash}, server(member.id))
  end

  test "answers a grant made again since for a resent old revocation its own model recorded" do
    member = create_user("native-revoke-member@example.com")
    user = create_user("native-revoke-user@example.com")
    resource = DB.create!(Shared.new())

    Auth.grant_role(member, :member, resource)
    Auth.grant_role(user, :member, resource)

    id = RoleGrant.derive_id(user.id, Shared, resource.id, :member)

    write = %{
      "op" => "delete",
      "type" => inspect(RoleGrant),
      "id" => id,
      "data" => %{
        "entity_id" => resource.id,
        "entity_type" => inspect(Shared),
        "role" => "member",
        "user_id" => user.id
      },
      "stamp" => System.os_time(:millisecond) * 1024
    }

    # Answered by a node running the model the batch was built against.
    batch = envelope([write], model_hash: Model.hash())

    assert {:ok, %{"status" => "confirmed", "kept" => kept}} = run(batch, server(member.id))
    assert kept == %{}
    assert EntityOperations.get(RoleGrant, id) == nil

    Auth.grant_role(user, :member, resource)

    # The resend as the old tab spells it: under the labels its model had and the id they derive.
    resend = %{
      batch
      | "model_hash" => @old_hash,
        "writes" => [old_grant("delete", user.id, resource, :associate)]
    }

    assert {:ok, %{"kept" => %{"0" => row}}} = run(resend, server(member.id))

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

    assert run(batch, server()) == {:ok, %{first | "kept" => %{"0" => %{"$withheld" => true}}}}
  end

  test "refuses an old batch resent by another session" do
    task = create_task()
    batch = envelope([update_write(task, %{"stage" => "review"})])

    assert {:ok, %{"status" => "confirmed"}} = run(batch, server())

    assert run(batch, server(Entity.generate_id())) == rejected(nil, :forged_client)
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
    assert record_envelope(raw["replica_id"]) == raw

    # A history that no longer places the batch's model, so only the record can answer the same.
    Lens.reset_cache()
    stand_history(%{@current_version => Model.hash()})

    assert run(raw, server(user.id)) ==
             rejected(1, {:untranslatable, ~s(write 1: "phase" is not a valid string)})
  end

  defp record_under_earlier_model(replica_id, kept \\ nil) do
    statement = """
    UPDATE "hologram_system"."mutation"
    SET "result" = jsonb_set(
      jsonb_set("result", '{$translation,model_hash}', '"earlier"'),
      '{kept}',
      coalesce($2::jsonb, "result"->'kept')
    )
    WHERE "replica_id" = $1
    """

    {:ok, %Postgrex.Result{num_rows: 1}} = Connection.query(statement, [replica_id, kept])
  end

  defp record_envelope(replica_id) do
    statement = ~s(SELECT "envelope" FROM "hologram_system"."mutation" WHERE "replica_id" = $1)

    {:ok, %Postgrex.Result{rows: [[envelope]]}} = Connection.query(statement, [replica_id])

    envelope
  end
end
