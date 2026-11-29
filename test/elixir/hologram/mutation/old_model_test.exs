defmodule Hologram.Mutation.OldModelTest do
  # async: false - the migration history is kept in persistent terms, shared by the whole node.
  use Hologram.Test.DatabaseCase, async: false

  import Hologram.Mutation

  alias Hologram.DB
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.EntityOperations
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Migration.History
  alias Hologram.Mutation.Record
  alias Hologram.Runtime.Serializer
  alias Hologram.Server
  alias Hologram.Sync.Lens
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Policy.Module59, as: Task
  alias Hologram.Test.Fixtures.Policy.Module60, as: Label

  @old_hash "0ld"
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
  # called `stage`, `signed_by`, `tally` and `tags`, and the file after it renames them.
  defp stand_history(recorded \\ %{@old_version => @old_hash, @current_version => Model.hash()}) do
    migrations = [
      %{
        ops: [
          %{op: :create_entity, entity: Label},
          %{op: :create_entity, entity: Task},
          %{op: :add_attribute, entity: Task, name: :stage, type: :string, opts: []},
          %{op: :add_attribute, entity: Task, name: :signed_by, type: :string, opts: []},
          %{op: :add_attribute, entity: Task, name: :tally, type: :integer, opts: []},
          %{op: :add_relationship, entity: Task, name: :tags, type: [Label], opts: []}
        ],
        version: @old_version
      },
      %{
        ops: [
          %{op: :rename_attribute, entity: Task, from: :stage, to: :phase},
          %{op: :rename_attribute, entity: Task, from: :signed_by, to: :signer},
          %{op: :rename_attribute, entity: Task, from: :tally, to: :count},
          %{op: :rename_relationship, entity: Task, from: :tags, to: :labels}
        ],
        version: @current_version
      }
    ]

    # Folding to the running model, as a consistent release's files do.
    history = %{History.build(recorded, migrations) | model_hash: Model.hash()}

    :persistent_term.put({History, :history, Model.hash()}, {:ok, history})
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
      "stamp" => Keyword.get(opts, :stamp, stamp_above(row))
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
