defmodule HologramFeatureTests.E2EIsolationTest do
  # Tests that lease two databases stay in this one module: it runs one test at a time, and two such
  # tests at once could each hold a database and wait for the other's.
  use Hologram.Test.E2ECase, async: true
  use HologramFeatureTests.TestCase, async: true

  alias Hologram.DB.Instance
  alias Hologram.MisuseError
  alias Hologram.Test.BrowserSession
  alias Hologram.Test.Databases
  alias Hologram.Test.RequestToken
  alias HologramFeatureTests.Entities.Item
  alias HologramFeatureTests.Entities.Todo
  alias HologramFeatureTests.Entities.User
  alias HologramFeatureTests.Jobs.HoldRun
  alias HologramFeatureTests.Jobs.RestockItem
  alias HologramFeatureTests.MutationsPage
  alias HologramFeatureTests.WriteQueuePage
  alias Wallaby.SessionStore

  # A session start that gets no answer is retried, as in the other feature tests.
  @moduletag create_session_fn: &BrowserSession.create_session/2

  # Writes as well, so that the next test has something to find.
  defp assert_starts_empty(session) do
    assert_nothing_written()

    session
    |> visit(WriteQueuePage)
    |> refute_has(css("#todos li"))
    |> click(button("Log in as Alice"))
    |> assert_text(css("#result"), "logged_in_alice")
    |> click(button("Create alpha"))
    |> assert_text(css("#todos"), "alpha 0")

    assert [%Todo{title: "alpha"}] = await_server_todos(1)
    assert [%User{email: "alice@example.com"}] = DB.read(User)
  end

  # Stands for another test running at the same time, so the features don't depend on how many tests
  # the run has at once: a process with a database of its own, which it hands back as a test does.
  defp start_other_test do
    other =
      start_supervised!({Agent, fn -> nil end}, id: make_ref(), restart: :temporary)

    on_exit(fn -> Databases.release(other) end)

    Agent.update(other, fn nil -> Databases.lease() end, :infinity)

    other
  end

  defp end_other_test(other) do
    Agent.stop(other)

    Databases.release(other)
  end

  defp in_other_test(other, fun) do
    Agent.get(other, fn _instance -> fun.() end, :infinity)
  end

  defp start_other_session(other) do
    in_other_test(other, fn ->
      start_marked_session(marker())
    end)
  end

  # What marks a request as one of the calling process' test.
  defp marker, do: RequestToken.put("", Instance.current!().id)

  # A session of the calling process whose requests carry the given marker.
  defp start_marked_session(marker) do
    create_session_fn =
      BrowserSession.with_user_agent(&BrowserSession.create_session/2, &(&1 <> marker))

    {:ok, session} = Wallaby.start_session(create_session_fn: create_session_fn)

    session
  end

  defp create_item(stock) do
    %{name: "widget", stock: stock}
    |> Item.new()
    |> DB.create!()
  end

  defp create_todo(title) do
    %{title: title}
    |> Todo.new()
    |> DB.create!()
  end

  defp log_in(session, page_module, button_text) do
    session
    |> visit(page_module)
    |> click(button(button_text))
    |> assert_text(css("#result"), "logged_in")
  end

  defp replica_id(session) do
    script_result(session, "return globalThis.Hologram.durability.replicaId();")
  end

  # Records what the server answers the page's mutation requests.
  defp record_mutation_statuses(session) do
    execute_script(session, """
    const real = globalThis.fetch.bind(globalThis);

    globalThis.__mutationStatuses = [];

    globalThis.fetch = async (url, opts) => {
      const response = await real(url, opts);

      if (url === "/hologram/mutation") {
        globalThis.__mutationStatuses.push(response.status);
      }

      return response;
    };
    """)
  end

  defp await_hold_run(label) do
    Enum.reduce_while(1..100, nil, fn _attempt, _acc ->
      case :global.whereis_name({HoldRun, label}) do
        :undefined ->
          Process.sleep(50)
          {:cont, nil}

        pid ->
          {:halt, pid}
      end
    end) || flunk("the held run #{label} never registered")
  end

  # Whichever runs second gets what the first one left, and both get what the module's other features
  # and the other module did.
  feature "starts with an empty database", %{session: session} do
    assert_starts_empty(session)
  end

  feature "starts with an empty database after another feature", %{session: session} do
    assert_starts_empty(session)
  end

  # The last row of each is the proof: it's written once the other's page shows the row before it, so a
  # page that was to show the other's row would do so before its own last one.
  feature "keeps rows and live updates of two tests apart", %{session: session} do
    other = start_other_test()
    other_session = start_other_session(other)

    create_todo("mine_1")
    in_other_test(other, fn -> create_todo("other_1") end)

    session
    |> visit(WriteQueuePage)
    |> mark_this_page_load()
    |> assert_text(css("#todos"), ~r/^mine_1 0$/)

    other_session
    |> visit(WriteQueuePage)
    |> mark_this_page_load()
    |> assert_text(css("#todos"), ~r/^other_1 0$/)

    create_todo("mine_2")
    in_other_test(other, fn -> create_todo("other_2") end)

    assert_text(other_session, css("#todos"), ~r/^other_1 0\s+other_2 0$/)
    create_todo("mine_3")

    session
    |> assert_text(css("#todos"), ~r/^mine_1 0\s+mine_2 0\s+mine_3 0$/)
    |> assert_same_page_load()

    in_other_test(other, fn -> create_todo("other_3") end)

    other_session
    |> assert_text(css("#todos"), ~r/^other_1 0\s+other_2 0\s+other_3 0$/)
    |> assert_same_page_load()

    assert length(DB.read(Todo)) == 3
    assert length(in_other_test(other, fn -> DB.read(Todo) end)) == 3
  end

  feature "keeps queued writes of two tests apart", %{session: session} do
    other = start_other_test()
    other_session = start_other_session(other)

    session
    |> visit(WriteQueuePage)
    |> hold_mutation_requests()
    |> click(button("Create alpha"))
    |> await_pending_writes(1)

    other_session
    |> visit(WriteQueuePage)
    |> hold_mutation_requests()
    |> click(button("Create gamma"))
    |> await_pending_writes(1)

    session
    |> release_mutations()
    |> await_pending_writes(0)

    assert [%Todo{title: "alpha"}] = DB.read(Todo)
    assert in_other_test(other, fn -> DB.read(Todo) end) == []

    other_session
    |> assert_text(css("#todos"), ~r/^gamma 0$/)
    |> await_pending_writes(1)
    |> release_mutations()
    |> await_pending_writes(0)

    assert [%Todo{title: "alpha"}] = DB.read(Todo)
    assert [%Todo{title: "gamma"}] = in_other_test(other, fn -> DB.read(Todo) end)

    replica_id = replica_id(session)
    other_replica_id = replica_id(other_session)

    assert [%{seq: 1}] = mutation_record_rows(replica_id)
    assert mutation_record_rows(other_replica_id) == []

    in_other_test(other, fn ->
      assert [%{seq: 1}] = mutation_record_rows(other_replica_id)
      assert mutation_record_rows(replica_id) == []
    end)
  end

  feature "keeps commands of two tests apart", %{session: session} do
    other = start_other_test()
    other_session = start_other_session(other)

    log_in(session, WriteQueuePage, "Log in as Alice")

    assert in_other_test(other, fn -> DB.read(User) end) == []

    log_in(other_session, WriteQueuePage, "Log in as Bob")

    assert [%User{email: "alice@example.com"} = alice] = DB.read(User)

    assert [%User{email: "bob@example.com"} = bob] =
             in_other_test(other, fn -> DB.read(User) end)

    wait_for_user_id(session, alice.id)
    wait_for_user_id(other_session, bob.id)
  end

  feature "keeps jobs of two tests apart", %{session: session} do
    other = start_other_test()
    other_session = start_other_session(other)

    create_item(0)
    in_other_test(other, fn -> create_item(10) end)

    log_in(session, MutationsPage, "Log in")
    log_in(other_session, MutationsPage, "Log in")

    assert [%User{id: user_id}] = DB.read(User)
    assert [%User{id: other_user_id}] = in_other_test(other, fn -> DB.read(User) end)

    wait_for_user_id(session, user_id)
    wait_for_user_id(other_session, other_user_id)

    session
    |> click(button("Create restock job"))
    |> assert_text(css("#items"), "widget: 1")
    |> assert_text(css("#jobs"), ~r/^1:done$/)

    assert in_other_test(other, fn -> DB.read(RestockItem) end) == []
    assert [%Item{stock: 10}] = in_other_test(other, fn -> DB.read(Item) end)

    other_session
    |> click(button("Create restock job"))
    |> assert_text(css("#items"), "widget: 11")
    |> assert_text(css("#jobs"), ~r/^1:done$/)

    assert [%Item{stock: 1}] = DB.read(Item)
    assert [%RestockItem{actor_id: ^user_id, status: :done}] = DB.read(RestockItem)

    assert [%RestockItem{actor_id: ^other_user_id, status: :done}] =
             in_other_test(other, fn -> DB.read(RestockItem) end)
  end

  feature "keeps the tabs of two tests apart", %{session: session} do
    other = start_other_test()
    other_session = start_other_session(other)

    first = tab_handle(session)
    other_first = tab_handle(other_session)

    visit(session, WriteQueuePage)
    open_tab(session, WriteQueuePage)

    visit(other_session, WriteQueuePage)
    open_tab(other_session, WriteQueuePage)

    create_todo("mine")
    in_other_test(other, fn -> create_todo("other") end)

    for {tabs, first, title} <- [{session, first, "mine"}, {other_session, other_first, "other"}] do
      assert await_sync_sessions(replica_id(tabs), 1) == 1

      tabs
      |> assert_text(css("#todos"), ~r/^#{title} 0$/)
      |> focus_tab(first)
      |> assert_text(css("#todos"), ~r/^#{title} 0$/)
    end
  end

  # The release is what ends a test's lease, and its database must not be emptied for another test
  # while a browser of it can still write. Wallaby ends a test's browsers on its own time.
  feature "ends a test once its browsers are gone" do
    other = start_other_test()
    other_session = start_other_session(other)

    visit(other_session, WriteQueuePage)

    end_other_test(other)

    assert SessionStore.list_sessions_for(owner_pid: other) == []

    assert %HTTPoison.Response{body: body} = HTTPoison.get!(other_session.session_url <> "/url")
    assert body =~ "invalid session id"
  end

  feature "refuses the writes of what an ended test left running", %{session: session} do
    other = start_other_test()
    marker = in_other_test(other, &marker/0)
    test_pid = self()

    leftover =
      in_other_test(other, fn ->
        spawn(fn ->
          receive do
            :go -> send(test_pid, {:leftover, catch_error(create_todo("leftover"))})
          end
        end)
      end)

    # Unique, as the run registers under it for the whole node.
    label = "left_#{System.unique_integer([:positive])}"

    in_other_test(other, fn -> Job.create!(HoldRun, label: label) end)

    run_ref =
      label
      |> await_hold_run()
      |> Process.monitor()

    # This one is the test's own session, so the end of the other test doesn't end it.
    left_session = start_marked_session(marker)

    left_session
    |> visit(WriteQueuePage)
    |> record_mutation_statuses()
    |> hold_mutation_requests()
    |> click(button("Create alpha"))
    |> await_pending_writes(1)

    end_other_test(other)

    # A test that comes after it, which may have got its database.
    next = start_other_test()

    # A run that was let end by itself would end normally.
    assert_receive {:DOWN, ^run_ref, :process, _run, reason}, 5_000
    assert reason != :normal

    send(leftover, :go)

    assert_receive {:leftover, %MisuseError{message: message}}, 5_000
    assert message =~ "has ended"

    left_session
    |> release_mutations()
    |> await_script("return globalThis.__mutationStatuses.length > 0;")
    |> assert_script_result("return globalThis.__mutationStatuses[0];", 503)

    visit(left_session, "/write-queue")
    assert_script_result(left_session, "return document.querySelector('#todos') === null;", true)

    assert %HTTPoison.Response{status_code: 503} =
             HTTPoison.get!(http_url() <> "/write-queue", [{"user-agent", marker}])

    in_other_test(next, fn ->
      assert_nothing_written()
      assert DB.read(HoldRun) == []
    end)

    assert_nothing_written()

    session
    |> visit(WriteQueuePage)
    |> refute_has(css("#todos li"))
  end
end
