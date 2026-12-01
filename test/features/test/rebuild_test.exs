defmodule HologramFeatureTests.RebuildTest do
  # async: false - each test truncates the shared tables and changes the rebuild option, which the
  # whole node reads.
  use HologramFeatureTests.TestCase, async: false

  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.Sync.Rebuild
  alias Hologram.Sync.Sessions
  alias HologramFeatureTests.ActionWritesPage
  alias HologramFeatureTests.Entities.Shoe
  alias HologramFeatureTests.Entities.Todo
  alias HologramFeatureTests.LazyLoadMorePage
  alias HologramFeatureTests.QuerySnapshotPage
  alias HologramFeatureTests.StoppedTabPage
  alias HologramFeatureTests.WriteQueuePage

  # What a browser does with rows that went wrong on it once the server is booted with the
  # rebuild_local_databases option turned on: it's sent everything again, once for each time the
  # option is turned on.
  #
  # The lever is SQL: a change made in the table with no entry in the operations log is one no
  # stream brings, so the browser is left with a wrong row, and the table holds the right one. A
  # stream cut afterwards has the browser come back with its place, as after a deploy.
  #
  # The log is settled before the first visit: a place below the log's newest change would have
  # the browser sent everything again with no rebuild asked for, or sent the rows it lacks.

  # How long a second tab's runtime is held, which is how long it is starting after its page was
  # rendered.
  @runtime_hold_ms 6_000

  @shoe_table ~s("hologram_data"."#{Mapper.table_name(Shoe)}")

  @table ~s("hologram_data"."#{Mapper.table_name(Todo)}")

  setup do
    truncate_entity_tables([Shoe, Todo])

    sync_config = Application.fetch_env(:hologram, :sync)
    marker = read_marker()
    seq = Rebuild.seq()

    on_exit(fn ->
      case sync_config do
        {:ok, value} -> Application.put_env(:hologram, :sync, value)
        :error -> Application.delete_env(:hologram, :sync)
      end

      write_marker(marker)
      Rebuild.put_seq(seq)
    end)

    # The test env runs no boot step, so this is the boot before the one that turns the option on.
    boot(false)
  end

  # A boot of the node with the option on or off, which is what the boot step does of it.
  defp boot(enabled) do
    sync_config =
      :hologram
      |> Application.get_env(:sync, [])
      |> Keyword.put(:rebuild_local_databases, enabled)

    Application.put_env(:hologram, :sync, sync_config)

    :ignore = Rebuild.at_boot()

    :ok
  end

  defp read_marker do
    statement = """
    SELECT "local_database_rebuild_seq", "local_database_rebuild_enabled"
    FROM "hologram_system"."database"
    """

    {:ok, %Postgrex.Result{rows: [marker]}} = Connection.query(statement, [])

    marker
  end

  defp write_marker(marker) do
    statement = """
    UPDATE "hologram_system"."database"
    SET "local_database_rebuild_seq" = $1, "local_database_rebuild_enabled" = $2
    """

    {:ok, _result} = Connection.query(statement, marker)

    :ok
  end

  # Runs the function with the node as it was before the last rebuild was started.
  defp as_node_behind(fun) do
    seq = Rebuild.seq()

    Rebuild.put_seq(seq - 1)
    result = fun.()
    Rebuild.put_seq(seq)

    result
  end

  defp create_shoe(name) do
    %{category: "running", name: name}
    |> Shoe.new()
    |> DB.create!()
  end

  defp create_todo(attributes) do
    attributes
    |> Todo.new()
    |> DB.create!()
  end

  defp put_column(title, column, value) do
    {:ok, %Postgrex.Result{num_rows: 1}} =
      Connection.query(~s(UPDATE #{@table} SET "#{column}" = $1 WHERE "title" = $2), [
        value,
        title
      ])

    :ok
  end

  # The shoe's number stays as it was.
  defp rename_shoe(name, new_name) do
    statement = ~s(UPDATE #{@shoe_table} SET "name" = $1 WHERE "name" = $2)

    {:ok, %Postgrex.Result{num_rows: 1}} = Connection.query(statement, [new_name, name])

    :ok
  end

  # Answers the row it took, for put_row/1.
  defp take_row(title) do
    statement = """
    DELETE FROM #{@table} AS "todo" WHERE "title" = $1 RETURNING to_jsonb("todo")::text
    """

    {:ok, %Postgrex.Result{rows: [[row]]}} = Connection.query(statement, [title])

    row
  end

  defp put_row(row) do
    statement = """
    INSERT INTO #{@table} SELECT * FROM jsonb_populate_record(NULL::#{@table}, $1::text::jsonb)
    """

    {:ok, %Postgrex.Result{num_rows: 1}} = Connection.query(statement, [row])

    :ok
  end

  defp cut_stream(session) do
    session
    |> current_instance_id()
    |> simulate_sse_disconnect()

    session
  end

  # The browser came back with a place the server took, rather than to be sent everything again:
  # only such a session hashes drops. The session of the cut stream can still be ending, and the
  # tests here cut a stream that was sent everything.
  defp await_caught_up(session, attempts_left \\ 100)

  defp await_caught_up(_session, 0) do
    flunk("no session that came back with a place is serving the browser")
  end

  defp await_caught_up(session, attempts_left) do
    if Enum.any?(Sessions.list(), fn {pid, _user_id} -> hashes_drops?(pid) end) do
      session
    else
      Process.sleep(50)
      await_caught_up(session, attempts_left - 1)
    end
  end

  # A session that ended since it was listed exits the call.
  defp hashes_drops?(session_pid) do
    :sys.get_state(session_pid).drop_salt != nil
  catch
    :exit, _reason -> false
  end

  defp replica_id(session) do
    script_result(session, "return globalThis.Hologram.durability.replicaId();")
  end

  # A tab of the given page, with its store rebuilt: alpha is the only row, with 5 votes.
  defp open_rebuilt_tab(session, page_module) do
    create_todo(%{title: "alpha"})
    await_log_settled()

    session =
      session
      |> visit(page_module)
      |> assert_text(css("#todos"), "alpha 0")
      |> await_local_fill()

    put_column("alpha", "votes", 5)
    boot(true)

    # The place is given up when the rebuild starts and held again at its end, so it's awaited once
    # the right row is shown, which says it started.
    session
    |> cut_stream()
    |> assert_text(css("#todos"), ~r/^alpha 5$/)
    |> await_local_fill()
    |> await_durable_writes()
  end

  feature "puts an open tab's rows right", %{session: session} do
    Enum.each(["alpha", "beta", "gamma"], &create_todo(%{title: &1}))
    await_log_settled()

    gamma = take_row("gamma")

    session =
      session
      |> visit(ActionWritesPage)
      |> assert_text(css("#todos"), ~r/^alpha 0\nbeta 0$/)
      |> await_local_fill()
      |> mark_this_page_load()

    put_column("alpha", "votes", 5)
    take_row("beta")
    put_row(gamma)

    boot(true)

    session
    |> cut_stream()
    |> assert_text(css("#todos"), ~r/^alpha 5\ngamma 0$/)
    |> assert_same_page_load()
  end

  feature "rebuilds once for each time the option is turned on", %{session: session} do
    session =
      session
      |> open_rebuilt_tab(ActionWritesPage)
      |> mark_this_page_load()

    put_column("alpha", "votes", 6)
    boot(true)

    session
    |> cut_stream()
    |> await_caught_up()

    # A change of a row after the catch-up: what is on screen with it is what the catch-up left.
    create_todo(%{title: "beta"})

    session
    |> assert_text(css("#todos"), ~r/^alpha 5\nbeta 0$/)
    |> await_local_fill()

    boot(false)
    boot(true)

    session
    |> cut_stream()
    |> assert_text(css("#todos"), ~r/^alpha 6\nbeta 0$/)
    |> assert_same_page_load()
  end

  # The page carries no rows, so what it reads can only have come from the browser's own store and
  # the stream.
  feature "puts right the rows of a browser that was away while the option was on", %{
    session: session
  } do
    create_todo(%{title: "alpha"})
    create_todo(%{done: true, title: "beta"})
    await_log_settled()

    session
    |> visit(QuerySnapshotPage)
    |> await_local_fill()
    |> click(button("Hold query"))
    |> await_local_read("Read query", "result", "read_[beta]")
    |> await_durable_writes()
    |> visit("/external")
    |> await_leader_locks(:held, 0)

    put_column("alpha", "done", true)
    take_row("beta")

    boot(true)
    boot(false)

    session
    |> visit(QuerySnapshotPage)
    |> click(button("Hold query"))
    |> await_local_read("Read query", "result", "read_[alpha]")
  end

  # Both writes wait while the rows are sent again. The vote is a move, shown over the row as the
  # rebuild put it right, and the numbers the server recorded the two under say they went out in
  # order, under the identity the browser kept.
  feature "sends the writes made before the rebuild", %{session: session} do
    create_todo(%{title: "alpha"})
    await_log_settled()

    session =
      session
      |> visit(WriteQueuePage)
      |> assert_text(css("#todos"), "alpha 0")
      |> await_local_fill()
      |> hold_mutation_requests()
      |> click(button("Vote"))
      |> assert_text(css("#todos"), "alpha 1")
      |> click(button("Rename alpha"))
      |> assert_text(css("#todos"), "beta 1")
      |> await_pending_writes(2)
      |> await_durable_writes()

    held_replica_id = replica_id(session)

    put_column("alpha", "votes", 5)
    boot(true)

    session
    |> cut_stream()
    |> assert_text(css("#todos"), ~r/^beta 6$/)
    |> await_local_fill()
    |> await_pending_writes(2)

    assert [%Todo{title: "alpha", votes: 5}] = DB.read(Todo)

    session
    |> release_mutations()
    |> await_pending_writes(0)
    |> assert_text(css("#todos"), ~r/^beta 6$/)

    assert [%Todo{title: "beta", votes: 6}] = DB.read(Todo)

    assert [
             %{seq: 1, result: %{"status" => "confirmed"}},
             %{seq: 2, result: %{"status" => "confirmed"}}
           ] = mutation_record_rows(held_replica_id)
  end

  # The tab that follows has no stream of its own, so it is told through the tab that leads.
  feature "puts the rows of every tab right", %{session: session} do
    Enum.each(["alpha", "beta"], &create_todo(%{title: &1}))
    await_log_settled()

    leading =
      session
      |> visit(WriteQueuePage)
      |> await_local_fill()

    first = tab_handle(leading)
    leading_instance_id = current_instance_id(leading)

    following =
      leading
      |> open_tab(WriteQueuePage)
      |> assert_text(css("#todos"), ~r/^alpha 0\nbeta 0$/)
      |> await_local_fill()
      |> mark_this_page_load()

    refute leader?(following)

    put_column("alpha", "votes", 5)
    take_row("beta")

    boot(true)
    simulate_sse_disconnect(leading_instance_id)

    following
    |> assert_text(css("#todos"), ~r/^alpha 5$/)
    |> assert_same_page_load()

    refute leader?(following)

    following
    |> focus_tab(first)
    |> assert_text(css("#todos"), ~r/^alpha 5$/)
  end

  # The page is rendered by a node the rebuild hasn't reached, with the row wrong, and at a point
  # at or past the place the store holds. So only the rebuild the store names says to take the
  # store's row over the page's.
  #
  # The second tab leads, since a tab that follows takes the store's rows whatever the points say.
  # So the first tab goes to a page in no group before the second one starts. The second one greets
  # the server from the stored place, and is sent nothing about the row.
  #
  # The second tab's runtime is held, which holds it between its page's render and its read of the
  # store. The browser puts the new tab in front, and a tab behind gets no animation frames, so the
  # first tab goes back in front.
  feature "keeps a starting tab from showing a row rendered before the rebuild", %{
    session: session
  } do
    # Armed at 0 first, so the browser doesn't keep the runtime the first tab fetches.
    first =
      session
      |> visit("/external")
      |> simulate_slow_runtime(0)
      |> open_rebuilt_tab(WriteQueuePage)
      |> simulate_slow_runtime(@runtime_hold_ms)

    first_handle = tab_handle(first)

    put_column("alpha", "votes", 1)

    second =
      as_node_behind(fn ->
        handle = open_tab_behind(first, WriteQueuePage)

        first
        |> focus_tab(first_handle)
        |> await_tab_behind_rendered()

        handle
      end)

    put_column("alpha", "votes", 5)

    refute tab_behind_started?(first)

    first
    |> visit("/external")
    |> await_leader_locks(:held, 0)
    |> focus_tab(second)
    |> await_page_mount(WriteQueuePage)
    |> assert_text(css("#todos"), ~r/^alpha 5$/)
    |> await_leader()
  end

  feature "keeps a running tab from taking a row rendered before the rebuild", %{
    session: session
  } do
    create_todo(%{title: "extra"})

    extra = take_row("extra")

    session =
      session
      |> open_rebuilt_tab(StoppedTabPage)
      |> mark_this_page_load()

    as_node_behind(fn ->
      put_row(extra)

      session
      |> click(link("Write queue link"))
      |> assert_page(WriteQueuePage)
    end)

    take_row("extra")

    # A change after the page's mount: what is on screen with it is all the tab holds.
    create_todo(%{title: "beta"})

    session
    |> assert_text(css("#todos"), ~r/^alpha 5\nbeta 0$/)
    |> assert_same_page_load()
  end

  # The fill sends no row of a lazy type, so the row is put right by the session, which takes a row
  # presented under its current number for the right one.
  feature "puts right a row of a lazy type", %{session: session} do
    shoe = create_shoe("wrong")
    await_log_settled()

    session =
      session
      |> visit(LazyLoadMorePage)
      |> assert_text(css("#shoes"), ~r/^wrong$/)
      |> await_local_fill()
      |> await_stored_rows(Shoe, [shoe])
      |> mark_this_page_load()

    rename_shoe("wrong", "right")
    boot(true)

    session
    |> cut_stream()
    |> assert_text(css("#shoes"), ~r/^right$/)
    |> assert_same_page_load()
  end

  # The second tab's page alone brings the shoe, wrong under its current number, and the store was
  # rebuilt with no shoe in it. So no stored row is there to take over the page's, and the session
  # sends the shoe only when the tab presents it with no number.
  #
  # The tabs are handled as for the starting tab above: the second one's runtime is held until the
  # shoe is put right, and it leads.
  feature "keeps a starting tab from showing a row of a lazy type rendered before the rebuild", %{
    session: session
  } do
    create_shoe("right")

    # Armed at 0 first, so the browser doesn't keep the runtime the first tab fetches.
    first =
      session
      |> visit("/external")
      |> simulate_slow_runtime(0)
      |> open_rebuilt_tab(WriteQueuePage)
      |> await_stored_rows(Shoe, [])
      |> simulate_slow_runtime(@runtime_hold_ms)

    first_handle = tab_handle(first)

    rename_shoe("right", "wrong")

    second =
      as_node_behind(fn ->
        handle = open_tab_behind(first, LazyLoadMorePage)

        first
        |> focus_tab(first_handle)
        |> await_tab_behind_rendered()

        handle
      end)

    rename_shoe("wrong", "right")

    refute tab_behind_started?(first)

    first
    |> visit("/external")
    |> await_leader_locks(:held, 0)
    |> focus_tab(second)
    |> await_page_mount(LazyLoadMorePage)
    |> assert_text(css("#shoes"), ~r/^right$/)
    |> await_leader()
  end
end
