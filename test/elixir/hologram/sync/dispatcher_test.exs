defmodule Hologram.Sync.DispatcherTest do
  # Grouped with Hologram.Sync.ReadEdgeTest - see the reasoning there. Both start a read edge under
  # the one name it registers under, so they must not run at the same time.
  use Hologram.Test.FixtureDatabaseCase, async: true, group: :sync_read_edge

  import ExUnit.CaptureLog
  import Hologram.Sync.Dispatcher

  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.DB.Instance
  alias Hologram.DB.Oplog
  alias Hologram.Sync.Dispatcher
  alias Hologram.Sync.FinalLimit
  alias Hologram.Sync.ReadEdge
  alias Hologram.Test.Fixtures.Entity.Module2

  @entity_id "02y1zRviSAYGVwSyzxs4q7"
  @target_id "02y1zRviSAYGVwSyzxs4qI"

  # For the tests that only have to see a timer re-arm itself, or a later round find what the first
  # one couldn't.
  @armed_poll_interval_ms 20

  @poll_timeout_ms 2_000

  # A minute ago and a moment more, which is how long a prepared transaction has to hold the limit
  # back before the dispatcher says so.
  @prepared_warning_ms :timer.minutes(1) + 1_000

  # A minute ago and a moment more, which is how long sync on a node has to go without a place
  # before the dispatcher says so.
  @unstarted_warning_ms :timer.minutes(1) + 1_000

  # Lets the calling dispatcher into the test's transaction, which has to come before its first query:
  # one run earlier checks out a connection of its own, where none of the test's rows are and where
  # every write commits. Letting it in again changes nothing.
  #
  # Raises a RuntimeError rather than failing a match, since the dispatcher rescues a MatchError.
  defp allow_dispatcher(test_pid) do
    case DBConnection.Ownership.ownership_allow(DB.pool_name(), test_pid, self(), []) do
      :ok ->
        :ok

      {:already, :allowed} ->
        :ok

      {:already, :owner} ->
        raise "the dispatcher ran a query before it was let into the test's transaction"
    end
  end

  # Brings the poll interval within reach and hands over the first poll, whose handler is what arms
  # a timer at the new interval.
  defp arm_polling(dispatcher) do
    :sys.replace_state(dispatcher, &%{&1 | poll_interval_ms: @armed_poll_interval_ms})

    send(dispatcher, :poll)
  end

  # A round of the final limit that takes every serial as final. The real one waits for the saves
  # holding the serial lock, and this test's transaction holds it from its first seed until the
  # sandbox rolls it back, so it would never reach a row a test writes.
  #
  # Lets the dispatcher into the test's transaction first. The first round runs as the dispatcher
  # starts, ahead of anything the test does once start_supervised returns. Only a recovery left owed
  # runs a query before it, which start_dispatcher!/1 lets in the same way.
  defp sandbox_advance(opts \\ []) do
    test_pid = self()
    high = Keyword.get(opts, :high)

    running =
      opts
      |> Keyword.get(:running, [])
      |> MapSet.new()

    fn state ->
      allow_dispatcher(test_pid)

      {_entry, run} = Oplog.entry_at(0)
      high = high || Oplog.last_serial()

      FinalLimit.advance(
        state,
        run,
        high,
        running,
        &Oplog.last_entry_through/1,
        &Oplog.entry_at/1
      )
    end
  end

  # A start place at the given place, read in the run the test's transaction reads. The real one
  # would find the test's transaction holding the serial lock. Runs in the dispatcher, which the
  # round before it let into the test's transaction.
  defp start_place_at(place) do
    fn ->
      {_entry, run} = Oplog.entry_at(0)

      {place, run}
    end
  end

  # Given a seq, the entry takes it, as a save that took its serial earlier commits it.
  defp seed(transaction_id, entity_id, seq \\ nil) do
    %{entity_id: entity_id, seq: seq, transaction_id: transaction_id}
    |> insert_oplog_row()
    |> Oplog.place()
  end

  # A serial a save still running took, which it fills once it commits.
  # The range from first to last with the given seq in it taken out, as ranges in order.
  defp without_seq(first, last, seq) do
    Enum.reject([{first, seq - 1}, {seq + 1, last}], fn {from, to} -> from > to end)
  end

  defp take_serial do
    {:ok, %Postgrex.Result{rows: [[seq]]}} = Connection.query("SELECT #{Oplog.next_seq_sql()}")

    seq
  end

  # Every test that starts a dispatcher ends here. A dispatcher borrows the test's connection, so
  # it must not be MID-QUERY when the sandbox takes that connection back: the shutdown signal kills
  # it where it stands, the driver sees its client vanish and drops the connection, and the
  # rollback then finds none to roll back - failing whichever test happened to be last rather than
  # the one that raced. The messages these tests wait for are sent from the MIDDLE of a round, so
  # none of them says the work is over.
  #
  # Not something the teardown can do instead: ExUnit stops what start_supervised started before
  # any on_exit runs, so by then the dispatcher is already gone.
  defp settle(dispatcher) do
    :sys.replace_state(dispatcher, &%{&1 | poll_interval_ms: :timer.minutes(1)})
    :ok = :sys.suspend(dispatcher)

    stop_supervised!(Dispatcher)
  end

  # The digest of the sync tokens as every other test sees it. A task reads through the test's
  # connection only because it lists the test among its callers, so this one drops them.
  defp committed_sync_tokens_digest do
    task =
      Task.async(fn ->
        Process.delete(:"$callers")

        Oplog.sync_tokens_digest()
      end)

    Task.await(task)
  end

  # What a crash or a promoted standby does to the sync token renewed on write loss (see
  # `Hologram.DB.Oplog.ensure_sync_token_renewed_on_write_loss/0`), which changes the digest of the
  # sync tokens.
  defp crash_server do
    {:ok, _result} =
      Connection.query(
        ~s|UPDATE "hologram_system"."sync_token_renewed_on_write_loss" SET "value" = gen_random_uuid()|
      )

    :ok
  end

  defp start_dispatcher!(opts) do
    test_pid = self()

    # A round reading nothing is handed on only to say the limit moved, which the tests of what a
    # round reads look past.
    handler = fn
      [], _place, _sent, final_seq ->
        send(test_pid, {:limit_moved, final_seq})

      effects, place, sent, _final_seq ->
        send(test_pid, {:dispatched, effects, place})
        send(test_pid, {:sent, sent})
    end

    # A recovery left owed changes the digest before the first round. Outside the test's transaction
    # the change would commit, under every test running alongside.
    rotate_sync_tokens_digest = fn old_sync_tokens_digest ->
      allow_dispatcher(test_pid)

      Oplog.rotate_sync_tokens_digest(old_sync_tokens_digest)
    end

    opts =
      opts
      |> Keyword.put_new_lazy(:advance, fn -> sandbox_advance() end)
      |> Keyword.put_new(:handler, handler)
      |> Keyword.put_new(:on_loss, fn -> send(test_pid, :lost) end)
      |> Keyword.put_new(:poll_interval_ms, :timer.minutes(1))
      |> Keyword.put_new(:rotate_sync_tokens_digest, rotate_sync_tokens_digest)
      |> Keyword.put_new(:start_place, fn -> nil end)

    start_supervised!({Dispatcher, opts})
  end

  defp start_read_edge!(remembering \\ nil) do
    read_edge = start_supervised!(ReadEdge)

    if remembering, do: :ok = ReadEdge.put(read_edge, remembering)

    read_edge
  end

  # Stands in for a Postgrex.Notifications process, which answers listen/2 with a reference and
  # would otherwise need a connection of its own. `:answer` is which of the two it gives -
  # `:eventually` is what a real one says while its connection is still opening, the state a
  # connection that starts asynchronously is in for its first moments.
  defmodule NotificationsStub do
    @moduledoc false

    use GenServer

    @spec start_link(keyword) :: GenServer.on_start()
    def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

    @impl GenServer
    def init(opts), do: {:ok, {opts[:reply_to], Keyword.get(opts, :answer, :ok)}}

    @impl GenServer
    def handle_call({{:listen, channel}, _caller}, _from, {reply_to, answer} = state) do
      send(reply_to, {:listening, channel})

      {:reply, {answer, make_ref()}, state}
    end
  end

  describe "start_link/1" do
    test "runs under the instance given" do
      # It carries the default instance's names, as a store another module runs meanwhile would have
      # the dispatcher look for its processes by them.
      instance = %{Instance.default() | database: "my_db"}
      dispatcher = start_dispatcher!(instance: instance)

      {:dictionary, dictionary} = Process.info(dispatcher, :dictionary)
      assert Enum.any?(dictionary, &match?({_key, ^instance}, &1))

      settle(dispatcher)
    end

    test "starts reading at the final limit when given no cursor" do
      seed(200, @entity_id)

      dispatcher = start_dispatcher!([])

      wake(dispatcher)

      refute_receive {:dispatched, _effects, _place}, 100

      settle(dispatcher)
    end

    # The place is taken when the dispatcher starts, not when something first wakes it - and what
    # usually wakes it is the very append a client is waiting for. Taken then, the limit would
    # already be above that append and nothing read from it would hold it, passing it by for
    # good.
    test "takes the final limit as its place at start, rather than at its first wake" do
      place = seed(200, @entity_id)

      dispatcher = start_dispatcher!([])

      assert :sys.get_state(dispatcher).cursor == place

      settle(dispatcher)
    end

    test "takes the place before the first entry at start when the log holds none" do
      dispatcher = start_dispatcher!([])

      assert :sys.get_state(dispatcher).cursor == {0, 0, 0}

      settle(dispatcher)
    end

    # A save running as the dispatcher starts holds the first limit back, and a place taken before
    # it ends could stand above what that save writes.
    test "reads nothing and takes no place until a round finishes when no start place is found" do
      seed(200, @entity_id)

      dispatcher =
        start_dispatcher!(advance: sandbox_advance(running: ["a"]), start_place: fn -> nil end)

      wake(dispatcher)

      refute_receive {:dispatched, _effects, _place}, 100
      assert :sys.get_state(dispatcher).cursor == nil

      settle(dispatcher)
    end

    # What a client's first sync reads from the rows holds everything committed when it reads, so
    # the entries already above the start place go to no session.
    test "takes the start place at start while a save holds the first limit back" do
      {seq, _transaction_id, _at} = place = seed(200, @entity_id)
      seed(201, @entity_id)
      read_edge = start_read_edge!()

      dispatcher =
        start_dispatcher!(
          advance: sandbox_advance(running: ["a"]),
          publish: publishing(),
          read_edge: read_edge,
          start_place: start_place_at(place)
        )

      sync_tokens_digest = Oplog.sync_tokens_digest()

      assert :sys.get_state(dispatcher).cursor == place
      assert ReadEdge.get(read_edge) == {place, sync_tokens_digest}
      assert_receive {:published, ^seq, ^sync_tokens_digest}, 1_000

      wake(dispatcher)

      refute_receive {:dispatched, _effects, _place}, 100

      settle(dispatcher)
    end

    test "hands over what commits after it started at the start place" do
      place = seed(200, @entity_id)
      seed(201, @entity_id)

      dispatcher =
        start_dispatcher!(
          advance: sandbox_advance(running: ["a"]),
          start_place: start_place_at(place)
        )

      :sys.get_state(dispatcher)
      seed(202, @entity_id)
      wake(dispatcher)

      assert_receive {:dispatched, [%{transaction_id: 202}], ^place}, 1_000

      settle(dispatcher)
    end

    test "hands over a save that commits into a seq above the start place it passed over, once" do
      place = seed(200, @entity_id)
      seq = take_serial()
      seed(201, @entity_id)

      dispatcher =
        start_dispatcher!(
          advance: sandbox_advance(running: ["a"]),
          start_place: start_place_at(place)
        )

      :sys.get_state(dispatcher)
      seed(202, @entity_id, seq)
      wake(dispatcher)

      assert_receive {:dispatched, [%{transaction_id: 202}], ^place}, 1_000

      wake(dispatcher)

      refute_receive {:dispatched, _effects, _place}, 100

      settle(dispatcher)
    end

    test "passes over a start place read in another run" do
      place = seed(200, @entity_id)

      dispatcher =
        start_dispatcher!(
          advance: sandbox_advance(running: ["a"]),
          start_place: fn -> {place, "another run"} end
        )

      assert :sys.get_state(dispatcher).cursor == nil

      :sys.replace_state(dispatcher, &%{&1 | start_place: start_place_at(place)})
      wake(dispatcher)

      assert :sys.get_state(dispatcher).cursor == place

      settle(dispatcher)
    end

    # A round before the start noted a save the start place is above, and releasing it would put the
    # limit below the place, which reads as a loss.
    test "drops the rounds waiting below the start place, so none of them reads as a loss" do
      seed(200, @entity_id)

      dispatcher = start_dispatcher!(advance: sandbox_advance(running: ["a"]))
      :sys.get_state(dispatcher)

      {seq, _transaction_id, _at} = place = seed(201, @entity_id)

      :sys.replace_state(
        dispatcher,
        &%{
          &1
          | advance: sandbox_advance(running: ["a", "b"]),
            start_place: start_place_at(place)
        }
      )

      wake(dispatcher)

      # The serial sequence is shared with tests running alongside, so a recheck can note a second
      # round above the first before the state is read.
      assert %{cursor: ^place, limit: %{candidates: [_candidate | _more] = candidates}} =
               :sys.get_state(dispatcher)

      assert Enum.all?(candidates, fn {high, _holders} -> high >= seq end)

      :sys.replace_state(dispatcher, &%{&1 | advance: sandbox_advance(running: ["b"])})
      wake(dispatcher)

      assert :sys.get_state(dispatcher).cursor == place

      :sys.replace_state(dispatcher, &%{&1 | advance: sandbox_advance()})
      wake(dispatcher)

      assert :sys.get_state(dispatcher).cursor == place
      refute_received :lost

      settle(dispatcher)
    end

    # What a dispatcher replacing a crashed one has to do: the state of the one that died is gone,
    # and starting at the limit would skip the effects it was reading - which the sessions that
    # outlived it would then be carried past, holding a place covering rows they were never sent.
    test "resumes from where the dispatcher it replaces got to" do
      first = seed(200, @entity_id)
      seed(201, @entity_id)

      dispatcher =
        start_dispatcher!(read_edge: start_read_edge!({first, Oplog.sync_tokens_digest()}))

      assert_receive {:dispatched, [%{transaction_id: 201}], ^first}, 1_000
      refute_received :lost

      settle(dispatcher)
    end

    # A save running as it starts keeps the first limit back, and the effects above the place it
    # resumed from go out meanwhile, from that place.
    test "hands over the effects above where it resumed from before its first limit" do
      first = seed(200, @entity_id)
      seed(201, @entity_id)
      read_edge = start_read_edge!({first, Oplog.sync_tokens_digest()})

      dispatcher =
        start_dispatcher!(advance: sandbox_advance(running: ["a"]), read_edge: read_edge)

      assert_receive {:dispatched, [%{transaction_id: 201}], ^first}, 1_000
      assert :sys.get_state(dispatcher).cursor == first
      assert ReadEdge.get(read_edge) == {first, Oplog.sync_tokens_digest()}

      settle(dispatcher)
    end

    # A dispatcher crashing as the database fails over resumes on a server that can have lost the
    # commits it read, which nothing watched for while it was down.
    test "stops the sessions when the place it resumed from is under another digest of the sync tokens" do
      place = seed(200, @entity_id)
      sync_tokens_digest = Oplog.sync_tokens_digest()
      read_edge = start_read_edge!({place, "0123456789abcdef0123456789abcdef"})

      dispatcher = start_dispatcher!(read_edge: read_edge)

      assert_receive :lost, 1_000
      assert :sys.get_state(dispatcher).cursor == place
      refute_received {:dispatched, _effects, _place}
      assert ReadEdge.get(read_edge) == {place, sync_tokens_digest}

      settle(dispatcher)
    end

    test "starts at the final limit when nothing was recorded to resume from" do
      seed(200, @entity_id)

      dispatcher = start_dispatcher!(read_edge: start_read_edge!())

      wake(dispatcher)

      refute_receive {:dispatched, _effects, _place}, 100

      settle(dispatcher)
    end

    test "records where it starts, for whichever dispatcher replaces it" do
      place = seed(200, @entity_id)

      read_edge = start_read_edge!()
      dispatcher = start_dispatcher!(read_edge: read_edge)

      :sys.get_state(dispatcher)

      assert ReadEdge.get(read_edge) == {place, Oplog.sync_tokens_digest()}

      settle(dispatcher)
    end

    test "refuses to start with nowhere to send what it reads" do
      assert_raise KeyError, fn -> init([]) end
    end
  end

  defp publishing do
    test_pid = self()

    fn seq, sync_tokens_digest, _run -> send(test_pid, {:published, seq, sync_tokens_digest}) end
  end

  describe ":publish" do
    test "publishes nothing final at start with nowhere to resume from, then the first limit" do
      {seq, _transaction_id, _at} = seed(200, @entity_id)

      dispatcher = start_dispatcher!(publish: publishing())

      sync_tokens_digest = Oplog.sync_tokens_digest()

      assert_receive {:published, first, first_sync_tokens_digest}, 1_000
      assert {first, first_sync_tokens_digest} == {0, nil}

      assert_receive {:published, second, second_sync_tokens_digest}, 1_000
      assert {second, second_sync_tokens_digest} == {seq, sync_tokens_digest}

      settle(dispatcher)
    end

    test "publishes the digest of the sync tokens with the limit of a log holding no entry" do
      sync_tokens_digest = Oplog.sync_tokens_digest()

      dispatcher = start_dispatcher!(publish: publishing())

      assert_receive {:published, first, first_sync_tokens_digest}, 1_000
      assert {first, first_sync_tokens_digest} == {0, nil}

      assert_receive {:published, second, second_sync_tokens_digest}, 1_000
      assert {second, second_sync_tokens_digest} == {0, sync_tokens_digest}

      # The same pair isn't published again.
      wake(dispatcher)
      :sys.get_state(dispatcher)
      refute_received {:published, _seq, _sync_tokens_digest}

      settle(dispatcher)
    end

    test "publishes the place it resumed from at start" do
      {seq, _transaction_id, _at} = first = seed(200, @entity_id)
      sync_tokens_digest = Oplog.sync_tokens_digest()

      dispatcher =
        start_dispatcher!(
          advance: sandbox_advance(running: ["a"]),
          publish: publishing(),
          read_edge: start_read_edge!({first, sync_tokens_digest})
        )

      assert_receive {:published, ^seq, ^sync_tokens_digest}, 1_000
      :sys.get_state(dispatcher)
      refute_received {:published, 0, _sync_tokens_digest}

      settle(dispatcher)
    end

    # A round publishes its limit before it puts its place, so a dispatcher restarted between the
    # two resumes below what queries already read as final.
    test "publishes the limit published before it at start when it is above the place resumed" do
      {seq, _transaction_id, _at} = first = seed(200, @entity_id)
      published_seq = seq + 9
      sync_tokens_digest = Oplog.sync_tokens_digest()

      dispatcher =
        start_dispatcher!(
          advance: sandbox_advance(running: ["a"]),
          publish: publishing(),
          published: fn -> published_seq end,
          read_edge: start_read_edge!({first, sync_tokens_digest})
        )

      assert_receive {:published, ^published_seq, ^sync_tokens_digest}, 1_000
      :sys.get_state(dispatcher)
      refute_received {:published, ^seq, _sync_tokens_digest}

      settle(dispatcher)
    end

    # The place is resumed from a log since replaced, which the first round finds.
    test "publishes the digest remembered with the place it resumed from, not the current one" do
      {seq, _transaction_id, _at} = first = seed(200, @entity_id)
      sync_tokens_digest = Oplog.sync_tokens_digest()
      old_sync_tokens_digest = "0123456789abcdef0123456789abcdef"

      dispatcher =
        start_dispatcher!(
          publish: publishing(),
          read_edge: start_read_edge!({first, old_sync_tokens_digest})
        )

      assert_receive {:published, first, first_sync_tokens_digest}, 1_000
      assert {first, first_sync_tokens_digest} == {seq, old_sync_tokens_digest}

      assert_receive {:published, second, second_sync_tokens_digest}, 1_000
      assert {second, second_sync_tokens_digest} == {0, nil}

      assert_receive {:published, third, third_sync_tokens_digest}, 1_000
      assert {third, third_sync_tokens_digest} == {seq, sync_tokens_digest}

      settle(dispatcher)
    end

    # A cursor given names no digest of the sync tokens, so it's only known once the first round has
    # run.
    test "keeps the limit published before when the digest of its place becomes known" do
      {seq, _transaction_id, _at} = place = seed(200, @entity_id)
      published_seq = seq + 9
      sync_tokens_digest = Oplog.sync_tokens_digest()

      dispatcher =
        start_dispatcher!(
          cursor: place,
          publish: publishing(),
          published: fn -> published_seq end
        )

      assert_receive {:published, first, first_sync_tokens_digest}, 1_000
      assert {first, first_sync_tokens_digest} == {published_seq, nil}

      assert_receive {:published, second, second_sync_tokens_digest}, 1_000
      assert {second, second_sync_tokens_digest} == {published_seq, sync_tokens_digest}

      settle(dispatcher)
    end

    test "publishes the place each round moves to" do
      place = seed(200, @entity_id)
      sync_tokens_digest = Oplog.sync_tokens_digest()

      dispatcher = start_dispatcher!(cursor: place, publish: publishing())
      :sys.get_state(dispatcher)

      {seq, _transaction_id, _at} = seed(201, @entity_id)
      wake(dispatcher)

      assert_receive {:published, ^seq, ^sync_tokens_digest}, 1_000

      settle(dispatcher)
    end

    # A session registering after the round's list reads the published limit as it joins, which
    # covers the round only if the limit was published before the list was taken.
    test "publishes the limit a round reached before handing the round on" do
      place = seed(200, @entity_id)
      test_pid = self()

      handler = fn _effects, _place, _sent, final_seq ->
        send(test_pid, {:handling, final_seq})

        receive do
          :go -> :ok
        end
      end

      dispatcher = start_dispatcher!(cursor: place, handler: handler, publish: publishing())
      :sys.get_state(dispatcher)

      {seq, _transaction_id, _at} = seed(201, @entity_id)
      wake(dispatcher)

      assert_receive {:handling, ^seq}, 1_000
      assert_received {:published, ^seq, _sync_tokens_digest}

      send(dispatcher, :go)
      settle(dispatcher)
    end

    # Both callbacks run in the dispatcher's process, so the loss signal reads the limit it last
    # published there.
    test "publishes nothing final once a loss is found" do
      {seq, transaction_id, server_written_at} = seed(200, @entity_id)
      test_pid = self()
      published = publishing()

      publish = fn value, sync_tokens_digest, run ->
        Process.put(:last_published, {value, sync_tokens_digest})
        published.(value, sync_tokens_digest, run)
      end

      on_loss = fn -> send(test_pid, {:lost, Process.get(:last_published)}) end

      dispatcher =
        start_dispatcher!(
          cursor: {seq + 5, transaction_id, server_written_at},
          on_loss: on_loss,
          publish: publish
        )

      assert_receive {:lost, published_at_loss}, 1_000
      assert published_at_loss == {0, nil}

      new_sync_tokens_digest = Oplog.sync_tokens_digest()

      # The limit worked out after the loss is below the place resumed, and still goes out.
      assert_receive {:published, ^seq, ^new_sync_tokens_digest}, 1_000

      settle(dispatcher)
    end
  end

  # The run the test's transaction reads in, which the sandbox's rounds count.
  defp current_run do
    {_entry, run} = Oplog.entry_at(0)

    run
  end

  describe "the place published as final" do
    test "keeps the first limit's place, with the round's run, before publishing it" do
      {seq, _transaction_id, _at} = place = seed(200, @entity_id)
      test_pid = self()
      read_edge = start_read_edge!()

      publish = fn value, _sync_tokens_digest, _run ->
        send(test_pid, {:published, value, ReadEdge.final(read_edge)})
      end

      dispatcher = start_dispatcher!(publish: publish, read_edge: read_edge)

      assert_receive {:published, ^seq, final}, 1_000
      assert final == {place, current_run()}
      assert :sys.get_state(dispatcher).final_kept == final

      settle(dispatcher)
    end

    test "keeps the start place it starts at" do
      seed(200, @entity_id)
      place = seed(201, @entity_id)
      read_edge = start_read_edge!()

      dispatcher =
        start_dispatcher!(
          advance: sandbox_advance(running: ["a"]),
          read_edge: read_edge,
          start_place: start_place_at(place)
        )

      assert :sys.get_state(dispatcher).cursor == place
      assert ReadEdge.final(read_edge) == {place, current_run()}

      settle(dispatcher)
    end

    test "keeps the place each round moves to, and puts nothing when a round doesn't raise it" do
      place = seed(200, @entity_id)
      read_edge = start_read_edge!()

      dispatcher = start_dispatcher!(cursor: place, read_edge: read_edge)

      # The first round checked the place given and kept it under its run.
      assert :sys.get_state(dispatcher).final_kept == {place, current_run()}

      # Overwritten by hand, so a put shows.
      :ok = ReadEdge.put_final(read_edge, {place, "untouched"})
      wake(dispatcher)

      assert ReadEdge.final(read_edge) == {place, "untouched"}

      next = seed(201, @entity_id)
      wake(dispatcher)

      assert_receive {:dispatched, [%{transaction_id: 201}], ^place}, 1_000
      assert :sys.get_state(dispatcher).final_kept == {next, current_run()}
      assert ReadEdge.final(read_edge) == {next, current_run()}

      settle(dispatcher)
    end

    # A dispatcher that published its limit and died before it put its edge leaves the final above
    # the edge, and the one replacing it keeps it rather than lowering it to the edge.
    test "keeps a final above the edge it resumes from" do
      {seq, _transaction_id, at} = first = seed(200, @entity_id)
      final = {{seq + 9, 300, at}, current_run()}
      read_edge = start_read_edge!({first, Oplog.sync_tokens_digest()})
      :ok = ReadEdge.put_final(read_edge, final)

      dispatcher = start_dispatcher!(published: fn -> seq + 9 end, read_edge: read_edge)

      wake(dispatcher)

      assert :sys.get_state(dispatcher).final_kept == final
      assert ReadEdge.final(read_edge) == final

      settle(dispatcher)
    end

    test "keeps a round's limit above its place before publishing it" do
      place = seed(200, @entity_id)
      test_pid = self()
      read_edge = start_read_edge!()

      publish = fn value, _sync_tokens_digest, _run ->
        send(test_pid, {:published, value, ReadEdge.final(read_edge)})
      end

      dispatcher = start_dispatcher!(cursor: place, publish: publish, read_edge: read_edge)
      :sys.get_state(dispatcher)

      {seq, _transaction_id, _at} = next = seed(201, @entity_id)
      wake(dispatcher)

      assert_receive {:published, ^seq, final}, 1_000
      assert final == {next, current_run()}

      settle(dispatcher)
    end

    # The place it begins again at is below the one kept before the loss, which it keeps all the
    # same.
    test "forgets it once a loss is found, then keeps the place it begins again at" do
      {seq, transaction_id, server_written_at} = place = seed(200, @entity_id)
      test_pid = self()
      read_edge = start_read_edge!()

      on_loss = fn -> send(test_pid, {:lost, ReadEdge.final(read_edge)}) end

      dispatcher =
        start_dispatcher!(
          cursor: {seq + 5, transaction_id, server_written_at},
          on_loss: on_loss,
          read_edge: read_edge
        )

      assert_receive {:lost, nil}, 1_000
      assert :sys.get_state(dispatcher).cursor == place
      assert ReadEdge.final(read_edge) == {place, current_run()}

      settle(dispatcher)
    end
  end

  # A run under the same digest of the sync tokens the test's transaction reads in, with another
  # start time, as one before a clean restart of the server, or a restore that kept the digest.
  defp old_run do
    Oplog.run_sync_tokens_digest(current_run()) <> "/0"
  end

  # Rounds of the final limit that read in the run the agent holds while it holds one, and in the
  # test's transaction's run otherwise.
  defp advance_in(run_agent, opts \\ []) do
    advance = sandbox_advance(opts)

    fn state ->
      advanced = advance.(state)

      case Agent.get(run_agent, & &1) do
        nil -> advanced
        run -> %{advanced | run: run}
      end
    end
  end

  defp replace_entry(seq, transaction_id) do
    {:ok, _result} =
      Connection.query(~s|DELETE FROM "hologram_system"."oplog" WHERE "seq" = $1|, [seq])

    seed(transaction_id, @entity_id, seq)
  end

  describe "the place published as final, in a new run of the server" do
    # A dispatcher published its limit and died before it put its place, and the database was then
    # restored from a backup taken before the limit's entry, which kept the digest of the sync
    # tokens.
    test "stops the sessions when the log lost the limit published above the place" do
      {seq, _transaction_id, at} = first = seed(200, @entity_id)
      seed(201, @entity_id)
      sync_tokens_digest = Oplog.sync_tokens_digest()
      read_edge = start_read_edge!({first, sync_tokens_digest})
      :ok = ReadEdge.put_final(read_edge, {{seq + 9, 300, at}, old_run()})
      test_pid = self()

      dispatcher =
        start_dispatcher!(
          publish: fn value, digest, _run -> send(test_pid, {:published, value, digest}) end,
          published: fn -> seq + 9 end,
          read_edge: read_edge
        )

      assert_receive {:published, republished, ^sync_tokens_digest}, 1_000
      assert republished == seq + 9
      assert_receive {:published, 0, nil}, 1_000
      assert_receive :lost, 1_000
      refute_received {:dispatched, _effects, _place}
      refute Oplog.sync_tokens_digest() == sync_tokens_digest

      settle(dispatcher)
    end

    test "stops the sessions when the restored log passed the limit published again" do
      first = seed(200, @entity_id)
      seed(201, @entity_id)
      {final_seq, _transaction_id, at} = seed(202, @entity_id)
      sync_tokens_digest = Oplog.sync_tokens_digest()
      read_edge = start_read_edge!({first, sync_tokens_digest})
      :ok = ReadEdge.put_final(read_edge, {{final_seq, 300, at}, old_run()})

      dispatcher = start_dispatcher!(published: fn -> final_seq end, read_edge: read_edge)

      assert_receive :lost, 1_000
      refute_received {:dispatched, _effects, _place}
      refute Oplog.sync_tokens_digest() == sync_tokens_digest

      settle(dispatcher)
    end

    # A clean restart, or a crash with no restore.
    test "reads on when the log still holds the place's entry" do
      first = seed(200, @entity_id)
      seed(201, @entity_id)
      {final_seq, _transaction_id, _at} = final = seed(202, @entity_id)
      read_edge = start_read_edge!({first, Oplog.sync_tokens_digest()})
      :ok = ReadEdge.put_final(read_edge, {final, old_run()})

      dispatcher = start_dispatcher!(published: fn -> final_seq end, read_edge: read_edge)

      assert_receive {:dispatched, effects, ^first}, 1_000
      assert Enum.map(effects, & &1.transaction_id) == [201, 202]
      refute_received :lost
      assert :sys.get_state(dispatcher).published_seq == final_seq
      assert ReadEdge.final(read_edge) == {final, current_run()}

      settle(dispatcher)
    end

    test "checks nothing in the run the place was kept in" do
      {seq, _transaction_id, at} = first = seed(200, @entity_id)
      seed(201, @entity_id)
      read_edge = start_read_edge!({first, Oplog.sync_tokens_digest()})
      :ok = ReadEdge.put_final(read_edge, {{seq + 9, 300, at}, current_run()})

      dispatcher = start_dispatcher!(published: fn -> seq + 9 end, read_edge: read_edge)

      assert_receive {:dispatched, [%{transaction_id: 201}], ^first}, 1_000
      refute_received :lost

      settle(dispatcher)
    end

    # Nothing was published above the place resumed, and the log holds another entry at it.
    test "stops the sessions when the log lost the place resumed" do
      {seq, _transaction_id, at} = seed(200, @entity_id)
      seed(201, @entity_id)
      sync_tokens_digest = Oplog.sync_tokens_digest()
      read_edge = start_read_edge!({{seq, 300, at}, sync_tokens_digest})

      dispatcher = start_dispatcher!(read_edge: read_edge)

      assert_receive :lost, 1_000
      refute_received {:dispatched, _effects, _place}
      refute Oplog.sync_tokens_digest() == sync_tokens_digest

      settle(dispatcher)
    end

    test "stops the sessions when the log lost the start place a running dispatcher is at" do
      seed(200, @entity_id)
      {seq, _transaction_id, _at} = place = seed(201, @entity_id)
      old_run = old_run()
      {:ok, run_agent} = Agent.start_link(fn -> old_run end)
      read_edge = start_read_edge!()

      dispatcher =
        start_dispatcher!(
          advance: advance_in(run_agent, running: ["a"]),
          read_edge: read_edge,
          start_place: fn -> {place, old_run} end
        )

      assert :sys.get_state(dispatcher).final_kept == {place, old_run}
      refute_received :lost

      replace_entry(seq, 300)
      Agent.update(run_agent, fn _run -> nil end)
      wake(dispatcher)

      assert_receive :lost, 1_000

      settle(dispatcher)
    end

    # The server restarted between the round's reads and the entry's.
    test "reads nothing until it reads the place's entry in the round's run" do
      first = seed(200, @entity_id)
      seed(201, @entity_id)
      read_edge = start_read_edge!({first, Oplog.sync_tokens_digest()})
      :ok = ReadEdge.put_final(read_edge, {first, old_run()})
      round_run = Oplog.run_sync_tokens_digest(current_run()) <> "/1"
      {:ok, run_agent} = Agent.start_link(fn -> round_run end)

      dispatcher = start_dispatcher!(advance: advance_in(run_agent), read_edge: read_edge)

      wake(dispatcher)
      wake(dispatcher)

      assert :sys.get_state(dispatcher).final_kept == {first, old_run()}
      refute_received {:dispatched, _effects, _place}

      Agent.update(run_agent, fn _run -> nil end)
      wake(dispatcher)

      assert_receive {:dispatched, [%{transaction_id: 201}], ^first}, 1_000
      refute_received :lost

      settle(dispatcher)
    end

    test "reads on from a read edge a dispatcher in the run before put" do
      first = seed(200, @entity_id)
      {:ok, run_agent} = Agent.start_link(fn -> old_run() end)
      read_edge = start_read_edge!()

      dispatcher = start_dispatcher!(advance: advance_in(run_agent), read_edge: read_edge)
      :sys.get_state(dispatcher)

      assert ReadEdge.final(read_edge) == {first, old_run()}

      settle(dispatcher)

      next = seed(201, @entity_id)
      resumed = start_dispatcher!(read_edge: read_edge)

      assert_receive {:dispatched, [%{transaction_id: 201}], ^first}, 1_000
      refute_received :lost
      assert ReadEdge.final(read_edge) == {next, current_run()}

      settle(resumed)
    end
  end

  defp publishing_runs do
    test_pid = self()

    fn seq, sync_tokens_digest, run ->
      send(test_pid, {:published, seq, sync_tokens_digest, run})
    end
  end

  describe "the server run published with the final limit" do
    test "publishes the round's run with the limit, and none with nothing final" do
      {seq, _transaction_id, _at} = seed(200, @entity_id)

      dispatcher = start_dispatcher!(publish: publishing_runs())

      sync_tokens_digest = Oplog.sync_tokens_digest()
      run = current_run()

      assert_receive {:published, 0, nil, nil}, 1_000
      assert_receive {:published, ^seq, ^sync_tokens_digest, ^run}, 1_000

      settle(dispatcher)
    end

    # The first counted round of a new run vouches for the limit only once it's published under
    # that run.
    test "publishes the same limit again once under a new run" do
      {seq, _transaction_id, _at} = seed(200, @entity_id)
      old_run = old_run()
      {:ok, run_agent} = Agent.start_link(fn -> old_run end)

      dispatcher = start_dispatcher!(advance: advance_in(run_agent), publish: publishing_runs())

      sync_tokens_digest = Oplog.sync_tokens_digest()

      assert_receive {:published, 0, nil, nil}, 1_000
      assert_receive {:published, ^seq, ^sync_tokens_digest, ^old_run}, 1_000

      Agent.update(run_agent, fn _run -> nil end)
      wake(dispatcher)

      run = current_run()

      assert_receive {:published, ^seq, ^sync_tokens_digest, ^run}, 1_000

      wake(dispatcher)
      :sys.get_state(dispatcher)

      refute_received {:published, _seq, _sync_tokens_digest, _run}

      settle(dispatcher)
    end

    test "publishes the run of the final kept it resumes from" do
      first = seed(200, @entity_id)
      {final_seq, _transaction_id, _at} = final = seed(201, @entity_id)
      sync_tokens_digest = Oplog.sync_tokens_digest()
      old_run = old_run()
      read_edge = start_read_edge!({first, sync_tokens_digest})
      :ok = ReadEdge.put_final(read_edge, {final, old_run})

      dispatcher =
        start_dispatcher!(
          publish: publishing_runs(),
          published: fn -> final_seq end,
          read_edge: read_edge
        )

      run = current_run()

      assert_receive {:published, ^final_seq, ^sync_tokens_digest, ^old_run}, 1_000
      assert_receive {:published, ^final_seq, ^sync_tokens_digest, ^run}, 1_000

      settle(dispatcher)
    end

    test "publishes no run when the place it resumes from has no final kept" do
      {seq, _transaction_id, _at} = first = seed(200, @entity_id)
      sync_tokens_digest = Oplog.sync_tokens_digest()

      dispatcher =
        start_dispatcher!(
          advance: sandbox_advance(running: ["a"]),
          publish: publishing_runs(),
          read_edge: start_read_edge!({first, sync_tokens_digest})
        )

      assert_receive {:published, ^seq, ^sync_tokens_digest, nil}, 1_000

      settle(dispatcher)
    end
  end

  defp vouching do
    test_pid = self()

    fn run, doubts -> send(test_pid, {:vouched, run, doubts}) end
  end

  describe ":vouch" do
    # A doubt added once the round's first statement ran may come from a connection that read a
    # newer run than the round, so it isn't vouched away.
    test "vouches after a counted round with the doubt count read before it" do
      seed(200, @entity_id)
      {:ok, doubts_agent} = Agent.start_link(fn -> 0 end)
      advance = sandbox_advance()

      doubting_advance = fn limit ->
        Agent.update(doubts_agent, &(&1 + 1))

        advance.(limit)
      end

      dispatcher =
        start_dispatcher!(
          advance: doubting_advance,
          doubts: fn -> Agent.get(doubts_agent, & &1) end,
          vouch: vouching()
        )

      run = current_run()

      assert_receive {:vouched, ^run, 0}, 1_000

      wake(dispatcher)

      assert_receive {:vouched, ^run, 1}, 1_000

      settle(dispatcher)
    end

    test "doesn't vouch after a round that couldn't work out the limit" do
      place = seed(200, @entity_id)

      failing = fn _limit ->
        raise DBConnection.ConnectionError, "the connection dropped"
      end

      dispatcher = start_dispatcher!(advance: failing, cursor: place, vouch: vouching())

      wake(dispatcher)
      :sys.get_state(dispatcher)

      refute_received {:vouched, _run, _doubts}

      settle(dispatcher)
    end

    test "doesn't vouch after a round that isn't counted" do
      place = seed(200, @entity_id)
      advance = sandbox_advance()
      uncounted = fn limit -> %{advance.(limit) | counted: false} end

      dispatcher = start_dispatcher!(advance: uncounted, cursor: place, vouch: vouching())

      wake(dispatcher)
      :sys.get_state(dispatcher)

      refute_received {:vouched, _run, _doubts}

      settle(dispatcher)
    end

    test "doesn't vouch until the place kept as final is checked in the round's run" do
      first = seed(200, @entity_id)
      read_edge = start_read_edge!({first, Oplog.sync_tokens_digest()})
      :ok = ReadEdge.put_final(read_edge, {first, old_run()})
      round_run = Oplog.run_sync_tokens_digest(current_run()) <> "/1"
      {:ok, run_agent} = Agent.start_link(fn -> round_run end)

      dispatcher =
        start_dispatcher!(advance: advance_in(run_agent), read_edge: read_edge, vouch: vouching())

      wake(dispatcher)
      :sys.get_state(dispatcher)

      refute_received {:vouched, _run, _doubts}

      Agent.update(run_agent, fn _run -> nil end)
      wake(dispatcher)

      run = current_run()

      assert_receive {:vouched, ^run, 0}, 1_000

      settle(dispatcher)
    end
  end

  describe "handle :wake" do
    # The place is what a frame built from this batch may claim a client has reached: replaying
    # from it re-reads the whole batch, and never less.
    test "hands over the place the round read from" do
      place = seed(200, @entity_id)
      seed(201, @entity_id)

      dispatcher = start_dispatcher!(cursor: place)

      assert_receive {:dispatched, [%{transaction_id: 201}], ^place}, 1_000

      settle(dispatcher)
    end

    test "hands over the effects the round read, in seq order" do
      seed(201, @entity_id)
      seed(200, @target_id)

      dispatcher = start_dispatcher!(cursor: {0, 0, 0})

      assert_receive {:dispatched, [first, second], _place}, 1_000

      assert {first.transaction_id, first.op, first.entity_type, first.entity_id} ==
               {201, :delete, Module2, @entity_id}

      assert {second.transaction_id, second.entity_id} == {200, @target_id}

      settle(dispatcher)
    end

    test "hands over nothing when the round reads nothing" do
      dispatcher = start_dispatcher!(cursor: {0, 0, 0})

      wake(dispatcher)

      refute_receive {:dispatched, _effects, _place}, 100

      settle(dispatcher)
    end

    # A save running holds the limit back, and not the saves committing around it. The place stays
    # at the limit, so a client replaying from it gets them again.
    test "hands over the committed effects above the final limit, from the limit's place" do
      first = seed(200, @entity_id)
      {first_seq, _transaction_id, _at} = first
      seed(201, @entity_id)

      read_edge = start_read_edge!()

      dispatcher =
        start_dispatcher!(
          advance: sandbox_advance(high: first_seq),
          cursor: {0, 0, 0},
          read_edge: read_edge
        )

      assert_receive {:dispatched, [%{transaction_id: 200}, %{transaction_id: 201}], {0, 0, 0}},
                     1_000

      wake(dispatcher)

      refute_receive {:dispatched, _effects, _place}, 100
      assert :sys.get_state(dispatcher).cursor == first
      assert ReadEdge.get(read_edge) == {first, Oplog.sync_tokens_digest()}

      settle(dispatcher)
    end

    test "hands over a save that commits into a seq it passed over, once" do
      first = seed(200, @entity_id)
      {first_seq, _transaction_id, _at} = first
      skipped_seq = take_serial()
      seed(201, @entity_id)

      dispatcher = start_dispatcher!(advance: sandbox_advance(high: first_seq), cursor: {0, 0, 0})

      assert_receive {:dispatched, [%{transaction_id: 200}, %{transaction_id: 201}], {0, 0, 0}},
                     1_000

      seed(202, @entity_id, skipped_seq)
      wake(dispatcher)

      assert_receive {:dispatched, [%{transaction_id: 202}], ^first}, 1_000

      wake(dispatcher)

      refute_receive {:dispatched, _effects, _place}, 100

      settle(dispatcher)
    end

    # The rows read for a batch can hold a save that commits into a seq passed over after the batch
    # was read, or above the highest sent, and nothing else.
    test "hands over the highest seq sent and the ones below it it passed over" do
      first = seed(200, @entity_id)
      {first_seq, _transaction_id, _at} = first
      skipped_seq = take_serial()
      {last_seq, _transaction_id, _at} = seed(201, @entity_id)

      dispatcher = start_dispatcher!(advance: sandbox_advance(high: first_seq), cursor: {0, 0, 0})

      # Tests running alongside take serials from the same sequence, so the range passed over is
      # everything between the two rows read, the serial taken here among it.
      assert_receive {:sent, {^last_seq, skipped}}, 1_000
      assert skipped == [{first_seq + 1, last_seq - 1}]
      assert skipped_seq in (first_seq + 1)..(last_seq - 1)

      seed(202, @entity_id, skipped_seq)
      wake(dispatcher)

      assert_receive {:sent, {^last_seq, still_skipped}}, 1_000
      assert still_skipped == without_seq(first_seq + 1, last_seq - 1, skipped_seq)

      settle(dispatcher)
    end

    test "hands over each save that commits into the seqs it passed over, in turn" do
      first = seed(200, @entity_id)
      {first_seq, _transaction_id, _at} = first
      first_skipped = take_serial()
      second_skipped = take_serial()
      seed(201, @entity_id)

      dispatcher = start_dispatcher!(advance: sandbox_advance(high: first_seq), cursor: {0, 0, 0})

      assert_receive {:dispatched, [%{transaction_id: 200}, %{transaction_id: 201}], {0, 0, 0}},
                     1_000

      seed(202, @entity_id, first_skipped)
      wake(dispatcher)

      assert_receive {:dispatched, [%{transaction_id: 202}], ^first}, 1_000

      seed(203, @entity_id, second_skipped)
      wake(dispatcher)

      assert_receive {:dispatched, [%{transaction_id: 203}], ^first}, 1_000

      settle(dispatcher)
    end

    # A commit is atomic, so a save with serials both among the ones passed over and above the
    # highest sent goes out whole.
    test "hands over a save with entries in a seq it passed over and above, together" do
      first = seed(200, @entity_id)
      {first_seq, _transaction_id, _at} = first
      skipped_seq = take_serial()
      seed(201, @entity_id)

      dispatcher = start_dispatcher!(advance: sandbox_advance(high: first_seq), cursor: {0, 0, 0})

      assert_receive {:dispatched, [%{transaction_id: 200}, %{transaction_id: 201}], {0, 0, 0}},
                     1_000

      seed(202, @entity_id, skipped_seq)
      seed(202, @entity_id)
      wake(dispatcher)

      assert_receive {:dispatched,
                      [%{seq: ^skipped_seq, transaction_id: 202}, %{transaction_id: 202}],
                      ^first},
                     1_000

      settle(dispatcher)
    end

    test "hands over a save that commits into one of many seqs it passed over" do
      first = seed(200, @entity_id)
      {first_seq, _transaction_id, _at} = first

      skipped_seqs =
        Enum.map(1..101, fn index ->
          skipped_seq = take_serial()
          seed(300 + index, @entity_id)

          skipped_seq
        end)

      dispatcher = start_dispatcher!(advance: sandbox_advance(high: first_seq), cursor: {0, 0, 0})

      assert_receive {:dispatched, effects, {0, 0, 0}}, 1_000
      assert length(effects) == 102

      seed(202, @entity_id, Enum.at(skipped_seqs, 50))
      wake(dispatcher)

      assert_receive {:dispatched, [%{transaction_id: 202}], ^first}, 1_000

      wake(dispatcher)

      refute_receive {:dispatched, _effects, _place}, 100

      settle(dispatcher)
    end

    # Every save at or below the limit has ended, so a seq there it never read never will be.
    test "forgets a seq it passed over once the final limit passes it" do
      first = seed(200, @entity_id)
      {first_seq, _transaction_id, _at} = first
      skipped_seq = take_serial()
      last = seed(201, @entity_id)
      {last_seq, _transaction_id, _at} = last

      dispatcher = start_dispatcher!(advance: sandbox_advance(high: first_seq), cursor: {0, 0, 0})

      assert_receive {:dispatched, [%{transaction_id: 200}, %{transaction_id: 201}], {0, 0, 0}},
                     1_000

      # Everything between the two rows read, as tests running alongside take serials too.
      assert :sys.get_state(dispatcher).unsent == [{first_seq + 1, last_seq - 1}]
      assert skipped_seq in (first_seq + 1)..(last_seq - 1)

      :sys.replace_state(dispatcher, &%{&1 | advance: sandbox_advance(high: last_seq)})
      wake(dispatcher)

      assert %{cursor: ^last, sent_through: ^last_seq, unsent: []} = :sys.get_state(dispatcher)
      refute_received {:dispatched, _effects, _place}

      settle(dispatcher)
    end

    # The numbers the rows carry are final up to the limit: every save at or below it has ended.
    test "hands over the final limit the round reached" do
      {first_seq, _transaction_id, _at} = seed(200, @entity_id)
      seed(201, @entity_id)

      test_pid = self()

      handler = fn effects, _place, _sent, final_seq ->
        send(test_pid, {:final, effects, final_seq})
      end

      dispatcher =
        start_dispatcher!(
          advance: sandbox_advance(high: first_seq),
          cursor: {0, 0, 0},
          handler: handler
        )

      assert_receive {:final, [%{transaction_id: 200}, %{transaction_id: 201}], ^first_seq}, 1_000

      settle(dispatcher)
    end

    # A save still running held the limit back below rows already handed over, and its end moves
    # the limit past them with nothing new to read - which the clients holding them are told.
    test "hands over a round that reads nothing when it moves the final limit" do
      {first_seq, _transaction_id, _at} = seed(200, @entity_id)
      {last_seq, _transaction_id, _at} = seed(201, @entity_id)

      dispatcher = start_dispatcher!(advance: sandbox_advance(high: first_seq), cursor: {0, 0, 0})

      assert_receive {:dispatched, [%{transaction_id: 200}, %{transaction_id: 201}], {0, 0, 0}},
                     1_000

      refute_received {:limit_moved, _final_seq}

      :sys.replace_state(dispatcher, &%{&1 | advance: sandbox_advance(high: last_seq)})
      wake(dispatcher)

      assert_receive {:limit_moved, ^last_seq}, 1_000
      refute_received {:dispatched, _effects, _place}

      wake(dispatcher)

      refute_receive {:limit_moved, _final_seq}, 100

      settle(dispatcher)
    end

    # A limit below the place is a server that lost the commits above it, and the serials above
    # the limit go to other saves, whose effects reading on from the place would pass by.
    #
    # Kept as final in this run, so only the limit coming out below it can find the loss.
    test "stops the sessions and begins again at a final limit below its place" do
      place = seed(200, @entity_id)
      {seq, transaction_id, server_written_at} = place
      sync_tokens_digest = Oplog.sync_tokens_digest()
      above = {seq + 5, transaction_id, server_written_at}
      read_edge = start_read_edge!({above, sync_tokens_digest})
      :ok = ReadEdge.put_final(read_edge, {above, current_run()})

      dispatcher = start_dispatcher!(read_edge: read_edge)

      assert_receive :lost, 1_000

      assert %{cursor: ^place, sync_tokens_digest: new_sync_tokens_digest} =
               :sys.get_state(dispatcher)

      assert new_sync_tokens_digest == Oplog.sync_tokens_digest()
      refute new_sync_tokens_digest == sync_tokens_digest

      settle(dispatcher)
    end

    test "stops the sessions and begins again at the next final limit when the limit loses its entry" do
      seed(200, @entity_id)

      {:ok, rounds} = Agent.start_link(fn -> 0 end)
      advance = sandbox_advance()

      losing_on_second = fn state ->
        advanced = advance.(state)

        case Agent.get_and_update(rounds, &{&1 + 1, &1 + 1}) do
          2 -> %{advanced | losses: advanced.losses + 1}
          _round -> advanced
        end
      end

      dispatcher = start_dispatcher!(advance: losing_on_second)
      :sys.get_state(dispatcher)
      refute_received :lost
      sync_tokens_digest = Oplog.sync_tokens_digest()

      place = seed(201, @entity_id)
      wake(dispatcher)

      assert_receive :lost, 1_000
      assert :sys.get_state(dispatcher).cursor == place
      refute_received {:dispatched, _effects, _place}
      refute Oplog.sync_tokens_digest() == sync_tokens_digest

      settle(dispatcher)
    end

    test "begins again at a start place after a loss while a save holds the limit back" do
      seed(200, @entity_id)

      read_edge = start_read_edge!()
      dispatcher = start_dispatcher!(read_edge: read_edge)
      :sys.get_state(dispatcher)

      place = seed(201, @entity_id)
      seed(202, @entity_id)

      :sys.replace_state(
        dispatcher,
        &%{&1 | advance: sandbox_advance(running: ["a"]), start_place: start_place_at(place)}
      )

      :ok = crash_server()
      wake(dispatcher)

      assert_receive :lost, 1_000
      assert :sys.get_state(dispatcher).cursor == place
      refute_received {:dispatched, _effects, _place}
      assert ReadEdge.get(read_edge) == {place, Oplog.sync_tokens_digest()}

      settle(dispatcher)
    end

    test "stops the sessions and begins again at the next final limit when the server crashed" do
      seed(200, @entity_id)

      read_edge = start_read_edge!()
      dispatcher = start_dispatcher!(read_edge: read_edge)
      :sys.get_state(dispatcher)

      place = seed(201, @entity_id)
      :ok = crash_server()
      wake(dispatcher)

      assert_receive :lost, 1_000
      assert :sys.get_state(dispatcher).cursor == place
      refute_received {:dispatched, _effects, _place}
      assert ReadEdge.get(read_edge) == {place, Oplog.sync_tokens_digest()}

      settle(dispatcher)
    end

    test "stops no session when the server only restarted" do
      seed(200, @entity_id)

      {:ok, rounds} = Agent.start_link(fn -> 0 end)
      advance = sandbox_advance()

      # A clean restart keeps the digest of the sync tokens and moves the start time: the first
      # round reads in a run the test's transaction no longer does.
      restarted_after_first = fn state ->
        advanced = advance.(state)

        case Agent.get_and_update(rounds, &{&1 + 1, &1 + 1}) do
          1 -> %{advanced | run: Oplog.run_sync_tokens_digest(advanced.run) <> "/0"}
          _round -> advanced
        end
      end

      dispatcher = start_dispatcher!(advance: restarted_after_first)
      :sys.get_state(dispatcher)

      seed(201, @entity_id)
      wake(dispatcher)

      assert_receive {:dispatched, [%{transaction_id: 201}], _place}, 1_000
      refute_received :lost

      settle(dispatcher)
    end

    test "clears the read edge and changes the digest of the sync tokens before it stops the sessions" do
      place = seed(200, @entity_id)
      {seq, transaction_id, server_written_at} = place
      sync_tokens_digest = Oplog.sync_tokens_digest()
      read_edge = start_read_edge!()
      test_pid = self()

      dispatcher =
        start_dispatcher!(
          cursor: {seq + 5, transaction_id, server_written_at},
          on_loss: fn ->
            send(test_pid, {:lost, ReadEdge.get(read_edge), Oplog.sync_tokens_digest()})
          end,
          read_edge: read_edge
        )

      assert_receive {:lost, nil, new_sync_tokens_digest}, 1_000
      refute new_sync_tokens_digest == sync_tokens_digest

      :sys.get_state(dispatcher)
      assert ReadEdge.get(read_edge) == {place, new_sync_tokens_digest}

      settle(dispatcher)
    end

    # One that died between clearing the edge and stopping the sessions left the rest owed.
    test "finishes a recovery the dispatcher before it died in the middle of" do
      place = seed(200, @entity_id)
      sync_tokens_digest = Oplog.sync_tokens_digest()
      read_edge = start_read_edge!()
      :ok = ReadEdge.lose(read_edge, sync_tokens_digest)

      dispatcher = start_dispatcher!(read_edge: read_edge)

      assert_receive :lost, 1_000
      refute Oplog.sync_tokens_digest() == sync_tokens_digest
      assert committed_sync_tokens_digest() == sync_tokens_digest

      assert :sys.get_state(dispatcher).cursor == place
      assert ReadEdge.recovery(read_edge) == nil

      settle(dispatcher)
    end

    test "stops the sessions of a recovery left owed whose digest had changed already" do
      seed(200, @entity_id)
      sync_tokens_digest = Oplog.sync_tokens_digest()
      read_edge = start_read_edge!()
      :ok = ReadEdge.lose(read_edge, nil)

      dispatcher = start_dispatcher!(read_edge: read_edge)

      assert_receive :lost, 1_000
      assert Oplog.sync_tokens_digest() == sync_tokens_digest

      :sys.get_state(dispatcher)
      assert ReadEdge.recovery(read_edge) == nil

      settle(dispatcher)
    end

    # The first round after a crash finds no run, and one can find the run moved while it reads:
    # either leaves the limit as it was, and the log may be of a run that lost what was sent.
    test "sends nothing in a round that couldn't date the log" do
      place = seed(200, @entity_id)
      seed(201, @entity_id)

      advance = sandbox_advance()
      uncounted = fn limit -> %{advance.(limit) | counted: false} end

      dispatcher = start_dispatcher!(advance: uncounted, cursor: place)

      :sys.get_state(dispatcher)

      refute_received {:dispatched, _effects, _place}
      assert :sys.get_state(dispatcher).cursor == place

      settle(dispatcher)
    end

    test "sends nothing in a round that found a loss and couldn't change the digest of the sync tokens" do
      place = seed(200, @entity_id)
      {seq, transaction_id, server_written_at} = place
      Enum.each(1..5, fn _index -> take_serial() end)
      seed(201, @entity_id)

      failing = fn _old_sync_tokens_digest ->
        raise DBConnection.ConnectionError, "the connection dropped"
      end

      dispatcher =
        start_dispatcher!(
          advance: sandbox_advance(high: seq),
          cursor: {seq + 5, transaction_id, server_written_at},
          rotate_sync_tokens_digest: failing
        )

      assert is_binary(:sys.get_state(dispatcher).pending_rotation)
      refute_received {:dispatched, _effects, _place}

      settle(dispatcher)
    end

    test "stops the sessions once the digest of the sync tokens changes, though the first try failed" do
      place = seed(200, @entity_id)
      {seq, transaction_id, server_written_at} = place
      sync_tokens_digest = Oplog.sync_tokens_digest()
      read_edge = start_read_edge!()
      {:ok, tries} = Agent.start_link(fn -> 0 end)

      failing_once = fn old_sync_tokens_digest ->
        case Agent.get_and_update(tries, &{&1, &1 + 1}) do
          0 -> raise DBConnection.ConnectionError, "the connection dropped"
          _try -> Oplog.rotate_sync_tokens_digest(old_sync_tokens_digest)
        end
      end

      dispatcher =
        start_dispatcher!(
          cursor: {seq + 5, transaction_id, server_written_at},
          read_edge: read_edge,
          rotate_sync_tokens_digest: failing_once
        )

      :sys.get_state(dispatcher)
      refute_received :lost
      assert ReadEdge.get(read_edge) == nil

      # Saves passing the place, which hide that the limit came out below it.
      last = Enum.reduce(201..206, nil, fn save_tx, _last -> seed(save_tx, @entity_id) end)
      wake(dispatcher)

      assert_receive :lost, 1_000
      refute Oplog.sync_tokens_digest() == sync_tokens_digest

      :sys.get_state(dispatcher)
      assert ReadEdge.get(read_edge) == {last, Oplog.sync_tokens_digest()}

      settle(dispatcher)
    end

    test "stops no session while the limit keeps its entry" do
      seed(200, @entity_id)

      dispatcher = start_dispatcher!([])
      :sys.get_state(dispatcher)

      seed(201, @entity_id)
      wake(dispatcher)

      assert_receive {:dispatched, [%{transaction_id: 201}], _place}, 1_000
      refute_received :lost

      settle(dispatcher)
    end

    test "records how far it read, for whichever dispatcher replaces it" do
      seed(200, @entity_id)
      last = seed(201, @entity_id)

      read_edge = start_read_edge!()
      dispatcher = start_dispatcher!(cursor: {0, 0, 0}, read_edge: read_edge)

      assert_receive {:dispatched, [_first, _second], _place}, 1_000

      # The delivery is not the barrier. The handler is what sends it, and the place moves once
      # that handler RETURNS - so a read taken on the delivery alone races the round recording it.
      # A synchronous call is answered only after the round is over.
      :sys.get_state(dispatcher)

      # Past the effects just handed over rather than back at their place, which is the difference
      # between a replacement carrying on and one repeating what the client already has.
      assert ReadEdge.get(read_edge) == {last, Oplog.sync_tokens_digest()}

      settle(dispatcher)
    end

    test "moves past what it handed over, so a second wake repeats nothing" do
      seed(200, @entity_id)

      dispatcher = start_dispatcher!(cursor: {0, 0, 0})

      assert_receive {:dispatched, [%{transaction_id: 200}], _place}, 1_000

      wake(dispatcher)

      refute_receive {:dispatched, _effects, _place}, 100

      settle(dispatcher)
    end

    test "reads what was written since the last round" do
      dispatcher = start_dispatcher!([])
      start = :sys.get_state(dispatcher).cursor

      seed(200, @entity_id)
      wake(dispatcher)

      assert_receive {:dispatched, [%{transaction_id: 200}], ^start}, 1_000

      settle(dispatcher)
    end

    test "skips a round whose handler finds the data model under a hold, keeping its place" do
      seed(200, @entity_id)

      test_pid = self()
      {:ok, calls} = Agent.start_link(fn -> 0 end)

      handler = fn effects, place, _sent, _final_seq ->
        call = Agent.get_and_update(calls, &{&1 + 1, &1 + 1})
        send(test_pid, {:dispatched, call, effects, place})

        if call == 1, do: raise(Hologram.StaleDataModelError)
      end

      dispatcher = start_dispatcher!(cursor: {0, 0, 0}, handler: handler)

      assert_receive {:dispatched, 1, [%{transaction_id: 200}], {0, 0, 0}}, 1_000

      wake(dispatcher)
      assert_receive {:dispatched, 2, [%{transaction_id: 200}], {0, 0, 0}}, 1_000

      settle(dispatcher)
    end

    # A hot standby can't read the table of the sync token renewed on write loss, and a restore
    # drops the system tables for a while. Neither moves the log.
    test "keeps its place and its limit through a round that can't reach the database" do
      place = seed(200, @entity_id)

      test_pid = self()
      {:ok, rounds} = Agent.start_link(fn -> 0 end)
      advance = sandbox_advance()

      failing_after_first = fn state ->
        case Agent.get_and_update(rounds, &{&1 + 1, &1 + 1}) do
          1 ->
            advance.(state)

          round ->
            send(test_pid, {:round, round})
            raise DBConnection.ConnectionError, "the database went away"
        end
      end

      dispatcher = start_dispatcher!(advance: failing_after_first)
      limit = :sys.get_state(dispatcher).limit

      wake(dispatcher)
      assert_receive {:round, 2}, 1_000

      state = :sys.get_state(dispatcher)

      assert state.cursor == place
      assert state.limit == limit

      settle(dispatcher)
    end

    # The database it would read is as likely out of reach, and a read raising every round would
    # take the dispatcher down.
    test "sends nothing in a round that can't work out the limit" do
      seed(200, @entity_id)

      test_pid = self()
      {:ok, rounds} = Agent.start_link(fn -> 0 end)
      advance = sandbox_advance()

      failing_after_first = fn state ->
        case Agent.get_and_update(rounds, &{&1 + 1, &1 + 1}) do
          1 ->
            advance.(state)

          round ->
            send(test_pid, {:round, round})
            raise DBConnection.ConnectionError, "the database went away"
        end
      end

      dispatcher = start_dispatcher!(advance: failing_after_first, cursor: {0, 0, 0})

      assert_receive {:dispatched, [%{transaction_id: 200}], {0, 0, 0}}, 1_000

      seed(201, @entity_id)
      wake(dispatcher)

      assert_receive {:round, 2}, 1_000
      :sys.get_state(dispatcher)
      refute_received {:dispatched, _effects, _place}

      settle(dispatcher)
    end

    # Whether draining the mailbox happens before or after the log is read cannot be told
    # apart here: the sandbox runs the test inside one transaction, so nothing commits while the
    # dispatcher is working. The cluster scenario where transactions really commit while a
    # dispatcher is working is where the placement is proven.
    test "keeps reading after a wake that arrives with nothing behind it" do
      seed(200, @entity_id)

      dispatcher = start_dispatcher!(cursor: {0, 0, 0})

      assert_receive {:dispatched, [%{transaction_id: 200}], _place}, 1_000

      wake(dispatcher)
      wake(dispatcher)

      assert Process.alive?(dispatcher)
      refute_receive {:dispatched, _effects, _place}, 100

      settle(dispatcher)
    end
  end

  # A save that rolls back or loses its connection announces nothing, so without a look of its own
  # a round waiting for one would wait for the poll.
  describe "handle :recheck" do
    test "looks again soon while a round waits for a save" do
      dispatcher = start_dispatcher!(advance: sandbox_advance(running: ["a"]))

      :erlang.trace(dispatcher, true, [:receive])

      assert_receive {:trace, ^dispatcher, :receive, :recheck}, @poll_timeout_ms
      assert_receive {:trace, ^dispatcher, :receive, :recheck}, @poll_timeout_ms

      settle(dispatcher)
    end

    test "doesn't look again when no round waits" do
      # A look scheduled at startup would still be pending, so the state shows it.
      dispatcher = start_dispatcher!(recheck_interval_ms: 60_000)

      :erlang.trace(dispatcher, true, [:receive])

      refute_receive {:trace, ^dispatcher, :receive, :recheck}, 100
      refute :sys.get_state(dispatcher).recheck_scheduled

      settle(dispatcher)
    end

    test "keeps one look scheduled however many rounds run meanwhile" do
      dispatcher =
        start_dispatcher!(advance: sandbox_advance(running: ["a"]), recheck_interval_ms: 200)

      :erlang.trace(dispatcher, true, [:receive, :monotonic_timestamp])

      wake(dispatcher)
      wake(dispatcher)

      # Timed where the dispatcher took them, so a test process slow to resume can't make the look
      # scheduled one interval later read as a second one waiting.
      assert_receive {:trace_ts, ^dispatcher, :receive, :recheck, first_at}, @poll_timeout_ms
      assert_receive {:trace_ts, ^dispatcher, :receive, :recheck, second_at}, @poll_timeout_ms

      assert System.convert_time_unit(second_at - first_at, :native, :millisecond) >= 150

      settle(dispatcher)
    end
  end

  describe "handle :recheck, while the published limit is unchecked" do
    test "looks again soon" do
      dispatcher = start_dispatcher!(final_checked: fn -> false end, unchecked_retry_ms: 20)

      :erlang.trace(dispatcher, true, [:receive])

      assert_receive {:trace, ^dispatcher, :receive, :recheck}, @poll_timeout_ms
      assert_receive {:trace, ^dispatcher, :receive, :recheck}, @poll_timeout_ms

      settle(dispatcher)
    end

    test "stops looking again once it's checked" do
      {:ok, checked_agent} = Agent.start_link(fn -> false end)

      dispatcher =
        start_dispatcher!(
          final_checked: fn -> Agent.get(checked_agent, & &1) end,
          unchecked_retry_ms: 20
        )

      :erlang.trace(dispatcher, true, [:receive])

      assert_receive {:trace, ^dispatcher, :receive, :recheck}, @poll_timeout_ms

      Agent.update(checked_agent, fn _checked -> true end)

      # The look scheduled before can still come, and its round schedules none.
      wait_until(fn -> not :sys.get_state(dispatcher).recheck_scheduled end)
      flush_rechecks(dispatcher)

      refute_receive {:trace, ^dispatcher, :receive, :recheck}, 100

      settle(dispatcher)
    end

    test "waits twice as long each look, up to the poll interval" do
      dispatcher =
        start_dispatcher!(
          final_checked: fn -> false end,
          poll_interval_ms: 120,
          unchecked_retry_ms: 20
        )

      :erlang.trace(dispatcher, true, [:receive, :monotonic_timestamp])

      # Timed where the dispatcher took them, so a test process slow to resume can't shorten a wait.
      looked_at =
        for _look <- 1..5 do
          assert_receive {:trace_ts, ^dispatcher, :receive, :recheck, at}, @poll_timeout_ms
          at
        end

      waits =
        looked_at
        |> Enum.chunk_every(2, 1, :discard)
        |> Enum.map(fn [earlier, later] ->
          System.convert_time_unit(later - earlier, :native, :millisecond)
        end)

      for {wait, at_least} <- Enum.zip(waits, [40, 80, 120, 120]) do
        assert wait >= at_least
      end

      assert :sys.get_state(dispatcher).unchecked_retry_next_ms == 120

      settle(dispatcher)
    end

    test "starts the wait over once it's checked" do
      {:ok, checked_agent} = Agent.start_link(fn -> false end)

      dispatcher =
        start_dispatcher!(
          final_checked: fn -> Agent.get(checked_agent, & &1) end,
          unchecked_retry_ms: 20
        )

      # At least, since each value lasts only until the look scheduled with it comes.
      wait_until(fn -> (:sys.get_state(dispatcher).unchecked_retry_next_ms || 0) >= 160 end)

      Agent.update(checked_agent, fn _checked -> true end)

      # The look scheduled before still comes, and its round finds the limit checked.
      wait_until(fn -> not :sys.get_state(dispatcher).recheck_scheduled end)

      assert :sys.get_state(dispatcher).unchecked_retry_next_ms == nil

      # A first delay no look scheduled with it can end before the state is read.
      :sys.replace_state(dispatcher, &%{&1 | unchecked_retry_ms: :timer.seconds(30)})

      Agent.update(checked_agent, fn _checked -> false end)
      wake(dispatcher)

      # The look just scheduled waits the first delay, so the next one would wait twice that.
      assert :sys.get_state(dispatcher).unchecked_retry_next_ms == :timer.seconds(60)

      settle(dispatcher)
    end

    # A first delay no look scheduled with it can end during the test, so the look stays pending.
    test "starts the wait over when it's checked while a look is pending" do
      {:ok, checked_agent} = Agent.start_link(fn -> false end)

      dispatcher =
        start_dispatcher!(
          final_checked: fn -> Agent.get(checked_agent, & &1) end,
          unchecked_retry_ms: :timer.seconds(30)
        )

      wait_until(fn ->
        :sys.get_state(dispatcher).unchecked_retry_next_ms == :timer.seconds(60)
      end)

      Agent.update(checked_agent, fn _checked -> true end)
      wake(dispatcher)

      state = :sys.get_state(dispatcher)

      assert state.recheck_scheduled
      assert state.unchecked_retry_next_ms == nil

      settle(dispatcher)
    end
  end

  defp flush_rechecks(dispatcher) do
    receive do
      {:trace, ^dispatcher, :receive, _message} -> flush_rechecks(dispatcher)
    after
      0 -> :ok
    end
  end

  describe "prepared transactions" do
    test "warns when one holds the final limit back for over a minute" do
      dispatcher = start_dispatcher!(advance: sandbox_advance(running: ["-1/123"]))

      # A recheck can run as soon as the state is backdated, so the capture starts first.
      log =
        capture_log(fn ->
          since = System.monotonic_time(:millisecond) - @prepared_warning_ms
          :sys.replace_state(dispatcher, &%{&1 | prepared_since: since})

          wake(dispatcher)
          :sys.get_state(dispatcher)
        end)

      assert log =~ "a prepared transaction holding the serial lock has held back sync"

      settle(dispatcher)
    end

    test "warns once while the same stretch lasts" do
      dispatcher = start_dispatcher!(advance: sandbox_advance(running: ["-1/123"]))

      first_log =
        capture_log(fn ->
          since = System.monotonic_time(:millisecond) - @prepared_warning_ms
          :sys.replace_state(dispatcher, &%{&1 | prepared_since: since})

          wake(dispatcher)
          :sys.get_state(dispatcher)
        end)

      log =
        capture_log(fn ->
          wake(dispatcher)
          :sys.get_state(dispatcher)
        end)

      assert first_log =~ "prepared transaction"
      refute log =~ "prepared transaction"

      settle(dispatcher)
    end

    test "doesn't warn while it has held the limit back for less than a minute" do
      dispatcher = start_dispatcher!(advance: sandbox_advance(running: ["-1/123"]))

      log =
        capture_log(fn ->
          wake(dispatcher)
          :sys.get_state(dispatcher)
        end)

      refute log =~ "prepared transaction"

      settle(dispatcher)
    end

    test "doesn't count a save a session runs" do
      dispatcher = start_dispatcher!(advance: sandbox_advance(running: ["3/123"]))

      assert :sys.get_state(dispatcher).prepared_since == nil

      settle(dispatcher)
    end
  end

  describe "sync not started" do
    test "warns when it hasn't started for over a minute, naming the saves it waits for" do
      dispatcher = start_dispatcher!(advance: sandbox_advance(running: ["4/56", "3/123"]))

      # A recheck can run as soon as the state is backdated, so the capture starts first.
      log =
        capture_log(fn ->
          since = System.monotonic_time(:millisecond) - @unstarted_warning_ms
          :sys.replace_state(dispatcher, &%{&1 | unstarted_since: since})

          wake(dispatcher)
          :sys.get_state(dispatcher)
        end)

      assert log =~
               "sync on this node hasn't started for over a minute, waiting for these saves " <>
                 "to end: 3/123, 4/56."

      settle(dispatcher)
    end

    test "warns naming no saves when none hold it back" do
      # A counted round with no limit and no saves to wait for, as when the start place read keeps
      # failing or naming another server run.
      dispatcher = start_dispatcher!(advance: fn limit -> %{limit | counted: true} end)

      log =
        capture_log(fn ->
          since = System.monotonic_time(:millisecond) - @unstarted_warning_ms
          :sys.replace_state(dispatcher, &%{&1 | unstarted_since: since})

          wake(dispatcher)
          :sys.get_state(dispatcher)
        end)

      assert log =~
               "sync on this node hasn't started for over a minute: the start place read keeps " <>
                 "failing or naming another server run. See the debug log."

      refute log =~ "waiting for these saves"

      settle(dispatcher)
    end

    test "warns once while the same stretch lasts" do
      dispatcher = start_dispatcher!(advance: sandbox_advance(running: ["3/123"]))

      first_log =
        capture_log(fn ->
          since = System.monotonic_time(:millisecond) - @unstarted_warning_ms
          :sys.replace_state(dispatcher, &%{&1 | unstarted_since: since})

          wake(dispatcher)
          :sys.get_state(dispatcher)
        end)

      log =
        capture_log(fn ->
          wake(dispatcher)
          :sys.get_state(dispatcher)
        end)

      assert first_log =~ "hasn't started"
      refute log =~ "hasn't started"

      settle(dispatcher)
    end

    test "doesn't warn while it has gone without a place for less than a minute" do
      dispatcher = start_dispatcher!(advance: sandbox_advance(running: ["3/123"]))

      log =
        capture_log(fn ->
          wake(dispatcher)
          :sys.get_state(dispatcher)
        end)

      refute log =~ "hasn't started"
      assert is_integer(:sys.get_state(dispatcher).unstarted_since)

      settle(dispatcher)
    end

    test "doesn't warn once it has a place" do
      place = seed(200, @entity_id)
      dispatcher = start_dispatcher!(advance: sandbox_advance(running: ["3/123"]))

      log =
        capture_log(fn ->
          since = System.monotonic_time(:millisecond) - @unstarted_warning_ms

          :sys.replace_state(
            dispatcher,
            &%{&1 | start_place: start_place_at(place), unstarted_since: since}
          )

          wake(dispatcher)
          :sys.get_state(dispatcher)
        end)

      refute log =~ "hasn't started"

      state = :sys.get_state(dispatcher)
      assert state.cursor == place
      assert state.unstarted_since == nil

      settle(dispatcher)
    end
  end

  describe "handle :notification" do
    test "listens for appends on the channel they announce themselves on" do
      {:ok, notifications} = start_supervised({NotificationsStub, reply_to: self()})

      dispatcher = start_dispatcher!(notifications: notifications)

      assert_receive {:listening, channel}, 1_000
      assert channel == Oplog.channel()

      settle(dispatcher)
    end

    # A connection that opens after booting has not opened yet when the dispatcher starts, so this
    # is the answer it gets on a cold node - and refusing it would fail the dispatcher for the one
    # reason the connection is allowed to open late.
    test "takes the channel that will be listened on once the connection opens" do
      {:ok, notifications} =
        start_supervised({NotificationsStub, answer: :eventually, reply_to: self()})

      dispatcher = start_dispatcher!(notifications: notifications)

      assert_receive {:listening, _channel}, 1_000

      # Asked for its state rather than checked for a pulse: the listen happens in the continue,
      # which runs after start_link returns, so a refusal of that answer kills the process a moment
      # later. A call queues behind the continue and answers only if it got through.
      assert {_seq, _transaction_id, _at} = :sys.get_state(dispatcher).cursor

      settle(dispatcher)
    end

    test "reads the log when an append announces itself" do
      dispatcher = start_dispatcher!([])
      :sys.get_state(dispatcher)

      seed(200, @entity_id)
      send(dispatcher, {:notification, self(), make_ref(), Oplog.channel(), ""})

      assert_receive {:dispatched, [%{transaction_id: 200}], _place}, 1_000

      settle(dispatcher)
    end
  end

  describe "handle :poll" do
    test "reads the log again after the poll interval, without being told to" do
      dispatcher = start_dispatcher!(poll_interval_ms: @armed_poll_interval_ms)
      :sys.get_state(dispatcher)

      seed(200, @entity_id)

      assert_receive {:dispatched, [%{transaction_id: 200}], _place}, @poll_timeout_ms

      settle(dispatcher)
    end

    # A round over an unchanged log hands nothing over, so the polls after the first are
    # invisible from the outside - tracing what the dispatcher receives is what tells a timer
    # that rescheduled itself apart from one that fired once and stopped.
    test "keeps polling" do
      dispatcher = start_dispatcher!([])

      :erlang.trace(dispatcher, true, [:receive])

      # The poll handed over by hand is the one that arms a timer - anything after it came from
      # that timer, and could only have come from the handler arming another.
      arm_polling(dispatcher)
      assert_receive {:trace, ^dispatcher, :receive, :poll}, @poll_timeout_ms
      assert_receive {:trace, ^dispatcher, :receive, :poll}, @poll_timeout_ms

      settle(dispatcher)
    end
  end
end
