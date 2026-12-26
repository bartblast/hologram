defmodule Hologram.WriteBatch.OldModelContentionTest do
  # A batch of an older build is rewritten before its transaction, so two of them can both find a to-one
  # empty and make it a row. Only the sessions of real connections show it, each batch having one of its
  # own. Both are parked after their rewriting, on the row they both update, which a third session holds.
  #
  # async: false - the migration history is kept in persistent terms, shared by the whole node.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import ExUnit.CaptureLog

  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.DB.EntityOperations
  alias Hologram.DB.ModelHistory
  alias Hologram.DB.Oplog
  alias Hologram.DB.SchemaReconciler
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Migration.History
  alias Hologram.Migration.Value
  alias Hologram.Server
  alias Hologram.Sync.Lens
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.WriteBatch.Module12, as: Stop
  alias Hologram.Test.Fixtures.WriteBatch.Module13, as: Visit
  alias Hologram.WriteBatch

  @old_digest "0123456789abcdef0123456789abcdef"

  # What a bundle built at the batch's point sends (see `History.client_digest/2`).
  @old_client_digest History.client_digest(@old_digest, ["20260101000000000"])

  # A minute, as stamps count it.
  @minute 60 * 1_000_000

  defp create!(entity_type, values) do
    values
    |> entity_type.new()
    |> DB.create!()
  end

  defp member(op, entity_type, name, type, opts \\ [optional: true]) do
    %{op: op, entity_type: entity_type, line: 1, name: name, opts: opts, type: type}
  end

  defp moved_delete(op, name, path) do
    %{
      op: op,
      entity_type: Visit,
      line: 1,
      name: name,
      opts: [old_clients_get: %Value{term: {:name, path}}]
    }
  end

  # The city and the keeper of a visit moved to its stop, made for the visits that had one of the two.
  defp stand_stop_move do
    added = [
      %{op: :create_entity_type, entity_type: Module14},
      member(:add_attribute, Module14, :email, :string, []),
      %{op: :create_entity_type, entity_type: Stop},
      member(:add_attribute, Stop, :label, :string),
      member(:add_attribute, Stop, :open, :boolean, default: true),
      %{op: :create_entity_type, entity_type: Visit},
      member(:add_attribute, Visit, :city, :string),
      member(:add_attribute, Visit, :open, :boolean, default: true),
      member(:add_attribute, Visit, :title, :string),
      member(:add_relationship, Visit, :keeper, Module14)
    ]

    create = {:create, [city: {:name, [:city]}, keeper: {:name, [:keeper]}]}

    moved = [
      member(:add_attribute, Stop, :city, :string),
      member(:add_relationship, Stop, :keeper, Module14),
      member(:add_relationship, Visit, :stop, Stop,
        backfill: %Value{term: create},
        optional: true
      ),
      moved_delete(:delete_attribute, :city, [:stop, :city]),
      moved_delete(:delete_relationship, :keeper, [:stop, :keeper])
    ]

    history =
      History.build(
        %{"20260101000000000" => @old_digest, "20260201000000000" => Model.digest()},
        [
          %{ops: added, version: "20260101000000000"},
          %{ops: moved, version: "20260201000000000"}
        ]
      )

    # The steps and the lens worked out of a history are kept too.
    Lens.reset_cache()
    on_exit(&Lens.reset_cache/0)

    key = {History, :history, Model.digest()}
    :persistent_term.put(key, {:ok, %{history | data_model_digest: Model.digest()}})
  end

  # The city and the code of a visit merged into its title ten minutes ago, and the code of a stop's area
  # moved to the stop's city, with a log that starts long before.
  defp stand_merge do
    added = [
      %{op: :create_entity_type, entity_type: Stop},
      member(:add_attribute, Stop, :code, :string),
      member(:add_attribute, Stop, :label, :string),
      member(:add_attribute, Stop, :open, :boolean, default: true),
      member(:add_relationship, Stop, :area, Stop),
      %{op: :create_entity_type, entity_type: Visit},
      member(:add_attribute, Visit, :city, :string),
      member(:add_attribute, Visit, :code, :string),
      member(:add_attribute, Visit, :open, :boolean, default: true)
    ]

    term = {:concat, [name: [:city], value: " ", name: [:code]]}

    merged = [
      member(:add_attribute, Visit, :title, :string,
        backfill: %Value{term: term},
        optional: true
      ),
      member(:add_attribute, Stop, :city, :string,
        backfill: %Value{term: {:name, [:area, :code]}},
        optional: true
      ),
      %{op: :delete_attribute, entity_type: Stop, name: :code},
      %{op: :delete_attribute, entity_type: Visit, name: :city},
      %{op: :delete_attribute, entity_type: Visit, name: :code}
    ]

    history =
      History.build(
        %{"20260101000000000" => @old_digest, "20260201000000000" => Model.digest()},
        [
          %{ops: added, version: "20260101000000000"},
          %{ops: merged, version: "20260201000000000"}
        ],
        %{"20260101000000000" => minutes_ago(170), "20260201000000000" => minutes_ago(10)}
      )

    Lens.reset_cache()

    key = {History, :history, Model.digest()}
    :persistent_term.put(key, {:ok, %{history | data_model_digest: Model.digest()}})

    ModelHistory.record_model(@old_digest, Model.empty(), "0.5.0")

    # The rows the setup made logged entries already, and the log has to start with an old one.
    {:ok, _result} = Connection.query(~s(DELETE FROM "hologram_system"."oplog"))
    insert_oplog_row(%{server_written_at: minutes_ago(180)})
  end

  # What the merging file logged of the visit.
  defp log_merge(visit) do
    effect = log_removal(visit, %{"city" => "Oslo", "code" => "N1"})
    filled = %{effect | new_data: %{"title" => "Oslo N1"}, old_data: nil}

    Oplog.append_encoded([filled], Model.digest())
  end

  # What the merging file logged of the fields it deleted from the row.
  defp log_removal(%entity_type{id: id}, old_data) do
    effect = %{
      entity_id: id,
      entity_type: entity_type,
      new_data: %{},
      old_data: old_data,
      op: :update,
      server_written_at: minutes_ago(10),
      written_at: minutes_ago(10)
    }

    Oplog.append_encoded([effect], @old_digest)

    effect
  end

  defp minutes_ago(minutes), do: DateTime.add(DateTime.utc_now(), -minutes, :minute)

  defp on_own_session(scratch_opts, fun) do
    Task.async(fn ->
      {:ok, session} = Postgrex.start_link(scratch_opts)

      route(session, fun)
    end)
  end

  # A batch of one old tab, updating the visit with the given data.
  defp start_batch(scratch_opts, visit, new_data, stamp),
    do: start_batch(scratch_opts, visit, [{new_data, stamp}])

  defp start_batch(scratch_opts, visit, updates) do
    writes = for {new_data, stamp} <- updates, do: write("update", visit, new_data, stamp)

    start_writes(scratch_opts, writes)
  end

  defp write(op, %entity_type{id: id}, new_data, stamp) do
    %{
      "base_revisions" => %{},
      "entity_id" => id,
      "entity_type" => inspect(entity_type),
      "new_data" => new_data,
      "op" => op,
      "stamp" => stamp
    }
  end

  defp start_writes(scratch_opts, writes) do
    batch = %{
      "batch_id" => Entity.generate_id(),
      "instance_id" => "i1",
      "data_model_digest" => @old_client_digest,
      "replica_id" => UUID.uuid4(),
      "seq" => 1,
      "writes" => writes
    }

    on_own_session(scratch_opts, fn -> WriteBatch.run(batch, %Server{}) end)
  end

  # Holds the visit's row once the given change of it is made, until the test lets the holder commit.
  defp start_holder(scratch_opts, visit, change) do
    test_pid = self()

    holder =
      on_own_session(scratch_opts, fn ->
        Connection.transaction(fn ->
          EntityOperations.get(Visit, visit.id, lock: :update)
          change.()
          send(test_pid, :holding)

          receive do
            :release -> :ok
          end
        end)
      end)

    assert_receive :holding, 5_000

    holder
  end

  defp release(holder) do
    send(holder.pid, :release)

    assert Task.await(holder) == {:ok, :ok}
  end

  setup %{scratch: scratch} do
    route(scratch, fn -> SchemaReconciler.reconcile(DB.reconciliation_context()) end)
    stand_stop_move()

    {user, visit} =
      route(scratch, fn ->
        {create!(Module14, %{email: "keeper@example.com"}), create!(Visit, %{})}
      end)

    stamp = visit.__meta__.revisions.stop_id + @minute

    [stamp: stamp, user: user, visit: visit]
  end

  test "makes one row for two old updates of one row saved at the same moment", %{
    scratch: scratch,
    scratch_opts: scratch_opts,
    stamp: stamp,
    user: user,
    visit: visit
  } do
    holder = start_holder(scratch_opts, visit, fn -> :ok end)

    older = start_batch(scratch_opts, visit, %{"city" => "Moss"}, stamp)
    wait_for_blocked_sessions(scratch_opts, 1)

    newer = start_batch(scratch_opts, visit, %{"keeper_id" => user.id}, stamp + @minute)
    wait_for_blocked_sessions(scratch_opts, 2)

    release(holder)

    for batch <- [older, newer] do
      assert {:ok, %{"overridden_values" => overridden_values, "status" => "confirmed"}} =
               Task.await(batch)

      assert overridden_values == %{}
    end

    route(scratch, fn ->
      assert [%Stop{city: "Moss"} = stop] = DB.read(Stop)
      assert stop.keeper_id == user.id
      assert %Visit{stop_id: stop_id} = EntityOperations.get(Visit, visit.id)
      assert stop_id == stop.id
    end)
  end

  test "makes no row for an old update whose row was pointed at another one meanwhile", %{
    scratch: scratch,
    scratch_opts: scratch_opts,
    stamp: stamp,
    visit: visit
  } do
    stop = route(scratch, fn -> create!(Stop, %{city: "Oslo"}) end)

    holder =
      start_holder(scratch_opts, visit, fn ->
        :ok = EntityOperations.update(Visit, visit.id, [stop_id: stop.id], stamp: stamp)
      end)

    log =
      capture_log(fn ->
        batch = start_batch(scratch_opts, visit, %{"city" => "Moss"}, stamp - @minute + 1)
        wait_for_blocked_sessions(scratch_opts, 1)
        release(holder)

        assert {:ok,
                %{"untranslated_values" => %{"0" => %{"city" => "Moss"}}, "status" => "confirmed"}} =
                 Task.await(batch)
      end)

    assert log =~ "left out city"

    route(scratch, fn ->
      assert [%Stop{city: "Oslo"}] = DB.read(Stop)
      assert %Visit{stop_id: stop_id} = EntityOperations.get(Visit, visit.id)
      assert stop_id == stop.id
    end)
  end

  test "leaves out a value typed before its row was pointed at another one and cleared meanwhile",
       %{
         scratch: scratch,
         scratch_opts: scratch_opts,
         stamp: stamp,
         user: user,
         visit: visit
       } do
    stop = route(scratch, fn -> create!(Stop, %{city: "Oslo"}) end)

    holder =
      start_holder(scratch_opts, visit, fn ->
        :ok = EntityOperations.update(Visit, visit.id, [stop_id: stop.id], stamp: stamp + 1)
        :ok = EntityOperations.update(Visit, visit.id, [stop_id: nil], stamp: stamp + 2)
      end)

    updates = [{%{"city" => "Moss"}, stamp}, {%{"keeper_id" => user.id}, stamp + @minute}]

    log =
      capture_log(fn ->
        batch = start_batch(scratch_opts, visit, updates)
        wait_for_blocked_sessions(scratch_opts, 1)
        release(holder)

        assert {:ok,
                %{"untranslated_values" => %{"0" => %{"city" => "Moss"}}, "status" => "confirmed"}} =
                 Task.await(batch)
      end)

    assert log =~ "left out city"

    route(scratch, fn ->
      assert %Visit{stop_id: stop_id} = EntityOperations.get(Visit, visit.id)
      assert %Stop{city: nil} = made = EntityOperations.get(Stop, stop_id)
      assert made.id != stop.id
      assert made.keeper_id == user.id
      assert made.__meta__.revisions.city == stamp + 2
    end)
  end

  # The tab was given no city and sends that back. The stop the visit points at meanwhile has one.
  test "keeps a value an old update sent back unchanged when it's rewritten again", %{
    scratch: scratch,
    scratch_opts: scratch_opts,
    stamp: stamp,
    user: user,
    visit: visit
  } do
    stop = route(scratch, fn -> create!(Stop, %{city: "Oslo"}) end)

    holder =
      start_holder(scratch_opts, visit, fn ->
        :ok = EntityOperations.update(Visit, visit.id, [stop_id: stop.id], stamp: stamp)
      end)

    new_data = %{"city" => nil, "keeper_id" => user.id}
    batch = start_batch(scratch_opts, visit, new_data, stamp + @minute)
    wait_for_blocked_sessions(scratch_opts, 1)
    release(holder)

    assert {:ok, %{"status" => "confirmed"}} = Task.await(batch)

    route(scratch, fn ->
      assert [%Stop{city: "Oslo"} = kept_stop] = DB.read(Stop)
      assert kept_stop.id == stop.id
      assert kept_stop.keeper_id == user.id
      assert %Visit{stop_id: stop_id} = EntityOperations.get(Visit, visit.id)
      assert stop_id == stop.id
    end)
  end

  test "keeps a merged field another save changed after an old update of a part of it was rewritten",
       %{scratch: scratch, scratch_opts: scratch_opts} do
    visit =
      route(scratch, fn ->
        stand_merge()
        visit = create!(Visit, %{title: "Oslo N1"})
        log_merge(visit)

        visit
      end)

    holder =
      start_holder(scratch_opts, visit, fn -> DB.update!(Visit, visit.id, title: "Edited") end)

    stamp = visit.__meta__.revisions.title - @minute

    log =
      capture_log(fn ->
        batch = start_batch(scratch_opts, visit, %{"city" => "Moss"}, stamp)
        wait_for_blocked_sessions(scratch_opts, 1)
        release(holder)

        assert {:ok,
                %{"untranslated_values" => %{"0" => %{"city" => "Moss"}}, "status" => "confirmed"}} =
                 Task.await(batch)
      end)

    assert log =~ "left out city"

    route(scratch, fn ->
      assert EntityOperations.get(Visit, visit.id).title == "Edited"
    end)
  end

  # The first stop's city is too long with the code of its area, so that write alone goes without it.
  test "rewrites an old batch again each write by its own way", %{
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    {visit, long, oslo} =
      route(scratch, fn ->
        stand_merge()

        visit = create!(Visit, %{title: "Oslo N1"})
        [long, oslo] = for label <- ["Long", "Oslo"], do: create!(Stop, %{label: label})

        log_merge(visit)
        log_removal(long, %{"code" => "Longer than eight"})
        log_removal(oslo, %{"code" => "Oslo"})

        {visit, long, oslo}
      end)

    holder =
      start_holder(scratch_opts, visit, fn -> DB.update!(Visit, visit.id, title: "Edited") end)

    stamp = visit.__meta__.revisions.title - @minute
    [unfilled, filled] = for _place <- 1..2, do: %Stop{id: Entity.generate_id()}

    writes = [
      write("create", unfilled, %{"area_id" => long.id}, stamp),
      write("create", filled, %{"area_id" => oslo.id}, stamp),
      write("update", visit, %{"city" => "Moss"}, stamp)
    ]

    log =
      capture_log(fn ->
        batch = start_writes(scratch_opts, writes)
        wait_for_blocked_sessions(scratch_opts, 1)
        release(holder)

        assert {:ok,
                %{"untranslated_values" => %{"2" => %{"city" => "Moss"}}, "status" => "confirmed"}} =
                 Task.await(batch)
      end)

    assert log =~ "left out city"

    route(scratch, fn ->
      assert EntityOperations.get(Visit, visit.id).title == "Edited"
      assert EntityOperations.get(Stop, unfilled.id).city == nil
      assert EntityOperations.get(Stop, filled.id).city == "Oslo"
    end)
  end
end
