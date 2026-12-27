defmodule HologramSyncTests.Consistency.ClientTest do
  # async: false - each test truncates the shared tables.
  use HologramSyncTests.TestCase, async: false

  import Hologram.Query, only: [add_relationship: 3]
  import HologramSyncTests.Helpers

  alias Hologram.Auth
  alias Hologram.Auth.RoleGrant
  alias Hologram.DB
  alias Hologram.DB.Oplog
  alias Hologram.DB.QueryCache
  alias Hologram.Entity
  alias Hologram.Policy
  alias Hologram.Sync.Cursor
  alias Hologram.Sync.Sessions
  alias Hologram.Test.SyncClient
  alias HologramSyncTests.Consistency.Checks
  alias HologramSyncTests.Consistency.Client
  alias HologramSyncTests.Consistency.History
  alias HologramSyncTests.Consistency.Model
  alias HologramSyncTests.Consistency.Writer
  alias HologramSyncTests.Entities.Board
  alias HologramSyncTests.Entities.Card
  alias HologramSyncTests.Entities.Notice
  alias HologramSyncTests.Entities.NoticeBlock
  alias HologramSyncTests.Entities.Space
  alias HologramSyncTests.Entities.SpaceMember
  alias HologramSyncTests.Entities.Tag
  alias HologramSyncTests.Entities.User
  alias HologramSyncTests.QueryCacheWithoutChecks

  setup do
    truncate_tables()

    %{users: write_fixture()}
  end

  test "the build syncs every type the model holds" do
    assert QueryCache.synced_types() == Model.types()
  end

  test "a build without permission checks syncs every type the model holds but role grants" do
    checking_types = Model.types()
    QueryCacheWithoutChecks.install()

    assert QueryCache.synced_types() == Model.types()
    assert Model.types() == List.delete(checking_types, RoleGrant)
  end

  test "a client filled from nothing holds what its user may read", %{users: users} do
    for user_id <- [nil | Enum.map(users, & &1.id)] do
      client = start_client(user_id)

      Client.connect(client)

      assert Checks.await_converged(client, user_id, 5_000) == :ok
      assert Client.failures(client) == []
    end
  end

  # Cut before the marker saying it holds everything, so it comes back with no place and refills.
  # The member loses its space meanwhile, so the rows of the space it holds have to be swept.
  test "a client cut off before its fill ends sweeps what it may no longer read", %{
    users: [member | _users]
  } do
    client = start_client(member.id)

    Client.connect(client, cut_when: &(types_markers(&1) == length(Model.types())))
    assert await(fn -> cut?(client) end)

    assert Client.cursor(client) == nil
    assert map_size(Client.store(client)[Space]) == 1

    delete_membership!(member)
    Client.connect(client)

    assert Checks.await_converged(client, member.id, 5_000) == :ok
    assert Client.store(client)[Space] == %{}
  end

  test "a connected client is told of a write", %{users: [member | _users]} do
    client = start_client(member.id)

    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok

    [card] =
      Card
      |> DB.read()
      |> Enum.filter(&(&1.title == "open card"))

    DB.update!(Card, card.id, title: "renamed card")

    assert Checks.await_converged(client, member.id, 5_000) == :ok
    assert get_in(Client.store(client), [Card, card.id, "title"]) == "renamed card"
  end

  # A batch names the replica pair and the actor of the page it was sent from, so the session the
  # client reconnects with has to be the one its batches go with.
  test "a client keeps its page session across connects", %{users: [member | _users]} do
    client = start_client(member.id)

    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok
    %{session: session} = :sys.get_state(client)

    Client.cut(client)
    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok

    assert %{session: ^session} = :sys.get_state(client)
    assert length(connect_cursors(client)) == 2

    [board] =
      Board
      |> DB.read()
      |> Enum.filter(&(&1.name == "open"))

    %{"name" => revision} = held_revisions(client, Board, board.id)

    write = %{
      "op" => "update",
      "entity_type" => inspect(Board),
      "entity_id" => board.id,
      "new_data" => %{"name" => "renamed by batch"},
      "base_revisions" => %{"name" => revision},
      "stamp" => max(System.os_time(:microsecond), revision + 1)
    }

    batch = %{
      batch_id: Entity.generate_id(),
      instance_id: :sys.get_state(client).stream.instance_id,
      seq: 1,
      writes: [write]
    }

    assert {:ok, 200, %{"status" => "confirmed"}} =
             SyncClient.post_write_batch(base_url(), session, batch, 10_000)

    assert Checks.await_converged(client, member.id, 5_000) == :ok
    assert get_in(Client.store(client), [Board, board.id, "name"]) == "renamed by batch"
    assert Client.failures(client) == []
  end

  # The batch's history entry takes the answer's time as its commit time.
  test "a client's write is confirmed and the next frame brings its value", %{
    users: [member | _users]
  } do
    history = start_supervised!(History)
    install_batch_hook(history)

    client = start_client(member.id, history)
    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok

    [board] = read_where(Board, :name, "open")
    [card] = read_where(Card, :title, "open card")

    assert Client.write(client, [{Board, board.id, "board by client"}, {Card, card.id, "card"}]) ==
             1

    assert await(fn -> Client.settled?(client) end)

    %{batches: [batch], replica_id: replica_id} = Client.batches(client)

    assert %{answer: %{attempts: 1, status: :confirmed}, seq: 1, writes: [board_write, _card]} =
             batch

    assert %{"base_revisions" => %{"name" => revision}, "stamp" => stamp} = board_write
    assert stamp > revision

    assert [%{batch: {^replica_id, 1}, committed_at: committed_at}] = History.entries(history)
    assert committed_at == batch.answer.answered_at

    assert Checks.await_converged(client, member.id, 5_000) == :ok
    store = Client.store(client)
    assert store[Board][board.id]["name"] == "board by client"
    assert store[Card][card.id]["title"] == "card"
    assert Client.failures(client) == []
  end

  # A type-wide viewer reads every board but may write none. The refusal takes nothing back from the
  # store, which never held the write.
  test "a client's write its user may not make is refused", %{users: users} do
    wide_viewer = Enum.find(users, &(&1.name == "wide_viewer"))
    client = start_client(wide_viewer.id)

    Client.connect(client)
    assert Checks.await_converged(client, wide_viewer.id, 5_000) == :ok

    [board] = read_where(Board, :name, "open")

    assert Client.write(client, [{Board, board.id, "refused"}]) == 1
    assert await(fn -> Client.settled?(client) end)

    assert %{batches: [%{answer: %{body: body, status: :rejected}}]} = Client.batches(client)
    assert body["rejection_write_index"] == 0

    assert Client.store(client)[Board][board.id]["name"] == "open"
    assert [%{name: "open"}] = read_where(Board, :name, "open")
  end

  test "a client sends its batches one at a time in seq order", %{users: [member | _users]} do
    client = start_client(member.id)

    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok

    [board] = read_where(Board, :name, "open")

    assert Client.write(client, [{Board, board.id, "first"}]) == 1
    assert Client.write(client, [{Board, board.id, "second"}]) == 2
    assert await(fn -> Client.settled?(client) end)

    %{batches: [first, second]} = Client.batches(client)

    assert %{answer: %{status: :confirmed}, sent_at: [_sent_at], seq: 1} = first
    assert %{answer: %{status: :confirmed}, sent_at: [second_sent_at], seq: 2} = second
    assert second_sent_at >= first.answer.answered_at

    [second_write] = second.writes
    [first_write] = first.writes
    assert second_write["stamp"] > first_write["stamp"]

    assert Checks.await_converged(client, member.id, 5_000) == :ok
    assert Client.store(client)[Board][board.id]["name"] == "second"
  end

  # The lost send can still be running when the batch goes again, so the server may get both; it
  # applies the batch once either way. The lost answer's time still reaches the history.
  test "a client cut off between a send and its answer sends the batch again once reconnected", %{
    users: [member | _users]
  } do
    history = start_supervised!(History)
    install_batch_hook(history)

    client = start_client(member.id, history)
    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok

    [board] = read_where(Board, :name, "open")

    assert Client.write(client, [{Board, board.id, "cut off"}], cut: true) == 1
    assert cut?(client)
    refute Client.settled?(client)

    Client.connect(client)
    assert await(fn -> Client.settled?(client) end)

    %{batches: [batch], replica_id: replica_id} = Client.batches(client)

    assert %{answer: %{attempts: 2, status: :confirmed}, sent_at: [_first, _second], seq: 1} =
             batch

    assert [%{batch: {^replica_id, 1}, committed_at: committed_at}] = History.entries(history)
    assert committed_at <= batch.answer.answered_at

    assert Checks.await_converged(client, member.id, 5_000) == :ok
    assert Client.store(client)[Board][board.id]["name"] == "cut off"
    assert Client.failures(client) == []
  end

  test "a client's batch sealed while it's cut off goes out on the next open", %{
    users: [member | _users]
  } do
    client = start_client(member.id)

    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok

    [board] = read_where(Board, :name, "open")

    Client.cut(client)
    assert Client.write(client, [{Board, board.id, "while away"}]) == 1

    Process.sleep(300)
    assert %{batches: [%{answer: nil, sent_at: []}]} = Client.batches(client)

    Client.connect(client)
    assert await(fn -> Client.settled?(client) end)

    assert %{batches: [%{answer: %{attempts: 1, status: :confirmed}, sent_at: [_sent_at]}]} =
             Client.batches(client)

    assert Checks.await_converged(client, member.id, 5_000) == :ok
    assert Client.store(client)[Board][board.id]["name"] == "while away"
  end

  # The first send's commit is held until the reload has run, so its answer comes to a client that
  # no longer waits for it.
  test "a client reloading keeps its queue and sends the batch again", %{
    users: [member | _users]
  } do
    client = start_client(member.id)

    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok

    [board] = read_where(Board, :name, "open")
    hold_batch_commits()

    assert Client.write(client, [{Board, board.id, "before reload"}]) == 1
    assert_receive {:commit_held, holder}, 5_000
    Client.reload(client)
    send(holder, :release)
    assert await(fn -> Client.settled?(client) end)

    assert %{batches: [%{answer: %{attempts: 2, status: :confirmed}, seq: 1}]} =
             Client.batches(client)

    assert Checks.await_converged(client, member.id, 5_000) == :ok
    assert Client.store(client)[Board][board.id]["name"] == "before reload"
    assert Client.failures(client) == []
  end

  # The stream ends on its own while the send waits for its commit, then the page reloads, which
  # loses that send as it would with the stream still open.
  test "a client reloading after its stream ended sends the batch in flight again", %{
    users: [member | _users]
  } do
    client = start_client(member.id)

    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok

    [board] = read_where(Board, :name, "open")
    hold_batch_commits()

    assert Client.write(client, [{Board, board.id, "after stream end"}]) == 1
    assert_receive {:commit_held, holder}, 5_000
    send(client, {:http, {request_id(client), :stream_end, []}})
    Client.reload(client)
    send(holder, :release)
    assert await(fn -> Client.settled?(client) end)

    assert %{batches: [%{answer: %{attempts: 2, status: :confirmed}, seq: 1}]} =
             Client.batches(client)

    # A reload that closes a stream means the client reconnected first, and the test covered
    # nothing.
    refute client
           |> Client.events()
           |> Enum.any?(&match?(%{kind: :closed, cause: :reload}, &1))
  end

  # The frames are sent by hand once both batches are in, so their applied_seq is the test's own.
  test "a client records the fields a frame names as holding its batches", %{
    users: [member | _users]
  } do
    {client, board, card, replica_id} = write_two_batches(member)
    landed = length(Client.landings(client))

    send_frame(client, request_id(client), "sync_deltas", %{
      applied_seq: 2,
      cursor: nil,
      deltas: %{
        patch_entity: %{
          "HologramSyncTests.Entities.Board" => [%{id: board.id, name: "held board"}],
          "HologramSyncTests.Entities.Card" => [%{id: card.id, title: "held card"}]
        },
        put_entity: %{"HologramSyncTests.Entities.Tag" => [%{id: "t", name: "t"}]}
      }
    })

    landings =
      client
      |> Client.landings()
      |> Enum.drop(landed)
      |> Enum.map(&Map.delete(&1, :received_at))
      |> Enum.sort_by(& &1.type)

    assert landings == [
             %{
               batches: [{replica_id, 2}, {replica_id, 1}],
               field: "name",
               held: "held board",
               id: board.id,
               type: Board
             },
             %{
               batches: [{replica_id, 2}],
               field: "title",
               held: "held card",
               id: card.id,
               type: Card
             }
           ]

    assert Client.failures(client) == []
  end

  test "a client records no landing for a frame below its batch's seq or a row it didn't write",
       %{
         users: [member | _users]
       } do
    {client, board, card, _replica_id} = write_two_batches(member)
    landed = length(Client.landings(client))
    request_id = request_id(client)

    # Batch 1 wrote the board only.
    send_frame(client, request_id, "sync_deltas", %{
      applied_seq: 1,
      cursor: nil,
      deltas: %{
        patch_entity: %{"HologramSyncTests.Entities.Card" => [%{id: card.id, title: "held"}]}
      }
    })

    send_frame(client, request_id, "sync_deltas", %{
      applied_seq: 0,
      cursor: nil,
      deltas: %{
        patch_entity: %{"HologramSyncTests.Entities.Board" => [%{id: board.id, name: "held"}]}
      }
    })

    send_frame(client, request_id, "sync_deltas", %{
      applied_seq: nil,
      cursor: nil,
      deltas: %{
        patch_entity: %{"HologramSyncTests.Entities.Board" => [%{id: board.id, name: "held"}]}
      }
    })

    assert landings_since(client, landed) == []

    # A patch of a row the client doesn't hold writes nothing.
    send_frame(client, request_id, "sync_deltas", %{
      applied_seq: 2,
      cursor: nil,
      deltas: %{
        patch_entity: %{"HologramSyncTests.Entities.Board" => [%{id: "unheld", name: "held"}]}
      }
    })

    assert landings_since(client, landed) == []

    # A row the frame drops is one the client no longer holds.
    send_frame(client, request_id, "sync_deltas", %{
      applied_seq: 2,
      cursor: nil,
      deltas: %{
        patch_entity: %{"HologramSyncTests.Entities.Card" => [%{id: card.id, title: "held"}]},
        unsync_entity: %{"HologramSyncTests.Entities.Card" => [card.id]}
      }
    })

    assert landings_since(client, landed) == []
    assert Client.failures(client) == []
  end

  test "a client records a landing for the card a pair is added under", %{
    users: [member | _users]
  } do
    {client, _board, card, replica_id} = write_two_batches(member)
    landed = length(Client.landings(client))

    send_frame(client, request_id(client), "sync_deltas", %{
      applied_seq: 2,
      cursor: nil,
      deltas: %{
        put_relationship: %{
          "HologramSyncTests.Entities.Card" => [
            %{id: card.id, relationship: "tags", target_id: "t"}
          ]
        }
      }
    })

    title = Client.store(client)[Card][card.id]["title"]

    assert [%{batches: [{^replica_id, 2}], field: "title", held: ^title, id: id, type: Card}] =
             landings_since(client, landed)

    assert id == card.id
  end

  # The member reads the boards of its own space only.
  test "a client's write of rows it doesn't hold seals nothing", %{users: [member | _users]} do
    client = start_client(member.id)

    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok

    [other_board] = read_where(Board, :name, "other")

    assert Client.write(client, [{Board, other_board.id, "unheld"}, {Card, "no-such-id", "x"}]) ==
             nil

    assert %{batches: []} = Client.batches(client)
    assert Client.settled?(client)
  end

  # An anonymous client loads no page to write from.
  test "an anonymous client's write seals nothing" do
    client = start_client(nil)

    Client.connect(client)
    assert Checks.await_converged(client, nil, 5_000) == :ok

    [board] = read_where(Board, :name, "open")

    assert Client.write(client, [{Board, board.id, "anonymous"}]) == nil
    assert %{batches: [], replica_id: nil} = Client.batches(client)
  end

  # A patch carries only the revisions of the columns it names.
  test "a client keeps the revisions of the columns a patch leaves alone", %{
    users: [member | _users]
  } do
    client = start_client(member.id)

    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok

    [card] =
      Card
      |> DB.read()
      |> Enum.filter(&(&1.title == "open card"))

    before = held_revisions(client, Card, card.id)
    assert map_size(before) > 1

    DB.update!(Card, card.id, title: "renamed card")

    assert await(fn ->
             get_in(Client.store(client), [Card, card.id, "title"]) == "renamed card"
           end)

    revisions = held_revisions(client, Card, card.id)

    assert Map.keys(revisions) == Map.keys(before)
    assert revisions["title"] > before["title"]
    assert Map.delete(revisions, "title") == Map.delete(before, "title")
  end

  test "a client passes over what arrives for a stream it cut", %{users: [member | _users]} do
    client = start_client(member.id)

    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok

    [%{request_id: cut_request_id}] =
      client
      |> Client.events()
      |> Enum.filter(&(&1.kind == :connect))

    Client.cut(client)
    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok

    stale_chunk = """
    event: sync_deltas
    data: {"cursor":null,"deltas":{"put_entity":{"HologramSyncTests.Entities.Tag":[{"id":"stale","name":"stale"}]}}}

    """

    send(client, {:http, {cut_request_id, :stream, stale_chunk}})

    refute Map.has_key?(Client.store(client)[Tag], "stale")
  end

  # Check 2 bounds a frame by its cursor's serial, so a cursor of another shape has to stop the run
  # rather than switch the bound off.
  test "a client fails on a cursor it can't read a serial from", %{
    users: [member | _users]
  } do
    client = start_client(member.id)

    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok

    [%{request_id: request_id}] =
      client
      |> Client.events()
      |> Enum.filter(&(&1.kind == :connect))

    chunk = """
    event: sync_deltas
    data: {"cursor":"123.0","deltas":{"put_entity":{"HologramSyncTests.Entities.Tag":[{"id":"t","name":"t"}]}}}

    """

    send(client, {:http, {request_id, :stream, chunk}})

    assert [%{cursor: "123.0", failure: "unreadable cursor"}] = Client.failures(client)
  end

  test "a client fails on a marker's cursor it can't read", %{users: [member | _users]} do
    client = start_client(member.id)

    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok

    [%{request_id: request_id}] =
      client
      |> Client.events()
      |> Enum.filter(&(&1.kind == :connect))

    chunk = """
    event: synced
    data: {"cursor":"123.0","scope":"all"}

    """

    send(client, {:http, {request_id, :stream, chunk}})

    assert [%{cursor: "123.0", failure: "unreadable cursor"}] = Client.failures(client)
  end

  test "a client fails on a cursor it can't read on a frame with no rows", %{
    users: [member | _users]
  } do
    client = start_client(member.id)

    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok

    [%{request_id: request_id}] =
      client
      |> Client.events()
      |> Enum.filter(&(&1.kind == :connect))

    chunk = """
    event: sync_deltas
    data: {"cursor":"123.0","deltas":{}}

    """

    send(client, {:http, {request_id, :stream, chunk}})

    assert [%{cursor: "123.0", failure: "unreadable cursor"}] = Client.failures(client)
  end

  test "a client records the rows a row's set and an added pair name", %{users: [member | _users]} do
    client = start_client(member.id)

    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok

    [%{request_id: request_id}] =
      client
      |> Client.events()
      |> Enum.filter(&(&1.kind == :connect))

    chunk = """
    event: sync_deltas
    data: {"cursor":null,"deltas":{"put_relationship":{"HologramSyncTests.Entities.Card":[{"id":"c","relationship":"tags","target_id":"t2"}]},"put_entity":{"HologramSyncTests.Entities.Tag":[{"cards":["c"],"id":"t","name":"t"}]}}}

    """

    send(client, {:http, {request_id, :stream, chunk}})

    named =
      client
      |> Client.records()
      |> Enum.take(-2)
      |> Enum.map(&{&1.type, &1.id, &1.named})

    assert named == [{Card, "c", [{Tag, "t2"}]}, {Tag, "t", [{Card, "c"}]}]
  end

  test "a client takes a pair it's told to drop out of the row's set", %{
    users: [member | _users]
  } do
    client = start_client(member.id)

    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok

    request_id = request_id(client)

    send_frame(client, request_id, "sync_deltas", %{
      cursor: nil,
      deltas: %{
        put_entity: %{
          "HologramSyncTests.Entities.Card" => [%{id: "c", tags: ["t1", "t2"], title: "c"}]
        }
      }
    })

    assert Client.store(client)[Card]["c"]["tags"] == ["t1", "t2"]

    send_frame(client, request_id, "sync_deltas", %{
      cursor: nil,
      deltas: %{
        unsync_relationship: %{
          "HologramSyncTests.Entities.Card" => [%{id: "c", relationship: "tags", target_id: "t1"}]
        }
      }
    })

    assert Client.store(client)[Card]["c"]["tags"] == ["t2"]
    assert Client.failures(client) == []
  end

  # Only a batch's last frame carries a place, and the batch's rows were read after every
  # transaction below the place the client already held.
  test "a client bounds a frame with no cursor by the place it held", %{users: [member | _users]} do
    client = start_client(member.id)

    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok

    {:ok, {seq, _tx, _at}, _sync_tokens_digest, _policy_digest, _types_digest, _rebuild_seq} =
      client
      |> Client.cursor()
      |> Cursor.decode()

    [%{request_id: request_id}] =
      client
      |> Client.events()
      |> Enum.filter(&(&1.kind == :connect))

    chunk = """
    event: sync_deltas
    data: {"cursor":null,"deltas":{"put_entity":{"HologramSyncTests.Entities.Tag":[{"id":"t","name":"t"}]}}}

    """

    send(client, {:http, {request_id, :stream, chunk}})

    assert %{cursor_seq: ^seq, id: "t"} =
             client
             |> Client.records()
             |> List.last()
  end

  # Stopped the way ExUnit stops it at a test's end, by its supervisor.
  test "a stopped client leaves no session on the server", %{users: [member | _users]} do
    client = start_supervised!({Client, base_url: base_url(), user_id: member.id}, id: :stopped)

    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok
    assert Sessions.list() != []

    stop_supervised!(:stopped)

    assert await(fn -> Sessions.list() == [] end)
  end

  test "a client cut off once it holds everything comes back from its place", %{
    users: [member | _users]
  } do
    client = start_client(member.id)

    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok

    Client.cut(client)
    create!(Tag, name: "added while away")
    Client.connect(client)

    assert Checks.await_converged(client, member.id, 5_000) == :ok
    assert [nil, cursor] = connect_cursors(client)
    assert is_binary(cursor)
    assert resync_reasons(client) == []
    assert Client.failures(client) == []
  end

  # The session can't say whether the client holds the rows its user lost, so it names them by
  # hash.
  test "a client whose user left a space while it was away drops the space's rows", %{
    users: [member | _users]
  } do
    client = start_client(member.id)

    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok
    assert map_size(Client.store(client)[Card]) == 1

    Client.cut(client)
    delete_membership!(member)
    Client.connect(client)

    assert Checks.await_converged(client, member.id, 5_000) == :ok
    assert Client.store(client)[Card] == %{}
    assert {"unsync_hashed", wire_type(Card)} in received_ops(client)
    assert resync_reasons(client) == []
    assert Client.failures(client) == []
  end

  # The rows a type-wide grant hid can't be named, so the session names the ones the client may
  # keep: here the board the user still views through a grant on the row, and its card.
  test "a client whose user lost a type-wide grant while it was away keeps only what it may read",
       %{users: [_member, _viewer, wide_viewer, _outsider]} do
    [open_board] =
      Board
      |> DB.read()
      |> Enum.filter(&(&1.name == "open"))

    Auth.grant_role(wide_viewer, :viewer, open_board)

    client = start_client(wide_viewer.id)

    Client.connect(client)
    assert Checks.await_converged(client, wide_viewer.id, 5_000) == :ok
    assert map_size(Client.store(client)[Board]) == 3

    Client.cut(client)
    Auth.revoke_role(wide_viewer, :viewer, Board)
    Client.connect(client)

    assert Checks.await_converged(client, wide_viewer.id, 5_000) == :ok
    assert Map.keys(Client.store(client)[Board]) == [open_board.id]
    assert [%{"board_id" => board_id}] = Map.values(Client.store(client)[Card])
    assert board_id == open_board.id
    assert {"keep_hashed", wire_type(Board)} in received_ops(client)
    assert resync_reasons(client) == []
    assert Client.failures(client) == []
  end

  # A grant's id comes from what it states, so the same role granted again is a row with the same id.
  test "a client holds its user's grant, drops it on revoke and holds it once granted again", %{
    users: [_member, viewer, _wide_viewer, _outsider]
  } do
    client = start_client(viewer.id)

    Client.connect(client)
    assert Checks.await_converged(client, viewer.id, 5_000) == :ok

    [board] = read_where(Board, :name, "archived")
    grant_id = RoleGrant.derive_id(viewer.id, Board, board.id, :viewer)

    grant = %{
      "entity_id" => board.id,
      "entity_type" => wire_type(Board),
      "granted_by_id" => nil,
      "role" => "viewer",
      "user_id" => viewer.id
    }

    assert Client.store(client)[RoleGrant] == %{grant_id => grant}

    Auth.revoke_role(viewer, :viewer, board)

    assert Checks.await_converged(client, viewer.id, 5_000) == :ok
    assert Client.store(client)[RoleGrant] == %{}

    Auth.grant_role(viewer, :viewer, board)

    assert Checks.await_converged(client, viewer.id, 5_000) == :ok
    assert Client.store(client)[RoleGrant] == %{grant_id => grant}
    assert resync_reasons(client) == []
    assert Client.failures(client) == []
  end

  # The session never tells which grants went, only which ones the client may keep.
  test "a client whose user lost a grant while it was away drops the grant", %{
    users: [_member, viewer, _wide_viewer, _outsider]
  } do
    client = start_client(viewer.id)

    Client.connect(client)
    assert Checks.await_converged(client, viewer.id, 5_000) == :ok
    assert map_size(Client.store(client)[RoleGrant]) == 1

    [board] = read_where(Board, :name, "archived")

    Client.cut(client)
    Auth.revoke_role(viewer, :viewer, board)
    Client.connect(client)

    assert Checks.await_converged(client, viewer.id, 5_000) == :ok
    assert Client.store(client)[RoleGrant] == %{}
    assert {"keep_hashed", wire_type(RoleGrant)} in received_ops(client)
    assert resync_reasons(client) == []
    assert Client.failures(client) == []
  end

  test "a client receives another viewer's grant once granted the role and drops both on revoke",
       %{users: [_member, viewer, _wide_viewer, outsider]} do
    client = start_client(outsider.id)

    Client.connect(client)
    assert Checks.await_converged(client, outsider.id, 5_000) == :ok
    assert Client.store(client)[RoleGrant] == %{}

    [board] = read_where(Board, :name, "archived")
    Auth.grant_role(outsider, :viewer, board)

    assert Checks.await_converged(client, outsider.id, 5_000) == :ok
    assert grant_holders(client) == Enum.sort([outsider.id, viewer.id])

    Auth.revoke_role(outsider, :viewer, board)

    assert Checks.await_converged(client, outsider.id, 5_000) == :ok
    assert Client.store(client)[RoleGrant] == %{}
    assert resync_reasons(client) == []
    assert Client.failures(client) == []
  end

  test "a client whose user lost a role while it was away drops the other viewer's grant too", %{
    users: [_member, viewer, _wide_viewer, outsider]
  } do
    [board] = read_where(Board, :name, "archived")
    Auth.grant_role(outsider, :viewer, board)

    client = start_client(outsider.id)

    Client.connect(client)
    assert Checks.await_converged(client, outsider.id, 5_000) == :ok
    assert grant_holders(client) == Enum.sort([outsider.id, viewer.id])

    Client.cut(client)
    Auth.revoke_role(outsider, :viewer, board)
    Client.connect(client)

    assert Checks.await_converged(client, outsider.id, 5_000) == :ok
    assert Client.store(client)[RoleGrant] == %{}
    assert {"keep_hashed", wire_type(RoleGrant)} in received_ops(client)
    assert resync_reasons(client) == []
    assert Client.failures(client) == []
  end

  test "a client receives a row's verdicts with it", %{users: [member | _users]} do
    client = start_client(member.id)

    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok

    [board] = read_where(Board, :name, "open")

    assert board_verdicts(client, board.id) == %{
             :archive => false,
             :read => true,
             :rename => true,
             {:update, :archived} => false,
             {:update, :name} => true
           }

    store = Client.store(client)

    for type <- [Notice, Space], {_id, row} <- store[type] do
      assert Map.values(row["$verdicts"]) == [true]
    end

    for type <- [Card, NoticeBlock, SpaceMember, Tag, User], {_id, row} <- store[type] do
      refute Map.has_key?(row, "$verdicts")
    end
  end

  # The grant given while the client is connected covers the live path, the held one the fill.
  test "a client of a build without permission checks receives neither grants nor verdicts", %{
    users: [_member, viewer | _users]
  } do
    QueryCacheWithoutChecks.install()

    client = start_client(viewer.id)

    Client.connect(client)
    assert Checks.await_converged(client, viewer.id, 5_000) == :ok

    [board] = read_where(Board, :name, "open")
    Auth.grant_role(viewer, :viewer, board)

    assert Checks.await_converged(client, viewer.id, 5_000) == :ok

    store = Client.store(client)

    # Every board, the one just granted among them.
    assert map_size(store[Board]) == 3
    assert store == without_verdicts(store)

    received_types = for {_op, type} <- received_ops(client), do: type

    assert wire_type(Board) in received_types
    refute wire_type(RoleGrant) in received_types
    assert Client.failures(client) == []
  end

  test "a patch moves the verdicts a lost membership takes", %{
    users: [_member, _viewer, wide_viewer, _outsider]
  } do
    join_space!(wide_viewer, "open")

    assert board_verdicts_after(wide_viewer, fn _board -> delete_membership!(wide_viewer) end) ==
             %{
               :archive => false,
               :read => true,
               :rename => false,
               {:update, :archived} => false,
               {:update, :name} => false
             }
  end

  test "a patch moves the verdicts a revoked grant takes", %{users: [member | _users]} do
    [board] = read_where(Board, :name, "open")
    Auth.grant_role(member, :viewer, board)

    assert board_verdicts_after(member, &Auth.revoke_role(member, :viewer, &1)) == %{
             :archive => false,
             :read => true,
             :rename => true,
             {:update, :archived} => false,
             {:update, :name} => true
           }
  end

  test "a patch moves the verdicts a revoked type-wide grant takes", %{
    users: [_member, _viewer, wide_viewer, _outsider]
  } do
    join_space!(wide_viewer, "open")

    assert board_verdicts_after(wide_viewer, fn _board ->
             Auth.revoke_role(wide_viewer, :viewer, Board)
           end) == %{
             :archive => false,
             :read => true,
             :rename => true,
             {:update, :archived} => false,
             {:update, :name} => true
           }
  end

  # The frames are sent by hand, so no fill follows to bring the verdicts back.
  test "a client forgets its verdicts on a resync that can make them wrong, and no other", %{
    users: [member | _users]
  } do
    for {reason, forgets?} <- [
          {"policy_digest", true},
          {"cursor", true},
          {"rebuild", true},
          {"gap_too_large", false},
          {"retention", false}
        ] do
      client = start_client(member.id)

      Client.connect(client)
      assert Checks.await_converged(client, member.id, 5_000) == :ok

      store = Client.store(client)
      send_frame(client, request_id(client), "sync_resync", %{reason: reason})

      expected = if forgets?, do: without_verdicts(store), else: store

      assert without_verdicts(store) != store
      assert Client.store(client) == expected, "#{reason} leaves other verdicts"
    end
  end

  # Once the type-wide grant is gone, the replay names the card only by the keep list.
  test "a client cut inside a batch drops a pair naming a row a grant had reached", %{
    users: [_member, _viewer, _wide_viewer, outsider]
  } do
    {client, red} =
      cut_with_pair_ahead_of_card(outsider, fn _board ->
        Auth.grant_role(outsider, :viewer, Board)
      end)

    Auth.revoke_role(outsider, :viewer, Board)
    Client.connect(client)

    assert Checks.await_converged(client, outsider.id, 5_000) == :ok
    assert Client.store(client)[Tag][red.id]["cards"] == []
    assert {"keep_hashed", wire_type(Card)} in received_ops(client)
    assert resync_reasons(client) == []
    assert Client.failures(client) == []
  end

  # Once the membership is gone, the replay names the card only by its digest.
  test "a client cut inside a batch drops a pair naming a row a membership had reached", %{
    users: [_member, _viewer, _wide_viewer, outsider]
  } do
    {client, red} =
      cut_with_pair_ahead_of_card(outsider, fn board ->
        create!(SpaceMember, space_id: board.space_id, user_id: outsider.id)
      end)

    delete_membership!(outsider)
    Client.connect(client)

    assert Checks.await_converged(client, outsider.id, 5_000) == :ok
    assert Client.store(client)[Tag][red.id]["cards"] == []
    assert {"unsync_hashed", wire_type(Card)} in received_ops(client)
    assert resync_reasons(client) == []
    assert Client.failures(client) == []
  end

  # Coming back from a place the server can't read starts over: the rows stay while the fill comes
  # again, and each type's marker sweeps the rows of the type it didn't send.
  test "a client told to start over keeps its rows until the fill says which to drop", %{
    users: [member | _users]
  } do
    client = start_client(member.id)

    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok

    Client.cut(client)
    Client.put_cursor(client, "unreadable")
    delete_membership!(member)
    Client.connect(client, cut_when: &match?([%{frame: "sync_resync"} | _events], &1))

    assert await(fn -> "cursor" in resync_reasons(client) and cut_count(client) == 2 end)
    assert map_size(Client.store(client)[Space]) == 1
    assert map_size(Client.store(client)[Tag]) == 2
    assert Client.cursor(client) == nil

    Client.connect(client)

    assert Checks.await_converged(client, member.id, 5_000) == :ok
    assert Client.store(client)[Space] == %{}
    assert map_size(Client.store(client)[Tag]) == 2
    assert Client.failures(client) == []
  end

  # The numbers come above anything the sequence gave, so no limit the server tells reaches them.
  test "a client holds back a number above its final limit until a limit reaches it", %{
    users: [member | _users]
  } do
    client = start_client(member.id)

    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok
    assert await(fn -> Client.final_seq(client) != nil end)

    request_id = request_id(client)
    above = 1_000_000_000_000

    send_frame(client, request_id, "sync_deltas", %{
      cursor: nil,
      deltas: %{
        put_entity: %{
          "HologramSyncTests.Entities.Tag" => [
            %{id: "t", name: "t", server_created_seq: above, server_updated_seq: above}
          ]
        }
      }
    })

    assert shown_numbers(client, "t") == {nil, nil}

    send_frame(client, request_id, "sync_deltas", %{
      cursor: nil,
      deltas: %{
        patch_entity: %{
          "HologramSyncTests.Entities.Tag" => [
            %{id: "t", name: "u", server_updated_seq: above + 1}
          ]
        }
      },
      final_seq: above
    })

    # The patch's number took the put's place beside the row, as a later save's does.
    assert shown_numbers(client, "t") == {above, nil}
    assert Client.final_seq(client) == above

    send_frame(client, request_id, "sync_deltas", %{
      cursor: nil,
      deltas: %{},
      final_seq: above + 1
    })

    assert shown_numbers(client, "t") == {above, above + 1}
  end

  # A fill's marker makes the fill's limit only its own type's: the rows of a type still to come
  # arrive in no number order, so one at or below the limit can still follow.
  test "a client mid-fill holds back a type's numbers until that type's marker", %{
    users: [member | _users]
  } do
    client = start_client(member.id)

    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok
    assert await(fn -> Client.final_seq(client) != nil end)

    request_id = request_id(client)
    kept = Client.final_seq(client)
    above = 1_000_000_000_000

    marker = fn type ->
      %{cursor: nil, final_seq: above, scope: "types", types: [wire_type(type)]}
    end

    send_frame(client, request_id, "sync_resync", %{reason: "gap_too_large"})
    send_frame(client, request_id, "synced", marker.(Space))

    send_frame(client, request_id, "sync_deltas", %{
      cursor: nil,
      deltas: %{
        put_entity: %{
          wire_type(Tag) => [
            %{id: "t", name: "t", server_created_seq: above, server_updated_seq: above}
          ]
        }
      }
    })

    assert shown_numbers(client, "t") == {nil, nil}
    assert last_view(client).finals[Space] == above
    assert last_view(client).finals[Tag] == kept

    send_frame(client, request_id, "synced", marker.(Tag))

    assert shown_numbers(client, "t") == {above, above}
    assert last_view(client).finals[Tag] == above

    # The next fill takes the marker's limit, but not the numbers it filed.
    send_frame(client, request_id, "sync_resync", %{reason: "gap_too_large"})
    send_frame(client, request_id, "sync_deltas", %{cursor: nil, deltas: %{}})

    assert shown_numbers(client, "t") == {above, above}
    assert last_view(client).finals[Tag] == kept
    assert last_view(client).proven[Tag] == above
  end

  # The numbers came from a log that's gone, so none of them orders anything against the new one's.
  test "a client told its log is gone forgets the final limit and every number", %{
    users: [member | _users]
  } do
    client = start_client(member.id)

    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok
    assert await(fn -> Client.final_seq(client) != nil end)

    # A limit below the fixture's tags leaves them unnumbered until it reaches them.
    assert await(fn -> {nil, nil} not in shown_tags(client) end)

    send_frame(client, request_id(client), "sync_resync", %{reason: "retention"})

    assert Client.final_seq(client) == nil
    forgotten = shown_tags(client)

    assert Enum.uniq(forgotten) == [{nil, nil}]
  end

  # The limit and the numbers can be among what went wrong, so none is kept over what the fill sends.
  test "a client told to rebuild forgets the final limit and every number, and keeps its rows", %{
    users: [member | _users]
  } do
    client = start_client(member.id)

    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok
    assert await(fn -> Client.final_seq(client) != nil end)

    # A limit below the fixture's tags leaves them unnumbered until it reaches them.
    assert await(fn -> {nil, nil} not in shown_tags(client) end)

    store = Client.store(client)

    send_frame(client, request_id(client), "sync_resync", %{reason: "rebuild"})

    assert Client.final_seq(client) == nil
    forgotten = shown_tags(client)

    assert Enum.uniq(forgotten) == [{nil, nil}]
    assert Map.keys(Client.store(client)[Tag]) == Map.keys(store[Tag])
  end

  # A reload starts from what the store wrote down, so the page comes back from its place and keeps
  # its numbers and the final limit written with that place.
  test "a client reloading comes back from its place with its numbers", %{
    users: [member | _users]
  } do
    client = start_client(member.id)

    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok
    assert await(fn -> Client.final_seq(client) != nil end)
    assert await(fn -> {nil, nil} not in shown_tags(client) end)

    Client.cut(client)

    # The place and the limit written down with it, which a frame naming no place can have left
    # below the one the page shows.
    %{cursor: cursor, stored_final: stored_final} = :sys.get_state(client)
    shown = last_view(client)

    create!(Tag, name: "while away")
    Client.reload(client)

    assert Checks.await_converged(client, member.id, 5_000) == :ok
    cursors = connect_cursors(client)

    assert List.last(cursors) == cursor
    events = Client.events(client)

    assert Enum.any?(
             events,
             &(&1.kind == :reload and &1.from == :store and &1.final_seq == stored_final)
           )

    # A number above the stored limit waits again after the reload, and one still waiting can be
    # filed once a higher limit comes, so only rows numbered at or below it come back as shown.
    kept =
      for {id, {created_seq, updated_seq} = numbers} <- shown.rows[Tag],
          Enum.all?([created_seq, updated_seq], &(&1 != nil and &1 <= stored_final)),
          into: %{},
          do: {id, numbers}

    assert kept != %{}

    after_reload = last_view(client)

    assert Map.take(after_reload.rows[Tag], Map.keys(kept)) == kept
    assert Client.failures(client) == []
  end

  # The browser refuses a store with no place and clears it, so the page fills from nothing and
  # holds no final limit until the server names one.
  test "a client reloading with no place written down fills from nothing", %{
    users: [member | _users]
  } do
    client = start_client(member.id)

    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok

    Client.cut(client)
    Client.put_cursor(client, nil)
    Client.reload(client)

    events = Client.events(client)

    assert Enum.any?(events, &(&1.kind == :reload and &1.from == :nothing))
    cursors = connect_cursors(client)

    assert List.last(cursors) == nil
    assert Checks.await_converged(client, member.id, 5_000) == :ok
    assert Client.failures(client) == []
  end

  describe "Checks.diff/2" do
    test "names a missing row, an extra row, wrong fields and a wrong set" do
      expected = %{
        Card => %{
          "kept" => %{"board_id" => "b", "tags" => ["t1"], "title" => "kept"},
          "missing" => %{"board_id" => "b", "tags" => [], "title" => "missing"}
        }
      }

      store = %{
        Card => %{
          "extra" => %{"board_id" => "b", "tags" => [], "title" => "extra"},
          "kept" => %{"board_id" => "b", "tags" => ["t2"], "title" => "stale"}
        }
      }

      assert Checks.diff(store, expected) == [
               {:extra, Card, "extra", %{"board_id" => "b", "tags" => [], "title" => "extra"}},
               {:fields, Card, "kept", %{"board_id" => "b", "title" => "kept"},
                %{"board_id" => "b", "title" => "stale"}},
               {:set, Card, "kept", "tags", ["t1"], ["t2"]},
               {:missing, Card, "missing",
                %{"board_id" => "b", "tags" => [], "title" => "missing"}}
             ]
    end

    test "finds nothing when the store holds what's expected" do
      expected = %{Tag => %{"t1" => %{"cards" => [], "name" => "red"}}}

      assert Checks.diff(expected, expected) == []
    end
  end

  defp await(condition, attempts \\ 100) do
    cond do
      condition.() -> true
      attempts == 0 -> false
      true -> Process.sleep(50) && await(condition, attempts - 1)
    end
  end

  # The run reads a client's return as the first connect after its cut, so a cut that takes back a
  # pending reconnect has to show.
  test "a cut while a client waits to reconnect is recorded and keeps it away", %{
    users: [member | _users]
  } do
    client = start_client(member.id)

    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok

    [%{request_id: request_id}] =
      client
      |> Client.events()
      |> Enum.filter(&(&1.kind == :connect))

    send(client, {:http, {request_id, :stream_end, []}})
    Client.cut(client)

    Process.sleep(500)

    assert [:connect, :stream_end, :cut] =
             client
             |> Client.events()
             |> Enum.filter(&(&1.kind in [:connect, :closed]))
             |> Enum.map(&(&1[:cause] || &1.kind))
  end

  # A connected member's client with two confirmed batches: the first writes the open board's name,
  # the second its name and the open card's title.
  defp write_two_batches(member) do
    client = start_client(member.id)

    Client.connect(client)
    assert Checks.await_converged(client, member.id, 5_000) == :ok

    [board] = read_where(Board, :name, "open")
    [card] = read_where(Card, :title, "open card")

    assert Client.write(client, [{Board, board.id, "first"}]) == 1
    assert Client.write(client, [{Board, board.id, "second"}, {Card, card.id, "card"}]) == 2
    assert await(fn -> Client.settled?(client) end)
    assert Checks.await_converged(client, member.id, 5_000) == :ok

    %{replica_id: replica_id} = Client.batches(client)

    {client, board, card, replica_id}
  end

  defp grant_holders(client) do
    client
    |> Client.store()
    |> Map.fetch!(RoleGrant)
    |> Enum.map(fn {_id, grant} -> grant["user_id"] end)
    |> Enum.sort()
  end

  # The verdicts the client holds on a board, by operation.
  defp board_verdicts(client, id) do
    held = Client.store(client)[Board][id]["$verdicts"]

    for {key, operation} <- Policy.verdict_operations(Board),
        into: %{},
        do: {operation, Map.fetch!(held, key)}
  end

  # A client of the given user, holding the open board, and the verdicts it holds on it once the
  # given function took some of its user's access away: told in a patch, with the board's values as
  # they were.
  defp board_verdicts_after(user, take_access) do
    [board] = read_where(Board, :name, "open")
    client = start_client(user.id)

    Client.connect(client)
    assert Checks.await_converged(client, user.id, 5_000) == :ok

    assert board_verdicts(client, board.id) == %{
             :archive => true,
             :read => true,
             :rename => true,
             {:update, :archived} => true,
             {:update, :name} => true
           }

    values = Map.delete(Client.store(client)[Board][board.id], "$verdicts")
    received = length(received_ops(client))

    take_access.(board)
    assert Checks.await_converged(client, user.id, 5_000) == :ok

    ops =
      client
      |> received_ops()
      |> Enum.drop(received)

    assert {"patch_entity", wire_type(Board)} in ops
    refute {"put_entity", wire_type(Board)} in ops
    assert Map.delete(Client.store(client)[Board][board.id], "$verdicts") == values
    assert resync_reasons(client) == []
    assert Client.failures(client) == []

    board_verdicts(client, board.id)
  end

  defp join_space!(user, name) do
    [space] = read_where(Space, :name, name)

    create!(SpaceMember, space_id: space.id, user_id: user.id)
  end

  defp landings_since(client, landed) do
    client
    |> Client.landings()
    |> Enum.drop(landed)
  end

  defp request_id(client) do
    client
    |> Client.events()
    |> Enum.filter(&(&1.kind == :connect))
    |> List.last()
    |> Map.fetch!(:request_id)
  end

  defp send_frame(client, request_id, event, data) do
    send(
      client,
      {:http, {request_id, :stream, "event: #{event}\ndata: #{Jason.encode!(data)}\n\n"}}
    )
  end

  defp shown_numbers(client, id) do
    last_view(client).rows[Tag][id]
  end

  defp held_revisions(client, type, id) do
    client
    |> :sys.get_state()
    |> get_in([:tables, wire_type(type), id, "$revisions"])
  end

  defp last_view(client) do
    client
    |> Client.views()
    |> List.last()
  end

  # Every tag's numbers as the client holds them, read from its state: a client with no final limit
  # keeps no view.
  defp shown_tags(client) do
    client
    |> :sys.get_state()
    |> Map.fetch!(:tables)
    |> Map.fetch!("HologramSyncTests.Entities.Tag")
    |> Enum.map(fn {_id, row} -> {row["server_created_seq"], row["server_updated_seq"]} end)
  end

  defp connect_cursors(client) do
    for %{kind: :connect, cursor: cursor} <- Client.events(client), do: cursor
  end

  # A client holding a tag, cut right after the catch-up's first frame of cards, which carries the
  # pair under the tag naming a card a later frame holds. The given function gives the user access
  # to the board's cards while the client is away.
  defp cut_with_pair_ahead_of_card(user, give_access) do
    [red] =
      Tag
      |> DB.read()
      |> Enum.filter(&(&1.name == "red"))

    [other_board] =
      Board
      |> DB.read()
      |> Enum.filter(&(&1.name == "other"))

    for number <- 1..6, do: create!(Card, board_id: other_board.id, title: "filler #{number}")

    tagged = create!(Card, board_id: other_board.id, title: "tagged")

    tagged
    |> add_relationship(:tags, red.id)
    |> DB.update!()

    # A save left running elsewhere would hold the client's place below these writes, and the
    # catch-up would then replay them and restate the tag's set. The newest committed entry, as a
    # serial handed out to a save that rolled back is never read.
    {%{seq: edge}, _run} = Oplog.last_entry_through(Oplog.last_serial())
    assert await(fn -> read_seq() >= edge end)

    client = start_client(user.id)

    Client.connect(client)
    assert Checks.await_converged(client, user.id, 5_000) == :ok

    {:ok, {seq, _tx, _at}, _sync_tokens_digest, _policy_digest, _types_digest, _rebuild_seq} =
      client
      |> Client.cursor()
      |> Cursor.decode()

    assert seq >= edge

    Client.cut(client)
    give_access.(other_board)
    Client.connect(client, cut_when: &pair_frame?/1)

    assert await(fn -> cut_count(client) == 2 end)

    store = Client.store(client)

    assert tagged.id in store[Tag][red.id]["cards"]
    refute Map.has_key?(store[Card], tagged.id)

    {client, red}
  end

  defp cut_count(client) do
    client
    |> Client.events()
    |> Enum.count(&(&1[:cause] == :cut))
  end

  defp cut?(client) do
    client
    |> Client.events()
    |> Enum.any?(&(&1[:cause] == :cut))
  end

  defp delete_membership!(user) do
    [membership] =
      SpaceMember
      |> DB.read()
      |> Enum.filter(&(&1.user_id == user.id))

    DB.delete!(membership)
  end

  defp pair_frame?([%{frame: "sync_deltas", ops: ops} | _events]) do
    Enum.any?(ops, &match?({"put_relationship", _type, _count}, &1))
  end

  defp pair_frame?(_events), do: false

  defp received_ops(client) do
    for %{kind: :frame, ops: ops} <- Client.events(client),
        {op, type, _count} <- ops,
        do: {op, type}
  end

  defp resync_reasons(client) do
    for %{frame: "sync_resync", reason: reason} <- Client.events(client), do: reason
  end

  defp start_client(user_id, history \\ nil) do
    start_supervised!({Client, base_url: base_url(), history: history, user_id: user_id},
      id: make_ref()
    )
  end

  defp install_batch_hook(history) do
    Application.put_env(:hologram, :__write_batch_before_commit__, Writer.batch_hook(history))
    on_exit(fn -> Application.delete_env(:hologram, :__write_batch_before_commit__) end)
  end

  # Each batch commit waits for a :release from the test, after telling it which process holds it.
  defp hold_batch_commits do
    test = self()

    hold = fn _envelope ->
      send(test, {:commit_held, self()})

      receive do
        :release -> :ok
      after
        5_000 -> :ok
      end
    end

    Application.put_env(:hologram, :__write_batch_before_commit__, hold)
    on_exit(fn -> Application.delete_env(:hologram, :__write_batch_before_commit__) end)
  end

  defp read_where(type, field, value) do
    type
    |> DB.read()
    |> Enum.filter(&(Map.fetch!(&1, field) == value))
  end

  defp without_verdicts(store) do
    Map.new(store, fn {type, rows} ->
      {type, Map.new(rows, fn {id, row} -> {id, Map.delete(row, "$verdicts")} end)}
    end)
  end

  defp wire_type(type) do
    type
    |> Module.split()
    |> Enum.join(".")
  end

  defp types_markers(events), do: Enum.count(events, &(&1[:scope] == "types"))
end
