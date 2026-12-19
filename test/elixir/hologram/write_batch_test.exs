defmodule Hologram.WriteBatchTest do
  use Hologram.Test.FixtureDatabaseCase, async: true

  import Hologram.WriteBatch

  alias Hologram.Auth
  alias Hologram.Auth.Context
  alias Hologram.Auth.RoleGrant
  alias Hologram.DB
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.EntityOperations
  alias Hologram.DB.Mapper
  alias Hologram.DB.Oplog
  alias Hologram.Entity
  alias Hologram.Entity.Metadata
  alias Hologram.Entity.Model
  alias Hologram.Entity.Validator
  alias Hologram.Job
  alias Hologram.Runtime.Serializer
  alias Hologram.Server
  alias Hologram.Sync.Cursor
  alias Hologram.Sync.FinalSeq
  alias Hologram.Test.Fixtures.Entity.Module1
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Entity.Module15
  alias Hologram.Test.Fixtures.Entity.Module16
  alias Hologram.Test.Fixtures.Entity.Module19
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Entity.Module20
  alias Hologram.Test.Fixtures.Entity.Module26
  alias Hologram.Test.Fixtures.Entity.Module27
  alias Hologram.Test.Fixtures.Entity.Module3
  alias Hologram.Test.Fixtures.Entity.Module53
  alias Hologram.Test.Fixtures.Job.Module1, as: JobModule1
  alias Hologram.Test.Fixtures.Job.Module4, as: JobModule4
  alias Hologram.Test.Fixtures.Job.Module5, as: JobModule5
  alias Hologram.Test.Fixtures.Job.Module7, as: JobModule7
  alias Hologram.Test.Fixtures.Policy.Module2, as: PolicyModule2
  alias Hologram.Test.Fixtures.Policy.Module38, as: Channel
  alias Hologram.Test.Fixtures.Policy.Module58, as: ChangedProject
  alias Hologram.Test.Fixtures.Policy.Module59, as: ChangedTask
  alias Hologram.Test.Fixtures.Policy.Module60, as: Label
  alias Hologram.Test.Fixtures.Policy.Module70, as: Labelled
  alias Hologram.Test.Fixtures.WriteBatch.Module1, as: WriteBatchModule1
  alias Hologram.Test.Fixtures.WriteBatch.Module12, as: WriteBatchModule12
  alias Hologram.Test.Fixtures.WriteBatch.Module14, as: Project
  alias Hologram.Test.Fixtures.WriteBatch.Module15, as: Todo
  alias Hologram.Test.Fixtures.WriteBatch.Module16, as: Subtask
  alias Hologram.Test.Fixtures.WriteBatch.Module17, as: Board
  alias Hologram.Test.Fixtures.WriteBatch.Module18, as: Note
  alias Hologram.Test.Fixtures.WriteBatch.Module2, as: WriteBatchModule2
  alias Hologram.Test.Fixtures.WriteBatch.Module3, as: WriteBatchModule3
  alias Hologram.Test.Fixtures.WriteBatch.Module4, as: WriteBatchModule4
  alias Hologram.Test.Fixtures.WriteBatch.Module5, as: WriteBatchModule5
  alias Hologram.Test.Fixtures.WriteBatch.Module6, as: WriteBatchModule6
  alias Hologram.Test.Fixtures.WriteBatch.Module7, as: WriteBatchModule7
  alias Hologram.WriteBatch.Record

  # A repeated grant by a type-wide holder, already answered once, for a test to change the store
  # before sending the batch again.
  defp answered_repeat do
    %{holder: holder, write: write} = context = repeated_grant()
    batch = envelope([write])

    {:ok, %{"status" => "confirmed", "replacement_values" => %{"0" => %{"id" => _id}}}} =
      run(batch, server(holder.id))

    Map.put(context, :batch, batch)
  end

  # A row whose author is the given user, whose writes `when: author_id == user_id()` grants that
  # user - write rules that need no role grant, on a multi-column type.
  defp create_authored(user, values) do
    values
    |> Keyword.put(:author_id, user.id)
    |> WriteBatchModule1.new()
    |> DB.create!()
  end

  # What a client holding this row would send as `base_revisions` - its whole revisions map, keyed
  # the way the wire keys it. A delete touches every column, so it carries all of them.
  defp base_revisions(row) do
    Map.new(row.__meta__.revisions, fn {name, revision} -> {Atom.to_string(name), revision} end)
  end

  defp cancel_write(%job_type{id: id}) do
    %{"op" => "cancel", "entity_type" => inspect(job_type), "entity_id" => id}
  end

  # What a cancel of the given job is answered with, as its row stands.
  defp cancel_answer(%{__meta__: %{revisions: revisions}} = row) do
    %{
      "$revisions" => %{"ended_at" => revisions.ended_at, "status" => revisions.status},
      "ended_at" => Codec.encode_wire(row.ended_at, :datetime),
      "status" => Atom.to_string(row.status)
    }
  end

  # A job its rules let the given user, and nobody else, read and cancel.
  defp create_cancellable_job(user, changes \\ %{}) do
    job = Context.with_actor(user.id, fn -> Job.create!(JobModule5) end)

    if changes != %{}, do: :ok = EntityOperations.update(JobModule5, job.id, changes)

    job
  end

  defp count_edges(entity_type, relationship, source_id, target_id) do
    statement =
      ~s|SELECT count(*) FROM "hologram_data"."#{DB.join_table_name(entity_type, relationship)}" | <>
        ~s|WHERE "source_id" = $1 AND "target_id" = $2|

    {:ok, %Postgrex.Result{rows: [[count]]}} =
      Connection.query(statement, [
        Codec.encode(source_id, :id),
        Codec.encode(target_id, :id)
      ])

    count
  end

  defp create_shared do
    DB.create!(PolicyModule2.new())
  end

  defp create_source do
    DB.create!(Module16.new())
  end

  # A queued job of the given user, with a value for its app's own field.
  defp create_job(user) do
    Context.with_actor(user.id, fn -> Job.create!(JobModule4, label: "a") end)
  end

  # A row WriteBatch.Module6's rule lets anyone update while it's open and holds no locked tag.
  defp create_ticket(status) do
    [status: status]
    |> WriteBatchModule6.new()
    |> DB.create!()
  end

  defp create_tag(label) do
    %{label: label, token: "t"}
    |> Module15.new()
    |> DB.create!()
  end

  defp create_target do
    %{token: "t"}
    |> Module15.new()
    |> DB.create!()
  end

  defp create_user(email) do
    %{email: email}
    |> Module14.new()
    |> DB.create!()
  end

  defp create_write(entity_type, id, new_data, opts \\ []) do
    %{
      "op" => "create",
      "entity_type" => inspect(entity_type),
      "entity_id" => id,
      "new_data" => new_data,
      "stamp" => Keyword.get(opts, :stamp, stamp())
    }
  end

  defp delete_write(entity_type, id, opts \\ []) do
    %{
      "op" => "delete",
      "entity_type" => inspect(entity_type),
      "entity_id" => id,
      "old_data" => Keyword.get(opts, :old_data),
      "base_revisions" => Keyword.get(opts, :base_revisions),
      "stamp" => Keyword.get(opts, :stamp, stamp())
    }
  end

  defp edge_write(op, entity_type, id, relationship, target_id, opts \\ []) do
    %{
      "op" => op,
      "entity_type" => inspect(entity_type),
      "entity_id" => id,
      "relationship" => relationship,
      "stamp" => Keyword.get(opts, :stamp, stamp()),
      "target_id" => target_id
    }
  end

  defp envelope(writes, opts \\ []) do
    raw = %{
      "batch_id" => Entity.generate_id(),
      "instance_id" => "i1",
      "replica_id" => Keyword.get(opts, :replica_id, UUID.uuid4()),
      "data_model_digest" => Keyword.get(opts, :data_model_digest, Model.digest()),
      "seq" => Keyword.get(opts, :seq, 1),
      "writes" => writes
    }

    Enum.reduce([copy: "copy", answered_through: "answered_through"], raw, fn {key, field}, acc ->
      case Keyword.fetch(opts, key) do
        {:ok, value} -> Map.put(acc, field, value)
        :error -> acc
      end
    end)
  end

  # The cursor of a client whose copy stands at the log's last entry, under the given digest of the
  # sync tokens.
  defp copy_cursor(sync_tokens_digest \\ Oplog.sync_tokens_digest()) do
    last_serial = Oplog.last_serial()
    {entry, _run} = Oplog.last_entry_through(last_serial)

    entry
    |> Oplog.place()
    |> Cursor.encode(sync_tokens_digest, "0", "0", 0)
  end

  # A delete of the given row by a client that holds it as it stands, with the given stamp.
  defp seen_delete(%entity_type{} = row, stamp) do
    delete_write(entity_type, row.id, base_revisions: base_revisions(row), stamp: stamp)
  end

  defp create_project(values \\ %{}) do
    values
    |> Project.new()
    |> DB.create!()
  end

  defp create_task(project) do
    %{project_id: project.id}
    |> Todo.new()
    |> DB.create!()
  end

  # The data of a Module53 create whose keys the given values leave unique, as keyed/2 fills them.
  defp keyed_data(values) do
    entity = keyed(Module53, values)

    %{
      "a" => entity.a,
      "b" => entity.b,
      "c" => entity.c,
      "d" => entity.d,
      "e" => entity.e,
      "held_at" => Codec.encode_wire(entity.held_at, :datetime),
      "slug" => entity.slug
    }
  end

  # Scoped to one batch by its own replica: the oplog is shared, and what these ask about is
  # the effects of the batch under test rather than everything the table happens to hold.
  defp oplog_rows(replica_id) do
    statement = """
    SELECT "op", "entity_type", "entity_id", "actor_id", "authority", "replica_id",
           "write_batch_seq"
    FROM "hologram_system"."oplog"
    WHERE "replica_id" = $1
    ORDER BY "seq"
    """

    {:ok, %Postgrex.Result{rows: rows}} =
      Connection.query(statement, [Codec.encode(replica_id, :uuid)])

    Enum.map(rows, fn [
                        op,
                        entity_type,
                        entity_id,
                        actor_id,
                        authority,
                        replica_id,
                        write_batch_seq
                      ] ->
      %{
        actor_id: Codec.decode(actor_id, :id),
        authority: authority,
        entity_id: Codec.decode(entity_id, :id),
        entity_type: entity_type,
        op: op,
        replica_id: Codec.decode(replica_id, :uuid),
        write_batch_seq: write_batch_seq
      }
    end)
  end

  # The times of the log's entries for the given row, in order, as {op, written_at, server_written_at}.
  defp effect_times(id) do
    statement =
      ~s|SELECT "op", "written_at", "server_written_at" FROM "hologram_system"."oplog" | <>
        ~s|WHERE "entity_id" = $1 ORDER BY "seq"|

    {:ok, %Postgrex.Result{rows: rows}} = Connection.query(statement, [Codec.encode(id, :id)])

    Enum.map(rows, &List.to_tuple/1)
  end

  defp grant_id(user_id, resource, role) do
    RoleGrant.derive_id(user_id, resource.__struct__, resource.id, role)
  end

  # Revokes the given grant and makes it again, a second after the first one. The wall clock alone
  # will not do: it may not have moved between the two grants. The stored revisions stay as the second
  # grant left them.
  defp grant_again(first_row, user, resource, role) do
    Auth.revoke_role(user, role, resource)
    Auth.grant_role(user, role, resource)

    {:ok, %Postgrex.Result{num_rows: 1}} =
      Connection.query(
        ~s|UPDATE "hologram_data"."#{Mapper.table_name(RoleGrant)}" | <>
          ~s|SET "created_at" = $1 WHERE "id" = $2|,
        [DateTime.add(first_row.created_at, 1, :second), Codec.encode(first_row.id, :id)]
      )

    :ok
  end

  # A grant as a browser sends it: the id derived from the grant, no claim (the parser refuses
  # one), and a granter of the client's own choosing - which the server overwrites.
  defp grant_write(user_id, resource, role, opts \\ []) do
    entity_type = resource.__struct__

    new_data = %{
      "granted_by_id" => Keyword.get(opts, :granted_by_id, user_id),
      "entity_id" => resource.id,
      "entity_type" => Codec.encode_enum_value(entity_type),
      "role" => Atom.to_string(role),
      "user_id" => user_id
    }

    id = RoleGrant.derive_id(user_id, entity_type, resource.id, role)

    create_write(RoleGrant, id, new_data, Keyword.delete(opts, :granted_by_id))
  end

  # A grant someone else made on a row, and the same grant as a holder of the role on the whole
  # type would send it again.
  defp repeated_grant do
    holder = create_user("repeat-holder@example.com")
    granter = create_user("repeat-granter@example.com")
    user = create_user("repeat-grantee@example.com")
    resource = create_shared()

    Auth.grant_role(holder, :member, PolicyModule2)
    Auth.grant_role(granter, :member, resource)

    Context.with_actor(granter.id, fn ->
      Auth.grant_role(user, :member, resource)
    end)

    %{
      granter: granter,
      holder: holder,
      resource: resource,
      user: user,
      write: grant_write(user.id, resource, :member)
    }
  end

  # A create anyone may make: WriteBatch.Module2 grants it for a public row.
  defp public_write(id, opts \\ []) do
    create_write(WriteBatchModule2, id, %{"public" => true}, opts)
  end

  # A revocation as a browser sends it: the grant it revokes, under the id derived from it.
  defp revocation_write(user_id, resource, role, opts \\ []) do
    entity_type = resource.__struct__

    old_data = %{
      "entity_id" => resource.id,
      "entity_type" => Codec.encode_enum_value(entity_type),
      "role" => Atom.to_string(role),
      "user_id" => user_id
    }

    id = RoleGrant.derive_id(user_id, entity_type, resource.id, role)

    delete_write(RoleGrant, id, Keyword.put(opts, :old_data, old_data))
  end

  # What is recorded under the pair, whichever batch it is - the id is one no batch has.
  defp record(replica_id, seq), do: Record.find(replica_id, seq, Entity.generate_id())

  # The writes the record kept for a refusal, or nil when it kept none.
  defp recorded_writes(replica_id, seq) do
    statement = """
    SELECT "rejected_writes" FROM "hologram_system"."write_batch"
    WHERE "replica_id" = $1 AND "seq" = $2
    """

    {:ok, %Postgrex.Result{rows: rows}} =
      Connection.query(statement, [Codec.encode(replica_id, :uuid), seq])

    case rows do
      [[writes]] -> writes
      [] -> nil
    end
  end

  # What a refusal answers, spelled as the wire carries it.
  defp rejected(index, reason) do
    {:ok,
     %{
       "rejection_reason" => Serializer.serialize!(reason),
       "rejection_write_index" => index,
       "status" => "rejected"
     }}
  end

  # Marks the entry as part of the call the entry before it came from.
  defp same_call(entry), do: Map.put(entry, "same_call", true)

  defp server(user_id \\ nil), do: %Server{user_id: user_id}

  defp update_write(entity_type, id, new_data, opts \\ []) do
    base = %{
      "op" => "update",
      "entity_type" => inspect(entity_type),
      "entity_id" => id,
      "base_revisions" => Keyword.get(opts, :base_revisions),
      "stamp" => Keyword.get(opts, :stamp, stamp())
    }

    with_new_data = if new_data, do: Map.put(base, "new_data", new_data), else: base

    case Keyword.get(opts, :attribute_ops) do
      nil -> with_new_data
      attribute_ops -> Map.put(with_new_data, "attribute_ops", attribute_ops)
    end
  end

  # Deletes the given row and creates it again under its id, a second after the first one.
  defp create_again(first_row) do
    :ok = EntityOperations.delete(WriteBatchModule1, first_row.id)

    stamp = DateTime.to_unix(first_row.created_at, :microsecond) + 1_000_000

    {:ok, second_row} =
      EntityOperations.create(%{first_row | __meta__: %Metadata{stamp: stamp}})

    second_row
  end

  # A counter row anyone may update or delete - Module20's allow lines are bare, so its writes are
  # granted with or without an actor, which is what an increment test needs and no other
  # fixture offers.
  defp create_counter(count) do
    %{count: count}
    |> Module20.new()
    |> DB.create!()
  end

  # A stamp from the wall clock, for a write against a row this test did NOT just create. For one
  # that did, use stamp_above/1: the wall clock can be coarse (Windows ticks it about every 16 ms),
  # so its stamp can equal the revisions of a row written moments ago - and the merge compares
  # against those whether or not the write carries base_revisions.
  defp stamp, do: System.os_time(:microsecond)

  # A stamp above every revision the row holds. The wall clock alone will not do: it may not have
  # moved since the row was written, and an update raises a revision past it - and the applier
  # refuses a stamp that is not above the revisions its own write says it was based on.
  defp stamp_above(row) do
    highest =
      row.__meta__.revisions
      |> Map.values()
      |> Enum.max()

    max(stamp(), highest + 1)
  end

  # What the row's $revisions column holds, by column name.
  defp stored_revisions(entity_type, id) do
    {:ok, %Postgrex.Result{rows: [[revisions]]}} =
      Connection.query(
        ~s|SELECT "$revisions" FROM "hologram_data"."#{Mapper.table_name(entity_type)}" | <>
          ~s|WHERE "id" = $1|,
        [Codec.encode(id, :id)]
      )

    revisions
  end

  # What a delete of a user answers, at the given place in its batch.
  defp user_delete_rejected(index) do
    rejected(index, %Hologram.AccessDeniedError{message: Validator.user_delete_message(Module14)})
  end

  describe "run/2" do
    test "applies a create and answers confirmed" do
      id = Entity.generate_id()

      assert run(envelope([public_write(id)]), server()) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{},
                  "replacement_values" => %{}
                }}

      assert EntityOperations.get(WriteBatchModule2, id).public == true
    end

    test "applies every write of a batch" do
      first_id = Entity.generate_id()
      second_id = Entity.generate_id()

      writes = [public_write(first_id), public_write(second_id)]

      assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes), server())

      assert EntityOperations.get(WriteBatchModule2, first_id) != nil
      assert EntityOperations.get(WriteBatchModule2, second_id) != nil
    end

    test "stores the writer's stamp as every column's revision" do
      id = Entity.generate_id()
      writer_stamp = stamp()

      run(envelope([public_write(id, stamp: writer_stamp)]), server())

      assert EntityOperations.get(WriteBatchModule2, id).__meta__.revisions == %{
               public: writer_stamp
             }
    end

    # Written offline months ago and arriving now: the writer's pair says when it was made, the
    # server's pair when it got here - which is what tells everyone else it is new.
    test "files a create written earlier under its writer's time and its arrival" do
      id = Entity.generate_id()
      written_at = ~U[2026-01-15 10:30:00.123456Z]
      writer_stamp = DateTime.to_unix(written_at, :microsecond)

      run(envelope([public_write(id, stamp: writer_stamp)]), server())

      row = EntityOperations.get(WriteBatchModule2, id)

      assert row.created_at == written_at
      assert row.updated_at == written_at
      assert DateTime.compare(row.server_created_at, row.created_at) == :gt
      assert row.server_updated_at == row.server_created_at
    end

    test "records the batch on the effect it wrote" do
      id = Entity.generate_id()
      replica_id = UUID.uuid4()

      run(envelope([public_write(id)], replica_id: replica_id, seq: 7), server())

      assert [%{entity_id: ^id, replica_id: ^replica_id, write_batch_seq: 7}] =
               oplog_rows(replica_id)
    end

    test "records the acting user on the effect" do
      user = create_user("publisher@example.com")
      id = Entity.generate_id()
      replica_id = UUID.uuid4()

      assert {:ok, %{"status" => "confirmed"}} =
               run(envelope([public_write(id)], replica_id: replica_id), server(user.id))

      assert [%{actor_id: actor_id}] = oplog_rows(replica_id)
      assert actor_id == user.id
    end

    test "records the rules as the authority of a user's create, update and delete" do
      user = create_user("rules-authority@example.com")
      created_id = Entity.generate_id()
      updated_row = create_authored(user, priority: 5)
      deleted_row = create_authored(user, priority: 5)
      replica_id = UUID.uuid4()

      writes = [
        create_write(WriteBatchModule1, created_id, %{"author_id" => user.id}),
        update_write(WriteBatchModule1, updated_row.id, %{"priority" => 9},
          base_revisions: base_revisions(updated_row),
          stamp: stamp_above(updated_row)
        ),
        delete_write(WriteBatchModule1, deleted_row.id,
          base_revisions: base_revisions(deleted_row),
          stamp: stamp_above(deleted_row)
        )
      ]

      assert {:ok, %{"status" => "confirmed", "overridden_values" => overridden_values}} =
               run(envelope(writes, replica_id: replica_id), server(user.id))

      assert overridden_values == %{}

      # The create's creator grant is recorded under an authority of its own.
      rows =
        replica_id
        |> oplog_rows()
        |> Enum.reject(&(&1.entity_type == "Hologram.Auth.RoleGrant"))

      assert Enum.map(rows, &{&1.op, &1.entity_id, &1.authority, &1.actor_id}) == [
               {"create", created_id, "rules", user.id},
               {"update", updated_row.id, "rules", user.id},
               {"delete", deleted_row.id, "rules", user.id}
             ]
    end

    test "records the rules as the authority of a user's grant and revocation" do
      member = create_user("rules-authority-member@example.com")
      granted = create_user("rules-authority-granted@example.com")
      revoked = create_user("rules-authority-revoked@example.com")
      resource = create_shared()
      replica_id = UUID.uuid4()

      Auth.grant_role(member, :member, resource)
      Auth.grant_role(revoked, :member, resource)

      row = EntityOperations.get(RoleGrant, grant_id(revoked.id, resource, :member))

      writes = [
        grant_write(granted.id, resource, :member),
        revocation_write(revoked.id, resource, :member,
          base_revisions: base_revisions(row),
          stamp: stamp_above(row)
        )
      ]

      assert {:ok, %{"status" => "confirmed", "overridden_values" => overridden_values}} =
               run(envelope(writes, replica_id: replica_id), server(member.id))

      assert overridden_values == %{}

      rows = oplog_rows(replica_id)

      assert Enum.map(rows, &{&1.op, &1.entity_id, &1.authority, &1.actor_id}) == [
               {"create", grant_id(granted.id, resource, :member), "rules", member.id},
               {"delete", row.id, "rules", member.id}
             ]
    end

    # The create makes the creator's grant itself, so only once it's revoked does the batch's own
    # grant write a row. The revocation's stamp is ahead of the clock the create's grant is stamped
    # from, so the revocation wins.
    test "records the creator's grant as the authority of a grant beside its create" do
      user = create_user("creator-authority@example.com")
      entity = %WriteBatchModule1{id: Entity.generate_id()}
      grant_id = grant_id(user.id, entity, :maintainer)
      replica_id = UUID.uuid4()
      a_minute_ahead = (System.os_time(:millisecond) + 60_000) * 1000

      writes = [
        create_write(WriteBatchModule1, entity.id, %{"author_id" => user.id}),
        revocation_write(user.id, entity, :maintainer, stamp: a_minute_ahead),
        grant_write(user.id, entity, :maintainer)
      ]

      assert {:ok, %{"status" => "confirmed"}} =
               run(envelope(writes, replica_id: replica_id), server(user.id))

      grants =
        replica_id
        |> oplog_rows()
        |> Enum.filter(&(&1.entity_type == "Hologram.Auth.RoleGrant"))

      assert Enum.map(grants, &{&1.op, &1.entity_id, &1.authority, &1.actor_id}) == [
               {"create", grant_id, "creator_grant", user.id},
               {"delete", grant_id, "rules", user.id},
               {"create", grant_id, "creator_grant", user.id}
             ]
    end

    test "records the rules as the authority of a visitor's create" do
      id = Entity.generate_id()
      replica_id = UUID.uuid4()

      assert {:ok, %{"status" => "confirmed"}} =
               run(envelope([public_write(id)], replica_id: replica_id), server())

      assert [%{actor_id: nil, authority: "rules", entity_id: ^id, op: "create"}] =
               oplog_rows(replica_id)
    end

    test "records the applied batch" do
      replica_id = UUID.uuid4()

      run(
        envelope([public_write(Entity.generate_id())], replica_id: replica_id, seq: 3),
        server()
      )

      assert record(replica_id, 3).result ==
               %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}
    end

    test "answers a repeated batch from the record without applying it again" do
      batch = envelope([public_write(Entity.generate_id())])

      assert {:ok, %{"status" => "confirmed"} = answer} = run(batch, server())
      assert run(batch, server()) == {:ok, answer}

      assert length(oplog_rows(batch["replica_id"])) == 1
    end

    test "answers a batch resent under another replica and number from its record" do
      row = create_counter(10)

      batch =
        envelope([
          update_write(Module20, row.id, nil, attribute_ops: %{"count" => %{"increment" => 1}})
        ])

      resent = %{batch | "replica_id" => UUID.uuid4(), "seq" => 7}

      assert {:ok, %{"status" => "confirmed"} = answer} = run(batch, server())
      assert run(resent, server()) == {:ok, Map.put(answer, "other_replica", true)}

      assert EntityOperations.get(Module20, row.id).count == 11
      assert record(resent["replica_id"], 7) == nil
      assert Record.highest_confirmed_seq(resent["replica_id"]) == nil
    end

    test "answers a signed-in user's batch resent under another replica from its record" do
      user = create_user("moved-replica@example.com")
      row = create_counter(10)

      batch =
        envelope([
          update_write(Module20, row.id, nil, attribute_ops: %{"count" => %{"increment" => 1}})
        ])

      resent = %{batch | "replica_id" => UUID.uuid4(), "seq" => 7}

      assert {:ok, %{"status" => "confirmed"} = answer} = run(batch, server(user.id))
      assert run(resent, server(user.id)) == {:ok, Map.put(answer, "other_replica", true)}

      assert EntityOperations.get(Module20, row.id).count == 11

      # The flag is said of that arrival only: the record keeps the answer as it was.
      assert run(batch, server(user.id)) == {:ok, answer}
    end

    test "answers a refused batch resent under another replica from its record" do
      user = create_user("refused-moved@example.com")
      id = Entity.generate_id()
      batch = envelope([update_write(WriteBatchModule1, id, %{"priority" => 9})])
      resent = %{batch | "replica_id" => UUID.uuid4(), "seq" => 7}

      assert {:ok, %{"status" => "rejected"} = answer} = run(batch, server(user.id))

      # A second evaluation would find the row and land the update.
      create_authored(user, id: id, priority: 5)

      assert run(resent, server(user.id)) == {:ok, Map.put(answer, "other_replica", true)}
      assert EntityOperations.get(WriteBatchModule1, id).priority == 5
    end

    test "answers a batch holding a date it can't read resent under another replica from its record" do
      user = create_user("unread-moved@example.com")

      write =
        create_write(WriteBatchModule7, Entity.generate_id(), %{"held_on" => "-10000-01-01"})

      batch = envelope([write])
      resent = %{batch | "replica_id" => UUID.uuid4(), "seq" => 7}

      assert {:ok, %{"status" => "rejected"} = answer} = run(batch, server(user.id))
      assert run(resent, server(user.id)) == {:ok, Map.put(answer, "other_replica", true)}

      assert record(resent["replica_id"], 7) == nil
    end

    test "judges a visitor's refused batch resent under another replica afresh" do
      target_id = Entity.generate_id()
      write = create_write(Module3, Entity.generate_id(), %{"c_id" => target_id})
      batch = envelope([write])
      resent = %{batch | "replica_id" => UUID.uuid4(), "seq" => 7}

      assert run(batch, server()) == rejected(0, %{c_id: [:not_found]})

      %{id: target_id}
      |> Module1.new()
      |> DB.create!()

      assert run(resent, server()) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{},
                  "replacement_values" => %{}
                }}
    end

    test "refuses a batch id of another actor's batch" do
      user = create_user("id-owner@example.com")
      other = create_user("id-other@example.com")

      for {sender, resender} <- [{user.id, other.id}, {user.id, nil}, {nil, user.id}] do
        row = create_counter(10)

        batch =
          envelope([
            update_write(Module20, row.id, nil, attribute_ops: %{"count" => %{"increment" => 1}})
          ])

        resent = %{batch | "replica_id" => UUID.uuid4(), "seq" => 7}

        assert {:ok, %{"status" => "confirmed"}} = run(batch, server(sender))
        assert run(resent, server(resender)) == rejected(nil, :taken_by_another_actor)

        assert EntityOperations.get(Module20, row.id).count == 11
      end
    end

    test "refuses another batch under a number already recorded" do
      user = create_user("number-taken@example.com")

      for sender <- [nil, user.id] do
        replica_id = UUID.uuid4()
        second_id = Entity.generate_id()
        first = envelope([public_write(Entity.generate_id())], replica_id: replica_id)
        second = envelope([public_write(second_id)], replica_id: replica_id)

        assert {:ok, %{"status" => "confirmed"} = answer} = run(first, server(sender))
        assert run(second, server(sender)) == rejected(nil, :seq_taken)

        assert EntityOperations.get(WriteBatchModule2, second_id) == nil
        assert length(oplog_rows(replica_id)) == 1

        # The refusal isn't recorded, and the first batch's record is as it was.
        assert run(first, server(sender)) == {:ok, answer}

        assert %{matched_by: :pair} = Record.find(replica_id, 1, second["batch_id"])
      end
    end

    test "answers the batch with the id before another one under the number" do
      replica_id = UUID.uuid4()
      batch = envelope([public_write(Entity.generate_id())])
      other = envelope([public_write(Entity.generate_id())], replica_id: replica_id)

      assert {:ok, %{"status" => "confirmed"} = answer} = run(batch, server())
      assert {:ok, %{"status" => "confirmed"}} = run(other, server())

      assert run(%{batch | "replica_id" => replica_id}, server()) ==
               {:ok, Map.put(answer, "other_replica", true)}
    end

    test "answers the batch with the id though another actor's is under the number" do
      user = create_user("number-owner@example.com")
      replica_id = UUID.uuid4()
      batch = envelope([public_write(Entity.generate_id())])
      other = envelope([public_write(Entity.generate_id())], replica_id: replica_id)

      assert {:ok, %{"status" => "confirmed"} = answer} = run(batch, server())
      assert {:ok, %{"status" => "confirmed"}} = run(other, server(user.id))

      assert run(%{batch | "replica_id" => replica_id}, server()) ==
               {:ok, Map.put(answer, "other_replica", true)}
    end

    test "names no batch id in what an effect carries" do
      batch = envelope([public_write(Entity.generate_id())])

      run(batch, server())

      statement = """
      SELECT to_jsonb("oplog")::text FROM "hologram_system"."oplog" WHERE "replica_id" = $1
      """

      {:ok, %Postgrex.Result{rows: [[row]]}} =
        Connection.query(statement, [Codec.encode(batch["replica_id"], :uuid)])

      uuid =
        batch["batch_id"]
        |> Codec.encode(:id)
        |> Codec.decode(:uuid)

      assert row =~ batch["replica_id"]
      refute row =~ batch["batch_id"]
      refute row =~ uuid
    end

    test "applies each sequence number of one replica on its own" do
      replica_id = UUID.uuid4()
      first_id = Entity.generate_id()
      second_id = Entity.generate_id()

      run(envelope([public_write(first_id)], replica_id: replica_id, seq: 1), server())
      run(envelope([public_write(second_id)], replica_id: replica_id, seq: 2), server())

      assert EntityOperations.get(WriteBatchModule2, first_id) != nil
      assert EntityOperations.get(WriteBatchModule2, second_id) != nil

      assert record(replica_id, 1) != nil
      assert record(replica_id, 2) != nil
    end

    test "applies one sequence number for each replica on its own" do
      first_client = UUID.uuid4()
      second_client = UUID.uuid4()
      first_id = Entity.generate_id()
      second_id = Entity.generate_id()

      run(envelope([public_write(first_id)], replica_id: first_client, seq: 1), server())
      run(envelope([public_write(second_id)], replica_id: second_client, seq: 1), server())

      assert EntityOperations.get(WriteBatchModule2, first_id) != nil
      assert EntityOperations.get(WriteBatchModule2, second_id) != nil

      assert record(first_client, 1) != nil
      assert record(second_client, 1) != nil
    end

    test "applies an update to the columns the writer saw unchanged" do
      user = create_user("author@example.com")
      row = create_authored(user, priority: 5)
      writer_stamp = row.__meta__.revisions.priority + 1_000_000

      write =
        update_write(WriteBatchModule1, row.id, %{"priority" => 9},
          base_revisions: %{"priority" => row.__meta__.revisions.priority},
          stamp: writer_stamp
        )

      assert run(envelope([write]), server(user.id)) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{},
                  "replacement_values" => %{}
                }}

      reloaded = EntityOperations.get(WriteBatchModule1, row.id)

      assert reloaded.priority == 9
      assert reloaded.__meta__.revisions.priority == writer_stamp
      assert reloaded.__meta__.revisions.public == row.__meta__.revisions.public
    end

    test "drops a column the row holds a newer revision of, naming what lost and what stands" do
      user = create_user("outrun@example.com")
      row = create_authored(user, priority: 5, public: true)
      newer = row.__meta__.revisions.priority + 1_000_000

      set_revisions(WriteBatchModule1, row.id, %{"priority" => newer})

      write =
        update_write(WriteBatchModule1, row.id, %{"priority" => 9},
          base_revisions: %{"priority" => row.__meta__.revisions.priority},
          stamp: newer - 1
        )

      assert {:ok, answer} = run(envelope([write]), server(user.id))

      assert answer["overridden_values"] == %{"0" => %{"priority" => 9}}

      # What WON, so a client can show it the moment the answer lands rather than waiting for the
      # frame that carries it.
      assert answer["replacement_values"]["0"]["priority"] == 5
      assert answer["replacement_values"]["0"]["$revisions"]["priority"] == newer

      assert EntityOperations.get(WriteBatchModule1, row.id).priority == 5
    end

    test "names a big integer that lost and the one that stands as the browser reads them" do
      user = create_user("outrun_big@example.com")
      row = create_authored(user, priority: 9_007_199_254_740_993, public: true)
      newer = row.__meta__.revisions.priority + 1_000_000

      set_revisions(WriteBatchModule1, row.id, %{"priority" => newer})

      write =
        update_write(WriteBatchModule1, row.id, %{"priority" => "9007199254740995"},
          base_revisions: %{"priority" => row.__meta__.revisions.priority},
          stamp: newer - 1
        )

      assert {:ok, answer} = run(envelope([write]), server(user.id))

      assert answer["overridden_values"] == %{"0" => %{"priority" => "9007199254740995"}}
      assert answer["replacement_values"]["0"]["priority"] == "9007199254740993"
    end

    # WriteBatch.Module1's author may update the row but read it only while it's public.
    test "answers no value that stands in a lost column of a row its user may not read" do
      user = create_user("outrun_hidden@example.com")
      row = create_authored(user, priority: 5)
      newer = row.__meta__.revisions.priority + 1_000_000

      set_revisions(WriteBatchModule1, row.id, %{"priority" => newer})

      write =
        update_write(WriteBatchModule1, row.id, %{"priority" => 9},
          base_revisions: %{"priority" => row.__meta__.revisions.priority},
          stamp: newer - 1
        )

      assert {:ok, answer} = run(envelope([write]), server(user.id))

      assert answer["overridden_values"] == %{"0" => %{"priority" => 9}}
      assert answer["replacement_values"] == %{}

      assert EntityOperations.get(WriteBatchModule1, row.id).priority == 5
    end

    test "answers no value that stands in a lost column once the same write hides the row" do
      user = create_user("outrun_hiding@example.com")
      row = create_authored(user, priority: 5, public: true)
      newer = row.__meta__.revisions.priority + 1_000_000

      set_revisions(WriteBatchModule1, row.id, %{"priority" => newer})

      write =
        update_write(WriteBatchModule1, row.id, %{"priority" => 9, "public" => false},
          base_revisions: %{
            "priority" => row.__meta__.revisions.priority,
            "public" => row.__meta__.revisions.public
          },
          stamp: newer - 1
        )

      assert {:ok, answer} = run(envelope([write]), server(user.id))

      assert answer["overridden_values"] == %{"0" => %{"priority" => 9}}
      assert answer["replacement_values"] == %{}

      assert %{priority: 5, public: false} = EntityOperations.get(WriteBatchModule1, row.id)
    end

    test "names what stands in a lost column once the same write shows the row" do
      user = create_user("outrun_showing@example.com")
      row = create_authored(user, priority: 5)
      newer = row.__meta__.revisions.priority + 1_000_000

      set_revisions(WriteBatchModule1, row.id, %{"priority" => newer})

      write =
        update_write(WriteBatchModule1, row.id, %{"priority" => 9, "public" => true},
          base_revisions: %{
            "priority" => row.__meta__.revisions.priority,
            "public" => row.__meta__.revisions.public
          },
          stamp: newer - 1
        )

      assert {:ok, answer} = run(envelope([write]), server(user.id))

      assert answer["replacement_values"]["0"]["priority"] == 5
      assert answer["replacement_values"]["0"]["$revisions"]["priority"] == newer
    end

    # The 5 stood only while the row was hidden. The row its user may read holds the 0 a later
    # write of the batch put there, so that's what stands in the lost column.
    test "names what stands in a lost column as the batch leaves the row" do
      user = create_user("outrun_later@example.com")
      row = create_authored(user, priority: 5)
      newer = row.__meta__.revisions.priority + 1_000_000

      set_revisions(WriteBatchModule1, row.id, %{"priority" => newer})

      losing =
        update_write(WriteBatchModule1, row.id, %{"priority" => 9},
          base_revisions: %{"priority" => row.__meta__.revisions.priority},
          stamp: newer - 1
        )

      showing =
        update_write(WriteBatchModule1, row.id, %{"priority" => 0, "public" => true},
          base_revisions: %{"priority" => newer, "public" => row.__meta__.revisions.public},
          stamp: newer + 1
        )

      assert {:ok, answer} = run(envelope([losing, showing]), server(user.id))

      assert answer["overridden_values"] == %{"0" => %{"priority" => 9}}
      assert answer["replacement_values"]["0"]["priority"] == 0
      assert answer["replacement_values"]["0"]["$revisions"]["priority"] == newer + 1
    end

    # Nothing changed on the server, so its update time says the row last changed when it did. A
    # value planted months back, so a statement run before the clock has moved past the create could
    # not leave the column looking untouched.
    test "leaves server_updated_at alone when every value of an update loses" do
      user = create_user("outrun_whole@example.com")
      row = create_authored(user, priority: 5)
      newer = row.__meta__.revisions.priority + 1_000_000
      planted_at = ~U[2026-01-15 10:30:00.000000Z]

      set_revisions(WriteBatchModule1, row.id, %{"priority" => newer})

      {:ok, _result} =
        Connection.query(
          ~s|UPDATE "hologram_data"."#{Mapper.table_name(WriteBatchModule1)}" | <>
            ~s|SET "server_updated_at" = $1 WHERE "id" = $2|,
          [Codec.encode(planted_at, :datetime), Codec.encode(row.id, :id)]
        )

      write =
        update_write(WriteBatchModule1, row.id, %{"priority" => 9},
          base_revisions: %{"priority" => row.__meta__.revisions.priority},
          stamp: newer - 1
        )

      assert {:ok, %{"overridden_values" => %{"0" => %{"priority" => 9}}}} =
               run(envelope([write]), server(user.id))

      assert EntityOperations.get(WriteBatchModule1, row.id).server_updated_at == planted_at
    end

    test "applies the rest of an update whose column was dropped" do
      user = create_user("partial@example.com")
      row = create_authored(user, priority: 5)
      newer = row.__meta__.revisions.priority + 1_000_000

      set_revisions(WriteBatchModule1, row.id, %{"priority" => newer})

      write =
        update_write(WriteBatchModule1, row.id, %{"priority" => 9, "public" => true},
          base_revisions: %{"priority" => row.__meta__.revisions.priority},
          stamp: newer - 1
        )

      assert {:ok, %{"overridden_values" => %{"0" => %{"priority" => 9}}}} =
               run(envelope([write]), server(user.id))

      reloaded = EntityOperations.get(WriteBatchModule1, row.id)

      assert reloaded.priority == 5
      assert reloaded.public == true
    end

    test "keeps updated_at at the newer edit when an older edit to another field lands late" do
      user = create_user("late_edit@example.com")
      row = create_authored(user, priority: 5)
      seen = base_revisions(row)

      # Both above the row's revisions and within what a clock running ahead is allowed. The last
      # digits of the newer one aren't zeros, so the time stored has to keep all six.
      older = stamp_above(row) + 1_000_000
      newer = div(older, 1_000) * 1_000 + 1_000_456

      newer_write =
        update_write(WriteBatchModule1, row.id, %{"priority" => 9},
          base_revisions: Map.take(seen, ["priority"]),
          stamp: newer
        )

      older_write =
        update_write(WriteBatchModule1, row.id, %{"public" => true},
          base_revisions: Map.take(seen, ["public"]),
          stamp: older
        )

      confirmed =
        {:ok, %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}}

      assert run(envelope([newer_write]), server(user.id)) == confirmed
      assert run(envelope([older_write]), server(user.id)) == confirmed

      stored = EntityOperations.get(WriteBatchModule1, row.id)

      assert stored.priority == 9
      assert stored.public == true
      assert DateTime.to_unix(stored.updated_at, :microsecond) == newer
    end

    test "applies an increment whatever the writer saw" do
      row = create_counter(1)

      # Below every revision the row holds and based on nothing: a PUT with this stamp is dropped
      # by the merge, which is what the second batch below proves.
      stale = row.__meta__.revisions.count - 1

      moved =
        update_write(Module20, row.id, nil,
          attribute_ops: %{"count" => %{"increment" => 2}},
          stamp: stale
        )

      assert run(envelope([moved]), server()) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{},
                  "replacement_values" => %{}
                }}

      reloaded = EntityOperations.get(Module20, row.id)

      assert reloaded.count == 3
      assert reloaded.__meta__.revisions.count > row.__meta__.revisions.count

      put =
        update_write(Module20, row.id, %{"count" => 9}, stamp: stale)

      assert {:ok, answer} = run(envelope([put], seq: 2), server())

      assert answer["overridden_values"] == %{"0" => %{"count" => 9}}
      assert answer["replacement_values"]["0"]["count"] == 3

      assert EntityOperations.get(Module20, row.id).count == 3
    end

    # The browser adds the later amount to whatever this answer files, so a count answered as it
    # stands would show 5 until the frame lands.
    test "answers a lost counter less what a later write of the batch moves it by" do
      row = create_counter(1)
      stale = row.__meta__.revisions.count - 1

      put = update_write(Module20, row.id, %{"count" => 9}, stamp: stale)

      moved =
        update_write(Module20, row.id, nil,
          attribute_ops: %{"count" => %{"increment" => 2}},
          stamp: stale
        )

      assert {:ok, answer} = run(envelope([put, moved]), server())

      reloaded = EntityOperations.get(Module20, row.id)

      assert reloaded.count == 3

      assert answer["replacement_values"] == %{
               "0" => %{
                 "count" => 1,
                 "$revisions" => %{"count" => reloaded.__meta__.revisions.count}
               }
             }
    end

    test "answers each lost counter less only what the writes after it move it by" do
      row = create_counter(1)
      stale = row.__meta__.revisions.count - 1

      writes = [
        update_write(Module20, row.id, %{"count" => 9}, stamp: stale),
        update_write(Module20, row.id, nil,
          attribute_ops: %{"count" => %{"increment" => 2}},
          stamp: stale
        ),
        update_write(Module20, row.id, %{"count" => 7}, stamp: stale),
        update_write(Module20, row.id, nil,
          attribute_ops: %{"count" => %{"increment" => 3}},
          stamp: stale
        )
      ]

      assert {:ok, answer} = run(envelope(writes), server())

      assert EntityOperations.get(Module20, row.id).count == 6

      assert answer["replacement_values"]["0"]["count"] == 1
      assert answer["replacement_values"]["2"]["count"] == 3
    end

    # The browser adds the amount to the answered 18 and skips the set, whose stamp the revision
    # answered with already covers.
    test "answers a lost counter less a later move under a later set of the batch" do
      row = create_counter(1)
      stale = row.__meta__.revisions.count - 1

      writes = [
        update_write(Module20, row.id, %{"count" => 9}, stamp: stale),
        update_write(Module20, row.id, nil,
          attribute_ops: %{"count" => %{"increment" => 2}},
          stamp: stale
        ),
        update_write(Module20, row.id, %{"count" => 20}, stamp: stamp_above(row) + 1_000)
      ]

      assert {:ok, answer} = run(envelope(writes), server())

      assert EntityOperations.get(Module20, row.id).count == 20

      assert answer["replacement_values"]["0"]["count"] == 18
    end

    test "answers the row a dropped delete lost to less what a later write of the batch moves it by" do
      row = create_counter(1)
      stale = row.__meta__.revisions.count - 1

      delete = delete_write(Module20, row.id, stamp: stale)

      moved =
        update_write(Module20, row.id, nil,
          attribute_ops: %{"count" => %{"increment" => 2}},
          stamp: stale
        )

      assert {:ok, answer} = run(envelope([delete, moved]), server())

      assert EntityOperations.get(Module20, row.id).count == 3

      assert answer["replacement_values"]["0"]["count"] == 1
    end

    test "answers the row a dropped delete lost to with the moves of a later dropped write of the batch" do
      row = create_counter(5)
      copy = copy_cursor()
      older_stamp = stamp_above(row)
      deleted_stamp = older_stamp + 1_000
      :ok = EntityOperations.delete(Module20, row.id, stamp: deleted_stamp)

      restore = update_write(Module20, row.id, %{"label" => "back"}, stamp: deleted_stamp + 1_000)
      assert {:ok, %{"status" => "confirmed"}} = run(envelope([restore], copy: copy), server())

      delete = delete_write(Module20, row.id, stamp: older_stamp)

      moved =
        update_write(Module20, row.id, nil,
          attribute_ops: %{"count" => %{"increment" => 1}},
          stamp: older_stamp + 1
        )

      assert {:ok, answer} = run(envelope([delete, moved], copy: copy), server())

      assert EntityOperations.get(Module20, row.id).count == 5

      assert answer["replacement_values"]["0"]["count"] == 5
    end

    test "adds up increments from two batches authored against one value" do
      row = create_counter(1)

      write =
        update_write(Module20, row.id, nil,
          attribute_ops: %{"count" => %{"increment" => 1}},
          stamp: stamp_above(row)
        )

      assert run(envelope([write]), server()) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{},
                  "replacement_values" => %{}
                }}

      assert run(envelope([write], replica_id: UUID.uuid4()), server()) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{},
                  "replacement_values" => %{}
                }}

      assert EntityOperations.get(Module20, row.id).count == 3
    end

    test "applies an increment beside a set" do
      row = create_counter(1)

      write =
        update_write(Module20, row.id, %{"label" => "moved"},
          base_revisions: %{"label" => row.__meta__.revisions.label},
          attribute_ops: %{"count" => %{"increment" => 1}},
          stamp: stamp_above(row)
        )

      assert run(envelope([write]), server()) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{},
                  "replacement_values" => %{}
                }}

      reloaded = EntityOperations.get(Module20, row.id)

      assert reloaded.label == "moved"
      assert reloaded.count == 2
    end

    test "refuses a move past what the column can hold" do
      row = create_counter(9_223_372_036_854_775_807)

      write =
        update_write(Module20, row.id, nil,
          attribute_ops: %{"count" => %{"increment" => 1}},
          stamp: stamp_above(row)
        )

      assert run(envelope([write]), server()) ==
               rejected(0, %{count: [{:type, :integer}]})

      assert EntityOperations.get(Module20, row.id).count == 9_223_372_036_854_775_807
    end

    test "applies a delete the writer is based on" do
      user = create_user("remover@example.com")
      row = create_authored(user, priority: 5)

      write =
        delete_write(WriteBatchModule1, row.id,
          base_revisions: base_revisions(row),
          stamp: stamp_above(row)
        )

      assert {:ok,
              %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}} =
               run(envelope([write]), server(user.id))

      assert EntityOperations.get(WriteBatchModule1, row.id) == nil
    end

    test "drops a delete when a column moved past it, naming every column and the row that stands" do
      user = create_user("blocked@example.com")
      row = create_authored(user, priority: 5, public: true)
      newer = row.__meta__.revisions.priority + 1_000_000

      set_revisions(WriteBatchModule1, row.id, %{"priority" => newer})

      write =
        delete_write(WriteBatchModule1, row.id,
          base_revisions: %{"priority" => row.__meta__.revisions.priority},
          stamp: newer - 1
        )

      assert {:ok, answer} = run(envelope([write]), server(user.id))

      assert answer["overridden_values"] == %{
               "0" => %{"author_id" => nil, "priority" => nil, "public" => nil}
             }

      # A dropped delete kept the WHOLE row, which is what tells a client the row is still there -
      # its own copy is already gone, and a patch for a row it does not hold is passed over.
      assert answer["replacement_values"]["0"]["id"] == row.id
      assert answer["replacement_values"]["0"]["priority"] == 5
      assert answer["replacement_values"]["0"]["$revisions"]["priority"] == newer

      assert EntityOperations.get(WriteBatchModule1, row.id) != nil
    end

    test "drops a delete based on a row deleted and created again since" do
      user = create_user("recreated-stale@example.com")
      first_row = create_authored(user, priority: 5)
      second_row = create_again(first_row)

      assert stored_revisions(WriteBatchModule1, first_row.id) == %{}

      write =
        delete_write(WriteBatchModule1, first_row.id,
          base_revisions: base_revisions(first_row),
          stamp: second_row.__meta__.revisions.priority - 1
        )

      assert {:ok, answer} = run(envelope([write]), server(user.id))

      assert answer["overridden_values"] == %{
               "0" => %{"author_id" => nil, "priority" => nil, "public" => nil}
             }

      assert EntityOperations.get(WriteBatchModule1, first_row.id) != nil
    end

    test "applies a delete based on the row created again" do
      user = create_user("recreated-current@example.com")
      first_row = create_authored(user, priority: 5)
      second_row = create_again(first_row)

      write =
        delete_write(WriteBatchModule1, first_row.id,
          base_revisions: base_revisions(second_row),
          stamp: stamp_above(second_row)
        )

      assert {:ok,
              %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}} =
               run(envelope([write]), server(user.id))

      assert EntityOperations.get(WriteBatchModule1, first_row.id) == nil
    end

    test "withholds the row a dropped delete lost to from a user who may not read it" do
      user = create_user("blocked_hidden@example.com")
      row = create_authored(user, priority: 5)
      newer = row.__meta__.revisions.priority + 1_000_000

      set_revisions(WriteBatchModule1, row.id, %{"priority" => newer})

      write =
        delete_write(WriteBatchModule1, row.id,
          base_revisions: %{"priority" => row.__meta__.revisions.priority},
          stamp: newer - 1
        )

      assert {:ok, answer} = run(envelope([write]), server(user.id))

      assert answer["replacement_values"] == %{"0" => %{"$withheld" => true}}

      assert EntityOperations.get(WriteBatchModule1, row.id) != nil
    end

    test "withholds the row a dropped delete lost to once a later write of the batch hides it" do
      user = create_user("blocked_hiding@example.com")
      row = create_authored(user, priority: 5, public: true)
      newer = row.__meta__.revisions.priority + 1_000_000

      set_revisions(WriteBatchModule1, row.id, %{"priority" => newer})

      delete =
        delete_write(WriteBatchModule1, row.id,
          base_revisions: %{"priority" => row.__meta__.revisions.priority},
          stamp: newer - 1
        )

      hiding =
        update_write(WriteBatchModule1, row.id, %{"public" => false},
          base_revisions: %{"public" => row.__meta__.revisions.public},
          stamp: newer + 1
        )

      assert {:ok, answer} = run(envelope([delete, hiding]), server(user.id))

      assert answer["replacement_values"] == %{"0" => %{"$withheld" => true}}

      assert EntityOperations.get(WriteBatchModule1, row.id).public == false
    end

    test "answers a dropped delete of a row a later write of the batch deletes as one that won" do
      user = create_user("blocked_then_gone@example.com")
      row = create_authored(user, priority: 5, public: true)
      newer = row.__meta__.revisions.priority + 1_000_000

      set_revisions(WriteBatchModule1, row.id, %{"priority" => newer})

      stale =
        delete_write(WriteBatchModule1, row.id,
          base_revisions: %{"priority" => row.__meta__.revisions.priority},
          stamp: newer - 1
        )

      winning =
        delete_write(WriteBatchModule1, row.id,
          base_revisions: %{"priority" => newer},
          stamp: newer + 1
        )

      assert {:ok, answer} = run(envelope([stale, winning]), server(user.id))

      assert answer["overridden_values"] == %{
               "0" => %{"author_id" => nil, "priority" => nil, "public" => nil}
             }

      assert answer["replacement_values"] == %{}

      assert EntityOperations.get(WriteBatchModule1, row.id) == nil
    end

    test "answers an update that lost a column of a row a later write of the batch deletes as one that won" do
      user = create_user("lost_then_gone@example.com")
      row = create_authored(user, priority: 5, public: true)
      newer = row.__meta__.revisions.priority + 1_000_000

      set_revisions(WriteBatchModule1, row.id, %{"priority" => newer})

      stale =
        update_write(WriteBatchModule1, row.id, %{"priority" => 1},
          base_revisions: %{"priority" => row.__meta__.revisions.priority},
          stamp: newer - 1
        )

      winning =
        delete_write(WriteBatchModule1, row.id,
          base_revisions: %{"priority" => newer},
          stamp: newer + 1
        )

      assert {:ok, answer} = run(envelope([stale, winning]), server(user.id))

      assert answer["overridden_values"] == %{"0" => %{"priority" => 1}}
      assert answer["replacement_values"] == %{}

      assert EntityOperations.get(WriteBatchModule1, row.id) == nil
    end

    test "treats a delete of a row that is not there as done" do
      write = delete_write(Module2, Entity.generate_id())

      assert run(envelope([write]), server()) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{},
                  "replacement_values" => %{}
                }}
    end

    test "applies an added edge" do
      source = create_source()
      target = create_target()

      write = edge_write("add_relationship", Module16, source.id, "secrets", target.id)

      assert {:ok, %{"status" => "confirmed"}} = run(envelope([write]), server())

      assert count_edges(Module16, :secrets, source.id, target.id) == 1
    end

    test "applies a deleted edge" do
      source = create_source()
      target = create_target()

      :ok = EntityOperations.add_relationship(Module16, source.id, :secrets, target.id)

      write = edge_write("delete_relationship", Module16, source.id, "secrets", target.id)

      assert {:ok, %{"status" => "confirmed"}} = run(envelope([write]), server())

      assert count_edges(Module16, :secrets, source.id, target.id) == 0
    end

    test "applies an edge stamped long ago" do
      source = create_source()
      added = create_target()
      deleted = create_target()

      :ok = EntityOperations.add_relationship(Module16, source.id, :secrets, deleted.id)

      writes = [
        edge_write("add_relationship", Module16, source.id, "secrets", added.id, stamp: 1),
        edge_write("delete_relationship", Module16, source.id, "secrets", deleted.id, stamp: 1)
      ]

      assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes), server())

      assert count_edges(Module16, :secrets, source.id, added.id) == 1
      assert count_edges(Module16, :secrets, source.id, deleted.id) == 0
    end

    test "leaves the row's time and revisions alone in a call that changes only edges" do
      source = create_source()
      added = create_target()
      deleted = create_target()

      :ok = EntityOperations.add_relationship(Module16, source.id, :secrets, deleted.id)

      before = EntityOperations.get(Module16, source.id)
      stamp = stamp_above(before) + 1_000_000

      add = edge_write("add_relationship", Module16, source.id, "secrets", added.id, stamp: stamp)

      delete =
        edge_write("delete_relationship", Module16, source.id, "secrets", deleted.id,
          stamp: stamp
        )

      assert {:ok, %{"status" => "confirmed"}} =
               run(envelope([add, same_call(delete)]), server())

      assert count_edges(Module16, :secrets, source.id, added.id) == 1
      assert count_edges(Module16, :secrets, source.id, deleted.id) == 0

      row = EntityOperations.get(Module16, source.id)

      assert row.updated_at == before.updated_at
      assert row.__meta__.revisions == before.__meta__.revisions
    end

    test "logs the writer's time and the server's for a call that changes only edges" do
      source = create_source()
      added = create_target()
      deleted = create_target()

      :ok = EntityOperations.add_relationship(Module16, source.id, :secrets, deleted.id)

      before = EntityOperations.get(Module16, source.id)
      written_at = ~U[2026-01-15 10:30:00.123456Z]
      stamp = DateTime.to_unix(written_at, :microsecond)

      add = edge_write("add_relationship", Module16, source.id, "secrets", added.id, stamp: stamp)

      delete =
        edge_write("delete_relationship", Module16, source.id, "secrets", deleted.id,
          stamp: stamp
        )

      assert {:ok, %{"status" => "confirmed"}} =
               run(envelope([add, same_call(delete)]), server())

      times =
        source.id
        |> effect_times()
        |> Enum.take(-2)

      assert times
             |> Enum.map(fn {op, written_at, _server_written_at} -> {op, written_at} end)
             |> Enum.sort() == [
               {"add_relationship", written_at},
               {"delete_relationship", written_at}
             ]

      for {_op, _written_at, server_written_at} <- times do
        assert DateTime.after?(server_written_at, written_at)
      end

      assert EntityOperations.get(Module16, source.id) == before
    end

    # The row is older still, so the value wins.
    test "logs the writer's time and the server's for a call that puts a value and adds an edge" do
      {:ok, ticket} =
        EntityOperations.create(%{
          WriteBatchModule6.new(status: "open")
          | __meta__: %Metadata{stamp: DateTime.to_unix(~U[2026-01-14 10:30:00Z], :microsecond)}
        })

      tag = create_tag("plain")
      written_at = ~U[2026-01-15 10:30:00.123456Z]
      stamp = DateTime.to_unix(written_at, :microsecond)

      writes = [
        update_write(WriteBatchModule6, ticket.id, %{"status" => "closed"}, stamp: stamp),
        "add_relationship"
        |> edge_write(WriteBatchModule6, ticket.id, "tags", tag.id, stamp: stamp)
        |> same_call()
      ]

      assert run(envelope(writes), server()) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{},
                  "replacement_values" => %{}
                }}

      assert [
               _create,
               {"update", ^written_at, updated_at},
               {"add_relationship", ^written_at, added_at}
             ] = effect_times(ticket.id)

      assert DateTime.after?(updated_at, written_at)
      assert DateTime.after?(added_at, written_at)
    end

    # The server verb judges the whole call against the row it started from, so a status it closes
    # doesn't refuse the tag it adds.
    test "lands a call that puts a value its rule reads and adds an edge" do
      ticket = create_ticket("open")
      tag = create_tag("plain")

      writes = [
        update_write(WriteBatchModule6, ticket.id, %{"status" => "closed"},
          stamp: stamp_above(ticket)
        ),
        same_call(edge_write("add_relationship", WriteBatchModule6, ticket.id, "tags", tag.id))
      ]

      assert run(envelope(writes), server()) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{},
                  "replacement_values" => %{}
                }}

      assert EntityOperations.get(WriteBatchModule6, ticket.id).status == "closed"
      assert count_edges(WriteBatchModule6, :tags, ticket.id, tag.id) == 1
    end

    test "lands a call that puts a value its rule reads and deletes an edge" do
      ticket = create_ticket("open")
      tag = create_tag("plain")

      :ok = EntityOperations.add_relationship(WriteBatchModule6, ticket.id, :tags, tag.id)

      writes = [
        update_write(WriteBatchModule6, ticket.id, %{"status" => "closed"},
          stamp: stamp_above(ticket)
        ),
        same_call(edge_write("delete_relationship", WriteBatchModule6, ticket.id, "tags", tag.id))
      ]

      assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes), server())

      assert EntityOperations.get(WriteBatchModule6, ticket.id).status == "closed"
      assert count_edges(WriteBatchModule6, :tags, ticket.id, tag.id) == 0
    end

    test "lands an edge-only call whose first edge would refuse the second on its own" do
      ticket = create_ticket("open")
      locked = create_tag("locked")
      plain = create_tag("plain")

      writes = [
        edge_write("add_relationship", WriteBatchModule6, ticket.id, "tags", locked.id),
        same_call(edge_write("add_relationship", WriteBatchModule6, ticket.id, "tags", plain.id))
      ]

      assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes), server())

      assert count_edges(WriteBatchModule6, :tags, ticket.id, locked.id) == 1
      assert count_edges(WriteBatchModule6, :tags, ticket.id, plain.id) == 1
    end

    test "judges a separate call against the row the call before it left" do
      ticket = create_ticket("open")
      tag = create_tag("plain")

      writes = [
        update_write(WriteBatchModule6, ticket.id, %{"status" => "closed"},
          stamp: stamp_above(ticket)
        ),
        edge_write("add_relationship", WriteBatchModule6, ticket.id, "tags", tag.id)
      ]

      assert {:ok,
              %{
                "status" => "rejected",
                "rejection_write_index" => 1,
                "rejection_reason" => reason
              }} =
               run(envelope(writes), server())

      assert reason =~ "no allow line that holds covers :tags"
      assert EntityOperations.get(WriteBatchModule6, ticket.id).status == "open"
    end

    test "refuses a call by its first write, naming every field it changes" do
      ticket = create_ticket("closed")
      tag = create_tag("plain")

      writes = [
        update_write(WriteBatchModule6, ticket.id, %{"status" => "archived"},
          stamp: stamp_above(ticket)
        ),
        same_call(edge_write("add_relationship", WriteBatchModule6, ticket.id, "tags", tag.id))
      ]

      assert {:ok,
              %{
                "status" => "rejected",
                "rejection_write_index" => 0,
                "rejection_reason" => reason
              }} =
               run(envelope(writes), server())

      assert reason =~ "no allow line that holds covers :status, :tags"
      assert EntityOperations.get(WriteBatchModule6, ticket.id).status == "closed"
      assert count_edges(WriteBatchModule6, :tags, ticket.id, tag.id) == 0
    end

    test "applies a call's edges when every value it puts loses to a newer edit" do
      ticket = create_ticket("open")
      tag = create_tag("plain")
      newer = ticket.__meta__.revisions.status + 1_000_000

      set_revisions(WriteBatchModule6, ticket.id, %{"status" => newer})

      writes = [
        update_write(WriteBatchModule6, ticket.id, %{"status" => "closed"},
          base_revisions: %{"status" => ticket.__meta__.revisions.status},
          stamp: newer - 1
        ),
        same_call(edge_write("add_relationship", WriteBatchModule6, ticket.id, "tags", tag.id))
      ]

      assert {:ok, %{"overridden_values" => %{"0" => %{"status" => "closed"}}}} =
               run(envelope(writes), server())

      assert EntityOperations.get(WriteBatchModule6, ticket.id).status == "open"
      assert count_edges(WriteBatchModule6, :tags, ticket.id, tag.id) == 1
    end

    # The fixture's update rule asks for a blocked label, so it would refuse this link.
    test "judges the links of a create's call by the create rule alone" do
      label = DB.create!(Label.new())
      other_label = DB.create!(Label.new())
      id = Entity.generate_id()

      writes = [
        create_write(Labelled, id, %{"rule" => "none"}),
        same_call(edge_write("add_relationship", Labelled, id, "labels", label.id)),
        same_call(edge_write("delete_relationship", Labelled, id, "labels", other_label.id))
      ]

      assert run(envelope(writes), server()) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{},
                  "replacement_values" => %{}
                }}

      assert EntityOperations.get(Labelled, id).rule == "none"
      assert count_edges(Labelled, :labels, id, label.id) == 1
      assert count_edges(Labelled, :labels, id, other_label.id) == 0

      separate_id = Entity.generate_id()

      separate_writes = [
        create_write(Labelled, separate_id, %{"rule" => "none"}),
        same_call(edge_write("add_relationship", Labelled, separate_id, "labels", label.id)),
        edge_write("add_relationship", Labelled, separate_id, "labels", other_label.id)
      ]

      assert {:ok,
              %{
                "status" => "rejected",
                "rejection_write_index" => 2,
                "rejection_reason" => reason
              }} = run(envelope(separate_writes), server())

      assert reason =~ "no allow line that holds covers :labels"
      assert EntityOperations.get(Labelled, separate_id) == nil
    end

    test "refuses a create by its own position when its rule refuses a link of its call" do
      label =
        [blocked: true]
        |> Label.new()
        |> DB.create!()

      id = Entity.generate_id()

      writes = [
        create_write(Labelled, Entity.generate_id(), %{"rule" => "none"}),
        create_write(Labelled, id, %{"rule" => "none"}),
        same_call(edge_write("add_relationship", Labelled, id, "labels", label.id))
      ]

      assert {:ok,
              %{
                "status" => "rejected",
                "rejection_write_index" => 1,
                "rejection_reason" => reason
              }} = run(envelope(writes), server())

      assert reason =~ "not allowed to create"
      assert EntityOperations.get(Labelled, id) == nil
    end

    test "logs the writer's time and the server's for a create and its links" do
      project = create_project()
      id = Entity.generate_id()
      written_at = ~U[2026-01-15 10:30:00.123456Z]
      stamp = DateTime.to_unix(written_at, :microsecond)

      writes = [
        create_write(Board, id, %{}, stamp: stamp),
        same_call(edge_write("add_relationship", Board, id, "projects", project.id, stamp: stamp))
      ]

      assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes), server())

      assert [
               {"create", ^written_at, created_at},
               {"add_relationship", ^written_at, added_at}
             ] = effect_times(id)

      assert DateTime.after?(created_at, written_at)
      assert DateTime.after?(added_at, written_at)
    end

    test "answers a write after a call under its own position" do
      first = create_ticket("open")
      second = create_ticket("open")
      tag = create_tag("plain")
      newer = second.__meta__.revisions.status + 1_000_000

      set_revisions(WriteBatchModule6, second.id, %{"status" => newer})

      writes = [
        update_write(WriteBatchModule6, first.id, %{"status" => "closed"},
          stamp: stamp_above(first)
        ),
        same_call(edge_write("add_relationship", WriteBatchModule6, first.id, "tags", tag.id)),
        update_write(WriteBatchModule6, second.id, %{"status" => "closed"},
          base_revisions: %{"status" => second.__meta__.revisions.status},
          stamp: newer - 1
        )
      ]

      assert {:ok,
              %{
                "status" => "confirmed",
                "overridden_values" => overridden_values,
                "replacement_values" => replacement_values
              }} =
               run(envelope(writes), server())

      assert overridden_values == %{"2" => %{"status" => "closed"}}
      assert Map.keys(replacement_values) == ["2"]
    end

    test "refuses an update naming a row that is not there" do
      write =
        update_write(Module2, Entity.generate_id(), %{"c" => "x"})

      assert run(envelope([write]), server()) == rejected(0, :entity_not_found)
    end

    test "refuses an edge naming a row that is not there" do
      target = create_target()

      write =
        edge_write("add_relationship", Module16, Entity.generate_id(), "secrets", target.id)

      assert run(envelope([write]), server()) == rejected(0, :entity_not_found)
    end

    # A client is never the trusted tier: with nobody signed in the write is evaluated under the
    # anonymous semantics rather than written raw, and Module1 grants an anonymous session no create.
    test "evaluates a create under an anonymous session" do
      write = create_write(WriteBatchModule1, Entity.generate_id(), %{"public" => false})

      assert {:ok,
              %{
                "status" => "rejected",
                "rejection_write_index" => 0,
                "rejection_reason" => reason
              }} =
               run(envelope([write]), server())

      assert reason =~ "not allowed to create Hologram.Test.Fixtures.WriteBatch.Module1"
    end

    test "refuses a write whose lost value leaves a row its new() rule refuses" do
      user = create_user("lost_signer@example.com")

      task =
        %{phase: "draft"}
        |> ChangedTask.new()
        |> DB.create!()

      revisions = EntityOperations.get(ChangedTask, task.id).__meta__.revisions
      newer = revisions.phase + 1_000_000

      set_revisions(ChangedTask, task.id, %{"signer" => newer})

      write =
        update_write(ChangedTask, task.id, %{"phase" => "signed", "signer" => "ann"},
          stamp: newer - 1
        )

      assert {:ok, %{"status" => "rejected", "rejection_write_index" => 0}} =
               run(envelope([write]), server(user.id))

      assert EntityOperations.get(ChangedTask, task.id).phase == "draft"
    end

    test "judges a new() rule on the values a write states before the merge" do
      user = create_user("stated_signer@example.com")

      task =
        %{phase: "draft"}
        |> ChangedTask.new()
        |> DB.create!()

      write = update_write(ChangedTask, task.id, %{"phase" => "signed"})

      assert {:ok, %{"status" => "rejected", "rejection_write_index" => 0}} =
               run(envelope([write]), server(user.id))
    end

    test "passes a write whose stated values satisfy its new() rule" do
      user = create_user("signing@example.com")

      task =
        %{phase: "draft"}
        |> ChangedTask.new()
        |> DB.create!()

      write =
        update_write(ChangedTask, task.id, %{"phase" => "signed", "signer" => "ann"},
          stamp: stamp_above(task)
        )

      assert {:ok, %{"status" => "confirmed"}} = run(envelope([write]), server(user.id))
      assert EntityOperations.get(ChangedTask, task.id).signer == "ann"
    end

    test "refuses an invalid losing value by the rule read on the stored value" do
      user = create_user("lost_invalid@example.com")

      task =
        %{code: "abc"}
        |> ChangedTask.new()
        |> DB.create!()

      revisions = EntityOperations.get(ChangedTask, task.id).__meta__.revisions
      newer = revisions.code + 1_000_000

      set_revisions(ChangedTask, task.id, %{"code" => newer})

      write = update_write(ChangedTask, task.id, %{"code" => "too long"}, stamp: newer - 1)

      assert {:ok, %{"status" => "rejected", "rejection_write_index" => 0} = answer} =
               run(envelope([write]), server(user.id))

      refute Map.has_key?(answer, "replacement_values")
    end

    test "refuses an invalid losing value a rule passed on the stored value" do
      user = create_user("lost_unjudged@example.com")

      task =
        %{phase: "draft", signer: "ann"}
        |> ChangedTask.new()
        |> DB.create!()

      revisions = EntityOperations.get(ChangedTask, task.id).__meta__.revisions
      newer = revisions.signer + 1_000_000

      set_revisions(ChangedTask, task.id, %{"signer" => newer})

      write =
        update_write(ChangedTask, task.id, %{"signer" => "much too long"}, stamp: newer - 1)

      assert {:ok, %{"status" => "rejected", "rejection_write_index" => 0} = answer} =
               run(envelope([write]), server(user.id))

      refute Map.has_key?(answer, "replacement_values")
      assert EntityOperations.get(ChangedTask, task.id).signer == "ann"
    end

    test "keeps the stored reference out of the answer when a losing one names no row" do
      user = create_user("lost_reference@example.com")
      project = DB.create!(ChangedProject.new())

      task =
        %{project_id: project.id}
        |> ChangedTask.new()
        |> DB.create!()

      Auth.grant_role(user, :member, project)

      revisions = EntityOperations.get(ChangedTask, task.id).__meta__.revisions
      newer = revisions.project_id + 1_000_000

      set_revisions(ChangedTask, task.id, %{"project_id" => newer})

      write =
        update_write(ChangedTask, task.id, %{"project_id" => Entity.generate_id()},
          stamp: newer - 1
        )

      assert {:ok, %{"status" => "confirmed", "replacement_values" => replacement_values}} =
               run(envelope([write]), server(user.id))

      assert replacement_values == %{}
    end

    test "answers a winning invalid value with its violations when its rule holds" do
      user = create_user("won_invalid@example.com")

      task =
        %{phase: "draft"}
        |> ChangedTask.new()
        |> DB.create!()

      write =
        update_write(ChangedTask, task.id, %{"signer" => "much too long"},
          stamp: stamp_above(task)
        )

      assert {:ok,
              %{
                "status" => "rejected",
                "rejection_write_index" => 0,
                "rejection_reason" => reason
              }} =
               run(envelope([write]), server(user.id))

      assert reason =~ "signer"
    end

    test "judges a new() rule on a counter's amount" do
      user = create_user("moved_count@example.com")

      task =
        %{count: 9}
        |> ChangedTask.new()
        |> DB.create!()

      write =
        update_write(ChangedTask, task.id, nil, attribute_ops: %{"count" => %{"increment" => 2}})

      assert {:ok, %{"status" => "rejected", "rejection_write_index" => 0}} =
               run(envelope([write]), server(user.id))
    end

    test "refuses a denied write and names the write it refused" do
      landing_id = Entity.generate_id()

      writes = [
        public_write(landing_id),
        create_write(WriteBatchModule1, Entity.generate_id(), %{"public" => false})
      ]

      assert {:ok, %{"status" => "rejected", "rejection_write_index" => 1}} =
               run(envelope(writes), server())

      # The whole batch rolled back, including the write that had already landed.
      assert EntityOperations.get(WriteBatchModule2, landing_id) == nil
    end

    # The row is older still, so the delete wins.
    test "logs the writer's time and the server's for a delete" do
      user = create_user("delete-times@example.com")

      {:ok, row} =
        EntityOperations.create(%{
          WriteBatchModule1.new(author_id: user.id)
          | __meta__: %Metadata{stamp: DateTime.to_unix(~U[2026-01-14 10:30:00Z], :microsecond)}
        })

      written_at = ~U[2026-01-15 10:30:00.123456Z]

      write =
        delete_write(WriteBatchModule1, row.id,
          base_revisions: base_revisions(row),
          stamp: DateTime.to_unix(written_at, :microsecond)
        )

      assert {:ok, %{"status" => "confirmed"}} = run(envelope([write]), server(user.id))

      assert [_create, {"delete", ^written_at, server_written_at}] = effect_times(row.id)
      assert DateTime.after?(server_written_at, written_at)
    end

    # A write claiming the operation a user holds was once evaluated against that operation's rules
    # alone, so a reader could delete a row it may only read (#1633). A claim is refused now, and a
    # write is judged by what it does.
    test "refuses a reader's delete claiming the read it may make" do
      owner = create_user("note-owner@example.com")
      reader = create_user("note-reader@example.com")
      row = create_authored(owner, public: true)

      write =
        WriteBatchModule1
        |> delete_write(row.id, base_revisions: base_revisions(row), stamp: stamp_above(row))
        |> Map.put("claim", ["authorize", "read"])

      assert run(envelope([write]), server(reader.id)) ==
               {:invalid,
                "write 0: a write claims nothing - the server judges it by what it does"}

      assert EntityOperations.get(WriteBatchModule1, row.id) != nil
    end

    test "refuses a reader's delete" do
      owner = create_user("note-owner-2@example.com")
      reader = create_user("note-reader-2@example.com")
      row = create_authored(owner, public: true)

      write =
        delete_write(WriteBatchModule1, row.id,
          base_revisions: base_revisions(row),
          stamp: stamp_above(row)
        )

      assert {:ok,
              %{
                "status" => "rejected",
                "rejection_write_index" => 0,
                "rejection_reason" => reason
              }} =
               run(envelope([write]), server(reader.id))

      assert reason =~ "not allowed to delete Hologram.Test.Fixtures.WriteBatch.Module1"
      assert EntityOperations.get(WriteBatchModule1, row.id) != nil
    end

    test "refuses a signed-in user's delete of its own row" do
      user = create_user("delete-self@example.com")

      write = delete_write(Module14, user.id, stamp: stamp_above(user))

      assert run(envelope([write]), server(user.id)) == user_delete_rejected(0)
      assert EntityOperations.get(Module14, user.id) != nil
    end

    test "refuses a delete of a user from an anonymous session" do
      user = create_user("delete-anonymous@example.com")

      write = delete_write(Module14, user.id, stamp: stamp_above(user))

      assert run(envelope([write]), server()) == user_delete_rejected(0)
      assert EntityOperations.get(Module14, user.id) != nil
    end

    test "refuses a delete of a user whose row is not there" do
      write = delete_write(Module14, Entity.generate_id())

      assert run(envelope([write]), server()) == user_delete_rejected(0)
    end

    test "rolls back the writes before a refused delete of a user" do
      user = create_user("delete-rollback@example.com")
      landing_id = Entity.generate_id()

      writes = [
        public_write(landing_id),
        delete_write(Module14, user.id, stamp: stamp_above(user))
      ]

      assert run(envelope(writes), server(user.id)) == user_delete_rejected(1)
      assert EntityOperations.get(WriteBatchModule2, landing_id) == nil
      assert EntityOperations.get(Module14, user.id) != nil
    end

    test "refuses a reader's update" do
      owner = create_user("note-owner-3@example.com")
      reader = create_user("note-reader-3@example.com")
      row = create_authored(owner, priority: 5, public: true)

      write =
        update_write(WriteBatchModule1, row.id, %{"priority" => 9},
          base_revisions: %{"priority" => row.__meta__.revisions.priority},
          stamp: stamp_above(row)
        )

      assert {:ok,
              %{
                "status" => "rejected",
                "rejection_write_index" => 0,
                "rejection_reason" => reason
              }} =
               run(envelope([write]), server(reader.id))

      assert reason =~ "not allowed to update Hologram.Test.Fixtures.WriteBatch.Module1"
      assert EntityOperations.get(WriteBatchModule1, row.id).priority == 5
    end

    # An edge changes the row it hangs off, so it is that row's :update, which WriteBatch.Module4
    # grants nobody.
    test "refuses an edge on a row its session may not update" do
      source = DB.create!(WriteBatchModule4.new())
      target = create_target()

      :ok = EntityOperations.add_relationship(WriteBatchModule4, source.id, :secrets, target.id)

      for op <- ["add_relationship", "delete_relationship"] do
        write = edge_write(op, WriteBatchModule4, source.id, "secrets", target.id)

        assert {:ok,
                %{
                  "status" => "rejected",
                  "rejection_write_index" => 0,
                  "rejection_reason" => reason
                }} =
                 run(envelope([write]), server())

        assert reason =~ "not allowed to update Hologram.Test.Fixtures.WriteBatch.Module4"
      end
    end

    # Policy.Module38 lets anyone set a channel's topic while it isn't archived, and only its owner
    # rename it.
    test "lands a browser update of a field a holding line covers" do
      member = create_user("batch-field-member-1@example.com")

      channel =
        [name: "general"]
        |> Channel.new()
        |> DB.create!()

      write =
        update_write(Channel, channel.id, %{"topic" => "news"}, stamp: stamp_above(channel))

      assert {:ok, %{"status" => "confirmed"}} = run(envelope([write]), server(member.id))
      assert EntityOperations.get(Channel, channel.id).topic == "news"
    end

    test "refuses a browser update of a field no holding line covers" do
      member = create_user("batch-field-member-2@example.com")

      channel =
        [name: "general"]
        |> Channel.new()
        |> DB.create!()

      write =
        update_write(Channel, channel.id, %{"name" => "mine"}, stamp: stamp_above(channel))

      assert {:ok,
              %{
                "status" => "rejected",
                "rejection_write_index" => 0,
                "rejection_reason" => reason
              }} =
               run(envelope([write]), server(member.id))

      assert reason =~ "no allow line that holds covers :name"
      assert EntityOperations.get(Channel, channel.id).name == "general"
    end

    # Judged by everything it names, before the merge: whether a write is refused doesn't turn on
    # which of its values lose to another writer's.
    test "refuses a browser update naming an uncovered field whose value loses the merge" do
      member = create_user("batch-field-member-3@example.com")

      channel =
        [name: "general"]
        |> Channel.new()
        |> DB.create!()

      newer = channel.__meta__.revisions.name + 1_000_000

      set_revisions(Channel, channel.id, %{"name" => newer})

      write =
        update_write(Channel, channel.id, %{"name" => "mine", "topic" => "news"},
          base_revisions: %{"name" => channel.__meta__.revisions.name},
          stamp: newer - 1
        )

      assert {:ok,
              %{
                "status" => "rejected",
                "rejection_write_index" => 0,
                "rejection_reason" => reason
              }} =
               run(envelope([write]), server(member.id))

      assert reason =~ "no allow line that holds covers :name"
      assert EntityOperations.get(Channel, channel.id).topic == nil
    end

    # A write whose every value loses answers with the columns it lost to, which is an answer for
    # whoever may change them.
    test "refuses a browser update whose every value loses, from a user no line lets change it" do
      member = create_user("batch-field-member-4@example.com")

      channel =
        [name: "secret plans"]
        |> Channel.new()
        |> DB.create!()

      newer = channel.__meta__.revisions.name + 1_000_000

      set_revisions(Channel, channel.id, %{"name" => newer})

      write =
        update_write(Channel, channel.id, %{"name" => "x"},
          base_revisions: %{"name" => channel.__meta__.revisions.name},
          stamp: newer - 1
        )

      assert {:ok,
              %{
                "status" => "rejected",
                "rejection_write_index" => 0,
                "rejection_reason" => reason
              } = answer} =
               run(envelope([write]), server(member.id))

      assert reason =~ "no allow line that holds covers :name"
      refute Map.has_key?(answer, "replacement_values")
    end

    test "refuses a stale browser delete from an anonymous session, answering no row" do
      channel =
        [name: "secret plans"]
        |> Channel.new()
        |> DB.create!()

      newer = channel.__meta__.revisions.name + 1_000_000

      set_revisions(Channel, channel.id, %{"name" => newer})

      write =
        delete_write(Channel, channel.id,
          base_revisions: %{"name" => channel.__meta__.revisions.name},
          stamp: newer - 1
        )

      assert {:ok,
              %{
                "status" => "rejected",
                "rejection_write_index" => 0,
                "rejection_reason" => reason
              } = answer} =
               run(envelope([write]), server())

      assert reason =~ "not allowed to delete Hologram.Test.Fixtures.Policy.Module38"
      refute Map.has_key?(answer, "replacement_values")
      assert EntityOperations.get(Channel, channel.id) != nil
    end

    test "judges a counter a browser moves by the lines covering it" do
      member = create_user("batch-field-member-6@example.com")

      open =
        [name: "open"]
        |> Channel.new()
        |> DB.create!()

      general =
        [name: "general"]
        |> Channel.new()
        |> DB.create!()

      moved =
        update_write(Channel, open.id, nil,
          attribute_ops: %{"sent_count" => %{"increment" => 1}},
          stamp: stamp()
        )

      refused =
        update_write(Channel, general.id, nil,
          attribute_ops: %{"sent_count" => %{"increment" => 1}},
          stamp: stamp()
        )

      assert {:ok, %{"status" => "confirmed"}} = run(envelope([moved]), server(member.id))
      assert EntityOperations.get(Channel, open.id).sent_count == 1

      assert {:ok, %{"status" => "rejected", "rejection_reason" => reason}} =
               run(envelope([refused]), server(member.id))

      assert reason =~ "no allow line that holds covers :sent_count"
    end

    # A dropped delete answers with the whole row it lost to, which is an answer for whoever may
    # delete it - Policy.Module38 lets nobody.
    test "refuses a stale browser delete from a user who may not delete, answering no row" do
      member = create_user("batch-field-member-5@example.com")

      channel =
        [name: "secret plans"]
        |> Channel.new()
        |> DB.create!()

      newer = channel.__meta__.revisions.name + 1_000_000

      set_revisions(Channel, channel.id, %{"name" => newer})

      write =
        delete_write(Channel, channel.id,
          base_revisions: %{"name" => channel.__meta__.revisions.name},
          stamp: newer - 1
        )

      assert {:ok,
              %{
                "status" => "rejected",
                "rejection_write_index" => 0,
                "rejection_reason" => reason
              } = answer} =
               run(envelope([write]), server(member.id))

      assert reason =~ "not allowed to delete Hologram.Test.Fixtures.Policy.Module38"
      refute Map.has_key?(answer, "replacement_values")
      assert EntityOperations.get(Channel, channel.id) != nil
    end

    # Module2's roles extend nothing, so under a bare grant_role line each role may grant only
    # itself - a member brings in a member.
    test "lands a role grant under a holder who may grant it" do
      member = create_user("grant-member@example.com")
      user = create_user("grant-user@example.com")
      resource = create_shared()
      replica_id = UUID.uuid4()

      Auth.grant_role(member, :member, resource)

      write = grant_write(user.id, resource, :member)

      assert run(envelope([write], replica_id: replica_id), server(member.id)) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{},
                  "replacement_values" => %{}
                }}

      # The granter is the acting user, whatever the client put in the write.
      row = EntityOperations.get(RoleGrant, write["entity_id"])

      assert row.granted_by_id == member.id
      assert row.role == :member
      assert row.user_id == user.id

      # The effect carries the batch's own reference, like any row's.
      assert [%{entity_type: "Hologram.Auth.RoleGrant", entity_id: entity_id, write_batch_seq: 1}] =
               oplog_rows(replica_id)

      assert entity_id == write["entity_id"]
    end

    # The browser writes the creator's grants beside its own create, under the ids the server
    # derives for the same grants - so what it holds at once and what create/1 writes are one row,
    # answered here as a grant already held. Module1 lets only an owner grant and this user holds
    # nothing there, so the batch lands only because a creator's grant asks no gate.
    test "lands a creator's grant beside the create that earned it" do
      user = create_user("creator-grant@example.com")
      entity_id = Entity.generate_id()

      writes = [
        create_write(WriteBatchModule1, entity_id, %{"author_id" => user.id}),
        grant_write(user.id, %WriteBatchModule1{id: entity_id}, :maintainer)
      ]

      assert {:ok,
              %{
                "status" => "confirmed",
                "overridden_values" => overridden_values,
                "replacement_values" => replacement_values
              }} =
               run(envelope(writes), server(user.id))

      assert Map.keys(overridden_values["1"]) == [
               "entity_id",
               "entity_type",
               "granted_by_id",
               "role",
               "user_id"
             ]

      grant_id =
        RoleGrant.derive_id(user.id, WriteBatchModule1, entity_id, :maintainer)

      assert replacement_values["1"]["id"] == grant_id

      row = EntityOperations.get(RoleGrant, grant_id)

      assert row.granted_by_id == user.id
      assert row.entity_id == entity_id
      assert row.role == :maintainer
      assert row.user_id == user.id
    end

    # The id is derived from the grant, so the row found by the write's id IS the stored grant -
    # and kept says who really made it, not who asked again.
    test "answers a grant already held with the stored row" do
      first_member = create_user("first-member@example.com")
      second_member = create_user("second-member@example.com")
      user = create_user("held-user@example.com")
      resource = create_shared()

      Auth.grant_role(first_member, :member, resource)
      Auth.grant_role(second_member, :member, resource)

      Context.with_actor(first_member.id, fn ->
        Auth.grant_role(user, :member, resource)
      end)

      write = grant_write(user.id, resource, :member)

      assert {:ok,
              %{
                "status" => "confirmed",
                "overridden_values" => overridden_values,
                "replacement_values" => replacement_values
              }} =
               run(envelope([write]), server(second_member.id))

      assert Map.keys(overridden_values["0"]) == [
               "entity_id",
               "entity_type",
               "granted_by_id",
               "role",
               "user_id"
             ]

      assert replacement_values["0"]["id"] == write["entity_id"]
      assert replacement_values["0"]["granted_by_id"] == first_member.id
    end

    # The gate admits a role held on the whole type, so the read rule has to as well, or the answer
    # hands over a row its user may not read.
    test "answers a type-wide holder's repeated grant with a row that holder may read" do
      %{granter: granter, holder: holder, write: write} = repeated_grant()

      assert {:ok, %{"status" => "confirmed", "replacement_values" => replacement_values}} =
               run(envelope([write]), server(holder.id))

      assert replacement_values["0"]["granted_by_id"] == granter.id
      assert Auth.can?(holder.id, :read, EntityOperations.get(RoleGrant, write["entity_id"]))
    end

    # Answered with nothing, the browser would file the grant for a row that isn't there.
    test "withholds a repeated grant a later write of the batch revokes" do
      %{holder: holder, resource: resource, user: user, write: grant} = repeated_grant()

      row = EntityOperations.get(RoleGrant, grant["entity_id"])

      revocation =
        revocation_write(user.id, resource, :member,
          base_revisions: base_revisions(row),
          stamp: stamp_above(row)
        )

      assert {:ok, %{"status" => "confirmed", "replacement_values" => replacement_values}} =
               run(envelope([grant, revocation]), server(holder.id))

      assert replacement_values == %{"0" => %{"$withheld" => true}}

      assert EntityOperations.get(RoleGrant, row.id) == nil
    end

    test "answers a resent repeated grant with the row as it stands" do
      %{batch: batch, holder: holder, resource: resource, user: user} = answered_repeat()

      Auth.revoke_role(user, :member, resource)

      Context.with_actor(holder.id, fn ->
        Auth.grant_role(user, :member, resource)
      end)

      assert {:ok, %{"status" => "confirmed", "replacement_values" => %{"0" => row}}} =
               run(batch, server(holder.id))

      assert row["granted_by_id"] == holder.id
    end

    test "withholds a resent repeated grant revoked since" do
      %{batch: batch, holder: holder, resource: resource, user: user} = answered_repeat()

      Auth.revoke_role(user, :member, resource)

      assert {:ok, %{"status" => "confirmed", "replacement_values" => replacement_values}} =
               run(batch, server(holder.id))

      assert replacement_values == %{"0" => %{"$withheld" => true}}
    end

    test "withholds a resent repeated grant its user may no longer read" do
      %{batch: batch, holder: holder} = answered_repeat()

      Auth.revoke_role(holder, :member, PolicyModule2)

      assert {:ok, %{"status" => "confirmed", "replacement_values" => replacement_values}} =
               run(batch, server(holder.id))

      assert replacement_values == %{"0" => %{"$withheld" => true}}
    end

    # The record keeps no writes of a confirmed batch, so what a resend carries can't be what tells
    # a grant row from any other.
    test "judges a recorded grant whatever writes the resend carries" do
      %{batch: batch, holder: holder} = answered_repeat()

      Auth.revoke_role(holder, :member, PolicyModule2)

      assert {:ok, %{"status" => "confirmed", "replacement_values" => replacement_values}} =
               run(%{batch | "writes" => []}, server(holder.id))

      assert replacement_values == %{"0" => %{"$withheld" => true}}
    end

    # Any entity can have columns named like a grant's, and the grant id derivation raises on ids
    # that aren't entity ids.
    test "answers a recorded row shaped like a grant whose ids aren't entity ids as recorded" do
      %{batch: batch, holder: holder} = answered_repeat()

      entry = %{
        "id" => Entity.generate_id(),
        "entity_id" => "0190a8e2-7c4d-7a3b-8f1e-2d5c6b7a8e9f",
        "entity_type" => "Membership",
        "role" => "member",
        "user_id" => holder.id
      }

      {:ok, %Postgrex.Result{num_rows: 1}} =
        Connection.query(
          ~s|UPDATE "#{Mapper.system_schema()}"."write_batch" | <>
            ~s|SET "replacement_values" = jsonb_set("replacement_values", '{0}', $3) | <>
            ~s|WHERE "replica_id" = $1 AND "seq" = $2|,
          [Codec.encode(batch["replica_id"], :uuid), batch["seq"], entry]
        )

      assert {:ok, %{"status" => "confirmed", "replacement_values" => replacement_values}} =
               run(batch, server(holder.id))

      assert replacement_values == %{"0" => entry}
    end

    test "withholds a resent stale revocation's row its user may no longer read" do
      member = create_user("resend-revoker@example.com")
      user = create_user("resend-regranted@example.com")
      resource = create_shared()

      Auth.grant_role(member, :member, resource)
      Auth.grant_role(user, :member, resource)

      first_row = EntityOperations.get(RoleGrant, grant_id(user.id, resource, :member))

      grant_again(first_row, user, resource, :member)

      write =
        revocation_write(user.id, resource, :member,
          base_revisions: base_revisions(first_row),
          stamp: first_row.__meta__.revisions.role + 1
        )

      batch = envelope([write])

      assert {:ok, %{"replacement_values" => %{"0" => %{"id" => _id}}}} =
               run(batch, server(member.id))

      Auth.revoke_role(member, :member, resource)

      assert {:ok, %{"status" => "confirmed", "replacement_values" => replacement_values}} =
               run(batch, server(member.id))

      assert replacement_values == %{"0" => %{"$withheld" => true}}
    end

    # A revocation that won keeps nothing, so the browser would apply it over a grant made again
    # since, whose revisions can sit below its stamp, with no frame to bring the row back.
    test "answers a resent revocation with its grant only while it's made again and readable" do
      member = create_user("won-revoker@example.com")
      user = create_user("won-revoked@example.com")
      resource = create_shared()

      Auth.grant_role(member, :member, resource)
      Auth.grant_role(user, :member, resource)

      row = EntityOperations.get(RoleGrant, grant_id(user.id, resource, :member))

      write =
        revocation_write(user.id, resource, :member,
          base_revisions: base_revisions(row),
          stamp: stamp_above(row)
        )

      batch = envelope([write])

      assert {:ok, %{"status" => "confirmed", "replacement_values" => first_replacement_values}} =
               run(batch, server(member.id))

      assert first_replacement_values == %{}
      assert {:ok, %{"replacement_values" => not_remade}} = run(batch, server(member.id))
      assert not_remade == %{}

      Auth.grant_role(user, :member, resource)

      assert {:ok, %{"replacement_values" => %{"0" => remade}}} = run(batch, server(member.id))
      assert remade["id"] == row.id

      Auth.revoke_role(member, :member, resource)

      assert {:ok, %{"replacement_values" => unreadable}} = run(batch, server(member.id))
      assert unreadable == %{}
    end

    test "answers a doctored resend's revocation only with a grant its sender may read" do
      holder = create_user("doctored-holder@example.com")
      user = create_user("doctored-grantee@example.com")
      readable = create_shared()
      hidden = create_shared()

      Auth.grant_role(holder, :member, readable)
      Auth.grant_role(user, :member, readable)
      Auth.grant_role(user, :member, hidden)

      batch = envelope([public_write(Entity.generate_id())])

      assert {:ok, %{"status" => "confirmed"}} = run(batch, server(holder.id))

      doctored = %{
        batch
        | "writes" => [
            revocation_write(user.id, readable, :member),
            revocation_write(user.id, hidden, :member)
          ]
      }

      assert {:ok, %{"replacement_values" => replacement_values}} =
               run(doctored, server(holder.id))

      assert Map.keys(replacement_values) == ["0"]
      assert replacement_values["0"]["id"] == grant_id(user.id, readable, :member)
    end

    # A creator's grant always answers whole, since the create already wrote it, and withholding it
    # would leave the creator without their role until a frame arrives.
    test "answers a resent creator's grant with its row as it stands" do
      user = create_user("resend-creator@example.com")
      entity_id = Entity.generate_id()
      resource = %WriteBatchModule1{id: entity_id}

      writes = [
        create_write(WriteBatchModule1, entity_id, %{"author_id" => user.id}),
        grant_write(user.id, resource, :maintainer)
      ]

      batch = envelope(writes)

      assert {:ok, %{"replacement_values" => %{"1" => %{"granted_by_id" => granted_by_id}}}} =
               run(batch, server(user.id))

      assert granted_by_id == user.id

      Auth.revoke_role(user, :maintainer, resource)
      Auth.grant_role(user, :maintainer, resource)

      assert {:ok, %{"replacement_values" => %{"1" => row}}} = run(batch, server(user.id))

      assert row["id"] == grant_id(user.id, resource, :maintainer)
      assert row["granted_by_id"] == nil
    end

    test "withholds only the grant among what a resent batch kept" do
      %{holder: holder, resource: resource, user: user, write: grant} = repeated_grant()

      row = create_authored(holder, priority: 5, public: true)
      newer = row.__meta__.revisions.priority + 1_000_000

      set_revisions(WriteBatchModule1, row.id, %{"priority" => newer})

      update =
        update_write(WriteBatchModule1, row.id, %{"priority" => 9},
          base_revisions: %{"priority" => row.__meta__.revisions.priority},
          stamp: newer - 1
        )

      batch = envelope([update, grant])

      assert {:ok, %{"replacement_values" => %{"0" => update_replacement, "1" => %{"id" => _id}}}} =
               run(batch, server(holder.id))

      Auth.revoke_role(user, :member, resource)

      assert {:ok, %{"replacement_values" => replacement_values}} = run(batch, server(holder.id))

      assert replacement_values == %{"0" => update_replacement, "1" => %{"$withheld" => true}}
    end

    test "rolls the batch back on a refused grant" do
      member = create_user("rollback-member@example.com")
      user = create_user("rollback-user@example.com")
      resource = create_shared()
      landing_id = Entity.generate_id()

      Auth.grant_role(member, :member, resource)

      writes = [public_write(landing_id), grant_write(user.id, resource, :admin)]

      assert {:ok, %{"status" => "rejected", "rejection_write_index" => 1}} =
               run(envelope(writes), server(member.id))

      assert EntityOperations.get(WriteBatchModule2, landing_id) == nil
    end

    test "rejects a grant of a role above the holder's own" do
      member = create_user("escalating-member@example.com")
      user = create_user("escalation-user@example.com")
      resource = create_shared()

      Auth.grant_role(member, :member, resource)

      write = grant_write(user.id, resource, :admin)

      message =
        "the acting user holds :member on Hologram.Test.Fixtures.Policy.Module2 #{inspect(resource.id)}, " <>
          "which may grant :member but not :admin. " <>
          "Declare `allow {:grant_role, :admin}, to: :member` on Hologram.Test.Fixtures.Policy.Module2 if that is intended."

      assert run(envelope([write]), server(member.id)) ==
               rejected(0, %Hologram.AccessDeniedError{message: message})
    end

    # No writer of the store produces such a row now - every one derives the id - so a row that
    # conflicts on the fact yet is not found by the derived id is an invariant broken, and the
    # applier says so rather than retrying the insert forever.
    test "raises on a grant held under an id that is not its derivation" do
      member = create_user("legacy-member@example.com")
      user = create_user("legacy-user@example.com")
      resource = create_shared()

      Auth.grant_role(member, :member, resource)

      EntityOperations.create_if_absent(%RoleGrant{
        id: Entity.generate_id(),
        entity_id: resource.id,
        entity_type: PolicyModule2,
        role: :member,
        user_id: user.id
      })

      write = grant_write(user.id, resource, :member)

      expected_msg =
        "a role grant for this user, entity and role exists under an id that is not its " <>
          "derivation - every grant row's id is derived from the grant it states"

      assert_error ArgumentError, expected_msg, fn ->
        run(envelope([write]), server(member.id))
      end
    end

    test "rejects a grant to a user that does not exist" do
      member = create_user("granting-to-nobody@example.com")
      resource = create_shared()

      Auth.grant_role(member, :member, resource)

      write = grant_write(Entity.generate_id(), resource, :member)

      assert run(envelope([write]), server(member.id)) == rejected(0, %{user_id: [:not_found]})
    end

    test "rejects a type-wide grant" do
      admin = create_user("type-wide-admin@example.com")
      user = create_user("type-wide-user@example.com")
      entity_type = PolicyModule2

      new_data = %{
        "granted_by_id" => admin.id,
        "entity_id" => nil,
        "entity_type" => Codec.encode_enum_value(entity_type),
        "role" => "member",
        "user_id" => user.id
      }

      id = RoleGrant.derive_id(user.id, entity_type, nil, :member)
      write = create_write(RoleGrant, id, new_data)

      message =
        "type-wide roles are granted only by server code claiming trust: true or running outside a session"

      assert run(envelope([write]), server(admin.id)) ==
               rejected(0, %Hologram.AccessDeniedError{message: message})
    end

    test "rejects a grant from an anonymous session" do
      user = create_user("anonymous-grant-user@example.com")
      resource = create_shared()

      write = grant_write(user.id, resource, :member)

      message = "a role is granted only by a logged-in user - nobody is logged in"

      assert run(envelope([write]), server()) ==
               rejected(0, %Hologram.AccessDeniedError{message: message})
    end

    test "lands a revocation of another user's role" do
      member = create_user("revoking-member@example.com")
      target = create_user("revoked-member@example.com")
      resource = create_shared()

      Auth.grant_role(member, :member, resource)
      Auth.grant_role(target, :member, resource)

      row = EntityOperations.get(RoleGrant, grant_id(target.id, resource, :member))

      write =
        revocation_write(target.id, resource, :member,
          base_revisions: base_revisions(row),
          stamp: stamp_above(row)
        )

      assert run(envelope([write]), server(member.id)) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{},
                  "replacement_values" => %{}
                }}

      assert EntityOperations.get(RoleGrant, row.id) == nil
    end

    # The grant is older still, so the revocation wins.
    test "logs the writer's time and the server's for a revocation" do
      member = create_user("revocation-times-member@example.com")
      target = create_user("revocation-times-target@example.com")
      resource = create_shared()
      grant_id = grant_id(target.id, resource, :member)

      Auth.grant_role(member, :member, resource)

      :created =
        EntityOperations.create_if_absent(%RoleGrant{
          __meta__: %Metadata{stamp: DateTime.to_unix(~U[2026-01-14 10:30:00Z], :microsecond)},
          entity_id: resource.id,
          entity_type: PolicyModule2,
          id: grant_id,
          role: :member,
          user_id: target.id
        })

      written_at = ~U[2026-01-15 10:30:00.123456Z]

      write =
        revocation_write(target.id, resource, :member,
          base_revisions: base_revisions(EntityOperations.get(RoleGrant, grant_id)),
          stamp: DateTime.to_unix(written_at, :microsecond)
        )

      assert run(envelope([write]), server(member.id)) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{},
                  "replacement_values" => %{}
                }}

      assert [_create, {"delete", ^written_at, server_written_at}] = effect_times(grant_id)
      assert DateTime.after?(server_written_at, written_at)
    end

    test "lands a user's own revocation" do
      member = create_user("staying-member@example.com")
      leaver = create_user("leaving-member@example.com")
      resource = create_shared()

      Auth.grant_role(member, :member, resource)
      Auth.grant_role(leaver, :member, resource)

      row = EntityOperations.get(RoleGrant, grant_id(leaver.id, resource, :member))

      write =
        revocation_write(leaver.id, resource, :member,
          base_revisions: base_revisions(row),
          stamp: stamp_above(row)
        )

      assert run(envelope([write]), server(leaver.id)) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{},
                  "replacement_values" => %{}
                }}

      assert EntityOperations.get(RoleGrant, row.id) == nil
    end

    # The id is derived from the grant, so a grant revoked and made again is the SAME row with
    # newer revisions - and a revocation still based on the earlier grant loses to it, the way
    # any delete loses to a column that moved past it. The stamp sits above the first grant's
    # revisions (the clock check needs that) and not above the second's.
    test "drops a revocation based on revisions a newer grant has moved past" do
      member = create_user("stale-revoker@example.com")
      user = create_user("regranted-user@example.com")
      resource = create_shared()

      Auth.grant_role(member, :member, resource)
      Auth.grant_role(user, :member, resource)

      first_row = EntityOperations.get(RoleGrant, grant_id(user.id, resource, :member))
      first_stamp = first_row.__meta__.revisions.role

      grant_again(first_row, user, resource, :member)

      assert stored_revisions(RoleGrant, first_row.id) == %{}

      write =
        revocation_write(user.id, resource, :member,
          base_revisions: base_revisions(first_row),
          stamp: first_stamp + 1
        )

      assert {:ok,
              %{
                "status" => "confirmed",
                "overridden_values" => overridden_values,
                "replacement_values" => replacement_values
              }} =
               run(envelope([write]), server(member.id))

      assert overridden_values["0"] == %{
               "entity_id" => resource.id,
               "entity_type" => Codec.encode_enum_value(resource.__struct__),
               "granted_by_id" => nil,
               "role" => "member",
               "user_id" => user.id
             }

      assert replacement_values["0"]["id"] == first_row.id
      assert EntityOperations.get(RoleGrant, first_row.id) != nil
    end

    # The member reads other users' grants on the resource by holding the role there, and the
    # batch's own second write gives it up.
    test "withholds the grant a stale revocation lost to once the batch takes its user's read" do
      member = create_user("stale-leaver@example.com")
      user = create_user("regranted-stayer@example.com")
      resource = create_shared()

      Auth.grant_role(member, :member, resource)
      Auth.grant_role(user, :member, resource)

      first_row = EntityOperations.get(RoleGrant, grant_id(user.id, resource, :member))
      first_stamp = first_row.__meta__.revisions.role

      grant_again(first_row, user, resource, :member)

      stale =
        revocation_write(user.id, resource, :member,
          base_revisions: base_revisions(first_row),
          stamp: first_stamp + 1
        )

      member_row = EntityOperations.get(RoleGrant, grant_id(member.id, resource, :member))

      leaving =
        revocation_write(member.id, resource, :member,
          base_revisions: base_revisions(member_row),
          stamp: stamp_above(member_row)
        )

      assert {:ok, %{"status" => "confirmed", "replacement_values" => replacement_values}} =
               run(envelope([stale, leaving]), server(member.id))

      assert replacement_values == %{"0" => %{"$withheld" => true}}

      assert EntityOperations.get(RoleGrant, first_row.id) != nil
      assert EntityOperations.get(RoleGrant, member_row.id) == nil
    end

    test "answers a stale revocation of a grant a later write of the batch revokes as one that won" do
      member = create_user("stale-then-current@example.com")
      user = create_user("regranted-leaving@example.com")
      resource = create_shared()

      Auth.grant_role(member, :member, resource)
      Auth.grant_role(user, :member, resource)

      first_row = EntityOperations.get(RoleGrant, grant_id(user.id, resource, :member))
      first_stamp = first_row.__meta__.revisions.role

      grant_again(first_row, user, resource, :member)

      current_row = EntityOperations.get(RoleGrant, first_row.id)

      stale =
        revocation_write(user.id, resource, :member,
          base_revisions: base_revisions(first_row),
          stamp: first_stamp + 1
        )

      current =
        revocation_write(user.id, resource, :member,
          base_revisions: base_revisions(current_row),
          stamp: stamp_above(current_row)
        )

      assert {:ok, %{"status" => "confirmed", "replacement_values" => replacement_values}} =
               run(envelope([stale, current]), server(member.id))

      assert replacement_values == %{}

      assert EntityOperations.get(RoleGrant, first_row.id) == nil
    end

    # A grant's id is derivable from its grant, so a delete of it is something anyone can send -
    # and a stale one would otherwise answer with the stored row as what was kept. The gate runs
    # first: nobody signed in gets the refusal and not the row.
    test "refuses a stale revocation from an anonymous session without answering the row" do
      member = create_user("probed-member@example.com")
      resource = create_shared()

      Auth.grant_role(member, :member, resource)

      write = revocation_write(member.id, resource, :member, stamp: 1)

      message = "a role is revoked only by a logged-in user - nobody is logged in"

      assert run(envelope([write]), server()) ==
               rejected(0, %Hologram.AccessDeniedError{message: message})
    end

    test "refuses a stale revocation the acting user may not make without answering the row" do
      member = create_user("probed-again-member@example.com")
      stranger = create_user("stranger@example.com")
      resource = create_shared()

      Auth.grant_role(member, :member, resource)

      write = revocation_write(member.id, resource, :member, stamp: 1)

      message =
        "the acting user holds no role on Hologram.Test.Fixtures.Policy.Module2 #{inspect(resource.id)} that may revoke :member"

      assert run(envelope([write]), server(stranger.id)) ==
               rejected(0, %Hologram.AccessDeniedError{message: message})
    end

    test "refuses an anonymous revocation of a row already gone" do
      user = create_user("gone-anonymous-user@example.com")
      resource = create_shared()

      write = revocation_write(user.id, resource, :member)

      message = "a role is revoked only by a logged-in user - nobody is logged in"

      assert run(envelope([write]), server()) ==
               rejected(0, %Hologram.AccessDeniedError{message: message})
    end

    test "confirms a revocation of a row already gone" do
      member = create_user("gone-revoker@example.com")
      user = create_user("never-granted-user@example.com")
      resource = create_shared()

      Auth.grant_role(member, :member, resource)

      write = revocation_write(user.id, resource, :member)

      assert run(envelope([write]), server(member.id)) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{},
                  "replacement_values" => %{}
                }}
    end

    test "confirms a user's own revocation of a row already gone" do
      leaver = create_user("gone-leaver@example.com")
      resource = create_shared()

      write = revocation_write(leaver.id, resource, :member)

      assert run(envelope([write]), server(leaver.id)) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{},
                  "replacement_values" => %{}
                }}
    end

    # The gate is asked about the grant the write states, not about the row - so an actor who may
    # not revoke it is refused the same way whether or not the row is there, and a delete of a
    # derived id says nothing about whether the grant exists.
    test "refuses a revocation of a row already gone the acting user may not make" do
      stranger = create_user("gone-stranger@example.com")
      user = create_user("never-granted-again-user@example.com")
      resource = create_shared()

      write = revocation_write(user.id, resource, :member)

      message =
        "the acting user holds no role on Hologram.Test.Fixtures.Policy.Module2 #{inspect(resource.id)} that may revoke :member"

      assert run(envelope([write]), server(stranger.id)) ==
               rejected(0, %Hologram.AccessDeniedError{message: message})
    end

    test "lands a job queued, with the session's user as its actor" do
      user = create_user("job-enqueuer@example.com")
      id = Entity.generate_id()

      assert run(envelope([create_write(JobModule1, id, %{})]), server(user.id)) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{},
                  "replacement_values" => %{}
                }}

      job = EntityOperations.get(JobModule1, id)

      assert job.status == :queued
      assert job.actor_id == user.id
      assert job.actor_kind == :user
      assert job.attempt == 0
      assert job.ended_at == nil
      assert job.error == nil
      assert job.node == nil
      assert job.started_at == nil
      assert DateTime.diff(DateTime.utc_now(), job.scheduled_at, :minute) == 0
    end

    # The queue is ordered by the due time, and a browser's clock can be set as far back as it likes.
    test "makes a job due by the server's clock, whatever the writer's stamp says" do
      user = create_user("job-backdater@example.com")
      id = Entity.generate_id()
      backdated = DateTime.to_unix(~U[2000-01-01 00:00:00Z], :microsecond)

      assert run(
               envelope([create_write(JobModule1, id, %{}, stamp: backdated)]),
               server(user.id)
             ) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{},
                  "replacement_values" => %{}
                }}

      job = EntityOperations.get(JobModule1, id)

      assert job.created_at == ~U[2000-01-01 00:00:00.000000Z]
      assert DateTime.diff(DateTime.utc_now(), job.scheduled_at, :minute) == 0
    end

    test "refuses a job with the batch it rode in" do
      user = create_user("job-loser@example.com")
      job_id = Entity.generate_id()

      writes = [
        create_write(JobModule1, job_id, %{}),
        create_write(WriteBatchModule1, Entity.generate_id(), %{"public" => false})
      ]

      assert {:ok, %{"status" => "rejected", "rejection_write_index" => 1}} =
               run(envelope(writes), server(user.id))

      assert EntityOperations.get(JobModule1, job_id) == nil
    end

    test "applies a delete of a job based on the app's fields alone" do
      user = create_user("job-remover@example.com")
      job = create_job(user)

      write =
        delete_write(JobModule4, job.id,
          base_revisions: %{"label" => job.__meta__.revisions.label},
          stamp: stamp_above(job)
        )

      assert run(envelope([write]), server(user.id)) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{},
                  "replacement_values" => %{}
                }}

      assert EntityOperations.get(JobModule4, job.id) == nil
    end

    test "applies a delete of a job whose framework fields moved past it" do
      user = create_user("job-remover-moved@example.com")
      job = create_job(user)
      revision = job.__meta__.revisions.label
      newer = revision + 1_000_000

      set_revisions(JobModule4, job.id, %{
        "actor_id" => newer,
        "actor_kind" => newer,
        "attempt" => newer,
        "ended_at" => newer,
        "error" => newer,
        "label" => revision,
        "node" => newer,
        "scheduled_at" => newer,
        "started_at" => newer,
        "status" => newer
      })

      write =
        delete_write(JobModule4, job.id,
          base_revisions: %{"label" => revision},
          stamp: newer - 1
        )

      assert run(envelope([write]), server(user.id)) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{},
                  "replacement_values" => %{}
                }}

      assert EntityOperations.get(JobModule4, job.id) == nil
    end

    test "drops a delete of a job when an app's field moved past it, answering the row" do
      user = create_user("job-remover-blocked@example.com")
      job = create_job(user)
      revision = job.__meta__.revisions.label
      newer = revision + 1_000_000

      set_revisions(JobModule4, job.id, %{"label" => newer})

      write =
        delete_write(JobModule4, job.id,
          base_revisions: %{"label" => revision},
          stamp: newer - 1
        )

      assert {:ok, answer} = run(envelope([write]), server(user.id))

      assert answer["overridden_values"] == %{
               "0" => %{
                 "actor_id" => nil,
                 "actor_kind" => nil,
                 "attempt" => nil,
                 "ended_at" => nil,
                 "error" => nil,
                 "label" => nil,
                 "node" => nil,
                 "scheduled_at" => nil,
                 "started_at" => nil,
                 "status" => nil
               }
             }

      assert answer["replacement_values"]["0"]["id"] == job.id
      assert answer["replacement_values"]["0"]["label"] == "a"
      assert answer["replacement_values"]["0"]["status"] == "queued"

      assert answer["replacement_values"]["0"]["$revisions"] == %{
               "actor_id" => revision,
               "actor_kind" => revision,
               "attempt" => revision,
               "ended_at" => revision,
               "label" => newer,
               "scheduled_at" => revision,
               "started_at" => revision,
               "status" => revision
             }

      assert EntityOperations.get(JobModule4, job.id) != nil
    end

    # The browser may not have seen the job start, so the rule is judged on the row as it is now.
    test "refuses a delete of a job its rules refuse as it stands" do
      user = create_user("job-remover-refused@example.com")
      job = create_job(user)

      :ok = EntityOperations.update(JobModule4, job.id, %{status: :running})

      write =
        delete_write(JobModule4, job.id,
          base_revisions: %{"label" => job.__meta__.revisions.label},
          stamp: stamp_above(job)
        )

      assert {:ok,
              %{
                "status" => "rejected",
                "rejection_reason" => reason,
                "rejection_write_index" => 0
              }} =
               run(envelope([write]), server(user.id))

      assert reason =~ "not allowed to delete Hologram.Test.Fixtures.Job.Module4"

      assert EntityOperations.get(JobModule4, job.id) != nil
    end

    for status <- [:queued, :running] do
      test "cancels a #{status} job, answering its status and when it ended" do
        user = create_user("canceller@example.com")
        job = create_cancellable_job(user, %{attempt: 1, status: unquote(status)})

        assert {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => overridden_values,
                  "replacement_values" => replacement_values
                }} =
                 run(envelope([cancel_write(job)]), server(user.id))

        row = EntityOperations.get(JobModule5, job.id)

        assert %{attempt: 1, ended_at: %DateTime{}, status: :cancelled} = row
        assert overridden_values == %{}
        assert replacement_values == %{"0" => cancel_answer(row)}
      end
    end

    for status <- [:done, :failed, :cancelled] do
      test "leaves a #{status} job as it is, answering its status and when it ended" do
        user = create_user("late-canceller@example.com")

        job =
          create_cancellable_job(user, %{
            ended_at: ~U[2025-01-02 03:04:05.000000Z],
            status: unquote(status)
          })

        row = EntityOperations.get(JobModule5, job.id)
        batch = envelope([cancel_write(job)])

        assert {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => overridden_values,
                  "replacement_values" => replacement_values
                }} =
                 run(batch, server(user.id))

        assert overridden_values == %{}
        assert replacement_values == %{"0" => cancel_answer(row)}
        assert replacement_values["0"]["status"] == unquote(to_string(status))

        assert EntityOperations.get(JobModule5, job.id) == row
        assert oplog_rows(batch["replica_id"]) == []
      end
    end

    test "treats a cancel of a job that is not there as done" do
      write = cancel_write(%JobModule5{id: Entity.generate_id()})

      assert run(envelope([write]), server()) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{},
                  "replacement_values" => %{}
                }}
    end

    test "refuses a cancel the job's rules refuse, whatever its status, with the batch it rode in" do
      owner = create_user("cancel-owner@example.com")
      other_user = create_user("cancel-other@example.com")

      for changes <- [%{}, %{ended_at: ~U[2025-01-02 03:04:05.000000Z], status: :done}],
          user_id <- [other_user.id, nil] do
        job = create_cancellable_job(owner, changes)
        row = EntityOperations.get(JobModule5, job.id)
        public_id = Entity.generate_id()

        message = "not allowed to cancel #{inspect(JobModule5)} #{inspect(job.id)}"

        assert run(envelope([public_write(public_id), cancel_write(job)]), server(user_id)) ==
                 rejected(1, %Hologram.AccessDeniedError{message: message})

        assert EntityOperations.get(JobModule5, job.id) == row
        assert EntityOperations.get(WriteBatchModule2, public_id) == nil
      end
    end

    # A rule reading the status is judged on the row as it is now, so it refuses a late cancel.
    test "refuses a late cancel by a rule that reads the status" do
      user = create_user("status-rule-canceller@example.com")
      job = Context.with_actor(user.id, fn -> Job.create!(JobModule7) end)

      :ok = EntityOperations.update(JobModule7, job.id, %{status: :done})

      assert {:ok,
              %{
                "status" => "rejected",
                "rejection_reason" => reason,
                "rejection_write_index" => 0
              }} =
               run(envelope([cancel_write(job)]), server(user.id))

      assert reason =~ "not allowed to cancel Hologram.Test.Fixtures.Job.Module7"

      assert EntityOperations.get(JobModule7, job.id).status == :done
    end

    test "answers no status of a cancelled job its user may not read" do
      user = create_user("blind-canceller@example.com")
      job = Job.create!(JobModule7)

      assert run(envelope([cancel_write(job)]), server(user.id)) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{},
                  "replacement_values" => %{}
                }}

      assert EntityOperations.get(JobModule7, job.id).status == :cancelled
    end

    # The create's stamp can be ahead of the server's clock, and the cancel still lands on top of it.
    test "creates and cancels a job in one batch" do
      user = create_user("create-canceller@example.com")
      job = %JobModule5{id: Entity.generate_id()}
      a_minute_ahead = (System.os_time(:millisecond) + 60_000) * 1000

      writes = [
        create_write(JobModule5, job.id, %{"label" => "x"}, stamp: a_minute_ahead),
        cancel_write(job)
      ]

      assert {:ok,
              %{
                "status" => "confirmed",
                "overridden_values" => overridden_values,
                "replacement_values" => replacement_values
              }} =
               run(envelope(writes), server(user.id))

      row = EntityOperations.get(JobModule5, job.id)

      assert %{ended_at: %DateTime{}, label: "x", status: :cancelled} = row
      assert row.actor_id == user.id
      assert row.__meta__.revisions.status > a_minute_ahead
      assert overridden_values == %{}
      assert replacement_values == %{"1" => cancel_answer(row)}
    end

    test "answers nothing for a cancel of a job a later write of the batch deletes" do
      user = create_user("cancel-deleter@example.com")
      job = %JobModule7{id: Entity.generate_id()}

      writes = [
        create_write(JobModule7, job.id, %{}),
        cancel_write(job),
        delete_write(JobModule7, job.id)
      ]

      assert run(envelope(writes), server(user.id)) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{},
                  "replacement_values" => %{}
                }}

      assert EntityOperations.get(JobModule7, job.id) == nil
    end

    test "treats a cancel of a job an earlier write of the batch deletes as done" do
      user = create_user("delete-canceller@example.com")
      job = Context.with_actor(user.id, fn -> Job.create!(JobModule7) end)

      writes = [delete_write(JobModule7, job.id, stamp: stamp_above(job)), cancel_write(job)]

      assert run(envelope(writes), server(user.id)) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{},
                  "replacement_values" => %{}
                }}

      assert EntityOperations.get(JobModule7, job.id) == nil
    end

    test "cancels a job for a signed-out visitor its rules let cancel it" do
      user = create_user("visitor-cancelled@example.com")
      job = Context.with_actor(user.id, fn -> Job.create!(JobModule7) end)

      assert {:ok, %{"status" => "confirmed", "replacement_values" => replacement_values}} =
               run(envelope([cancel_write(job)]), server())

      row = EntityOperations.get(JobModule7, job.id)

      assert row.status == :cancelled
      assert replacement_values == %{"0" => cancel_answer(row)}
    end

    test "records the batch, the user and the rules on the effect of a cancel" do
      user = create_user("recorded-canceller@example.com")
      job = create_cancellable_job(user)
      replica_id = UUID.uuid4()

      run(envelope([cancel_write(job)], replica_id: replica_id, seq: 7), server(user.id))

      assert oplog_rows(replica_id) == [
               %{
                 actor_id: user.id,
                 authority: "rules",
                 entity_id: job.id,
                 entity_type: "Hologram.Test.Fixtures.Job.Module5",
                 op: "update",
                 replica_id: replica_id,
                 write_batch_seq: 7
               }
             ]
    end

    test "answers a resent cancel from its record without cancelling again" do
      user = create_user("cancel-resender@example.com")
      job = create_cancellable_job(user)
      batch = envelope([cancel_write(job)])

      assert {:ok, %{"status" => "confirmed"} = answer} = run(batch, server(user.id))

      # As if the job was queued again in between, so a second cancel would change it.
      :ok = EntityOperations.update(JobModule5, job.id, %{ended_at: nil, status: :queued})

      assert run(batch, server(user.id)) == {:ok, answer}
      assert EntityOperations.get(JobModule5, job.id).status == :queued
    end

    test "refuses a value the declarations refuse" do
      write = create_write(Module19, Entity.generate_id(), %{"code" => "c"})

      assert run(envelope([write]), server()) == rejected(0, %{slug: [:required]})
    end

    test "refuses a duplicate of a unique value" do
      %{slug: "taken"}
      |> Module19.new()
      |> DB.create!()

      write = create_write(Module19, Entity.generate_id(), %{"slug" => "taken"})

      assert run(envelope([write]), server()) == rejected(0, %{slug: [:unique]})
    end

    # The batch is refused whole, naming the write and the key on each of its fields.
    test "refuses a duplicate of a key" do
      Module53
      |> keyed(a: "taken_a", b: "taken_b")
      |> DB.create!()

      writes = [
        create_write(Module53, Entity.generate_id(), keyed_data(a: "free_a", b: "free_b")),
        create_write(Module53, Entity.generate_id(), keyed_data(a: "taken_a", b: "taken_b"))
      ]

      assert run(envelope(writes), server()) ==
               rejected(1, %{a: [unique: [:a, :b]], b: [unique: [:a, :b]]})

      assert length(DB.read(Module53)) == 1
    end

    test "refuses an update that leaves a row repeating a key" do
      Module53
      |> keyed(a: "held_a", b: "held_b")
      |> DB.create!()

      row =
        Module53
        |> keyed(a: "held_a", b: "spare_b")
        |> DB.create!()

      write =
        update_write(Module53, row.id, %{"b" => "held_b"}, stamp: stamp_above(row))

      assert run(envelope([write]), server()) ==
               rejected(0, %{a: [unique: [:a, :b]], b: [unique: [:a, :b]]})

      assert EntityOperations.get(Module53, row.id).b == "spare_b"
    end

    test "refuses a second reference to the target of a unique to-one" do
      channel =
        %{name: "general"}
        |> Module26.new()
        |> DB.create!()

      %{channel_id: channel.id, summary: "first"}
      |> Module27.new()
      |> DB.create!()

      write =
        create_write(Module27, Entity.generate_id(), %{
          "channel_id" => channel.id,
          "summary" => "second"
        })

      assert run(envelope([write]), server()) == rejected(0, %{channel_id: [:unique]})
    end

    test "refuses a reference naming no row" do
      write =
        create_write(Module3, Entity.generate_id(), %{"c_id" => Entity.generate_id()})

      assert run(envelope([write]), server()) == rejected(0, %{c_id: [:not_found]})
    end

    test "refuses a delete the row's references block" do
      referenced =
        [public: true]
        |> WriteBatchModule2.new()
        |> DB.create!()

      %{b_id: referenced.id}
      |> WriteBatchModule3.new()
      |> DB.create!()

      # The delete has to WIN the merge to reach the executor at all - a client holding the row
      # sends its revisions, and a stamp from the wall clock alone can sit below them.
      write =
        delete_write(WriteBatchModule2, referenced.id,
          base_revisions: base_revisions(referenced),
          stamp: stamp_above(referenced)
        )

      assert run(envelope([write]), server()) ==
               rejected(0, {:referenced_by, %{entity_type: WriteBatchModule3, relationship: :b}})
    end

    test "drops a delete only rows deleted in the batch and lost refuse, and deletes the rest" do
      project = create_project()
      task_1 = create_task(project)
      task_2 = create_task(project)
      copy = copy_cursor()

      stamp =
        [project, task_1, task_2]
        |> Enum.map(&stamp_above/1)
        |> Enum.max()

      # Edited by another writer after the deleter's copy, so the delete of it loses, and the
      # project it points at stays with it.
      :ok = EntityOperations.update(Todo, task_1.id, %{title: "edited"}, stamp: stamp + 1_000)

      writes = [
        seen_delete(task_1, stamp),
        seen_delete(task_2, stamp),
        seen_delete(project, stamp)
      ]

      project_id = project.id
      task_1_id = task_1.id

      assert {:ok,
              %{
                "status" => "confirmed",
                "replacement_values" => %{
                  "0" => %{"id" => ^task_1_id, "title" => "edited"},
                  "2" => %{"id" => ^project_id}
                }
              }} = run(envelope(writes, copy: copy), server())

      assert %{title: "edited"} = EntityOperations.get(Todo, task_1.id)
      assert EntityOperations.get(Todo, task_2.id) == nil
      assert EntityOperations.get(Project, project.id)
    end

    test "drops a whole chain of deletes a row added after the copy refuses" do
      project = create_project()
      task = create_task(project)

      subtask_1 =
        %{task_id: task.id}
        |> Subtask.new()
        |> DB.create!()

      copy = copy_cursor()

      subtask_2 =
        %{task_id: task.id}
        |> Subtask.new()
        |> DB.create!()

      stamp =
        [project, task, subtask_1]
        |> Enum.map(&stamp_above/1)
        |> Enum.max()

      writes = [
        seen_delete(subtask_1, stamp),
        seen_delete(task, stamp),
        seen_delete(project, stamp)
      ]

      assert {:ok, %{"status" => "confirmed", "replacement_values" => replacement_values}} =
               run(envelope(writes, copy: copy), server())

      assert Map.keys(replacement_values) == ["1", "2"]

      assert EntityOperations.get(Subtask, subtask_1.id) == nil
      assert EntityOperations.get(Subtask, subtask_2.id)
      assert EntityOperations.get(Todo, task.id)
      assert EntityOperations.get(Project, project.id)
    end

    test "drops a delete a row pointed at the row after the copy refuses" do
      project = create_project()
      copy = copy_cursor()
      create_task(project)

      project_id = project.id

      assert {:ok,
              %{"status" => "confirmed", "replacement_values" => %{"0" => %{"id" => ^project_id}}}} =
               run(envelope([seen_delete(project, stamp_above(project))], copy: copy), server())

      assert EntityOperations.get(Project, project.id)
    end

    test "drops a delete an edge added to the row after the copy refuses" do
      project = create_project()
      board = DB.create!(Board.new())
      copy = copy_cursor()
      :ok = EntityOperations.add_relationship(Board, board.id, :projects, project.id)

      project_id = project.id

      assert {:ok,
              %{"status" => "confirmed", "replacement_values" => %{"0" => %{"id" => ^project_id}}}} =
               run(envelope([seen_delete(project, stamp_above(project))], copy: copy), server())

      assert EntityOperations.get(Project, project.id)
    end

    test "drops a delete a row pointed at the row after the copy refuses though the batch edited it" do
      project = create_project()
      task = create_task(create_project())
      copy = copy_cursor()

      :ok =
        EntityOperations.update(Todo, task.id, %{project_id: project.id},
          stamp: stamp_above(task)
        )

      stamp = max(stamp_above(EntityOperations.get(Todo, task.id)), stamp_above(project))

      writes = [
        update_write(Todo, task.id, %{"title" => "edited"},
          base_revisions: base_revisions(task),
          stamp: stamp
        ),
        seen_delete(project, stamp)
      ]

      project_id = project.id

      assert {:ok,
              %{"status" => "confirmed", "replacement_values" => %{"1" => %{"id" => ^project_id}}}} =
               run(envelope(writes, copy: copy), server())

      assert %{title: "edited"} = EntityOperations.get(Todo, task.id)
      assert EntityOperations.get(Project, project.id)
    end

    test "drops a delete a row pointed at the row after the copy refuses though an earlier batch of the writer's replica edited it" do
      project = create_project()
      task = create_task(create_project())
      replica_id = UUID.uuid4()
      copy = copy_cursor()

      :ok =
        EntityOperations.update(Todo, task.id, %{project_id: project.id},
          stamp: stamp_above(task)
        )

      stamp = max(stamp_above(EntityOperations.get(Todo, task.id)), stamp_above(project))

      update =
        update_write(Todo, task.id, %{"title" => "edited"},
          base_revisions: base_revisions(task),
          stamp: stamp
        )

      assert {:ok, %{"status" => "confirmed"}} =
               run(envelope([update], replica_id: replica_id, copy: copy), server())

      delete = seen_delete(project, stamp)
      project_id = project.id

      assert {:ok,
              %{"status" => "confirmed", "replacement_values" => %{"0" => %{"id" => ^project_id}}}} =
               run(envelope([delete], replica_id: replica_id, seq: 2, copy: copy), server())

      assert EntityOperations.get(Project, project.id)
    end

    test "drops a delete an edge added to the row after the copy refuses though the batch added another edge from its row" do
      project = create_project()
      other_project = create_project()
      board = DB.create!(Board.new())
      copy = copy_cursor()
      :ok = EntityOperations.add_relationship(Board, board.id, :projects, project.id)
      stamp = stamp_above(project)

      writes = [
        edge_write("add_relationship", Board, board.id, "projects", other_project.id,
          stamp: stamp
        ),
        seen_delete(project, stamp)
      ]

      project_id = project.id

      assert {:ok,
              %{"status" => "confirmed", "replacement_values" => %{"1" => %{"id" => ^project_id}}}} =
               run(envelope(writes, copy: copy), server())

      assert EntityOperations.get(Project, project.id)
    end

    test "refuses a delete a row the writer's copy held refuses though someone else edited the row since" do
      project = create_project()
      task = create_task(project)
      copy = copy_cursor()
      :ok = EntityOperations.update(Todo, task.id, %{title: "edited"}, stamp: stamp_above(task))

      assert run(envelope([seen_delete(project, stamp_above(project))], copy: copy), server()) ==
               rejected(0, {:referenced_by, %{entity_type: Todo, relationship: :project}})
    end

    test "refuses a delete a row pointed at the row after the copy refuses when the batch pointed it there again" do
      project = create_project()
      task = create_task(create_project())
      copy = copy_cursor()

      :ok =
        EntityOperations.update(Todo, task.id, %{project_id: project.id},
          stamp: stamp_above(task)
        )

      stamp = max(stamp_above(EntityOperations.get(Todo, task.id)), stamp_above(project))

      writes = [
        update_write(Todo, task.id, %{"project_id" => project.id},
          base_revisions: base_revisions(task),
          stamp: stamp
        ),
        seen_delete(project, stamp)
      ]

      assert run(envelope(writes, copy: copy), server()) ==
               rejected(1, {:referenced_by, %{entity_type: Todo, relationship: :project}})
    end

    test "refuses a delete an edge added to the row after the copy refuses when the batch added it again" do
      project = create_project()
      board = DB.create!(Board.new())
      copy = copy_cursor()
      :ok = EntityOperations.add_relationship(Board, board.id, :projects, project.id)
      stamp = stamp_above(project)

      writes = [
        edge_write("delete_relationship", Board, board.id, "projects", project.id, stamp: stamp),
        edge_write("add_relationship", Board, board.id, "projects", project.id, stamp: stamp + 1),
        seen_delete(project, stamp + 1)
      ]

      assert run(envelope(writes, copy: copy), server()) ==
               rejected(2, {:referenced_by, %{entity_type: Board, relationship: :projects}})
    end

    test "refuses a delete a row the writer's copy held refuses" do
      project = create_project()
      create_task(project)
      copy = copy_cursor()

      assert run(envelope([seen_delete(project, stamp_above(project))], copy: copy), server()) ==
               rejected(0, {:referenced_by, %{entity_type: Todo, relationship: :project}})
    end

    test "refuses a delete an edge the writer's copy held refuses" do
      project = create_project()
      board = DB.create!(Board.new())
      :ok = EntityOperations.add_relationship(Board, board.id, :projects, project.id)
      copy = copy_cursor()

      assert run(envelope([seen_delete(project, stamp_above(project))], copy: copy), server()) ==
               rejected(0, {:referenced_by, %{entity_type: Board, relationship: :projects}})
    end

    test "refuses a delete a row the writer's replica pointed at the row in an earlier batch refuses" do
      project = create_project()
      replica_id = UUID.uuid4()
      copy = copy_cursor()
      create = create_write(Todo, Entity.generate_id(), %{"project_id" => project.id})

      assert {:ok, %{"status" => "confirmed"}} =
               run(envelope([create], replica_id: replica_id, copy: copy), server())

      delete = seen_delete(project, stamp_above(project))

      assert run(envelope([delete], replica_id: replica_id, seq: 2, copy: copy), server()) ==
               rejected(0, {:referenced_by, %{entity_type: Todo, relationship: :project}})
    end

    test "refuses a delete rows the batch itself pointed at the row refuse" do
      project = create_project()
      other_project = create_project()
      task = create_task(other_project)
      copy = copy_cursor()
      stamp = stamp_above(task)

      writes = [
        create_write(Todo, Entity.generate_id(), %{"project_id" => project.id}, stamp: stamp),
        update_write(Todo, task.id, %{"project_id" => project.id},
          base_revisions: base_revisions(task),
          stamp: stamp
        ),
        seen_delete(project, max(stamp, stamp_above(project)))
      ]

      assert run(envelope(writes, copy: copy), server()) ==
               rejected(2, {:referenced_by, %{entity_type: Todo, relationship: :project}})
    end

    test "refuses a delete a row pointed at the row later refuses when the batch names no copy" do
      project = create_project()
      create_task(project)

      assert run(envelope([seen_delete(project, stamp_above(project))]), server()) ==
               rejected(0, {:referenced_by, %{entity_type: Todo, relationship: :project}})
    end

    test "refuses a delete a row pointed at the row later refuses when the copy is of another log" do
      project = create_project()
      copy = copy_cursor("0123456789abcdef0123456789abcdef")
      create_task(project)

      assert run(envelope([seen_delete(project, stamp_above(project))], copy: copy), server()) ==
               rejected(0, {:referenced_by, %{entity_type: Todo, relationship: :project}})
    end

    test "drops a delete only a row whose delete an earlier batch of the writer's replica dropped refuses" do
      project = create_project()
      task_1 = create_task(project)
      task_2 = create_task(project)
      replica_id = UUID.uuid4()
      copy = copy_cursor()

      stamp =
        [project, task_1, task_2]
        |> Enum.map(&stamp_above/1)
        |> Enum.max()

      # Edited by another writer after the deleter's copy, so the delete of it loses, and the
      # project it points at stays with it.
      :ok = EntityOperations.update(Todo, task_1.id, %{title: "edited"}, stamp: stamp + 1_000)

      tasks_batch =
        envelope([seen_delete(task_1, stamp), seen_delete(task_2, stamp)],
          replica_id: replica_id,
          copy: copy
        )

      assert {:ok, %{"status" => "confirmed"}} = run(tasks_batch, server())

      project_batch =
        envelope([seen_delete(project, stamp)], replica_id: replica_id, seq: 2, copy: copy)

      project_id = project.id

      assert {:ok,
              %{"status" => "confirmed", "replacement_values" => %{"0" => %{"id" => ^project_id}}}} =
               run(project_batch, server())

      assert %{title: "edited"} = EntityOperations.get(Todo, task_1.id)
      assert EntityOperations.get(Todo, task_2.id) == nil
      assert EntityOperations.get(Project, project.id)
    end

    test "drops a chain of deletes over batches of the writer's replica that a row added after the copy refuses" do
      project = create_project()
      task = create_task(project)

      subtask_1 =
        %{task_id: task.id}
        |> Subtask.new()
        |> DB.create!()

      replica_id = UUID.uuid4()
      copy = copy_cursor()

      %{task_id: task.id}
      |> Subtask.new()
      |> DB.create!()

      stamp =
        [project, task, subtask_1]
        |> Enum.map(&stamp_above/1)
        |> Enum.max()

      [subtask_1, task, project]
      |> Enum.with_index(1)
      |> Enum.each(fn {row, seq} ->
        batch = envelope([seen_delete(row, stamp)], replica_id: replica_id, seq: seq, copy: copy)

        assert {:ok, %{"status" => "confirmed"}} = run(batch, server())
      end)

      assert EntityOperations.get(Subtask, subtask_1.id) == nil
      assert EntityOperations.get(Todo, task.id)
      assert EntityOperations.get(Project, project.id)
    end

    test "drops a delete a row whose delete the writer's replica dropped before the copy refuses when the batch does not say which answers its writer had" do
      project = create_project()
      task = create_task(project)
      replica_id = UUID.uuid4()
      stamp = max(stamp_above(project), stamp_above(task))

      :ok = EntityOperations.update(Todo, task.id, %{title: "edited"}, stamp: stamp + 1_000)

      task_batch = envelope([seen_delete(task, stamp)], replica_id: replica_id)

      assert {:ok, %{"status" => "confirmed"}} = run(task_batch, server())

      # The copy passes the answer the task's delete got.
      create_project()
      copy = copy_cursor()

      project_batch =
        envelope([seen_delete(project, stamp)], replica_id: replica_id, seq: 2, copy: copy)

      project_id = project.id

      assert {:ok,
              %{"status" => "confirmed", "replacement_values" => %{"0" => %{"id" => ^project_id}}}} =
               run(project_batch, server())

      assert %{title: "edited"} = EntityOperations.get(Todo, task.id)
      assert EntityOperations.get(Project, project.id)
    end

    test "drops a delete a row whose delete the writer's replica dropped refuses when the writer had no answer for that batch, though the copy passed it" do
      project = create_project()
      task = create_task(project)
      replica_id = UUID.uuid4()
      stamp = max(stamp_above(project), stamp_above(task))

      :ok = EntityOperations.update(Todo, task.id, %{title: "edited"}, stamp: stamp + 1_000)

      task_batch = envelope([seen_delete(task, stamp)], replica_id: replica_id)

      assert {:ok, %{"status" => "confirmed"}} = run(task_batch, server())

      # A frame moves the copy past the task's batch before its answer arrives.
      create_project()
      copy = copy_cursor()

      project_batch =
        envelope([seen_delete(project, stamp)],
          replica_id: replica_id,
          seq: 2,
          copy: copy,
          answered_through: 0
        )

      project_id = project.id

      assert {:ok,
              %{"status" => "confirmed", "replacement_values" => %{"0" => %{"id" => ^project_id}}}} =
               run(project_batch, server())

      assert %{title: "edited"} = EntityOperations.get(Todo, task.id)
      assert EntityOperations.get(Project, project.id)
    end

    test "refuses a delete a row whose delete the writer's replica dropped refuses when the writer had the answer for that batch, though the copy is from before it" do
      project = create_project()
      task = create_task(project)
      replica_id = UUID.uuid4()
      copy = copy_cursor()
      stamp = max(stamp_above(project), stamp_above(task))

      :ok = EntityOperations.update(Todo, task.id, %{title: "edited"}, stamp: stamp + 1_000)

      task_batch = envelope([seen_delete(task, stamp)], replica_id: replica_id, copy: copy)

      assert {:ok, %{"status" => "confirmed"}} = run(task_batch, server())

      project_batch =
        envelope([seen_delete(project, stamp)],
          replica_id: replica_id,
          seq: 2,
          copy: copy,
          answered_through: 1
        )

      assert run(project_batch, server()) ==
               rejected(0, {:referenced_by, %{entity_type: Todo, relationship: :project}})
    end

    test "drops a delete a row linked to the row after the copy refuses though the row links itself" do
      note = DB.create!(Note.new())
      :ok = EntityOperations.add_relationship(Note, note.id, :links, note.id)
      other_note = DB.create!(Note.new())
      copy = copy_cursor()
      :ok = EntityOperations.add_relationship(Note, other_note.id, :links, note.id)

      note_id = note.id

      assert {:ok,
              %{"status" => "confirmed", "replacement_values" => %{"0" => %{"id" => ^note_id}}}} =
               run(envelope([seen_delete(note, stamp_above(note))], copy: copy), server())

      assert EntityOperations.get(Note, note.id)
    end

    test "refuses a delete a row the writer's copy held refuses though someone else sent its reference again since" do
      project = create_project()
      task = create_task(project)
      copy = copy_cursor()

      :ok =
        EntityOperations.update(Todo, task.id, %{project_id: project.id, title: "edited"},
          stamp: stamp_above(task)
        )

      assert run(envelope([seen_delete(project, stamp_above(project))], copy: copy), server()) ==
               rejected(0, {:referenced_by, %{entity_type: Todo, relationship: :project}})
    end

    test "brings back a row deleted after the copy that a create points at, as it was" do
      project = create_project(%{name: "kept"})
      copy = copy_cursor()
      :ok = EntityOperations.delete(Project, project.id)
      task_id = Entity.generate_id()

      write = create_write(Todo, task_id, %{"project_id" => project.id})

      assert {:ok, %{"status" => "confirmed"}} = run(envelope([write], copy: copy), server())

      restored = EntityOperations.get(Project, project.id)

      assert %Project{name: "kept"} = restored
      assert restored.created_at == project.created_at
      assert restored.updated_at == project.updated_at

      project_id = project.id

      assert %Todo{project_id: ^project_id} = EntityOperations.get(Todo, task_id)
    end

    test "brings back a row deleted after the copy that an update points its row at" do
      project = create_project()
      other_project = create_project()
      task = create_task(project)
      copy = copy_cursor()
      :ok = EntityOperations.delete(Project, other_project.id)

      write =
        update_write(Todo, task.id, %{"project_id" => other_project.id},
          base_revisions: base_revisions(task),
          stamp: stamp_above(task)
        )

      assert {:ok, %{"status" => "confirmed"}} = run(envelope([write], copy: copy), server())

      assert EntityOperations.get(Project, other_project.id)

      other_project_id = other_project.id

      assert %Todo{project_id: ^other_project_id} = EntityOperations.get(Todo, task.id)
    end

    test "brings back nothing for a reference an update sets and loses" do
      project = create_project()
      other_project = create_project()
      task = create_task(project)
      copy = copy_cursor()
      :ok = EntityOperations.delete(Project, other_project.id)
      stamp = stamp_above(task)

      :ok = EntityOperations.update(Todo, task.id, %{title: "edited"}, stamp: stamp + 1_000)

      :ok =
        EntityOperations.update(Todo, task.id, %{project_id: project.id}, stamp: stamp + 1_000)

      write =
        update_write(Todo, task.id, %{"project_id" => other_project.id},
          base_revisions: base_revisions(task),
          stamp: stamp
        )

      assert {:ok, %{"status" => "confirmed", "overridden_values" => %{"0" => _lost}}} =
               run(envelope([write], copy: copy), server())

      assert EntityOperations.get(Project, other_project.id) == nil

      project_id = project.id

      assert %Todo{project_id: ^project_id} = EntityOperations.get(Todo, task.id)
    end

    test "brings back rows deleted after the copy that a call's edges point at" do
      board = DB.create!(Board.new())
      project_1 = create_project()
      project_2 = create_project()
      copy = copy_cursor()
      :ok = EntityOperations.delete(Project, project_1.id)
      :ok = EntityOperations.delete(Project, project_2.id)
      stamp = stamp_above(board)

      writes = [
        edge_write("add_relationship", Board, board.id, "projects", project_1.id, stamp: stamp),
        same_call(
          edge_write("add_relationship", Board, board.id, "projects", project_2.id, stamp: stamp)
        )
      ]

      assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes, copy: copy), server())

      assert EntityOperations.get(Project, project_1.id)
      assert EntityOperations.get(Project, project_2.id)
      assert count_edges(Board, :projects, board.id, project_1.id) == 1
      assert count_edges(Board, :projects, board.id, project_2.id) == 1
    end

    test "brings back a row deleted after the copy that an edge of an update's call points at" do
      board = DB.create!(Board.new())
      project = create_project()
      copy = copy_cursor()
      :ok = EntityOperations.delete(Project, project.id)
      stamp = stamp_above(board)

      writes = [
        update_write(Board, board.id, %{"name" => "renamed"},
          base_revisions: base_revisions(board),
          stamp: stamp
        ),
        same_call(
          edge_write("add_relationship", Board, board.id, "projects", project.id, stamp: stamp)
        )
      ]

      assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes, copy: copy), server())

      assert EntityOperations.get(Project, project.id)
      assert count_edges(Board, :projects, board.id, project.id) == 1
    end

    test "brings back a row deleted after the copy that a link of a create's call points at" do
      project = create_project()
      copy = copy_cursor()
      :ok = EntityOperations.delete(Project, project.id)
      id = Entity.generate_id()

      writes = [
        create_write(Board, id, %{}),
        same_call(edge_write("add_relationship", Board, id, "projects", project.id))
      ]

      assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes, copy: copy), server())

      assert EntityOperations.get(Project, project.id)
      assert count_edges(Board, :projects, id, project.id) == 1
    end

    # Brought back for its own link, the deleted row would hold the id the create is about to use.
    test "creates a row deleted after the copy anew when a link of its call points at itself" do
      row =
        [name: "old", rule: "none"]
        |> Labelled.new()
        |> DB.create!()

      copy = copy_cursor()
      :ok = EntityOperations.delete(Labelled, row.id)

      writes = [
        create_write(Labelled, row.id, %{"name" => "new", "rule" => "none"}),
        same_call(edge_write("add_relationship", Labelled, row.id, "peers", row.id))
      ]

      assert {:ok, %{"status" => "confirmed"}} = run(envelope(writes, copy: copy), server())

      assert EntityOperations.get(Labelled, row.id).name == "new"
      assert count_edges(Labelled, :peers, row.id, row.id) == 1
    end

    test "brings back the rows deleted after the copy that a row it brings back points at" do
      project = create_project()
      task = create_task(project)
      copy = copy_cursor()
      :ok = EntityOperations.delete(Todo, task.id)
      :ok = EntityOperations.delete(Project, project.id)
      subtask_id = Entity.generate_id()

      write = create_write(Subtask, subtask_id, %{"task_id" => task.id})

      assert {:ok, %{"status" => "confirmed"}} = run(envelope([write], copy: copy), server())

      project_id = project.id

      assert EntityOperations.get(Project, project.id)
      assert %Todo{project_id: ^project_id} = EntityOperations.get(Todo, task.id)
      assert EntityOperations.get(Subtask, subtask_id)
    end

    test "brings back a row of a chain that a row of the chain points at through two references" do
      project = create_project()

      task =
        %{origin_id: project.id, project_id: project.id}
        |> Todo.new()
        |> DB.create!()

      copy = copy_cursor()
      :ok = EntityOperations.delete(Todo, task.id)
      :ok = EntityOperations.delete(Project, project.id)
      subtask_id = Entity.generate_id()

      write = create_write(Subtask, subtask_id, %{"task_id" => task.id})

      assert {:ok, %{"status" => "confirmed"}} = run(envelope([write], copy: copy), server())

      project_id = project.id

      assert EntityOperations.get(Project, project.id)

      assert %Todo{origin_id: ^project_id, project_id: ^project_id} =
               EntityOperations.get(Todo, task.id)

      assert EntityOperations.get(Subtask, subtask_id)
    end

    test "brings back nothing of a chain one of whose rows can't come back" do
      project = create_project(%{code: "taken"})
      task = create_task(project)
      copy = copy_cursor()
      :ok = EntityOperations.delete(Todo, task.id)
      :ok = EntityOperations.delete(Project, project.id)
      create_project(%{code: "taken"})

      write = create_write(Subtask, Entity.generate_id(), %{"task_id" => task.id})

      assert run(envelope([write], copy: copy), server()) == rejected(0, %{task_id: [:not_found]})

      assert EntityOperations.get(Todo, task.id) == nil
      assert EntityOperations.get(Project, project.id) == nil
    end

    test "brings back a row deleted after the copy by another replica of the same user" do
      user = create_user("other-replica@example.com")
      project = create_project()
      copy = copy_cursor()

      assert {:ok, %{"status" => "confirmed"}} =
               run(
                 envelope([seen_delete(project, stamp_above(project))], copy: copy),
                 server(user.id)
               )

      task_id = Entity.generate_id()
      write = create_write(Todo, task_id, %{"project_id" => project.id})

      assert {:ok, %{"status" => "confirmed"}} =
               run(envelope([write], copy: copy), server(user.id))

      assert EntityOperations.get(Project, project.id)
      assert EntityOperations.get(Todo, task_id)
    end

    test "refuses a create pointing at a row an earlier write of the batch deleted" do
      project = create_project()
      copy = copy_cursor()

      writes = [
        seen_delete(project, stamp_above(project)),
        create_write(Todo, Entity.generate_id(), %{"project_id" => project.id})
      ]

      assert run(envelope(writes, copy: copy), server()) ==
               rejected(1, %{project_id: [:not_found]})
    end

    test "refuses a create pointing at a row an earlier batch of the writer's replica deleted after the copy" do
      project = create_project()
      replica_id = UUID.uuid4()
      copy = copy_cursor()
      delete = seen_delete(project, stamp_above(project))

      assert {:ok, %{"status" => "confirmed"}} =
               run(envelope([delete], replica_id: replica_id, copy: copy), server())

      create = create_write(Todo, Entity.generate_id(), %{"project_id" => project.id})

      assert run(envelope([create], replica_id: replica_id, seq: 2, copy: copy), server()) ==
               rejected(0, %{project_id: [:not_found]})

      assert EntityOperations.get(Project, project.id) == nil
    end

    test "brings back nothing of a chain a row of which the writer's replica deleted" do
      project = create_project()
      task = create_task(project)
      replica_id = UUID.uuid4()
      copy = copy_cursor()
      :ok = EntityOperations.delete(Todo, task.id)
      delete = seen_delete(project, stamp_above(project))

      assert {:ok, %{"status" => "confirmed"}} =
               run(envelope([delete], replica_id: replica_id, copy: copy), server())

      create = create_write(Subtask, Entity.generate_id(), %{"task_id" => task.id})

      assert run(envelope([create], replica_id: replica_id, seq: 2, copy: copy), server()) ==
               rejected(0, %{task_id: [:not_found]})

      assert EntityOperations.get(Todo, task.id) == nil
    end

    test "refuses a create pointing at a user deleted after the copy" do
      user = create_user("deleted-keeper@example.com")
      copy = copy_cursor()
      :ok = EntityOperations.delete(Module14, user.id)

      write = create_write(WriteBatchModule12, Entity.generate_id(), %{"keeper_id" => user.id})

      assert run(envelope([write], copy: copy), server(user.id)) ==
               rejected(0, %{keeper_id: [:not_found]})

      assert EntityOperations.get(Module14, user.id) == nil
    end

    test "refuses a create pointing at a row deleted at or before the copy" do
      project = create_project()
      :ok = EntityOperations.delete(Project, project.id)
      copy = copy_cursor()

      write = create_write(Todo, Entity.generate_id(), %{"project_id" => project.id})

      assert run(envelope([write], copy: copy), server()) ==
               rejected(0, %{project_id: [:not_found]})
    end

    test "refuses a create pointing at a row deleted after the copy under another model" do
      project = create_project()
      copy = copy_cursor()
      :ok = EntityOperations.delete(Project, project.id)

      {:ok, %Postgrex.Result{num_rows: 1}} =
        Connection.query(
          ~s|UPDATE "hologram_system"."oplog" SET "data_model_id" = 0 | <>
            ~s|WHERE "entity_id" = $1 AND "op" = 'delete'|,
          [Codec.encode(project.id, :id)]
        )

      write = create_write(Todo, Entity.generate_id(), %{"project_id" => project.id})

      assert run(envelope([write], copy: copy), server()) ==
               rejected(0, %{project_id: [:not_found]})
    end

    test "refuses a create pointing at a row deleted after the copy whose unique value was taken since" do
      project = create_project(%{code: "taken"})
      copy = copy_cursor()
      :ok = EntityOperations.delete(Project, project.id)
      create_project(%{code: "taken"})

      write = create_write(Todo, Entity.generate_id(), %{"project_id" => project.id})

      assert run(envelope([write], copy: copy), server()) ==
               rejected(0, %{project_id: [:not_found]})

      assert EntityOperations.get(Project, project.id) == nil
    end

    test "refuses a create pointing at a row deleted after the copy that the writer may not read" do
      project = create_project(%{hidden: true})
      copy = copy_cursor()
      :ok = EntityOperations.delete(Project, project.id)

      write = create_write(Todo, Entity.generate_id(), %{"project_id" => project.id})

      assert run(envelope([write], copy: copy), server()) ==
               rejected(0, %{project_id: [:not_found]})

      assert EntityOperations.get(Project, project.id) == nil
    end

    test "refuses a create pointing at a row deleted since when the batch names no copy" do
      project = create_project()
      :ok = EntityOperations.delete(Project, project.id)

      write = create_write(Todo, Entity.generate_id(), %{"project_id" => project.id})

      assert run(envelope([write]), server()) == rejected(0, %{project_id: [:not_found]})
    end

    test "refuses a create pointing at a row deleted since when the copy is of another log" do
      project = create_project()
      copy = copy_cursor("0123456789abcdef0123456789abcdef")
      :ok = EntityOperations.delete(Project, project.id)

      write = create_write(Todo, Entity.generate_id(), %{"project_id" => project.id})

      assert run(envelope([write], copy: copy), server()) ==
               rejected(0, %{project_id: [:not_found]})
    end

    test "brings back a row deleted after the copy that an update newer than the delete edits" do
      project = create_project()
      task = create_task(project)
      copy = copy_cursor()
      deleted_stamp = stamp_above(task)
      :ok = EntityOperations.delete(Todo, task.id, stamp: deleted_stamp)

      write =
        update_write(Todo, task.id, %{"title" => "edited"},
          base_revisions: base_revisions(task),
          stamp: deleted_stamp + 1
        )

      assert {:ok, %{"status" => "confirmed", "overridden_values" => overridden_values}} =
               run(envelope([write], copy: copy), server())

      assert overridden_values == %{}

      project_id = project.id

      assert %Todo{project_id: ^project_id, title: "edited"} =
               EntityOperations.get(Todo, task.id)
    end

    test "drops an update of a row deleted after the copy that the delete is newer than" do
      project = create_project()
      task = create_task(project)
      copy = copy_cursor()
      deleted_stamp = stamp_above(task)
      :ok = EntityOperations.delete(Todo, task.id, stamp: deleted_stamp)

      writes = [
        update_write(Todo, task.id, %{"title" => "edited"},
          base_revisions: base_revisions(task),
          stamp: deleted_stamp
        ),
        update_write(Project, project.id, %{"name" => "renamed"},
          base_revisions: base_revisions(project),
          stamp: stamp_above(project)
        )
      ]

      assert {:ok, %{"status" => "confirmed", "overridden_values" => overridden_values}} =
               run(envelope(writes, copy: copy), server())

      assert overridden_values == %{"0" => %{"title" => "edited"}}

      assert EntityOperations.get(Todo, task.id) == nil
      assert %Project{name: "renamed"} = EntityOperations.get(Project, project.id)
    end

    test "drops the moves of a write the delete is newer than on a row another write brought back" do
      row = create_counter(5)
      copy = copy_cursor()
      older_stamp = stamp_above(row)
      deleted_stamp = older_stamp + 1_000
      :ok = EntityOperations.delete(Module20, row.id, stamp: deleted_stamp)

      restore = update_write(Module20, row.id, %{"label" => "back"}, stamp: deleted_stamp + 1_000)
      assert {:ok, %{"status" => "confirmed"}} = run(envelope([restore], copy: copy), server())

      write =
        update_write(Module20, row.id, nil,
          attribute_ops: %{"count" => %{"increment" => 1}},
          stamp: older_stamp
        )

      assert {:ok, %{"status" => "confirmed", "overridden_values" => overridden_values}} =
               run(envelope([write], copy: copy), server())

      assert overridden_values == %{
               "0" => %{"$attribute_ops" => %{"count" => %{"increment" => 1}}}
             }

      assert %Module20{count: 5, label: "back"} = EntityOperations.get(Module20, row.id)
    end

    test "applies the moves of a write newer than the delete on a row another write brought back" do
      row = create_counter(5)
      copy = copy_cursor()
      deleted_stamp = stamp_above(row)
      :ok = EntityOperations.delete(Module20, row.id, stamp: deleted_stamp)

      restore = update_write(Module20, row.id, %{"label" => "back"}, stamp: deleted_stamp + 1_000)
      assert {:ok, %{"status" => "confirmed"}} = run(envelope([restore], copy: copy), server())

      write =
        update_write(Module20, row.id, nil,
          attribute_ops: %{"count" => %{"increment" => 1}},
          stamp: deleted_stamp + 1
        )

      assert {:ok, %{"status" => "confirmed", "overridden_values" => %{}}} =
               run(envelope([write], copy: copy), server())

      assert %Module20{count: 6} = EntityOperations.get(Module20, row.id)
    end

    test "drops a write the delete is newer than on a row a write of the same batch brought back" do
      row = create_counter(5)
      copy = copy_cursor()
      older_stamp = stamp_above(row)
      deleted_stamp = older_stamp + 1_000
      :ok = EntityOperations.delete(Module20, row.id, stamp: deleted_stamp)

      writes = [
        update_write(Module20, row.id, %{"label" => "back"}, stamp: deleted_stamp + 1_000),
        update_write(Module20, row.id, nil,
          attribute_ops: %{"count" => %{"increment" => 1}},
          stamp: older_stamp
        )
      ]

      assert {:ok, %{"status" => "confirmed", "overridden_values" => overridden_values}} =
               run(envelope(writes, copy: copy), server())

      assert overridden_values == %{
               "1" => %{"$attribute_ops" => %{"count" => %{"increment" => 1}}}
             }

      assert %Module20{count: 5, label: "back"} = EntityOperations.get(Module20, row.id)
    end

    test "drops a value write the delete is newer than on a row another write brought back" do
      row = create_counter(5)
      copy = copy_cursor()
      older_stamp = stamp_above(row)
      deleted_stamp = older_stamp + 1_000
      :ok = EntityOperations.delete(Module20, row.id, stamp: deleted_stamp)

      restore = update_write(Module20, row.id, %{"views" => 9}, stamp: deleted_stamp + 1_000)
      assert {:ok, %{"status" => "confirmed"}} = run(envelope([restore], copy: copy), server())

      write = update_write(Module20, row.id, %{"label" => "older"}, stamp: older_stamp)

      assert run(envelope([write], copy: copy), server()) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{"0" => %{"label" => "older"}},
                  "replacement_values" => %{}
                }}

      assert %Module20{label: nil, views: 9} = EntityOperations.get(Module20, row.id)
    end

    test "applies the moves of a write without a copy on a row brought back after its delete" do
      row = create_counter(5)
      copy = copy_cursor()
      older_stamp = stamp_above(row)
      deleted_stamp = older_stamp + 1_000
      :ok = EntityOperations.delete(Module20, row.id, stamp: deleted_stamp)

      restore = update_write(Module20, row.id, %{"label" => "back"}, stamp: deleted_stamp + 1_000)
      assert {:ok, %{"status" => "confirmed"}} = run(envelope([restore], copy: copy), server())

      write =
        update_write(Module20, row.id, nil,
          attribute_ops: %{"count" => %{"increment" => 1}},
          stamp: older_stamp
        )

      assert {:ok, %{"status" => "confirmed", "overridden_values" => %{}}} =
               run(envelope([write]), server())

      assert %Module20{count: 6} = EntityOperations.get(Module20, row.id)
    end

    test "drops an edge write the delete is newer than on a row another write brought back" do
      board = DB.create!(Board.new())
      project = create_project()
      copy = copy_cursor()
      older_stamp = stamp_above(board)
      deleted_stamp = older_stamp + 1_000
      :ok = EntityOperations.delete(Board, board.id, stamp: deleted_stamp)

      restore = update_write(Board, board.id, %{"name" => "back"}, stamp: deleted_stamp + 1_000)
      assert {:ok, %{"status" => "confirmed"}} = run(envelope([restore], copy: copy), server())

      writes = [
        update_write(Board, board.id, %{"name" => "older"}, stamp: older_stamp),
        same_call(
          edge_write("add_relationship", Board, board.id, "projects", project.id,
            stamp: older_stamp
          )
        )
      ]

      assert {:ok, %{"status" => "confirmed", "overridden_values" => overridden_values}} =
               run(envelope(writes, copy: copy), server())

      assert overridden_values == %{
               "0" => %{"name" => "older"},
               "1" => %{"projects" => project.id}
             }

      assert %Board{name: "back"} = EntityOperations.get(Board, board.id)
      assert count_edges(Board, :projects, board.id, project.id) == 0

      edge =
        edge_write("add_relationship", Board, board.id, "projects", project.id,
          stamp: older_stamp
        )

      assert {:ok,
              %{"status" => "confirmed", "overridden_values" => %{"0" => %{"projects" => _id}}}} =
               run(envelope([edge], copy: copy), server())

      assert count_edges(Board, :projects, board.id, project.id) == 0
    end

    test "brings back a row deleted after the copy that an edge write newer than the delete edits" do
      board =
        %{name: "kept"}
        |> Board.new()
        |> DB.create!()

      project = create_project()
      copy = copy_cursor()
      deleted_stamp = stamp_above(board)
      :ok = EntityOperations.delete(Board, board.id, stamp: deleted_stamp)

      write =
        edge_write("add_relationship", Board, board.id, "projects", project.id,
          stamp: deleted_stamp + 1
        )

      assert {:ok, %{"status" => "confirmed"}} = run(envelope([write], copy: copy), server())

      assert %Board{name: "kept"} = EntityOperations.get(Board, board.id)
      assert count_edges(Board, :projects, board.id, project.id) == 1
    end

    test "answers the moves of a dropped update of a row deleted after the copy" do
      row = create_counter(5)
      copy = copy_cursor()
      deleted_stamp = stamp_above(row)
      :ok = EntityOperations.delete(Module20, row.id, stamp: deleted_stamp)

      write =
        update_write(Module20, row.id, %{"label" => "edited"},
          attribute_ops: %{"count" => %{"increment" => 1}},
          stamp: deleted_stamp
        )

      assert {:ok, %{"status" => "confirmed", "overridden_values" => overridden_values}} =
               run(envelope([write], copy: copy), server())

      assert overridden_values == %{
               "0" => %{
                 "$attribute_ops" => %{"count" => %{"increment" => 1}},
                 "label" => "edited"
               }
             }

      assert EntityOperations.get(Module20, row.id) == nil
    end

    test "answers the edges of the call of a dropped update of a row deleted after the copy" do
      board = DB.create!(Board.new())
      project = create_project()
      copy = copy_cursor()
      deleted_stamp = stamp_above(board)
      :ok = EntityOperations.delete(Board, board.id, stamp: deleted_stamp)

      writes = [
        update_write(Board, board.id, %{"name" => "renamed"}, stamp: deleted_stamp),
        same_call(
          edge_write("add_relationship", Board, board.id, "projects", project.id,
            stamp: deleted_stamp
          )
        )
      ]

      assert {:ok, %{"status" => "confirmed", "overridden_values" => overridden_values}} =
               run(envelope(writes, copy: copy), server())

      assert overridden_values == %{
               "0" => %{"name" => "renamed"},
               "1" => %{"projects" => project.id}
             }
    end

    test "drops an edge write of a row deleted after the copy that the delete is newer than" do
      board = DB.create!(Board.new())
      project = create_project()
      other_project = create_project()
      copy = copy_cursor()
      deleted_stamp = stamp_above(board)
      :ok = EntityOperations.delete(Board, board.id, stamp: deleted_stamp)

      writes = [
        edge_write("add_relationship", Board, board.id, "projects", project.id,
          stamp: deleted_stamp
        ),
        same_call(
          edge_write("add_relationship", Board, board.id, "projects", other_project.id,
            stamp: deleted_stamp
          )
        ),
        update_write(Project, project.id, %{"name" => "renamed"},
          base_revisions: base_revisions(project),
          stamp: stamp_above(project)
        )
      ]

      assert {:ok, %{"status" => "confirmed", "overridden_values" => overridden_values}} =
               run(envelope(writes, copy: copy), server())

      assert overridden_values == %{
               "0" => %{"projects" => project.id},
               "1" => %{"projects" => other_project.id}
             }

      assert EntityOperations.get(Board, board.id) == nil
      assert %Project{name: "renamed"} = EntityOperations.get(Project, project.id)
    end

    test "refuses an update of a row an earlier batch of the writer's replica deleted after the copy" do
      task = create_task(create_project())
      replica_id = UUID.uuid4()
      copy = copy_cursor()
      deleted_stamp = stamp_above(task)
      delete = seen_delete(task, deleted_stamp)

      assert {:ok, %{"status" => "confirmed"}} =
               run(envelope([delete], replica_id: replica_id, copy: copy), server())

      update =
        update_write(Todo, task.id, %{"title" => "edited"},
          base_revisions: base_revisions(task),
          stamp: deleted_stamp + 1
        )

      assert run(envelope([update], replica_id: replica_id, seq: 2, copy: copy), server()) ==
               rejected(0, :entity_not_found)

      assert EntityOperations.get(Todo, task.id) == nil
    end

    test "refuses an update of a row deleted since when the batch names no copy" do
      task = create_task(create_project())
      deleted_stamp = stamp_above(task)
      :ok = EntityOperations.delete(Todo, task.id, stamp: deleted_stamp)

      write =
        update_write(Todo, task.id, %{"title" => "edited"},
          base_revisions: base_revisions(task),
          stamp: deleted_stamp + 1
        )

      assert run(envelope([write]), server()) == rejected(0, :entity_not_found)
    end

    test "keeps a batch the evaluator refused, with what it carried and the answer it got" do
      user = create_user("refused@example.com")
      replica_id = UUID.uuid4()
      write = create_write(WriteBatchModule1, Entity.generate_id(), %{"public" => false})
      raw = envelope([write], replica_id: replica_id)

      assert {:ok, %{"status" => "rejected"} = answer} = run(raw, server(user.id))

      user_id = user.id

      assert %{actor_id: ^user_id, result: ^answer} = record(replica_id, 1)
      assert recorded_writes(replica_id, 1) == raw["writes"]
    end

    test "keeps a refused batch without its replica token" do
      user = create_user("refused-token@example.com")
      replica_id = UUID.uuid4()
      write = create_write(WriteBatchModule1, Entity.generate_id(), %{"public" => false})

      raw =
        [write]
        |> envelope(replica_id: replica_id)
        |> Map.put("replica_token", "secret-token")

      assert {:ok, %{"status" => "rejected"}} = run(raw, server(user.id))

      statement = """
      SELECT to_jsonb("write_batch")::text FROM "hologram_system"."write_batch"
      WHERE "replica_id" = $1
      """

      {:ok, %Postgrex.Result{rows: [[row]]}} =
        Connection.query(statement, [Codec.encode(replica_id, :uuid)])

      assert row =~ write["entity_id"]
      refute row =~ "secret-token"
    end

    test "refuses a create holding a NUL, for a signed-in user and a visitor" do
      user = create_user("create-nul@example.com")

      for session <- [server(user.id), server()] do
        id = Entity.generate_id()
        write = create_write(WriteBatchModule5, id, %{"title" => "a\0b"})

        assert run(envelope([write]), session) ==
                 rejected(0, %{title: [{:type, :string}]})

        assert EntityOperations.get(WriteBatchModule5, id) == nil
      end
    end

    test "refuses an update holding a NUL and leaves the row as it was" do
      user = create_user("update-nul@example.com")

      channel =
        [name: "open"]
        |> Channel.new()
        |> DB.create!()

      write =
        update_write(Channel, channel.id, %{"name" => "a\0b"}, stamp: stamp_above(channel))

      assert run(envelope([write]), server(user.id)) ==
               rejected(0, %{name: [{:type, :string}]})

      assert EntityOperations.get(Channel, channel.id).name == "open"
    end

    test "refuses a create holding a date or datetime that can't be stored" do
      user = create_user("create-range@example.com")

      for session <- [server(user.id), server()],
          {name, value, type} <- [
            {:held_on, "-5000-01-01", :date},
            {:starts_at, "-5000-01-01T00:00:00.000000Z", :datetime}
          ] do
        id = Entity.generate_id()
        write = create_write(WriteBatchModule7, id, %{Atom.to_string(name) => value})

        assert run(envelope([write]), session) == rejected(0, %{name => [{:type, type}]})
        assert EntityOperations.get(WriteBatchModule7, id) == nil
      end
    end

    test "refuses an update holding a value that can't be stored" do
      user = create_user("update-range@example.com")

      row =
        [title: "kept"]
        |> WriteBatchModule7.new()
        |> DB.create!()

      for session <- [server(user.id), server()],
          {name, value, type} <- [
            {:held_on, "-5000-01-01", :date},
            {:starts_at, "-5000-01-01T00:00:00.000000Z", :datetime},
            {:title, "a\0b", :string}
          ] do
        write =
          update_write(WriteBatchModule7, row.id, %{Atom.to_string(name) => value},
            stamp: stamp_above(row)
          )

        assert run(envelope([write]), session) == rejected(0, %{name => [{:type, type}]})
      end

      assert %{held_on: nil, starts_at: nil, title: "kept"} =
               EntityOperations.get(WriteBatchModule7, row.id)
    end

    # The writer only sees the values that win, and a losing one goes into the answer, stored as
    # jsonb, which can't hold a NUL.
    test "refuses an update whose NUL would lose the merge" do
      user = create_user("losing-nul@example.com")

      channel =
        [name: "open"]
        |> Channel.new()
        |> DB.create!()

      newer = channel.__meta__.revisions.name + 1_000_000

      set_revisions(Channel, channel.id, %{"name" => newer})

      write =
        update_write(Channel, channel.id, %{"name" => "a\0b"},
          base_revisions: %{"name" => channel.__meta__.revisions.name},
          stamp: newer - 1
        )

      assert run(envelope([write]), server(user.id)) ==
               rejected(0, %{name: [{:type, :string}]})

      assert EntityOperations.get(Channel, channel.id).name == "open"
    end

    test "refuses a batch holding a date it can't read, naming the write and the field" do
      write =
        create_write(WriteBatchModule7, Entity.generate_id(), %{"held_on" => "-10000-01-01"})

      assert run(envelope([write]), server()) == rejected(0, %{held_on: [{:type, :date}]})
    end

    test "refuses a batch holding a datetime it can't read, naming the write and the field" do
      write =
        create_write(WriteBatchModule7, Entity.generate_id(), %{
          "starts_at" => "10000-01-01T00:00:00.000000Z"
        })

      assert run(envelope([write]), server()) == rejected(0, %{starts_at: [{:type, :datetime}]})
    end

    test "keeps a signed-in user's batch holding a date it can't read" do
      user = create_user("unread-date@example.com")
      replica_id = UUID.uuid4()

      write =
        create_write(WriteBatchModule7, Entity.generate_id(), %{"held_on" => "-10000-01-01"})

      raw = envelope([write], replica_id: replica_id)

      assert {:ok, %{"status" => "rejected"} = answer} = run(raw, server(user.id))

      user_id = user.id

      assert %{actor_id: ^user_id, result: ^answer} = record(replica_id, 1)
      assert recorded_writes(replica_id, 1) == raw["writes"]
    end

    test "keeps nothing of a visitor's batch holding a date it can't read" do
      replica_id = UUID.uuid4()

      write =
        create_write(WriteBatchModule7, Entity.generate_id(), %{"held_on" => "-10000-01-01"})

      assert {:ok, %{"status" => "rejected"}} =
               run(envelope([write], replica_id: replica_id), server())

      assert record(replica_id, 1) == nil
    end

    test "answers a repeat of a batch holding a date it can't read from its record" do
      user = create_user("unread-repeat@example.com")
      replica_id = UUID.uuid4()

      write =
        create_write(WriteBatchModule7, Entity.generate_id(), %{"held_on" => "-10000-01-01"})

      raw = envelope([write], replica_id: replica_id)

      assert {:ok, answer} = run(raw, server(user.id))

      other_write =
        create_write(WriteBatchModule7, Entity.generate_id(), %{
          "starts_at" => "10000-01-01T00:00:00Z"
        })

      assert run(%{raw | "writes" => [other_write]}, server(user.id)) == {:ok, answer}
    end

    test "refuses another batch holding a date it can't read under a number already recorded" do
      user = create_user("unread-taken@example.com")
      replica_id = UUID.uuid4()

      write =
        create_write(WriteBatchModule7, Entity.generate_id(), %{"held_on" => "-10000-01-01"})

      first = envelope([public_write(Entity.generate_id())], replica_id: replica_id)

      assert {:ok, %{"status" => "confirmed"}} = run(first, server(user.id))

      assert run(envelope([write], replica_id: replica_id), server(user.id)) ==
               rejected(nil, :seq_taken)
    end

    test "refuses another session's pair on a batch holding a date it can't read" do
      user = create_user("unread-owner@example.com")
      other = create_user("unread-other@example.com")
      replica_id = UUID.uuid4()

      write =
        create_write(WriteBatchModule7, Entity.generate_id(), %{"held_on" => "-10000-01-01"})

      raw = envelope([write], replica_id: replica_id)

      assert {:ok, %{"status" => "rejected"}} = run(raw, server(user.id))
      assert run(raw, server(other.id)) == rejected(nil, :taken_by_another_actor)
    end

    test "refuses an edge to a row the server doesn't have" do
      source = create_source()
      write = edge_write("add_relationship", Module16, source.id, "secrets", Entity.generate_id())

      assert run(envelope([write]), server()) == rejected(0, %{secrets: [:not_found]})
    end

    test "takes back the values of a call whose edge names a missing row" do
      ticket = create_ticket("open")

      writes = [
        update_write(WriteBatchModule6, ticket.id, %{"status" => "closed"},
          stamp: stamp_above(ticket)
        ),
        same_call(
          edge_write(
            "add_relationship",
            WriteBatchModule6,
            ticket.id,
            "tags",
            Entity.generate_id()
          )
        )
      ]

      assert run(envelope(writes), server()) == rejected(0, %{tags: [:not_found]})
      assert EntityOperations.get(WriteBatchModule6, ticket.id).status == "open"
    end

    test "takes back a create whose call links a missing row" do
      id = Entity.generate_id()

      writes = [
        create_write(Board, id, %{}),
        same_call(edge_write("add_relationship", Board, id, "projects", Entity.generate_id()))
      ]

      assert run(envelope(writes), server()) == rejected(0, %{projects: [:not_found]})
      assert EntityOperations.get(Board, id) == nil
    end

    test "refuses a create whose id a row already holds, and leaves that row alone" do
      row =
        [title: "first"]
        |> WriteBatchModule7.new()
        |> DB.create!()

      write = create_write(WriteBatchModule7, row.id, %{"title" => "second"})

      assert run(envelope([write]), server()) == rejected(0, %{id: [:unique]})
      assert EntityOperations.get(WriteBatchModule7, row.id).title == "first"
    end

    test "refuses a batch creating one id twice, and keeps neither row" do
      id = Entity.generate_id()

      writes = [
        create_write(WriteBatchModule7, id, %{"title" => "first"}),
        create_write(WriteBatchModule7, id, %{"title" => "second"})
      ]

      assert run(envelope(writes), server()) == rejected(1, %{id: [:unique]})
      assert EntityOperations.get(WriteBatchModule7, id) == nil
    end

    # A session can outlive its user's row, and the grant a create hands its creator names that row.
    test "refuses a create by a signed-in user whose row is gone" do
      id = Entity.generate_id()
      write = create_write(WriteBatchModule5, id, %{"title" => "x"})

      assert run(envelope([write]), server(Entity.generate_id())) ==
               rejected(0, :actor_not_found)

      assert EntityOperations.get(WriteBatchModule5, id) == nil
    end

    test "refuses a job's create by a signed-in user whose row is gone" do
      id = Entity.generate_id()
      write = create_write(JobModule1, id, %{})

      assert run(envelope([write]), server(Entity.generate_id())) ==
               rejected(0, :actor_not_found)

      assert EntityOperations.get(JobModule1, id) == nil
    end

    test "names only the missing user for a job's create that has other violations" do
      id = Entity.generate_id()
      write = create_write(JobModule4, id, %{"label" => "too long"})

      assert run(envelope([write]), server(Entity.generate_id())) ==
               rejected(0, :actor_not_found)
    end

    test "refuses a create whose id is text but no entity id" do
      write = create_write(WriteBatchModule7, "NOT-AN-ID", %{"title" => "x"})

      assert run(envelope([write]), server()) == rejected(0, %{id: [{:type, :id}]})
    end

    test "refuses an edge whose target is text but no entity id" do
      source = create_source()
      write = edge_write("add_relationship", Module16, source.id, "secrets", "nope")

      assert run(envelope([write]), server()) == rejected(0, %{secrets: [{:type, :id}]})
    end

    test "keeps a refused batch holding a NUL, with the NUL spelled as U+FFFD" do
      user = create_user("refused-nul@example.com")
      replica_id = UUID.uuid4()
      id = Entity.generate_id()
      write = update_write(WriteBatchModule5, id, %{"title" => "a\0b"})
      raw = envelope([write], replica_id: replica_id)

      assert run(raw, server(user.id)) == rejected(0, :entity_not_found)

      assert [%{"new_data" => %{"title" => "a�b"}}] = recorded_writes(replica_id, 1)
    end

    test "answers a refused batch sent again from its record without evaluating it again" do
      user = create_user("resender@example.com")
      id = Entity.generate_id()
      raw = envelope([update_write(WriteBatchModule1, id, %{"priority" => 9})])

      assert run(raw, server(user.id)) == rejected(0, :entity_not_found)

      # The world changed between the two sends - a second evaluation would find the row and land
      # the update - and the answer did not, which is what proves it came from the record.
      create_authored(user, id: id, priority: 5)

      assert run(raw, server(user.id)) == rejected(0, :entity_not_found)
      assert EntityOperations.get(WriteBatchModule1, id).priority == 5
    end

    # A user id no user entity can have - an app's own serial id - is recorded as nobody, a
    # visitor's batch, since the record's actor is a user as the data layer stores one.
    test "lands a batch from a user id no user entity can have, recorded with no actor" do
      replica_id = UUID.uuid4()
      id = Entity.generate_id()
      raw = envelope([public_write(id)], replica_id: replica_id)

      assert {:ok, %{"status" => "confirmed"} = answer} = run(raw, server(7))

      assert EntityOperations.get(WriteBatchModule2, id) != nil
      assert record(replica_id, 1).actor_id == nil
      assert [%{actor_id: nil}] = oplog_rows(replica_id)

      # Sent again, it is answered from its record rather than applied twice.
      assert run(raw, server(7)) == {:ok, answer}
    end

    test "keeps nothing of a batch refused under a user id no user entity can have" do
      replica_id = UUID.uuid4()
      id = Entity.generate_id()
      write = create_write(WriteBatchModule1, id, %{"public" => false})

      message = "not allowed to create Hologram.Test.Fixtures.WriteBatch.Module1 #{inspect(id)}"

      assert run(envelope([write], replica_id: replica_id), server(7)) ==
               rejected(0, %Hologram.AccessDeniedError{message: message})

      assert record(replica_id, 1) == nil
    end

    test "replays a batch of a user id no user entity can have to a visitor, and not to a user" do
      user = create_user("foreign-replay@example.com")
      batch = envelope([public_write(Entity.generate_id())])

      assert {:ok, %{"status" => "confirmed"} = answer} = run(batch, server(7))

      assert run(batch, server(user.id)) == rejected(nil, :taken_by_another_actor)
      assert run(batch, server()) == {:ok, answer}
    end

    test "records a job create under a user id no user entity can have to run under the rules" do
      id = Entity.generate_id()

      assert {:ok, %{"status" => "confirmed"}} =
               run(envelope([create_write(JobModule1, id, %{})]), server(7))

      assert %{actor_id: nil, actor_kind: :visitor} = EntityOperations.get(JobModule1, id)
    end

    test "records a signed-out visitor's job create to run under the rules" do
      id = Entity.generate_id()

      assert {:ok, %{"status" => "confirmed"}} =
               run(envelope([create_write(JobModule1, id, %{})]), server())

      assert %{actor_id: nil, actor_kind: :visitor} = EntityOperations.get(JobModule1, id)
    end

    # A grant naming the session's own user id beside a create would pass as the creator's grant if
    # the id were compared as sent. A user id no user entity can have derives no grant id, so the
    # batch is refused before any gate.
    test "refuses a creator's grant naming a user id no user entity can have" do
      entity_id = Entity.generate_id()

      writes = [
        create_write(WriteBatchModule5, entity_id, %{}),
        grant_write("abc", %WriteBatchModule5{id: entity_id}, :maintainer)
      ]

      assert run(envelope(writes), server("abc")) ==
               {:invalid, "write 1: a role grant's id is derived from the grant it names"}

      assert EntityOperations.get(WriteBatchModule5, entity_id) == nil
    end

    # Revoking one's own role passes the gate, so naming the session's own id would get past it if
    # the id were compared as sent. A user id no user entity can have derives no grant id, so the
    # batch is refused before the gate.
    test "refuses a revocation naming a user id no user entity can have as its own" do
      resource = create_shared()

      write = revocation_write("abc", resource, :member)

      assert run(envelope([write]), server("abc")) ==
               {:invalid, "write 0: a role grant's id is derived from the grant it names"}
    end

    # A grant naming an entity id passes the envelope, so a session whose user id no user entity can
    # have meets the gate, which reads it as nobody signed in.
    test "refuses a creator's grant under a session user id no user entity can have" do
      entity_id = Entity.generate_id()

      writes = [
        create_write(WriteBatchModule5, entity_id, %{}),
        grant_write(Entity.generate_id(), %WriteBatchModule5{id: entity_id}, :maintainer)
      ]

      message = "a role is granted only by a logged-in user - nobody is logged in"

      assert run(envelope(writes), server("abc")) ==
               rejected(1, %Hologram.AccessDeniedError{message: message})

      assert EntityOperations.get(WriteBatchModule5, entity_id) == nil
    end

    test "refuses a revocation under a session user id no user entity can have" do
      resource = create_shared()

      write = revocation_write(Entity.generate_id(), resource, :member)

      message = "a role is revoked only by a logged-in user - nobody is logged in"

      assert run(envelope([write]), server("abc")) ==
               rejected(0, %Hologram.AccessDeniedError{message: message})
    end

    test "keeps nothing of a batch refused under an anonymous session" do
      replica_id = UUID.uuid4()
      target_id = Entity.generate_id()
      write = create_write(Module3, Entity.generate_id(), %{"c_id" => target_id})
      raw = envelope([write], replica_id: replica_id)

      assert run(raw, server()) == rejected(0, %{c_id: [:not_found]})
      assert record(replica_id, 1) == nil

      # Nothing kept means no key taken: the same batch sent again is evaluated on its own, and
      # lands once the row its reference names exists.
      %{id: target_id}
      |> Module1.new()
      |> DB.create!()

      assert {:ok, %{"status" => "confirmed"}} = run(raw, server())
    end

    test "keeps nothing of a batch refused for its clock" do
      user = create_user("fastclock@example.com")
      replica_id = UUID.uuid4()
      a_year_ahead = (System.os_time(:millisecond) + 365 * 86_400_000) * 1000
      write = public_write(Entity.generate_id(), stamp: a_year_ahead)

      assert run(envelope([write], replica_id: replica_id), server(user.id)) ==
               rejected(0, :invalid_stamp)

      assert record(replica_id, 1) == nil
    end

    test "names the digest of the sync tokens the answer is sent under" do
      batch = envelope([public_write(Entity.generate_id())])

      assert {:ok, %{"status" => "confirmed", "sync_tokens_digest" => "digest-1"}} =
               FinalSeq.with_pinned(4_216, "digest-1", fn -> run(batch, server()) end)
    end

    test "names the digest of the sync tokens a replay is sent under, not the one the batch landed under" do
      %{holder: holder, write: write} = repeated_grant()
      batch = envelope([write])

      assert {:ok,
              %{"sync_tokens_digest" => "digest-1", "replacement_values" => replacement_values}} =
               FinalSeq.with_pinned(4_216, "digest-1", fn -> run(batch, server(holder.id)) end)

      assert {:ok,
              %{"sync_tokens_digest" => "digest-2", "replacement_values" => ^replacement_values}} =
               FinalSeq.with_pinned(4_216, "digest-2", fn -> run(batch, server(holder.id)) end)
    end

    test "names no digest of the sync tokens in an answer sent while none is known, whatever the batch landed under" do
      batch = envelope([public_write(Entity.generate_id())])

      FinalSeq.with_pinned(4_216, "digest-1", fn -> run(batch, server()) end)

      assert run(batch, server()) ==
               {:ok,
                %{
                  "status" => "confirmed",
                  "overridden_values" => %{},
                  "replacement_values" => %{}
                }}
    end

    test "names no digest of the sync tokens in a refusal" do
      raw = %{
        envelope([public_write(Entity.generate_id())])
        | "data_model_digest" => "fedcba9876543210fedcba9876543210"
      }

      assert {:ok, %{"status" => "rejected"} = answer} =
               FinalSeq.with_pinned(4_216, "digest-1", fn -> run(raw, server()) end)

      refute Map.has_key?(answer, "sync_tokens_digest")
    end

    test "records no digest of the sync tokens" do
      replica_id = UUID.uuid4()
      batch = envelope([public_write(Entity.generate_id())], replica_id: replica_id)

      FinalSeq.with_pinned(4_216, "digest-1", fn -> run(batch, server()) end)

      assert record(replica_id, 1).result ==
               %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}
    end

    test "keeps no writes of a batch that landed" do
      replica_id = UUID.uuid4()
      raw = envelope([public_write(Entity.generate_id())], replica_id: replica_id)

      assert {:ok, %{"status" => "confirmed"}} = run(raw, server())

      assert recorded_writes(replica_id, 1) == nil

      assert record(replica_id, 1).result ==
               %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}
    end

    test "leaves no effect of a refused batch" do
      user = create_user("noeffect@example.com")
      replica_id = UUID.uuid4()
      id = Entity.generate_id()
      write = create_write(Module19, id, %{"code" => "c"})

      assert {:ok, %{"status" => "rejected"}} =
               run(envelope([write], replica_id: replica_id), server(user.id))

      # The record is not an effect: it says the batch was refused, and nothing the batch wrote
      # survived it.
      assert record(replica_id, 1) != nil
      assert oplog_rows(replica_id) == []
      assert EntityOperations.get(Module19, id) == nil
    end

    test "refuses a batch whose replica and sequence number belong to another session" do
      sender = create_user("sender@example.com")
      other = create_user("other@example.com")
      batch = envelope([public_write(Entity.generate_id())])

      assert {:ok, %{"status" => "confirmed"}} = run(batch, server(sender.id))

      assert run(batch, server(other.id)) == rejected(nil, :taken_by_another_actor)

      # The record still belongs to the session that earned it.
      assert record(batch["replica_id"], 1).actor_id == sender.id
    end

    test "refuses another batch whose replica and sequence number belong to another actor" do
      user = create_user("pair-owner@example.com")
      other = create_user("pair-other@example.com")

      for {sender, claimant} <- [{user.id, other.id}, {user.id, nil}, {nil, user.id}] do
        batch = envelope([public_write(Entity.generate_id())])
        id = Entity.generate_id()
        claimed = envelope([public_write(id)], replica_id: batch["replica_id"])

        assert {:ok, %{"status" => "confirmed"}} = run(batch, server(sender))
        assert run(claimed, server(claimant)) == rejected(nil, :taken_by_another_actor)

        assert EntityOperations.get(WriteBatchModule2, id) == nil
      end
    end

    test "refuses a signed-in session's batch claimed anonymously" do
      sender = create_user("owner@example.com")
      batch = envelope([public_write(Entity.generate_id())])

      assert {:ok, %{"status" => "confirmed"}} = run(batch, server(sender.id))

      assert run(batch, server()) == rejected(nil, :taken_by_another_actor)
    end

    test "refuses an anonymous batch claimed by a signed-in session" do
      user = create_user("claimant@example.com")
      batch = envelope([public_write(Entity.generate_id())])

      assert {:ok, %{"status" => "confirmed"}} = run(batch, server())

      assert run(batch, server(user.id)) == rejected(nil, :taken_by_another_actor)
    end

    test "refuses a stamp running ahead of the server's clock and names the write" do
      id = Entity.generate_id()
      a_year_ahead = (System.os_time(:millisecond) + 365 * 86_400_000) * 1000
      replica_id = UUID.uuid4()
      write = public_write(id, stamp: a_year_ahead)

      assert run(envelope([write], replica_id: replica_id), server()) ==
               rejected(0, :invalid_stamp)

      assert EntityOperations.get(WriteBatchModule2, id) == nil
      assert record(replica_id, 1) == nil
    end

    test "refuses an edge stamped ahead of the server's clock and names the write" do
      source = create_source()
      linked = create_target()
      unlinked = create_target()

      :ok = EntityOperations.add_relationship(Module16, source.id, :secrets, linked.id)

      a_year_ahead = (System.os_time(:millisecond) + 365 * 86_400_000) * 1000

      for {op, target} <- [{"add_relationship", unlinked}, {"delete_relationship", linked}] do
        id = Entity.generate_id()

        writes = [
          public_write(id),
          edge_write(op, Module16, source.id, "secrets", target.id, stamp: a_year_ahead)
        ]

        assert run(envelope(writes), server()) == rejected(1, :invalid_stamp)

        assert EntityOperations.get(WriteBatchModule2, id) == nil
        assert count_edges(Module16, :secrets, source.id, linked.id) == 1
        assert count_edges(Module16, :secrets, source.id, unlinked.id) == 0
      end
    end

    test "accepts a stamp within the allowance" do
      id = Entity.generate_id()
      four_minutes_ahead = (System.os_time(:millisecond) + 4 * 60_000) * 1000

      assert {:ok, %{"status" => "confirmed"}} =
               run(envelope([public_write(id, stamp: four_minutes_ahead)]), server())

      assert EntityOperations.get(WriteBatchModule2, id) != nil
    end

    test "refuses a stamp not above the revisions its write was based on" do
      user = create_user("backwards@example.com")
      row = create_authored(user, priority: 5)
      seen = row.__meta__.revisions.priority

      write =
        update_write(WriteBatchModule1, row.id, %{"priority" => 9},
          base_revisions: %{"priority" => seen},
          stamp: seen
        )

      assert run(envelope([write]), server(user.id)) == rejected(0, :invalid_stamp)
      assert EntityOperations.get(WriteBatchModule1, row.id).priority == 5
    end

    test "refuses a batch built against a model the history can't place" do
      id = Entity.generate_id()
      replica_id = UUID.uuid4()
      write = create_write(Module2, id, %{"c" => "x"})

      raw =
        envelope([write],
          replica_id: replica_id,
          data_model_digest: "fedcba9876543210fedcba9876543210"
        )

      assert run(raw, server()) == rejected(nil, :unknown_data_model)

      assert EntityOperations.get(Module2, id) == nil
      assert record(replica_id, 1) == nil
    end

    test "answers a malformed envelope with what is wrong" do
      assert run(%{envelope([]) | "writes" => "nope"}, server()) ==
               {:invalid, "writes must be a list"}
    end

    test "answers an envelope whose data model digest is malformed with what is wrong" do
      for value <- [nil, 1, "other", String.upcase(Model.digest()), Model.digest() <> "\n"] do
        assert run(%{envelope([]) | "data_model_digest" => value}, server()) ==
                 {:invalid, "data_model_digest must be 32 lowercase hex characters"}
      end
    end

    test "answers an envelope whose replica id is malformed with what is wrong" do
      raw = envelope([public_write(Entity.generate_id())], replica_id: Entity.generate_id())

      assert run(raw, server()) == {:invalid, "replica_id must be a lowercase UUID"}
    end
  end
end
