defmodule Hologram.AuthContentionTest do
  # A gate reads the acting user's grant rows, and the write that follows trusts what it read.
  # Under read committed a revocation of one of those rows can commit between the two, and the
  # write lands on authority that is no longer there. What closes that is the gate share-locking
  # the rows it reads for the rest of its transaction, and the verb running gate and write in one:
  # the revocation's own row lock then waits for the gated write to commit, and lands after it.
  #
  # Neither half of that shows under the sandboxed case, where every test is one never-committed
  # transaction on one connection - so these tests live in the scratch tier, with a database of
  # their own and a real session per actor. The gated write is parked BETWEEN its gate and its
  # write by a third session holding the row the write is about to reach for, which is the only
  # place the answer the gate read has to keep. A revoker parked on the gate's rows and one that
  # has not got there yet look the same to a task that has not returned, so the wait is asserted
  # where it is visible: Postgres itself.
  #
  # Every other write under an acting user reads the grants its policy rests on through the same
  # hold, wherever the policy reads them - a role on the row, on its whole type, or on a related
  # row - and a create evaluates inside the transaction its insert runs in. An update is parked on
  # the parent row it moves the row to: a third session holds that row FOR UPDATE, and the update's
  # foreign key check, which share-locks the row it references, waits there - past the evaluation,
  # before the write. A create key-share-locks every row it references or links before it evaluates,
  # so a held parent would park it too early. It is parked on its own id instead: a third session
  # inserts a row under that id and holds it uncommitted, and the create's insert waits on it - past
  # the evaluation, before the write - and lands once the third session rolls back.
  #
  # A delegated write reads the related row its `via:` rule hands the question to, and holds that
  # row the same way, every hop of a chain - a trusted change to it waits for the write to commit.
  # Such a write is parked the same way, on a foreign key check: its update moves the row to a
  # second parent a third session holds, so the evaluation ran against the row as it stood, with
  # the parent it read and holds.
  #
  # Two such holds can cross another transaction's locks, and PostgreSQL then aborts one of the two
  # as a deadlock victim. A third session parks both sides so that, when it lets go, each holds what
  # the other waits for. PostgreSQL aborts the session whose deadlock check finds the cycle first, so
  # the session under test is elected the victim through a shorter deadlock_timeout - and its verb,
  # run again, answers the way it would have a moment later.
  #
  # A write let through by a none or an all rests on every row of a set, the rows not there yet included, so
  # it holds the set by the name of its owner row (see Hologram.DB.SetLock), and a write entering
  # the set waits for it. Such a resting write runs inside a transaction of the test's own, held
  # open until the test lets it commit - so it parks past its write, and a deadlock it ran into
  # fails the test rather than being run again. What an entering write waits on, the set or a row,
  # is asserted in Postgres too. A resting write that waited for an entering one reads the row it
  # left, even in a database whose transactions are repeatable read by default, since every pool
  # connection runs them under read committed (see Hologram.DB.apply_session_settings/1).
  #
  # async: false - the tier's modules run one at a time, since each opens raw sessions beside its
  # scratch connection.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import Hologram.Auth
  import Hologram.Query, only: [add_relationship: 3, put_attribute: 3]

  alias Hologram.Auth.Context
  alias Hologram.Auth.RoleGrant
  alias Hologram.DB
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.EntityOperations
  alias Hologram.DB.Mapper
  alias Hologram.DB.SchemaReconciler
  alias Hologram.DB.SetLock
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Runtime.Serializer
  alias Hologram.Server
  alias Hologram.Test.Fixtures.Entity.Module1, as: EntityModule1
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Entity.Module2, as: EntityModule2
  alias Hologram.Test.Fixtures.Entity.Module3, as: EntityModule3
  alias Hologram.Test.Fixtures.Policy.Module1
  alias Hologram.Test.Fixtures.Policy.Module2
  alias Hologram.Test.Fixtures.Policy.Module26
  alias Hologram.Test.Fixtures.Policy.Module27
  alias Hologram.Test.Fixtures.Policy.Module28
  alias Hologram.Test.Fixtures.Policy.Module30
  alias Hologram.Test.Fixtures.Policy.Module31
  alias Hologram.Test.Fixtures.Policy.Module32
  alias Hologram.Test.Fixtures.Policy.Module40
  alias Hologram.Test.Fixtures.Policy.Module41
  alias Hologram.Test.Fixtures.Policy.Module5
  alias Hologram.WriteBatch

  @key_range 4_294_967_296

  # A browser's batch carrying the given writes, as the wire carries it.
  defp batch(writes) do
    %{
      "batch_id" => Entity.generate_id(),
      "data_model_digest" => Model.digest(),
      "instance_id" => "i1",
      "replica_id" => UUID.uuid4(),
      "seq" => 1,
      "writes" => writes
    }
  end

  defp create_card(scratch, values) do
    route(scratch, fn ->
      values
      |> Module31.new()
      |> DB.create!()
    end)
  end

  defp create_comment(scratch, values) do
    route(scratch, fn ->
      values
      |> Module27.new()
      |> DB.create!()
    end)
  end

  # A deck whose hot cards - its two highest-ranked open cards with a tag - are a plain card and,
  # below it, a flagged one: a card's update rests on the flagged one staying among them.
  defp create_deck(scratch) do
    deck = route(scratch, fn -> DB.create!(Module30.new()) end)
    tag = route(scratch, fn -> DB.create!(Module32.new()) end)
    flagged = create_card(scratch, %{deck_id: deck.id, flagged: true, open: true, rank: 1})
    plain = create_card(scratch, %{deck_id: deck.id, open: true, rank: 2})

    Enum.each([flagged, plain], &tag_card(scratch, &1, tag))

    %{deck: deck, flagged: flagged, plain: plain, tag: tag}
  end

  # A row linking a new target, not created yet, and the target. Entity.Module3's :create reads
  # nothing, so what holds the target is the create's own lock, not its rule's.
  defp build_linked_entity(scratch) do
    reference = route(scratch, fn -> DB.create!(EntityModule1.new()) end)

    target =
      route(scratch, fn ->
        %{c: "before"}
        |> EntityModule2.new()
        |> DB.create!()
      end)

    entity =
      [c_id: reference.id]
      |> EntityModule3.new()
      |> add_relationship(:a, target)

    {entity, target}
  end

  defp linked_ids(scratch, entity) do
    rows = route(scratch, fn -> EntityOperations.related_rows(EntityModule3, entity.id, :a) end)

    Enum.map(rows, & &1.id)
  end

  defp create_space(scratch) do
    route(scratch, fn -> DB.create!(Module26.new()) end)
  end

  defp create_ticket(scratch, space) do
    route(scratch, fn ->
      %{space_id: space.id, subject: "open"}
      |> Module28.new()
      |> DB.create!()
    end)
  end

  defp create_user(scratch, email) do
    route(scratch, fn ->
      %{email: email}
      |> Module14.new()
      |> DB.create!()
    end)
  end

  # The insert of the given row, rolled back once the test lets go.
  defp hold_rolled_back_insert(entity, test_pid) do
    fn ->
      DB.create!(entity)

      send(test_pid, :holding)

      receive do
        :release -> Connection.rollback(:released)
      end
    end
  end

  # A gated write crossing a batch that revokes its actor's role. The gated write under alice parks
  # on its FOR UPDATE of the resource, which a holder shares. Bob's batch revokes alice's :owner,
  # locking her grant row, and parks on the resource behind the gated write - PostgreSQL hands the
  # row to the first in its queue, so the gated write has to park first, or the batch would simply
  # land before it. When the holder lets go, the gated write takes the resource and asks for its
  # grant row, and the batch wakes and asks for the resource: each holds what the other waits for.
  # The gated write's session is the elected victim, and run again it finds alice's role gone.
  # Returns the gated write's answer and the batch's.
  defp cross_with_revoking_batch(context, write) do
    %{alice: alice, bob: bob, resource: resource, scratch: scratch, scratch_opts: scratch_opts} =
      context

    route(scratch, fn -> grant_role(bob, :owner, resource) end)

    alice_grant_id = RoleGrant.derive_id(alice.id, resource.__struct__, resource.id, :owner)
    alice_grant = route(scratch, fn -> EntityOperations.get(RoleGrant, alice_grant_id) end)

    holder = start_share_holder(scratch_opts, resource, self())
    assert_receive :holding, 5_000

    gated = start_victim(scratch_opts, alice, fn -> refusal_or_result(write) end)
    wait_for_blocked_sessions(scratch_opts, 1)

    writes = [
      revocation_write(alice.id, :owner, resource, alice_grant),
      update_write(resource, %{"priority" => 9})
    ]

    by_bob = start_batch(scratch_opts, bob, batch(writes))
    wait_for_blocked_sessions(scratch_opts, 2)

    send(holder.pid, :release)
    assert {:ok, :ok} = Task.await(holder)

    {Task.await(gated), Task.await(by_bob)}
  end

  # Makes the calling process's session the one PostgreSQL aborts should it end up in a deadlock.
  # PostgreSQL aborts the process whose deadlock check finds the cycle, and a process checks once,
  # deadlock_timeout after it starts waiting - so the session with the shortest timeout is the
  # victim whenever the other side is waiting by then, which in every staging here it is within a
  # millisecond. A superuser's setting, which the test user is.
  defp elect_victim do
    {:ok, _result} = Connection.query("SET deadlock_timeout = '100ms'")

    :ok
  end

  defp hold_resting_write(actor, write, test_pid) do
    fn ->
      result = Context.with_actor(actor.id, write)

      send(test_pid, {:resting, result})

      receive do
        :release -> result
      end
    end
  end

  defp hold_write(write, test_pid) do
    fn ->
      write.()

      send(test_pid, :holding)

      receive do
        :release -> :ok
      end
    end
  end

  # A card's update, which Module31's :update lets through while a flagged card is among its deck's
  # hot cards.
  defp note_update(card) do
    fn ->
      card
      |> put_attribute(:note, "seen")
      |> DB.update()
    end
  end

  defp on_own_session(scratch_opts, fun) do
    {:ok, session} = Postgrex.start_link(scratch_opts)

    route(session, fun)
  end

  # The users holding :owner on the resource, by id, sorted.
  defp owner_ids(scratch, resource) do
    statement = """
    SELECT "user_id" FROM "hologram_data"."hologram_role_grant"
    WHERE "entity_id" = $1 AND "role" = 'owner'
    """

    {:ok, %Postgrex.Result{rows: rows}} =
      route(scratch, fn -> Connection.query(statement, [Codec.encode(resource.id, :id)]) end)

    rows
    |> Enum.map(fn [user_id] -> Codec.decode(user_id, :id) end)
    |> Enum.sort()
  end

  # The refusal a gated write raises, returned as a value - a task that raised would take the test
  # down with it.
  defp refusal_or_result(fun) do
    fun.()
  rescue
    error in Hologram.AccessDeniedError -> error
  end

  # Has the sessions started from here on run their transactions under repeatable read, unless they
  # set their own level, and returns the session options that set the pool's session settings.
  defp repeatable_read_by_default(scratch, scratch_opts) do
    database = Mapper.quote_identifier(scratch_opts[:database])

    Postgrex.query!(
      scratch,
      "ALTER DATABASE #{database} SET default_transaction_isolation = 'repeatable read'",
      []
    )

    Keyword.put(scratch_opts, :after_connect, {DB, :apply_session_settings, []})
  end

  # A browser's revocation of the given user's role on the resource, as the wire carries it: based
  # on the grant row as it stands.
  defp revocation_write(user_id, role, resource, row) do
    %{
      "base_revisions" => stringify_keys(row.__meta__.revisions),
      "entity_id" => row.id,
      "entity_type" => inspect(RoleGrant),
      "old_data" => %{
        "entity_id" => resource.id,
        "entity_type" => Codec.encode_enum_value(resource.__struct__),
        "role" => Atom.to_string(role),
        "user_id" => user_id
      },
      "op" => "delete",
      "stamp" => stamp_above(row)
    }
  end

  # The advisory locks held or asked for on the set of the given owner row, by every session of this
  # database, as {mode, granted}, sorted.
  defp set_locks(scratch_opts, owner_type, owner_id) do
    {:ok, observer} = Postgrex.start_link(scratch_opts)
    keys = SetLock.keys(owner_type, owner_id)

    statement = """
    SELECT "classid", "objid", "mode", "granted" FROM pg_catalog.pg_locks
    WHERE "locktype" = 'advisory' AND "objsubid" = 2
      AND "database" = (SELECT "oid" FROM pg_catalog.pg_database WHERE "datname" = current_database())
    """

    %Postgrex.Result{rows: rows} = Postgrex.query!(observer, statement, [])

    rows
    |> Enum.filter(fn [classid, objid, _mode, _granted] ->
      {signed(classid), signed(objid)} == keys
    end)
    |> Enum.map(fn [_classid, _objid, mode, granted] -> {mode, granted} end)
    |> Enum.sort()
  end

  # PostgreSQL shows a two-key lock's keys as unsigned.
  defp signed(key) when key >= div(@key_range, 2), do: key - @key_range

  defp signed(key), do: key

  # A stamp above every revision the row holds - the applier refuses a stamp that is not above the
  # revisions its write was based on, and the wall clock may not have moved since the row was
  # written.
  defp stamp_above(row) do
    highest_revision =
      row.__meta__.revisions
      |> Map.values()
      |> Enum.max()

    max(System.os_time(:microsecond), highest_revision + 1)
  end

  # A batch applied on a session of its own under the given user, as a request applies it.
  defp start_batch(scratch_opts, actor, batch) do
    Task.async(fn ->
      on_own_session(scratch_opts, fn -> WriteBatch.run(batch, %Server{user_id: actor.id}) end)
    end)
  end

  # Trusted code changing a related row a delegation read - no gate of its own, straight to the row
  # the gated write's evaluation rests on.
  defp start_changer(scratch_opts, entity, attribute, value) do
    Task.async(fn ->
      on_own_session(scratch_opts, fn ->
        entity
        |> put_attribute(attribute, value)
        |> DB.update()
      end)
    end)
  end

  # Trusted code entering a set, on a session of its own - no evaluation, only the locks its write
  # takes.
  defp start_entering_write(scratch_opts, write) do
    Task.async(fn -> on_own_session(scratch_opts, write) end)
  end

  # The gated write under the acting user, on a session of its own and with no transaction but the
  # verb's - what is under test is the verb holding what its evaluation read, the grant rows and
  # the related rows its delegations read, until its write lands.
  defp start_gated_write(scratch_opts, actor, write) do
    Task.async(fn ->
      on_own_session(scratch_opts, fn -> Context.with_actor(actor.id, write) end)
    end)
  end

  # A third session holding grant rows FOR SHARE: a gate's own share lock passes it and a
  # revocation's FOR UPDATE parks on it, so a gated revocation parks past its gate, before its
  # write - and two of them have both run their gates when the holder lets go.
  defp start_grant_share_holder(scratch_opts, grant_ids, test_pid) do
    lock = fn -> Enum.each(grant_ids, &EntityOperations.get(RoleGrant, &1, lock: :share)) end

    start_holder(scratch_opts, lock, test_pid)
  end

  # Trusted code holding a transaction of its own open until the test lets it commit, on a row the
  # gated write reaches for - so that the gated write parks past its evaluation, before its write.
  defp start_holder(scratch_opts, write, test_pid) do
    Task.async(fn ->
      on_own_session(scratch_opts, fn -> Connection.transaction(hold_write(write, test_pid)) end)
    end)
  end

  # A third session inserting a row under the id of the row a create is about to insert, holding it
  # uncommitted until the test lets go and then rolling it back - so the create's insert parks on
  # it, past its evaluation, and then lands. It answers {:error, :released}.
  defp start_insert_holder(scratch_opts, entity, test_pid) do
    Task.async(fn ->
      on_own_session(scratch_opts, fn ->
        Connection.transaction(hold_rolled_back_insert(entity, test_pid))
      end)
    end)
  end

  # A write under the acting user resting on a set, on a session of its own and inside a transaction
  # the test holds open: it sends {:resting, result} once the write has run, and commits when the
  # test lets it, answering {:ok, result}.
  defp start_resting_write(scratch_opts, actor, write, test_pid) do
    Task.async(fn ->
      on_own_session(scratch_opts, fn ->
        Connection.transaction(hold_resting_write(actor, write, test_pid))
      end)
    end)
  end

  # Trusted code taking a role of the acting user's away - no gate of its own, straight to the row
  # the gated write's evaluation rests on.
  defp start_revoker(scratch_opts, actor, role, entity) do
    Task.async(fn ->
      on_own_session(scratch_opts, fn -> revoke_role(actor, role, entity) end)
    end)
  end

  # A third session holding a row FOR UPDATE, so that a write reaching for it parks there - an
  # update moving a row to it on its foreign key check, after its evaluation, before its write
  # lands.
  defp start_row_holder(scratch_opts, row, test_pid) do
    lock = fn -> EntityOperations.get(row.__struct__, row.id, lock: :update) end

    start_holder(scratch_opts, lock, test_pid)
  end

  # A third session holding a row FOR SHARE: a write's FOR UPDATE of it parks there, while the
  # rows around it stay free for whoever comes next.
  defp start_share_holder(scratch_opts, row, test_pid) do
    lock = fn -> EntityOperations.get(row.__struct__, row.id, lock: :share) end

    start_holder(scratch_opts, lock, test_pid)
  end

  # The write under test, on a session of its own elected as the deadlock victim - under the given
  # actor, or trusted code with nil.
  defp start_victim(scratch_opts, actor, write) do
    actor_id = actor && actor.id

    Task.async(fn ->
      on_own_session(scratch_opts, fn ->
        elect_victim()

        run_as(actor_id, write)
      end)
    end)
  end

  defp run_as(nil, write), do: write.()

  defp run_as(actor_id, write), do: Context.with_actor(actor_id, write)

  defp stringify_keys(map), do: Map.new(map, fn {key, value} -> {Atom.to_string(key), value} end)

  defp tag_card(scratch, card, tag) do
    :ok =
      route(scratch, fn -> EntityOperations.add_relationship(Module31, card.id, :tags, tag.id) end)
  end

  # A browser's update of the given row, as the wire carries it: based on the stored revision of
  # each field it writes.
  defp update_write(row, values) do
    names =
      values
      |> Map.keys()
      |> Enum.map(&String.to_existing_atom/1)

    base_revisions =
      row.__meta__.revisions
      |> Map.take(names)
      |> stringify_keys()

    %{
      "base_revisions" => base_revisions,
      "entity_id" => row.id,
      "entity_type" => inspect(row.__struct__),
      "new_data" => values,
      "op" => "update",
      "stamp" => stamp_above(row)
    }
  end

  # Waits until the sessions of this database blocked on a lock wait on the given kinds of lock, as
  # pg_stat_activity names them - "advisory" for a set's, "transactionid" for a row another
  # transaction holds.
  defp wait_for_lock_waits(scratch_opts, kinds) do
    {:ok, observer} = Postgrex.start_link(scratch_opts)

    statement = """
    SELECT "wait_event" FROM pg_catalog.pg_stat_activity
    WHERE "datname" = current_database() AND "wait_event_type" = 'Lock'
      AND "pid" <> pg_backend_pid()
    ORDER BY "wait_event"
    """

    wait_until(fn ->
      %Postgrex.Result{rows: rows} = Postgrex.query!(observer, statement, [])

      List.flatten(rows) == kinds
    end)
  end

  setup %{scratch: scratch} do
    # A virgin database claims itself and converges to the whole model, so the user, resource and
    # grant tables exist.
    route(scratch, fn -> SchemaReconciler.reconcile(DB.reconciliation_context()) end)

    alice = create_user(scratch, "alice@example.com")
    bob = create_user(scratch, "bob@example.com")
    # Priority 5 is what lets alice's :owner, which extends :editor, update it.
    resource =
      route(scratch, fn ->
        %{priority: 5}
        |> Module1.new()
        |> DB.create!()
      end)

    route(scratch, fn -> grant_role(alice, :owner, resource) end)

    [alice: alice, bob: bob, resource: resource]
  end

  test "a grant holds the rows its gate read until its write lands", %{
    alice: alice,
    bob: bob,
    resource: resource,
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    # The holder's uncommitted row is the one the gated grant derives the same id for, so the
    # gated insert waits on it - parked past its gate, before its write.
    grant = fn -> grant_role(bob, :owner, resource) end
    holder = start_holder(scratch_opts, grant, self())
    assert_receive :holding, 5_000

    gated = start_gated_write(scratch_opts, alice, grant)
    wait_for_blocked_sessions(scratch_opts, 1)

    # The revocation of alice's :owner queues behind the gate's hold on that row.
    revoker = start_revoker(scratch_opts, alice, :owner, resource)
    wait_for_blocked_sessions(scratch_opts, 2)

    send(holder.pid, :release)
    assert {:ok, :ok} = Task.await(holder)
    assert Task.await(gated) == :ok
    assert Task.await(revoker) == :ok

    assert owner_ids(scratch, resource) == [bob.id]
  end

  test "a revocation holds the rows its gate read until its write lands", %{
    alice: alice,
    bob: bob,
    resource: resource,
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    route(scratch, fn -> grant_role(bob, :owner, resource) end)

    # The holder's uncommitted deletion is of the row the gated revocation locks next, so the
    # gated revocation waits on it - parked past its gate, before its write.
    revoke = fn -> revoke_role(bob, :owner, resource) end
    holder = start_holder(scratch_opts, revoke, self())
    assert_receive :holding, 5_000

    gated = start_gated_write(scratch_opts, alice, revoke)
    wait_for_blocked_sessions(scratch_opts, 1)

    # The revocation of alice's :owner queues behind the gate's hold on that row.
    revoker = start_revoker(scratch_opts, alice, :owner, resource)
    wait_for_blocked_sessions(scratch_opts, 2)

    send(holder.pid, :release)
    assert {:ok, :ok} = Task.await(holder)
    assert Task.await(gated) == :ok
    assert Task.await(revoker) == :ok

    assert owner_ids(scratch, resource) == []
  end

  test "two users revoking each other's role at the same moment land one revocation and refuse the other",
       %{
         alice: alice,
         bob: bob,
         resource: resource,
         scratch: scratch,
         scratch_opts: scratch_opts
       } do
    route(scratch, fn -> grant_role(bob, :owner, resource) end)

    grant_ids =
      Enum.map([alice, bob], &RoleGrant.derive_id(&1.id, Module1, resource.id, :owner))

    holder = start_grant_share_holder(scratch_opts, grant_ids, self())
    assert_receive :holding, 5_000

    revoke = fn user -> refusal_or_result(fn -> revoke_role(user, :owner, resource) end) end

    by_alice = start_gated_write(scratch_opts, alice, fn -> revoke.(bob) end)
    by_bob = start_gated_write(scratch_opts, bob, fn -> revoke.(alice) end)
    wait_for_blocked_sessions(scratch_opts, 2)

    # When the holder lets go, each revocation's FOR UPDATE waits on the other's gate. PostgreSQL
    # finds the cycle after its deadlock_timeout, a second by default, and aborts one of the two -
    # rerun, that one finds its actor's role gone.
    send(holder.pid, :release)
    assert {:ok, :ok} = Task.await(holder)

    refused = %Hologram.AccessDeniedError{
      message:
        "the acting user holds no role on Hologram.Test.Fixtures.Policy.Module1 #{inspect(resource.id)} that may revoke :owner"
    }

    results = {Task.await(by_alice), Task.await(by_bob)}
    assert results in [{:ok, refused}, {refused, :ok}]

    winner = if results == {:ok, refused}, do: alice, else: bob
    assert owner_ids(scratch, resource) == [winner.id]
  end

  test "two batches revoking each other's role at the same moment land one revocation and refuse the other",
       %{
         alice: alice,
         bob: bob,
         resource: resource,
         scratch: scratch,
         scratch_opts: scratch_opts
       } do
    route(scratch, fn -> grant_role(bob, :owner, resource) end)

    [alice_row, bob_row] =
      Enum.map([alice, bob], fn user ->
        grant_id = RoleGrant.derive_id(user.id, Module1, resource.id, :owner)

        route(scratch, fn -> EntityOperations.get(RoleGrant, grant_id) end)
      end)

    holder = start_grant_share_holder(scratch_opts, [alice_row.id, bob_row.id], self())
    assert_receive :holding, 5_000

    by_alice =
      start_batch(
        scratch_opts,
        alice,
        batch([revocation_write(bob.id, :owner, resource, bob_row)])
      )

    by_bob =
      start_batch(
        scratch_opts,
        bob,
        batch([revocation_write(alice.id, :owner, resource, alice_row)])
      )

    wait_for_blocked_sessions(scratch_opts, 2)

    # The verbs' cycle, in the batches: each one's FOR UPDATE on the row it revokes waits on the
    # other's gate once the holder lets go, and the one PostgreSQL aborts is applied again.
    send(holder.pid, :release)
    assert {:ok, :ok} = Task.await(holder)

    confirmed =
      {:ok, %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}}

    message =
      "the acting user holds no role on Hologram.Test.Fixtures.Policy.Module1 #{inspect(resource.id)} that may revoke :owner"

    rejected =
      {:ok,
       %{
         "rejection_reason" =>
           Serializer.serialize!(%Hologram.AccessDeniedError{message: message}),
         "status" => "rejected",
         "rejection_write_index" => 0
       }}

    results = {Task.await(by_alice), Task.await(by_bob)}
    assert results in [{confirmed, rejected}, {rejected, confirmed}]

    winner = if results == {confirmed, rejected}, do: alice, else: bob
    assert owner_ids(scratch, resource) == [winner.id]
  end

  test "a create holds the grant rows its evaluation read until its row lands", %{
    alice: alice,
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    route(scratch, fn -> grant_role(alice, :editor, Module40) end)
    parent = route(scratch, fn -> DB.create!(Module2.new()) end)

    # Module40's :create is granted by :editor on the whole type.
    entity = Module40.new(%{parent_id: parent.id})

    holder = start_insert_holder(scratch_opts, entity, self())
    assert_receive :holding, 5_000

    gated = start_gated_write(scratch_opts, alice, fn -> DB.create(entity) end)
    wait_for_blocked_sessions(scratch_opts, 1)

    # The revocation of alice's type-wide :editor queues behind the evaluation's hold on that row.
    revoker = start_revoker(scratch_opts, alice, :editor, Module40)
    wait_for_blocked_sessions(scratch_opts, 2)

    send(holder.pid, :release)
    assert {:error, :released} = Task.await(holder)
    entity_id = entity.id
    assert {:ok, %Module40{id: ^entity_id}} = Task.await(gated)
    assert Task.await(revoker) == :ok

    assert route(scratch, fn -> DB.read(Module40, entity.id) end).parent_id == parent.id
    refute route(scratch, fn -> has_role?(alice, :editor, Module40) end)
  end

  test "a create holds the rows it links from before its evaluation until its links land", %{
    alice: alice,
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    {entity, target} = build_linked_entity(scratch)

    holder = start_insert_holder(scratch_opts, entity, self())
    assert_receive :holding, 5_000

    gated = start_gated_write(scratch_opts, alice, fn -> DB.create(entity) end)
    wait_for_blocked_sessions(scratch_opts, 1)

    # The delete queues behind the create's key share lock on the target, though the create hasn't
    # written its link yet.
    deleter =
      Task.async(fn -> on_own_session(scratch_opts, fn -> DB.delete(target) end) end)

    wait_for_blocked_sessions(scratch_opts, 2)

    send(holder.pid, :release)
    assert {:error, :released} = Task.await(holder)
    assert {:ok, %EntityModule3{}} = Task.await(gated)

    assert Task.await(deleter) ==
             {:error, {:referenced_by, %{entity_type: EntityModule3, relationship: :a}}}

    assert linked_ids(scratch, entity) == [target.id]
  end

  test "a create doesn't wait for an update of a row it links", %{
    alice: alice,
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    {entity, target} = build_linked_entity(scratch)

    # An update by type and id outside a session locks the row no more than its statement does, which
    # a key share lock passes and a share lock waits for.
    update = fn -> DB.update(EntityModule2, target.id, c: "after") end

    holder = start_holder(scratch_opts, update, self())
    assert_receive :holding, 5_000

    gated = start_gated_write(scratch_opts, alice, fn -> DB.create(entity) end)
    assert {:ok, %EntityModule3{}} = Task.await(gated)
    assert linked_ids(scratch, entity) == [target.id]

    send(holder.pid, :release)
    assert {:ok, :ok} = Task.await(holder)
  end

  test "an update holds the grant rows its evaluation read until its write lands", %{
    alice: alice,
    resource: resource,
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    parent = route(scratch, fn -> DB.create!(Module2.new()) end)

    holder = start_row_holder(scratch_opts, parent, self())
    assert_receive :holding, 5_000

    update = fn ->
      resource
      |> put_attribute(:parent_id, parent.id)
      |> DB.update()
    end

    gated = start_gated_write(scratch_opts, alice, update)
    wait_for_blocked_sessions(scratch_opts, 1)

    # The revocation of alice's :owner queues behind the evaluation's hold on that row.
    revoker = start_revoker(scratch_opts, alice, :owner, resource)
    wait_for_blocked_sessions(scratch_opts, 2)

    send(holder.pid, :release)
    assert {:ok, :ok} = Task.await(holder)
    assert {:ok, _updated} = Task.await(gated)
    assert Task.await(revoker) == :ok

    assert route(scratch, fn -> DB.read(Module1, resource.id) end).parent_id == parent.id
    assert owner_ids(scratch, resource) == []
  end

  test "a write holds the grant rows it read on a related row", %{
    alice: alice,
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    parent = route(scratch, fn -> DB.create!(Module2.new()) end)
    route(scratch, fn -> grant_role(alice, :admin, parent) end)

    # Module40's :create is also granted by :admin on the PARENT row - a grant on another
    # resource, which no gate reads.
    entity = Module40.new(%{parent_id: parent.id})

    holder = start_insert_holder(scratch_opts, entity, self())
    assert_receive :holding, 5_000

    gated = start_gated_write(scratch_opts, alice, fn -> DB.create(entity) end)
    wait_for_blocked_sessions(scratch_opts, 1)

    # The revocation of alice's :admin on the parent queues behind the evaluation's hold on it.
    revoker = start_revoker(scratch_opts, alice, :admin, parent)
    wait_for_blocked_sessions(scratch_opts, 2)

    send(holder.pid, :release)
    assert {:error, :released} = Task.await(holder)
    entity_id = entity.id
    assert {:ok, %Module40{id: ^entity_id}} = Task.await(gated)
    assert Task.await(revoker) == :ok

    assert route(scratch, fn -> DB.read(Module40, entity.id) end).parent_id == parent.id
    refute route(scratch, fn -> has_role?(alice, :admin, parent) end)
  end

  test "an update holds the related row its delegation read until its write lands", %{
    alice: alice,
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    old_parent =
      route(scratch, fn ->
        %{public: true}
        |> Module2.new()
        |> DB.create!()
      end)

    new_parent = route(scratch, fn -> DB.create!(Module2.new()) end)

    # Module1's :publish line covers :parent `via: {:publish, parent}`, and Module2's :publish holds
    # while the parent is public - so alice may move the row while its old parent stays public, with
    # no role of her own.
    entity =
      route(scratch, fn ->
        %{parent_id: old_parent.id}
        |> Module1.new()
        |> DB.create!()
      end)

    holder = start_row_holder(scratch_opts, new_parent, self())
    assert_receive :holding, 5_000

    update = fn ->
      entity
      |> put_attribute(:parent_id, new_parent.id)
      |> DB.update()
    end

    gated = start_gated_write(scratch_opts, alice, update)
    wait_for_blocked_sessions(scratch_opts, 1)

    # The change to the old parent queues behind the evaluation's hold on it.
    changer = start_changer(scratch_opts, old_parent, :public, false)
    wait_for_blocked_sessions(scratch_opts, 2)

    send(holder.pid, :release)
    assert {:ok, :ok} = Task.await(holder)
    assert {:ok, _updated} = Task.await(gated)
    assert {:ok, _updated} = Task.await(changer)

    assert route(scratch, fn -> DB.read(Module1, entity.id) end).parent_id == new_parent.id
    assert route(scratch, fn -> DB.read(Module2, old_parent.id) end).public == false
  end

  test "an update holds the far row of a delegation chain until its write lands", %{
    alice: alice,
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    # Module41's :update is `via: {:read, parent}` at Module5, whose :read is `via: parent` at
    # Module1, whose :read holds while the row is public - so alice may update the row through both
    # hops.
    chain_end =
      route(scratch, fn ->
        %{public: true}
        |> Module1.new()
        |> DB.create!()
      end)

    old_middle =
      route(scratch, fn ->
        %{parent_id: chain_end.id}
        |> Module5.new()
        |> DB.create!()
      end)

    new_middle = route(scratch, fn -> DB.create!(Module5.new()) end)

    entity =
      route(scratch, fn ->
        %{parent_id: old_middle.id}
        |> Module41.new()
        |> DB.create!()
      end)

    holder = start_row_holder(scratch_opts, new_middle, self())
    assert_receive :holding, 5_000

    update = fn ->
      entity
      |> put_attribute(:parent_id, new_middle.id)
      |> DB.update()
    end

    gated = start_gated_write(scratch_opts, alice, update)
    wait_for_blocked_sessions(scratch_opts, 1)

    # The change to the row at the END of the chain queues behind the evaluation's hold on it.
    changer = start_changer(scratch_opts, chain_end, :public, false)
    wait_for_blocked_sessions(scratch_opts, 2)

    send(holder.pid, :release)
    assert {:ok, :ok} = Task.await(holder)
    assert {:ok, _updated} = Task.await(gated)
    assert {:ok, _updated} = Task.await(changer)

    assert route(scratch, fn -> DB.read(Module41, entity.id) end).parent_id == new_middle.id
    assert route(scratch, fn -> DB.read(Module1, chain_end.id) end).public == false
  end

  test "an update aborted as a deadlock victim is run again and refused once its actor's role is gone",
       %{resource: resource, scratch: scratch} = context do
    update = fn ->
      resource
      |> put_attribute(:priority, 7)
      |> DB.update()
    end

    assert cross_with_revoking_batch(context, update) == {
             %Hologram.AccessDeniedError{
               message:
                 "not allowed to update Hologram.Test.Fixtures.Policy.Module1 #{inspect(resource.id)} - no allow line that holds covers :priority"
             },
             {:ok,
              %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}}
           }

    assert route(scratch, fn -> DB.read(Module1, resource.id) end).priority == 9
    assert owner_ids(scratch, resource) == [context.bob.id]
  end

  test "a type-indexed update aborted as a deadlock victim is run again and refused once its actor's role is gone",
       %{resource: resource, scratch: scratch} = context do
    update = fn -> DB.update(Module1, resource.id, priority: 7) end

    assert cross_with_revoking_batch(context, update) == {
             %Hologram.AccessDeniedError{
               message:
                 "not allowed to update Hologram.Test.Fixtures.Policy.Module1 #{inspect(resource.id)} - no allow line that holds covers :priority"
             },
             {:ok,
              %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}}
           }

    assert route(scratch, fn -> DB.read(Module1, resource.id) end).priority == 9
    assert owner_ids(scratch, resource) == [context.bob.id]
  end

  test "a delete aborted as a deadlock victim is run again and refused once its actor's role is gone",
       %{alice: alice, scratch: scratch} = context do
    # Module1's :delete rests on a role on its parent, which this cycle has no use for - Module40's
    # rests on alice's :owner on the row itself.
    resource =
      route(scratch, fn ->
        %{priority: 5}
        |> Module40.new()
        |> DB.create!()
      end)

    route(scratch, fn -> grant_role(alice, :owner, resource) end)

    delete = fn -> DB.delete(resource) end

    assert cross_with_revoking_batch(%{context | resource: resource}, delete) == {
             %Hologram.AccessDeniedError{
               message:
                 "not allowed to delete Hologram.Test.Fixtures.Policy.Module40 #{inspect(resource.id)}"
             },
             {:ok,
              %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}}
           }

    assert route(scratch, fn -> DB.read(Module40, resource.id) end).priority == 9
    assert owner_ids(scratch, resource) == [context.bob.id]
  end

  test "a create aborted as a deadlock victim is run again and refused once its actor's role is gone",
       %{
         alice: alice,
         bob: bob,
         scratch: scratch,
         scratch_opts: scratch_opts
       } do
    parent = route(scratch, fn -> DB.create!(Module2.new()) end)
    route(scratch, fn -> grant_role(alice, :admin, parent) end)
    route(scratch, fn -> grant_role(bob, :admin, parent) end)

    alice_grant_id = RoleGrant.derive_id(alice.id, Module2, parent.id, :admin)
    alice_grant = route(scratch, fn -> EntityOperations.get(RoleGrant, alice_grant_id) end)

    # Module40's :create is granted by :admin on the parent row, a grant a batch can revoke.
    entity = Module40.new(%{parent_id: parent.id})

    # A create's first lock is the key share lock it takes on the parent before it evaluates, and its
    # second its evaluation's share lock on alice's grant row. The batch takes them the other way
    # round: it revokes alice's :admin on the parent, then updates the parent. With the holder on the
    # parent, the create parks on its key share lock first and the batch's update queues behind it,
    # the grant row already locked. When the holder lets go the create takes the parent and waits on
    # the grant row, and the batch waits on the create's key share lock.
    holder = start_row_holder(scratch_opts, parent, self())
    assert_receive :holding, 5_000

    gated =
      start_victim(scratch_opts, alice, fn -> refusal_or_result(fn -> DB.create(entity) end) end)

    wait_for_blocked_sessions(scratch_opts, 1)

    writes = [
      revocation_write(alice.id, :admin, parent, alice_grant),
      update_write(parent, %{"public" => true})
    ]

    by_bob = start_batch(scratch_opts, bob, batch(writes))
    wait_for_blocked_sessions(scratch_opts, 2)

    send(holder.pid, :release)
    assert {:ok, :ok} = Task.await(holder)

    assert Task.await(gated) == %Hologram.AccessDeniedError{
             message:
               "not allowed to create Hologram.Test.Fixtures.Policy.Module40 #{inspect(entity.id)}"
           }

    assert Task.await(by_bob) ==
             {:ok,
              %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}}

    assert route(scratch, fn -> DB.read(Module40, entity.id) end) == nil
    assert route(scratch, fn -> DB.read(Module2, parent.id) end).public == true
    refute route(scratch, fn -> has_role?(alice, :admin, parent) end)
  end

  test "a trusted delete aborted as a deadlock victim is run again and answers the reference that restricts it",
       %{
         alice: alice,
         scratch: scratch,
         scratch_opts: scratch_opts
       } do
    parent =
      route(scratch, fn ->
        %{public: true}
        |> Module2.new()
        |> DB.create!()
      end)

    entity =
      route(scratch, fn ->
        %{parent_id: parent.id}
        |> Module40.new()
        |> DB.create!()
      end)

    # Module40's :publish line covers :priority `via: {:publish, parent}`, and Module2's :publish
    # holds while the parent is public - so alice may change it with no role of her own, reading the
    # parent FOR SHARE.
    update = fn ->
      entity
      |> put_attribute(:priority, 7)
      |> DB.update()
    end

    # The delegated update locks the row, then reads the parent. The delete takes the parent, then
    # its foreign key check asks for the row referencing it. With the holder on the row, the update
    # parks on it first and the delete's foreign key check queues behind it, the parent already
    # taken. When the holder lets go the update takes the row and waits on the parent, and the
    # delete waits on the row.
    holder = start_row_holder(scratch_opts, entity, self())
    assert_receive :holding, 5_000

    gated = start_gated_write(scratch_opts, alice, update)
    wait_for_blocked_sessions(scratch_opts, 1)

    trusted = start_victim(scratch_opts, nil, fn -> DB.delete(Module2, parent.id) end)
    wait_for_blocked_sessions(scratch_opts, 2)

    send(holder.pid, :release)
    assert {:ok, :ok} = Task.await(holder)

    assert {:ok, _updated} = Task.await(gated)

    assert Task.await(trusted) ==
             {:error, {:referenced_by, %{entity_type: Module40, relationship: :parent}}}

    assert route(scratch, fn -> DB.read(Module40, entity.id) end).priority == 7
    assert route(scratch, fn -> DB.read(Module2, parent.id) end).public == true
  end

  test "a trusted type-indexed update aborted as a deadlock victim is run again and lands", %{
    alice: alice,
    resource: resource,
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    parent = route(scratch, fn -> DB.create!(Module2.new()) end)
    route(scratch, fn -> grant_role(alice, :admin, parent) end)

    # The trusted update locks the row, then its foreign key check asks for the parent it moves the
    # row to. Alice's batch takes them the other way round: it updates the parent, then the row.
    # With the holder on the row, the trusted update parks on it first and the batch queues behind
    # it, the parent already locked. When the holder lets go the trusted update takes the row and
    # waits on the parent, and the batch waits on the row.
    holder = start_row_holder(scratch_opts, resource, self())
    assert_receive :holding, 5_000

    trusted =
      start_victim(scratch_opts, nil, fn ->
        DB.update(Module1, resource.id, parent_id: parent.id)
      end)

    wait_for_blocked_sessions(scratch_opts, 1)

    writes = [
      update_write(parent, %{"public" => true}),
      update_write(resource, %{"priority" => 9})
    ]

    by_alice = start_batch(scratch_opts, alice, batch(writes))
    wait_for_blocked_sessions(scratch_opts, 2)

    send(holder.pid, :release)
    assert {:ok, :ok} = Task.await(holder)

    assert {:ok, _updated} = Task.await(trusted)

    assert Task.await(by_alice) ==
             {:ok,
              %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}}

    stored = route(scratch, fn -> DB.read(Module1, resource.id) end)
    assert {stored.parent_id, stored.priority} == {parent.id, 9}
    assert route(scratch, fn -> DB.read(Module2, parent.id) end).public == true
  end

  test "a create entering a set waits for a write resting on it through a hop until that write commits",
       %{alice: alice, scratch: scratch, scratch_opts: scratch_opts} do
    space = create_space(scratch)
    ticket = create_ticket(scratch, space)

    # Module28's :update holds while no comment in the ticket's space is flagged - reached through
    # the ticket's space, a row the update only share-locks, so no foreign key check of the comment's
    # waits on it.
    update = fn ->
      ticket
      |> put_attribute(:subject, "renamed")
      |> DB.update()
    end

    resting = start_resting_write(scratch_opts, alice, update, self())
    assert_receive {:resting, {:ok, _updated}}, 5_000

    # A flagged comment landing before the update commits would turn the update's answer around.
    entering =
      start_entering_write(scratch_opts, fn ->
        %{flagged: true, space_id: space.id}
        |> Module27.new()
        |> DB.create()
      end)

    wait_for_lock_waits(scratch_opts, ["advisory"])

    assert set_locks(scratch_opts, Module26, space.id) == [
             {"ExclusiveLock", true},
             {"ShareLock", false}
           ]

    send(resting.pid, :release)
    assert {:ok, {:ok, _updated}} = Task.await(resting)
    assert {:ok, %Module27{flagged: true}} = Task.await(entering)

    assert route(scratch, fn -> DB.read(Module28, ticket.id) end).subject == "renamed"
  end

  test "a write resting on a set reads a row that entered it while it waited, in a database that is repeatable read by default",
       %{alice: alice, scratch: scratch, scratch_opts: scratch_opts} do
    space = create_space(scratch)
    ticket = create_ticket(scratch, space)
    opts = repeatable_read_by_default(scratch, scratch_opts)

    # Trusted code enters a flagged comment into the ticket's space and holds its commit back, so
    # Module28's :update, which holds while no comment in the space is flagged, waits on the set.
    entering = fn ->
      %{flagged: true, space_id: space.id}
      |> Module27.new()
      |> DB.create!()
    end

    holder = start_holder(opts, entering, self())
    assert_receive :holding, 5_000

    update = fn ->
      refusal_or_result(fn ->
        ticket
        |> put_attribute(:subject, "renamed")
        |> DB.update()
      end)
    end

    gated = start_gated_write(opts, alice, update)
    wait_for_lock_waits(opts, ["advisory"])

    send(holder.pid, :release)
    assert Task.await(holder) == {:ok, :ok}

    assert Task.await(gated) == %Hologram.AccessDeniedError{
             message:
               "not allowed to update Hologram.Test.Fixtures.Policy.Module28 #{inspect(ticket.id)} - no allow line that holds covers :subject"
           }

    assert route(scratch, fn -> DB.read(Module28, ticket.id) end).subject == "open"
  end

  test "a create entering a set whose owner a resting delete holds waits on the owner row, holding no lock on the set",
       %{alice: alice, scratch: scratch, scratch_opts: scratch_opts} do
    space = create_space(scratch)

    # Module26's :delete holds while none of its comments is flagged. The delete holds the space
    # FOR UPDATE, and a comment's foreign key check waits on it - the comment takes the set's lock
    # only after its row locks, which shows as the row wait, with no shared lock asked for.
    resting = start_resting_write(scratch_opts, alice, fn -> DB.delete(space) end, self())
    assert_receive {:resting, :ok}, 5_000

    entering =
      start_entering_write(scratch_opts, fn ->
        %{flagged: true, space_id: space.id}
        |> Module27.new()
        |> DB.create()
      end)

    wait_for_lock_waits(scratch_opts, ["transactionid"])
    assert set_locks(scratch_opts, Module26, space.id) == [{"ExclusiveLock", true}]

    send(resting.pid, :release)
    assert Task.await(resting) == {:ok, :ok}
    assert Task.await(entering) == {:error, %{space_id: [:not_found]}}

    assert route(scratch, fn -> DB.read(Module26, space.id) end) == nil
  end

  test "a create naming two rows waits on the one a resting write holds, holding no lock on the set",
       %{alice: alice, scratch: scratch, scratch_opts: scratch_opts} do
    space = create_space(scratch)
    ticket = create_ticket(scratch, space)

    # The update holds the ticket FOR UPDATE and rests on the space's comments. A comment naming the
    # ticket and the space waits on the ticket's foreign key check, and takes the set's lock only
    # after that.
    update = fn ->
      ticket
      |> put_attribute(:subject, "renamed")
      |> DB.update()
    end

    resting = start_resting_write(scratch_opts, alice, update, self())
    assert_receive {:resting, {:ok, _updated}}, 5_000

    entering =
      start_entering_write(scratch_opts, fn ->
        %{space_id: space.id, ticket_id: ticket.id}
        |> Module27.new()
        |> DB.create()
      end)

    wait_for_lock_waits(scratch_opts, ["transactionid"])
    assert set_locks(scratch_opts, Module26, space.id) == [{"ExclusiveLock", true}]

    send(resting.pid, :release)
    assert {:ok, {:ok, _updated}} = Task.await(resting)
    ticket_id = ticket.id
    assert {:ok, %Module27{ticket_id: ^ticket_id}} = Task.await(entering)
  end

  test "an update repeating a reference's current value doesn't wait for a write resting on that set",
       %{scratch: scratch, scratch_opts: scratch_opts} do
    space = create_space(scratch)
    comment = create_comment(scratch, %{space_id: space.id})

    # The holder takes the lock a write resting on the space's comments takes, and none of the row
    # locks such a write's reads take.
    holder = start_holder(scratch_opts, fn -> SetLock.hold!(Module26, space.id) end, self())
    assert_receive :holding, 5_000

    updating =
      start_entering_write(scratch_opts, fn ->
        DB.update(Module27, comment.id, flagged: true, space_id: space.id)
      end)

    assert {:ok, _updated} = Task.await(updating, 5_000)

    send(holder.pid, :release)
    assert {:ok, :ok} = Task.await(holder)
  end

  # A row inserted with the id while the update waited on the set would be the row the update then
  # changed, with nothing read of what its reference held - so a row that isn't there is answered
  # for before any set is entered.
  test "an update moving a row that isn't there into a set doesn't wait for a write resting on that set",
       %{scratch: scratch, scratch_opts: scratch_opts} do
    space = create_space(scratch)
    nonexistent_id = Entity.generate_id()

    holder = start_holder(scratch_opts, fn -> SetLock.hold!(Module26, space.id) end, self())
    assert_receive :holding, 5_000

    updating =
      start_entering_write(scratch_opts, fn ->
        DB.update(Module27, nonexistent_id, space_id: space.id)
      end)

    assert Task.await(updating, 5_000) == {:error, :entity_not_found}

    send(holder.pid, :release)
    assert {:ok, :ok} = Task.await(holder)
  end

  test "an update moving a row back into a set it left meanwhile waits for a write resting on that set",
       %{scratch: scratch, scratch_opts: scratch_opts} do
    first = create_space(scratch)
    second = create_space(scratch)
    comment = create_comment(scratch, %{space_id: first.id})

    holder = start_holder(scratch_opts, fn -> SetLock.hold!(Module26, first.id) end, self())
    assert_receive :holding, 5_000

    # A second session is moving the comment out of the first space when the update asks to put it
    # there - as it stands when the update reads it, it is already there.
    mover =
      start_holder(
        scratch_opts,
        fn -> DB.update(Module27, comment.id, space_id: second.id) end,
        self()
      )

    assert_receive :holding, 5_000

    updating =
      start_entering_write(scratch_opts, fn ->
        DB.update(Module27, comment.id, space_id: first.id)
      end)

    wait_for_lock_waits(scratch_opts, ["transactionid"])

    send(mover.pid, :release)
    assert {:ok, :ok} = Task.await(mover)

    # Moved out by the time the update writes, the comment enters the first space again.
    wait_for_lock_waits(scratch_opts, ["advisory"])

    send(holder.pid, :release)
    assert {:ok, :ok} = Task.await(holder)
    assert {:ok, _updated} = Task.await(updating)

    assert route(scratch, fn -> DB.read(Module27, comment.id) end).space_id == first.id
  end

  test "a create entering a set doesn't wait for a write resting on it through an any alone",
       %{alice: alice, scratch: scratch, scratch_opts: scratch_opts} do
    space = create_space(scratch)
    ticket = create_ticket(scratch, space)
    create_comment(scratch, %{flagged: true, space_id: space.id})

    # Module28's :close line covers :space and holds while some comment in the ticket's space is
    # flagged - a comment joining the space can't turn that answer around. The write repeats the
    # ticket's space on purpose: that is judged by the :close line alone, and an update repeating
    # a reference enters no set. A change to :subject would be judged by the none line, which
    # holds the set.
    close = fn ->
      ticket
      |> put_attribute(:space_id, space.id)
      |> DB.update()
    end

    resting = start_resting_write(scratch_opts, alice, close, self())
    assert_receive {:resting, {:ok, _updated}}, 5_000
    assert set_locks(scratch_opts, Module26, space.id) == []

    entering =
      start_entering_write(scratch_opts, fn ->
        %{space_id: space.id}
        |> Module27.new()
        |> DB.create()
      end)

    assert {:ok, %Module27{}} = Task.await(entering, 5_000)

    send(resting.pid, :release)
    assert {:ok, {:ok, _updated}} = Task.await(resting)
  end

  test "a write resting on an any over a bounded derived set holds the owner's set and the sets the definition reads",
       %{alice: alice, scratch: scratch, scratch_opts: scratch_opts} do
    %{deck: deck, flagged: flagged, plain: plain} = create_deck(scratch)
    closed = create_card(scratch, %{deck_id: deck.id, rank: 9})

    resting = start_resting_write(scratch_opts, alice, note_update(flagged), self())
    assert_receive {:resting, {:ok, _updated}}, 5_000

    # Which cards are hot shifts with any card joining the deck, and with the tags of each open card
    # - the filter counts them. A closed card's tags are never counted, and the card stays closed
    # while the write holds its row FOR SHARE, which the last test shows.
    assert set_locks(scratch_opts, Module30, deck.id) == [{"ExclusiveLock", true}]

    assert Enum.map([closed, flagged, plain], &set_locks(scratch_opts, Module31, &1.id)) == [
             [],
             [{"ExclusiveLock", true}],
             [{"ExclusiveLock", true}]
           ]

    send(resting.pid, :release)
    assert {:ok, {:ok, _updated}} = Task.await(resting)
  end

  test "a card joining a deck waits for a write resting on its bounded derived set until that write commits",
       %{alice: alice, scratch: scratch, scratch_opts: scratch_opts} do
    %{deck: deck, flagged: flagged} = create_deck(scratch)

    resting = start_resting_write(scratch_opts, alice, note_update(flagged), self())
    assert_receive {:resting, {:ok, _updated}}, 5_000

    # The deck's cards are held whole: a joining card waits whether or not it would count, since what
    # it will hold is known only once it lands.
    entering =
      start_entering_write(scratch_opts, fn ->
        %{deck_id: deck.id, open: true, rank: 9}
        |> Module31.new()
        |> DB.create()
      end)

    wait_for_lock_waits(scratch_opts, ["advisory"])

    assert set_locks(scratch_opts, Module30, deck.id) == [
             {"ExclusiveLock", true},
             {"ShareLock", false}
           ]

    send(resting.pid, :release)
    assert {:ok, {:ok, _updated}} = Task.await(resting)
    assert {:ok, %Module31{rank: 9}} = Task.await(entering)
  end

  test "a card ranked into the bound of a derived set waits on its row for a write resting on that set",
       %{alice: alice, scratch: scratch, scratch_opts: scratch_opts} do
    %{deck: deck, flagged: flagged, tag: tag} = create_deck(scratch)
    low = create_card(scratch, %{deck_id: deck.id, open: true, rank: 0})
    tag_card(scratch, low, tag)

    resting = start_resting_write(scratch_opts, alice, note_update(flagged), self())
    assert_receive {:resting, {:ok, _updated}}, 5_000

    # Ranked above the plain card, the low one would push the flagged one out of the hot cards.
    ranking = start_entering_write(scratch_opts, fn -> DB.update(Module31, low.id, rank: 5) end)
    wait_for_lock_waits(scratch_opts, ["transactionid"])

    send(resting.pid, :release)
    assert {:ok, {:ok, _updated}} = Task.await(resting)
    assert {:ok, _updated} = Task.await(ranking)
  end

  test "a tag added to a card a derived filter counts waits for a write resting on that set",
       %{alice: alice, scratch: scratch, scratch_opts: scratch_opts} do
    %{deck: deck, flagged: flagged, tag: tag} = create_deck(scratch)
    untagged = create_card(scratch, %{deck_id: deck.id, open: true, rank: 9})

    resting = start_resting_write(scratch_opts, alice, note_update(flagged), self())
    assert_receive {:resting, {:ok, _updated}}, 5_000

    # Tagged, the top-ranked card would pass the filter and push the flagged one out.
    tagging =
      start_entering_write(scratch_opts, fn ->
        EntityOperations.add_relationship(Module31, untagged.id, :tags, tag.id)
      end)

    wait_for_lock_waits(scratch_opts, ["advisory"])

    assert set_locks(scratch_opts, Module31, untagged.id) == [
             {"ExclusiveLock", true},
             {"ShareLock", false}
           ]

    send(resting.pid, :release)
    assert {:ok, {:ok, _updated}} = Task.await(resting)
    assert Task.await(tagging) == :ok
  end

  test "a card a derived filter leaves out, changed to pass it, waits on its row for a write resting on that set",
       %{alice: alice, scratch: scratch, scratch_opts: scratch_opts} do
    %{deck: deck, flagged: flagged, tag: tag} = create_deck(scratch)
    closed = create_card(scratch, %{deck_id: deck.id, rank: 9})
    tag_card(scratch, closed, tag)

    resting = start_resting_write(scratch_opts, alice, note_update(flagged), self())
    assert_receive {:resting, {:ok, _updated}}, 5_000

    # Opened, the top-ranked card would pass the filter and push the flagged one out.
    opening =
      start_entering_write(scratch_opts, fn -> DB.update(Module31, closed.id, open: true) end)

    wait_for_lock_waits(scratch_opts, ["transactionid"])

    send(resting.pid, :release)
    assert {:ok, {:ok, _updated}} = Task.await(resting)
    assert {:ok, _updated} = Task.await(opening)
  end
end
