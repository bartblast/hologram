defmodule Hologram.Sync.SessionTest do
  # async: false - each test writes the query cache's persistent term, shared by the whole node,
  # and starts the gate and the session registry under their registered names, which one test on
  # the node can hold at a time.
  use Hologram.Test.FixtureDatabaseCase, async: false

  import ExUnit.CaptureLog
  import Hologram.Test.Stubs
  import Mox

  alias Hologram.Auth
  alias Hologram.Auth.RoleGrant
  alias Hologram.Commons.PLT
  alias Hologram.DB
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.EntityOperations
  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.DB.Mapper
  alias Hologram.DB.Oplog
  alias Hologram.DB.QueryCache
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Migration.Value
  alias Hologram.MisuseError
  alias Hologram.Policy
  alias Hologram.Policy.Edges
  alias Hologram.Query
  alias Hologram.Query.Stage
  alias Hologram.Realtime.SSE
  alias Hologram.Realtime.SubscriptionRegistry
  alias Hologram.Runtime.Serializer
  alias Hologram.Sync.Carry
  alias Hologram.Sync.Catchup
  alias Hologram.Sync.Cursor
  alias Hologram.Sync.Dispatcher
  alias Hologram.Sync.Fill
  alias Hologram.Sync.FinalSeq
  alias Hologram.Sync.Frame
  alias Hologram.Sync.Gate
  alias Hologram.Sync.Held
  alias Hologram.Sync.Lens
  alias Hologram.Sync.Live
  alias Hologram.Sync.PackedIds
  alias Hologram.Sync.PageTypes
  alias Hologram.Sync.Pool
  alias Hologram.Sync.ReadEdge
  alias Hologram.Sync.Request
  alias Hologram.Sync.Session
  alias Hologram.Sync.Sessions
  alias Hologram.Sync.Subscription
  alias Hologram.Sync.WireData
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Entity.Module28
  alias Hologram.Test.Fixtures.Entity.Module29
  alias Hologram.Test.Fixtures.Entity.Module3
  alias Hologram.Test.Fixtures.Entity.Module30, as: EntityModule30
  alias Hologram.Test.Fixtures.Entity.Module39
  alias Hologram.Test.Fixtures.Entity.Module40
  alias Hologram.Test.Fixtures.Entity.Module60, as: LazyHolder
  alias Hologram.Test.Fixtures.Entity.Module61, as: LazyItem
  alias Hologram.Test.Fixtures.Entity.Module62, as: LazyModule
  alias Hologram.Test.Fixtures.Entity.Module63, as: LazyOrder
  alias Hologram.Test.Fixtures.Entity.Module70, as: Box
  alias Hologram.Test.Fixtures.Entity.Module71, as: BoxItem
  alias Hologram.Test.Fixtures.Policy.Module1, as: PolicyModule1
  alias Hologram.Test.Fixtures.Policy.Module17, as: PolicyProject
  alias Hologram.Test.Fixtures.Policy.Module19, as: PolicyLabel
  alias Hologram.Test.Fixtures.Policy.Module20, as: PolicyTask
  alias Hologram.Test.Fixtures.Policy.Module21, as: PolicyTag
  alias Hologram.Test.Fixtures.Policy.Module3, as: PolicyParent
  alias Hologram.Test.Fixtures.Policy.Module5, as: PolicyModule5
  alias Hologram.Test.Fixtures.Policy.Module65, as: LazyChild
  alias Hologram.Test.Fixtures.Policy.Module66, as: LazyPolicy
  alias Hologram.Test.Fixtures.Policy.Module71, as: GatedBox
  alias Hologram.Test.Fixtures.Policy.Module72, as: GatedItem
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module1, as: RelatedTrip
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module2, as: RelatedPlace
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module3, as: RelatedTag
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module4, as: RelatedRegion
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module5, as: RelatedItem
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module6, as: PlaceMember
  alias Hologram.WriteBatch.Record

  use_module_stub :query_cache
  use_module_stub :sync_page_types

  setup :set_mox_global

  @logged_at ~U[2026-11-24 00:00:00Z]
  @logged_transaction_id 900
  @made_up_seqs_below 1_000_000
  @max_memory 10 * 1024 * 1024
  @other_page MyApp.SettingsPage
  @page MyApp.BoardPage
  @other_sync_tokens_digest "00112233445566778899aabbccddeeff"
  @policy_digest "0123456789abcdef0123456789abcdef"
  @other_replica "0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e10"
  @replica_id "0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e0f"
  @sync_tokens_digest "ffeeddccbbaa99887766554433221100"
  @types_digest "00112233445566778899aabbccddeeff"

  setup do
    setup_query_cache(QueryCacheStub, false)
    setup_sync_page_types(SyncPageTypesStub, false)

    :persistent_term.put(QueryCacheStub.persistent_term_key(), %{
      permission_checking?: true,
      synced_types: [Module2, PolicyModule1, PolicyModule5]
    })

    move_serials_past_made_up_seqs()

    wait_for_process_cleanup(Gate)
    start_supervised!(Gate)

    wait_for_process_cleanup(Sessions.registry())
    start_supervised!(Sessions)

    :ok
  end

  # The seqs the tests make up stand below every serial the log hands out from here, as they would
  # in a log that has been running a while: a batch dated at one is below the edge a session trusts
  # from. A sequence moves outside the test's transaction, and only ever forward here.
  defp move_serials_past_made_up_seqs do
    statement = """
    SELECT setval(
      '"hologram_system"."oplog_seq_$seq"',
      GREATEST((SELECT "last_value" FROM "hologram_system"."oplog_seq_$seq"), $1)
    )
    """

    {:ok, _result} = Connection.query(statement, [@made_up_seqs_below])

    :ok
  end

  defp create(title) do
    %{a: true, c: title}
    |> Module2.new()
    |> DB.create!()
  end

  # One entry of what a returning client missed, in the shape the log reports it once the catch-up
  # has filled in its payload - at the given seq, since each chunk of the gap claims the place of its
  # last effect.
  defp logged(op, type, entity_id, data, seq, batch \\ ref(nil, nil)) do
    effect = %{
      actor_id: nil,
      data_model_id: 0,
      entity_id: entity_id,
      entity_type: type,
      op: op,
      seq: seq,
      server_written_at: @logged_at,
      transaction_id: @logged_transaction_id
    }

    batch
    |> Map.merge(effect)
    |> put_effect_data(data)
  end

  # The place of an entry the test logged at the given seq (see `Hologram.DB.Oplog.place/1`), and
  # the place before the first entry at seq 0.
  defp at_seq(0), do: Oplog.place(nil)

  defp at_seq(seq),
    do:
      Oplog.place(%{
        seq: seq,
        server_written_at: @logged_at,
        transaction_id: @logged_transaction_id
      })

  defp cursor_at(seq, rebuild_seq \\ 0) do
    seq
    |> at_seq()
    |> Cursor.encode(@sync_tokens_digest, @policy_digest, @types_digest, rebuild_seq)
  end

  # Let into the sandbox, since the session reads the rows and the grant store itself to decide what
  # this client may see, so without this it judges every rule against the committed database rather
  # than against what the test wrote. Its readers let the session in themselves too, since it can
  # reach its first statement before the test could let it in.
  #
  # A test names what a returning client missed as `gap:`, which the session reads through
  # `:read_gap`, and the seq of the node's read edge as `edge:`, which it reads through `:read_edge`.
  # The edge defaults to the gap's last effect, so every chunk claims the place of its last effect,
  # and to the place before the first entry for a first arrival.
  defp start_session!(opts) do
    test_pid = self()

    # A session reads before the test can let it in, so it lets itself in when it asks for the read
    # edge, which every session does before any statement. The readers below let in the processes
    # they run in.
    let_in = fn ->
      allow_into_sandbox(self(), test_pid)
      read_in_sandbox()
    end

    # A session traps exits from its first reader on, so the end of a test stops it between two
    # messages rather than in the middle of a read: a process killed while it reads takes the test's
    # connection down with it, and the test's rollback fails.
    enter_sandbox = fn ->
      Process.flag(:trap_exit, true)
      let_in.()
    end

    read_applied_seq = Keyword.get(opts, :read_applied_seq, &Record.highest_confirmed_seq/1)
    read_fill = Keyword.get(opts, :read_fill, &read_fill_in_sandbox/4)
    read_held_rows = Keyword.get(opts, :read_held_rows, &Fill.read_held_rows_now/5)
    read_ids = Keyword.get_lazy(opts, :read_ids, &read_ids_in_sandbox/0)

    read_query =
      Keyword.get(opts, :read_query, &Subscription.read_now(&1, &2, &3, opts[:lens]))

    opts =
      opts
      |> resume_opts()
      |> Keyword.put_new(:client, self())
      |> Keyword.put_new(:outbox, raw: true)
      |> Keyword.put_new(:page, @page)
      |> Keyword.put_new(:final_checked, fn -> true end)
      |> Keyword.put_new(:read_final, fn -> 0 end)
      |> put_read_log_head()
      |> Keyword.put_new(:policy_digest, @policy_digest)
      |> Keyword.put_new(:rebuild_seq, 0)
      |> Keyword.put_new(:types_digest, @types_digest)
      |> Keyword.put(:read_applied_seq, fn replica_id ->
        enter_sandbox.()

        read_applied_seq.(replica_id)
      end)
      |> Keyword.update!(:read_edge, fn read_edge ->
        fn ->
          let_in.()

          read_edge.()
        end
      end)
      |> Keyword.put(:read_fill, fn entity_type, actor_user_id, replica_id, synced_types ->
        enter_sandbox.()

        read_fill.(entity_type, actor_user_id, replica_id, synced_types)
      end)
      |> Keyword.put(:read_held_rows, fn entity_type, ids, actor_user_id, replica_id, types ->
        enter_sandbox.()

        read_held_rows.(entity_type, ids, actor_user_id, replica_id, types)
      end)
      |> Keyword.put(:read_ids, fn entity_type, actor_user_id ->
        enter_sandbox.()

        read_ids.(entity_type, actor_user_id)
      end)
      |> Keyword.put_new(:read_part, read_part_in_sandbox())
      |> Keyword.put(:read_query, fn read_term, actor_user_id, replica_id ->
        enter_sandbox.()

        read_query.(read_term, actor_user_id, replica_id)
      end)

    session = start_supervised!(Supervisor.child_spec({Session, opts}, id: make_ref()))

    allow_into_sandbox(session)

    session
  end

  # A query is read in a process of its own, which takes over what the session's statements go
  # through (see `Hologram.DB.Connection.capture/1`): in the sandbox's mode, it checks no connection
  # out before its reader lets it in. A session on a pool of sync's own stays on it.
  defp read_in_sandbox do
    if Process.whereis(Pool.name()) == nil, do: Connection.enter_sandbox()
  end

  # The session's readers let it in themselves when it calls them, which can be before this test
  # gets the chance - so being let in already is as good as letting it in.
  defp allow_into_sandbox(pid, owner \\ self()) do
    case DBConnection.Ownership.ownership_allow(DB.pool_name(), owner, pid, []) do
      :ok -> :ok
      {:already, :allowed} -> :ok
    end
  end

  # A test about the digest of the sync tokens alone gives its read as `:read_sync_tokens_digest`, and
  # the log then has no entry.
  defp put_read_log_head(opts) do
    {read_sync_tokens_digest, rest} =
      Keyword.pop(opts, :read_sync_tokens_digest, fn -> @sync_tokens_digest end)

    Keyword.put_new(rest, :read_log_head, fn -> {read_sync_tokens_digest.(), 0} end)
  end

  # The fill and a catch-up's reading again read in a snapshot of their own, which the test's
  # connection cannot open: it is inside the test's transaction, and a savepoint of the session's
  # would share names with the test's own. So the session reads in the test's transaction, which is
  # the one snapshot every read here sees.
  defp read_fill_in_sandbox(entity_type, actor_user_id, replica_id, synced_types) do
    Fill.read_now(entity_type, actor_user_id, replica_id, synced_types)
  end

  defp resume_opts(opts) do
    {gap, without_gap} = Keyword.pop(opts, :gap)
    {edge, rest} = Keyword.pop(without_gap, :edge)

    edge_place = at_seq(edge || edge_of(gap))

    session_opts =
      if gap,
        do: Keyword.put(rest, :read_gap, fn -> {:ok, gap} end),
        else: rest

    Keyword.put_new(session_opts, :read_edge, fn -> {edge_place, @sync_tokens_digest} end)
  end

  # An edge at the given seq and a published limit at the other. The edge is read once before the
  # session registers, to see whether it has one, and again once it has, so the limit's read tells
  # the test whether the session was registered then, and whether the last edge read before it was.
  # The fill and the held ids, read in processes of their own, tell whether the limit was read
  # before them.
  defp ordered_reads(edge_seq, final_seq) do
    test_pid = self()
    final_read = :atomics.new(1, [])

    read_edge = fn ->
      Process.put(:edge_read_registered?, registered?())

      {at_seq(edge_seq), @sync_tokens_digest}
    end

    read_final = fn ->
      :atomics.put(final_read, 1, 1)
      send(test_pid, {:final_read, registered?(), Process.get(:edge_read_registered?, false)})

      final_seq
    end

    read_fill = fn entity_type, actor_user_id, replica_id, synced_types ->
      send(test_pid, {:data_read, :atomics.get(final_read, 1) == 1})

      read_fill_in_sandbox(entity_type, actor_user_id, replica_id, synced_types)
    end

    read_ids = read_ids_in_sandbox()

    read_held_ids = fn entity_type, actor_user_id ->
      send(test_pid, {:data_read, :atomics.get(final_read, 1) == 1})

      read_ids.(entity_type, actor_user_id)
    end

    [read_edge: read_edge, read_final: read_final, read_fill: read_fill, read_ids: read_held_ids]
  end

  defp registered? do
    Enum.any?(Sessions.list(), fn {pid, _user_id, _reads} -> pid == self() end)
  end

  # The client hears it holds everything before it hears of a query.
  defp assert_read_after_synced(session) do
    assert_receive {:sync_requests_run, ^session, _size}, 1_000

    {:messages, messages} = Process.info(self(), :messages)

    told =
      Enum.filter(
        messages,
        &(match?({:sync_synced, :all, _cursor, _final_seq}, &1) or
            match?({:read_query, _read_term}, &1) or match?({:sync_query, _scope}, &1))
      )

    assert [
             {:sync_synced, :all, _cursor, _final_seq},
             {:read_query, _read_term},
             {:sync_query, {:ready, _key, ids, _values, nil}}
           ] = told

    ids
  end

  # A round read from the edge, as the round whose list the session was in is, reaches the client
  # with its limit.
  defp assert_told_from_edge(edge_seq, final_seq) do
    routed = create("routed")

    [live_effect(:create, Module2, routed.id, %{"a" => true, "c" => "routed"})]
    |> Enum.map(
      &Map.merge(&1, %{
        seq: final_seq,
        server_written_at: @logged_at,
        transaction_id: @logged_transaction_id
      })
    )
    |> Live.route(at_seq(edge_seq), nil, final_seq)

    assert_receive {:sync_deltas, _cursor, [%{id: routed_id}], _seq, ^final_seq}
    assert routed_id == routed.id
  end

  defp edge_of(nil), do: 0

  defp edge_of([]), do: 0

  defp edge_of(gap) do
    %{seq: seq} = List.last(gap)

    seq
  end

  # A chunk of the gap judged for the session's user, by a session that lets itself into the
  # sandbox first and reads in the test's transaction, which is the one snapshot every read here
  # sees (see `read_fill_in_sandbox/4`).
  defp read_part_in_sandbox do
    test_pid = self()

    fn effects, actor_user_id, edges, synced_types, place, overtaken_above ->
      Process.flag(:trap_exit, true)
      allow_into_sandbox(self(), test_pid)
      read_in_sandbox()

      Live.part_now(effects, actor_user_id, edges, synced_types, place, overtaken_above)
    end
  end

  # What a returning client is taken to hold, read by a session that lets itself into the sandbox
  # first, since it reads before a test could let it in - and traps exits from here on, as the other
  # readers above have it, so the end of a test stops it between two messages.
  defp read_ids_in_sandbox do
    test_pid = self()

    fn entity_type, actor_user_id ->
      Process.flag(:trap_exit, true)
      allow_into_sandbox(self(), test_pid)
      read_in_sandbox()

      Fill.read_ids(entity_type, actor_user_id)
    end
  end

  # The deltas the session has sent so far, flushed from the mailbox.
  defp flush_deltas(acc \\ []) do
    receive do
      {:sync_deltas, _cursor, deltas, _applied_seq, _final_seq} -> flush_deltas(acc ++ deltas)
    after
      0 -> acc
    end
  end

  # The numbers claimed by the frames received so far that name a row of the given id, in the order
  # they came.
  defp claims_naming(id) do
    receive do
      {:sync_deltas, _cursor, deltas, claim, _final_seq} ->
        if Enum.any?(deltas, &(&1.id == id)),
          do: [claim | claims_naming(id)],
          else: claims_naming(id)
    after
      0 -> []
    end
  end

  # The next ready frame, as {key, ids, deltas}, with the deltas a query's read sent before it.
  defp await_ready(acc \\ []) do
    receive do
      {:sync_deltas, nil, deltas, nil, nil} -> await_ready(acc ++ deltas)
      {:sync_query, {:ready, key, ids, _values, nil}} -> {key, ids, acc}
    after
      1_000 -> flunk("the client was never told the query is ready")
    end
  end

  # The frames received so far in the order they came, each as its cursor, deltas and final seq.
  defp received_frames do
    receive do
      {:sync_deltas, cursor, deltas, _claim, final_seq} ->
        [{cursor, deltas, final_seq} | received_frames()]
    after
      0 -> []
    end
  end

  defp await_fill(acc \\ []) do
    receive do
      {:sync_deltas, _cursor, deltas, _applied_seq, _final_seq} -> await_fill(acc ++ deltas)
      {:sync_synced, :all, _cursor, _final_seq} -> acc
      {:sync_synced, {:types, _types, _applied_seq}, _cursor, _final_seq} -> await_fill(acc)
    after
      1_000 -> flunk("the client was never told it holds everything")
    end
  end

  # Runs the stream's pump over what the session sends until the marker saying the client holds
  # everything is written.
  defp pump_until_filled(conn, session, test_pid) do
    {:cont, conn} = SSE.process_message(conn, nil, nil, sync_session: session)

    if conn.resp_body =~ ~s("scope":"all") do
      send(test_pid, :filled)
    else
      pump_until_filled(conn, session, test_pid)
    end
  end

  # The scopes of the completeness markers in the order they arrive, up to the one saying the client
  # holds everything.
  defp synced_scopes(acc \\ []) do
    receive do
      {:sync_synced, :all, _cursor, _final_seq} -> Enum.reverse([:all | acc])
      {:sync_synced, scope, _cursor, _final_seq} -> synced_scopes([scope | acc])
    after
      1_000 -> flunk("the client was never told it holds everything")
    end
  end

  # The page types are a build artifact read from a dump file, so a test says what the build
  # worked out by writing one and letting the registry read it.
  defp page_types(types_by_page) do
    dump_path = SyncPageTypesStub.dump_path()

    File.rm(dump_path)

    dump_path
    |> Path.dirname()
    |> File.mkdir_p!()

    types_by_page
    |> Enum.reduce(PLT.start(), fn {page, types}, plt -> PLT.put(plt, page, types) end)
    |> PLT.dump(dump_path)

    PageTypes.init(nil)

    :ok
  end

  describe "start_link/1 - coming back" do
    setup do
      user =
        %{email: "resumed@example.com"}
        |> Module14.new()
        |> DB.create!()

      page_types(%{})

      %{user: user}
    end

    # What a returning client is taken to hold, given rather than read: a row the user could read
    # when the held ids were read, which the gap's chunk then finds gone.
    defp held_ids(held) do
      fn entity_type, _actor_user_id ->
        held
        |> Map.get(entity_type, [])
        |> PackedIds.pack()
      end
    end

    test "names the rebuild it was started with in the places it hands over" do
      renamed = create("renamed")
      gap = [logged(:update, Module2, renamed.id, %{"c" => "renamed"}, 301)]

      start_session!(gap: gap, rebuild_seq: 4)

      assert_receive {:sync_deltas, cursor, [_delta], _seq, _final_seq}
      assert cursor == cursor_at(301, 4)

      assert_receive {:sync_synced, :all, all_cursor, _final_seq}
      assert all_cursor == cursor_at(301, 4)
    end

    test "hands a row written several times while away over whole, once, as it stands" do
      renamed = create("renamed twice")

      gap = [
        logged(:update, Module2, renamed.id, %{"c" => "renamed once"}, 301),
        logged(:update, Module2, renamed.id, %{"c" => "renamed twice"}, 302)
      ]

      start_session!(gap: gap)

      assert_receive {:sync_deltas, cursor, [%{data: data, id: id, op: :put_entity}], _seq,
                      _final_seq}

      assert id == renamed.id
      assert data.c == "renamed twice"
      assert cursor == cursor_at(302)

      assert_receive {:sync_synced, :all, all_cursor, _final_seq}
      assert all_cursor == cursor_at(302)
      refute_received {:sync_deltas, _cursor, _deltas, _seq, _final_seq}
    end

    # The held ids are read after the grant, so the row is among them - and handed over whole all
    # the same, since the client may never have got it.
    test "hands over a row a grant given while away opens up", %{user: user} do
      opened = DB.create!(PolicyModule1.new())
      Auth.grant_role(user, :viewer, opened)

      grant = %{
        "entity_id" => opened.id,
        "entity_type" => "Hologram.Test.Fixtures.Policy.Module1",
        "id" => Entity.generate_id(),
        "role" => "viewer",
        "user_id" => user.id
      }

      start_session!(
        actor_user_id: user.id,
        gap: [logged(:create, RoleGrant, grant["id"], grant, 301)]
      )

      assert_receive {:sync_deltas, _cursor, [%{id: id, op: :put_entity}], _seq, _final_seq}
      assert id == opened.id

      assert_receive {:sync_synced, :all, _cursor, _final_seq}
    end

    test "drops a row it takes the client to hold that the user can no longer read" do
      gone = create("deleted while away")
      DB.delete!(gone)

      data = %{"a" => true, "b" => nil, "c" => "deleted while away", "id" => gone.id}

      start_session!(
        gap: [logged(:delete, Module2, gone.id, data, 301)],
        read_ids: held_ids(%{Module2 => [gone.id]})
      )

      assert_receive {:sync_deltas, _cursor, deltas, _seq, _final_seq}
      assert deltas == [Frame.unsync_entity(gone.id, Module2)]
    end

    # The grant was revoked after the held ids were read, which held_ids/1 stands in for: the search
    # back from the grant's delete reaches the row, and the session takes the client to hold it.
    test "drops a held row a grant revoked while away hid", %{user: user} do
      hidden = DB.create!(PolicyModule1.new())

      grant = %{
        "entity_id" => hidden.id,
        "entity_type" => "Hologram.Test.Fixtures.Policy.Module1",
        "id" => Entity.generate_id(),
        "role" => "viewer",
        "user_id" => user.id
      }

      start_session!(
        actor_user_id: user.id,
        gap: [logged(:delete, RoleGrant, grant["id"], grant, 301)],
        read_ids: held_ids(%{PolicyModule1 => [hidden.id]})
      )

      assert_receive {:sync_deltas, _cursor, deltas, _seq, _final_seq}
      assert deltas == [Frame.unsync_entity(hidden.id, PolicyModule1)]
    end

    # Read without its payloads, as a returning client's gap is, so the grants name the rows only
    # once the session has read them back.
    test "follows the grants of a gap read without its payloads", %{user: user} do
      opened = DB.create!(PolicyModule1.new())
      hidden = DB.create!(PolicyModule1.new())
      Auth.grant_role(user, :viewer, hidden)

      left_at = Oplog.last_serial()

      Auth.grant_role(user, :viewer, opened)
      Auth.revoke_role(user, :viewer, hidden)

      gap = Oplog.read_after(left_at, 10)

      assert Enum.map(gap, &{&1.op, &1.new_data, &1.old_data}) == [
               {:create, nil, nil},
               {:delete, nil, nil}
             ]

      start_session!(
        actor_user_id: user.id,
        gap: gap,
        read_ids: held_ids(%{PolicyModule1 => [hidden.id]})
      )

      deltas = await_fill()

      assert Enum.any?(deltas, &(&1.op == :put_entity and &1.id == opened.id))
      assert Frame.unsync_entity(hidden.id, PolicyModule1) in deltas
    end

    test "tells a client that missed nothing that it holds everything, and nothing else" do
      create("unchanged")

      start_session!(gap: [])

      assert_receive {:sync_synced, :all, _cursor, _final_seq}
      refute_received {:sync_deltas, _cursor, _deltas, _seq, _final_seq}
    end

    # A client holds only the rows of a lazy type its queries brought, never every row its user
    # may read.
    test "reads no held ids of a lazy type" do
      test_pid = self()

      read_ids = fn entity_type, _actor_user_id ->
        send(test_pid, {:read_ids, entity_type})

        PackedIds.pack([])
      end

      start_session!(gap: [], read_ids: read_ids, synced_types: [LazyModule, Module2])

      assert_receive {:sync_synced, :all, _cursor, _final_seq}
      assert_received {:read_ids, Module2}
      refute_received {:read_ids, LazyModule}
    end

    # Every save at or below the edge ended before the gap was read, so the numbers up to it are
    # final once the gap is told, past the last effect it read.
    test "dates the catch-up's end by the edge" do
      start_session!(gap: [], edge: 200)

      assert_receive {:sync_synced, :all, _cursor, 200}
    end

    # Each chunk's numbers are final up to its last effect, and the catch-up's up to the edge.
    test "tells the gap a chunk at a time, each dated by its last effect, a row in two chunks once" do
      put_sync_limits(rows_per_frame: 1)

      first = create("first")
      second = create("second")

      gap = [
        logged(:update, Module2, first.id, %{"c" => "first"}, 301),
        logged(:update, Module2, second.id, %{"c" => "second"}, 302),
        logged(:update, Module2, first.id, %{"c" => "first"}, 303)
      ]

      start_session!(gap: gap)

      assert [
               {:sync_deltas, first_cursor, [%{id: first_id}], _first_seq, 301},
               {:sync_deltas, second_cursor, [%{id: second_id}], _second_seq, 302},
               {:sync_synced, :all, all_cursor, 303}
             ] = frames_through_all()

      assert first_id == first.id
      assert first_cursor == cursor_at(301)
      assert second_id == second.id
      assert second_cursor == cursor_at(302)

      assert all_cursor == cursor_at(303)
      refute_received {:sync_deltas, _cursor, _deltas, _seq, _final_seq}
    end

    # A transaction below an effect the gap read returned can still have been open then.
    test "claims no place past the edge the gap read reached, and the marker claims the edge" do
      renamed = create("renamed")

      gap = [
        logged(:update, Module2, renamed.id, %{"c" => "renamed"}, 301),
        logged(:update, Module2, renamed.id, %{"c" => "renamed"}, 302)
      ]

      start_session!(gap: gap, edge: 300)

      assert_receive {:sync_deltas, cursor, [%{id: _id}], _seq, 300}
      assert cursor == cursor_at(300)

      assert_receive {:sync_synced, :all, all_cursor, 300}
      assert all_cursor == cursor_at(300)
    end

    test "names this replica's number with the rows its batches in the gap wrote" do
      moved = create("moved while away")

      gap = [
        logged(:update, Module2, moved.id, %{"c" => "moved"}, 301, ref(@replica_id, 9))
      ]

      start_session!(applied_seq: 3, gap: gap, replica_id: @replica_id)

      assert_receive {:sync_deltas, _cursor, [%{id: _id}], 9, _final_seq}, 1_000
    end

    # The stream couldn't read the number, so the session reads it before the catch-up.
    test "reads the number the session wasn't given before the catch-up" do
      moved = create("moved while away")

      Connection.transaction(fn ->
        Record.claim!(
          @replica_id,
          5,
          Entity.generate_id(),
          nil,
          "0123456789abcdef0123456789abcdef"
        )

        Record.complete!(@replica_id, 5, %{"overridden_values" => %{}, "status" => "confirmed"})
      end)

      gap = [logged(:update, Module2, moved.id, %{"c" => "moved"}, 301)]

      start_session!(applied_seq: :unread, gap: gap, replica_id: @replica_id)

      assert_receive {:sync_deltas, _cursor, [%{id: _id}], 5, _final_seq}, 1_000
    end

    # The batch's transaction was open when the gap was read, below the gap's own, and committed
    # before the chunk's rows were read, which hold it.
    test "names this replica's batch the rows hold that committed below the gap's last effect" do
      moved = create("moved while away")
      overtake(moved, 250, 7)

      gap = [logged(:update, Module2, moved.id, %{"c" => "moved"}, 301)]

      start_session!(applied_seq: 3, edge: 200, gap: gap, replica_id: @replica_id)

      assert_receive {:sync_deltas, _cursor, [%{id: id, op: :put_entity}], 7, _final_seq}
      assert id == moved.id
    end

    # One transaction can hold several of this replica's batches, and a chunk can end inside it.
    test "names this replica's batch in the chunk's last transaction that a later chunk holds" do
      put_sync_limits(rows_per_frame: 1)

      moved = create("moved while away")

      gap = [
        logged(:update, Module2, moved.id, %{"c" => "x"}, 301, ref(@replica_id, 4)),
        logged(:update, Module2, moved.id, %{"c" => "y"}, 302, ref(@replica_id, 5))
      ]

      overtake(moved, 302, 5)

      start_session!(applied_seq: 3, gap: gap, replica_id: @replica_id)

      assert_receive {:sync_deltas, _cursor, [%{id: _id, op: :put_entity}], 5, _final_seq}, 1_000
    end

    # The client went away before the batch's answer, so its create is still pending and it holds no
    # row under the id. Only a drop by id claiming the batch's number lands the create, so the
    # answer to the batch sent again files nothing. A drop by hash claims no number.
    test "tells the client to drop a row its own batch in the gap created that its user may not read" do
      hidden = DB.create!(PolicyModule1.new())

      gap = [
        logged(
          :create,
          PolicyModule1,
          hidden.id,
          %{"public" => false},
          301,
          ref(@replica_id, 9)
        )
      ]

      start_session!(applied_seq: 3, gap: gap, replica_id: @replica_id)

      assert_receive {:sync_deltas, _cursor, deltas, 9, _final_seq}, 1_000
      assert deltas == [Frame.unsync_entity(hidden.id, PolicyModule1)]

      refute_receive {:sync_deltas, _cursor, _deltas, nil, _final_seq}, 100
    end

    test "joins the node's sessions before it reads what its user may read" do
      test_pid = self()
      read_ids = read_ids_in_sandbox()

      read_ids_joined = fn entity_type, actor_user_id ->
        send(test_pid, {:joined?, Enum.any?(Sessions.list(), &(elem(&1, 0) == self()))})

        read_ids.(entity_type, actor_user_id)
      end

      start_session!(gap: [], read_ids: read_ids_joined)

      assert_receive {:joined?, true}
      assert_receive {:sync_synced, :all, _cursor, _final_seq}
    end

    # The stream starts a session filling the client in this one's place, so this one tells
    # nothing more, and stops once the stream asks it to: ending on its own, it would take down a
    # stream that doesn't trap exits.
    test "asks the stream to fill the client again when the log says it has to be" do
      session = start_session!(read_gap: fn -> {:full_resync, :gap_too_large} end)
      ref = Process.monitor(session)

      assert_receive {:sync_refill, ^session, :gap_too_large}, 1_000
      refute_receive {:DOWN, ^ref, :process, ^session, _reason}, 100

      send(session, {:live, hand_built_part(whole_types: [PolicyModule1])})
      send(session, :sync_stop)

      assert_receive {:DOWN, ^ref, :process, ^session, :normal}
      refute_received {:sync_deltas, _cursor, _deltas, _claim, _final_seq}
      refute_received {:sync_synced, _scope, _cursor, _final_seq}
    end

    test "logs no error when the log says the client has to be sent everything again" do
      log =
        ExUnit.CaptureLog.capture_log(fn ->
          session = start_session!(read_gap: fn -> {:full_resync, :gap_too_large} end)
          ref = Process.monitor(session)

          assert_receive {:sync_refill, ^session, :gap_too_large}, 1_000
          send(session, :sync_stop)

          assert_receive {:DOWN, ^ref, :process, ^session, _reason}
        end)

      refute log =~ "terminating"
    end

    # The batch reaches the session before the catch-up is over, dated at the gap's edge, so it is
    # told - and below the edge read once the catch-up is over, so it may be in some of what the
    # catch-up read and not in the rest. Routed during the held read, a real batch would be wholly
    # below the edge and passed over: the date makes it one not finished when the edge was read.
    test "tells a batch routed during the catch-up after the marker, its rows whole" do
      task = create("before")
      test_pid = self()
      read_ids = read_ids_in_sandbox()

      read_ids_routing = fn entity_type, actor_user_id ->
        if entity_type == Module2 do
          send(test_pid, :reading)

          receive do
            :routed -> :ok
          end
        end

        read_ids.(entity_type, actor_user_id)
      end

      session = start_session!(gap: [], read_ids: read_ids_routing)

      assert_receive :reading, 1_000
      DB.update!(Module2, task.id, c: "after")
      route([live_effect(:update, Module2, task.id, %{"c" => "after"})], 1)
      send(session, :routed)

      assert_receive {:sync_synced, :all, _cursor, _final_seq}, 1_000

      assert_receive {:sync_deltas, _cursor, [%{data: data, id: id, op: :put_entity}], _seq,
                      _final_seq},
                     1_000

      assert id == task.id
      assert data.c == "after"
    end

    # The batch's rows are read before the gap's edge, and a transaction committing in between
    # writes the row again - which the gap holds, and the chunk's rows hold too. Told after the
    # marker, the batch would put the row back as it stood before that transaction, under the edge.
    test "passes over a batch routed during the catch-up that committed wholly below the edge" do
      row = create("before")

      batch = [logged(:update, Module2, row.id, %{"c" => "before"}, 101)]
      part = Live.part_now(batch, nil, Edges.index(), QueryCache.synced_types(), at_seq(100), 100)

      DB.update!(Module2, row.id, c: "after")

      gap = [logged(:update, Module2, row.id, %{"c" => "after"}, 151)]

      session =
        start_session!(
          edge: 200,
          read_gap: fn ->
            send(self(), {:live, part})

            {:ok, gap}
          end
        )

      assert_receive {:sync_deltas, cursor, [%{data: data, id: id, op: :put_entity}], _seq,
                      _final_seq}

      assert id == row.id
      assert data.c == "after"
      assert cursor == cursor_at(151)

      assert_receive {:sync_synced, :all, all_cursor, _final_seq}
      assert all_cursor == cursor_at(200)

      await_live(session)
      refute_received {:sync_deltas, _cursor, _deltas, _seq, _final_seq}
    end

    # Read in a round the dispatcher ended before the session read the edge, so the gap holds every
    # effect it does, also the ones above the edge, which a round sends as they commit.
    test "passes over a batch routed during the catch-up read from below the edge, though it reaches past it" do
      row = create("before")

      batch = [
        logged(:update, Module2, row.id, %{"c" => "before"}, 191),
        logged(:update, Module2, row.id, %{"c" => "before"}, 201)
      ]

      part = Live.part_now(batch, nil, Edges.index(), QueryCache.synced_types(), at_seq(190), 190)

      DB.update!(Module2, row.id, c: "after")

      gap = [
        logged(:update, Module2, row.id, %{"c" => "after"}, 195),
        logged(:update, Module2, row.id, %{"c" => "before"}, 201)
      ]

      session =
        start_session!(
          edge: 200,
          read_gap: fn ->
            send(self(), {:live, part})

            {:ok, gap}
          end
        )

      assert_receive {:sync_deltas, _cursor, [%{data: data, id: id, op: :put_entity}], _seq,
                      _final_seq}

      assert id == row.id
      assert data.c == "after"

      assert_receive {:sync_synced, :all, _all_cursor, _final_seq}

      await_live(session)
      refute_received {:sync_deltas, _cursor, _deltas, _seq, _final_seq}
    end

    # Read once every save at or below the edge had ended, so its rows are no older than any of
    # them, and a save in it can have committed after the gap was read.
    test "tells a batch routed during the catch-up read from the edge" do
      row = create("after")

      batch = [logged(:update, Module2, row.id, %{"c" => "after"}, 201)]
      part = Live.part_now(batch, nil, Edges.index(), QueryCache.synced_types(), at_seq(200), 200)

      start_session!(
        edge: 200,
        read_gap: fn ->
          send(self(), {:live, part})

          {:ok, []}
        end
      )

      assert_receive {:sync_synced, :all, _cursor, _final_seq}

      assert_receive {:sync_deltas, cursor, [%{data: data, id: id, op: :put_entity}], _seq,
                      _final_seq}

      assert id == row.id
      assert data.c == "after"
      assert cursor == cursor_at(200)
    end
  end

  describe "start_link/1 - sync's own pool" do
    # Read outside the test's sandbox, so the reader asks the connection who it is rather than
    # reading rows.
    test "reads a fill through sync's own pool when it is started" do
      put_app_env(:sync, pool_size: 1)
      start_supervised!(Pool.child_spec())

      page_types(%{})
      test_pid = self()

      read_fill = fn _entity_type, _actor_user_id, _replica_id, _synced_types ->
        {:ok, %Postgrex.Result{rows: [[name]]}} =
          Connection.query("SELECT current_setting('application_name')")

        send(test_pid, {:read_on, name})

        {[], nil}
      end

      start_session!(read_fill: read_fill)

      assert_receive {:read_on, "hologram_sync"}, 1_000
      assert_receive {:sync_synced, :all, _cursor, _final_seq}, 1_000
    end

    # A grant moving a whole type under a connected client is what keeps it current, which a wave
    # filling on sync's pool mustn't hold up.
    test "reads a type again for a connected client on the app's pool" do
      put_app_env(:sync, pool_size: 1)
      start_supervised!(Pool.child_spec())

      page_types(%{})
      test_pid = self()

      user =
        %{email: "connected@example.com"}
        |> Module14.new()
        |> DB.create!()

      read_fill = fn _entity_type, _actor_user_id, _replica_id, _synced_types ->
        {:ok, %Postgrex.Result{rows: [[name]]}} =
          Connection.query("SELECT current_setting('application_name')")

        send(test_pid, {:read_on, name})

        {[], nil}
      end

      session = start_session!(actor_user_id: user.id, read_fill: read_fill)

      assert_receive {:sync_synced, :all, _cursor, _final_seq}, 1_000
      flush_messages()

      grant = %{
        "entity_id" => nil,
        "entity_type" => "Hologram.Test.Fixtures.Policy.Module1",
        "id" => Entity.generate_id(),
        "role" => "viewer",
        "user_id" => user.id
      }

      effects = [logged(:create, RoleGrant, grant["id"], grant, 301)]
      synced_types = QueryCache.synced_types()
      part = Live.part_now(effects, user.id, Edges.index(), synced_types, at_seq(301), 301)

      assert PolicyModule1 in part.whole_types

      send(session, {:live, part})

      assert_receive {:read_on, name}, 1_000
      refute name == "hologram_sync"
    end

    test "reads a catch-up through sync's own pool when it is started" do
      put_app_env(:sync, pool_size: 1)
      start_supervised!(Pool.child_spec())

      page_types(%{})
      test_pid = self()

      read_ids = fn _entity_type, _actor_user_id ->
        {:ok, %Postgrex.Result{rows: [[name]]}} =
          Connection.query("SELECT current_setting('application_name')")

        send(test_pid, {:read_on, name})

        ""
      end

      start_session!(gap: [], read_ids: read_ids)

      assert_receive {:read_on, "hologram_sync"}, 1_000
      assert_receive {:sync_synced, :all, _cursor, _final_seq}, 1_000
    end
  end

  describe "start_link/1 - coming back, at the gate" do
    setup do
      page_types(%{})

      stop_supervised!(Gate)
      start_supervised!({Gate, limit: 1})

      test_pid = self()

      holder =
        spawn_link(fn ->
          Gate.ask()

          receive do
            {:gate, :open} -> send(test_pid, :holding)
          end

          Process.sleep(:infinity)
        end)

      assert_receive :holding

      %{holder: holder}
    end

    defp registered?(session) do
      Enum.any?(Sessions.list(), &(elem(&1, 0) == session))
    end

    test "catches a client up only once the gate lets it in, and joins the sessions then", %{
      holder: holder
    } do
      session = start_session!(gap: [])
      :sys.get_state(session)

      refute registered?(session)
      refute_received {:sync_synced, :all, _cursor, _final_seq}

      Process.unlink(holder)
      Process.exit(holder, :kill)

      assert_receive {:sync_synced, :all, _cursor, _final_seq}, 1_000
      assert registered?(session)
    end

    test "leaves the gate once its client is caught up", %{holder: holder} do
      start_session!(gap: [])

      Process.unlink(holder)
      Process.exit(holder, :kill)

      assert_receive {:sync_synced, :all, _cursor, _final_seq}, 1_000

      wait_until(fn -> :sys.get_state(Gate).holders == %{} end)
    end

    test "stops when the gate goes while it waits" do
      session = start_session!(gap: [])
      :sys.get_state(session)
      ref = Process.monitor(session)

      stop_supervised!(Gate)

      assert_receive {:DOWN, ^ref, :process, ^session, {:shutdown, :gate_gone}}, 1_000
    end
  end

  describe "start_link/1 - coming back to rows lost before the held read" do
    setup do
      page_types(%{})

      parent = DB.create!(PolicyModule1.new())

      child =
        [parent_id: parent.id]
        |> PolicyModule5.new()
        |> DB.create!()

      %{child: child, parent: parent}
    end

    # Every frame up to the marker saying the client holds everything, each as `{deltas, applied
    # seq}`.
    defp await_frames(acc \\ []) do
      receive do
        {:sync_deltas, _cursor, deltas, applied_seq, _final_seq} ->
          await_frames([{deltas, applied_seq} | acc])

        {:sync_synced, :all, _cursor, _final_seq} ->
          Enum.reverse(acc)
      after
        1_000 -> flunk("the client was never told it holds everything")
      end
    end

    # The rows the frames told by hash, per type, each checked against the digests of the given
    # candidates.
    defp hashed(frames, candidates) do
      for {deltas, _seq} <- frames,
          %{data: %{digests: digests, salt: salt}, op: :unsync_hashed, type: type} <- deltas,
          digest <- digests,
          id <- candidates,
          Frame.drop_digest(salt, id) == digest,
          do: {type, id}
    end

    test "drops by hash a row whose parent went private while away", %{
      child: child,
      parent: parent
    } do
      gap = [logged(:update, PolicyModule1, parent.id, %{"public" => false}, 301)]

      start_session!(applied_seq: 3, gap: gap, replica_id: @replica_id)

      frames = await_frames()

      hashed_rows =
        frames
        |> hashed([child.id, parent.id])
        |> Enum.sort()

      assert hashed_rows == [
               {"Hologram.Test.Fixtures.Policy.Module1", parent.id},
               {"Hologram.Test.Fixtures.Policy.Module5", child.id}
             ]

      # No number: the client doesn't take a write of its own to a row whose set the drop changes
      # as being in what it holds.
      for {deltas, seq} <- frames, Enum.any?(deltas, &(&1.op == :unsync_hashed)) do
        assert seq == nil
      end

      refute Enum.any?(frames, fn {deltas, _seq} ->
               Enum.any?(deltas, &(&1.op == :unsync_entity))
             end)
    end

    # The batch is dated at the gap's edge, so it is told - and below the edge read once the
    # catch-up is over. Routed during the held read, a real batch would be wholly below the edge
    # and passed over: the date makes it one not finished when the edge was read.
    test "drops by hash a row a batch routed during the catch-up hid", %{
      child: child,
      parent: parent
    } do
      DB.update!(PolicyModule1, parent.id, public: true)

      test_pid = self()
      read_ids = read_ids_in_sandbox()

      read_ids_routing = fn entity_type, actor_user_id ->
        if entity_type == Module2 do
          send(test_pid, :reading)

          receive do
            :routed -> :ok
          end
        end

        read_ids.(entity_type, actor_user_id)
      end

      session = start_session!(gap: [], read_ids: read_ids_routing)

      assert_receive :reading
      DB.update!(PolicyModule1, parent.id, public: false)
      route([live_effect(:update, PolicyModule1, parent.id, %{"public" => false})], 1)
      send(session, :routed)

      assert_receive {:sync_synced, :all, _cursor, _final_seq}

      # The held ids of both types are read after the parent went private, so neither row is held,
      # and the batch is below the trust edge: it tells both by hash, each type in a frame of its
      # own.
      assert_receive {:sync_deltas, _cursor, first, nil, _final_seq}
      assert_receive {:sync_deltas, _cursor, second, nil, _final_seq}

      hashed_rows =
        [{first, nil}, {second, nil}]
        |> hashed([child.id, parent.id])
        |> Enum.sort()

      assert hashed_rows == [
               {"Hologram.Test.Fixtures.Policy.Module1", parent.id},
               {"Hologram.Test.Fixtures.Policy.Module5", child.id}
             ]
    end

    # The chunk's search walks the tables as they stand once the child moved, so it no longer
    # reaches the child from the parent - and the move's own batch, routed meanwhile, finds the
    # child hidden and not held. The move commits after the gap was read, so its transaction is at
    # or above the gap's edge, and its batch is told.
    test "drops by hash a row its parent's going private hid that then moved", %{
      child: child,
      parent: parent
    } do
      other_parent = DB.create!(PolicyModule1.new())
      read_part = read_part_in_sandbox()
      test_pid = self()

      read_part_after_move = fn effects, actor_user_id, edges, synced_types, place, above ->
        send(test_pid, :reading_chunk)

        receive do
          :moved -> :ok
        end

        read_part.(effects, actor_user_id, edges, synced_types, place, above)
      end

      gap = [logged(:update, PolicyModule1, parent.id, %{"public" => false}, 301)]

      session = start_session!(gap: gap, read_part: read_part_after_move)

      assert_receive :reading_chunk
      DB.update!(PolicyModule5, child.id, parent_id: other_parent.id)

      moved = %{
        live_effect(:update, PolicyModule5, child.id, %{"parent_id" => other_parent.id})
        | old_data: %{"parent_id" => parent.id}
      }

      route([moved], 302)
      send(session, :moved)

      chunk_frames = await_frames()

      assert hashed(chunk_frames, [child.id]) == []

      assert_receive {:sync_deltas, _cursor, deltas, nil, _final_seq}

      assert hashed([{deltas, nil}], [child.id]) == [
               {"Hologram.Test.Fixtures.Policy.Module5", child.id}
             ]
    end

    # Both chunks reach the rows the parent's going private hid, and the first settles them.
    test "drops by hash once a row two chunks of the gap reach", %{child: child, parent: parent} do
      put_sync_limits(rows_per_frame: 1)

      gap = [
        logged(:update, PolicyModule1, parent.id, %{"public" => false}, 301),
        logged(:update, PolicyModule1, parent.id, %{"public" => false}, 302)
      ]

      start_session!(gap: gap)

      hashed_rows =
        await_frames()
        |> hashed([child.id, parent.id])
        |> Enum.sort()

      assert hashed_rows == [
               {"Hologram.Test.Fixtures.Policy.Module1", parent.id},
               {"Hologram.Test.Fixtures.Policy.Module5", child.id}
             ]
    end

    test "tells nothing of a row its user never could read whose rename is in the gap", %{
      parent: parent
    } do
      gap = [logged(:update, PolicyModule1, parent.id, %{"priority" => 5}, 301)]

      start_session!(gap: gap)

      assert await_frames() == []
    end

    test "drops by hash, never by id, a row created and hidden in the gap" do
      created = DB.create!(PolicyModule1.new())
      data = %{"id" => created.id, "public" => false}

      start_session!(gap: [logged(:create, PolicyModule1, created.id, data, 301)])

      frames = await_frames()

      assert hashed(frames, [created.id]) == [
               {"Hologram.Test.Fixtures.Policy.Module1", created.id}
             ]

      refute Enum.any?(frames, fn {deltas, _seq} ->
               Enum.any?(deltas, &(&1.op == :unsync_entity))
             end)
    end
  end

  # Every chunk reads the rows after the whole gap, so an earlier chunk can find a row whose creation
  # a later one holds.
  describe "start_link/1 - coming back to rows the client created" do
    setup do
      put_sync_limits(rows_per_frame: 1)
      page_types(%{})

      :ok
    end

    defp come_back(gap, entity_type) do
      session = start_session!(gap: gap, replica_id: @replica_id, synced_types: [entity_type])
      deltas = await_fill()

      {deltas, Held.ids(:sys.get_state(session).pot.held, entity_type)}
    end

    test "keeps a row an earlier chunk handed over" do
      %{id: id} = create("created")
      own_ref = ref(@replica_id, 4)

      gap = [
        logged(:update, Module2, id, %{"c" => "created"}, 301),
        logged(:create, Module2, id, %{"a" => true, "c" => "created"}, 302, own_ref)
      ]

      {deltas, held_ids} = come_back(gap, Module2)

      assert [%{id: ^id, op: :put_entity}] = deltas
      assert held_ids == [id]
    end

    test "hands over a row of a lazy type an earlier chunk checked and didn't hand over" do
      %{id: id} =
        %{name: "shoes"}
        |> LazyModule.new()
        |> DB.create!()

      own_ref = ref(@replica_id, 4)

      gap = [
        logged(:update, LazyModule, id, %{"name" => "shoes"}, 301),
        logged(:create, LazyModule, id, %{"name" => "shoes"}, 302, own_ref)
      ]

      {deltas, held_ids} = come_back(gap, LazyModule)

      assert [%{data: %{"$own": true}, id: ^id, op: :put_entity}] = deltas
      assert held_ids == [id]
    end

    test "hands over a row of a lazy type an earlier chunk took as moved and didn't hand over" do
      %{id: id} =
        %{name: "shoes"}
        |> LazyModule.new()
        |> DB.create!()

      own_ref = ref(@replica_id, 4)

      gap = [
        logged(:create, LazyModule, id, %{"name" => "shoes"}, 301),
        logged(:create, LazyModule, id, %{"name" => "shoes"}, 302, own_ref)
      ]

      {deltas, held_ids} = come_back(gap, LazyModule)

      assert [%{data: %{"$own": true}, id: ^id, op: :put_entity}] = deltas
      assert held_ids == [id]
    end
  end

  describe "start_link/1 - coming back to a type-wide grant" do
    setup do
      user =
        %{email: "resumed@example.com"}
        |> Module14.new()
        |> DB.create!()

      page_types(%{})

      readable =
        [public: true]
        |> PolicyModule1.new()
        |> DB.create!()

      hidden = DB.create!(PolicyModule1.new())

      %{hidden: hidden, readable: readable, user: user}
    end

    # A grant's delete written to the log, where the session asks whether the gap took a grant of
    # its user's away - an entry of the gap naming it, at its place.
    defp logged_grant_delete(grant) do
      %{seq: seq} =
        insert_oplog_row(%{entity_id: grant["id"], entity_type: RoleGrant, old_data: grant})

      logged(:delete, RoleGrant, grant["id"], grant, seq)
    end

    defp type_grant(user) do
      %{
        "entity_id" => nil,
        "entity_type" => "Hologram.Test.Fixtures.Policy.Module1",
        "id" => Entity.generate_id(),
        "role" => "viewer",
        "user_id" => user.id
      }
    end

    test "hands over every row of a type a grant given while away opens, once", %{
      hidden: hidden,
      readable: readable,
      user: user
    } do
      # A chunk per grant effect, each naming the type.
      put_sync_limits(rows_per_frame: 1)

      Auth.grant_role(user, :viewer, PolicyModule1)

      grant = type_grant(user)

      start_session!(
        actor_user_id: user.id,
        gap: [
          logged(:create, RoleGrant, grant["id"], grant, 301),
          logged(:create, RoleGrant, grant["id"], grant, 302)
        ]
      )

      deltas = await_fill()

      put_ids =
        for %{op: :put_entity, type: "Hologram.Test.Fixtures.Policy.Module1", id: id} <- deltas,
            do: id

      assert Enum.sort(put_ids) == Enum.sort([readable.id, hidden.id])
      refute Enum.any?(deltas, &(&1.op == :keep_hashed))
    end

    test "tells the client which rows of a type to keep once a grant on all of it is gone", %{
      readable: readable,
      user: user
    } do
      grant = type_grant(user)

      start_session!(
        actor_user_id: user.id,
        gap: [logged_grant_delete(grant)]
      )

      frames = await_frames()

      keeps = for {deltas, _seq} <- frames, %{op: :keep_hashed} = keep <- deltas, do: keep
      kept_types = Enum.map(keeps, & &1.type)

      # The child reads through its parent, so the grant reached every row of it too.
      assert Enum.sort(kept_types) == [
               "Hologram.Test.Fixtures.Policy.Module1",
               "Hologram.Test.Fixtures.Policy.Module5"
             ]

      keep = Enum.find(keeps, &(&1.type == "Hologram.Test.Fixtures.Policy.Module1"))

      assert keep.data.digests == [Frame.drop_digest(keep.data.salt, readable.id)]

      for {deltas, seq} <- frames, Enum.any?(deltas, &(&1.op == :keep_hashed)) do
        assert seq == nil
      end
    end

    # A grant's id is worked out from who holds which role on what, so a client could hash its
    # guesses - grants go out as the list the client may keep instead.
    test "tells grants the user may not read by a keep list, never by hash", %{user: user} do
      :persistent_term.put(QueryCacheStub.persistent_term_key(), %{
        permission_checking?: false,
        synced_types: [Module2, PolicyModule1, PolicyModule5, RoleGrant]
      })

      other =
        %{email: "other@example.com"}
        |> Module14.new()
        |> DB.create!()

      third =
        %{email: "third@example.com"}
        |> Module14.new()
        |> DB.create!()

      Auth.grant_role(user, :viewer, PolicyModule1)
      Auth.grant_role(other, :viewer, PolicyModule1)
      Auth.grant_role(third, :viewer, PolicyModule1)

      grants = DB.read(RoleGrant)
      own_grant = Enum.find(grants, &(&1.user_id == user.id))

      [first_hidden, second_hidden] =
        Enum.map([other, third], fn holder ->
          grant = Enum.find(grants, &(&1.user_id == holder.id))

          data = %{
            "entity_id" => nil,
            "entity_type" => "Hologram.Test.Fixtures.Policy.Module1",
            "id" => grant.id,
            "role" => "viewer",
            "user_id" => holder.id
          }

          {grant.id, data}
        end)

      # Two chunks, each hiding another user's grant: the list goes out once.
      put_sync_limits(rows_per_frame: 1)

      start_session!(
        actor_user_id: user.id,
        gap: [
          logged(:create, RoleGrant, elem(first_hidden, 0), elem(first_hidden, 1), 301),
          logged(:create, RoleGrant, elem(second_hidden, 0), elem(second_hidden, 1), 302)
        ]
      )

      frames = await_frames()
      deltas = Enum.flat_map(frames, fn {deltas, _seq} -> deltas end)

      refute Enum.any?(
               deltas,
               &(&1.op == :unsync_hashed and &1.type == "Hologram.Auth.RoleGrant")
             )

      assert [keep] =
               Enum.filter(
                 deltas,
                 &(&1.op == :keep_hashed and &1.type == "Hologram.Auth.RoleGrant")
               )

      assert keep.data.digests == [Frame.drop_digest(keep.data.salt, own_grant.id)]
    end

    # The second read of what the user may read of grants stands for one made after the held ids
    # were read - a grant the user's own write created meanwhile, say - which no part has told.
    test "keeps the grants its user may read when the list is read, and drops one by id once hidden",
         %{user: user} do
      :persistent_term.put(QueryCacheStub.persistent_term_key(), %{
        permission_checking?: false,
        synced_types: [Module2, PolicyModule1, PolicyModule5, RoleGrant]
      })

      other =
        %{email: "other@example.com"}
        |> Module14.new()
        |> DB.create!()

      Auth.grant_role(other, :viewer, PolicyModule1)

      other_grant =
        RoleGrant
        |> DB.read()
        |> Enum.find(&(&1.user_id == other.id))

      made_meanwhile = Entity.generate_id()

      grant_data = fn id, holder_id ->
        %{
          "entity_id" => nil,
          "entity_type" => "Hologram.Test.Fixtures.Policy.Module1",
          "id" => id,
          "role" => "viewer",
          "user_id" => holder_id
        }
      end

      read_ids = read_ids_in_sandbox()
      reads = :counters.new(1, [])

      read_ids_twice = fn entity_type, actor_user_id ->
        if entity_type == RoleGrant do
          :counters.add(reads, 1, 1)

          if :counters.get(reads, 1) > 1,
            do: PackedIds.pack([made_meanwhile]),
            else: PackedIds.pack([])
        else
          read_ids.(entity_type, actor_user_id)
        end
      end

      put_sync_limits(rows_per_frame: 1)

      start_session!(
        actor_user_id: user.id,
        gap: [
          logged(
            :create,
            RoleGrant,
            other_grant.id,
            grant_data.(other_grant.id, other.id),
            301
          ),
          logged(
            :delete,
            RoleGrant,
            made_meanwhile,
            grant_data.(made_meanwhile, user.id),
            302
          )
        ],
        read_ids: read_ids_twice
      )

      deltas = Enum.flat_map(await_frames(), fn {deltas, _seq} -> deltas end)

      assert [keep] =
               Enum.filter(
                 deltas,
                 &(&1.op == :keep_hashed and &1.type == "Hologram.Auth.RoleGrant")
               )

      assert keep.data.digests == [Frame.drop_digest(keep.data.salt, made_meanwhile)]
      assert Frame.unsync_entity(made_meanwhile, RoleGrant) in deltas
    end

    test "tells no keep list once a grant of another user's on all of a type is gone", %{
      user: user
    } do
      other =
        %{email: "other@example.com"}
        |> Module14.new()
        |> DB.create!()

      grant = type_grant(other)

      start_session!(
        actor_user_id: user.id,
        gap: [logged_grant_delete(grant)]
      )

      refute Enum.any?(await_frames(), fn {deltas, _seq} ->
               Enum.any?(deltas, &(&1.op == :keep_hashed))
             end)
    end

    # The client holds only the rows of a lazy type its queries brought, so a list of the ones to
    # keep would drop the rest of what its user may read.
    test "tells no keep list of a lazy type once a grant on all of it is gone", %{user: user} do
      test_pid = self()

      LazyPolicy.new()
      |> DB.create!()
      |> then(&Auth.grant_role(user, :viewer, &1))

      read_held_rows = fn entity_type, ids, actor_user_id, replica_id, synced_types ->
        send(test_pid, {:read_held_rows, entity_type, ids})

        Fill.read_held_rows_now(entity_type, ids, actor_user_id, replica_id, synced_types)
      end

      grant = %{type_grant(user) | "entity_type" => "Hologram.Test.Fixtures.Policy.Module66"}

      start_session!(
        actor_user_id: user.id,
        gap: [logged_grant_delete(grant)],
        read_held_rows: read_held_rows,
        synced_types: [LazyPolicy]
      )

      refute Enum.any?(await_frames(), fn {deltas, _seq} ->
               Enum.any?(deltas, &(&1.op == :keep_hashed))
             end)

      assert_received {:read_held_rows, LazyPolicy, []}
    end

    # The reread hands every row of the type over, so a later chunk writing one of them sends it no
    # second time.
    test "hands a row of a type read again whole over once, whatever later chunks write", %{
      hidden: hidden,
      readable: readable,
      user: user
    } do
      put_sync_limits(rows_per_frame: 1)

      Auth.grant_role(user, :viewer, PolicyModule1)

      grant = type_grant(user)

      start_session!(
        actor_user_id: user.id,
        gap: [
          logged(:create, RoleGrant, grant["id"], grant, 301),
          logged(:update, PolicyModule1, hidden.id, %{"priority" => 4}, 302)
        ]
      )

      put_ids =
        for %{op: :put_entity, type: "Hologram.Test.Fixtures.Policy.Module1", id: id} <-
              await_fill(),
            do: id

      assert Enum.sort(put_ids) == Enum.sort([readable.id, hidden.id])
    end
  end

  describe "start_link/1 - coming back to sets" do
    setup do
      :persistent_term.put(QueryCacheStub.persistent_term_key(), %{
        permission_checking?: false,
        synced_types: [PolicyModule1, PolicyParent]
      })

      page_types(%{})

      parent = DB.create!(PolicyParent.new())

      [kept, added] =
        Enum.map(1..2, fn _index ->
          [public: true]
          |> PolicyModule1.new()
          |> DB.create!()
        end)

      %{added: added, kept: kept, parent: parent}
    end

    defp pair_effect(op, parent, child, place) do
      data = %{"relationship" => "children", "target_id" => child.id}

      logged(op, PolicyParent, parent.id, data, place)
    end

    test "states the set a pair added while away changed", %{
      added: added,
      kept: kept,
      parent: parent
    } do
      :ok = EntityOperations.add_relationship(PolicyParent, parent.id, :children, kept.id)
      :ok = EntityOperations.add_relationship(PolicyParent, parent.id, :children, added.id)

      start_session!(gap: [pair_effect(:add_relationship, parent, added, 301)])

      deltas = await_fill()

      assert %{data: data} = Enum.find(deltas, &(&1.id == parent.id))
      assert Enum.sort(data.children) == Enum.sort([kept.id, added.id])
    end

    test "states the set a pair removed while away changed", %{kept: kept, parent: parent} do
      :ok = EntityOperations.add_relationship(PolicyParent, parent.id, :children, kept.id)

      removed =
        [public: true]
        |> PolicyModule1.new()
        |> DB.create!()

      start_session!(gap: [pair_effect(:delete_relationship, parent, removed, 301)])

      deltas = await_fill()

      assert %{data: data} = Enum.find(deltas, &(&1.id == parent.id))
      assert data.children == [kept.id]
    end

    # The client works out a set it can hold wrong from the rows at both ends of the pair. No policy
    # reads this pair, so its ends come from the pair alone.
    for {op, title} <- [add_relationship: "added", delete_relationship: "removed"] do
      test "states the sets at both ends of a pair #{title} while away" do
        [source, target, other_source, other_target] =
          Enum.map(1..4, fn _index ->
            [body: "note"]
            |> EntityModule30.new()
            |> DB.create!()
          end)

        :ok =
          EntityOperations.add_relationship(EntityModule30, other_source.id, :follows, target.id)

        :ok =
          EntityOperations.add_relationship(EntityModule30, source.id, :follows, other_target.id)

        if unquote(op) == :add_relationship do
          :ok = EntityOperations.add_relationship(EntityModule30, source.id, :follows, target.id)
        end

        data = %{"relationship" => "follows", "target_id" => target.id}

        start_session!(
          gap: [logged(unquote(op), EntityModule30, source.id, data, 301)],
          synced_types: [EntityModule30]
        )

        rows =
          for %{op: :put_entity} = delta <- await_fill(), into: %{}, do: {delta.id, delta.data}

        {target_ids, source_ids} =
          if unquote(op) == :add_relationship,
            do: {[other_target.id, target.id], [other_source.id, source.id]},
            else: {[other_target.id], [other_source.id]}

        assert MapSet.new(rows, &elem(&1, 0)) == MapSet.new([source.id, target.id])
        assert Enum.sort(rows[source.id].follows) == Enum.sort(target_ids)
        assert Enum.sort(rows[target.id].followers) == Enum.sort(source_ids)
      end
    end

    # A frame carries at most one row here, and the pair hands over both of its ends.
    test "dates only the last frame of a chunk split across frames", %{
      added: added,
      parent: parent
    } do
      put_sync_limits(rows_per_frame: 1)

      :ok = EntityOperations.add_relationship(PolicyParent, parent.id, :children, added.id)

      start_session!(gap: [pair_effect(:add_relationship, parent, added, 301)])

      assert_receive {:sync_deltas, first_cursor, [_first], _seq, first_final}
      assert {first_cursor, first_final} == {nil, nil}

      assert_receive {:sync_deltas, last_cursor, [_last], _seq, last_final}
      assert {last_cursor, last_final} == {cursor_at(301), 301}
    end

    # The client holds the parent and the pair as of the place it came back from, before its batch 4
    # wrote the parent. The first chunk restates the pair's far end and tells the pair again, filed
    # under the parent, and only the second chunk restates the parent with the batch in it.
    test "tells a pair under a row the catch-up hasn't restated yet claiming no number", %{
      kept: kept,
      parent: parent
    } do
      put_sync_limits(rows_per_frame: 1)

      :ok = EntityOperations.add_relationship(PolicyParent, parent.id, :children, kept.id)

      gap = [
        logged(:update, PolicyModule1, kept.id, %{"public" => true}, 301),
        logged(:update, PolicyParent, parent.id, %{}, 302, ref(@replica_id, 4))
      ]

      start_session!(applied_seq: 4, gap: gap, replica_id: @replica_id)

      parent_frames =
        for {:sync_deltas, _cursor, deltas, _applied_seq, _final_seq} = frame <-
              frames_through_all(),
            Enum.any?(deltas, &(&1.id == parent.id)),
            do: frame

      assert [
               {:sync_deltas, _pair_cursor, [%{id: pair_id, op: :put_relationship}], nil,
                _pair_final_seq},
               {:sync_deltas, _row_cursor, [%{id: row_id, op: :put_entity}], 4, _row_final_seq}
             ] = parent_frames

      assert {pair_id, row_id} == {parent.id, parent.id}
    end

    # A part read around the catch-up, with a serial at or below the edge read after it, is judged
    # without trusting what the client holds. It holds batch 4, which wrote the far end of a pair
    # filed under the parent, and tells the pair again under the parent it didn't read.
    test "tells a pair under a row a part read around the catch-up didn't read claiming no number",
         %{added: added, kept: kept, parent: parent} do
      :ok = EntityOperations.add_relationship(PolicyParent, parent.id, :children, added.id)

      session =
        start_session!(
          applied_seq: 4,
          gap: [logged(:update, PolicyModule1, kept.id, %{"public" => true}, 301)],
          replica_id: @replica_id
        )

      frames_through_all()

      route(
        [live_effect(:update, PolicyModule1, added.id, %{"public" => true}, ref(@replica_id, 4))],
        302
      )

      await_live(session)

      assert claims_naming(parent.id) == [nil]
    end
  end

  describe "start_link/1 - first frame" do
    test "names the session by a token of its own" do
      page_types(%{})

      first = start_session!([])
      assert_receive {:sync_session, first_token}

      second = start_session!([])
      assert_receive {:sync_session, second_token}

      assert byte_size(Base.url_decode64!(first_token, padding: false)) == 16
      assert second_token != first_token
      assert :sys.get_state(first).token == first_token
      assert :sys.get_state(second).token == second_token
    end

    test "sends the token before anything else" do
      page_types(%{})

      start_session!([])

      first_message =
        receive do
          message -> message
        after
          1_000 -> nil
        end

      assert {:sync_session, _token} = first_message
    end

    test "sends the token before the dispatcher has an edge to read" do
      page_types(%{})

      start_session!(read_edge: fn -> nil end)

      assert_receive {:sync_session, _token}
    end
  end

  describe "start_link/1 - the node's read edge" do
    # Gives the edge on the first read, then waits for the test's go and finds it gone, as a session
    # joining while the dispatcher clears it does.
    defp edge_gone_once_joined do
      test_pid = self()
      reads = :counters.new(1, [])

      fn ->
        :counters.add(reads, 1, 1)

        if :counters.get(reads, 1) == 1 do
          {at_seq(0), @sync_tokens_digest}
        else
          send(test_pid, {:reading_edge_again, self()})

          receive do
            :go -> nil
          end
        end
      end
    end

    # What the chunks an encoding session sends carry, up to the marker saying the client holds
    # everything, the deltas frames' apart from the markers', each chunk answered as written.
    defp told_chunks(deltas \\ [], markers \\ []) do
      receive do
        {:sync_frame, session, chunk} ->
          send(session, :sync_written)

          ["event: " <> event, _id, "data: " <> json | _rest] = String.split(chunk, "\n")

          case {event, Jason.decode!(json)} do
            {"sync_deltas", data} -> told_chunks([data | deltas], markers)
            {"sync_session", _data} -> told_chunks(deltas, markers)
            {"synced", %{"scope" => "all"} = data} -> {deltas, [data | markers]}
            {"synced", data} -> told_chunks(deltas, [data | markers])
          end
      after
        1_000 -> flunk("the session never said the client holds everything")
      end
    end

    test "joins the node's sessions once there is an edge" do
      page_types(%{})

      {:ok, edges} = Agent.start_link(fn -> [nil, nil, {at_seq(0), @sync_tokens_digest}] end)

      read_edge = fn ->
        Agent.get_and_update(edges, fn
          [edge] -> {edge, [edge]}
          [edge | later] -> {edge, later}
        end)
      end

      session = start_session!(read_edge: read_edge)

      assert_receive {:sync_synced, :all, _cursor, _final_seq}, 1_000
      assert Sessions.list() == [{session, nil, nil}]
    end

    test "stamps the places it hands over with the digest of the sync tokens the edge is under" do
      page_types(%{})

      sync_tokens_digest = "0123456789abcdef0123456789abcdef"
      edge = at_seq(0)

      start_session!(
        read_edge: fn -> {edge, sync_tokens_digest} end,
        read_sync_tokens_digest: fn -> sync_tokens_digest end
      )

      assert_receive {:sync_synced, :all, cursor, _final_seq}, 1_000
      assert cursor == Cursor.encode(edge, sync_tokens_digest, @policy_digest, @types_digest, 0)
    end

    test "names the digest of the sync tokens the edge is under on every frame a first arrival is sent" do
      page_types(%{})
      create("first")

      sync_tokens_digest = "0123456789abcdef0123456789abcdef"

      start_session!(
        outbox: [],
        read_edge: fn -> {at_seq(0), sync_tokens_digest} end,
        read_sync_tokens_digest: fn -> sync_tokens_digest end
      )

      assert {deltas, markers} = told_chunks()
      assert deltas != []
      assert Enum.any?(markers, &(&1["scope"] == "types"))

      for data <- deltas ++ markers, do: assert(data["sync_tokens_digest"] == sync_tokens_digest)
    end

    test "names the digest of the sync tokens the edge is under on every frame a returning client is sent" do
      renamed = create("renamed")
      sync_tokens_digest = "0123456789abcdef0123456789abcdef"
      gap = [logged(:update, Module2, renamed.id, %{"c" => "renamed"}, 301)]

      start_session!(
        gap: gap,
        outbox: [],
        read_edge: fn -> {at_seq(301), sync_tokens_digest} end,
        read_sync_tokens_digest: fn -> sync_tokens_digest end
      )

      assert {deltas, markers} = told_chunks()
      assert deltas != []

      for data <- deltas ++ markers, do: assert(data["sync_tokens_digest"] == sync_tokens_digest)
    end

    test "asks for the edge less often the longer there is none" do
      test_pid = self()

      start_session!(
        read_edge: fn ->
          send(test_pid, {:asked, System.monotonic_time(:millisecond)})
          nil
        end
      )

      # However late the session runs, three asks come, and the waits between them only grow: the
      # first is 10 ms and each one after doubles it, and a timer never fires early.
      times =
        for _ask <- 1..3 do
          assert_receive {:asked, at}, 1_000
          at
        end

      [first_gap, second_gap] =
        times
        |> Enum.chunk_every(2, 1, :discard)
        |> Enum.map(fn [a, b] -> b - a end)

      assert first_gap >= 10
      assert second_gap >= 20

      refute_received {:sync_synced, _types, _cursor, _final_seq}
    end

    test "stops a first arrival that finds the edge gone once it has joined" do
      page_types(%{})

      start_session!(read_edge: edge_gone_once_joined())

      assert_receive {:reading_edge_again, session}, 1_000
      ref = Process.monitor(session)
      send(session, :go)

      assert_receive {:DOWN, ^ref, :process, ^session, {:shutdown, :edge_gone}}, 1_000
      refute_received {:sync_synced, _types, _cursor, _final_seq}
    end

    test "stops a returning client that finds the edge gone once it has joined" do
      start_session!(gap: [], read_edge: edge_gone_once_joined())

      assert_receive {:reading_edge_again, session}, 1_000
      ref = Process.monitor(session)
      send(session, :go)

      assert_receive {:DOWN, ^ref, :process, ^session, {:shutdown, :edge_gone}}, 1_000
      refute_received {:sync_synced, _types, _cursor, _final_seq}
    end
  end

  describe "start_link/1 - a log replaced before the node finds it" do
    # A session over a database whose digest of the sync tokens is another than the one the node's
    # edge is under, unless told what it is. It traps exits (see `start_session!/1`) and stops only
    # once its queue is read, so what it sent arrives ahead of the test hearing it stop.
    defp assert_cut(opts) do
      test_pid = self()

      session =
        opts
        |> Keyword.put_new(:read_sync_tokens_digest, fn -> @other_sync_tokens_digest end)
        |> Keyword.put(:wake_dispatcher, hold_until_watched(test_pid))
        |> start_session!()

      assert_receive :woken, 1_000

      ref = Process.monitor(session)
      send(session, :watched)

      assert_receive {:DOWN, ^ref, :process, ^session, {:shutdown, :log_changed}}, 1_000
      refute_received :woken

      session
    end

    defp hold_until_watched(test_pid) do
      fn ->
        send(test_pid, :woken)

        receive do
          :watched -> :ok
        end
      end
    end

    defp refute_told do
      refute_received {:sync_deltas, _cursor, _deltas, _applied_seq, _final_seq}
      refute_received {:sync_synced, _scope, _cursor, _final_seq}
    end

    # The database's digest at each read of it in turn, the last one staying.
    defp sync_tokens_digests(digests) do
      held = start_supervised!({Agent, fn -> digests end}, id: make_ref())

      fn ->
        Agent.get_and_update(held, fn
          [digest] -> {digest, [digest]}
          [digest | later] -> {digest, later}
        end)
      end
    end

    test "sends a first arrival nothing, and has the node look" do
      page_types(%{})
      create("first")

      assert_cut([])

      refute_told()
    end

    test "stops with a shutdown reason, logging no error" do
      page_types(%{})
      test_pid = self()

      read_sync_tokens_digest = fn ->
        send(test_pid, {:reading, self()})

        receive do
          :read -> @other_sync_tokens_digest
        end
      end

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          session = start_session!(read_sync_tokens_digest: read_sync_tokens_digest)
          ref = Process.monitor(session)

          assert_receive {:reading, reader}, 1_000
          send(reader, :read)

          assert_receive {:DOWN, ^ref, :process, ^session, {:shutdown, :log_changed}}, 1_000
        end)

      refute log =~ "terminating"
    end

    test "sends nothing of a type read once the log is replaced, after one read before it" do
      page_types(%{@page => [Module2], @other_page => [PolicyModule1]})
      create("first")

      readable =
        [public: true]
        |> PolicyModule1.new()
        |> DB.create!()

      assert_cut(
        read_sync_tokens_digest:
          sync_tokens_digests([@sync_tokens_digest, @other_sync_tokens_digest])
      )

      assert_received {:sync_synced, {:types, [Module2], _applied_seq}, nil, _final_seq}

      refute_received {:sync_synced, _scope, _cursor, _final_seq}

      for deltas <- drain_deltas(), delta <- deltas, do: assert(delta.id != readable.id)
    end

    # A frame's verdicts are read as it's built, after the rows.
    test "sends no frame with verdicts built once the log is replaced" do
      verdict_rows(%{})

      %{public: true}
      |> PolicyProject.new()
      |> DB.create!()

      page_types(%{@page => [PolicyProject]})
      put_sync_limits(rows_per_frame: 1)

      assert_cut(
        read_sync_tokens_digest:
          sync_tokens_digests([@sync_tokens_digest, @other_sync_tokens_digest])
      )

      assert [[%{data: %{"$verdicts": _verdicts}}]] = drain_deltas()
      refute_received {:sync_synced, _scope, _cursor, _final_seq}
    end

    test "reads the database's id once for a type of several frames with no verdicts" do
      :persistent_term.put(QueryCacheStub.persistent_term_key(), %{
        permission_checking?: true,
        synced_types: [Module2]
      })

      page_types(%{})
      put_sync_limits(rows_per_frame: 1)
      test_pid = self()

      create("first")
      create("second")

      start_session!(
        read_sync_tokens_digest: fn ->
          send(test_pid, {:read, :sync_tokens_digest})

          @sync_tokens_digest
        end
      )

      assert [_first, _second] = await_fill()
      assert drain_reads() == [:sync_tokens_digest]
    end

    test "reads the database's id after a type's rows" do
      page_types(%{})
      test_pid = self()

      start_session!(
        read_fill: fn _entity_type, _actor_user_id, _replica_id, _synced_types ->
          send(test_pid, {:read, :rows})

          {[], nil}
        end,
        read_sync_tokens_digest: fn ->
          send(test_pid, {:read, :sync_tokens_digest})

          @sync_tokens_digest
        end
      )

      assert_receive {:sync_synced, :all, _cursor, _final_seq}, 1_000

      reads = drain_reads()

      assert Enum.chunk_every(reads, 2) ==
               List.duplicate([:rows, :sync_tokens_digest], length(QueryCache.synced_types()))
    end

    test "reads the database's id after the rows of a type that has some" do
      page_types(%{})
      create("first")
      test_pid = self()

      :persistent_term.put(QueryCacheStub.persistent_term_key(), %{
        permission_checking?: false,
        synced_types: [Module2]
      })

      start_session!(
        read_fill: fn entity_type, actor_user_id, replica_id, synced_types ->
          send(test_pid, {:read, :rows})

          read_fill_in_sandbox(entity_type, actor_user_id, replica_id, synced_types)
        end,
        read_sync_tokens_digest: fn ->
          send(test_pid, {:read, :sync_tokens_digest})

          @sync_tokens_digest
        end
      )

      assert_receive {:sync_synced, :all, _cursor, _final_seq}, 1_000
      assert drain_reads() == [:rows, :sync_tokens_digest]
    end

    test "sends a first arrival of no types nothing" do
      page_types(%{})

      assert_cut(synced_types: [])

      refute_told()
    end

    test "sends a returning client none of the gap's rows" do
      renamed = create("renamed")

      assert_cut(gap: [logged(:update, Module2, renamed.id, %{"c" => "renamed"}, 301)])

      refute_told()
    end

    test "sends a returning client with nothing to catch up on nothing" do
      assert_cut(edge: 301, gap: [])

      refute_told()
    end

    test "sends none of a chunk read once the log is replaced" do
      put_sync_limits(rows_per_frame: 1)

      first = create("first")
      second = create("second")

      # The gap's check, then one with each chunk's read.
      assert_cut(
        gap: [
          logged(:update, Module2, first.id, %{"c" => "first"}, 301),
          logged(:update, Module2, second.id, %{"c" => "second"}, 302)
        ],
        read_sync_tokens_digest:
          sync_tokens_digests([
            @sync_tokens_digest,
            @sync_tokens_digest,
            @other_sync_tokens_digest
          ])
      )

      ids = for deltas <- drain_deltas(), %{op: :put_entity, id: id} <- deltas, do: id

      assert ids == [first.id]
      refute_received {:sync_synced, _scope, _cursor, _final_seq}
    end

    # A hot standby refuses the read, and a restore has the table gone for a while.
    test "sends nothing when the digest of the sync tokens can't be read" do
      page_types(%{})
      create("first")

      assert_cut(read_sync_tokens_digest: fn -> raise %Postgrex.Error{message: "no digest"} end)

      refute_told()
    end

    test "sends nothing when there's no digest of the sync tokens" do
      page_types(%{})
      create("first")

      assert_cut(read_sync_tokens_digest: fn -> nil end)

      refute_told()
    end

    test "sends none of a type read again for a grant" do
      page_types(%{})

      user =
        %{email: "regranted@example.com"}
        |> Module14.new()
        |> DB.create!()

      DB.create!(PolicyModule1.new())

      test_pid = self()
      sync_tokens_digest = start_supervised!({Agent, fn -> @sync_tokens_digest end})

      session =
        start_session!(
          actor_user_id: user.id,
          read_sync_tokens_digest: fn -> Agent.get(sync_tokens_digest, & &1) end,
          wake_dispatcher: fn -> send(test_pid, :woken) end
        )

      assert_receive {:sync_synced, :all, _cursor, _final_seq}, 1_000
      flush_messages()

      Auth.grant_role(user, :viewer, PolicyModule1)

      grant = %{
        "entity_id" => nil,
        "entity_type" => "Hologram.Test.Fixtures.Policy.Module1",
        "id" => Entity.generate_id(),
        "role" => "viewer",
        "user_id" => user.id
      }

      effects = [logged(:create, RoleGrant, grant["id"], grant, 301)]
      synced_types = QueryCache.synced_types()
      part = Live.part_now(effects, user.id, Edges.index(), synced_types, at_seq(301), 301)

      assert PolicyModule1 in part.whole_types

      Agent.update(sync_tokens_digest, fn _sync_tokens_digest -> @other_sync_tokens_digest end)
      ref = Process.monitor(session)
      send(session, {:live, part})

      assert_receive {:DOWN, ^ref, :process, ^session, {:shutdown, :log_changed}}, 1_000
      assert_received :woken
      refute_received :woken

      refute_told()
    end

    test "sends none of a type read again for a grant given while away" do
      page_types(%{})

      user =
        %{email: "regranted@example.com"}
        |> Module14.new()
        |> DB.create!()

      DB.create!(PolicyModule1.new())
      Auth.grant_role(user, :viewer, PolicyModule1)

      grant = type_grant(user)
      sync_tokens_digest = start_supervised!({Agent, fn -> @sync_tokens_digest end})

      # The held ids of each type are read before the chunk, and the type's rows after its check.
      assert_cut(
        actor_user_id: user.id,
        gap: [logged(:create, RoleGrant, grant["id"], grant, 301)],
        read_fill: fn entity_type, actor_user_id, replica_id, synced_types ->
          Agent.update(sync_tokens_digest, fn _sync_tokens_digest -> @other_sync_tokens_digest end)

          read_fill_in_sandbox(entity_type, actor_user_id, replica_id, synced_types)
        end,
        read_sync_tokens_digest: fn -> Agent.get(sync_tokens_digest, & &1) end
      )

      refute_told()
    end

    # The list of grants to keep is read apart from the part it goes with.
    test "sends no list of the grants to keep read once the log is replaced" do
      :persistent_term.put(QueryCacheStub.persistent_term_key(), %{
        permission_checking?: false,
        synced_types: [Module2, PolicyModule1, PolicyModule5, RoleGrant]
      })

      [user, other] =
        for name <- ["listed", "unlisted"] do
          %{email: "#{name}@example.com"}
          |> Module14.new()
          |> DB.create!()
        end

      Auth.grant_role(other, :viewer, PolicyModule1)

      [hidden_grant] = DB.read(RoleGrant)

      data = %{
        "entity_id" => nil,
        "entity_type" => "Hologram.Test.Fixtures.Policy.Module1",
        "id" => hidden_grant.id,
        "role" => "viewer",
        "user_id" => other.id
      }

      sync_tokens_digest = start_supervised!({Agent, fn -> @sync_tokens_digest end})
      reads = :counters.new(1, [])

      # Read with the held ids first, then for the list.
      read_ids = fn entity_type, _actor_user_id ->
        if entity_type == RoleGrant do
          :counters.add(reads, 1, 1)

          if :counters.get(reads, 1) == 2,
            do:
              Agent.update(sync_tokens_digest, fn _sync_tokens_digest ->
                @other_sync_tokens_digest
              end)
        end

        PackedIds.pack([])
      end

      assert_cut(
        actor_user_id: user.id,
        gap: [logged(:create, RoleGrant, hidden_grant.id, data, 301)],
        read_ids: read_ids,
        read_sync_tokens_digest: fn -> Agent.get(sync_tokens_digest, & &1) end
      )

      assert :counters.get(reads, 1) == 2
      refute_told()
    end

    test "wakes the node's dispatcher unless given another way" do
      page_types(%{})
      Process.register(self(), Dispatcher)

      start_session!(read_sync_tokens_digest: fn -> @other_sync_tokens_digest end)

      assert_receive :wake, 1_000
    end

    # The session is started here, as it takes the instance of the process that starts it.
    test "wakes the dispatcher of its instance unless given another way" do
      page_types(%{})
      start_supervised!(Store)
      dispatcher = Instance.new("my_db").dispatcher
      {:via, Registry, {registry, key}} = dispatcher
      {:ok, _owner} = Registry.register(registry, key, nil)
      Instance.put_current(%{Instance.default() | dispatcher: dispatcher})
      Process.flag(:trap_exit, true)

      {:ok, session} =
        Session.start_link(
          client: self(),
          outbox: [raw: true],
          page: @page,
          policy_digest: @policy_digest,
          read_applied_seq: fn _replica_id -> 0 end,
          read_edge: fn -> {at_seq(0), @sync_tokens_digest} end,
          read_fill: fn _entity_type, _actor_user_id, _replica_id, _synced_types -> {[], nil} end,
          read_final: fn -> 0 end,
          read_log_head: fn -> {@other_sync_tokens_digest, 0} end,
          rebuild_seq: 0,
          types_digest: @types_digest
        )

      assert_receive {:EXIT, ^session, {:shutdown, :log_changed}}, 1_000
      assert_received :wake
    end

    test "stops with no dispatcher to wake" do
      page_types(%{})

      test_pid = self()

      read_sync_tokens_digest = fn ->
        hold_until_watched(test_pid).()

        @other_sync_tokens_digest
      end

      session = start_session!(read_sync_tokens_digest: read_sync_tokens_digest)
      ref = Process.monitor(session)
      send(session, :watched)

      assert_receive {:DOWN, ^ref, :process, ^session, {:shutdown, :log_changed}}, 1_000
      refute_told()
    end

    defp drain_deltas do
      receive do
        {:sync_deltas, _cursor, deltas, _applied_seq, _final_seq} -> [deltas | drain_deltas()]
      after
        0 -> []
      end
    end

    defp drain_reads do
      receive do
        {:read, what} -> [what | drain_reads()]
      after
        0 -> []
      end
    end
  end

  describe "start_link/1 - a final limit unchecked" do
    defp assert_unchecked_cut(opts) do
      opts
      |> Keyword.put(:final_checked, fn -> false end)
      |> Keyword.put(:read_sync_tokens_digest, fn -> @sync_tokens_digest end)
      |> assert_cut()
    end

    test "sends a first arrival nothing, and has the node look" do
      page_types(%{})
      create("first")

      assert_unchecked_cut([])

      refute_told()
    end

    test "sends a returning client none of the gap's rows" do
      page_types(%{})
      renamed = create("renamed")

      assert_unchecked_cut(gap: [logged(:update, Module2, renamed.id, %{"c" => "renamed"}, 301)])

      refute_told()
    end

    test "asks whether the limit is checked after reading the digest" do
      page_types(%{})
      test_pid = self()

      start_session!(
        final_checked: fn ->
          send(test_pid, :final_checked)
          true
        end,
        read_sync_tokens_digest: fn ->
          send(test_pid, :sync_tokens_digest)
          @sync_tokens_digest
        end
      )

      assert_receive {:sync_synced, :all, _cursor, _final_seq}, 1_000
      assert [:sync_tokens_digest, :final_checked] == [next_read(), next_read()]
    end

    # The session is started here, as it takes the instance of the process that starts it, outside
    # the test's sandbox. The cell is put back whole, so the run it names and the count it was
    # vouched at stay too.
    test "asks the node's check unless given another way" do
      page_types(%{})
      published_before = :persistent_term.get({FinalSeq, :published}, nil)

      on_exit(fn ->
        if published_before do
          :persistent_term.put({FinalSeq, :published}, published_before)
        else
          :persistent_term.erase({FinalSeq, :published})
        end
      end)

      # A limit published under a run no round has vouched for.
      FinalSeq.publish(7, @sync_tokens_digest, "another run")

      start_supervised!(Store)
      dispatcher = Instance.new("my_db").dispatcher
      {:via, Registry, {registry, key}} = dispatcher
      {:ok, _owner} = Registry.register(registry, key, nil)
      Instance.put_current(%{Instance.default() | dispatcher: dispatcher})
      Process.flag(:trap_exit, true)

      {:ok, session} =
        Session.start_link(
          client: self(),
          outbox: [raw: true],
          page: @page,
          policy_digest: @policy_digest,
          read_applied_seq: fn _replica_id -> 0 end,
          read_edge: fn -> {at_seq(0), @sync_tokens_digest} end,
          read_fill: fn _entity_type, _actor_user_id, _replica_id, _synced_types -> {[], nil} end,
          read_final: fn -> 0 end,
          read_log_head: fn -> {@sync_tokens_digest, 0} end,
          rebuild_seq: 0,
          types_digest: @types_digest
        )

      assert_receive {:EXIT, ^session, {:shutdown, :log_changed}}, 1_000
      assert_received :wake
    end

    test "sends nothing of a later read once the limit is doubted" do
      page_types(%{})

      user =
        %{email: "doubted@example.com"}
        |> Module14.new()
        |> DB.create!()

      DB.create!(PolicyModule1.new())

      test_pid = self()
      final_checked = start_supervised!({Agent, fn -> true end})

      session =
        start_session!(
          actor_user_id: user.id,
          final_checked: fn -> Agent.get(final_checked, & &1) end,
          wake_dispatcher: fn -> send(test_pid, :woken) end
        )

      assert_receive {:sync_synced, :all, _cursor, _final_seq}, 1_000
      flush_messages()

      Auth.grant_role(user, :viewer, PolicyModule1)

      grant = %{
        "entity_id" => nil,
        "entity_type" => "Hologram.Test.Fixtures.Policy.Module1",
        "id" => Entity.generate_id(),
        "role" => "viewer",
        "user_id" => user.id
      }

      effects = [logged(:create, RoleGrant, grant["id"], grant, 301)]
      synced_types = QueryCache.synced_types()
      part = Live.part_now(effects, user.id, Edges.index(), synced_types, at_seq(301), 301)

      Agent.update(final_checked, fn _checked -> false end)
      ref = Process.monitor(session)
      send(session, {:live, part})

      assert_receive {:DOWN, ^ref, :process, ^session, {:shutdown, :log_changed}}, 1_000
      assert_received :woken
      refute_received :woken

      refute_told()
    end

    defp next_read do
      receive do
        read when read in [:sync_tokens_digest, :final_checked] -> read
      after
        0 -> nil
      end
    end
  end

  describe "start_link/1 - a fill too big for one frame" do
    # The fill hands over every row of a type the client may see, so one frame per type is a frame
    # as big as the type's data. Splitting it bounds what a frame costs by the batch rather than by
    # how much the app stores.
    test "splits a type's rows across frames" do
      Enum.each(1..3, &create("row #{&1}"))
      page_types(%{@page => [Module2]})

      put_sync_limits(rows_per_frame: 2)

      start_session!([])

      assert_receive {:sync_deltas, nil, first, _applied_seq, _final_seq}
      assert length(first) == 2

      assert_receive {:sync_deltas, nil, second, _applied_seq, _final_seq}
      assert length(second) == 1

      assert_receive {:sync_synced, :all, _cursor, _final_seq}
    end
  end

  describe "start_link/1 - a stream under the heap cap" do
    # The stream's process runs under a heap cap meant for broadcasts piling up behind a slow
    # consumer, and a frame takes many times its own size on the heap while it is encoded. One
    # frame of rows carrying big sets passes the cap on its own if the stream encodes it, so it
    # reaches the stream encoded.
    test "fills a stream running under the heap cap" do
      # The stream looks its entry up there before it writes a frame.
      wait_for_process_cleanup(SubscriptionRegistry)
      start_supervised!(SubscriptionRegistry)

      :persistent_term.put(QueryCacheStub.persistent_term_key(), %{
        permission_checking?: true,
        synced_types: [Module3]
      })

      page_types(%{})

      targets = Enum.map(1..100, fn _index -> Module2.new() end)

      rows =
        Enum.map(1..500, fn _index -> %{Module3.new(c_id: Entity.generate_id()) | a: targets} end)

      test_pid = self()

      {stream, ref} =
        spawn_monitor(fn ->
          :ok = SSE.configure_backpressure_safety_net()

          conn =
            :get
            |> Plug.Test.conn("/")
            |> SSE.prepare()

          receive do
            {:session, session} -> pump_until_filled(conn, session, test_pid)
          end
        end)

      # Started the way a stream starts it, with an outbox that encodes, and room for one chunk, so
      # every chunk after the first waits for the pump to say it wrote the one before.
      session =
        start_supervised!(
          {Session,
           client: stream,
           final_checked: fn -> true end,
           outbox: [max_unwritten: 1],
           page: @page,
           policy_digest: @policy_digest,
           read_edge: fn -> {at_seq(0), @sync_tokens_digest} end,
           read_fill: fn Module3, _actor_user_id, _replica_id, _synced_types -> {rows, nil} end,
           read_log_head: fn -> {@sync_tokens_digest, 0} end,
           rebuild_seq: 0,
           types_digest: @types_digest}
        )

      send(stream, {:session, session})

      receive do
        :filled -> :ok
        {:DOWN, ^ref, :process, ^stream, reason} -> flunk("the stream ended: #{inspect(reason)}")
      after
        5_000 ->
          Process.exit(stream, :kill)
          flunk("the stream was never filled")
      end
    end
  end

  describe "start_link/1 - a client that falls behind" do
    # The session's first frame and the fill's chunks go out only once all but a few of those before
    # them are written - here all but one, with every type sending its marker alone. A type is read
    # before its chunks wait.
    defp start_paced_session!(outbox_opts) do
      page_types(%{})
      test_pid = self()

      read_fill = fn entity_type, _actor_user_id, _replica_id, _synced_types ->
        send(test_pid, {:read, entity_type})

        # The first read waits for the test's monitor: a session that gives up at once could
        # otherwise be gone before it is watched.
        if entity_type == Module2 do
          receive do
            :release_read -> :ok
          end
        end

        {[], nil}
      end

      session = start_session!(outbox: outbox_opts, read_fill: read_fill)
      ref = Process.monitor(session)
      send(session, :release_read)

      {session, ref}
    end

    test "cuts a client that takes nothing for as long as the session waits" do
      {session, ref} = start_paced_session!(max_unwritten: 2, stall_ms: 0)

      assert_receive {:DOWN, ^ref, :process, ^session, {:shutdown, :client_stalled}}

      assert_received {:read, Module2}
      assert_received {:read, PolicyModule1}
      refute_received {:read, PolicyModule5}
    end

    test "logs no error when it cuts a client that takes nothing" do
      log =
        ExUnit.CaptureLog.capture_log(fn ->
          {session, ref} = start_paced_session!(max_unwritten: 1, stall_ms: 0)

          assert_receive {:DOWN, ^ref, :process, ^session, _reason}
        end)

      refute log =~ "terminating"
    end

    test "stops with nothing to report when the stream asks while it waits" do
      {session, ref} = start_paced_session!(max_unwritten: 2, stall_ms: 5_000)

      # The second type's marker is the one waiting for room.
      assert_receive {:read, PolicyModule1}
      send(session, :sync_stop)

      assert_receive {:DOWN, ^ref, :process, ^session, :normal}
      refute_received {:read, PolicyModule5}
    end

    test "stops with nothing to report when the stream asks while it is idle" do
      {session, ref} = start_paced_session!(raw: true)
      assert_receive {:sync_synced, :all, _cursor, _final_seq}

      send(session, :sync_stop)

      assert_receive {:DOWN, ^ref, :process, ^session, :normal}
    end

    # Over HTTP/2 the stream's process ends with a normal exit, which takes nothing linked to it
    # down.
    test "stops with nothing to report when its client goes" do
      page_types(%{})
      client = spawn(fn -> receive(do: (:go -> :ok)) end)
      read_fill = fn _entity_type, _actor_user_id, _replica_id, _synced_types -> {[], nil} end

      session = start_session!(client: client, read_fill: read_fill)
      ref = monitor_delivered(session)

      send(client, :go)

      assert_receive {:DOWN, ^ref, :process, ^session, :normal}
    end

    test "takes an answer that arrives while it is idle" do
      {session, ref} = start_paced_session!([])

      # The first frame, a marker for each of the three types, then the one saying the client holds
      # everything, one chunk more than go out unanswered.
      for _chunk <- 1..4, do: assert_receive({:sync_frame, ^session, _chunk_data})

      send(session, :sync_written)

      assert_receive {:sync_frame, ^session, _chunk_data}
      assert %{outbox: %{unwritten: 4}} = :sys.get_state(session)

      send(session, :sync_written)

      assert %{outbox: %{unwritten: 3}} = :sys.get_state(session)
      refute_received {:DOWN, ^ref, :process, ^session, _reason}
    end
  end

  describe "start_link/1 - completeness" do
    test "says each synced type is complete, the page's types first, then everything" do
      page_types(%{@page => [PolicyModule1], @other_page => [Module2]})

      start_session!([])

      assert synced_scopes() == [
               {:types, [PolicyModule1], nil},
               {:types, [Module2], nil},
               {:types, [PolicyModule5], nil},
               :all
             ]
    end

    # The page types are reloaded beside the synced ones, and a session can start between the two:
    # a page type sync no longer sends is read no more than any other.
    test "leaves out a page type sync doesn't send" do
      page_types(%{@page => [Module28, PolicyModule1]})

      start_session!([])

      assert synced_scopes() == [
               {:types, [PolicyModule1], nil},
               {:types, [Module2], nil},
               {:types, [PolicyModule5], nil},
               :all
             ]
    end

    # Only the queries reading a lazy type send its rows, so none is filled, even the page's own.
    test "fills no lazy type and never says one is complete" do
      page_types(%{@page => [LazyModule, PolicyModule1]})

      lazy =
        %{name: "lazy"}
        |> LazyModule.new()
        |> DB.create!()

      test_pid = self()

      read_fill = fn entity_type, actor_user_id, replica_id, synced_types ->
        send(test_pid, {:read, entity_type})

        read_fill_in_sandbox(entity_type, actor_user_id, replica_id, synced_types)
      end

      start_session!(
        read_fill: read_fill,
        synced_types: [LazyModule, Module2, PolicyModule1, PolicyModule5]
      )

      assert synced_scopes() == [
               {:types, [PolicyModule1], nil},
               {:types, [Module2], nil},
               {:types, [PolicyModule5], nil},
               :all
             ]

      assert_received {:read, PolicyModule1}
      refute_received {:read, LazyModule}

      refute lazy.id in Enum.map(flush_deltas(), & &1.id)
    end

    test "fills every synced type for a build with no page types" do
      page_types(%{})

      start_session!([])

      assert_receive {:sync_synced, {:types, [Module2], nil}, nil, _final_seq}
      assert_receive {:sync_synced, {:types, [PolicyModule1], nil}, nil, _final_seq}
      assert_receive {:sync_synced, {:types, [PolicyModule5], nil}, nil, _final_seq}
      assert_receive {:sync_synced, :all, _cursor, _final_seq}
    end

    # Each type is read at its own moment, so each marker speaks for its own read. A type with no
    # rows has no frame to carry the number, and its marker is the only thing that can.
    test "names on each type's marker the number read with that type's rows" do
      page_types(%{@page => [PolicyModule1], @other_page => [Module2]})

      read_fill = fn
        PolicyModule1, _actor_user_id, _replica_id, _synced_types -> {[], 4}
        Module2, _actor_user_id, _replica_id, _synced_types -> {[], 6}
        PolicyModule5, _actor_user_id, _replica_id, _synced_types -> {[], 9}
      end

      start_session!(read_fill: read_fill, replica_id: @replica_id)

      assert synced_scopes() == [
               {:types, [PolicyModule1], 4},
               {:types, [Module2], 6},
               {:types, [PolicyModule5], 9},
               :all
             ]
    end

    # Every batch the session's own number counts committed before the read, so a marker can say
    # they are in the type's rows even when the read found no higher one.
    test "never names a number below the one the session was given on a type's marker" do
      page_types(%{@page => [Module2]})

      read_fill = fn _entity_type, _actor_user_id, _replica_id, _synced_types -> {[], 5} end

      start_session!(applied_seq: 7, read_fill: read_fill, replica_id: @replica_id)

      assert_receive {:sync_synced, {:types, [Module2], 7}, nil, _final_seq}
    end

    test "names no number on a type's marker for a replica with no confirmed batch" do
      page_types(%{@page => [Module2]})

      start_session!(replica_id: @replica_id)

      assert_receive {:sync_synced, {:types, [Module2], nil}, nil, _final_seq}
    end

    # The marker is what a filled client resumes from: a deltas frame carries no place until the
    # pot is whole, and a client that is filled and then left alone receives no further frame at
    # all - so without this it would hold everything it was sent and have nowhere to come back to.
    test "hands over the place the client may come back from" do
      page_types(%{@page => [Module2]})

      start_session!(edge: 200)

      assert_receive {:sync_synced, :all, cursor, _final_seq}
      assert cursor == cursor_at(200)
    end

    test "names the rebuild it was started with in a first arrival's place" do
      page_types(%{@page => [Module2]})

      start_session!(edge: 200, rebuild_seq: 4)

      assert_receive {:sync_synced, :all, cursor, _final_seq}
      assert cursor == cursor_at(200, 4)
    end

    # The claim a place makes is "everything up to here is applied", which a client holding some
    # types of several cannot honour.
    test "names no place on the types markers of a first arrival" do
      page_types(%{@page => [Module2]})

      start_session!(edge: 200)

      assert_receive {:sync_synced, {:types, [Module2], _applied_seq}, cursor, _final_seq}
      assert cursor == nil
    end

    # A client that came back kept what it had and is told only what moved, so nothing is filled
    # and nothing is complete type by type - it is told it holds everything, with a place.
    test "tells a client that came back it holds everything, with a place" do
      page_types(%{@page => [Module2], @other_page => [PolicyModule1]})

      start_session!(edge: 200, gap: [])

      assert_receive {:sync_synced, :all, cursor, _final_seq}
      assert cursor == cursor_at(200)
      refute_received {:sync_synced, {:types, _types, _applied_seq}, _cursor, _final_seq}
    end
  end

  describe "start_link/1 - first rows" do
    test "sends the rows of a synced type" do
      task = create("first")
      page_types(%{@page => [Module2]})

      start_session!([])

      assert_receive {:sync_deltas, _cursor, deltas, _applied_seq, _final_seq}

      assert deltas == [
               %{
                 data:
                   Module2
                   |> EntityOperations.get(task.id)
                   |> WireData.row(),
                 id: task.id,
                 op: :put_entity,
                 type: "Hologram.Test.Fixtures.Entity.Module2"
               }
             ]
    end

    test "sends nothing for a type holding no rows" do
      page_types(%{@page => [Module2]})

      start_session!([])

      assert_receive {:sync_synced, :all, _cursor, _final_seq}
      refute_receive {:sync_deltas, _cursor, _deltas, _applied_seq, _final_seq}, 100
    end

    test "fills a synced type no page reads" do
      row =
        %{public: true}
        |> PolicyModule1.new()
        |> DB.create!()

      page_types(%{@page => [Module2]})

      start_session!([])

      assert Enum.any?(await_fill(), &(&1.id == row.id))
    end

    # The number is what lands the client's pending batches on these rows, so it is the one read
    # with them - a batch confirmed since the session began is in them.
    test "carries the number read with the rows" do
      create("first")

      Connection.transaction(fn ->
        Record.claim!(
          @replica_id,
          5,
          Entity.generate_id(),
          nil,
          "0123456789abcdef0123456789abcdef"
        )

        Record.complete!(@replica_id, 5, %{"overridden_values" => %{}, "status" => "confirmed"})
      end)

      page_types(%{@page => [Module2]})

      start_session!(applied_seq: 3, replica_id: @replica_id)

      assert_receive {:sync_deltas, nil, _deltas, 5, _final_seq}
    end

    # The stream couldn't read the number, so the session reads it before the fill.
    test "reads the number the session wasn't given" do
      create("first")

      Connection.transaction(fn ->
        Record.claim!(
          @replica_id,
          5,
          Entity.generate_id(),
          nil,
          "0123456789abcdef0123456789abcdef"
        )

        Record.complete!(@replica_id, 5, %{"overridden_values" => %{}, "status" => "confirmed"})
      end)

      page_types(%{@page => [Module2]})

      start_session!(applied_seq: :unread, replica_id: @replica_id)

      assert_receive {:sync_deltas, nil, _deltas, 5, _final_seq}
      assert_receive {:sync_synced, {:types, [Module2], 5}, nil, _final_seq}
    end

    # Every batch the session's own number counts committed before the read, so its writes are in
    # the rows too.
    test "never names a number below the one the session was given" do
      create("first")

      Connection.transaction(fn ->
        Record.claim!(
          @replica_id,
          5,
          Entity.generate_id(),
          nil,
          "0123456789abcdef0123456789abcdef"
        )

        Record.complete!(@replica_id, 5, %{"overridden_values" => %{}, "status" => "confirmed"})
      end)

      page_types(%{@page => [Module2]})

      start_session!(applied_seq: 7, replica_id: @replica_id)

      assert_receive {:sync_deltas, nil, _deltas, 7, _final_seq}
    end

    test "sends only the rows this client may read" do
      user =
        %{email: "reader@example.com"}
        |> Module14.new()
        |> DB.create!()

      readable =
        %{public: true}
        |> PolicyModule1.new()
        |> DB.create!()

      DB.create!(PolicyModule1.new())

      page_types(%{@page => [PolicyModule1]})

      start_session!(actor_user_id: user.id)

      assert_receive {:sync_deltas, _cursor, deltas, _applied_seq, _final_seq}
      assert [%{data: data, op: :put_entity}] = deltas
      assert data.id == readable.id
    end

    test "sends an anonymous visitor the rows anyone may read, and no others" do
      readable =
        %{public: true}
        |> PolicyModule1.new()
        |> DB.create!()

      DB.create!(PolicyModule1.new())

      page_types(%{@page => [PolicyModule1]})

      start_session!([])

      assert_receive {:sync_deltas, _cursor, deltas, _applied_seq, _final_seq}
      assert [%{data: data, op: :put_entity}] = deltas
      assert data.id == readable.id
    end

    test "says it is done once every synced type has been sent" do
      task = create("first")

      readable =
        %{public: true}
        |> PolicyModule1.new()
        |> DB.create!()

      page_types(%{@page => [Module2, PolicyModule1]})

      start_session!([])

      # What came before the marker, so a type sent after it is missing here.
      put_ids =
        await_fill()
        |> Enum.filter(&(&1.op == :put_entity))
        |> Enum.map(& &1.id)

      assert Enum.sort(put_ids) == Enum.sort([task.id, readable.id])
    end

    test "fills a client on a page reading no type" do
      task = create("first")
      page_types(%{@page => []})

      start_session!([])

      assert [%{id: id, op: :put_entity}] = await_fill()
      assert id == task.id
    end
  end

  describe "handle :live" do
    # A batch as the dispatcher reads it, routed to every session on the node the way the
    # dispatcher routes it: through the live router, which reads what the batch means for each.
    # Read, unless a test says otherwise, at the seq past every serial handed out - past the fill's
    # edge, so what the session holds is trusted. An effect read from the log keeps its own seq.
    defp route(effects, seq \\ nil) do
      seq = seq || Oplog.last_serial() + 1

      effects
      |> Enum.map(fn effect ->
        effect
        |> Map.put_new(:seq, seq)
        |> Map.put_new(:server_written_at, @logged_at)
        |> Map.put_new(:transaction_id, @logged_transaction_id)
      end)
      |> Live.route(at_seq(seq))
    end

    defp live_effect(op, type, entity_id, data, batch \\ ref(nil, nil)) do
      batch
      |> Map.merge(%{entity_id: entity_id, entity_type: type, op: op})
      |> put_effect_data(data)
    end

    # Waits, inside the session, until the test has routed the batch it is about to send.
    defp assert_receive_from_test do
      receive do
        :routed -> :ok
      after
        1_000 -> raise "the test never routed the batch"
      end
    end

    # The session reads the part only once it has handled what it was sent before it.
    defp await_live(session) do
      :sys.get_state(session)

      :ok
    end

    test "joins the node's sessions" do
      page_types(%{@page => [Module2]})

      session = start_session!([])
      await_fill()

      assert Sessions.list() == [{session, nil, nil}]
    end

    test "hands over a row created while the client watches, whole" do
      page_types(%{})

      start_session!([])
      await_fill()

      task = create("created")
      route([live_effect(:create, Module2, task.id, %{"a" => true, "c" => "created"})])

      assert_receive {:sync_deltas, _cursor, [%{data: data, id: id, op: :put_entity}], nil,
                      _final_seq}

      assert id == task.id
      assert data.c == "created"
    end

    # No page reads the type, which is what a type only an action reads looks like.
    test "patches a row the fill sent with what the batch wrote, as it stands" do
      task = create("before")
      page_types(%{})

      start_session!([])
      await_fill()

      DB.update!(Module2, task.id, c: "after")
      route([live_effect(:update, Module2, task.id, %{"c" => "whatever the log said"})])

      assert_receive {:sync_deltas, _cursor, [%{data: data, id: id, op: :patch_entity}], nil,
                      _final_seq}

      assert id == task.id
      assert data.c == "after"
    end

    test "tells the client to drop a row its user may no longer read" do
      gated =
        %{public: true}
        |> PolicyModule1.new()
        |> DB.create!()

      page_types(%{})

      start_session!([])
      await_fill()

      DB.update!(PolicyModule1, gated.id, public: false)
      route([live_effect(:update, PolicyModule1, gated.id, %{"public" => false})])

      assert_receive {:sync_deltas, _cursor, [%{id: id, op: :unsync_entity}], nil, _final_seq}
      assert id == gated.id
    end

    test "tells nothing of a row its user may not read" do
      page_types(%{})

      start_session!([])
      await_fill()

      hidden =
        %{public: false}
        |> PolicyModule1.new()
        |> DB.create!()

      route([live_effect(:create, PolicyModule1, hidden.id, %{"public" => false})])

      # The frame says only how far the numbers are final.
      assert_receive {:sync_deltas, _cursor, [], nil, _final_seq}
      refute_receive {:sync_deltas, _cursor, _deltas, _applied_seq, _final_seq}, 100
    end

    # The client files the row once the batch is confirmed, whatever its session was told.
    test "tells the client to drop a row its own batch created that its user may not read" do
      page_types(%{})

      start_session!(replica_id: @replica_id)
      await_fill()

      hidden =
        %{public: false}
        |> PolicyModule1.new()
        |> DB.create!()

      route([
        live_effect(
          :create,
          PolicyModule1,
          hidden.id,
          %{"public" => false},
          ref(@replica_id, 4)
        )
      ])

      assert_receive {:sync_deltas, _cursor, deltas, 4, _final_seq}
      assert deltas == [Frame.unsync_entity(hidden.id, PolicyModule1)]
    end

    test "tells nothing of a row a batch created that its user may not read when it serves no replica" do
      page_types(%{})

      start_session!([])
      await_fill()

      hidden =
        %{public: false}
        |> PolicyModule1.new()
        |> DB.create!()

      route([
        live_effect(
          :create,
          PolicyModule1,
          hidden.id,
          %{"public" => false},
          ref(@replica_id, 4)
        )
      ])

      # The frame says only how far the numbers are final.
      assert_receive {:sync_deltas, _cursor, [], nil, _final_seq}
      refute_receive {:sync_deltas, _cursor, _deltas, _applied_seq, _final_seq}, 100
    end

    test "tells nothing of a row another replica's batch created that its user may not read" do
      page_types(%{})

      start_session!(replica_id: @replica_id)
      await_fill()

      hidden =
        %{public: false}
        |> PolicyModule1.new()
        |> DB.create!()

      another_replica_id = "0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e10"

      route([
        live_effect(
          :create,
          PolicyModule1,
          hidden.id,
          %{"public" => false},
          ref(another_replica_id, 4)
        )
      ])

      # The frame says only how far the numbers are final.
      assert_receive {:sync_deltas, _cursor, [], nil, _final_seq}
      refute_receive {:sync_deltas, _cursor, _deltas, _applied_seq, _final_seq}, 100
    end

    test "passes over a batch the fill already holds" do
      task = create("before")
      page_types(%{})

      session = start_session!(edge: 200)
      await_fill()

      DB.update!(Module2, task.id, c: "after")
      route([live_effect(:update, Module2, task.id, %{"c" => "after"})], 199)
      await_live(session)

      refute_received {:sync_deltas, _cursor, _deltas, _applied_seq, _final_seq}
    end

    test "names the number of this replica's batches the batch holds" do
      task = create("before")
      page_types(%{})

      start_session!(replica_id: @replica_id)
      await_fill()

      DB.update!(Module2, task.id, c: "after")

      effect =
        live_effect(:update, Module2, task.id, %{"c" => "after"}, ref(@replica_id, 7))

      route([effect])

      assert_receive {:sync_deltas, _cursor, _deltas, 7, _final_seq}
    end

    test "claims the place the batch was read from, under the session's rules and types" do
      task = create("before")
      page_types(%{})

      start_session!(edge: 200)
      assert_receive {:sync_synced, :all, fill_cursor, _final_seq}
      assert fill_cursor == cursor_at(200)
      flush_messages()

      DB.update!(Module2, task.id, c: "after")
      route([live_effect(:update, Module2, task.id, %{"c" => "after"})], 300)

      assert_receive {:sync_deltas, cursor, _deltas, _applied_seq, _final_seq}
      assert cursor == cursor_at(300)
    end

    test "hands over every row of a type a grant given to its user opens up, and drops them when it is taken" do
      user =
        %{email: "viewer@example.com"}
        |> Module14.new()
        |> DB.create!()

      private =
        %{public: false}
        |> PolicyModule1.new()
        |> DB.create!()

      page_types(%{})

      start_session!(actor_user_id: user.id)
      await_fill()

      before = Oplog.read_type_after(RoleGrant, 0, %{})
      Auth.grant_role(user, :viewer, PolicyModule1)

      RoleGrant
      |> Oplog.read_type_after(0, %{})
      |> Enum.drop(length(before))
      |> Enum.map(&Map.merge(&1, ref(nil, nil)))
      |> route()

      assert_receive {:sync_deltas, _cursor, [%{id: id, op: :put_entity}], _applied_seq,
                      _final_seq}

      assert id == private.id

      granted = Oplog.read_type_after(RoleGrant, 0, %{})
      Auth.revoke_role(user, :viewer, PolicyModule1)

      RoleGrant
      |> Oplog.read_type_after(0, %{})
      |> Enum.drop(length(granted))
      |> Enum.map(&Map.merge(&1, ref(nil, nil)))
      |> route()

      assert_receive {:sync_deltas, _cursor, [%{id: ^id, op: :unsync_entity}], _applied_seq,
                      _final_seq}
    end

    test "drops a held row of a lazy type once a grant on all of it is taken" do
      user =
        %{email: "viewer@example.com"}
        |> Module14.new()
        |> DB.create!()

      held = DB.create!(LazyPolicy.new())

      Auth.grant_role(user, :viewer, LazyPolicy)
      page_types(%{})

      session = start_session!(actor_user_id: user.id, synced_types: [LazyPolicy])
      await_fill()
      hold(session, LazyPolicy, [held.id])

      Auth.revoke_role(user, :viewer, LazyPolicy)

      send(
        session,
        {:live, hand_built_part(synced_types: [LazyPolicy], whole_types: [LazyPolicy])}
      )

      assert_receive {:sync_deltas, _cursor, [%{id: id, op: :unsync_entity}], _applied_seq,
                      _final_seq}

      assert id == held.id
    end

    # Only the queries reading a lazy type send its rows, so the grant reads only the held ones.
    test "hands over no row of a lazy type a grant on all of it opens, and keeps the held ones" do
      test_pid = self()

      user =
        %{email: "viewer@example.com"}
        |> Module14.new()
        |> DB.create!()

      held = DB.create!(LazyPolicy.new())
      DB.create!(LazyPolicy.new())

      read_held_rows = fn entity_type, ids, actor_user_id, replica_id, synced_types ->
        send(test_pid, {:read_held_rows, entity_type, ids})

        Fill.read_held_rows_now(entity_type, ids, actor_user_id, replica_id, synced_types)
      end

      page_types(%{})

      session =
        start_session!(
          actor_user_id: user.id,
          read_held_rows: read_held_rows,
          synced_types: [LazyPolicy]
        )

      await_fill()
      hold(session, LazyPolicy, [held.id])

      Auth.grant_role(user, :viewer, LazyPolicy)

      send(
        session,
        {:live, hand_built_part(synced_types: [LazyPolicy], whole_types: [LazyPolicy])}
      )

      await_live(session)

      assert_received {:read_held_rows, LazyPolicy, [held_id]}
      assert held_id == held.id

      refute_received {:sync_deltas, _cursor, [_delta | _deltas], _applied_seq, _final_seq}
      assert Held.ids(:sys.get_state(session).pot.held, LazyPolicy) == [held.id]
    end

    # As a batch that moved too many rows of the type to list names it.
    test "drops a held row of a lazy type read again for an anonymous user" do
      [held, kept, _unheld] =
        for _index <- 1..3 do
          [public: true]
          |> LazyPolicy.new()
          |> DB.create!()
        end

      page_types(%{})

      session = start_session!(synced_types: [LazyPolicy])
      await_fill()
      hold(session, LazyPolicy, [held.id, kept.id])

      DB.update!(LazyPolicy, held.id, public: false)

      send(
        session,
        {:live, hand_built_part(synced_types: [LazyPolicy], whole_types: [LazyPolicy])}
      )

      assert_receive {:sync_deltas, _cursor, [%{id: id, op: :unsync_entity}], _applied_seq,
                      _final_seq}

      assert id == held.id
      assert Held.ids(:sys.get_state(session).pot.held, LazyPolicy) == [kept.id]
    end

    test "tells the verdicts of a lazy type read again that moved on the held rows" do
      top =
        [priority: 1, public: true]
        |> PolicyModule1.new()
        |> DB.create!()

      middle =
        [parent_id: top.id]
        |> PolicyModule5.new()
        |> DB.create!()

      [held, _unheld] =
        for _index <- 1..2 do
          [parent_id: middle.id]
          |> LazyChild.new()
          |> DB.create!()
        end

      page_types(%{})

      session = start_session!(synced_types: [LazyChild])
      await_fill()
      hold(session, LazyChild, [held.id])

      part = [synced_types: [LazyChild], whole_types: [LazyChild]]
      send(session, {:live, hand_built_part(part)})

      verdicts = %{
        Policy.verdict_key(LazyChild, :delete) => true,
        Policy.verdict_key(LazyChild, :read) => true,
        Policy.verdict_key(LazyChild, :update) => false
      }

      assert_receive {:sync_deltas, _cursor, [%{data: data, id: id, op: :patch_entity}],
                      _applied_seq, _final_seq}

      assert id == held.id
      assert data == %{"$revisions": %{}, "$verdicts": verdicts}

      DB.update!(PolicyModule1, top.id, priority: 2)
      send(session, {:live, hand_built_part(part)})

      assert_receive {:sync_deltas, _cursor, [%{data: data, id: id, op: :patch_entity}],
                      _applied_seq, _final_seq}

      assert id == held.id

      assert data[:"$verdicts"] == %{
               verdicts
               | Policy.verdict_key(LazyChild, :delete) => false
             }

      send(session, {:live, hand_built_part(part)})

      await_live(session)

      assert flush_deltas() == []
    end

    # Its verdicts are read after it was, in one recheck of all the rows.
    test "tells no verdicts of a held row of a lazy type hidden since the type was read again" do
      top =
        [priority: 1, public: false]
        |> PolicyModule1.new()
        |> DB.create!()

      middle =
        [parent_id: top.id]
        |> PolicyModule5.new()
        |> DB.create!()

      held =
        [parent_id: middle.id]
        |> LazyChild.new()
        |> DB.create!()

      page_types(%{})

      session =
        start_session!(
          read_held_rows: fn _type, _ids, _user_id, _replica_id, _types -> {[held], 0} end,
          synced_types: [LazyChild]
        )

      await_fill()
      hold(session, LazyChild, [held.id])

      part = hand_built_part(synced_types: [LazyChild], whole_types: [LazyChild])
      send(session, {:live, part})

      await_live(session)

      assert flush_deltas() == []
    end

    # The client's batch 8 commits after the batch holding its batch 7 was read, and before the
    # rows were, so the frame claims 8 - and hands the row over whole, since a patch of what batch 7
    # wrote would leave the client showing nothing of batch 8's other writes to it. The session
    # keeps 7, what it was told.
    test "hands a row over whole under a later batch of this replica's the rows hold" do
      task = create("before")
      page_types(%{})

      session = start_session!(replica_id: @replica_id)
      await_fill()

      DB.update!(Module2, task.id, c: "overtaken")
      batch_seq = Oplog.last_serial() + 1
      overtake(task, batch_seq + 1, 8)

      effect =
        live_effect(:update, Module2, task.id, %{"c" => "after"}, ref(@replica_id, 7))

      route([effect], batch_seq)

      assert_receive {:sync_deltas, _cursor, [%{data: data, id: id, op: :put_entity}], 8,
                      _final_seq}

      assert id == task.id
      assert data.c == "overtaken"
      assert :sys.get_state(session).applied_seq == 7

      # Batch 8 overtakes the next batch too, and the session still holds 7, so it goes out whole.
      overtake(task, batch_seq + 2, 8)
      route([live_effect(:update, Module2, task.id, %{"c" => "after"})], batch_seq + 1)

      assert_receive {:sync_deltas, _cursor, [%{id: ^id, op: :put_entity}], 8, _final_seq}
    end

    test "hands a row over whole under a later batch of this replica's a batch of others' meets" do
      task = create("before")
      page_types(%{})

      start_session!(replica_id: @replica_id)
      await_fill()

      DB.update!(Module2, task.id, c: "overtaken")
      batch_seq = Oplog.last_serial() + 1
      overtake(task, batch_seq + 1, 8)

      route([live_effect(:update, Module2, task.id, %{"c" => "after"})], batch_seq)

      assert_receive {:sync_deltas, _cursor, [%{id: id, op: :put_entity}], 8, _final_seq}
      assert id == task.id
    end

    # The later batch is one the session already told, so the rows hold nothing it hasn't.
    test "patches under its own number a batch that only an already told batch overtook" do
      task = create("before")
      page_types(%{})

      start_session!(applied_seq: 9, replica_id: @replica_id)
      await_fill()

      DB.update!(Module2, task.id, c: "after")
      batch_seq = Oplog.last_serial() + 1
      overtake(task, batch_seq + 1, 8)

      route([live_effect(:update, Module2, task.id, %{"c" => "after"})], batch_seq)

      assert_receive {:sync_deltas, _cursor, [%{id: id, op: :patch_entity}], 9, _final_seq}
      assert id == task.id
    end

    test "passes over another replica's batches, and never lowers the number" do
      task = create("before")
      page_types(%{})

      start_session!(applied_seq: 5, replica_id: @replica_id)
      await_fill()

      DB.update!(Module2, task.id, c: "after")

      route([
        live_effect(:update, Module2, task.id, %{"c" => "after"}, ref(@other_replica, 9))
      ])

      assert_receive {:sync_deltas, _cursor, _deltas, 5, _final_seq}, 1_000

      DB.update!(Module2, task.id, c: "again")

      route([
        live_effect(:update, Module2, task.id, %{"c" => "again"}, ref(@replica_id, 2))
      ])

      assert_receive {:sync_deltas, _cursor, _deltas, 5, _final_seq}, 1_000
    end

    test "tells a batch with an entry past the fill's edge" do
      task = create("before")
      page_types(%{})

      start_session!(edge: 200)
      await_fill()

      DB.update!(Module2, task.id, c: "after")
      route([live_effect(:update, Module2, task.id, %{"c" => "after"})], 201)

      assert_receive {:sync_deltas, _cursor, [%{id: id}], _applied_seq, _final_seq}
      assert id == task.id
    end

    test "splits the rows a batch hands over across frames, everything else with the first" do
      gated =
        %{public: true}
        |> PolicyModule1.new()
        |> DB.create!()

      page_types(%{})
      put_sync_limits(rows_per_frame: 2)

      start_session!([])
      await_fill()

      created = Enum.map(1..3, &create("row #{&1}"))
      DB.update!(PolicyModule1, gated.id, public: false)

      created
      |> Enum.map(&live_effect(:create, Module2, &1.id, %{"a" => true, "c" => &1.c}))
      |> Enum.concat([live_effect(:update, PolicyModule1, gated.id, %{"public" => false})])
      |> route()

      assert_receive {:sync_deltas, _cursor, first, _applied_seq, _final_seq}
      assert_receive {:sync_deltas, _cursor, second, _applied_seq, _final_seq}

      assert Enum.count(first, &(&1.op == :put_entity)) == 2
      assert Enum.any?(first, &(&1.op == :unsync_entity))
      assert Enum.map(second, & &1.op) == [:put_entity]
    end

    # A client keeps each frame's cursor as it lands, so one cut off after the first frame would
    # come back past the second if the first claimed the batch's place.
    test "dates only the last frame of a batch split across frames" do
      page_types(%{})
      put_sync_limits(rows_per_frame: 2)

      start_session!([])
      await_fill()

      1..3
      |> Enum.map(&create("row #{&1}"))
      |> Enum.map(&live_effect(:create, Module2, &1.id, %{"a" => true, "c" => &1.c}))
      |> route()

      assert_receive {:sync_deltas, first_cursor, _first, _applied_seq, _final_seq}
      assert_receive {:sync_deltas, last_cursor, _last, _applied_seq, _final_seq}

      assert first_cursor == nil
      assert last_cursor != nil
    end

    test "tells a batch queued during the fill once the fill is over, dated" do
      task = create("before")
      page_types(%{})
      test_pid = self()

      # The batch reaches the session while it reads its first type, as one routed then would.
      read_fill = fn entity_type, actor_user_id, replica_id, synced_types ->
        if entity_type == Module2 do
          send(test_pid, :routing)
          assert_receive_from_test()
        end

        read_fill_in_sandbox(entity_type, actor_user_id, replica_id, synced_types)
      end

      session = start_session!(read_fill: read_fill)

      assert_receive :routing, 1_000
      DB.update!(Module2, task.id, c: "during")

      # A batch queued during the fill holds transactions that finished before its edge, so it is
      # told without trusting what the session holds.
      route([live_effect(:update, Module2, task.id, %{"c" => "during"})], 1)
      send(session, :routed)

      await_fill()

      assert_receive {:sync_deltas, cursor, [%{data: data, id: id, op: :put_entity}],
                      _applied_seq, _final_seq}

      assert id == task.id
      assert data.c == "during"
      assert cursor != nil
    end

    test "hands over whole every row a type read again names, for a batch below the fill's edge" do
      user =
        %{email: "viewer@example.com"}
        |> Module14.new()
        |> DB.create!()

      public =
        %{public: true}
        |> PolicyModule1.new()
        |> DB.create!()

      page_types(%{})

      start_session!(actor_user_id: user.id)
      await_fill()

      before = Oplog.read_type_after(RoleGrant, 0, %{})
      Auth.grant_role(user, :viewer, PolicyModule1)

      # Dated below the fill's edge, as a batch the fill may have seen part of is.
      RoleGrant
      |> Oplog.read_type_after(0, %{})
      |> Enum.drop(length(before))
      |> Enum.map(&Map.merge(&1, %{replica_id: nil, seq: 1, write_batch_seq: nil}))
      |> route(1)

      assert_receive {:sync_deltas, _cursor, deltas, _applied_seq, _final_seq}
      assert Enum.any?(deltas, &(&1.op == :put_entity and &1.id == public.id))
    end

    test "stops when a fill reads under a data model on hold" do
      page_types(%{})
      Process.flag(:trap_exit, true)

      read_fill = fn _entity_type, _actor_user_id, _replica_id, _synced_types ->
        raise Hologram.StaleDataModelError
      end

      {:ok, session} =
        Session.start_link(
          client: self(),
          outbox: [raw: true],
          page: @page,
          policy_digest: @policy_digest,
          read_edge: fn -> {at_seq(0), @sync_tokens_digest} end,
          read_fill: read_fill,
          rebuild_seq: 0,
          types_digest: @types_digest
        )

      assert_receive {:EXIT, ^session, {:shutdown, :model_held}}, 1_000
    end

    test "stops when a part arrives under a data model on hold" do
      page_types(%{})

      read_fill = fn entity_type, actor_user_id, replica_id, synced_types ->
        if Process.get(:filled) do
          raise Hologram.StaleDataModelError
        end

        read_fill_in_sandbox(entity_type, actor_user_id, replica_id, synced_types)
      end

      session = start_session!(read_fill: read_fill)
      await_fill()

      # From here on the session's reads find the model on hold.
      :sys.replace_state(session, fn state ->
        Process.put(:filled, true)

        state
      end)

      ref = Process.monitor(session)

      part = %{
        checked: %{},
        final_seq: Oplog.last_serial() + 1,
        log_seq: 0,
        moved: %{},
        overtaking_seqs: %{},
        own_creates: %{},
        own_seqs: %{},
        pair_effects: %{},
        pairs: %{},
        place: at_seq(Oplog.last_serial() + 1),
        readable: %{},
        synced_types: [PolicyModule1],
        seq_range: {Oplog.last_serial() + 1, Oplog.last_serial() + 1},
        verdicts: %{},
        whole_types: [PolicyModule1],
        written: %{}
      }

      send(session, {:live, part})

      assert_receive {:DOWN, ^ref, :process, ^session, {:shutdown, :model_held}}, 1_000
    end

    # Its instance's read edge is the only one running, and the gate lets nobody in, so the session
    # reaches the gate only through its own instance, and reads nothing past it.
    test "runs under the instance of the process that starts it" do
      start_supervised!(Store)
      instance = Instance.new("my_db")
      gate = start_supervised!({Gate, name: instance.gate, limit: 0}, id: :instance_gate)
      read_edge = start_supervised!({ReadEdge, name: instance.read_edge})
      :ok = ReadEdge.put(read_edge, {at_seq(0), @sync_tokens_digest})
      Instance.put_current(instance)

      {:ok, session} =
        Session.start_link(
          client: self(),
          page: @page,
          policy_digest: @policy_digest,
          read_gap: fn -> {:ok, []} end,
          rebuild_seq: 0,
          types_digest: @types_digest
        )

      wait_until(fn -> MapSet.size(:sys.get_state(gate).waiting) == 1 end)
      assert MapSet.size(:sys.get_state(Gate).waiting) == 0

      GenServer.stop(session)
    end

    test "raises in a process of no test while such processes are refused" do
      start_supervised!(Store)
      Store.refuse_unowned()

      assert_raise MisuseError, ~r/belongs to no test/, fn ->
        Session.start_link(
          client: self(),
          page: @page,
          policy_digest: @policy_digest,
          types_digest: @types_digest
        )
      end
    end

    test "stops when its client ends" do
      page_types(%{})

      client =
        spawn(fn ->
          receive do
            :stop -> :ok
          end
        end)

      session = start_session!(client: client)
      ref = monitor_delivered(session)
      wait_until(fn -> Sessions.list() == [{session, nil, nil}] end)

      send(client, :stop)

      assert_receive {:DOWN, ^ref, :process, ^session, :normal}, 1_000

      # The registry clears a dead session's entry on its own time.
      wait_until(fn -> Sessions.list() == [] end)
    end

    test "stops when the node's session list is replaced" do
      page_types(%{})

      session = start_session!([])
      await_fill()
      ref = Process.monitor(session)

      stop_supervised!(Sessions.registry())

      assert_receive {:DOWN, ^ref, :process, ^session, :shutdown}
    end

    test "reports a part it is reading without what the part holds" do
      status =
        Session.format_status(%{
          message: {:live, %{readable: %{}}},
          state: %{}
        })

      assert status.message == {:live, :redacted}
    end

    test "reports what a client asks without what it asks" do
      status =
        Session.format_status(%{
          message: {:sync_request, "my_token", [{:release, "my_key"}]},
          state: %{}
        })

      assert status.message == {:sync_request, :redacted}
    end

    test "reports the state without what a client asked and the queries it has open" do
      status =
        Session.format_status(%{
          message: :my_message,
          state: %{client_ops: [[{:release, "my_key"}]], place: :my_place, queries: %{"k" => %{}}}
        })

      assert status.state == %{client_ops: :redacted, place: :my_place, queries: :redacted}
    end
  end

  describe "handle :sync_request" do
    defmodule Listing do
      use Hologram.Entity, sync_mode: :lazy

      relationship :shop, Module2, optional: true

      allow :read, when: shop.a == true
    end

    defmodule Stock do
      use Hologram.Entity, sync_mode: :lazy

      relationship :shop, Module2, optional: true

      allow :read
    end

    defmodule Catalog do
      use Hologram.Component
      use Hologram.DB

      prop :nickname, :string

      derived :all, [LazyModule], fn -> LazyModule end
      derived :by_name, [LazyModule], fn -> sort(LazyModule, name) end
      derived :count, :integer, fn -> count(LazyModule) end
      derived :endless, [LazyModule], fn nickname -> sleep_for_good(nickname) end
      derived :greedy, [LazyModule], fn nickname -> take_memory(nickname) end
      derived :held, [LazyModule], fn -> raise(Hologram.StaleDataModelError, message: "held") end
      derived :latest, LazyModule, fn -> one(sort(LazyModule, name: :desc)) end
      derived :listings, [Listing], fn -> Listing end
      derived :named, [LazyModule], fn nickname -> filter(LazyModule, name == ^nickname) end
      derived :page, [LazyModule], fn -> take(sort(LazyModule, name: :desc), 2) end
      derived :policies, [LazyPolicy], fn -> LazyPolicy end
      derived :stocked, [Stock], fn -> filter(Stock, shop.a == true) end

      @impl Component
      def template do
        ~HOLO""
      end

      defp sleep_for_good(_nickname), do: Process.sleep(:infinity)

      defp take_memory(nickname), do: List.duplicate(nickname, 100_000_000)
    end

    setup do
      page_types(%{})

      :ok
    end

    defp catalog(name) do
      %{name: name}
      |> LazyModule.new()
      |> DB.create!()
    end

    defp start_lazy_session!(opts \\ []) do
      session = start_session!(Keyword.put_new(opts, :synced_types, [LazyModule, Module2]))
      await_fill()

      session
    end

    defp subscribe(query, field, args \\ []) do
      {:subscribe, key(query), inspect(Catalog), field, args}
    end

    defp key(query) do
      query
      |> Stage.normalize()
      |> Carry.spell_query()
    end

    defp read_term(query) do
      query
      |> Stage.normalize()
      |> Subscription.read_term()
    end

    defp by_name, do: Stage.sort(LazyModule, :name)

    defp latest do
      LazyModule
      |> Stage.sort(name: :desc)
      |> Stage.one()
    end

    defp named(name), do: Stage.filter(LazyModule, name: name)

    defp sorted_page do
      LazyModule
      |> Stage.sort(name: :desc)
      |> Stage.take(2)
    end

    # Numbered past every request asked before, as a browser numbers them, unless given a number.
    defp ask(session, ops, number \\ next_number(), replaced \\ []) do
      Process.put(:last_number, max(number, Process.get(:last_number, 0)))
      request = encode(ops, number, replaced)
      send(session, {:sync_request, :sys.get_state(session).token, request})
    end

    defp next_number, do: Process.get(:last_number, 0) + 1

    # The request a browser asking for the given ops has its session handed.
    defp encode(ops, number \\ 1, replaced \\ []) do
      {:ok, request} = Request.encode(number, replaced, Enum.map(ops, &spell/1))

      request
    end

    # What a request for the given ops counts for while it waits.
    defp size(ops) do
      ops
      |> encode()
      |> Request.size()
    end

    defp spell({:hold, rows_by_type}) do
      rows_by_label =
        Map.new(rows_by_type, fn {type, rows} ->
          {label(type), Enum.map(rows, &Tuple.to_list/1)}
        end)

      ["hold", rows_by_label]
    end

    defp spell({:release, key}), do: ["release", key]

    defp spell({:subscribe, key, module, field, args}) do
      spelled_args =
        args
        |> Serializer.serialize!()
        |> Jason.decode!()

      ["subscribe", key, module, field, spelled_args]
    end

    defp label(type) when is_atom(type), do: Codec.encode_enum_value(type)

    defp label(label), do: label

    # The number of the row's last write, spelled as a browser presents it.
    defp presented_seq(row) do
      Integer.to_string(row.server_updated_seq || row.server_created_seq)
    end

    # Reads nothing, and tells the test of each read.
    defp spied_read do
      test_pid = self()

      fn read_term, _actor_user_id, _replica_id ->
        send(test_pid, {:read_query, read_term})

        {:ok, [], nil}
      end
    end

    test "hands over the rows of a query, then says it is ready" do
      row = catalog("shoes")
      session = start_lazy_session!()

      ask(session, [subscribe(named("shoes"), "named", ["shoes"])])

      key = key(named("shoes"))

      assert {^key, _ids, [%{id: id, op: :put_entity}]} = await_ready()
      assert id == row.id
      assert Held.ids(:sys.get_state(session).pot.held, LazyModule) == [row.id]
    end

    test "sends the rows before it says the query is ready" do
      catalog("shoes")
      session = start_lazy_session!()
      flush_messages()

      ask(session, [subscribe(LazyModule, "all")])
      :sys.get_state(session)

      {:messages, messages} = Process.info(self(), :messages)

      assert Enum.map(messages, &elem(&1, 0)) == [:sync_deltas, :sync_query, :sync_requests_run]
    end

    test "hands over only the rows the client doesn't hold" do
      held = catalog("held")
      new = catalog("new")
      session = start_lazy_session!()
      hold(session, LazyModule, [held.id])

      ask(session, [subscribe(LazyModule, "all")])

      id = new.id
      assert {_key, ids, [%{id: ^id, op: :put_entity}]} = await_ready()
      assert Enum.sort(ids) == Enum.sort([held.id, new.id])
      assert_receive {:sync_requests_run, ^session, _size}
      refute_received {:sync_deltas, _cursor, _deltas, _applied_seq, _final_seq}
    end

    test "says a query is ready with no rows to hand over" do
      session = start_lazy_session!()

      ask(session, [subscribe(LazyModule, "all")])

      key = key(LazyModule)
      assert_receive {:sync_query, {:ready, ^key, _ids, _values, nil}}
      assert_receive {:sync_requests_run, ^session, _size}
      refute_received {:sync_deltas, _cursor, _deltas, _applied_seq, _final_seq}
    end

    test "says a query is ready with the ids of the rows answering it, in its order" do
      catalog("a")
      second = catalog("b")
      third = catalog("c")
      session = start_lazy_session!()

      ask(session, [subscribe(sorted_page(), "page")])

      assert_receive {:sync_query, {:ready, _key, ids, values, nil}}
      assert ids == [third.id, second.id]
      assert values == %{}
    end

    test "says a query no row answers is ready with no ids" do
      session = start_lazy_session!()

      ask(session, [subscribe(LazyModule, "all")])

      assert_receive {:sync_query, {:ready, _key, [], _values, nil}}
    end

    test "says a query of one row is ready with its id" do
      catalog("a")
      last = catalog("b")
      session = start_lazy_session!()

      ask(session, [subscribe(latest(), "latest")])

      assert_receive {:sync_query, {:ready, _key, [id], _values, nil}}
      assert id == last.id
    end

    test "keeps the ids of the rows answering a query with it" do
      row = catalog("shoes")
      session = start_lazy_session!()

      ask(session, [subscribe(LazyModule, "all")])

      key = key(LazyModule)
      id = row.id
      assert %{^key => %{root_ids: [^id]}} = :sys.get_state(session).queries
    end

    test "claims the higher of the number read and the session's own, and keeps its own" do
      row = catalog("shoes")
      read_query = fn _read_term, _actor_user_id, _replica_id -> {:ok, [row], 9} end
      session = start_lazy_session!(applied_seq: 7, read_query: read_query)

      ask(session, [subscribe(LazyModule, "all")])

      assert_receive {:sync_deltas, nil, [_put], 9, nil}
      assert_receive {:sync_query, {:ready, _key, _ids, _values, 9}}
      assert :sys.get_state(session).applied_seq == 7
    end

    test "answers a counting query with the count, and no rows" do
      catalog("one")
      catalog("two")
      session = start_lazy_session!()

      ask(session, [subscribe(Stage.count(LazyModule), "count")])

      key = key(Stage.count(LazyModule))
      assert_receive {:sync_query, {:count, ^key, 2, nil}}
      assert_receive {:sync_requests_run, ^session, _size}
      refute_received {:sync_deltas, _cursor, _deltas, _applied_seq, _final_seq}
      assert %{^key => %{count: 2}} = :sys.get_state(session).queries
    end

    test "reads as the session's user and replica" do
      test_pid = self()

      read_query = fn _read_term, actor_user_id, replica_id ->
        send(test_pid, {:read_as, actor_user_id, replica_id})

        {:ok, [], nil}
      end

      user =
        %{email: "reader@example.com"}
        |> Module14.new()
        |> DB.create!()

      session =
        start_lazy_session!(
          actor_user_id: user.id,
          read_query: read_query,
          replica_id: @replica_id
        )

      ask(session, [subscribe(LazyModule, "all")])

      assert_receive {:read_as, user_id, @replica_id}
      assert user_id == user.id
    end

    test "reads through sync's own pool when it is started" do
      put_app_env(:sync, pool_size: 1)
      start_supervised!(Pool.child_spec())

      test_pid = self()

      read_query = fn _read_term, _actor_user_id, _replica_id ->
        {:ok, %Postgrex.Result{rows: [[name]]}} =
          Connection.query("SELECT current_setting('application_name')")

        send(test_pid, {:read_on, name})

        {:ok, [], nil}
      end

      session =
        start_session!(
          read_fill: fn _entity_type, _actor_user_id, _replica_id, _synced_types -> {[], nil} end,
          read_query: read_query,
          synced_types: [LazyModule]
        )

      await_fill()
      ask(session, [subscribe(LazyModule, "all")])

      assert_receive {:read_on, "hologram_sync"}, 1_000
    end

    test "keeps the query open" do
      session = start_lazy_session!()

      ask(session, [subscribe(LazyModule, "all")])

      key = key(LazyModule)
      term = Stage.normalize(LazyModule)

      assert %{^key => %{term: ^term, types: [LazyModule]}} = :sys.get_state(session).queries
    end

    test "keeps the types of the rows the query's read rules are judged over" do
      session = start_lazy_session!(read_query: spied_read(), synced_types: [Listing, Module2])

      ask(session, [subscribe(Listing, "listings")])

      key = key(Listing)
      assert %{^key => %{types: types}} = :sys.get_state(session).queries
      assert types == Enum.sort([Listing, Module2])
    end

    test "answers a query already open again" do
      session = start_lazy_session!(read_query: spied_read())

      ask(session, [subscribe(LazyModule, "all")], 1)
      ask(session, [subscribe(LazyModule, "all")], 2)

      assert_receive {:read_query, _first}
      assert_receive {:read_query, _second}
      assert_receive {:sync_query, {:ready, _key, _ids, _values, nil}}
      assert_receive {:sync_query, {:ready, _key, _ids, _values, nil}}
      assert map_size(:sys.get_state(session).queries) == 1
    end

    test "reads a query a request asks for several times once" do
      session = start_lazy_session!(read_query: spied_read())

      ask(session, [
        subscribe(LazyModule, "all"),
        subscribe(named("a"), "named", ["a"]),
        subscribe(LazyModule, "all")
      ])

      :sys.get_state(session)

      assert_received {:read_query, _first}
      assert_received {:read_query, _second}
      refute_received {:read_query, _read_term}
      assert map_size(:sys.get_state(session).queries) == 2
    end

    test "refuses a query a request asks for several times once" do
      session = start_lazy_session!()

      unbuilt = {:subscribe, key(LazyModule), inspect(Catalog), "none", []}
      ask(session, [unbuilt, unbuilt])
      :sys.get_state(session)

      assert_received {:sync_query, {:refused, _key, :stale}}
      refute_received {:sync_query, _scope}
    end

    test "leaves open what a request asks for last" do
      session = start_lazy_session!()
      release = {:release, key(LazyModule)}

      ask(session, [subscribe(LazyModule, "all"), release, subscribe(LazyModule, "all")], 1)
      assert Map.keys(:sys.get_state(session).queries) == [key(LazyModule)]

      ask(session, [subscribe(LazyModule, "all"), subscribe(LazyModule, "all"), release], 2)
      assert :sys.get_state(session).queries == %{}
    end

    test "keeps a query open that a release made before it was opened again comes for late" do
      session = start_lazy_session!()

      ask(session, [subscribe(LazyModule, "all")], 1)
      ask(session, [subscribe(LazyModule, "all")], 3)
      ask(session, [{:release, key(LazyModule)}], 2)

      assert Map.keys(:sys.get_state(session).queries) == [key(LazyModule)]

      ask(session, [{:release, key(LazyModule)}], 4)

      assert :sys.get_state(session).queries == %{}
    end

    test "keeps a query open when a request made in place of a failed one opened it again" do
      session = start_lazy_session!()

      ask(session, [subscribe(LazyModule, "all")], 2, [1])
      ask(session, [subscribe(LazyModule, "all")], 5, [4])
      ask(session, [{:release, key(LazyModule)}], 3)

      assert Map.keys(:sys.get_state(session).queries) == [key(LazyModule)]
    end

    test "passes over a subscribe that comes after a later one of the same query" do
      session = start_lazy_session!(read_query: spied_read())

      ask(session, [subscribe(LazyModule, "all")], 2)
      ask(session, [{:subscribe, key(LazyModule), inspect(Catalog), "none", []}], 1)

      assert Map.keys(:sys.get_state(session).queries) == [key(LazyModule)]
      refute_received {:sync_query, {:refused, _key, _reason}}
    end

    test "closes a released query, its rows still held" do
      row = catalog("shoes")
      session = start_lazy_session!()

      ask(session, [subscribe(LazyModule, "all"), {:release, key(LazyModule)}])

      state = :sys.get_state(session)
      assert state.queries == %{}
      assert Held.ids(state.pot.held, LazyModule) == [row.id]
    end

    test "passes over releasing a query that isn't open" do
      session = start_lazy_session!()

      ask(session, [{:release, "my_key"}])

      assert :sys.get_state(session).queries == %{}
    end

    test "drops what is asked of another session" do
      session = start_lazy_session!(read_query: spied_read())

      send(session, {:sync_request, "other_token", encode([subscribe(LazyModule, "all")])})

      assert :sys.get_state(session).queries == %{}
      refute_received {:read_query, _read_term}
      refute_received {:sync_query, _scope}
    end

    test "runs what a first arrival asks before its fill ends once it has ended" do
      test_pid = self()

      read_fill = fn _entity_type, _actor_user_id, _replica_id, _synced_types ->
        send(test_pid, :reading)

        receive do
          :release_read -> {[], nil}
        end
      end

      session =
        start_session!(
          read_fill: read_fill,
          read_query: spied_read(),
          synced_types: [LazyModule, Module2]
        )

      assert_receive {:sync_session, token}
      assert_receive :reading, 1_000
      send(session, {:sync_request, token, encode([subscribe(LazyModule, "all")])})
      refute_receive {:read_query, _read_term}, 50

      send(session, :release_read)

      assert_read_after_synced(session)
    end

    test "keeps what is asked before the dispatcher has an edge, and runs it in order after" do
      {:ok, edge} = Agent.start_link(fn -> nil end)

      session =
        start_session!(
          read_edge: fn -> Agent.get(edge, & &1) end,
          read_query: spied_read(),
          synced_types: [LazyModule, Module2]
        )

      ask(session, [subscribe(named("a"), "named", ["a"])])
      ask(session, [subscribe(named("b"), "named", ["b"]), {:release, key(named("a"))}], 2)

      :sys.get_state(session)
      refute_received {:read_query, _read_term}

      Agent.update(edge, fn _edge -> {at_seq(0), @sync_tokens_digest} end)
      await_fill()

      state = :sys.get_state(session)
      assert Map.keys(state.queries) == [key(named("b"))]
      assert state.client_ops == []
      assert_received {:read_query, _first}
      assert_received {:read_query, _second}
    end

    test "runs what a returning client asks before its catch-up ends once it has ended" do
      test_pid = self()

      session =
        start_session!(
          gap: [],
          read_ids: fn _entity_type, _actor_user_id ->
            send(test_pid, :reading)

            receive do
              :release_read -> ""
            end
          end,
          read_query: spied_read(),
          synced_types: [LazyModule, Module2]
        )

      assert_receive {:sync_session, token}
      assert_receive :reading, 1_000
      send(session, {:sync_request, token, encode([subscribe(LazyModule, "all")])})
      refute_receive {:read_query, _read_term}, 50

      send(session, :release_read)

      assert_read_after_synced(session)
    end

    test "tells the stream the size of the requests it ran" do
      session = start_lazy_session!(read_query: spied_read())
      ops = [subscribe(LazyModule, "all")]

      ask(session, ops)

      size = size(ops)
      assert_receive {:sync_requests_run, ^session, ^size}
    end

    test "tells the stream the size of requests that waited once it ran them" do
      {:ok, edge} = Agent.start_link(fn -> nil end)

      session =
        start_session!(
          read_edge: fn -> Agent.get(edge, & &1) end,
          read_query: spied_read(),
          synced_types: [LazyModule, Module2]
        )

      ops_1 = [subscribe(named("a"), "named", ["a"])]
      ops_2 = [{:release, key(named("a"))}]

      ask(session, ops_1)
      ask(session, ops_2, 2)

      :sys.get_state(session)
      refute_received {:sync_requests_run, _session, _size}

      Agent.update(edge, fn _edge -> {at_seq(0), @sync_tokens_digest} end)

      size = size(ops_1) + size(ops_2)
      assert_receive {:sync_requests_run, ^session, ^size}
    end

    test "tells the stream the size of a request made to another session" do
      session = start_lazy_session!()
      ops = [subscribe(LazyModule, "all")]

      send(session, {:sync_request, "other_token", encode(ops)})

      size = size(ops)
      assert_receive {:sync_requests_run, ^session, ^size}
    end

    test "drops a request another it took replaces, and tells the stream its size" do
      session = start_lazy_session!(read_query: spied_read())
      late = [subscribe(named("a"), "named", ["a"])]

      ask(session, [{:release, key(named("a"))}], 2, [1])
      assert_receive {:sync_requests_run, ^session, _size}

      ask(session, late, 1)

      size = size(late)
      assert_receive {:sync_requests_run, ^session, ^size}
      assert :sys.get_state(session).queries == %{}
      refute_received {:read_query, _read_term}
    end

    test "drops every request that one made after several replaces" do
      session = start_lazy_session!()

      ask(session, [subscribe(named("c"), "named", ["c"])], 3, [1, 2])
      ask(session, [subscribe(named("b"), "named", ["b"])], 2, [1])
      ask(session, [subscribe(named("a"), "named", ["a"])], 1)

      assert Map.keys(:sys.get_state(session).queries) == [key(named("c"))]
    end

    test "drops a request another that waits replaces" do
      {:ok, edge} = Agent.start_link(fn -> nil end)

      session =
        start_session!(
          read_edge: fn -> Agent.get(edge, & &1) end,
          read_query: spied_read(),
          synced_types: [LazyModule, Module2]
        )

      ask(session, [subscribe(named("b"), "named", ["b"])], 2, [1])
      ask(session, [subscribe(named("a"), "named", ["a"])], 1)

      # Both are taken before the fill can end.
      assert length(:sys.get_state(session).client_ops) == 1

      Agent.update(edge, fn _edge -> {at_seq(0), @sync_tokens_digest} end)
      await_fill()

      assert Map.keys(:sys.get_state(session).queries) == [key(named("b"))]
    end

    test "drops a request that waits when one that replaces it comes" do
      {:ok, edge} = Agent.start_link(fn -> nil end)

      session =
        start_session!(
          read_edge: fn -> Agent.get(edge, & &1) end,
          read_query: spied_read(),
          synced_types: [LazyModule, Module2]
        )

      first = [subscribe(named("a"), "named", ["a"])]
      second = [subscribe(named("b"), "named", ["b"])]

      total_size =
        Enum.sum([Request.size(encode(first, 1)), Request.size(encode(second, 2, [1]))])

      ask(session, first, 1)
      ask(session, second, 2, [1])

      # Both are taken before the fill can end.
      assert length(:sys.get_state(session).client_ops) == 2

      Agent.update(edge, fn _edge -> {at_seq(0), @sync_tokens_digest} end)
      await_fill()

      assert Map.keys(:sys.get_state(session).queries) == [key(named("b"))]

      replaced_term = read_term(named("a"))
      refute_received {:read_query, ^replaced_term}

      # The stream counted the dropped one too.
      assert_receive {:sync_requests_run, ^session, ^total_size}
    end

    test "runs a request none it took replaces, however late it comes" do
      session = start_lazy_session!()

      ask(session, [subscribe(named("c"), "named", ["c"])], 3, [2])
      ask(session, [subscribe(named("a"), "named", ["a"])], 1)

      assert map_size(:sys.get_state(session).queries) == 2
    end

    test "runs a request made in place of one it ran" do
      session = start_lazy_session!()

      ask(session, [subscribe(named("a"), "named", ["a"])], 1)
      ask(session, [subscribe(named("b"), "named", ["b"])], 2, [1])

      assert map_size(:sys.get_state(session).queries) == 2
    end

    test "remembers the highest numbers replaced, up to a limit" do
      session = start_lazy_session!()

      ask(session, [], 1_000, [500, 1])
      ask(session, [], 1_001, Enum.to_list(901..1_000))
      ask(session, [], 1_002, Enum.to_list(801..900))
      ask(session, [], 1_003, Enum.to_list(700..756))

      assert :sys.get_state(session).replaced_requests ==
               Enum.to_list(1_000..801//-1) ++ Enum.to_list(756..701//-1)
    end

    test "refuses arguments that can't be read" do
      session = start_lazy_session!(read_query: spied_read())

      key = key(named("a"))

      {:ok, request} =
        Request.encode(1, [], [["subscribe", key, inspect(Catalog), "named", "my_args"]])

      send(session, {:sync_request, :sys.get_state(session).token, request})

      assert_receive {:sync_query, {:refused, ^key, :stale}}
    end

    test "refuses a query the field doesn't build" do
      session = start_lazy_session!(read_query: spied_read())

      ask(session, [subscribe(named("a"), "named", ["b"])])

      key = key(named("a"))
      assert_receive {:sync_query, {:refused, ^key, :stale}}
      refute_received {:read_query, _read_term}
      assert :sys.get_state(session).queries == %{}
    end

    test "refuses a query whose read is refused" do
      read_query = fn _read_term, _actor_user_id, _replica_id -> {:refused, :raised} end
      session = start_lazy_session!(read_query: read_query)

      ask(session, [subscribe(LazyModule, "all")])

      key = key(LazyModule)
      assert_receive {:sync_query, {:refused, ^key, :raised}}
      assert :sys.get_state(session).queries == %{}
    end

    test "refuses a query whose field's function takes too much memory, and only it" do
      row = catalog("shoes")
      session = start_lazy_session!(read_limits: [max_memory: @max_memory])
      key = key(named("my_secret"))

      log =
        capture_log(fn ->
          ask(session, [
            {:subscribe, key, inspect(Catalog), "greedy", ["my_secret"]},
            subscribe(LazyModule, "all")
          ])

          assert_receive {:sync_query, {:refused, ^key, :raised}}, 5_000
        end)

      all_key = key(LazyModule)
      id = row.id

      assert_receive {:sync_query, {:ready, ^all_key, [^id], _values, nil}}, 1_000
      assert Map.keys(:sys.get_state(session).queries) == [all_key]
      assert log =~ "refused a lazy query of the derived field :greedy of #{inspect(Catalog)}"
      assert log =~ "took too much memory"
      refute log =~ "my_secret"
    end

    test "refuses a query whose field's function doesn't end, and only it" do
      row = catalog("shoes")
      session = start_lazy_session!(read_limits: [max_time_ms: 2_000])
      key = key(named("my_secret"))

      log =
        capture_log(fn ->
          ask(session, [
            {:subscribe, key, inspect(Catalog), "endless", ["my_secret"]},
            subscribe(LazyModule, "all")
          ])

          assert_receive {:sync_query, {:refused, ^key, :raised}}, 5_000
        end)

      all_key = key(LazyModule)
      id = row.id

      assert_receive {:sync_query, {:ready, ^all_key, [^id], _values, nil}}, 1_000
      assert Map.keys(:sys.get_state(session).queries) == [all_key]
      assert log =~ "refused a lazy query of the derived field :endless of #{inspect(Catalog)}"
      assert log =~ "took too long"
      refute log =~ "my_secret"
    end

    test "refuses a query whose read takes too much memory" do
      read_query = fn _read_term, _actor_user_id, _replica_id ->
        {:ok, Enum.to_list(1..10_000_000), nil}
      end

      session =
        start_lazy_session!(read_limits: [max_memory: @max_memory], read_query: read_query)

      log =
        capture_log(fn ->
          ask(session, [subscribe(named("my_secret"), "named", ["my_secret"])])

          assert_receive {:sync_query, {:refused, _key, :raised}}, 5_000
        end)

      assert :sys.get_state(session).queries == %{}
      assert log =~ "refused a lazy query of the derived field :named of #{inspect(Catalog)}"
      assert log =~ "took too much memory"
      refute log =~ "my_secret"
    end

    test "reads the next query on the connection of one that was stopped" do
      put_app_env(:sync, pool_size: 1)
      start_supervised!(Pool.child_spec())

      stopped_term = read_term(LazyModule)
      test_pid = self()

      read_query = fn read_term, _actor_user_id, _replica_id ->
        {:ok, %Postgrex.Result{rows: [[1]]}} = Connection.query("SELECT 1")

        if read_term == stopped_term do
          send(test_pid, :connected)
          Connection.query("SELECT pg_sleep(60)")
        end

        {:ok, [], nil}
      end

      session =
        start_session!(
          read_fill: fn _entity_type, _actor_user_id, _replica_id, _synced_types -> {[], nil} end,
          read_limits: [max_time_ms: 2_000],
          read_query: read_query,
          synced_types: [LazyModule]
        )

      await_fill()

      # The driver logs that it closes the connection too.
      log =
        capture_log(fn ->
          ask(session, [subscribe(LazyModule, "all"), subscribe(named("a"), "named", ["a"])])

          all_key = key(LazyModule)
          named_key = key(named("a"))

          assert_receive {:sync_query, {:refused, ^all_key, :raised}}, 5_000
          assert_received :connected
          assert_receive {:sync_query, {:ready, ^named_key, [], _values, nil}}, 5_000
        end)

      assert log =~ "reading it took too long"
    end

    test "closes an open query that is refused when asked again" do
      session = start_lazy_session!()

      ask(session, [subscribe(LazyModule, "all")])
      assert map_size(:sys.get_state(session).queries) == 1

      ask(session, [{:subscribe, key(LazyModule), inspect(Catalog), "none", []}])

      assert_receive {:sync_query, {:refused, _key, :stale}}
      assert :sys.get_state(session).queries == %{}
    end

    test "refuses a query past the number it keeps open, until one is released" do
      session = start_lazy_session!(read_query: spied_read())

      ask(session, for(n <- 1..256, do: subscribe(named("#{n}"), "named", ["#{n}"])))
      assert map_size(:sys.get_state(session).queries) == 256
      refute_received {:sync_query, {:refused, _key, _reason}}

      ask(session, [subscribe(LazyModule, "all")])
      key = key(LazyModule)
      assert_receive {:sync_query, {:refused, ^key, :limit}}

      ask(session, [subscribe(named("1"), "named", ["1"])])
      :sys.get_state(session)
      refute_received {:sync_query, {:refused, _key, _reason}}

      ask(session, [{:release, key(named("1"))}, subscribe(LazyModule, "all")])
      assert_receive {:sync_query, {:ready, ^key, _ids, _values, nil}}
    end

    test "hands over no row of a type the client isn't sent" do
      unsent = create("unsent")
      read_query = fn _read_term, _actor_user_id, _replica_id -> {:ok, [unsent], nil} end
      session = start_lazy_session!(read_query: read_query, synced_types: [LazyModule])

      ask(session, [subscribe(LazyModule, "all")])

      assert_receive {:sync_query, {:ready, _key, _ids, _values, nil}}
      assert_receive {:sync_requests_run, ^session, _size}

      refute Enum.any?(flush_deltas(), &(&1.id == unsent.id))
    end

    test "ends when the model is held" do
      session = start_lazy_session!()
      ref = Process.monitor(session)

      ask(session, [
        {:subscribe, key(LazyModule), inspect(Catalog), "held", []},
        subscribe(named("a"), "named", ["a"])
      ])

      assert_receive {:DOWN, ^ref, :process, ^session, {:shutdown, :model_held}}
      refute_received {:sync_query, _scope}
    end

    test "ends when a query's read finds the model held" do
      read_query = fn _read_term, _actor_user_id, _replica_id ->
        raise Hologram.StaleDataModelError, message: "held"
      end

      session = start_lazy_session!(read_query: read_query)
      ref = Process.monitor(session)

      ask(session, [subscribe(LazyModule, "all")])

      assert_receive {:DOWN, ^ref, :process, ^session, {:shutdown, :model_held}}
    end
  end

  describe "handle :sync_request presenting rows" do
    alias Hologram.Sync.SessionTest.Listing
    alias Hologram.Sync.SessionTest.Stock

    # Its delete rule reads a row a reader may not hold, so the server answers it.
    defmodule Judged do
      use Hologram.Entity, sync_mode: :lazy

      relationship :project, PolicyProject, optional: true

      allow :read
      allow :delete, when: project.public == true
    end

    setup do
      page_types(%{})

      :ok
    end

    defp lazy_label, do: Codec.encode_enum_value(LazyModule)

    # The row as a session reads it, with its numbers.
    defp stored(%entity_type{id: id}) do
      {[row], _read_seq} = Fill.read_held_rows_now(entity_type, [id], nil, nil, [])

      row
    end

    # The session's answer to the given rows presented, and what it sent after it.
    defp present(session, rows_by_type) do
      # An earlier request's answer comes before the message that it ran, which must be flushed too.
      :sys.get_state(session)
      flush_messages()

      ask(session, [{:hold, rows_by_type}])
      assert_receive {:sync_requests_run, ^session, _size}, 1_000

      assert_received {:sync_query, {:held, ids_by_label, _links}}

      {ids_by_label, flush_deltas()}
    end

    test "holds a row whose number the client holds, and sends nothing of it" do
      row = stored(catalog("shoes"))
      session = start_lazy_session!()

      {held, deltas} = present(session, %{LazyModule => [{row.id, presented_seq(row)}]})

      assert held == %{lazy_label() => [row.id]}
      assert deltas == []
      assert Held.ids(:sys.get_state(session).pot.held, LazyModule) == [row.id]
    end

    test "hands over a row updated since, whole" do
      row = stored(catalog("shoes"))
      DB.update!(LazyModule, row.id, name: "boots")
      session = start_lazy_session!()

      {held, deltas} = present(session, %{LazyModule => [{row.id, presented_seq(row)}]})

      assert held == %{lazy_label() => [row.id]}
      assert [%{data: %{name: "boots"}, op: :put_entity}] = deltas
      assert Held.ids(:sys.get_state(session).pot.held, LazyModule) == [row.id]
    end

    test "hands over a row presented with no number" do
      row = catalog("shoes")
      session = start_lazy_session!()

      {held, deltas} = present(session, %{LazyModule => [{row.id, nil}]})

      assert held == %{lazy_label() => [row.id]}
      assert [%{data: %{name: "shoes"}, op: :put_entity}] = deltas
    end

    test "tells to drop a row the user may not read, or that is gone" do
      row =
        %{public: false}
        |> LazyPolicy.new()
        |> DB.create!()

      gone = Entity.generate_id()
      session = start_lazy_session!(synced_types: [LazyPolicy])

      {held, deltas} = present(session, %{LazyPolicy => [{row.id, "1"}, {gone, nil}]})

      assert held == %{Codec.encode_enum_value(LazyPolicy) => []}

      told = Enum.map(deltas, &{&1.id, &1.op})
      assert told == Enum.sort([{gone, :unsync_entity}, {row.id, :unsync_entity}])

      assert Held.ids(:sys.get_state(session).pot.held, LazyPolicy) == []
    end

    test "says which rows are held before what changed of them" do
      row = catalog("shoes")
      session = start_lazy_session!()
      flush_messages()

      ask(session, [{:hold, %{LazyModule => [{row.id, nil}]}}])
      :sys.get_state(session)

      assert {:messages,
              [
                {:sync_query, {:held, _ids, _links}},
                {:sync_deltas, nil, [%{op: :put_entity}], nil, nil},
                {:sync_requests_run, ^session, _size}
              ]} = Process.info(self(), :messages)
    end

    test "says with them which links stand among them, whatever number the client holds" do
      holder = DB.create!(LazyHolder.new())
      item = DB.create!(LazyItem.new())
      :ok = EntityOperations.add_relationship(LazyHolder, holder.id, :items, item.id)

      session = start_lazy_session!(synced_types: [LazyHolder, LazyItem])
      flush_messages()

      ask(session, [
        {:hold,
         %{
           LazyHolder => [{holder.id, presented_seq(stored(holder))}],
           LazyItem => [{item.id, nil}]
         }}
      ])

      assert_receive {:sync_query, {:held, _ids, links}}

      assert links == [
               %{
                 data: %{relationship: "items", target_id: item.id},
                 id: holder.id,
                 op: :put_relationship,
                 type: Codec.encode_enum_value(LazyHolder)
               },
               %{
                 data: %{relationship: "holders", target_id: holder.id},
                 id: item.id,
                 op: :put_relationship,
                 type: Codec.encode_enum_value(LazyItem)
               }
             ]
    end

    test "says with a row its links with the rows it took the client to hold before" do
      holder = DB.create!(LazyHolder.new())
      item = DB.create!(LazyItem.new())
      :ok = EntityOperations.add_relationship(LazyHolder, holder.id, :items, item.id)

      session = start_lazy_session!(synced_types: [LazyHolder, LazyItem])
      present(session, %{LazyHolder => [{holder.id, nil}]})
      ask(session, [{:hold, %{LazyItem => [{item.id, nil}]}}])

      assert_receive {:sync_query, {:held, _ids, links}}

      assert Enum.map(links, &{&1.id, &1.data.relationship, &1.data.target_id}) == [
               {holder.id, "items", item.id},
               {item.id, "holders", holder.id}
             ]
    end

    test "takes a number past 2^53 by its every digit" do
      row = catalog("shoes")

      read = %{row | server_created_seq: 9_007_199_254_740_993}
      read_held_rows = fn _type, _ids, _user_id, _replica_id, _types -> {[read], nil} end
      session = start_lazy_session!(read_held_rows: read_held_rows)

      {_held, same_deltas} = present(session, %{LazyModule => [{row.id, "9007199254740993"}]})
      assert same_deltas == []

      {_held, other_deltas} = present(session, %{LazyModule => [{row.id, "9007199254740992"}]})
      assert [%{op: :put_entity}] = other_deltas
    end

    test "patches a held row a batch changes after" do
      :persistent_term.put(QueryCacheStub.persistent_term_key(), %{
        permission_checking?: true,
        synced_types: [LazyModule, Module2]
      })

      row = stored(catalog("shoes"))
      session = start_lazy_session!()
      present(session, %{LazyModule => [{row.id, presented_seq(row)}]})

      DB.update!(LazyModule, row.id, name: "boots")
      route([live_effect(:update, LazyModule, row.id, %{"name" => "boots"})])

      id = row.id

      assert_receive {:sync_deltas, _cursor,
                      [%{data: %{name: "boots"}, id: ^id, op: :patch_entity}], _seq, _final_seq},
                     1_000
    end

    test "adds to the rows a catch-up took the client to hold" do
      eager = create("held")
      row = stored(catalog("shoes"))
      session = start_session!(gap: [], synced_types: [LazyModule, Module2])
      await_fill()

      present(session, %{LazyModule => [{row.id, presented_seq(row)}]})

      %{pot: pot} = :sys.get_state(session)
      assert Held.ids(pot.held, LazyModule) == [row.id]
      assert Held.ids(pot.held, Module2) == [eager.id]
    end

    test "runs before the other requests that waited, whatever their order" do
      row = stored(catalog("shoes"))
      {:ok, edge} = Agent.start_link(fn -> nil end)

      session =
        start_session!(
          read_edge: fn -> Agent.get(edge, & &1) end,
          synced_types: [LazyModule, Module2]
        )

      ask(session, [subscribe(LazyModule, "all")])
      ask(session, [{:hold, %{LazyModule => [{row.id, presented_seq(row)}]}}], 2)
      :sys.get_state(session)

      Agent.update(edge, fn _edge -> {at_seq(0), @sync_tokens_digest} end)

      id = row.id
      assert_receive {:sync_query, first}, 1_000
      assert_receive {:sync_query, second}, 1_000
      assert {:held, _ids, _links} = first
      assert {:ready, _key, [^id], _values, nil} = second
      assert_receive {:sync_requests_run, ^session, _size}, 1_000
      refute Enum.any?(flush_deltas(), &(&1.op == :put_entity))
    end

    test "passes over labels of no lazy type the client is sent, and answers all the same" do
      eager = create("eager")
      listing = Entity.generate_id()
      session = start_lazy_session!()

      assert {%{} = held, []} =
               present(session, %{
                 Listing => [{listing, nil}],
                 Module2 => [{eager.id, nil}],
                 "MyApp.Unknown" => [{listing, nil}],
                 String.duplicate("a", 300) => [{listing, nil}]
               })

      assert held == %{}
    end

    test "names the number the read found on the rows handed over" do
      row = catalog("shoes")
      read_held_rows = fn _type, _ids, _user_id, _replica_id, _types -> {[row], 9} end

      session = start_lazy_session!(read_held_rows: read_held_rows, replica_id: @replica_id)
      flush_messages()
      ask(session, [{:hold, %{LazyModule => [{row.id, nil}]}}])

      assert_receive {:sync_deltas, nil, [%{op: :put_entity}], 9, nil}
      assert :sys.get_state(session).applied_seq == nil
    end

    test "names on each type's rows the number its own read found" do
      row = catalog("shoes")
      judged = %Judged{id: Entity.generate_id(), server_created_seq: 3}

      read_held_rows = fn
        LazyModule, _ids, _user_id, _replica_id, _types -> {[row], 5}
        Judged, _ids, _user_id, _replica_id, _types -> {[judged], 6}
      end

      session =
        start_lazy_session!(
          read_held_rows: read_held_rows,
          replica_id: @replica_id,
          synced_types: [Judged, LazyModule]
        )

      flush_messages()
      ask(session, [{:hold, %{Judged => [{judged.id, nil}], LazyModule => [{row.id, nil}]}}])

      row_id = row.id
      judged_id = judged.id
      assert_receive {:sync_deltas, nil, [%{id: ^row_id, op: :put_entity}], 5, nil}
      assert_receive {:sync_deltas, nil, [%{id: ^judged_id, op: :put_entity}], 6, nil}
    end

    # Each type has a set of the other, so one verified before the other lacks a row of it.
    test "states the sets of linked rows of two types with each other, at once" do
      holder = DB.create!(LazyHolder.new())
      item = DB.create!(LazyItem.new())
      :ok = EntityOperations.add_relationship(LazyHolder, holder.id, :items, item.id)

      session = start_lazy_session!(synced_types: [LazyHolder, LazyItem])

      {_held, deltas} =
        present(session, %{
          LazyHolder => [{holder.id, presented_seq(stored(holder))}],
          LazyItem => [{item.id, presented_seq(stored(item))}]
        })

      assert Enum.map(deltas, & &1.op) == [:patch_entity, :patch_entity]

      data_by_id = Map.new(deltas, &{&1.id, &1.data})
      assert data_by_id[holder.id].items == [item.id]
      assert data_by_id[item.id].holders == [holder.id]
    end

    test "sends the verdicts of a row the client holds as it is, under the session's number" do
      row = %Judged{id: Entity.generate_id(), server_created_seq: 3}
      read_held_rows = fn _type, _ids, _user_id, _replica_id, _types -> {[row], 9} end

      session =
        start_lazy_session!(
          read_held_rows: read_held_rows,
          replica_id: @replica_id,
          synced_types: [Judged, Module2]
        )

      flush_messages()
      ask(session, [{:hold, %{Judged => [{row.id, "3"}]}}])

      assert_receive {:sync_deltas, nil, [%{data: data, op: :patch_entity}], nil, nil}
      assert data == %{"$revisions": %{}, "$verdicts": Frame.row_verdicts(nil, row)}
      assert map_size(data[:"$verdicts"]) > 0
    end

    test "answers a client served through a lens under the labels it spelled" do
      row = stored(catalog("shoes"))
      old_label = Codec.encode_enum_value(MyApp.OldLazy)

      {:ok, lens} =
        Lens.build(Model.empty(), [
          %{op: :rename_entity_type, from: MyApp.OldLazy, to: LazyModule}
        ])

      resolved = %{Lens.resolve(lens, [LazyModule, Module2]) | data_model_digest: Model.digest()}
      session = start_lazy_session!(lens: resolved)

      {held, deltas} =
        present(session, %{
          old_label => [{row.id, nil}],
          Stock => [{row.id, nil}],
          String.duplicate("a", 300) => [{row.id, nil}]
        })

      assert held == %{old_label => [row.id]}
      assert [%{op: :put_entity, type: ^old_label}] = deltas
    end

    # What the chunks answering the holder and the item presented say the inverses reverse: the one
    # saying they're held, and the one patching them with their sets, since their numbers are the
    # client's.
    defp presented_inverses(opts) do
      holder = DB.create!(LazyHolder.new())
      item = DB.create!(LazyItem.new())
      :ok = EntityOperations.add_relationship(LazyHolder, holder.id, :items, item.id)

      session =
        start_session!([outbox: [], synced_types: [LazyHolder, LazyItem]] ++ opts)

      await_chunk(~s("scope":"all"))

      ask(session, [
        {:hold,
         %{
           LazyHolder => [{holder.id, presented_seq(stored(holder))}],
           LazyItem => [{item.id, presented_seq(stored(item))}]
         }}
      ])

      held = chunk_payload(await_chunk(~s("scope":"held")))
      patched = chunk_payload(await_chunk("patch_entity"))

      # The request is over, so the session no longer reads the database when the test ends.
      :sys.get_state(session)

      {held["inverses"], patched["inverses"]}
    end

    test "says what the inverse sets of presented rows reverse" do
      inverses = %{
        Codec.encode_enum_value(LazyItem) => %{
          "holders" => [Codec.encode_enum_value(LazyHolder), "items"]
        }
      }

      assert presented_inverses([]) == {inverses, inverses}
    end

    test "says what they reverse in the names of the lens a client is served through" do
      {:ok, lens} =
        Lens.build(Model.empty(), [
          %{op: :rename_relationship, entity_type: LazyHolder, from: :things, to: :items}
        ])

      resolved = %{Lens.resolve(lens, [LazyHolder, LazyItem]) | data_model_digest: Model.digest()}

      inverses = %{
        Codec.encode_enum_value(LazyItem) => %{
          "holders" => [Codec.encode_enum_value(LazyHolder), "things"]
        }
      }

      assert presented_inverses(lens: resolved) == {inverses, inverses}
    end
  end

  describe "handle :sync_request - a log replaced before the node finds it" do
    setup do
      page_types(%{})

      :ok
    end

    # A session filled under the digest of the sync tokens the node's edge is under, whose database
    # has another as soon as it read what it's asked for.
    defp assert_request_cut(ops) do
      test_pid = self()
      log = start_supervised!({Agent, fn -> {:filling, @sync_tokens_digest} end})

      replace_log = fn ->
        Agent.update(log, fn
          {:asked, _sync_tokens_digest} -> {:asked, @other_sync_tokens_digest}
          filling -> filling
        end)
      end

      session =
        start_lazy_session!(
          read_held_rows: fn entity_type, ids, actor_user_id, replica_id, synced_types ->
            rows =
              Fill.read_held_rows_now(entity_type, ids, actor_user_id, replica_id, synced_types)

            replace_log.()
            rows
          end,
          read_sync_tokens_digest: fn -> Agent.get(log, &elem(&1, 1)) end,
          read_query: fn read_term, actor_user_id, replica_id ->
            result = Subscription.read_now(read_term, actor_user_id, replica_id)
            replace_log.()
            result
          end,
          wake_dispatcher: fn -> send(test_pid, :woken) end
        )

      flush_messages()

      Agent.update(log, fn {:filling, sync_tokens_digest} -> {:asked, sync_tokens_digest} end)
      ref = Process.monitor(session)
      ask(session, ops)

      assert_receive {:DOWN, ^ref, :process, ^session, {:shutdown, :log_changed}}, 1_000
      assert_received :woken
      refute_received :woken

      refute_told()
      refute_received {:sync_query, _scope}
    end

    test "sends neither the rows of a query read from it nor its answer" do
      catalog("shoes")

      assert_request_cut([subscribe(LazyModule, "all")])
    end

    test "sends no answer of a query with no row to hand over" do
      assert_request_cut([subscribe(named("shoes"), "named", ["shoes"])])
    end

    test "sends no count read from it" do
      catalog("shoes")

      assert_request_cut([subscribe(Stage.count(LazyModule), "count")])
    end

    test "sends nothing of the rows presented" do
      row = stored(catalog("shoes"))
      DB.update!(LazyModule, row.id, name: "boots")

      assert_request_cut([{:hold, %{LazyModule => [{row.id, presented_seq(row)}]}}])
    end
  end

  # A client built against an older model reads only some of the types this build syncs, and is
  # told of no other, filled, coming back or watching.
  describe "a session given fewer types than the build syncs" do
    test "fills only the types it is given" do
      task = create("first")

      %{public: true}
      |> PolicyModule1.new()
      |> DB.create!()

      page_types(%{})

      start_session!(synced_types: [Module2])

      assert [%{id: id, type: "Hologram.Test.Fixtures.Entity.Module2"}] = await_fill()
      assert id == task.id
    end

    test "takes a returning client to hold only rows of the types it is given" do
      test_pid = self()
      read_ids = read_ids_in_sandbox()

      page_types(%{})

      start_session!(
        gap: [],
        read_ids: fn entity_type, actor_user_id ->
          send(test_pid, {:read_ids, entity_type})
          read_ids.(entity_type, actor_user_id)
        end,
        synced_types: [Module2]
      )

      assert_receive {:sync_synced, :all, _cursor, _final_seq}, 1_000
      assert_received {:read_ids, Module2}
      refute_received {:read_ids, _other_type}
    end

    test "tells a returning client nothing of the gap's rows of a type it isn't given" do
      task = create("missed")

      row =
        %{public: true}
        |> PolicyModule1.new()
        |> DB.create!()

      page_types(%{})

      gap = [
        logged(:create, PolicyModule1, row.id, %{"public" => true}, 101),
        logged(:create, Module2, task.id, %{"a" => true, "c" => "missed"}, 102)
      ]

      start_session!(gap: gap, synced_types: [Module2])

      assert_receive {:sync_deltas, _cursor, deltas, _applied_seq, _final_seq}
      assert [%{id: id, op: :put_entity}] = deltas
      assert id == task.id
      assert_receive {:sync_synced, :all, _synced_cursor, _synced_final_seq}, 1_000
      refute_received {:sync_deltas, _cursor, _deltas, _applied_seq, _final_seq}
    end

    # A grant change can move every row of a type for a user, which the session reads again whole -
    # never one of a type the client isn't given.
    test "reads no type it isn't given again whole" do
      test_pid = self()

      read_fill = fn entity_type, actor_user_id, replica_id, synced_types ->
        send(test_pid, {:read_fill, entity_type})
        read_fill_in_sandbox(entity_type, actor_user_id, replica_id, synced_types)
      end

      page_types(%{})

      session = start_session!(read_fill: read_fill, synced_types: [Module2])
      await_fill()
      assert_receive {:read_fill, Module2}

      send(session, {:live, hand_built_part(whole_types: [PolicyModule1])})
      await_live(session)

      refute_received {:read_fill, _entity_type}
    end

    # A part a returning client can't trust what it holds against tells the rows the batch may have
    # hidden by hash - never one of a type the client isn't given, whose label an old tab may not
    # know.
    test "tells no row of a type it isn't given by hash" do
      row =
        %{public: true}
        |> PolicyModule1.new()
        |> DB.create!()

      page_types(%{})

      session = start_session!(gap: [], synced_types: [Module2])

      # Caught up, so the session judges what came before its trust edge without trusting what it
      # holds.
      assert_receive {:sync_synced, :all, _cursor, _final_seq}

      packed = PackedIds.pack([row.id])

      part =
        hand_built_part(
          checked: %{PolicyModule1 => packed},
          moved: %{PolicyModule1 => packed},
          readable: %{PolicyModule1 => %{}},
          seq_range: {1, 1}
        )

      send(session, {:live, part})
      await_live(session)

      # The frame says only how far the numbers are final.
      assert_receive {:sync_deltas, _cursor, [], nil, _final_seq}
      refute_receive {:sync_deltas, _cursor, _deltas, _applied_seq, _final_seq}, 100
    end

    test "tells nothing of a batch's rows of a type it isn't given" do
      page_types(%{})

      start_session!(synced_types: [Module2])
      await_fill()

      row =
        %{public: true}
        |> PolicyModule1.new()
        |> DB.create!()

      route([live_effect(:create, PolicyModule1, row.id, %{"public" => true})])

      # The frame says only how far the numbers are final.
      assert_receive {:sync_deltas, _cursor, [], nil, _final_seq}
      refute_receive {:sync_deltas, _cursor, _deltas, _applied_seq, _final_seq}, 100

      task = create("created")
      route([live_effect(:create, Module2, task.id, %{"a" => true, "c" => "created"})])

      assert_receive {:sync_deltas, _cursor, [%{id: id, op: :put_entity}], nil, _final_seq}
      assert id == task.id
    end
  end

  # A client built against an older model, served through a lens: what it is sent is in its
  # model's names, and a row holding a value its model lacks is kept from it.
  describe "a session serving through a lens" do
    # The tab lens giving the tab the given members of Module2, where `c` and `b` are new since.
    defp giving_lens(given) do
      new_members = %{b: Lens.new_since(), c: Lens.new_since()}

      tab_lens()
      |> update_in([Access.key(:types), Module2], &%{&1 | attributes: new_members, given: given})
      |> Lens.resolve([Module2, Module39, Module40, PolicyModule1, RoleGrant])
    end

    defp given_member(stand_in, type, required? \\ true) do
      %{kind: :attribute, opts: [], required?: required?, stand_in: stand_in, type: type}
    end

    # `c` was a required `heading`.
    defp heading, do: given_member({:field, :c}, :string)

    # `b` was a required `rank`.
    defp rank, do: given_member({:field, :b}, :integer)

    defp create_ranked(title, rank) do
      %{a: true, b: rank, c: title}
      |> Module2.new()
      |> DB.create!()
    end

    defp route_update(task, changes) do
      DB.update!(Module2, task.id, changes)
      data = Map.new(changes, fn {name, value} -> {Atom.to_string(name), value} end)

      route([live_effect(:update, Module2, task.id, data)])
    end

    setup do
      :persistent_term.put(QueryCacheStub.persistent_term_key(), %{
        entries: %{},
        permission_checking?: true,
        synced_types: [Module2, Module39, Module40, PolicyModule1, PolicyModule5],
        windows: %{}
      })

      page_types(%{})

      :ok
    end

    # The tab's model: Module2's `c` was `title` and its `b` is new since, and Module39's `kind`
    # gained `:staff` since.
    defp tab_lens(extra_ops \\ []) do
      ops =
        [
          %{op: :rename_attribute, entity_type: Module2, from: :title, to: :c},
          %{op: :add_attribute, entity_type: Module2, name: :b, type: :integer, opts: []},
          %{op: :add_enum_value, entity_type: Module39, attribute: :kind, value: :staff, opts: []}
        ] ++ extra_ops

      {:ok, lens} = Lens.build(Model.empty(), ops)

      resolved = Lens.resolve(lens, [Module2, Module39, Module40, PolicyModule1, RoleGrant])

      %{resolved | data_model_digest: Model.digest()}
    end

    defp create_member(kind) do
      %{kind: kind, score: 1}
      |> Module39.new()
      |> DB.create!()
    end

    test "fills in the tab's names, without what is new since" do
      task = create("first")

      start_session!(lens: tab_lens(), synced_types: [Module2])

      assert [%{data: data, id: id, type: "Hologram.Test.Fixtures.Entity.Module2"}] = await_fill()
      assert id == task.id
      assert data.title == "first"
      refute Map.has_key?(data, :c)
      refute Map.has_key?(data, :b)
    end

    test "fills with the values computed for the tab, and no row without them" do
      ranked = create_ranked("first", 3)
      create_ranked("second", nil)
      lens = giving_lens(%{heading: heading(), rank: rank()})

      start_session!(lens: lens, synced_types: [Module2])

      assert [%{data: data, id: id, op: :put_entity}] = await_fill()
      assert id == ranked.id
      assert %{a: true, heading: "first", rank: 3} = data

      revisions = ranked.__meta__.revisions
      assert %{heading: heading_revision, rank: rank_revision} = data[:"$revisions"]
      assert {heading_revision, rank_revision} == {revisions.c, revisions.b}

      for key <- [:"$given", :b, :c], do: refute(is_map_key(data, key))
    end

    # The tab's Module2 had `heading`, which `c` replaced, and `tags`, deleted with nothing in its
    # place.
    defp deleting_lens do
      entry = %{
        attributes: [{:a, :boolean, [default: false]}, {:heading, :string, []}],
        relationships: [{:tags, [Module39], []}],
        roles: [],
        uniques: []
      }

      model = %{Model.empty() | entity_types: %{Module2 => entry}}

      ops = [
        %{
          op: :add_attribute,
          entity_type: Module2,
          line: 3,
          name: :c,
          opts: [backfill: %Value{term: {:name, [:heading]}}],
          type: :string
        },
        %{
          op: :delete_attribute,
          entity_type: Module2,
          line: 4,
          name: :heading,
          opts: [old_clients_get: %Value{term: {:name, [:c]}}]
        },
        %{
          op: :delete_relationship,
          entity_type: Module2,
          line: 5,
          name: :tags,
          opts: [old_clients_get: []]
        }
      ]

      {:ok, lens} = Lens.build(model, ops)

      %{Lens.resolve(lens, [Module2, Module39]) | data_model_digest: Model.digest()}
    end

    test "fills and patches with what the migrations say for the members they deleted" do
      task = create("before")

      start_session!(lens: deleting_lens(), synced_types: [Module2])

      assert [%{data: data, op: :put_entity}] = await_fill()
      assert %{heading: "before", tags: []} = data
      refute is_map_key(data, :c)

      route_update(task, c: "after")

      assert_receive {:sync_deltas, _cursor, [%{data: data, op: :patch_entity}], nil, _final_seq}
      assert data.heading == "after"
      refute is_map_key(data, :c)
    end

    # What a client of the given lens is sent when it returns. The place a tab was given before the
    # deploy names the model it was filled under, so the rows it holds, sent before the migrations
    # ran, are all sent again.
    defp fill_returning(lens) do
      before_deploy = Cursor.types_digest([Module2], [], true, "the digest before the deploy")
      types_digest = Cursor.types_digest([Module2], [], true, Model.digest())
      place = at_seq(100)
      cursor = Cursor.encode(place, @sync_tokens_digest, @policy_digest, before_deploy, 0)

      assert Catchup.check(cursor, @policy_digest, types_digest, 0) ==
               {:full_resync, :synced_types}

      returning =
        start_session!(
          lens: lens,
          read_gap: fn -> Catchup.gap(cursor, nil, @policy_digest, types_digest, 0) end,
          synced_types: [Module2],
          types_digest: types_digest
        )

      assert_receive {:sync_refill, ^returning, :synced_types}, 1_000
      send(returning, :sync_stop)

      start_session!(lens: lens, synced_types: [Module2], types_digest: types_digest)

      await_fill()
    end

    test "fills a client returning after a model change again, with the values computed for it" do
      task = create("first")

      assert [%{data: %{heading: "first"}, id: id, op: :put_entity}] =
               fill_returning(deleting_lens())

      assert id == task.id
    end

    # The fill of the rows that held nil is in no log, so only sending them again tells of it.
    test "fills a client returning after a member turned required again, with the filled values" do
      entry = %{
        attributes: [{:c, :string, [optional: true]}],
        relationships: [],
        roles: [],
        uniques: []
      }

      op = %{
        op: :update_attribute,
        changes: [optional: false, backfill: "filled"],
        entity_type: Module2,
        line: 3,
        name: :c
      }

      {:ok, built} = Lens.build(%{Model.empty() | entity_types: %{Module2 => entry}}, [op])
      lens = %{Lens.resolve(built, [Module2]) | data_model_digest: Model.digest()}
      task = create("filled")

      assert [%{data: %{c: "filled"}, id: id, op: :put_entity}] = fill_returning(lens)
      assert id == task.id
    end

    # The tab's Module2 had a required `b` of the given type, which the given changes were made to.
    defp updated_lens(type, changes) do
      entry = %{attributes: [{:b, type, []}], relationships: [], roles: [], uniques: []}
      op = %{op: :update_attribute, changes: changes, entity_type: Module2, line: 3, name: :b}
      {:ok, lens} = Lens.build(%{Model.empty() | entity_types: %{Module2 => entry}}, [op])

      %{Lens.resolve(lens, [Module2]) | data_model_digest: Model.digest()}
    end

    test "fills and patches with the values of a retyped attribute cast back" do
      task = create_ranked("first", 3)

      start_session!(lens: updated_lens(:string, type: :integer), synced_types: [Module2])
      assert [%{data: %{b: "3"}, op: :put_entity}] = await_fill()

      route_update(task, b: 5)

      assert_receive {:sync_deltas, _cursor, [%{data: data, op: :patch_entity}], nil, _final_seq}
      assert data.b == "5"
    end

    test "drops a row once a member turned optional is nil, and hands it over once it's set" do
      task = create_ranked("first", 3)
      create_ranked("second", nil)

      start_session!(lens: updated_lens(:integer, optional: true), synced_types: [Module2])

      id = task.id
      assert [%{data: %{b: 3}, id: ^id, op: :put_entity}] = await_fill()

      route_update(task, b: nil)
      assert_receive {:sync_deltas, _cursor, [%{id: ^id, op: :unsync_entity}], nil, _final_seq}

      route_update(task, b: 5)

      assert_receive {:sync_deltas, _cursor, [%{data: %{b: 5}, id: ^id, op: :put_entity}], nil,
                      _final_seq}
    end

    test "patches a row with the values computed from what changed" do
      task = create_ranked("before", 3)
      lens = giving_lens(%{heading: heading(), rank: rank()})

      start_session!(lens: lens, synced_types: [Module2])
      await_fill()

      route_update(task, c: "after")

      assert_receive {:sync_deltas, _cursor, [%{data: data, op: :patch_entity}], nil, _final_seq}

      %{__meta__: %{revisions: %{c: revision}}} = DB.read(Module2, task.id)

      assert %{"$revisions": %{heading: ^revision}, heading: "after"} = data
      refute is_map_key(data, :rank)

      route_update(task, a: false)

      assert_receive {:sync_deltas, _cursor, [%{data: data, op: :patch_entity}], nil, _final_seq}
      assert data.a == false
      refute is_map_key(data, :heading)
      refute is_map_key(data, :rank)
    end

    test "drops a row with no value for the tab any more, and hands it over once it has one" do
      task = create_ranked("first", 3)

      start_session!(lens: giving_lens(%{rank: rank()}), synced_types: [Module2])
      await_fill()

      route_update(task, b: nil)

      assert_receive {:sync_deltas, _cursor, [%{id: id, op: :unsync_entity}], nil, _final_seq}
      assert id == task.id

      route_update(task, b: 5)

      assert_receive {:sync_deltas, _cursor, [%{data: data, id: ^id, op: :put_entity}], nil,
                      _final_seq}

      assert data.rank == 5
    end

    test "reads a type again whole with the values computed for the tab" do
      session = start_session!(lens: giving_lens(%{rank: rank()}), synced_types: [Module2])
      await_fill()

      # Rows the batch's grant change opened, as far as the session knows.
      ranked = create_ranked("first", 3)
      create_ranked("second", nil)

      send(session, {:live, hand_built_part(whole_types: [Module2])})

      assert_receive {:sync_deltas, _cursor, [%{data: data, id: id}], _applied_seq, _final_seq}
      assert id == ranked.id
      assert data.rank == 3
    end

    test "tells a returning client what changed with the values computed for the tab" do
      ranked = create_ranked("first", 3)
      unranked = create_ranked("second", nil)

      gap = [
        logged(:update, Module2, ranked.id, %{"b" => 3}, 101),
        logged(:update, Module2, unranked.id, %{"b" => nil}, 102)
      ]

      start_session!(gap: gap, lens: giving_lens(%{rank: rank()}), synced_types: [Module2])

      deltas =
        for {:sync_deltas, _cursor, deltas, _applied_seq, _final_seq} <- catch_up_frames(),
            delta <- deltas,
            do: delta

      assert [%{data: data, op: :put_entity}] = Enum.filter(deltas, &(&1.id == ranked.id))
      assert data.rank == 3
      assert [%{op: :unsync_entity}] = Enum.filter(deltas, &(&1.id == unranked.id))
    end

    test "reads a returning client's type whole only when a row of it can be kept from the tab" do
      test_pid = self()
      create_ranked("first", 3)

      read_fill = fn entity_type, actor_user_id, replica_id, synced_types ->
        send(test_pid, {:read_whole, entity_type})

        read_fill_in_sandbox(entity_type, actor_user_id, replica_id, synced_types)
      end

      for {given, whole?} <- [{%{heading: heading()}, false}, {%{rank: rank()}, true}] do
        session =
          start_session!(
            gap: [],
            lens: giving_lens(given),
            read_fill: read_fill,
            synced_types: [Module2]
          )

        assert_receive {:sync_synced, :all, _cursor, _final_seq}

        if whole?,
          do: assert_received({:read_whole, Module2}),
          else: refute_received({:read_whole, Module2})

        GenServer.stop(session)
        flush_messages()
      end
    end

    # The value isn't one of the type the lens has for it, as a model of another shape can have it,
    # and encoding it would raise.
    test "computes nothing for a tab through a lens of a model no longer running" do
      lens = giving_lens(%{heading: given_member({:field, :c}, :date)})
      session = start_session!(lens: lens, synced_types: [Module2])
      await_fill()

      :sys.replace_state(session, fn state -> put_in(state.lens.data_model_digest, "0ld") end)
      ref = Process.monitor(session)

      task = create("first")
      route([live_effect(:create, Module2, task.id, %{"c" => "first"})])

      assert_receive {:DOWN, ^ref, :process, ^session, {:shutdown, :model_held}}, 1_000
      refute_received {:sync_deltas, _cursor, _deltas, _claim, _final_seq}
    end

    test "names a type renamed since by its old name, in rows and markers" do
      create("first")
      lens = tab_lens([%{op: :rename_entity_type, from: MyApp.OldTask, to: Module2}])

      start_session!(lens: lens, synced_types: [Module2])

      assert_receive {:sync_deltas, nil, [%{type: "MyApp.OldTask"}], _applied_seq, _final_seq}
      assert_receive {:sync_synced, {:types, [MyApp.OldTask], _applied_seq}, nil, _final_seq}
    end

    test "patches a row under the tab's names" do
      task = create("before")

      start_session!(lens: tab_lens(), synced_types: [Module2])
      await_fill()

      DB.update!(Module2, task.id, c: "after")
      route([live_effect(:update, Module2, task.id, %{"c" => "after"})])

      assert_receive {:sync_deltas, _cursor, [%{data: data, op: :patch_entity}], nil, _final_seq}
      assert data.title == "after"
    end

    # A live reload can change the model while the session sits idle, with nothing held when the
    # part is read, and the lens is of the model before.
    test "stops rather than tell a part through a lens of a model no longer running" do
      task = create("before")

      session = start_session!(lens: tab_lens(), synced_types: [Module2])
      await_fill()

      :sys.replace_state(session, fn state -> put_in(state.lens.data_model_digest, "0ld") end)
      ref = Process.monitor(session)

      DB.update!(Module2, task.id, c: "after")
      route([live_effect(:update, Module2, task.id, %{"c" => "after"})])

      assert_receive {:DOWN, ^ref, :process, ^session, {:shutdown, :model_held}}, 1_000
      refute_received {:sync_deltas, _cursor, _deltas, _claim, _final_seq}
    end

    test "stops rather than tell how far the numbers are final under a data model on hold" do
      on_exit(&Model.release/0)

      session = start_session!(lens: tab_lens(), synced_types: [Module2])
      await_fill()

      ref = Process.monitor(session)
      Model.hold()

      send(session, {:final, Oplog.last_serial() + 1})

      assert_receive {:DOWN, ^ref, :process, ^session, {:shutdown, :model_held}}, 1_000
      refute_received {:sync_deltas, _cursor, _deltas, _claim, _final_seq}
    end

    test "fills no row holding a value the tab's model lacks" do
      guest = create_member(:guest)
      create_member(:staff)

      start_session!(lens: tab_lens(), synced_types: [Module39])

      assert [%{id: id}] = await_fill()
      assert id == guest.id
    end

    test "patches a row a batch gives a value the tab gets as an older one" do
      member = create_member(:guest)

      op = %{
        op: :add_enum_value,
        entity_type: Module39,
        attribute: :kind,
        value: :staff,
        opts: [old_clients_get: :guest]
      }

      {:ok, built} = Lens.build(Model.empty(), [op])
      lens = %{Lens.resolve(built, [Module39, RoleGrant]) | data_model_digest: Model.digest()}

      start_session!(lens: lens, synced_types: [Module39])
      await_fill()

      DB.update!(Module39, member.id, kind: :staff)
      route([live_effect(:update, Module39, member.id, %{"kind" => "staff"})])

      assert_receive {:sync_deltas, _cursor, [%{data: data, id: id, op: :patch_entity}], nil,
                      _final_seq}

      assert id == member.id
      assert data.kind == "guest"
    end

    test "drops a row a batch gives a value the tab's model lacks, and hands it over whole once it loses it" do
      member = create_member(:guest)

      start_session!(lens: tab_lens(), synced_types: [Module39])
      await_fill()

      DB.update!(Module39, member.id, kind: :staff)
      route([live_effect(:update, Module39, member.id, %{"kind" => "staff"})])

      assert_receive {:sync_deltas, _cursor, [%{id: id, op: :unsync_entity}], nil, _final_seq}
      assert id == member.id

      DB.update!(Module39, member.id, kind: :guest)
      route([live_effect(:update, Module39, member.id, %{"kind" => "guest"})])

      assert_receive {:sync_deltas, _cursor, [%{data: data, id: ^id, op: :put_entity}], nil,
                      _final_seq}

      assert data.kind == "guest"
    end

    # A returning client is taken to hold every row its user may read, bar the ones the lens keeps
    # from it - so one that loses its new value is handed over whole, not patched.
    test "takes a returning client to hold no row it is kept from" do
      member = create_member(:staff)

      start_session!(gap: [], lens: tab_lens(), synced_types: [Module39])
      assert_receive {:sync_synced, :all, _cursor, _final_seq}

      DB.update!(Module39, member.id, kind: :guest)
      route([live_effect(:update, Module39, member.id, %{"kind" => "guest"})])

      assert_receive {:sync_deltas, _cursor, [%{id: id, op: :put_entity}], nil, _final_seq}
      assert id == member.id
    end

    test "tells a returning client to drop a row that took a value its model lacks while it was away" do
      member = create_member(:staff)

      gap = [logged(:update, Module39, member.id, %{"kind" => "staff"}, 101)]

      start_session!(gap: gap, lens: tab_lens(), synced_types: [Module39])

      assert_receive {:sync_deltas, _cursor, deltas, _applied_seq, _final_seq}

      assert [%{id: id, op: :unsync_entity, type: "Hologram.Test.Fixtures.Entity.Module39"}] =
               deltas

      assert id == member.id
    end

    # The batch's recheck gives verdicts for every readable row of a type with a deciding quantifier,
    # and the session asks after those of the rows its client holds.
    test "drops a held row it is kept from whatever verdicts the batch gave it" do
      member = create_member(:guest)

      session = start_session!(lens: tab_lens(), synced_types: [Module39])
      await_fill()

      staff = %{member | kind: :staff}

      part =
        hand_built_part(
          checked: %{Module39 => PackedIds.pack([member.id])},
          readable: %{Module39 => %{member.id => staff}},
          verdicts: %{Module39 => %{member.id => %{"read:00" => true}}}
        )

      send(session, {:live, part})

      assert_receive {:sync_deltas, _cursor, [%{id: id, op: :unsync_entity}], nil, _final_seq}
      assert id == member.id
    end

    # A catch-up of several chunks passes over a row an earlier chunk settled - a row it told to
    # drop among them, which a later chunk naming it again must neither take as held nor tell to drop
    # again. Patched on attributes no read rule reads, the row is no moved one, so only being told to
    # drop settles it.
    test "hands over whole a row a catch-up told to drop over several chunks, once it loses its value" do
      put_sync_limits(rows_per_frame: 1)

      member = create_member(:staff)

      gap = [
        logged(:update, Module39, member.id, %{"kind" => "staff"}, 101),
        logged(:update, Module39, member.id, %{"score" => 2}, 102)
      ]

      start_session!(gap: gap, lens: tab_lens(), synced_types: [Module39])

      # Told to drop once, by the first chunk naming it.
      drops =
        for {:sync_deltas, _cursor, deltas, _applied_seq, _final_seq} <- catch_up_frames(),
            %{id: id, op: :unsync_entity} <- deltas,
            id == member.id,
            do: id

      assert drops == [member.id]

      DB.update!(Module39, member.id, kind: :guest)
      route([live_effect(:update, Module39, member.id, %{"kind" => "guest"})])

      assert_receive {:sync_deltas, _cursor, [%{id: id, op: :put_entity}], nil, _final_seq}
      assert id == member.id
    end

    test "tells a returning client to drop a row it is kept from in a part it can't trust" do
      member = create_member(:staff)

      session = start_session!(gap: [], lens: tab_lens(), synced_types: [Module39])
      assert_receive {:sync_synced, :all, _cursor, _final_seq}

      part =
        hand_built_part(
          checked: %{Module39 => PackedIds.pack([member.id])},
          readable: %{Module39 => %{member.id => member}},
          seq_range: {1, 1}
        )

      send(session, {:live, part})

      assert_receive {:sync_deltas, _cursor, [%{id: id, op: :unsync_entity}], _applied_seq,
                      _final_seq}

      assert id == member.id
    end

    test "reads a type again whole without the rows it is kept from" do
      session = start_session!(lens: tab_lens(), synced_types: [Module39])
      await_fill()

      # Rows the batch's grant change opened, as far as the session knows.
      guest = create_member(:guest)
      create_member(:staff)

      send(session, {:live, hand_built_part(whole_types: [Module39])})

      assert_receive {:sync_deltas, _cursor, deltas, _applied_seq, _final_seq}
      assert Enum.map(deltas, & &1.id) == [guest.id]
    end

    test "lists only the grants the tab's model has among those a returning client may keep" do
      user =
        %{email: "old-tab@example.com"}
        |> Module14.new()
        |> DB.create!()

      Auth.grant_role(user, :viewer, PolicyModule1)
      Auth.grant_role(user, :editor, PolicyModule1)

      [viewer, editor] =
        for role <- [:viewer, :editor] do
          RoleGrant.derive_id(user.id, PolicyModule1, nil, role)
        end

      lens = tab_lens([%{op: :add_role, entity_type: PolicyModule1, name: :editor, opts: []}])

      session =
        start_session!(actor_user_id: user.id, gap: [], lens: lens, synced_types: [RoleGrant])

      assert_receive {:sync_synced, :all, _cursor, _final_seq}

      # A grant the batch may have taken away, judged without trusting what the client holds.
      lost = Entity.generate_id()

      part =
        hand_built_part(
          checked: %{RoleGrant => PackedIds.pack([lost])},
          moved: %{RoleGrant => PackedIds.pack([lost])},
          readable: %{RoleGrant => %{}},
          seq_range: {1, 1}
        )

      send(session, {:live, part})

      assert_receive {:sync_deltas, _cursor,
                      [%{data: %{digests: digests, salt: salt}, op: :keep_hashed}], nil,
                      _final_seq}

      assert Frame.drop_digest(salt, viewer) in digests
      refute Frame.drop_digest(salt, editor) in digests
    end

    test "fills a set without the members it is kept from" do
      guest = create_member(:guest)
      staff = create_member(:staff)

      team =
        %{name: "team"}
        |> Module40.new()
        |> DB.create!()

      :ok = EntityOperations.add_relationship(Module40, team.id, :players, guest.id)
      :ok = EntityOperations.add_relationship(Module40, team.id, :players, staff.id)

      start_session!(lens: tab_lens(), synced_types: [Module39, Module40])

      deltas = await_fill()

      assert [%{data: %{players: players}}] =
               Enum.filter(deltas, &(&1.type == "Hologram.Test.Fixtures.Entity.Module40"))

      assert players == [guest.id]
    end

    # The member is gone by the time its type is read, and only a set the tab was never sent named
    # it, so the tab is told nothing of it.
    test "drops by id no row only a set new since named" do
      guest = create_member(:guest)

      team =
        %{name: "team"}
        |> Module40.new()
        |> DB.create!()

      :ok = EntityOperations.add_relationship(Module40, team.id, :players, guest.id)

      lens =
        tab_lens([
          %{
            op: :add_relationship,
            entity_type: Module40,
            name: :players,
            type: [Module39],
            opts: []
          }
        ])

      read_fill = fn entity_type, actor_user_id, replica_id, synced_types ->
        {rows, read_seq} =
          read_fill_in_sandbox(entity_type, actor_user_id, replica_id, synced_types)

        {Enum.reject(rows, &(&1.id == guest.id)), read_seq}
      end

      start_session!(lens: lens, read_fill: read_fill, synced_types: [Module40, Module39])

      deltas = await_fill()

      assert [%{data: team_data, op: :put_entity}] = deltas
      refute Map.has_key?(team_data, :players)
    end

    test "fills no grant of a role the tab's model lacks" do
      user =
        %{email: "old-tab@example.com"}
        |> Module14.new()
        |> DB.create!()

      Auth.grant_role(user, :viewer, PolicyModule1)

      lens = tab_lens([%{op: :add_role, entity_type: PolicyModule1, name: :viewer, opts: []}])

      start_session!(actor_user_id: user.id, lens: lens, synced_types: [RoleGrant])

      assert await_fill() == []
    end

    test "fills a grant of a role the tab's model has" do
      user =
        %{email: "old-tab@example.com"}
        |> Module14.new()
        |> DB.create!()

      Auth.grant_role(user, :viewer, PolicyModule1)

      start_session!(actor_user_id: user.id, lens: tab_lens(), synced_types: [RoleGrant])

      assert [%{data: %{role: "viewer"}, type: "Hologram.Auth.RoleGrant"}] = await_fill()
    end

    # The raw outbox hands the session's messages over as they are; a real one encodes them as the
    # stream writes them, and an old type's marker has to encode too.
    test "markers naming an old type encode for the stream" do
      create("first")
      lens = tab_lens([%{op: :rename_entity_type, from: MyApp.OldTask, to: Module2}])

      start_session!(lens: lens, outbox: [], synced_types: [Module2])

      assert await_chunk(~s("scope":"types")) =~ ~s("types":["MyApp.OldTask"])

      # The fill is over, so the session no longer reads the database when the test ends.
      await_chunk(~s("scope":"all"))
    end

    # The tab's MyApp.Comment and Module40 were deleted, and a new type took the second's name.
    defp deleted_types_lens do
      tab_lens([
        %{op: :delete_entity_type, entity_type: MyApp.Comment, opts: [old_clients_get: []]},
        %{op: :delete_entity_type, entity_type: Module40, opts: [old_clients_get: []]},
        %{op: :create_entity_type, entity_type: Module40}
      ])
    end

    # The frames of a fill, in the order they were sent, up to the marker saying it is over.
    defp fill_frames_with_markers(acc \\ []) do
      receive do
        {:sync_synced, :all, _cursor, _final_seq} ->
          Enum.reverse(acc)

        {:sync_deltas, _cursor, _deltas, _applied_seq, _final_seq} = frame ->
          fill_frames_with_markers([frame | acc])

        {:sync_synced, {:types, _types, _applied_seq}, _cursor, _final_seq} = frame ->
          fill_frames_with_markers([frame | acc])
      after
        1_000 -> flunk("the client was never told it holds everything")
      end
    end

    test "a fill tells first that the client has no rows of the deleted types" do
      task = create("first")
      deleted_types = [Module40, MyApp.Comment]

      start_session!(lens: deleted_types_lens(), synced_types: [Module2])

      assert [
               {:sync_deltas, nil, keeps, nil, nil},
               {:sync_synced, {:types, ^deleted_types, _deleted_seq}, nil, _deleted_final_seq},
               {:sync_deltas, nil, [%{id: id, op: :put_entity}], _rows_seq, nil},
               {:sync_synced, {:types, [Module2], _types_seq}, nil, _types_final_seq}
             ] = fill_frames_with_markers()

      assert [
               %{data: %{digests: [], salt: salt}, op: :keep_hashed, type: reused_label},
               %{data: %{digests: [], salt: salt}, op: :keep_hashed, type: "MyApp.Comment"}
             ] = keeps

      assert reused_label == Codec.encode_enum_value(Module40)
      assert id == task.id
    end

    test "a client served no type is told of the deleted ones and that it has everything" do
      deleted_types = [Module40, MyApp.Comment]

      start_session!(lens: deleted_types_lens(), synced_types: [])

      assert [
               {:sync_deltas, nil, keeps, nil, nil},
               {:sync_synced, {:types, ^deleted_types, _applied_seq}, nil, _final_seq}
             ] = fill_frames_with_markers()

      assert [
               %{data: %{digests: []}, op: :keep_hashed, type: reused_label},
               %{data: %{digests: []}, op: :keep_hashed, type: "MyApp.Comment"}
             ] = keeps

      assert reused_label == Codec.encode_enum_value(Module40)
    end

    test "a client isn't told of the deleted types once the log is another" do
      assert_cut(lens: deleted_types_lens(), synced_types: [Module2])

      refute_told()
    end

    test "what is told of the deleted types encodes for the stream" do
      start_session!(lens: deleted_types_lens(), outbox: [], synced_types: [])

      reused_label = Codec.encode_enum_value(Module40)
      keeps = chunk_payload(await_chunk("keep_hashed"))["deltas"]["keep_hashed"]

      assert %{
               "MyApp.Comment" => [%{"digests" => [], "salt" => _salt_1}],
               ^reused_label => [%{"digests" => [], "salt" => _salt_2}]
             } = keeps

      assert chunk_payload(await_chunk(~s("scope":"types")))["types"] == [
               reused_label,
               "MyApp.Comment"
             ]

      # The fill is over, so the session no longer reads the database when the test ends.
      await_chunk(~s("scope":"all"))
    end

    # The frames a returning client is sent up to the marker saying it is caught up.
    defp catch_up_frames(acc \\ []) do
      receive do
        {:sync_synced, :all, _cursor, _final_seq} ->
          Enum.reverse(acc)

        {:sync_deltas, _cursor, _deltas, _applied_seq, _final_seq} = frame ->
          catch_up_frames([frame | acc])
      after
        1_000 -> flunk("the client was never told it is caught up")
      end
    end

    defp chunk_payload(chunk) do
      [_event_and_id, json] = String.split(chunk, "data: ", parts: 2)

      Jason.decode!(json)
    end

    # The first encoded chunk with the given text the session sends, each chunk before it
    # acknowledged as written, as is the chunk.
    defp await_chunk(text) do
      receive do
        {:sync_frame, session, chunk} ->
          send(session, :sync_written)

          if chunk =~ text, do: chunk, else: await_chunk(text)
      after
        1_000 -> flunk("the session never sent a chunk with #{text}")
      end
    end
  end

  # A client built against an older model asks for its lazy queries by keys in that model's names.
  # A client of a model whose trips had the city of their place, and the number of their tags.
  describe "a session giving values read from related rows" do
    setup do
      types = [PlaceMember, RelatedPlace, RelatedTag, RelatedTrip]

      :persistent_term.put(QueryCacheStub.persistent_term_key(), %{
        entries: %{},
        permission_checking?: true,
        synced_types: types,
        windows: %{}
      })

      page_types(%{})

      :ok
    end

    defp city_member(opts \\ []), do: {:city, :string, opts, {:name, [:place, :city]}}

    defp tag_count_member, do: {:tag_count, :integer, [], {:count, {:relationship, [:tags]}}}

    defp region_member, do: {:region, :string, [], {:name, [:place, :region, :name]}}

    defp item_count_member do
      {:item_count, :integer, [], {:count, {:referencing, RelatedItem, :trip}}}
    end

    defp reading_lens(members, later_ops \\ []) do
      types = [
        Module14,
        PlaceMember,
        RelatedItem,
        RelatedPlace,
        RelatedRegion,
        RelatedTag,
        RelatedTrip
      ]

      {model, deletes} =
        Enum.reduce(members, {Model.from_modules(types), []}, fn member, {model, deletes} ->
          {name, type, opts, term} = member
          op = %{entity_type: RelatedTrip, line: 3, name: name}
          add = Map.merge(op, %{op: :add_attribute, opts: opts, type: type})
          value = if is_struct(term, Value), do: term, else: %Value{term: term}
          delete = Map.merge(op, %{op: :delete_attribute, opts: [old_clients_get: value]})

          {Model.fold_op(model, add), [delete | deletes]}
        end)

      {:ok, lens} = Lens.build(model, Enum.reverse(deletes, later_ops))

      %{Lens.resolve(lens, types) | data_model_digest: Model.digest()}
    end

    # A client whose trips had a :tag, turned since into the to-many :tags.
    defp widened_lens(opts) do
      types = [Module14, PlaceMember, RelatedPlace, RelatedRegion, RelatedTag, RelatedTrip]
      op = %{entity_type: RelatedTrip, line: 3}
      delete = Map.merge(op, %{name: :tags, op: :delete_relationship, opts: []})

      add =
        Map.merge(op, %{name: :tag, op: :add_relationship, opts: opts, type: RelatedTag})

      widen =
        Map.merge(op, %{changes: [type: [RelatedTag]], name: :tag, op: :update_relationship})

      rename = Map.merge(op, %{from: :tag, op: :rename_relationship, to: :tags})

      model =
        types
        |> Model.from_modules()
        |> Model.fold_op(delete)
        |> Model.fold_op(add)

      {:ok, lens} = Lens.build(model, [widen, rename])

      %{Lens.resolve(lens, types) | data_model_digest: Model.digest()}
    end

    defp remove_tag(trip, tag) do
      :ok = EntityOperations.delete_relationship(RelatedTrip, trip.id, :tags, tag.id)
      pair_effect(:delete_relationship, trip, tag)
    end

    defp create_related(entity_type, fields) do
      fields
      |> entity_type.new()
      |> DB.create!()
    end

    defp create_trip(place_fields \\ %{city: "Rome"}) do
      place = create_related(RelatedPlace, place_fields)

      {create_related(RelatedTrip, %{name: "trip", place_id: place.id}), place}
    end

    defp add_tag(trip, fields \\ %{}) do
      tag = create_related(RelatedTag, fields)
      :ok = EntityOperations.add_relationship(RelatedTrip, trip.id, :tags, tag.id)

      tag
    end

    defp pair_effect(op, trip, tag) do
      data = %{"relationship" => "tags", "target_id" => tag.id}

      live_effect(op, RelatedTrip, trip.id, data)
    end

    defp start_reading_session!(members, opts \\ []) do
      opts
      |> Keyword.put_new_lazy(:lens, fn -> reading_lens(members) end)
      |> Keyword.put(:synced_types, [RelatedTrip])
      |> start_session!()
    end

    defp update_related(%entity_type{id: id}, changes) do
      DB.update!(entity_type, id, changes)
      data = Map.new(changes, fn {name, value} -> {Atom.to_string(name), value} end)

      live_effect(:update, entity_type, id, data)
    end

    # What the client is sent for the batch, up to the next message the session handles.
    defp deltas_for(session, effects) do
      flush_deltas()
      route(effects)
      await_live(session)

      flush_deltas()
    end

    test "fills with the values, and no row reading one the user may not read" do
      {trip, place} = create_trip()
      create_trip(%{city: "Oslo", open: false})
      add_tag(trip)
      add_tag(trip, %{open: false})

      start_reading_session!([city_member(), tag_count_member()])

      assert [%{data: data, id: id, op: :put_entity}] = await_fill()
      assert id == trip.id
      assert %{city: "Rome", name: "trip", tag_count: 1} = data

      revisions = data[:"$revisions"]

      assert revisions.city ==
               max(place.__meta__.revisions.city, trip.__meta__.revisions.place_id)

      refute is_map_key(revisions, :tag_count)
    end

    test "hands over a created row and patches a changed one with the values" do
      session = start_reading_session!([city_member()])
      await_fill()

      {trip, _place} = create_trip()
      id = trip.id
      created = live_effect(:create, RelatedTrip, id, %{"name" => "trip"})

      assert [%{data: %{city: "Rome"}, id: ^id, op: :put_entity}] = deltas_for(session, [created])

      assert [%{data: data, id: ^id, op: :patch_entity}] =
               deltas_for(session, [update_related(trip, name: "renamed")])

      assert %{city: "Rome", name: "renamed"} = data
    end

    test "patches only the rows reading a changed one, with nothing but the values" do
      {trip, place} = create_trip()
      create_trip(%{city: "Oslo"})
      id = trip.id

      session = start_reading_session!([city_member()])
      await_fill()

      assert [%{data: data, id: ^id, op: :patch_entity}] =
               deltas_for(session, [update_related(place, city: "Bern")])

      %{__meta__: %{revisions: %{city: revision}}} = DB.read(RelatedPlace, place.id)

      assert data.city == "Bern"
      assert data[:"$revisions"] == %{city: revision}
      assert Map.keys(data) -- [:"$revisions", :"$verdicts", :city] == []
    end

    test "splits the rows reading a changed one by the frame size" do
      put_sync_limits(rows_per_frame: 1)

      {trip, place} = create_trip()
      other_trip = create_related(RelatedTrip, %{place_id: place.id})

      session = start_reading_session!([city_member()])
      await_fill()

      effect = update_related(place, city: "Bern")
      seq = Oplog.last_serial() + 1

      route([effect], seq)

      await_live(session)

      assert [
               {nil, [%{data: %{city: "Bern"}, id: first_id, op: :patch_entity}], nil},
               {cursor, [%{data: %{city: "Bern"}, id: last_id, op: :patch_entity}], ^seq}
             ] = received_frames()

      assert cursor == cursor_at(seq)
      assert Enum.sort([first_id, last_id]) == Enum.sort([trip.id, other_trip.id])
    end

    test "patches a row whose own reference moved" do
      {trip, _place} = create_trip()
      other_place = create_related(RelatedPlace, %{city: "Bern"})

      session = start_reading_session!([city_member()])
      await_fill()

      assert [%{data: data, op: :patch_entity}] =
               deltas_for(session, [update_related(trip, place_id: other_place.id)])

      assert data.city == "Bern"
      assert data.place_id == other_place.id
    end

    test "drops a row whose reference moved to one its user may not read, and hands it over back" do
      {trip, place} = create_trip()
      hidden_place = create_related(RelatedPlace, %{city: "Bern", open: false})
      id = trip.id

      session = start_reading_session!([city_member()])
      await_fill()

      assert [%{id: ^id, op: :unsync_entity}] =
               deltas_for(session, [update_related(trip, place_id: hidden_place.id)])

      assert [%{data: %{city: "Rome"}, id: ^id, op: :put_entity}] =
               deltas_for(session, [update_related(trip, place_id: place.id)])
    end

    test "drops a row as the one it reads turns unreadable, and hands it over as it's readable" do
      {trip, place} = create_trip()
      id = trip.id

      session = start_reading_session!([city_member()])
      await_fill()

      assert [%{id: ^id, op: :unsync_entity}] =
               deltas_for(session, [update_related(place, open: false)])

      assert deltas_for(session, [update_related(place, city: "Bern")]) == []

      assert [%{data: %{city: "Bern"}, id: ^id, op: :put_entity}] =
               deltas_for(session, [update_related(place, open: true)])
    end

    test "hands a row over once its user is let read the one it reads" do
      user = create_related(Module14, %{email: "alice@example.com"})
      {trip, place} = create_trip(%{city: "Rome", open: false})
      id = trip.id

      session = start_reading_session!([city_member()], actor_user_id: user.id)
      assert await_fill() == []

      member = create_related(PlaceMember, %{place_id: place.id, user_id: user.id})
      data = %{"place_id" => place.id, "user_id" => user.id}

      assert [%{data: %{city: "Rome"}, id: ^id, op: :put_entity}] =
               deltas_for(session, [live_effect(:create, PlaceMember, member.id, data)])
    end

    test "patches a row as rows enter and leave a set it reads, by access alone too" do
      {trip, _place} = create_trip()
      tag = add_tag(trip)

      session = start_reading_session!([tag_count_member()])
      assert [%{data: %{tag_count: 1}}] = await_fill()

      assert [%{data: %{tag_count: 0}, op: :patch_entity}] =
               deltas_for(session, [update_related(tag, open: false)])

      assert [%{data: %{tag_count: 1}, op: :patch_entity}] =
               deltas_for(session, [update_related(tag, open: true)])

      other_tag = add_tag(trip)

      assert [%{data: %{tag_count: 2}, op: :patch_entity}] =
               deltas_for(session, [pair_effect(:add_relationship, trip, other_tag)])

      :ok = EntityOperations.delete_relationship(RelatedTrip, trip.id, :tags, tag.id)

      assert [%{data: %{tag_count: 1}, op: :patch_entity}] =
               deltas_for(session, [pair_effect(:delete_relationship, trip, tag)])
    end

    test "fills with the only link of a to-one turned into a to-many the user may read" do
      {trip, _place} = create_trip()
      tag = add_tag(trip)
      add_tag(trip, %{open: false})

      {crowded_trip, _place} = create_trip()
      for _index <- 1..2, do: add_tag(crowded_trip)

      {bare_trip, _place} = create_trip()

      start_reading_session!([], lens: widened_lens(optional: true))

      deltas = await_fill()

      assert Enum.sort(
               for %{data: data, id: id, op: :put_entity} <- deltas, do: {id, data.tag_id}
             ) ==
               Enum.sort([{trip.id, tag.id}, {bare_trip.id, nil}])

      assert length(deltas) == 2
    end

    test "drops a row as a to-one turned into a to-many gets a second link, until it goes" do
      {trip, _place} = create_trip()
      tag = add_tag(trip)
      tag_id = tag.id
      id = trip.id

      session = start_reading_session!([], lens: widened_lens([]))
      assert [%{data: %{tag_id: ^tag_id}, id: ^id, op: :put_entity}] = await_fill()

      other_tag = add_tag(trip)
      added = pair_effect(:add_relationship, trip, other_tag)
      assert [%{id: ^id, op: :unsync_entity}] = deltas_for(session, [added])

      assert [%{data: %{tag_id: ^tag_id}, id: ^id, op: :put_entity}] =
               deltas_for(session, [remove_tag(trip, other_tag)])

      # The tab's model requires the to-one.
      assert [%{id: ^id, op: :unsync_entity}] = deltas_for(session, [remove_tag(trip, tag)])
    end

    test "keeps a row as a to-one turned into a to-many gets a link the user may not read" do
      {trip, _place} = create_trip()
      tag_id = add_tag(trip).id
      id = trip.id

      session = start_reading_session!([], lens: widened_lens([]))
      await_fill()

      hidden_tag = add_tag(trip, %{open: false})
      added = pair_effect(:add_relationship, trip, hidden_tag)

      deltas = deltas_for(session, [added])

      refute Enum.any?(deltas, &(&1.op == :unsync_entity))
      assert Enum.all?(deltas, &match?(%{data: %{tag_id: ^tag_id}, id: ^id}, &1))

      assert [%{id: ^id, op: :unsync_entity}] =
               deltas_for(session, [update_related(hidden_tag, open: true)])
    end

    test "judges a row again as a linked one of a to-one turned into a to-many turns unreadable" do
      {trip, _place} = create_trip()
      tag = add_tag(trip)
      tag_id = tag.id
      other_tag = add_tag(trip)
      id = trip.id

      session = start_reading_session!([], lens: widened_lens([]))
      assert await_fill() == []

      assert [%{data: %{tag_id: ^tag_id}, id: ^id, op: :put_entity}] =
               deltas_for(session, [update_related(other_tag, open: false)])

      # The tab's model requires the to-one.
      assert [%{id: ^id, op: :unsync_entity}] =
               deltas_for(session, [update_related(tag, open: false)])
    end

    test "patches a row with the link an old client moved its to-one to" do
      {trip, _place} = create_trip()
      tag = add_tag(trip)
      id = trip.id

      session = start_reading_session!([], lens: widened_lens([]))
      await_fill()

      # What its write of the reference is turned into.
      removed = remove_tag(trip, tag)
      other_tag = add_tag(trip)
      added = pair_effect(:add_relationship, trip, other_tag)

      assert [%{data: data, id: ^id, op: :patch_entity}] = deltas_for(session, [removed, added])
      assert data.tag_id == other_tag.id
      refute is_map_key(data[:"$revisions"], :tag_id)
    end

    test "patches a row as the row two references away changes" do
      region = create_related(RelatedRegion, %{name: "Lazio"})
      create_trip(%{region_id: region.id})

      session = start_reading_session!([region_member()])
      assert [%{data: %{region: "Lazio"}}] = await_fill()

      assert [%{data: %{region: "Roma"}, op: :patch_entity}] =
               deltas_for(session, [update_related(region, name: "Roma")])
    end

    test "patches the rows a row pointing at them comes to and leaves" do
      {trip, _place} = create_trip()
      {other_trip, _other_place} = create_trip()

      session = start_reading_session!([item_count_member()])
      await_fill()

      item = create_related(RelatedItem, %{trip_id: trip.id})
      created = live_effect(:create, RelatedItem, item.id, %{"trip_id" => trip.id})

      assert [%{data: %{item_count: 1}, op: :patch_entity}] = deltas_for(session, [created])

      DB.update!(RelatedItem, item.id, trip_id: other_trip.id)

      data = %{"trip_id" => other_trip.id}
      effect = live_effect(:update, RelatedItem, item.id, data)
      moved = %{effect | old_data: %{"trip_id" => trip.id}}

      counts =
        session
        |> deltas_for([moved])
        |> Enum.map(&{&1.id, &1.data.item_count})
        |> Enum.sort()

      assert counts == Enum.sort([{other_trip.id, 1}, {trip.id, 0}])
    end

    # The load of what the values are read from comes after the batch's own read.
    test "hands over later a row the batch read before it held every value the tab requires" do
      {trip, _place} = create_trip()
      lens = put_in(reading_lens([city_member()]).types[RelatedTrip].required, [:name])

      DB.update!(RelatedTrip, trip.id, name: nil)
      session = start_reading_session!([], lens: lens)
      assert await_fill() == []

      unnamed = DB.read(RelatedTrip, trip.id)
      DB.update!(RelatedTrip, trip.id, name: "trip")

      flush_deltas()
      checked = %{RelatedTrip => PackedIds.pack([trip.id])}
      readable = %{RelatedTrip => %{trip.id => unnamed}}
      send(session, {:live, hand_built_part(checked: checked, readable: readable)})
      await_live(session)

      refute Enum.any?(flush_deltas(), &(&1[:id] == trip.id))

      patch = live_effect(:update, RelatedTrip, trip.id, %{"name" => "trip"})

      assert [%{data: %{city: "Rome", name: "trip"}, op: :put_entity}] =
               deltas_for(session, [patch])
    end

    test "hands the rows of a type read again whole over again when they read a set" do
      {trip, _place} = create_trip()
      id = trip.id

      for {member, handed_over?} <- [{tag_count_member(), true}, {city_member(), false}] do
        session = start_reading_session!([member])
        await_fill()

        send(session, {:live, hand_built_part(whole_types: [RelatedTrip])})
        await_live(session)

        ops = for %{id: told_id, op: op} <- flush_deltas(), do: {told_id, op}
        assert ops == if(handed_over?, do: [{id, :put_entity}], else: [])

        GenServer.stop(session)
        flush_messages()
      end
    end

    test "tells a returning client the values that moved while it was away" do
      {moved_trip, moved_place} = create_trip(%{city: "Bern"})
      {hidden_trip, hidden_place} = create_trip(%{city: "Oslo", open: false})
      {opened_trip, opened_place} = create_trip(%{city: "Rome"})
      {counted_trip, _place} = create_trip(%{city: "Paris"})
      {own_trip, own_place} = create_trip(%{city: "Lyon"})
      tag = add_tag(counted_trip)

      gap = [
        logged(:update, RelatedPlace, moved_place.id, %{"city" => "Bern"}, 101),
        logged(:update, RelatedPlace, hidden_place.id, %{"open" => false}, 102),
        logged(:update, RelatedPlace, opened_place.id, %{"open" => true}, 103),
        logged(:update, RelatedTag, tag.id, %{"open" => true}, 104),
        logged(:update, RelatedTrip, own_trip.id, %{"place_id" => own_place.id}, 105)
      ]

      start_reading_session!([city_member(), tag_count_member()], gap: gap)

      told_deltas =
        for {:sync_deltas, _cursor, deltas, _applied_seq, _final_seq} <- catch_up_frames(),
            delta <- deltas,
            do: delta

      told = Enum.group_by(told_deltas, & &1.id)

      assert List.last(told[moved_trip.id]).data.city == "Bern"
      assert [%{op: :unsync_entity}] = told[hidden_trip.id]
      assert List.last(told[opened_trip.id]).data.city == "Rome"
      assert List.last(told[counted_trip.id]).data.tag_count == 1
      assert List.last(told[own_trip.id]).data.city == "Lyon"
    end

    defp forward_as_old(test_pid) do
      receive do
        message -> send(test_pid, {:old, message})
      end

      forward_as_old(test_pid)
    end

    # The old tab has a client of its own, so what each of the two is told can be told apart.
    test "tells a current tab beside it nothing of the rows reading a changed one" do
      {_trip, place} = create_trip()

      session = start_session!(synced_types: [RelatedTrip])
      await_fill()

      test_pid = self()
      old_client = start_supervised!({Task, fn -> forward_as_old(test_pid) end})

      start_reading_session!([city_member()], client: old_client)
      assert_receive {:old, {:sync_synced, :all, _cursor, _final_seq}}, 1_000

      route([update_related(place, city: "Bern")])

      assert_receive {:old,
                      {:sync_deltas, _cursor, [%{data: %{city: "Bern"}}], _claim, _final_seq}},
                     1_000

      await_live(session)
      assert flush_deltas() == []
    end

    # The function a migration's fn value would be hoisted to. It runs in the session, once the related
    # rows are read.
    defmodule LogSwap do
      @spec run(String.t()) :: String.t()
      def run(name) do
        if name == "swap", do: Process.put(__MODULE__, true)

        name
      end

      @spec swapped? :: boolean
      def swapped?, do: Process.get(__MODULE__, false)
    end

    test "sends nothing read from a log that changed while it was read" do
      {trip, _place} = create_trip()
      swap = %Value{args: [:name], term: {:function, LogSwap, :run, [:name]}}

      session =
        start_reading_session!([city_member(), {:label, :string, [], swap}],
          read_sync_tokens_digest: fn ->
            if LogSwap.swapped?(), do: @other_sync_tokens_digest, else: @sync_tokens_digest
          end
        )

      await_fill()
      ref = Process.monitor(session)

      route([update_related(trip, name: "swap")])

      assert_receive {:DOWN, ^ref, :process, ^session, {:shutdown, :log_changed}}, 1_000
      refute_received {:sync_deltas, _cursor, _deltas, _claim, _final_seq}
    end

    # The related rows are read after the part, so its own number can be too low for them.
    test "names the last entry read after the related rows in a live part's frames" do
      {trip, _place} = create_trip()
      swap = %Value{args: [:name], term: {:function, LogSwap, :run, [:name]}}
      above_every_serial = 9_000_000_000_000

      start_reading_session!([city_member(), {:label, :string, [], swap}],
        outbox: [],
        read_log_head: fn ->
          {@sync_tokens_digest, if(LogSwap.swapped?(), do: above_every_serial, else: 0)}
        end
      )

      await_chunk(~s("scope":"all"))

      route([update_related(trip, name: "swap")])

      assert chunk_payload(await_chunk("swap"))["log_seq"] == above_every_serial
    end

    # What the values are read from can be gone.
    test "reads nothing for a tab through a lens of a model no longer running" do
      {trip, _place} = create_trip()
      session = start_reading_session!([city_member()])
      await_fill()

      :sys.replace_state(session, fn state -> put_in(state.lens.data_model_digest, "0ld") end)
      ref = Process.monitor(session)

      route([update_related(trip, name: "renamed")])

      assert_receive {:DOWN, ^ref, :process, ^session, {:shutdown, :model_held}}, 1_000
      refute_received {:sync_deltas, _cursor, _deltas, _claim, _final_seq}
    end

    # A lens of a model no longer running, giving a trip's tags a value read from an entity type
    # that is gone.
    defp gone_lens do
      rename = %{from: RelatedItem, line: 4, op: :rename_entity_type, to: MyApp.Gone}
      %{types: %{RelatedTrip => entry}} = lens = reading_lens([item_count_member()], [rename])

      %{lens | data_model_digest: "0ld", types: %{RelatedTag => %{entry | old: RelatedTag}}}
    end

    test "fills nothing through a lens of a model no longer running" do
      Process.flag(:trap_exit, true)

      test_pid = self()
      trip = %{RelatedTrip.new() | tags: [RelatedTag.new()]}

      read_fill = fn _type, _actor_user_id, _replica_id, _synced_types ->
        send(test_pid, :fill_read)

        {[trip], nil}
      end

      {:ok, session} =
        Session.start_link(
          client: self(),
          lens: gone_lens(),
          outbox: [raw: true],
          page: @page,
          policy_digest: @policy_digest,
          read_applied_seq: fn _replica_id -> nil end,
          read_edge: fn -> {at_seq(0), @sync_tokens_digest} end,
          read_fill: read_fill,
          read_final: fn -> 0 end,
          read_log_head: fn -> {@sync_tokens_digest, 0} end,
          rebuild_seq: 0,
          synced_types: [RelatedTrip],
          types_digest: @types_digest
        )

      assert_receive {:EXIT, ^session, {:shutdown, :model_held}}, 1_000
      refute_received :fill_read
    end

    # Reading a trip's tags asks what they're given, before anything is told.
    test "reads no type again whole through a lens of a model no longer running" do
      {trip, _place} = create_trip()
      add_tag(trip)

      lens = gone_lens()
      test_pid = self()

      read_fill = fn type, actor_user_id, replica_id, synced_types ->
        send(test_pid, :fill_read)

        read_fill_in_sandbox(type, actor_user_id, replica_id, synced_types)
      end

      session = start_reading_session!([], read_fill: read_fill)
      await_fill()
      assert_received :fill_read

      :sys.replace_state(session, fn state ->
        %{state | lens: lens, synced_types: [RelatedTag, RelatedTrip]}
      end)

      ref = Process.monitor(session)
      send(session, {:live, hand_built_part(whole_types: [RelatedTrip])})

      assert_receive {:DOWN, ^ref, :process, ^session, {:shutdown, :model_held}}, 1_000
      refute_received :fill_read
    end

    test "reads nothing for a returning tab either" do
      # The session waits at the gate until the test watches it.
      stop_supervised!(Gate)
      start_supervised!({Gate, limit: 1})
      Gate.ask()
      assert_receive {:gate, :open}

      # The module doesn't exist, as after a live reload that took the entity type away.
      rename = %{from: RelatedItem, line: 4, op: :rename_entity_type, to: MyApp.Gone}
      lens = %{reading_lens([item_count_member()], [rename]) | data_model_digest: "0ld"}

      test_pid = self()

      read_gap = fn ->
        send(test_pid, :gap_read)

        {:ok, []}
      end

      session = start_reading_session!([], lens: lens, read_gap: read_gap)
      ref = monitor_delivered(session)
      Gate.leave()

      assert_receive {:DOWN, ^ref, :process, ^session, {:shutdown, :model_held}}, 1_000
      refute_received :gap_read
    end
  end

  describe "a session answering lazy queries through a lens" do
    defmodule Orders do
      use Hologram.Component
      use Hologram.DB

      prop :offset, :integer
      prop :order_id, :string
      prop :status, :atom
      prop :title, :string

      derived :by_parent, [LazyOrder], fn order_id ->
        filter(LazyOrder, parent_id != ^order_id)
      end

      derived :by_status, [LazyOrder], fn -> sort(LazyOrder, status) end
      derived :count, :integer, fn -> count(LazyOrder) end

      derived :count_from, :integer, fn status ->
        LazyOrder
        |> filter(status >= ^status)
        |> count()
      end

      derived :first, LazyOrder, fn -> one(sort(LazyOrder, title)) end
      derived :page, [LazyOrder], fn -> take(sort(LazyOrder, title), 2) end

      derived :page_by_status, [LazyOrder], fn offset ->
        LazyOrder
        |> sort(status)
        |> skip(^offset)
        |> take(2)
      end

      derived :sent, [LazyOrder], fn -> filter(LazyOrder, status == :sent) end
      derived :titled, [LazyOrder], fn title -> filter(LazyOrder, title == ^title) end

      derived :with_parent, [LazyOrder], fn title ->
        LazyOrder
        |> filter(title == ^title)
        |> include(parent)
      end

      derived :with_status, [LazyOrder], fn status -> filter(LazyOrder, status == ^status) end

      @impl Component
      def template do
        ~HOLO""
      end
    end

    # What the tab calls the orders. Only the name is read, so the module need not exist.
    @purchase MyApp.Purchase

    setup do
      :persistent_term.put(QueryCacheStub.persistent_term_key(), %{
        permission_checking?: false,
        synced_types: [LazyOrder]
      })

      page_types(%{})

      :ok
    end

    defp ask_old(session, key, field, args \\ []) do
      ask(session, [{:subscribe, key, inspect(Orders), field, args}])
    end

    defp create_order(title, status, parent \\ nil) do
      %{parent_id: parent && parent.id, status: status, title: title}
      |> LazyOrder.new()
      |> DB.create!()
    end

    # The ids of the orders the session takes its client to hold.
    defp held_orders(session) do
      Held.ids(:sys.get_state(session).pot.held, LazyOrder)
    end

    # The key a tab spells, from a term in its own names: the stages refuse ones the model doesn't
    # have.
    defp old_key(fields) do
      fields
      |> old_term()
      |> Carry.spell_query()
    end

    defp old_term(fields) do
      struct!(Query, Keyword.merge([entity: @purchase, sort: [id: :asc]], fields))
    end

    # `parent` was a required `origin`.
    defp origin do
      %{
        kind: :relationship,
        opts: [],
        required?: true,
        stand_in: {:reference, :parent_id},
        type: LazyOrder
      }
    end

    defp page_key, do: old_key(sort: [name: :asc, id: :asc], take: 2)

    defp route_status(order, status) do
      DB.update!(LazyOrder, order.id, status: status)
      data = %{"status" => Atom.to_string(status)}

      route([live_effect(:update, LazyOrder, order.id, data)])
    end

    # The tab's model: the orders were purchases, their `title` was `name`, and their `status` gained
    # `:sent` since, added with the given `sent_opts:`.
    #
    # Given `given:`, the orders' members the tab gets computed values for, with `parent` new since.
    defp start_old_session!(opts \\ []) do
      {lens_opts, session_opts} = Keyword.split(opts, [:given, :sent_opts])
      given = Keyword.get(lens_opts, :given, %{})
      sent_opts = Keyword.get(lens_opts, :sent_opts, [])
      new_members = if given == %{}, do: %{}, else: %{parent: Lens.new_since()}

      ops = [
        %{op: :rename_entity_type, from: @purchase, to: LazyOrder},
        %{op: :rename_attribute, entity_type: LazyOrder, from: :name, to: :title},
        %{
          op: :add_enum_value,
          entity_type: LazyOrder,
          attribute: :status,
          value: :sent,
          opts: sent_opts
        }
      ]

      {:ok, built} = Lens.build(Model.empty(), ops)

      lens =
        update_in(built.types[LazyOrder], &%{&1 | given: given, relationships: new_members})

      resolved = %{Lens.resolve(lens, [LazyOrder]) | data_model_digest: Model.digest()}

      session_opts
      |> Keyword.merge(lens: resolved, synced_types: [LazyOrder])
      |> start_lazy_session!()
    end

    defp titled_key(title), do: old_key(filter: [{:name, :==, title}])

    defp with_parent_key(title) do
      %{include: %{parent: parent_term}} =
        LazyOrder
        |> Stage.include(:parent)
        |> Stage.normalize()

      old_parent_term = parent_term && %{parent_term | entity: @purchase}

      old_key(filter: [{:name, :==, title}], include: %{parent: old_parent_term})
    end

    test "answers a query under the tab's key, with the rows in its names" do
      order = create_order("a", :paid)
      create_order("b", :paid)
      session = start_old_session!()
      key = titled_key("a")

      ask_old(session, key, "titled", ["a"])

      assert {^key, [id], [%{data: data, id: id, op: :put_entity, type: "MyApp.Purchase"}]} =
               await_ready()

      assert id == order.id
      assert %{name: "a", status: "paid"} = data
      refute Map.has_key?(data, :title)
      assert held_orders(session) == [order.id]
    end

    # The tab's LazyOrder was deleted, and a new type took its name.
    test "refuses a query on a deleted type and passes over its presented rows" do
      order = create_order("a", :paid)

      {:ok, built} =
        Lens.build(Model.empty(), [
          %{op: :delete_entity_type, entity_type: LazyOrder, opts: [old_clients_get: []]},
          %{op: :create_entity_type, entity_type: LazyOrder}
        ])

      lens = %{Lens.resolve(built, [LazyOrder]) | data_model_digest: Model.digest()}
      label = Codec.encode_enum_value(LazyOrder)
      key = old_key(entity: LazyOrder, filter: [{:title, :==, "a"}])

      # The new type is served, so only the lens refuses what the tab asks of the old one.
      session = start_session!(lens: lens, synced_types: [LazyOrder])

      assert_receive {:sync_deltas, nil, [%{op: :keep_hashed, type: ^label}], nil, nil}, 1_000
      assert_receive {:sync_synced, {:types, [LazyOrder], _applied_seq}, nil, _final_seq}, 1_000
      assert_receive {:sync_synced, :all, _cursor, _final_seq}, 1_000

      ask_old(session, key, "titled", ["a"])
      assert_receive {:sync_query, {:refused, ^key, :stale}}, 1_000

      assert present(session, %{LazyOrder => [{order.id, nil}]}) == {%{}, []}
      assert held_orders(session) == []

      # A current tab is answered both.
      current = start_lazy_session!(synced_types: [LazyOrder])

      ask_old(current, key, "titled", ["a"])
      id = order.id
      assert {^key, [^id], [%{id: ^id, op: :put_entity}]} = await_ready()

      assert {%{^label => [^id]}, _deltas} = present(current, %{LazyOrder => [{id, nil}]})
      assert held_orders(current) == [id]
    end

    test "answers a query with the values computed for the tab, and no row without them" do
      parent = create_order("a", :paid)
      order = create_order("a", :paid, parent)
      session = start_old_session!(given: %{origin: origin()})
      key = titled_key("a")

      ask_old(session, key, "titled", ["a"])

      assert {^key, [id], [%{data: data, id: id, op: :put_entity}]} = await_ready()
      assert id == order.id
      assert data.origin_id == parent.id
      assert data[:"$revisions"].origin_id == order.__meta__.revisions.parent_id
      refute is_map_key(data, :parent_id)
      assert held_orders(session) == [order.id]
    end

    test "answers a query read again with the values computed for the tab" do
      parent = create_order("parent", :paid)
      session = start_old_session!(given: %{origin: origin()})
      key = titled_key("a")

      ask_old(session, key, "titled", ["a"])
      assert {^key, [], []} = await_ready()

      order = create_order("a", :paid, parent)
      route([live_effect(:create, LazyOrder, order.id, %{"title" => "a"})])

      id = order.id
      assert {^key, [^id], [%{data: data, id: ^id}]} = await_ready()
      assert data.origin_id == parent.id
    end

    test "hands over a presented row with the values computed for the tab" do
      parent = create_order("parent", :paid)
      order = create_order("a", :paid, parent)
      session = start_old_session!(given: %{origin: origin()})
      label = Codec.encode_enum_value(@purchase)

      {held, deltas} = present(session, %{label => [{order.id, nil}, {parent.id, nil}]})

      assert held == %{label => [order.id]}
      assert [%{data: data, op: :put_entity}] = Enum.filter(deltas, &(&1.id == order.id))
      assert data.origin_id == parent.id

      # The parent has no value for what the tab requires.
      assert [%{op: :unsync_entity, type: ^label}] = Enum.filter(deltas, &(&1.id == parent.id))
    end

    # The orders had the title of their parent.
    defp parent_title(opts \\ [optional: true]) do
      related = {:related, {:to_one, :parent}, LazyOrder, %{title: {:field, :title}}}
      origin = %{entity: LazyOrder, line: 3, name: :parent_title, type: :string}

      %{
        kind: :attribute,
        opts: opts,
        required?: opts[:optional] != true,
        stand_in: {:term, {:name, [:parent, :title], :string}, %{parent: related}, origin},
        type: :string
      }
    end

    test "answers a query with the values read from related rows, and patches them as those move" do
      parent = create_order("parent", :paid)
      order = create_order("a", :paid, parent)
      id = order.id
      session = start_old_session!(given: %{parent_title: parent_title()})
      key = titled_key("a")

      ask_old(session, key, "titled", ["a"])

      assert {^key, [^id], [%{data: %{parent_title: "parent"}, id: ^id, op: :put_entity}]} =
               await_ready()

      DB.update!(LazyOrder, parent.id, title: "renamed")
      route([live_effect(:update, LazyOrder, parent.id, %{"title" => "renamed"})])
      await_live(session)

      assert [%{data: data, id: ^id, op: :patch_entity}] = flush_deltas()
      assert data.parent_title == "renamed"
    end

    test "answers a query without the rows giving nil read from related rows" do
      parent = create_order("a", :paid)
      order = create_order("a", :paid, parent)
      id = order.id
      session = start_old_session!(given: %{parent_title: parent_title([])})
      key = titled_key("a")

      ask_old(session, key, "titled", ["a"])

      assert {^key, [^id], [%{data: %{parent_title: "a"}, id: ^id}]} = await_ready()
      assert held_orders(session) == [id]
    end

    # The row's number says nothing of the related one.
    test "tells a presented row whose number the client holds the values read from related rows" do
      parent = create_order("parent", :paid)

      order =
        "a"
        |> create_order(:paid, parent)
        |> stored()

      session = start_old_session!(given: %{parent_title: parent_title()})
      label = Codec.encode_enum_value(@purchase)

      {held, deltas} = present(session, %{label => [{order.id, presented_seq(order)}]})

      assert held == %{label => [order.id]}
      assert [%{data: data, op: :patch_entity}] = deltas
      assert data.parent_title == "parent"
    end

    test "hands the held rows over again when their type is read again whole" do
      parent = create_order("parent", :paid)
      order = create_order("a", :paid, parent)
      session = start_old_session!(given: %{parent_title: parent_title()})

      ask_old(session, titled_key("a"), "titled", ["a"])
      await_ready()

      DB.update!(LazyOrder, parent.id, title: "renamed")
      part = [synced_types: [LazyOrder], whole_types: [LazyOrder]]
      send(session, {:live, hand_built_part(part)})
      await_live(session)

      assert [%{data: data, op: :put_entity}] = Enum.filter(flush_deltas(), &(&1.id == order.id))
      assert data.parent_title == "renamed"
    end

    test "answers a query of one row with the first one the tab can be told about" do
      create_order("a", :sent)
      order = create_order("b", :paid)
      session = start_old_session!()
      key = old_key(cardinality: :one, sort: [name: :asc, id: :asc])

      ask_old(session, key, "first")

      assert {^key, [id], [%{data: %{name: "b"}, id: id}]} = await_ready()
      assert id == order.id
    end

    test "counts without the rows the tab is kept from, after a batch too" do
      order = create_order("a", :paid)
      create_order("b", :paid)
      create_order("c", :sent)
      session = start_old_session!()
      key = old_key(cardinality: :count, sort: [])

      ask_old(session, key, "count")
      assert_receive {:sync_query, {:count, ^key, 2, nil}}, 1_000

      route_status(order, :sent)
      assert_receive {:sync_query, {:count, ^key, 1, nil}}, 1_000
    end

    test "fills a page past the rows the tab is kept from" do
      first = create_order("a", :paid)
      create_order("b", :sent)
      third = create_order("c", :draft)
      session = start_old_session!()
      key = page_key()

      ask_old(session, key, "page")

      assert {^key, ids, _deltas} = await_ready()
      assert ids == [first.id, third.id]
      assert held_orders(session) == Enum.sort(ids)
    end

    test "fills a page with the rows holding a value the tab gets as an older one" do
      first = create_order("a", :draft)
      second = create_order("b", :sent)
      create_order("c", :paid)
      session = start_old_session!(sent_opts: [old_clients_get: :paid])
      key = page_key()

      ask_old(session, key, "page")

      assert {^key, ids, deltas} = await_ready()
      assert ids == [first.id, second.id]

      told =
        deltas
        |> Enum.map(&{&1.op, &1.id, &1.data.status})
        |> Enum.sort()

      assert told ==
               Enum.sort([
                 {:put_entity, first.id, "draft"},
                 {:put_entity, second.id, "paid"}
               ])
    end

    test "counts the rows holding a value the tab gets as an older one, after a batch too" do
      order = create_order("a", :paid)
      create_order("b", :sent)
      session = start_old_session!(sent_opts: [old_clients_get: :paid])
      key = old_key(cardinality: :count, sort: [])

      ask_old(session, key, "count")
      assert_receive {:sync_query, {:count, ^key, 2, nil}}, 1_000

      # The count stands, so it isn't sent again.
      route_status(order, :sent)
      await_live(session)
      refute_received {:sync_query, {:count, ^key, _count, nil}}

      added = create_order("c", :sent)
      route([live_effect(:create, LazyOrder, added.id, %{"title" => "c"})])
      assert_receive {:sync_query, {:count, ^key, 3, nil}}, 1_000
    end

    test "gives the place of a row that takes a value new since to the next one" do
      first = create_order("a", :paid)
      second = create_order("b", :paid)
      third = create_order("c", :paid)
      session = start_old_session!()
      key = page_key()

      ask_old(session, key, "page")
      assert {^key, _ids, _deltas} = await_ready()
      flush_messages()

      route_status(first, :sent)

      assert_receive {:sync_deltas, _cursor, [%{id: dropped_id, op: :unsync_entity}], nil,
                      _final_seq},
                     1_000

      assert dropped_id == first.id

      third_id = third.id
      assert {^key, ids, [%{id: ^third_id, op: :put_entity}]} = await_ready()
      assert ids == [second.id, third.id]
      assert held_orders(session) == Enum.sort(ids)
    end

    test "takes a row out of a set while it has a value new since" do
      order = create_order("a", :paid)
      session = start_old_session!()
      key = titled_key("a")

      ask_old(session, key, "titled", ["a"])
      assert {^key, _ids, _deltas} = await_ready()

      route_status(order, :sent)
      assert_receive {:sync_query, {:ready, ^key, [], _values, nil}}, 1_000
      assert held_orders(session) == []
      flush_messages()

      route_status(order, :draft)

      id = order.id
      assert {^key, [^id], deltas} = await_ready()
      assert Enum.any?(deltas, &match?(%{data: %{status: "draft"}, op: :put_entity}, &1))
    end

    test "hands over a row's target only once the tab can be told about it" do
      parent = create_order("parent", :sent)
      order = create_order("a", :paid, parent)
      session = start_old_session!()
      key = with_parent_key("a")

      ask_old(session, key, "with_parent", ["a"])

      id = order.id
      assert {^key, [^id], [%{id: ^id}]} = await_ready()
      assert held_orders(session) == [id]
      flush_messages()

      route_status(parent, :paid)

      parent_id = parent.id

      assert_receive {:sync_deltas, nil, [%{id: ^parent_id, op: :put_entity}], nil, _final_seq},
                     1_000

      assert held_orders(session) == Enum.sort([id, parent_id])
    end

    test "takes no target it is kept from as held when a batch has the query read again" do
      parent = create_order("parent", :sent)
      session = start_old_session!()
      key = with_parent_key("a")

      ask_old(session, key, "with_parent", ["a"])
      assert {^key, [], []} = await_ready()
      flush_messages()

      order = create_order("a", :paid, parent)
      route([live_effect(:create, LazyOrder, order.id, %{"title" => "a"})])

      id = order.id
      assert {^key, [^id], [%{id: ^id}]} = await_ready()
      assert held_orders(session) == [id]
    end

    # The tab's orders had an `amount`, whose values are the titles spelling a number.
    defp start_amount_session!(opts \\ []) do
      amount = %{
        kind: :attribute,
        opts: [],
        required?: true,
        stand_in: {:cast, :string, :integer, {:field, :title}},
        type: :integer
      }

      start_old_session!([given: %{amount: amount}] ++ opts)
    end

    defp route_title(order, title) do
      DB.update!(LazyOrder, order.id, title: title)

      route([live_effect(:update, LazyOrder, order.id, %{"title" => title})])
    end

    test "fills a page past the rows with no value computed for the tab" do
      first = create_order("1", :paid)
      create_order("1a", :paid)
      third = create_order("2", :paid)
      session = start_amount_session!()
      key = page_key()

      ask_old(session, key, "page")

      assert {^key, ids, deltas} = await_ready()
      assert ids == [first.id, third.id]

      handed_over = Map.new(deltas, &{{&1.op, &1.id}, &1.data[:amount]})

      assert length(deltas) == 2
      assert handed_over === %{{:put_entity, first.id} => 1, {:put_entity, third.id} => 2}

      assert held_orders(session) == Enum.sort(ids)
    end

    test "moves the rows of a page as one turns hidden and servable again" do
      first = create_order("1", :paid)
      second = create_order("2", :paid)
      third = create_order("3", :paid)
      session = start_amount_session!()
      key = page_key()

      ask_old(session, key, "page")
      assert {^key, ids, _deltas} = await_ready()
      assert ids == [first.id, second.id]
      flush_messages()

      first_id = first.id
      third_id = third.id

      route_title(first, "1a")
      assert {^key, ids, handed_over} = await_ready()
      assert ids == [second.id, third.id]
      assert [%{data: %{amount: 3}, id: ^third_id, op: :put_entity}] = handed_over
      assert [%{id: ^first_id, op: :unsync_entity}] = flush_deltas()
      assert held_orders(session) == Enum.sort(ids)

      route_title(first, "1")
      assert {^key, ids, handed_over} = await_ready()
      assert ids == [first.id, second.id]

      assert [%{data: %{amount: 1}, id: ^first_id, op: :put_entity}] =
               Enum.filter(handed_over ++ flush_deltas(), &(&1.id == first_id))

      assert first.id in held_orders(session)
    end

    test "counts without the rows with no value computed for the tab, after a batch too" do
      order = create_order("1", :paid)
      create_order("2", :paid)
      create_order("a", :paid)
      session = start_amount_session!()
      key = old_key(cardinality: :count, sort: [])

      ask_old(session, key, "count")
      assert_receive {:sync_query, {:count, ^key, 2, nil}}, 1_000

      route_title(order, "b")
      assert_receive {:sync_query, {:count, ^key, 1, nil}}, 1_000
    end

    test "takes a row out of a set while it has no value computed for the tab" do
      order = create_order("1", :paid)

      # The tab's `state` has no value for a draft.
      state = %{
        kind: :attribute,
        opts: [values: [:paid]],
        required?: true,
        stand_in: {:labels, %{draft: Lens.new_since()}, {:field, :status}},
        type: :enum
      }

      session = start_old_session!(given: %{state: state})
      key = titled_key("1")

      ask_old(session, key, "titled", ["1"])
      id = order.id
      assert {^key, [^id], _deltas} = await_ready()
      flush_messages()

      route_status(order, :draft)
      assert_receive {:sync_query, {:ready, ^key, [], _values, nil}}, 1_000
      assert held_orders(session) == []
      assert [%{id: ^id, op: :unsync_entity}] = flush_deltas()

      route_status(order, :paid)
      assert {^key, [^id], handed_over} = await_ready()
      assert held_orders(session) == [id]

      assert [%{data: %{name: "1", state: "paid"}, id: ^id, op: :put_entity}] =
               handed_over ++ flush_deltas()
    end

    test "refuses a query whose read past hidden rows goes over a limit" do
      create_order("a", :paid)
      table = "#{Mapper.data_schema()}.#{Map.fetch!(DB.mapping(), LazyOrder).table}"
      title_update = "UPDATE #{table} SET title = repeat('a', $1)"
      {:ok, _result} = Connection.query(title_update, [@max_memory])

      session = start_amount_session!(read_limits: [max_memory: @max_memory])
      key = old_key(cardinality: :count, sort: [])

      log =
        capture_log(fn ->
          ask_old(session, key, "count")
          assert_receive {:sync_query, {:refused, ^key, :raised}}, 10_000
        end)

      assert log =~ "refused a lazy query of the derived field :count of #{inspect(Orders)}"
      assert log =~ "took too much memory"
    end

    test "refuses a query past the number it keeps open" do
      session = start_old_session!(read_query: spied_read())

      for n <- 1..256, do: ask_old(session, titled_key("#{n}"), "titled", ["#{n}"])
      assert map_size(:sys.get_state(session).queries) == 256

      key = page_key()
      ask_old(session, key, "page")
      assert_receive {:sync_query, {:refused, ^key, :limit}}, 1_000
    end

    # The tab's statuses were paid and draft, in that order, and the sent orders are paid ones for it.
    defp start_reordered_session! do
      entry = %{
        attributes: [{:status, :enum, values: [:paid, :draft]}, {:title, :string, []}],
        relationships: [{:parent, LazyOrder, [optional: true]}],
        roles: [],
        uniques: []
      }

      ops = [
        %{
          op: :add_enum_value,
          entity_type: LazyOrder,
          attribute: :status,
          value: :sent,
          opts: [old_clients_get: :paid]
        },
        %{
          op: :reorder_enum_values,
          entity_type: LazyOrder,
          attribute: :status,
          values: [:draft, :paid, :sent]
        }
      ]

      {:ok, lens} = Lens.build(%{Model.empty() | entity_types: %{LazyOrder => entry}}, ops)
      resolved = %{Lens.resolve(lens, [LazyOrder]) | data_model_digest: Model.digest()}

      start_lazy_session!(lens: resolved, synced_types: [LazyOrder])
    end

    # The ids of the given orders as the tab sorts them: the ones it has as paid first, then by id.
    defp ids_by_status(orders) do
      orders
      |> Enum.sort_by(&{&1.status == :draft, &1.id})
      |> Enum.map(& &1.id)
    end

    test "answers a query by a value another one goes out as with the rows of both" do
      paid = create_order("a", :paid)
      sent = create_order("b", :sent)
      create_order("c", :draft)
      session = start_old_session!(sent_opts: [old_clients_get: :paid])
      key = old_key(filter: [{:status, :==, :paid}])

      ask_old(session, key, "with_status", [:paid])

      assert {^key, ids, deltas} = await_ready()
      assert Enum.sort(ids) == Enum.sort([paid.id, sent.id])
      assert Enum.map(deltas, & &1.data.status) == ["paid", "paid"]
      assert held_orders(session) == Enum.sort(ids)
    end

    test "reads a query by a value another one goes out as again after a write" do
      order = create_order("a", :draft)
      id = order.id
      session = start_old_session!(sent_opts: [old_clients_get: :paid])
      key = old_key(filter: [{:status, :==, :paid}])

      ask_old(session, key, "with_status", [:paid])
      assert {^key, [], []} = await_ready()

      route_status(order, :sent)
      assert {^key, [^id], deltas} = await_ready()
      assert [%{data: %{status: "paid"}, id: ^id}] = deltas

      # It still answers, so a word of the query would only say the same.
      route_status(order, :paid)
      await_live(session)
      assert held_orders(session) == [id]

      flush_messages()
      route_status(order, :draft)
      assert_receive {:sync_query, {:ready, ^key, [], _values, nil}}, 1_000
    end

    test "pages through the rows in the tab's order, missing and repeating none" do
      orders =
        for {status, index} <- Enum.with_index([:draft, :sent, :paid, :sent, :draft, :paid]) do
          create_order("#{index}", status)
        end

      session = start_reordered_session!()

      ids =
        Enum.flat_map([0, 2, 4], fn offset ->
          key =
            old_key(entity: LazyOrder, skip: offset, sort: [status: :asc, id: :asc], take: 2)

          ask_old(session, key, "page_by_status", [offset])
          assert {^key, ids, _deltas} = await_ready()

          ids
        end)

      assert ids == ids_by_status(orders)
    end

    test "counts the rows from a value on in the tab's order" do
      for {status, index} <- Enum.with_index([:draft, :sent, :paid, :sent]) do
        create_order("#{index}", status)
      end

      session = start_reordered_session!()

      for {status, count} <- [draft: 1, paid: 4] do
        key =
          old_key(
            cardinality: :count,
            entity: LazyOrder,
            filter: [{:status, :>=, status}],
            sort: []
          )

        ask_old(session, key, "count_from", [status])
        assert_receive {:sync_query, {:count, ^key, ^count, nil}}, 1_000
      end
    end

    test "reads a set sorted in the tab's order again after a write" do
      orders = for title <- ["a", "b", "c"], do: create_order(title, :draft)

      # Ids made in one millisecond are in no order, and the row has to be last for the write to move it.
      last = Enum.max_by(orders, & &1.id)
      others = List.delete(orders, last)

      session = start_reordered_session!()
      key = old_key(entity: LazyOrder, sort: [status: :asc, id: :asc])

      ask_old(session, key, "by_status")
      assert {^key, ids, _deltas} = await_ready()
      assert ids == ids_by_status(orders)
      flush_messages()

      route_status(last, :sent)
      assert {^key, ids, _deltas} = await_ready()
      assert ids == ids_by_status([%{last | status: :sent} | others])
      assert hd(ids) == last.id
    end

    test "refuses a query naming something new since" do
      session = start_old_session!(read_query: spied_read())
      key = old_key(filter: [{:status, :==, :sent}])

      ask_old(session, key, "sent")

      assert_receive {:sync_query, {:refused, ^key, :stale}}, 1_000
      refute_received {:read_query, _read_term}
      assert :sys.get_state(session).queries == %{}
    end

    # The tab's `title` was deleted and another added in its place, so the tab reads its own one by
    # the name.
    test "refuses a query naming a member added in a deleted one's place" do
      entry = %{
        attributes: [{:title, :string, []}],
        relationships: [],
        roles: [],
        uniques: []
      }

      model = %{Model.empty() | entity_types: %{LazyOrder => entry}}

      ops = [
        %{
          op: :delete_attribute,
          entity_type: LazyOrder,
          line: 3,
          name: :title,
          opts: [old_clients_get: "none"]
        },
        %{op: :add_attribute, entity_type: LazyOrder, name: :title, type: :string, opts: []}
      ]

      key = old_key(entity: LazyOrder, filter: [{:title, :==, "a"}])

      start = fn ops ->
        {:ok, lens} = Lens.build(model, ops)
        resolved = %{Lens.resolve(lens, [LazyOrder]) | data_model_digest: Model.digest()}

        start_lazy_session!(lens: resolved, read_query: spied_read(), synced_types: [LazyOrder])
      end

      # A tab whose `title` is the current one.
      ask_old(start.([]), key, "titled", ["a"])
      assert_receive {:read_query, _read_term}, 1_000
      flush_messages()

      ask_old(start.(ops), key, "titled", ["a"])

      assert_receive {:sync_query, {:refused, ^key, :stale}}, 1_000
      refute_received {:read_query, _read_term}
    end

    # The tab's orders had a required `parent` and a `title` of the given type.
    defp start_reshaped_session!(title_type, ops, opts \\ []) do
      entry = %{
        attributes: [{:title, title_type, []}],
        relationships: [{:parent, LazyOrder, []}],
        roles: [],
        uniques: []
      }

      model = %{Model.empty() | entity_types: %{LazyOrder => entry}}
      {:ok, lens} = Lens.build(model, ops)
      resolved = %{Lens.resolve(lens, [LazyOrder]) | data_model_digest: Model.digest()}

      start_lazy_session!([lens: resolved, synced_types: [LazyOrder]] ++ opts)
    end

    defp parent_optional(changes \\ []) do
      %{
        op: :update_relationship,
        changes: [{:optional, true} | changes],
        entity_type: LazyOrder,
        line: 3,
        name: :parent
      }
    end

    test "refuses a query filtering or sorting on a retyped member" do
      op = %{
        op: :update_attribute,
        changes: [type: :string],
        entity_type: LazyOrder,
        line: 3,
        name: :title
      }

      session = start_reshaped_session!(:integer, [op], read_query: spied_read())

      # The current function can't compare a string with the number the tab has.
      for {field, args, fields, reason} <- [
            {"titled", [5], [filter: [{:title, :==, 5}]], :raised},
            {"titled", ["5"], [filter: [{:title, :==, "5"}]], :stale},
            {"page", [], [sort: [title: :asc, id: :asc], take: 2], :stale}
          ] do
        key = old_key([entity: LazyOrder] ++ fields)
        ask_old(session, key, field, args)

        assert_receive {:sync_query, {:refused, ^key, ^reason}}, 1_000
      end

      refute_received {:read_query, _read_term}
    end

    test "answers a query on a member turned optional without the rows holding nil" do
      parent = create_order("a", :paid)
      order = create_order("b", :paid, parent)
      session = start_reshaped_session!(:string, [parent_optional()])
      key = old_key(entity: LazyOrder, filter: [{:parent_id, :!=, order.id}])

      ask_old(session, key, "by_parent", [order.id])

      assert {^key, [id], [%{data: data, id: id, op: :put_entity}]} = await_ready()
      assert id == order.id
      assert data.parent_id == parent.id
      assert held_orders(session) == [order.id]
    end

    test "refuses a query on a member turned optional with a value in place of nil" do
      parent = create_order("a", :paid)

      op = parent_optional(old_clients_get: parent.id)
      session = start_reshaped_session!(:string, [op], read_query: spied_read())

      key = old_key(entity: LazyOrder, filter: [{:parent_id, :!=, parent.id}])

      ask_old(session, key, "by_parent", [parent.id])

      assert_receive {:sync_query, {:refused, ^key, :stale}}, 1_000
      refute_received {:read_query, _read_term}
    end

    test "refuses a key in the current names" do
      session = start_old_session!(read_query: spied_read())
      query = Stage.filter(LazyOrder, title: "a")
      key = key(query)

      ask_old(session, key, "titled", ["a"])

      assert_receive {:sync_query, {:refused, ^key, :stale}}, 1_000
      refute_received {:read_query, _read_term}
    end
  end

  describe "how far the log went when the rows were read" do
    setup do
      page_types(%{})

      :ok
    end

    # A read of the log's head that finds its last entry at the seq the given counter holds.
    defp read_log_head(last_seq) do
      fn -> {@sync_tokens_digest, :atomics.get(last_seq, 1)} end
    end

    defp last_seq(seq) do
      last_seq = :atomics.new(1, [])
      :atomics.put(last_seq, 1, seq)

      last_seq
    end

    test "names the last entry read after a fill's rows in their frames" do
      create("first")
      last_seq = last_seq(500)

      start_session!(
        outbox: [],
        read_fill: fn entity_type, actor_user_id, replica_id, synced_types ->
          read = read_fill_in_sandbox(entity_type, actor_user_id, replica_id, synced_types)

          # An entry is logged while the type is read.
          if entity_type == Module2, do: :atomics.put(last_seq, 1, 501)

          read
        end,
        read_log_head: read_log_head(last_seq),
        synced_types: [Module2]
      )

      assert {[%{"deltas" => %{"put_entity" => _rows}, "log_seq" => 501}], _markers} =
               told_chunks()
    end

    # A frame's verdicts are read as it's built, after the rows.
    test "names the last entry read after each frame's verdicts in it" do
      verdict_rows(%{})

      %{public: true}
      |> PolicyProject.new()
      |> DB.create!()

      put_sync_limits(rows_per_frame: 1)
      last_seq = last_seq(500)

      start_session!(
        outbox: [],
        read_log_head: fn -> {@sync_tokens_digest, :atomics.add_get(last_seq, 1, 1)} end,
        synced_types: [PolicyProject]
      )

      assert {deltas, _markers} = told_chunks()

      seqs = for %{"deltas" => %{"put_entity" => _rows}, "log_seq" => seq} <- deltas, do: seq
      assert Enum.sort(seqs) == [501, 502]
    end

    test "names the last entry read after a type read again whole in its frames" do
      last_seq = last_seq(500)

      session =
        start_session!(
          outbox: [],
          read_fill: fn entity_type, actor_user_id, replica_id, synced_types ->
            read = read_fill_in_sandbox(entity_type, actor_user_id, replica_id, synced_types)
            :atomics.add(last_seq, 1, 1)

            read
          end,
          read_log_head: read_log_head(last_seq),
          synced_types: [Module2]
        )

      told_chunks()
      create("arrived")

      part = hand_built_part(log_seq: 400, synced_types: [Module2], whole_types: [Module2])
      send(session, {:live, part})

      assert chunk_payload(await_chunk("put_entity"))["log_seq"] == 502
    end

    test "names the last entry read with a live part in its frames" do
      session =
        start_session!(
          outbox: [],
          read_log_head: read_log_head(last_seq(500)),
          synced_types: [Module2]
        )

      told_chunks()

      row = DB.read(Module2, create("arrived").id)

      part =
        hand_built_part(
          checked: %{Module2 => PackedIds.pack([row.id])},
          log_seq: 700,
          readable: %{Module2 => %{row.id => row}},
          synced_types: [Module2]
        )

      send(session, {:live, part})

      assert chunk_payload(await_chunk("put_entity"))["log_seq"] == 700
    end

    test "names the last entry read after a chunk of the gap in its frames" do
      renamed = create("renamed")
      last_seq = last_seq(500)
      read_part = read_part_in_sandbox()

      start_session!(
        gap: [logged(:update, Module2, renamed.id, %{"c" => "renamed"}, 301)],
        outbox: [],
        read_log_head: read_log_head(last_seq),
        read_part: fn effects, actor_user_id, edges, synced_types, place, overtaken_above ->
          part = read_part.(effects, actor_user_id, edges, synced_types, place, overtaken_above)
          :atomics.put(last_seq, 1, 501)

          %{part | log_seq: 400}
        end,
        synced_types: [Module2]
      )

      assert chunk_payload(await_chunk("put_entity"))["log_seq"] == 501
    end

    test "names the last entry read after a lazy query in the frames handing its rows over" do
      catalog("shoes")
      last_seq = last_seq(500)

      session =
        start_session!(
          outbox: [],
          read_log_head: read_log_head(last_seq),
          read_query: fn read_term, actor_user_id, replica_id ->
            result = Subscription.read_now(read_term, actor_user_id, replica_id)
            :atomics.put(last_seq, 1, 501)

            result
          end,
          synced_types: [LazyModule]
        )

      await_chunk(~s("scope":"all"))

      ask(session, [subscribe(LazyModule, "all")])

      assert chunk_payload(await_chunk("put_entity"))["log_seq"] == 501
    end

    test "names the last entry read after the rows a client presents in the answer" do
      row = catalog("shoes")
      last_seq = last_seq(500)

      session =
        start_session!(
          outbox: [],
          read_log_head: read_log_head(last_seq),
          read_held_rows: fn entity_type, ids, actor_user_id, replica_id, types ->
            read = Fill.read_held_rows_now(entity_type, ids, actor_user_id, replica_id, types)
            :atomics.put(last_seq, 1, 501)

            read
          end,
          synced_types: [LazyModule]
        )

      await_chunk(~s("scope":"all"))

      ask(session, [{:hold, %{LazyModule => [{row.id, nil}]}}])

      assert chunk_payload(await_chunk(~s("scope":"held")))["log_seq"] == 501
    end

    test "reads the log's last entry from the database unless given another way" do
      create("first")
      {sync_tokens_digest, last_seq} = Oplog.head()
      test_pid = self()

      # Started here, as the helper gives every session a read of its own.
      start_supervised!(
        {Session,
         client: self(),
         final_checked: fn -> true end,
         page: @page,
         policy_digest: @policy_digest,
         read_edge: fn ->
           allow_into_sandbox(self(), test_pid)

           {at_seq(0), sync_tokens_digest}
         end,
         read_fill: fn entity_type, actor_user_id, replica_id, synced_types ->
           Process.flag(:trap_exit, true)
           allow_into_sandbox(self(), test_pid)
           read_in_sandbox()

           read_fill_in_sandbox(entity_type, actor_user_id, replica_id, synced_types)
         end,
         read_final: fn -> 0 end,
         rebuild_seq: 0,
         synced_types: [Module2],
         types_digest: @types_digest}
      )

      assert {[%{"log_seq" => ^last_seq}], _markers} = told_chunks()
    end
  end

  describe "how far the numbers are final" do
    # Mid-type the client holds only part of what a number would vouch for, so the rows say
    # nothing of it, and each type's marker and the fill's end say the edge.
    test "dates a fill's markers by the edge and its rows by nothing" do
      create("filled")
      page_types(%{@page => [Module2]})

      start_session!(edge: 200)

      frames = frames_through_all()

      rows =
        Enum.find_index(frames, fn frame ->
          match?({:sync_deltas, nil, [%{op: :put_entity} | _rows], _applied_seq, nil}, frame)
        end)

      marker =
        Enum.find_index(frames, fn frame ->
          match?({:sync_synced, {:types, [Module2], _applied_seq}, nil, 200}, frame)
        end)

      assert is_integer(rows) and is_integer(marker) and rows < marker

      assert frames
             |> Enum.take(marker)
             |> Enum.all?(&match?({:sync_deltas, _cursor, _deltas, _applied_seq, nil}, &1))

      type_finals =
        for {:sync_synced, {:types, _types, _applied_seq}, _cursor, final_seq} <- frames,
            do: final_seq

      assert type_finals != []
      assert Enum.all?(type_finals, &(&1 == 200))

      assert {:sync_synced, :all, _cursor, 200} = List.last(frames)
    end

    # The chunks and markers the session sends, in the order it sent them, through the fill's end.
    defp frames_through_all(frames \\ []) do
      receive do
        {:sync_deltas, _cursor, _deltas, _applied_seq, _final_seq} = frame ->
          frames_through_all([frame | frames])

        {:sync_synced, :all, _cursor, _final_seq} = frame ->
          Enum.reverse([frame | frames])

        {:sync_synced, _scope, _cursor, _final_seq} = frame ->
          frames_through_all([frame | frames])
      after
        1_000 -> flunk("the session never ended the fill")
      end
    end

    # A round publishes its limit before it lists the sessions to tell, so one joining after the
    # list reads it as it joins - every save at or below it ended before the fill read anything. It
    # is read once the session is registered and has read the edge, and the place stays the edge's,
    # so the round that listed the session, read from the edge, is still told.
    test "dates a fill's markers by the published limit when it is above the edge" do
      create("filled")
      page_types(%{@page => [Module2]})

      start_session!(ordered_reads(200, 209))

      assert_receive {:final_read, true, true}
      assert_receive {:data_read, final_read_first?}
      assert final_read_first?
      assert_receive {:sync_synced, {:types, [Module2], _applied_seq}, nil, 209}
      assert_receive {:sync_synced, :all, cursor, 209}

      assert {:ok, {200, _transaction_id, _at}, _sync_tokens_digest, _policy_digest,
              _types_digest, _rebuild_seq} =
               Cursor.decode(cursor)

      assert_told_from_edge(200, 209)
    end

    # The client holds what the limit vouches for only once the gap is told, so the chunks don't
    # claim it and the marker does.
    test "dates a catch-up's end by the published limit when it is above the edge" do
      renamed = create("renamed")
      gap = [logged(:update, Module2, renamed.id, %{"c" => "renamed"}, 301)]

      start_session!([gap: gap] ++ ordered_reads(300, 309))

      assert_receive {:final_read, true, true}
      assert_receive {:data_read, final_read_first?}
      assert final_read_first?

      assert [
               {:sync_deltas, _cursor, [%{id: _id}], _seq, 300},
               {:sync_synced, :all, _all_cursor, 309}
             ] = frames_through_all()

      assert_told_from_edge(300, 309)
    end

    test "tells how far they are on a batch's last frame alone" do
      page_types(%{})

      start_session!([])
      await_fill()

      put_sync_limits(rows_per_frame: 1)
      first = create("first")
      second = create("second")
      seq = Oplog.last_serial() + 1

      route(
        [
          live_effect(:create, Module2, first.id, %{"a" => true, "c" => "first"}),
          live_effect(:create, Module2, second.id, %{"a" => true, "c" => "second"})
        ],
        seq
      )

      assert_receive {:sync_deltas, first_cursor, [%{id: first_id}], _first_applied, first_final}
      assert_receive {:sync_deltas, cursor, [%{id: second_id}], nil, final_seq}

      assert Enum.sort([first_id, second_id]) == Enum.sort([first.id, second.id])
      assert {first_cursor, first_final} == {nil, nil}
      assert {cursor, final_seq} == {cursor_at(seq), seq}
    end

    test "tells how far they are in a frame of their own when a batch has nothing for the client" do
      page_types(%{})

      start_session!([])
      await_fill()

      hidden =
        %{public: false}
        |> PolicyModule1.new()
        |> DB.create!()

      seq = Oplog.last_serial() + 1

      route([live_effect(:create, PolicyModule1, hidden.id, %{"public" => false})], seq)

      assert_receive {:sync_deltas, cursor, [], nil, ^seq}
      assert cursor == cursor_at(seq)
    end

    test "sends nothing for a batch with nothing for the client when they are final no further" do
      page_types(%{})

      session = start_session!([])
      await_fill()

      hidden =
        %{public: false}
        |> PolicyModule1.new()
        |> DB.create!()

      seq = Oplog.last_serial() + 1
      effect = live_effect(:create, PolicyModule1, hidden.id, %{"public" => false})

      route([effect], seq)
      assert_receive {:sync_deltas, _cursor, [], nil, ^seq}

      route([effect], seq)
      await_live(session)
      refute_received {:sync_deltas, _cursor, _deltas, _applied_seq, _final_seq}
    end

    test "tells how far they are when the limit moves with nothing to read" do
      page_types(%{})

      session = start_session!(edge: 200)
      assert_receive {:sync_synced, :all, _cursor, 200}

      send(session, {:final, 250})

      assert_receive {:sync_deltas, nil, [], nil, 250}
    end

    test "tells nothing when the limit moves no further than the client was told" do
      page_types(%{})

      session = start_session!(edge: 200)
      assert_receive {:sync_synced, :all, _cursor, 200}

      send(session, {:final, 200})
      send(session, {:final, 150})
      await_live(session)

      refute_received {:sync_deltas, _cursor, _deltas, _applied_seq, _final_seq}
    end

    test "tells nothing once cut" do
      page_types(%{})

      session = start_session!(edge: 200)
      assert_receive {:sync_synced, :all, _cursor, 200}

      :sys.replace_state(session, &%{&1 | cut: {:shutdown, :test}})
      send(session, {:final, 250})

      assert %{final_seq: 200} = :sys.get_state(session)
      refute_received {:sync_deltas, _cursor, _deltas, _applied_seq, _final_seq}
    end

    # The client lands its own create once the server's row reaches it, and has to tell it apart
    # from a row someone else's batch created under the same id.
    test "marks a row the client's own batch created as its own" do
      page_types(%{})

      start_session!(replica_id: @replica_id)
      await_fill()

      task = create("created")

      route([
        live_effect(
          :create,
          Module2,
          task.id,
          %{"a" => true, "c" => "created"},
          ref(@replica_id, 4)
        )
      ])

      assert_receive {:sync_deltas, _cursor, [%{data: data, op: :put_entity}], 4, _final_seq}
      assert data[:"$own"] == true
    end

    test "marks no row another replica's batch created" do
      page_types(%{})

      start_session!(replica_id: @replica_id)
      await_fill()

      task = create("created")
      another_replica_id = "0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e10"

      route([
        live_effect(
          :create,
          Module2,
          task.id,
          %{"a" => true, "c" => "created"},
          ref(another_replica_id, 4)
        )
      ])

      assert_receive {:sync_deltas, _cursor, [%{data: data, op: :put_entity}], nil, _final_seq}
      refute Map.has_key?(data, :"$own")
    end
  end

  describe "handle :live - sets" do
    setup do
      :persistent_term.put(QueryCacheStub.persistent_term_key(), %{
        permission_checking?: false,
        synced_types: [PolicyLabel, PolicyProject]
      })

      project =
        %{public: true}
        |> PolicyProject.new()
        |> DB.create!()

      %{project: project}
    end

    # The label type declares no read rule, so its rows reach no client - which is what a row the
    # project's set names, gone or hidden by the time its own type is read, looks like to the
    # session.
    test "tells the removal of a pair naming a row its set named and the client never got", %{
      project: project
    } do
      page_types(%{})
      never_sent_id = Entity.generate_id()

      read_fill = fn entity_type, actor_user_id, replica_id, synced_types ->
        {rows, applied_seq} =
          read_fill_in_sandbox(entity_type, actor_user_id, replica_id, synced_types)

        named = Enum.map(rows, &%{&1 | labels: [%PolicyLabel{id: never_sent_id}]})

        {if(entity_type == PolicyProject, do: named, else: rows), applied_seq}
      end

      start_session!(read_fill: read_fill)
      await_fill()

      data = %{"relationship" => "labels", "target_id" => never_sent_id}
      route([live_effect(:delete_relationship, PolicyProject, project.id, data)])

      assert_receive {:sync_deltas, _cursor, deltas, _applied_seq, _final_seq}

      assert deltas == [
               %{
                 data: %{relationship: "labels", target_id: never_sent_id},
                 id: project.id,
                 op: :unsync_relationship,
                 type: "Hologram.Test.Fixtures.Policy.Module17"
               }
             ]
    end

    # A batch whose transactions the fill's reads may have seen part of, so a row it made readable
    # can be held while the rows read before it name nothing of it.
    test "hands over whole the rows of a batch below the fill's edge", %{project: project} do
      page_types(%{})

      start_session!([])
      await_fill()

      other =
        %{public: true}
        |> PolicyProject.new()
        |> DB.create!()

      DB.update!(PolicyProject, project.id, name: "renamed")

      route(
        [
          live_effect(:create, PolicyProject, other.id, %{"public" => true}),
          live_effect(:update, PolicyProject, project.id, %{"name" => "renamed"})
        ],
        1
      )

      assert_receive {:sync_deltas, _cursor, deltas, _applied_seq, _final_seq}

      told =
        deltas
        |> Enum.map(&{&1.op, &1.id})
        |> Enum.sort()

      assert told == Enum.sort([{:put_entity, project.id}, {:put_entity, other.id}])
    end
  end

  describe "handle :live - rows a fill's sets named and never sent" do
    setup do
      :persistent_term.put(QueryCacheStub.persistent_term_key(), %{
        permission_checking?: false,
        synced_types: [PolicyTask, PolicyTag]
      })

      page_types(%{})

      :ok
    end

    # A tag is readable while any of its tasks is open, and every task is readable.
    defp task(subject) do
      %{subject: subject}
      |> PolicyTask.new()
      |> DB.create!()
    end

    defp tag(tasks) do
      tag =
        %{name: "tag"}
        |> PolicyTag.new()
        |> DB.create!()

      for task <- tasks do
        :ok = EntityOperations.add_relationship(PolicyTask, task.id, :tags, tag.id)
      end

      tag
    end

    # A fill that stops before reading the given type until the test, having written what lands
    # between the two reads in its own process, says to go on: run inside the session, the write
    # would find a transaction already started.
    defp read_fill_pausing_before(paused_type) do
      test_pid = self()

      fn entity_type, actor_user_id, replica_id, synced_types ->
        if entity_type == paused_type do
          send(test_pid, {:between, self()})

          receive do
            :go -> :ok
          end
        end

        read_fill_in_sandbox(entity_type, actor_user_id, replica_id, synced_types)
      end
    end

    defp between_reads(write) do
      assert_receive {:between, reader}, 1_000

      result = write.()
      send(reader, :go)

      result
    end

    # The frames up to the one saying the client holds everything, in the order they arrive.
    defp fill_frames(acc \\ []) do
      receive do
        {:sync_synced, :all, _cursor, _final_seq} ->
          Enum.reverse(acc)

        {:sync_deltas, _cursor, _deltas, _applied_seq, _final_seq} = frame ->
          fill_frames([frame | acc])

        {:sync_synced, _scope, _cursor, _final_seq} ->
          fill_frames(acc)
      after
        1_000 -> flunk("the client was never told it holds everything")
      end
    end

    # The deltas of every frame that arrives until none has for a while.
    defp names?(deltas, id), do: inspect(deltas, limit: :infinity) =~ id

    defp subject_update(task, subject) do
      live_effect(:update, PolicyTask, task.id, %{"subject" => subject})
    end

    test "drops by id a row a set read first named and its type's read left out" do
      closed = task("closed")
      open = task("open")
      tag = tag([closed, open])

      session =
        start_session!(
          applied_seq: 7,
          read_fill: read_fill_pausing_before(PolicyTag),
          replica_id: @replica_id
        )

      between_reads(fn -> DB.update!(PolicyTask, open.id, subject: "closed") end)

      frames = fill_frames()

      assert List.last(frames) ==
               {:sync_deltas, nil, [Frame.unsync_entity(tag.id, PolicyTag)], nil, nil}

      {row_frames, [_drop_frame]} = Enum.split(frames, -1)
      assert Enum.all?(row_frames, &match?({:sync_deltas, nil, _deltas, 7, nil}, &1))

      route([subject_update(open, "closed")], 1)
      await_live(session)

      refute names?(flush_deltas(), tag.id)
    end

    test "drops by id a row read first that a set read after it names" do
      task = task("closed")
      tag = tag([task])

      session =
        start_session!(
          read_fill: read_fill_pausing_before(PolicyTask),
          synced_types: [PolicyTag, PolicyTask]
        )

      between_reads(fn -> DB.update!(PolicyTask, task.id, subject: "open") end)

      assert List.last(fill_frames()) ==
               {:sync_deltas, nil, [Frame.unsync_entity(tag.id, PolicyTag)], nil, nil}

      DB.update!(PolicyTask, task.id, subject: "closed")

      route([subject_update(task, "open")], 1)
      route([subject_update(task, "closed")], 1)
      await_live(session)

      refute names?(flush_deltas(), tag.id)
    end

    test "hands over whole a dropped row the write between the reads made readable" do
      first = task("closed")
      second = task("closed")
      tag = tag([first, second])

      session =
        start_session!(
          read_fill: read_fill_pausing_before(PolicyTask),
          synced_types: [PolicyTag, PolicyTask]
        )

      between_reads(fn -> DB.update!(PolicyTask, second.id, subject: "open") end)

      assert List.last(fill_frames()) ==
               {:sync_deltas, nil, [Frame.unsync_entity(tag.id, PolicyTag)], nil, nil}

      route([subject_update(second, "open")], 1)
      await_live(session)

      deltas = flush_deltas()

      assert [%{data: tag_data}] =
               Enum.filter(deltas, &(&1.op == :put_entity and &1.id == tag.id))

      assert Enum.sort(tag_data.tasks) == Enum.sort([first.id, second.id])

      # The pairs naming the tag are told again: the task the batch moved goes out whole, and the
      # other one's pair on its own.
      assert [%{data: %{tags: [tag_id]}}] =
               Enum.filter(deltas, &(&1.op == :put_entity and &1.id == second.id))

      assert tag_id == tag.id

      assert %{
               data: %{relationship: "tags", target_id: tag.id},
               id: first.id,
               op: :put_relationship,
               type: Codec.encode_enum_value(PolicyTask)
             } in deltas
    end

    test "hands over whole a row the client's own batch created between the reads" do
      task = task("open")

      session =
        start_session!(
          read_fill: read_fill_pausing_before(PolicyTask),
          replica_id: @replica_id,
          synced_types: [PolicyTag, PolicyTask]
        )

      tag = between_reads(fn -> tag([task]) end)

      assert List.last(fill_frames()) ==
               {:sync_deltas, nil, [Frame.unsync_entity(tag.id, PolicyTag)], nil, nil}

      data = %{"relationship" => "tags", "target_id" => tag.id}

      route(
        [
          live_effect(:create, PolicyTag, tag.id, %{"name" => "tag"}, ref(@replica_id, 4)),
          live_effect(:add_relationship, PolicyTask, task.id, data, ref(@replica_id, 4))
        ],
        1
      )

      await_live(session)

      deltas = flush_deltas()

      assert [%{data: tag_data}] =
               Enum.filter(deltas, &(&1.op == :put_entity and &1.id == tag.id))

      assert tag_data.tasks == [task.id]
      assert tag_data[:"$own"] == true

      assert [%{data: task_data}] =
               Enum.filter(deltas, &(&1.op == :put_entity and &1.id == task.id))

      assert task_data.tags == [tag.id]
    end

    test "drops nothing when every row a set names was sent" do
      closed = task("closed")
      open = task("open")
      tag([closed, open])

      start_session!([])

      deltas =
        Enum.flat_map(fill_frames(), fn {:sync_deltas, _cursor, deltas, _seq, _final} ->
          deltas
        end)

      assert Enum.all?(deltas, &(&1.op == :put_entity))
      assert length(deltas) == 3
    end
  end

  describe "handle :live - overtaken" do
    setup do
      :persistent_term.put(QueryCacheStub.persistent_term_key(), %{
        permission_checking?: false,
        synced_types: [Module28, Module29]
      })

      :ok
    end

    # The label goes out whole under batch 8's number, while the pair naming it is filed under the
    # message the client already holds, which the frame doesn't restate - so the pair goes in a
    # frame of its own, under the number the session was told.
    test "tells the pairs under a held row apart from the rows it hands over whole" do
      label =
        %{name: "before"}
        |> Module29.new()
        |> DB.create!()

      message =
        %{body: "hi", position: 1}
        |> Module28.new()
        |> DB.create!()

      :ok = EntityOperations.add_relationship(Module28, message.id, :labels, label.id)
      page_types(%{})

      start_session!(replica_id: @replica_id)
      await_fill()

      DB.update!(Module29, label.id, name: "overtaken")
      batch_seq = Oplog.last_serial() + 1
      overtake(label, batch_seq + 1, 8)

      effect =
        live_effect(:update, Module29, label.id, %{"name" => "after"}, ref(@replica_id, 7))

      route([effect], batch_seq)

      assert_receive {:sync_deltas, rows_cursor, row_deltas, rows_applied, rows_final}
      assert_receive {:sync_deltas, pairs_cursor, pair_deltas, pairs_applied, pairs_final}

      assert Enum.map(row_deltas, &{&1.op, &1.id}) == [{:put_entity, label.id}]

      assert [%{data: data, id: holder_id, op: op}] = pair_deltas
      assert {op, holder_id, data.target_id} == {:put_relationship, message.id, label.id}

      assert {rows_applied, pairs_applied} == {8, 7}

      # The pairs frame is the batch's last, so it alone claims the batch's place and its limit.
      assert {rows_cursor, rows_final} == {nil, nil}
      assert {pairs_cursor, pairs_final} == {cursor_at(batch_seq), batch_seq}
    end

    # The type is read again whole after the batch, and the read holds this client's batch 8,
    # which the session never told - so its frames claim 8, the pair under the held message goes
    # apart under the session's 7, and the session keeps 7.
    test "claims a reread's number in its frames without taking it" do
      message =
        %{body: "hi", position: 1}
        |> Module28.new()
        |> DB.create!()

      page_types(%{})

      read_fill = fn entity_type, actor_user_id, replica_id, synced_types ->
        {rows, read_seq} =
          read_fill_in_sandbox(entity_type, actor_user_id, replica_id, synced_types)

        {rows, if(Process.get(:reread?), do: 8, else: read_seq)}
      end

      session = start_session!(applied_seq: 7, read_fill: read_fill, replica_id: @replica_id)
      await_fill()

      :sys.replace_state(session, fn state ->
        Process.put(:reread?, true)

        state
      end)

      label =
        %{name: "arrived"}
        |> Module29.new()
        |> DB.create!()

      :ok = EntityOperations.add_relationship(Module28, message.id, :labels, label.id)

      seq = Oplog.last_serial() + 1

      part = %{
        checked: %{},
        final_seq: seq,
        log_seq: 0,
        moved: %{},
        overtaking_seqs: %{},
        own_creates: %{},
        own_seqs: %{},
        pair_effects: %{},
        pairs: %{},
        place: at_seq(seq),
        readable: %{},
        synced_types: [Module28, Module29],
        seq_range: {seq, seq},
        verdicts: %{},
        whole_types: [Module29],
        written: %{}
      }

      send(session, {:live, part})

      assert_receive {:sync_deltas, _cursor, [%{id: label_id, op: :put_entity}], 8, _final_seq}
      assert label_id == label.id

      assert_receive {:sync_deltas, _cursor, [%{id: holder_id, op: :put_relationship}], 7,
                      _final_seq}

      assert holder_id == message.id
      assert :sys.get_state(session).applied_seq == 7
    end
  end

  describe "handle :live - verdicts" do
    setup :verdict_rows

    # The pair moves no value of the project, but the set its archive rule reads.
    test "sends the verdicts a batch moved on a held row in a patch naming no value", %{
      locked: locked,
      project: project
    } do
      page_types(%{})

      start_session!([])
      await_fill()

      :ok = EntityOperations.add_relationship(PolicyProject, project.id, :labels, locked.id)

      data = %{"relationship" => "labels", "target_id" => locked.id}
      route([live_effect(:add_relationship, PolicyProject, project.id, data)])

      assert_receive {:sync_deltas, _cursor, deltas, _applied_seq, _final_seq}
      assert deltas == [verdicts_patch(project, false)]
    end

    test "sends nothing when a batch moves what a held row's verdicts read and not the verdicts",
         %{project: project} do
      loose = verdict_label("loose")
      :ok = EntityOperations.add_relationship(PolicyProject, project.id, :labels, loose.id)
      page_types(%{})

      start_session!([])
      await_fill()

      DB.update!(PolicyLabel, loose.id, name: "still loose")
      route([live_effect(:update, PolicyLabel, loose.id, %{"name" => "still loose"})])

      # The frame says only how far the numbers are final.
      assert_receive {:sync_deltas, _cursor, [], nil, _final_seq}
      refute_receive {:sync_deltas, _cursor, _deltas, _applied_seq, _final_seq}, 100
    end

    # The part says the project can't be archived while the database says it can, so what goes out
    # is the part's - read in the batch's recheck - and nothing the session worked out.
    test "sends a held row the verdicts its part carries", %{project: project} do
      page_types(%{})

      session = start_session!([])
      await_fill()

      send(session, {:live, verdicts_part(project, project_verdicts(false))})

      assert_receive {:sync_deltas, _cursor, deltas, _applied_seq, _final_seq}
      assert deltas == [verdicts_patch(project, false)]
    end

    test "marks a row a whole type read again hands over as the client's own when its batch created it" do
      page_types(%{})

      session = start_session!(replica_id: @replica_id)
      await_fill()

      created =
        %{public: true}
        |> PolicyProject.new()
        |> DB.create!()

      part = %{
        whole_type_part()
        | own_creates: %{@replica_id => %{PolicyProject => PackedIds.pack([created.id])}}
      }

      send(session, {:live, part})

      # The part reads no row of the batch, so the frame before drops it by id.
      assert_receive {:sync_deltas, _cursor, [%{op: :put_entity} | _rows] = deltas, _applied_seq,
                      _final_seq}

      assert [%{data: data}] =
               Enum.filter(deltas, &(&1.op == :put_entity and &1.id == created.id))

      assert data[:"$own"] == true
    end

    # Nothing the batch wrote names the project, but a grant on the whole type reads it again, and
    # its labels moved since its verdicts were told.
    test "tells the verdicts a whole type read again moved on a held row", %{
      locked: locked,
      project: project
    } do
      page_types(%{})

      session = start_session!([])
      await_fill()

      :ok = EntityOperations.add_relationship(PolicyProject, project.id, :labels, locked.id)

      send(session, {:live, whole_type_part()})

      assert_receive {:sync_deltas, _cursor, deltas, _applied_seq, _final_seq}
      assert deltas == [verdicts_patch(project, false)]
    end

    # The read holds this client's batch 8, which the session never told. The client takes a patch
    # as a write to its row, so the verdicts go apart under the session's 7, as pairs do.
    test "tells the verdicts a whole type read again moved under the session's own number", %{
      locked: locked,
      project: project
    } do
      page_types(%{})

      read_fill = fn entity_type, actor_user_id, replica_id, synced_types ->
        {rows, read_seq} =
          read_fill_in_sandbox(entity_type, actor_user_id, replica_id, synced_types)

        {rows, if(Process.get(:reread?), do: 8, else: read_seq)}
      end

      session = start_session!(applied_seq: 7, read_fill: read_fill, replica_id: @replica_id)
      await_fill()

      :sys.replace_state(session, fn state ->
        Process.put(:reread?, true)

        state
      end)

      :ok = EntityOperations.add_relationship(PolicyProject, project.id, :labels, locked.id)

      send(session, {:live, whole_type_part()})

      assert_receive {:sync_deltas, _cursor, deltas, 7, _final_seq}
      assert deltas == [verdicts_patch(project, false)]
    end

    test "tells a held row's verdicts a whole type read again moved once", %{
      locked: locked,
      project: project
    } do
      page_types(%{})

      session = start_session!([])
      await_fill()

      :ok = EntityOperations.add_relationship(PolicyProject, project.id, :labels, locked.id)

      send(session, {:live, whole_type_part()})

      assert_receive {:sync_deltas, _cursor, [_patch], _applied_seq, _final_seq}

      send(session, {:live, whole_type_part()})
      await_live(session)

      refute_received {:sync_deltas, _cursor, _deltas, _applied_seq, _final_seq}
    end

    test "tells the verdicts a whole type read again moved in frames of the frame size", %{
      locked: locked,
      project: project
    } do
      put_sync_limits(rows_per_frame: 1)

      other =
        %{public: true}
        |> PolicyProject.new()
        |> DB.create!()

      page_types(%{})

      session = start_session!([])
      await_fill()

      for row <- [project, other] do
        :ok = EntityOperations.add_relationship(PolicyProject, row.id, :labels, locked.id)
      end

      send(session, {:live, whole_type_part()})

      assert_receive {:sync_deltas, first_cursor, [%{id: first_id, op: :patch_entity}], first_seq,
                      _final_seq},
                     1_000

      assert_receive {:sync_deltas, last_cursor, [%{id: last_id, op: :patch_entity}], last_seq,
                      _final_seq},
                     1_000

      # In id order, all under the session's number, and only the batch's last frame carries its
      # place.
      assert [first_id, last_id] == Enum.sort([project.id, other.id])
      assert first_seq == last_seq
      assert first_cursor == nil
      assert last_cursor != nil

      send(session, {:live, whole_type_part()})
      await_live(session)

      refute_received {:sync_deltas, _cursor, _deltas, _applied_seq, _final_seq}
    end

    test "tells nothing of a held row's verdicts a whole type read again left as they were" do
      page_types(%{})

      session = start_session!([])
      await_fill()

      send(session, {:live, whole_type_part()})

      # The frame says only how far the numbers are final.
      assert_receive {:sync_deltas, _cursor, [], nil, _final_seq}
      refute_receive {:sync_deltas, _cursor, _deltas, _applied_seq, _final_seq}, 100
    end

    # Holds the session at its next read of the database's id once armed.
    defp hold_at_sync_tokens_digest(armed) do
      test_pid = self()

      fn ->
        if :atomics.exchange(armed, 1, 0) == 1 do
          send(test_pid, {:at_sync_tokens_digest, self()})

          receive do
            :go_on -> :ok
          end
        end

        @sync_tokens_digest
      end
    end

    # The label goes on as the database's id is read, so verdicts worked out after it would say the
    # project can't be archived.
    defp lock_at_sync_tokens_digest(project, locked) do
      assert_receive {:at_sync_tokens_digest, reader}, 1_000

      :ok = EntityOperations.add_relationship(PolicyProject, project.id, :labels, locked.id)

      send(reader, :go_on)
    end

    test "works out a fill's verdicts before the database's id is read", %{
      locked: locked,
      project: project
    } do
      page_types(%{})
      projects_read = :atomics.new(1, [])

      start_session!(
        read_fill: fn entity_type, actor_user_id, replica_id, synced_types ->
          if entity_type == PolicyProject, do: :atomics.put(projects_read, 1, 1)

          read_fill_in_sandbox(entity_type, actor_user_id, replica_id, synced_types)
        end,
        read_sync_tokens_digest: hold_at_sync_tokens_digest(projects_read)
      )

      lock_at_sync_tokens_digest(project, locked)

      deltas = await_fill()

      assert %{data: data} = Enum.find(deltas, &(&1.op == :put_entity and &1.id == project.id))
      assert data[:"$verdicts"] == project_verdicts(true)
    end

    test "works out the verdicts of a whole type read again before the database's id is read", %{
      locked: locked,
      project: project
    } do
      page_types(%{})
      reread = :atomics.new(1, [])

      session = start_session!(read_sync_tokens_digest: hold_at_sync_tokens_digest(reread))
      await_fill()

      :atomics.put(reread, 1, 1)
      send(session, {:live, whole_type_part()})

      lock_at_sync_tokens_digest(project, locked)

      # The frame says only how far the numbers are final.
      assert_receive {:sync_deltas, _cursor, [], nil, _final_seq}, 1_000
      refute_receive {:sync_deltas, _cursor, _deltas, _applied_seq, _final_seq}, 100
    end

    test "works out the verdicts of a row a whole type read again hands over before the database's id is read",
         %{locked: locked} do
      page_types(%{})
      reread = :atomics.new(1, [])

      session = start_session!(read_sync_tokens_digest: hold_at_sync_tokens_digest(reread))
      await_fill()

      arrived =
        %{public: true}
        |> PolicyProject.new()
        |> DB.create!()

      :atomics.put(reread, 1, 1)
      send(session, {:live, whole_type_part()})

      lock_at_sync_tokens_digest(arrived, locked)

      assert_receive {:sync_deltas, _cursor, [%{data: data, id: id, op: :put_entity}], _seq,
                      _final_seq},
                     1_000

      assert id == arrived.id
      assert data[:"$verdicts"] == project_verdicts(true)
    end

    test "hands a row over with the verdicts its part carries" do
      page_types(%{})

      session = start_session!([])
      await_fill()

      arrived =
        %{public: true}
        |> PolicyProject.new()
        |> DB.create!()

      send(session, {:live, verdicts_part(arrived, project_verdicts(false))})

      assert_receive {:sync_deltas, _cursor, [%{data: data, id: id, op: :put_entity}], _seq,
                      _final_seq}

      assert id == arrived.id
      assert data[:"$verdicts"] == project_verdicts(false)
    end
  end

  describe "handle :live with lazy queries open" do
    alias Hologram.Sync.SessionTest.Catalog
    alias Hologram.Sync.SessionTest.Listing
    alias Hologram.Sync.SessionTest.Stock

    setup do
      :persistent_term.put(QueryCacheStub.persistent_term_key(), %{
        permission_checking?: true,
        synced_types: [LazyModule, Module2]
      })

      page_types(%{})

      :ok
    end

    # A session with the given query open, and nothing it told so far left to read.
    defp start_subscribed!(query, field, args \\ [], opts \\ []) do
      session = start_lazy_session!(opts)

      ask(session, [subscribe(query, field, args)])
      assert_receive {:sync_requests_run, ^session, _size}, 1_000
      assert is_map_key(:sys.get_state(session).queries, key(query))
      flush_messages()

      session
    end

    # Reads as a session does, and tells the test of each read.
    defp watched_read do
      test_pid = self()

      fn read_term, actor_user_id, replica_id ->
        send(test_pid, {:read_query, read_term})

        Subscription.read_now(read_term, actor_user_id, replica_id)
      end
    end

    # Answers each read with the next of the given results, and the last one from then on.
    defp scripted_read(results) do
      {:ok, script} = Agent.start_link(fn -> results end)

      fn _read_term, _actor_user_id, _replica_id ->
        Agent.get_and_update(script, fn
          [last] -> {last, [last]}
          [next | rest] -> {next, rest}
        end)
      end
    end

    defp route_created(row, batch \\ ref(nil, nil)) do
      route([live_effect(:create, LazyModule, row.id, %{"name" => row.name}, batch)])
    end

    defp rename(row, name) do
      DB.update!(LazyModule, row.id, name: name)
      route([live_effect(:update, LazyModule, row.id, %{"name" => name})])
    end

    test "hands over a row that came to answer a query, then says it is ready again" do
      session = start_subscribed!(named("shoes"), "named", ["shoes"])

      row = catalog("shoes")
      route_created(row)

      key = key(named("shoes"))
      id = row.id

      assert {^key, [^id], [%{id: ^id, op: :put_entity}]} = await_ready()
      assert Held.ids(:sys.get_state(session).pot.held, LazyModule) == [id]
    end

    test "tells the batch's place before what the rerun tells" do
      session = start_subscribed!(LazyModule, "all")

      route_created(catalog("shoes"))
      await_live(session)

      {:messages, messages} = Process.info(self(), :messages)

      assert [
               {:sync_deltas, cursor, [], nil, _final_seq},
               {:sync_deltas, nil, [_put], nil, nil},
               {:sync_query, {:ready, _key, _ids, _values, nil}}
             ] = messages

      assert is_binary(cursor)
    end

    test "tells nothing of a row that doesn't answer the query" do
      session = start_subscribed!(named("shoes"), "named", ["shoes"])

      route_created(catalog("hats"))
      await_live(session)

      refute_received {:sync_query, _scope}
      refute_received {:sync_deltas, _cursor, [_delta | _deltas], _applied_seq, _final_seq}
      assert Held.ids(:sys.get_state(session).pot.held, LazyModule) == []
    end

    test "takes a row that stopped answering a query out of its ids, the row still held" do
      row = catalog("shoes")
      session = start_subscribed!(named("shoes"), "named", ["shoes"])

      rename(row, "hats")

      assert_receive {:sync_query, {:ready, _key, [], values, nil}}, 1_000
      assert values == %{}
      assert Held.ids(:sys.get_state(session).pot.held, LazyModule) == [row.id]
    end

    test "takes a deleted row out of a query's ids" do
      row = catalog("shoes")
      kept = catalog("shoes")
      start_subscribed!(named("shoes"), "named", ["shoes"])

      DB.delete!(LazyModule, row.id)
      route([live_effect(:delete, LazyModule, row.id, %{"name" => "shoes"})])

      kept_id = kept.id
      assert_receive {:sync_query, {:ready, _key, [^kept_id], _values, nil}}, 1_000
    end

    test "reads a query of one type and no window only for the batch's rows" do
      row = catalog("shoes")
      opts = [read_query: watched_read()]
      session = start_subscribed!(named("shoes"), "named", ["shoes"], opts)

      rename(row, "hats")
      await_live(session)

      query = named("shoes")

      restricted =
        query
        |> Stage.normalize()
        |> Subscription.restrict([row.id])

      assert_received {:read_query, ^restricted}
      refute_received {:read_query, _read_term}
    end

    test "reads a query in full to place a row that came to answer it" do
      opts = [read_query: watched_read()]
      session = start_subscribed!(named("shoes"), "named", ["shoes"], opts)

      row = catalog("shoes")
      route_created(row)
      await_live(session)

      query = named("shoes")
      full = Stage.normalize(query)
      restricted = Subscription.restrict(full, [row.id])

      assert_received {:read_query, first_read}
      assert_received {:read_query, second_read}
      assert [first_read, second_read] == [restricted, full]

      refute_received {:read_query, _read_term}
    end

    test "reads a query in full when the batch holds too many rows to ask about" do
      opts = [read_query: watched_read()]
      session = start_subscribed!(LazyModule, "all", [], opts)
      ids = for _index <- 1..501, do: LazyModule.new().id

      send(session, {:live, hand_built_part(checked: %{LazyModule => PackedIds.pack(ids)})})
      await_live(session)

      full = Stage.normalize(LazyModule)
      assert_received {:read_query, ^full}
      refute_received {:read_query, _read_term}
    end

    test "reads a query in full after a grant on its whole type" do
      opts = [read_query: watched_read()]
      session = start_subscribed!(LazyModule, "all", [], opts)

      row = catalog("opened")
      send(session, {:live, hand_built_part(whole_types: [LazyModule])})

      id = row.id
      assert_receive {:sync_query, {:ready, _key, [^id], _values, nil}}, 1_000

      full = Stage.normalize(LazyModule)
      assert_received {:read_query, ^full}
      refute_received {:read_query, _read_term}
    end

    test "places a row again when the batch wrote what its query is sorted by" do
      first = catalog("a")
      second = catalog("b")
      start_subscribed!(by_name(), "by_name")

      rename(first, "c")

      ids = [second.id, first.id]
      assert_receive {:sync_query, {:ready, _key, ^ids, _values, nil}}, 1_000
    end

    test "hands over the row that moved into a query's window" do
      first = catalog("a")
      second = catalog("b")
      third = catalog("c")
      session = start_subscribed!(sorted_page(), "page")

      assert Held.ids(:sys.get_state(session).pot.held, LazyModule) ==
               Enum.sort([second.id, third.id])

      rename(first, "d")

      ids = [first.id, third.id]
      first_id = first.id

      assert {_key, ^ids, [%{id: ^first_id, op: :put_entity}]} = await_ready()
    end

    test "says a query of one row is ready with the row that took its place" do
      catalog("a")
      start_subscribed!(latest(), "latest")

      row = catalog("b")
      route_created(row)

      id = row.id
      assert_receive {:sync_query, {:ready, _key, [^id], _values, nil}}, 1_000
    end

    test "reads a query again for a batch touching a row its read rules are judged over" do
      listing = Listing.new()
      read_query = scripted_read([{:ok, [], nil}, {:ok, [listing], nil}])
      opts = [read_query: read_query, synced_types: [Listing, Module2]]
      session = start_subscribed!(Listing, "listings", [], opts)
      shop = create("shop")

      send(session, {:live, hand_built_part(checked: %{Module2 => PackedIds.pack([shop.id])})})

      id = listing.id
      assert {_key, [^id], [%{id: ^id, op: :put_entity}]} = await_ready()
    end

    test "reads a query again for a batch touching a row its filter goes through" do
      stock = Stock.new()
      read_query = scripted_read([{:ok, [], nil}, {:ok, [stock], nil}])
      opts = [read_query: read_query, synced_types: [Stock, Module2]]
      session = start_subscribed!(Stage.filter(Stock, [{[:shop, :a], true}]), "stocked", [], opts)
      shop = create("shop")

      send(session, {:live, hand_built_part(checked: %{Module2 => PackedIds.pack([shop.id])})})

      id = stock.id
      assert_receive {:sync_query, {:ready, _key, [^id], _values, nil}}, 1_000
    end

    test "reads no query again for a batch touching none of its types" do
      session = start_subscribed!(LazyModule, "all", [], read_query: watched_read())

      task = create("task")
      route([live_effect(:create, Module2, task.id, %{"c" => "task"})])
      await_live(session)

      refute_received {:read_query, _read_term}
    end

    test "keeps a query open whose release comes late after a batch answered it again" do
      session = start_lazy_session!()

      ask(session, [subscribe(LazyModule, "all")], 3)
      :sys.get_state(session)

      row = catalog("shoes")
      route_created(row)

      id = row.id
      assert_receive {:sync_query, {:ready, _key, [^id], _values, nil}}, 1_000

      ask(session, [{:release, key(LazyModule)}], 2)

      assert Map.keys(:sys.get_state(session).queries) == [key(LazyModule)]
    end

    test "reads a released query no more" do
      session = start_subscribed!(LazyModule, "all", [], read_query: watched_read())

      ask(session, [{:release, key(LazyModule)}])
      route_created(catalog("shoes"))
      await_live(session)

      refute_received {:read_query, _read_term}
    end

    test "tells a count when it changed" do
      start_subscribed!(Stage.count(LazyModule), "count")

      route_created(catalog("one"))

      key = key(Stage.count(LazyModule))
      assert_receive {:sync_query, {:count, ^key, 1, nil}}, 1_000
    end

    test "tells no count that didn't change, even for the client's own batch" do
      row = catalog("one")
      session = start_subscribed!(Stage.count(LazyModule), "count", [], replica_id: @replica_id)

      DB.update!(LazyModule, row.id, name: "two")
      ref = ref(@replica_id, 5)
      route([live_effect(:update, LazyModule, row.id, %{"name" => "two"}, ref)])
      await_live(session)

      refute_received {:sync_query, _scope}
    end

    test "says a query is ready again with the same ids for the client's own batch" do
      row = catalog("shoes")
      start_subscribed!(LazyModule, "all", [], replica_id: @replica_id)

      DB.update!(LazyModule, row.id, name: "hats")
      ref = ref(@replica_id, 5)
      route([live_effect(:update, LazyModule, row.id, %{"name" => "hats"}, ref)])

      id = row.id
      assert_receive {:sync_query, {:ready, _key, [^id], _values, 5}}, 1_000
    end

    test "doesn't say a query is ready again with the same ids for another client's batch" do
      row = catalog("shoes")
      session = start_subscribed!(LazyModule, "all", [], replica_id: @replica_id)

      DB.update!(LazyModule, row.id, name: "hats")
      ref = ref(@other_replica, 5)
      route([live_effect(:update, LazyModule, row.id, %{"name" => "hats"}, ref)])
      await_live(session)

      refute_received {:sync_query, _scope}
    end

    test "claims no less than the query's last answer did" do
      row = catalog("shoes")
      read_query = scripted_read([{:ok, [row], 9}, {:ok, [], nil}])

      start_subscribed!(named("shoes"), "named", ["shoes"],
        read_query: read_query,
        replica_id: @replica_id
      )

      rename(row, "hats")

      assert_receive {:sync_query, {:ready, _key, [], _values, 9}}, 1_000
    end

    # The rows the restricted read leaves out can lack what it found.
    test "claims the session's own number when only the batch's rows were read" do
      row = catalog("shoes")
      read_query = scripted_read([{:ok, [row], nil}, {:ok, [], 9}])

      session =
        start_subscribed!(named("shoes"), "named", ["shoes"],
          read_query: read_query,
          replica_id: @replica_id
        )

      rename(row, "hats")

      assert_receive {:sync_query, {:ready, _key, [], _values, nil}}, 1_000
      assert :sys.get_state(session).applied_seq == nil
    end

    test "marks a row the client's own batch created as its own when a rerun handed it over first" do
      session = start_subscribed!(LazyModule, "all", [], replica_id: @replica_id)

      row = catalog("shoes")
      rename(row, "hats")
      await_live(session)
      assert_received {:sync_deltas, nil, [%{data: data, op: :put_entity}], nil, nil}
      refute Map.has_key?(data, :"$own")
      flush_messages()

      route_created(row, ref(@replica_id, 4))

      assert_receive {:sync_deltas, _cursor, [%{data: own_data, id: id, op: :put_entity}], 4,
                      _final_seq},
                     1_000

      assert id == row.id
      assert own_data[:"$own"] == true
      assert Held.ids(:sys.get_state(session).pot.held, LazyModule) == [row.id]
    end

    test "refuses a query whose read is refused, and closes it" do
      read_query = scripted_read([{:ok, [], nil}, {:refused, :raised}])
      session = start_subscribed!(LazyModule, "all", [], read_query: read_query)

      route_created(catalog("shoes"))

      assert_receive {:sync_query, {:refused, _key, :raised}}, 1_000
      assert :sys.get_state(session).queries == %{}
    end

    test "refuses a query whose rerun takes too much memory, closes it, and keeps the others" do
      {:ok, reads} = Agent.start_link(fn -> 0 end)
      stopped_term = read_term(by_name())

      # The query asked for first is read for the second time by its rerun.
      read_query = fn read_term, actor_user_id, replica_id ->
        if read_term == stopped_term and
             Agent.get_and_update(reads, &{&1, &1 + 1}) > 0 do
          {:ok, Enum.to_list(1..10_000_000), nil}
        else
          Subscription.read_now(read_term, actor_user_id, replica_id)
        end
      end

      session =
        start_subscribed!(by_name(), "by_name", [],
          read_limits: [max_memory: @max_memory],
          read_query: read_query
        )

      ask(session, [subscribe(LazyModule, "all")], 2)
      key = key(by_name())
      all_key = key(LazyModule)
      assert_receive {:sync_query, {:ready, ^all_key, [], _values, nil}}, 1_000

      row = catalog("shoes")
      id = row.id

      log =
        capture_log(fn ->
          route_created(row)

          assert_receive {:sync_query, {:refused, ^key, :raised}}, 5_000
          assert_receive {:sync_query, {:ready, ^all_key, [^id], _values, nil}}, 1_000
        end)

      assert Map.keys(:sys.get_state(session).queries) == [all_key]
      assert log =~ "refused a lazy query of the derived field :by_name of #{inspect(Catalog)}"
      assert log =~ "took too much memory"
    end

    test "refuses a query whose rerun in full takes too long, and closes it" do
      {:ok, reads} = Agent.start_link(fn -> 0 end)

      read_query = fn _read_term, _actor_user_id, _replica_id ->
        if Agent.get_and_update(reads, &{&1, &1 + 1}) > 0, do: Process.sleep(:infinity)

        {:ok, [], nil}
      end

      session =
        start_subscribed!(sorted_page(), "page", [],
          read_limits: [max_time_ms: 2_000],
          read_query: read_query
        )

      log =
        capture_log(fn ->
          route_created(catalog("shoes"))

          assert_receive {:sync_query, {:refused, _key, :raised}}, 5_000
        end)

      assert :sys.get_state(session).queries == %{}
      assert log =~ "refused a lazy query of the derived field :page of #{inspect(Catalog)}"
      assert log =~ "took too long"
    end

    test "ends when a rerun finds the model held" do
      {:ok, reads} = Agent.start_link(fn -> 0 end)

      read_query = fn _read_term, _actor_user_id, _replica_id ->
        if Agent.get_and_update(reads, &{&1, &1 + 1}) > 0 do
          raise Hologram.StaleDataModelError, message: "held"
        end

        {:ok, [], nil}
      end

      session = start_subscribed!(LazyModule, "all", [], read_query: read_query)
      ref = Process.monitor(session)

      route_created(catalog("shoes"))

      assert_receive {:DOWN, ^ref, :process, ^session, {:shutdown, :model_held}}, 1_000
    end

    test "drops a held row the user may no longer read before the query's ids leave it" do
      user =
        %{email: "viewer@example.com"}
        |> Module14.new()
        |> DB.create!()

      row =
        %{public: true}
        |> LazyPolicy.new()
        |> DB.create!()

      session =
        start_subscribed!(LazyPolicy, "policies", [],
          actor_user_id: user.id,
          synced_types: [LazyPolicy]
        )

      DB.update!(LazyPolicy, row.id, public: false)

      part =
        hand_built_part(
          checked: %{LazyPolicy => PackedIds.pack([row.id])},
          synced_types: [LazyPolicy]
        )

      send(session, {:live, part})
      await_live(session)

      id = row.id

      assert {:messages,
              [
                {:sync_deltas, _cursor, [%{id: ^id, op: :unsync_entity}], nil, _final_seq},
                {:sync_query, {:ready, _key, [], _values, nil}}
              ]} = Process.info(self(), :messages)
    end

    test "reads no query again for a catch-up's chunks, only answers it after" do
      row = catalog("shoes")
      test_pid = self()

      session =
        start_session!(
          gap: [logged(:create, LazyModule, row.id, %{"name" => "shoes"}, 5)],
          read_ids: fn _entity_type, _actor_user_id ->
            send(test_pid, :reading_ids)

            receive do
              :release_read -> ""
            end
          end,
          read_query: watched_read(),
          synced_types: [LazyModule, Module2]
        )

      assert_receive {:sync_session, token}, 1_000
      send(session, {:sync_request, token, encode([subscribe(LazyModule, "all")])})
      assert_receive :reading_ids, 1_000
      send(session, :release_read)

      assert assert_read_after_synced(session) == [row.id]
    end
  end

  describe "the values of derived fields over lazy types" do
    defmodule Boxes do
      use Hologram.Component
      use Hologram.DB

      derived :counted, [Box], fn -> include(Box, item_count) end
      derived :gated, [GatedBox], fn -> include(GatedBox, item_count) end

      @impl Component
      def template do
        ~HOLO""
      end
    end

    setup do
      put_derived_definitions([Box, GatedBox])

      :persistent_term.put(QueryCacheStub.persistent_term_key(), %{
        permission_checking?: false,
        synced_types: [Box, BoxItem, GatedBox, GatedItem]
      })

      page_types(%{})

      :ok
    end

    # A session with the item counts of the given type's boxes asked for.
    defp ask_counts(entity_type, field, opts \\ []) do
      synced_types = [Box, BoxItem, GatedBox, GatedItem]
      session = start_lazy_session!(Keyword.put(opts, :synced_types, synced_types))
      ask(session, [{:subscribe, counts_key(entity_type), inspect(Boxes), field, []}])

      session
    end

    defp counts(entity_type, box, count) do
      %{Codec.encode_enum_value(entity_type) => %{box.id => %{item_count: count}}}
    end

    defp counts_key(entity_type) do
      entity_type
      |> Stage.include(:item_count)
      |> key()
    end

    defp create_box do
      %{name: "box"}
      |> Box.new()
      |> DB.create!()
    end

    defp create_item(box) do
      %{box_id: box.id}
      |> BoxItem.new()
      |> DB.create!()
    end

    defp route_item(item, batch \\ ref(nil, nil)) do
      route([live_effect(:create, BoxItem, item.id, %{"box_id" => item.box_id}, batch)])
    end

    test "come with the answer to a query" do
      box = create_box()
      create_item(box)
      ask_counts(Box, "counted")

      key = counts_key(Box)
      ids = [box.id]
      values = counts(Box, box, 1)

      assert_receive {:sync_query, {:ready, ^key, ^ids, ^values, nil}}, 1_000
    end

    test "are told again when only a value changed" do
      box = create_box()
      ask_counts(Box, "counted")

      ids = [box.id]
      before = counts(Box, box, 0)
      assert_receive {:sync_query, {:ready, _key, ^ids, ^before, nil}}, 1_000

      box
      |> create_item()
      |> route_item()

      changed = counts(Box, box, 1)
      assert_receive {:sync_query, {:ready, _key, ^ids, ^changed, nil}}, 1_000
    end

    test "aren't told again when neither they nor the ids changed" do
      box = create_box()
      item = create_item(box)
      session = ask_counts(Box, "counted")

      values = counts(Box, box, 1)
      assert_receive {:sync_query, {:ready, _key, _ids, ^values, nil}}, 1_000

      route_item(item)
      await_live(session)

      refute_received {:sync_query, _scope}
    end

    test "are told again unchanged for the client's own batch" do
      box = create_box()
      item = create_item(box)
      ask_counts(Box, "counted", replica_id: @replica_id)

      values = counts(Box, box, 1)
      assert_receive {:sync_query, {:ready, _key, _ids, ^values, nil}}, 1_000

      route_item(item, ref(@replica_id, 5))

      assert_receive {:sync_query, {:ready, _key, _ids, ^values, 5}}, 1_000
    end

    test "are told again when a role grant alone changes which rows count" do
      user =
        %{email: "viewer@example.com"}
        |> Module14.new()
        |> DB.create!()

      box = DB.create!(GatedBox.new())

      %{box_id: box.id}
      |> GatedItem.new()
      |> DB.create!()

      ask_counts(GatedBox, "gated", actor_user_id: user.id)

      ids = [box.id]
      before = counts(GatedBox, box, 0)
      assert_receive {:sync_query, {:ready, _key, ^ids, ^before, nil}}, 1_000

      logged = Oplog.read_type_after(RoleGrant, 0, %{})
      Auth.grant_role(user, :viewer, GatedItem)

      RoleGrant
      |> Oplog.read_type_after(0, %{})
      |> Enum.drop(length(logged))
      |> Enum.map(&Map.merge(&1, ref(nil, nil)))
      |> route()

      changed = counts(GatedBox, box, 1)
      assert_receive {:sync_query, {:ready, _key, ^ids, ^changed, nil}}, 1_000
    end

    test "come without the rows they are computed from" do
      box = create_box()
      create_item(box)
      session = ask_counts(Box, "counted")

      ids = [box.id]
      before = counts(Box, box, 1)
      assert_receive {:sync_query, {:ready, _key, ^ids, ^before, nil}}, 1_000
      assert Held.ids(:sys.get_state(session).pot.held, BoxItem) == []

      box
      |> create_item()
      |> route_item()

      changed = counts(Box, box, 2)
      assert_receive {:sync_query, {:ready, _key, ^ids, ^changed, nil}}, 1_000
      assert Held.ids(:sys.get_state(session).pot.held, BoxItem) == []
    end

    # The tab computes the field by its own definition, over the rows.
    test "aren't told to a tab served through a lens, which gets the rows" do
      box = create_box()
      item = create_item(box)
      {:ok, built} = Lens.build(Model.empty(), [])
      synced_types = [Box, BoxItem, GatedBox, GatedItem]
      lens = %{Lens.resolve(built, synced_types) | data_model_digest: Model.digest()}
      session = ask_counts(Box, "counted", lens: lens)

      ids = [box.id]
      assert_receive {:sync_query, {:ready, _key, ^ids, values, nil}}, 1_000
      assert values == %{}
      assert Held.ids(:sys.get_state(session).pot.held, BoxItem) == [item.id]

      added = create_item(box)
      route_item(added)
      await_live(session)

      refute_received {:sync_query, _scope}

      held_ids = Held.ids(:sys.get_state(session).pot.held, BoxItem)
      assert Enum.sort(held_ids) == Enum.sort([item.id, added.id])
    end
  end

  describe "the user's own row of a lazy user type" do
    defmodule LazyUser do
      use Hologram.Entity, sync_mode: :lazy, user: true

      attribute :email, :string

      allow :read, when: id == user_id()
    end

    setup do
      page_types(%{})

      [user: LazyUser.new(%{email: "reader@example.com"})]
    end

    defp reading(rows) do
      fn _entity_type, ids, _actor_user_id, _replica_id, _synced_types ->
        {Enum.filter(rows, &(&1.id in ids)), nil}
      end
    end

    test "is handed over before the fill is told over", %{user: user} do
      other = LazyUser.new(%{email: "other@example.com"})

      session =
        start_session!(
          actor_user_id: user.id,
          read_held_rows: reading([user, other]),
          synced_types: [LazyUser]
        )

      assert [%{id: id, op: :put_entity}] = await_fill()
      assert id == user.id
      assert Held.ids(:sys.get_state(session).pot.held, LazyUser) == [user.id]
    end

    test "is handed over once the catch-up is told", %{user: user} do
      start_session!(
        actor_user_id: user.id,
        gap: [],
        read_held_rows: reading([user]),
        synced_types: [LazyUser]
      )

      assert [%{id: id, op: :put_entity}] = await_fill()
      assert id == user.id
    end

    test "isn't read for a visitor, nor for an id naming no entity" do
      test_pid = self()

      read_held_rows = fn _entity_type, _ids, _actor_user_id, _replica_id, _synced_types ->
        send(test_pid, :read_held_rows)

        {[], nil}
      end

      for actor_user_id <- [nil, 7, "someone"] do
        start_session!(
          actor_user_id: actor_user_id,
          read_held_rows: read_held_rows,
          synced_types: [LazyUser]
        )

        await_fill()
      end

      refute_received :read_held_rows
    end

    test "is handed over once a batch makes it readable", %{user: user} do
      {:ok, rows} = Agent.start_link(fn -> [] end)

      read_held_rows = fn _entity_type, _ids, _actor_user_id, _replica_id, _synced_types ->
        {Agent.get(rows, & &1), nil}
      end

      session =
        start_session!(
          actor_user_id: user.id,
          read_held_rows: read_held_rows,
          synced_types: [LazyUser]
        )

      await_fill()
      Agent.update(rows, fn _rows -> [user] end)

      part =
        hand_built_part(
          checked: %{LazyUser => PackedIds.pack([user.id])},
          readable: %{LazyUser => %{user.id => user}},
          synced_types: [LazyUser]
        )

      send(session, {:live, part})

      assert_receive {:sync_deltas, nil, [%{id: id, op: :put_entity}], nil, nil}, 1_000
      assert id == user.id
    end
  end

  describe "handle {:cut, ...}" do
    test "stops with the reason as a shutdown, logging no error" do
      page_types(%{})
      read_fill = fn _entity_type, _actor_user_id, _replica_id, _synced_types -> {[], nil} end

      {reason, log} =
        ExUnit.CaptureLog.with_log(fn ->
          session = start_session!(read_fill: read_fill)
          ref = Process.monitor(session)
          assert_receive {:sync_synced, :all, _cursor, _final_seq}

          send(session, {:cut, :why})

          assert_receive {:DOWN, ^ref, :process, ^session, reason}
          reason
        end)

      refute log =~ "terminating"
      assert reason == {:shutdown, :why}
    end

    # A cut is the only stop made a shutdown: a session that crashes still writes its report.
    test "leaves a crash logged as one" do
      log =
        ExUnit.CaptureLog.capture_log(fn ->
          session = start_session!(read_gap: fn -> raise "gap unreadable" end)
          ref = Process.monitor(session)

          assert_receive {:DOWN, ^ref, :process, ^session, _reason}
        end)

      assert log =~ "terminating"
      assert log =~ "gap unreadable"
    end
  end

  # A part as `Hologram.Sync.Live.parts/7` builds one, for every type the suite's build syncs,
  # telling nothing unless the given fields say otherwise, its numbers final up to its place.
  defp hand_built_part(fields) do
    %{
      checked: %{},
      log_seq: 0,
      moved: %{},
      overtaking_seqs: %{},
      own_seqs: %{},
      pair_effects: %{},
      pairs: %{},
      place: at_seq(Oplog.last_serial() + 1),
      readable: %{},
      synced_types: QueryCache.synced_types(),
      seq_range: {Oplog.last_serial() + 1, Oplog.last_serial() + 1},
      verdicts: %{},
      whole_types: [],
      written: %{}
    }
    |> Map.merge(Map.new(fields))
    |> then(&Map.put_new(&1, :final_seq, elem(&1.place, 0)))
  end

  # Has the session take the client to hold the given rows of the given type, as the rows of a lazy
  # type a client's queries brought are held.
  defp hold(session, entity_type, ids) do
    :sys.replace_state(session, fn state ->
      %{state | pot: %{state.pot | held: Held.add(state.pot.held, entity_type, ids)}}
    end)
  end

  # Drops what the session sent so far, so a test reads only what follows.
  defp flush_messages do
    receive do
      _message -> flush_messages()
    after
      0 -> :ok
    end
  end

  # The fixture's named lines are limited to :name, and the field's verdict answers every line
  # covering it, so it holds while the feature line does. The close, read and whole-row update
  # lines read the project's tasks and members, which a reader may not hold.
  defp project_verdicts(archivable?) do
    Map.new(
      [
        {:archive, archivable?},
        {:close, false},
        {:feature, true},
        {:publish, true},
        {:read, true},
        {:update, false},
        {{:update, :name}, true}
      ],
      fn {operation, answer} -> {Policy.verdict_key(PolicyProject, operation), answer} end
    )
  end

  # An effect of this replica's batch with the given number on the given row, logged at the given
  # seq - one above a batch's is what overtook it. Logged by hand at a seq of the test's choosing, so
  # it can stand where the test needs it among the effects the test makes up.
  defp overtake(row, log_seq, batch_seq) do
    insert_oplog_row(%{
      entity_id: row.id,
      entity_type: row.__struct__,
      op: "update",
      replica_id: @replica_id,
      seq: log_seq,
      write_batch_seq: batch_seq
    })

    :ok
  end

  # The batch a write belonged to, as an effect of the log names it, with nils for a write outside one.
  defp ref(replica_id, seq) do
    %{replica_id: replica_id, write_batch_seq: seq}
  end

  defp verdict_label(name) do
    %{name: name}
    |> PolicyLabel.new()
    |> DB.create!()
  end

  # A public project every client may read, in a build checking permissions, and a locked label it
  # does not hold yet.
  defp verdict_rows(_context) do
    :persistent_term.put(QueryCacheStub.persistent_term_key(), %{
      permission_checking?: true,
      synced_types: [PolicyModule1, PolicyProject]
    })

    project =
      %{public: true}
      |> PolicyProject.new()
      |> DB.create!()

    %{locked: verdict_label("locked"), project: project}
  end

  # A batch's part for the given project alone, carrying the given verdicts for it, read past the
  # session's edge.
  defp verdicts_part(project, verdicts) do
    place = at_seq(Oplog.last_serial() + 1)
    row = DB.read(PolicyProject, project.id)

    %{
      checked: %{PolicyProject => PackedIds.pack([project.id])},
      final_seq: elem(place, 0),
      log_seq: 0,
      overtaking_seqs: %{},
      own_creates: %{},
      own_seqs: %{},
      pair_effects: %{},
      pairs: %{},
      place: place,
      readable: %{PolicyProject => %{project.id => row}},
      synced_types: [PolicyModule1, PolicyProject],
      seq_range: {elem(place, 0), elem(place, 0)},
      verdicts: %{PolicyProject => %{project.id => verdicts}},
      whole_types: [],
      written: %{}
    }
  end

  # A part naming no row, whose grant reads the projects' whole type again for the session's user.
  defp whole_type_part do
    place = at_seq(Oplog.last_serial() + 1)

    %{
      checked: %{},
      final_seq: elem(place, 0),
      log_seq: 0,
      overtaking_seqs: %{},
      own_creates: %{},
      own_seqs: %{},
      pair_effects: %{},
      pairs: %{},
      place: place,
      readable: %{},
      synced_types: [PolicyModule1, PolicyProject],
      seq_range: {elem(place, 0), elem(place, 0)},
      verdicts: %{},
      whole_types: [PolicyProject],
      written: %{}
    }
  end

  defp verdicts_patch(project, archivable?) do
    %{
      data: %{"$revisions": %{}, "$verdicts": project_verdicts(archivable?)},
      id: project.id,
      op: :patch_entity,
      type: "Hologram.Test.Fixtures.Policy.Module17"
    }
  end
end
