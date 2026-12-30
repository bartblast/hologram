defmodule Hologram.Realtime.SSE.ReadSyncStartTest do
  # async: false - a hold on the data model is one persistent term for the whole node.
  use Hologram.Test.FixtureDatabaseCase, async: false

  import ExUnit.CaptureLog
  import Hologram.Realtime.SSE
  import Hologram.Test.Stubs
  import Mox, only: [stub: 3]

  alias Hologram.DB.Connection
  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.DB.ModelHistory
  alias Hologram.DB.Oplog
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Migration.History
  alias Hologram.Policy
  alias Hologram.Sync.Cursor
  alias Hologram.Sync.Frame
  alias Hologram.Sync.Lens
  alias Hologram.Sync.Rebuild
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.WriteBatch.Record

  @cursor_digest "00112233445566778899aabbccddeeff"
  @entity_id "02y1zRviSAYGVwSyzxs4q7"
  @policy_digest "0123456789abcdef0123456789abcdef"
  @replica_id "0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e0f"
  @synced_types [Module2]

  use_module_stub :query_cache

  # The rules this build enforces, stood in the cache so a test can name them: hashing the suite's
  # whole model reads derived field definitions no test of the sync start puts.
  setup do
    on_exit(&Policy.reset_model_facts_cache/0)

    :persistent_term.put({Policy, :cursor_digest}, @cursor_digest)
    :persistent_term.put({Policy, :digest}, @policy_digest)

    setup_query_cache(QueryCacheStub, false)

    :persistent_term.put(QueryCacheStub.persistent_term_key(), %{
      lazy_types: [],
      permission_checking?: false,
      synced_types: @synced_types
    })

    :ok
  end

  # Has the calling process use an instance leased to a test.
  defp lease_instance do
    start_supervised!(Store)

    instance = Instance.new("my_db")
    Instance.put_current(instance)

    instance
  end

  defp log_lines(log) do
    log
    |> String.trim()
    |> String.split("\n")
  end

  # The digest a place filled by this build names its types by.
  defp types_digest, do: Cursor.types_digest(@synced_types, [], false, History.client_digest())

  defp seed do
    %{data_model_id: ModelHistory.model_id(Model.digest()), entity_id: @entity_id}
    |> insert_oplog_row()
    |> Oplog.place()
  end

  # Starting a sync reads the data model after the handshake found it released, and a live reload
  # can hold it in between - the client then waits for the compile like one arriving under the
  # hold, rather than the stream raising.
  # The session reads the gap again for itself, and that read has to answer at the same doors the
  # start read did, under the same rules and types.
  describe "sync_session_opts/4" do
    defp gap_reader(cursor, rebuild_seq \\ 0) do
      start = %{
        cursor: cursor,
        cursor_digest: @cursor_digest,
        rebuild_seq: rebuild_seq,
        rules: nil,
        types_digest: types_digest()
      }

      connection = %{applied_seq: nil, replica_id: nil}

      sync_session_opts(nil, MyApp.Page, start, connection)[:read_gap]
    end

    test "hands the session a gap reader that reads past a place filled under the same rules and types" do
      place = seed()

      assert {:ok, []} =
               gap_reader(
                 Cursor.encode(
                   place,
                   Oplog.sync_tokens_digest(),
                   @cursor_digest,
                   types_digest(),
                   0
                 )
               ).()
    end

    test "hands the session a gap reader that refuses a place filled with other types" do
      place = seed()

      cursor =
        Cursor.encode(
          place,
          Oplog.sync_tokens_digest(),
          @cursor_digest,
          Cursor.types_digest([], [], false, Model.digest()),
          0
        )

      assert gap_reader(cursor).() == {:full_resync, :synced_types}
    end

    test "hands the session a gap reader that refuses a place filled under another model" do
      place = seed()

      cursor =
        Cursor.encode(
          place,
          Oplog.sync_tokens_digest(),
          @cursor_digest,
          Cursor.types_digest(@synced_types, [], false, "0ld"),
          0
        )

      assert gap_reader(cursor).() == {:full_resync, :synced_types}
    end

    test "hands the session a gap reader that refuses a place judged under other rules" do
      place = seed()

      cursor =
        Cursor.encode(
          place,
          Oplog.sync_tokens_digest(),
          "fedcba9876543210fedcba9876543210",
          types_digest(),
          0
        )

      assert gap_reader(cursor).() == {:full_resync, :policy_digest}
    end

    test "hands the session a gap reader that refuses a place from before the start's rebuild" do
      cursor =
        Cursor.encode(seed(), Oplog.sync_tokens_digest(), @cursor_digest, types_digest(), 2)

      assert gap_reader(cursor, 3).() == {:full_resync, :rebuild}
    end

    test "hands the session a gap reader that reads past a place of the start's rebuild" do
      cursor =
        Cursor.encode(seed(), Oplog.sync_tokens_digest(), @cursor_digest, types_digest(), 3)

      assert gap_reader(cursor, 3).() == {:ok, []}
    end
  end

  describe "read_sync_start/5" do
    test "waits for the compile when a hold began before the rules a stale client is handed" do
      on_exit(&Model.release/0)

      Model.hold()

      assert read_sync_start("1.2.0123.4567", nil, @policy_digest, true, true) == :held
    end

    # Every start names the model its rows are read under in the types digest, which is what meets
    # the hold.
    test "waits for the compile when a hold began before a first arrival's start" do
      on_exit(&Model.release/0)

      Model.hold()

      assert read_sync_start(nil, nil, @policy_digest, false, true) == :held
    end

    # A place the log still reaches, and an effect after it the client missed: the hold meets the
    # data model digest the place is compared against before the gap is.
    test "waits for the compile when a hold began before a returning client's catch-up" do
      on_exit(&Model.release/0)

      place = seed()
      seed()

      # Named before the hold, which refuses the data model digest a place names.
      cursor = Cursor.encode(place, Oplog.sync_tokens_digest(), @cursor_digest, types_digest(), 0)

      Model.hold()

      assert read_sync_start(cursor, nil, @policy_digest, false, true) == :held
    end

    # A compile held and released between the handshake and these reads leaves them read under
    # rules other than the ones the handshake compared the client's with.
    test "starts over when the rules changed after the handshake" do
      assert read_sync_start(nil, nil, "fedcba9876543210fedcba9876543210", false, true) ==
               :rules_changed
    end

    # The rules can change between these reads in what only a cursor names, a compared value the
    # browser never sees. Moved when the query cache is read, which the start does after it reads
    # the cursor digest.
    test "starts over when the rules a cursor names changed during the start reads" do
      stub(QueryCacheMock, :persistent_term_key, fn ->
        :persistent_term.put({Policy, :cursor_digest}, "fedcba9876543210fedcba9876543210")

        QueryCacheStub.persistent_term_key()
      end)

      assert read_sync_start(nil, nil, @policy_digest, false, true) == :rules_changed
    end

    # The cursor names the rules by the keyed digest, not by the policy digest the browser holds.
    test "sends everything again to a client whose place names the policy digest" do
      place = seed()

      cursor = Cursor.encode(place, Oplog.sync_tokens_digest(), @policy_digest, types_digest(), 0)

      assert {:ok, %{cursor: nil, resync_reason: :policy_digest}} =
               read_sync_start(cursor, nil, @policy_digest, false, true)
    end

    test "reads nothing for a client arriving for the first time with current rules" do
      assert read_sync_start(nil, nil, @policy_digest, false, true) ==
               {:ok,
                %{
                  check_refused?: false,
                  cursor: nil,
                  cursor_digest: @cursor_digest,
                  lens: nil,
                  rebuild_seq: 0,
                  resync_reason: nil,
                  rules: nil,
                  synced_types: nil,
                  types_digest: types_digest()
                }}
    end

    # The session reads the gap for itself, so what travels on is where it reads from.
    test "hands on where a returning client resumes from" do
      place = seed()
      seed()

      cursor = Cursor.encode(place, Oplog.sync_tokens_digest(), @cursor_digest, types_digest(), 0)

      assert read_sync_start(cursor, nil, @policy_digest, false, true) ==
               {:ok,
                %{
                  check_refused?: false,
                  cursor: cursor,
                  cursor_digest: @cursor_digest,
                  lens: nil,
                  rebuild_seq: 0,
                  resync_reason: nil,
                  rules: nil,
                  synced_types: nil,
                  types_digest: types_digest()
                }}
    end

    # A client that has to be sent everything again resumes from nowhere - a cursor handed on would
    # have the session replay a gap for a client being told to drop its store.
    test "hands on no place to resume from for a client sent everything again" do
      place = seed()

      cursor =
        Cursor.encode(
          place,
          Oplog.sync_tokens_digest(),
          "fedcba9876543210fedcba9876543210",
          types_digest(),
          0
        )

      assert read_sync_start(cursor, nil, @policy_digest, false, true) ==
               {:ok,
                %{
                  check_refused?: false,
                  cursor: nil,
                  cursor_digest: @cursor_digest,
                  lens: nil,
                  rebuild_seq: 0,
                  resync_reason: :policy_digest,
                  rules: nil,
                  synced_types: nil,
                  types_digest: types_digest()
                }}
    end

    # A migration can change rows at rest with nothing in the log to say so, and a tab built against
    # an older model keeps the rows it holds across the deploy.
    test "sends everything again to a client filled under another model" do
      place = seed()

      cursor =
        Cursor.encode(
          place,
          Oplog.sync_tokens_digest(),
          @cursor_digest,
          Cursor.types_digest(@synced_types, [], false, "0ld"),
          0
        )

      assert read_sync_start(cursor, nil, @policy_digest, false, true) ==
               {:ok,
                %{
                  check_refused?: false,
                  cursor: nil,
                  cursor_digest: @cursor_digest,
                  lens: nil,
                  rebuild_seq: 0,
                  resync_reason: :synced_types,
                  rules: nil,
                  synced_types: nil,
                  types_digest: types_digest()
                }}
    end

    # A migration that ends at the same model can still change what the rows at rest mean, so a
    # place filled under a build of the same model with fewer migration files isn't resumed.
    test "sends everything again to a client filled under the same model with other migration files" do
      on_exit(&History.reset_cache/0)

      client_digest = History.client_digest(Model.digest(), ["20260101000000000"])
      :persistent_term.put({History, :client_digest, Model.digest()}, client_digest)

      cursor =
        Cursor.encode(
          seed(),
          Oplog.sync_tokens_digest(),
          @cursor_digest,
          Cursor.types_digest(@synced_types, [], false, Model.digest()),
          0
        )

      assert {:ok, %{cursor: nil, resync_reason: :synced_types, types_digest: types_digest}} =
               read_sync_start(cursor, nil, @policy_digest, false, true)

      assert types_digest == Cursor.types_digest(@synced_types, [], false, client_digest)
    end

    # A client of another model is sent only the types its bundle names, and its place names those -
    # here none, where the build syncs `Module2`.
    test "names the types an old client is served in the place it is handed" do
      serving = %{lens: :a_lens, data_model_digest: Model.digest(), types: []}

      assert {:ok, start} = read_sync_start(nil, nil, @policy_digest, false, true, serving)

      assert start.lens == :a_lens
      assert start.synced_types == []
      assert start.types_digest == Cursor.types_digest([], [], false, Model.digest())
    end

    # A deploy changing a type's sync mode moves no row, so the place names which types sync lazily.
    test "names the types the build syncs lazily in the place it is handed" do
      :persistent_term.put(QueryCacheStub.persistent_term_key(), %{
        lazy_types: [Module2],
        permission_checking?: false,
        synced_types: @synced_types
      })

      assert {:ok, start} = read_sync_start(nil, nil, @policy_digest, false, true)

      assert start.types_digest ==
               Cursor.types_digest(@synced_types, [Module2], false, Model.digest())

      refute start.types_digest == types_digest()
    end

    # Of an old client's types, only those it is served: here none, where the build syncs `Module2`
    # lazily.
    test "names no lazy type an old client isn't served in the place it is handed" do
      :persistent_term.put(QueryCacheStub.persistent_term_key(), %{
        lazy_types: [Module2],
        permission_checking?: false,
        synced_types: @synced_types
      })

      serving = %{lens: :a_lens, data_model_digest: Model.digest(), types: []}

      assert {:ok, start} = read_sync_start(nil, nil, @policy_digest, false, true, serving)

      assert start.types_digest == Cursor.types_digest([], [], false, Model.digest())
    end

    # A live reload between the handshake and these reads can change the model the old client's lens
    # translates from, and the start is made again from the handshake.
    test "starts over when the model changed under an old client's lens after the handshake" do
      serving = %{lens: :a_lens, data_model_digest: "0ld", types: [Module2]}

      assert read_sync_start(nil, nil, @policy_digest, false, true, serving) == :rules_changed
    end

    test "names the types an old client is served, not the build's, in the place it resumes from" do
      place = seed()

      # Filled with the build's own types, which the old client isn't served.
      cursor = Cursor.encode(place, Oplog.sync_tokens_digest(), @cursor_digest, types_digest(), 0)

      serving = %{lens: :a_lens, data_model_digest: Model.digest(), types: []}

      assert {:ok, %{cursor: nil, resync_reason: :synced_types}} =
               read_sync_start(cursor, nil, @policy_digest, false, true, serving)
    end

    # A deploy that starts syncing a type moves no row of it, so only the place's own record of the
    # types says the client was filled without it.
    test "sends everything again to a client filled with other types" do
      place = seed()

      cursor =
        Cursor.encode(
          place,
          Oplog.sync_tokens_digest(),
          @cursor_digest,
          Cursor.types_digest([], [], false, Model.digest()),
          0
        )

      assert read_sync_start(cursor, nil, @policy_digest, false, true) ==
               {:ok,
                %{
                  check_refused?: false,
                  cursor: nil,
                  cursor_digest: @cursor_digest,
                  lens: nil,
                  rebuild_seq: 0,
                  resync_reason: :synced_types,
                  rules: nil,
                  synced_types: nil,
                  types_digest: types_digest()
                }}
    end
  end

  describe "read_sync_start/5, rebuild seq" do
    setup do
      seq = Rebuild.seq()
      on_exit(fn -> Rebuild.put_seq(seq) end)

      Rebuild.put_seq(3)
    end

    test "is the node's for a client arriving for the first time" do
      assert {:ok, %{cursor: nil, rebuild_seq: 3}} =
               read_sync_start(nil, nil, @policy_digest, false, true)
    end

    test "is the node's for a client that's filled again without its place being asked about" do
      cursor =
        Cursor.encode(seed(), Oplog.sync_tokens_digest(), @cursor_digest, types_digest(), 5)

      assert {:ok, %{cursor: nil, rebuild_seq: 3}} =
               read_sync_start(cursor, nil, @policy_digest, false, false)
    end

    test "is the node's for a client sent everything again" do
      cursor =
        Cursor.encode(
          seed(),
          Oplog.sync_tokens_digest(),
          "fedcba9876543210fedcba9876543210",
          types_digest(),
          5
        )

      assert {:ok, %{cursor: nil, rebuild_seq: 3, resync_reason: :policy_digest}} =
               read_sync_start(cursor, nil, @policy_digest, false, true)
    end

    test "is the node's for a client with a lower one, which is sent everything again" do
      cursor =
        Cursor.encode(seed(), Oplog.sync_tokens_digest(), @cursor_digest, types_digest(), 2)

      assert {:ok, %{cursor: nil, rebuild_seq: 3, resync_reason: :rebuild}} =
               read_sync_start(cursor, nil, @policy_digest, false, true)
    end

    test "is the node's for a client resuming with the same one" do
      cursor =
        Cursor.encode(seed(), Oplog.sync_tokens_digest(), @cursor_digest, types_digest(), 3)

      assert {:ok, %{cursor: ^cursor, rebuild_seq: 3, resync_reason: nil}} =
               read_sync_start(cursor, nil, @policy_digest, false, true)
    end

    test "is the client's own for one resuming with a higher one" do
      cursor =
        Cursor.encode(seed(), Oplog.sync_tokens_digest(), @cursor_digest, types_digest(), 5)

      assert {:ok, %{cursor: ^cursor, rebuild_seq: 5, resync_reason: nil}} =
               read_sync_start(cursor, nil, @policy_digest, false, true)
    end
  end

  describe "read_sync_start/6 on a pool that turns its reads away" do
    # The session's own gap read answers the same doors once its turn comes, so the client resumes
    # from its cursor rather than the stream raising.
    test "resumes a returning client from its cursor with no resync reason" do
      place = seed()
      cursor = Cursor.encode(place, Oplog.sync_tokens_digest(), @cursor_digest, types_digest(), 0)

      log =
        capture_log(fn ->
          assert {:ok, %{check_refused?: true, cursor: ^cursor, resync_reason: nil}} =
                   run_on_refusing_pool(fn ->
                     read_sync_start(cursor, nil, @policy_digest, false, true)
                   end)
        end)

      assert log =~ "the database pool turned away a sync stream's catch-up check"
    end

    # A wave of refused starts logs a warning each, and the pool explains its refusal over several
    # lines.
    test "says what happened in one line" do
      place = seed()
      cursor = Cursor.encode(place, Oplog.sync_tokens_digest(), @cursor_digest, types_digest(), 0)

      log =
        capture_log(fn ->
          run_on_refusing_pool(fn ->
            read_sync_start(cursor, nil, @policy_digest, false, true)
          end)
        end)

      assert [line] = log_lines(log)
      assert line =~ "connection not available and request was dropped from queue"
    end

    test "warns while the lease of the stream's test database goes on" do
      place = seed()
      cursor = Cursor.encode(place, Oplog.sync_tokens_digest(), @cursor_digest, types_digest(), 0)
      lease_instance()

      log =
        capture_log(fn ->
          run_on_refusing_pool(fn ->
            read_sync_start(cursor, nil, @policy_digest, false, true)
          end)
        end)

      assert log =~ "the database pool turned away a sync stream's catch-up check"
    end

    test "says nothing once the lease of the stream's test database is ending" do
      place = seed()
      cursor = Cursor.encode(place, Oplog.sync_tokens_digest(), @cursor_digest, types_digest(), 0)
      Store.put_ending(lease_instance())

      log =
        capture_log(fn ->
          assert {:ok, %{check_refused?: true, cursor: ^cursor, resync_reason: nil}} =
                   run_on_refusing_pool(fn ->
                     read_sync_start(cursor, nil, @policy_digest, false, true)
                   end)
        end)

      assert log == ""
    end

    # The rebuild a place names is compared before anything is read.
    test "still tells a client behind the node's rebuild to resync" do
      seq = Rebuild.seq()
      on_exit(fn -> Rebuild.put_seq(seq) end)

      Rebuild.put_seq(3)

      cursor =
        Cursor.encode(seed(), Oplog.sync_tokens_digest(), @cursor_digest, types_digest(), 2)

      assert {:ok, %{check_refused?: false, cursor: nil, resync_reason: :rebuild}} =
               run_on_refusing_pool(fn ->
                 read_sync_start(cursor, nil, @policy_digest, false, true)
               end)
    end

    # The rules and types a place names are compared before anything is read.
    test "still tells a cursor judged under other rules to resync" do
      place = seed()

      cursor =
        Cursor.encode(
          place,
          Oplog.sync_tokens_digest(),
          "fedcba9876543210fedcba9876543210",
          types_digest(),
          0
        )

      assert {:ok, %{check_refused?: false, cursor: nil, resync_reason: :policy_digest}} =
               run_on_refusing_pool(fn ->
                 read_sync_start(cursor, nil, @policy_digest, false, true)
               end)
    end
  end

  describe "start_applied_seq/2" do
    setup do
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

      :ok
    end

    test "answers nil for no replica" do
      assert start_applied_seq(%{check_refused?: false}, nil) == nil
    end

    test "reads how far the replica's batches are applied" do
      assert start_applied_seq(%{check_refused?: false}, @replica_id) == 5
    end

    # The pool just turned the check away, so the session reads it on sync's pool instead.
    test "leaves it to the session after a refused check" do
      assert start_applied_seq(%{check_refused?: true}, @replica_id) == :unread
    end

    # A session filling a client in place of one that couldn't catch it up reads it on sync's pool.
    test "leaves it to the session when the start says not to read it" do
      assert start_applied_seq(%{check_refused?: false, reads_applied_seq?: false}, @replica_id) ==
               :unread
    end
  end

  describe "read_applied_seq/1" do
    test "answers nil for no replica" do
      assert read_applied_seq(nil) == nil
    end

    test "answers how far the replica's batches are applied" do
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

      assert read_applied_seq(@replica_id) == 5
    end

    test "answers :unread when the pool turns the read away" do
      log =
        capture_log(fn ->
          assert run_on_refusing_pool(fn -> read_applied_seq(@replica_id) end) == :unread
        end)

      assert log =~ "the database pool turned away a sync stream's count of applied batches"
    end

    test "says nothing of it once the lease of the stream's test database is ending" do
      Store.put_ending(lease_instance())

      log =
        capture_log(fn ->
          assert run_on_refusing_pool(fn -> read_applied_seq(@replica_id) end) == :unread
        end)

      assert log == ""
    end
  end

  describe "check_handshake/1" do
    # The lens of an old client is worked out from the migration history, which nothing has read
    # yet, so the pool is asked for it.
    setup do
      on_exit(&Lens.reset_cache/0)

      Lens.reset_cache()

      greeting = %{
        cursor: nil,
        data_model_digest: "0ld",
        page: MyApp.BoardPage,
        protocol_version: Frame.protocol_version(),
        synced_types: ["MyApp.OldTask"]
      }

      %{greeting: greeting}
    end

    test "answers :refused when the pool turns away an old client's migration history", %{
      greeting: greeting
    } do
      log =
        capture_log(fn ->
          assert run_on_refusing_pool(fn -> check_handshake(greeting) end) == :refused
        end)

      assert log =~ "the database pool turned away the migration history"
      assert [_line] = log_lines(log)
    end

    test "says nothing of it once the lease of the stream's test database is ending", %{
      greeting: greeting
    } do
      Store.put_ending(lease_instance())

      log =
        capture_log(fn ->
          assert run_on_refusing_pool(fn -> check_handshake(greeting) end) == :refused
        end)

      assert log == ""
    end
  end
end
