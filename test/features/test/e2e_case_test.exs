defmodule HologramFeatureTests.E2ECaseTest do
  # Set up as an app's own tests are: the case, then `use Wallaby.Feature`, whose browsers use the
  # test's database with nothing more. Feature tests that need two databases at once are in
  # HologramFeatureTests.E2EIsolationTest.
  use Hologram.Test.E2ECase, async: true
  use Wallaby.Feature

  import HologramFeatureTests.Helpers,
    only: [
      assert_nothing_written: 0,
      assert_same_page_load: 1,
      await_server_todos: 1,
      await_sync_sessions: 2,
      mark_this_page_load: 1,
      mutation_record_rows: 1,
      script_result: 2,
      wait_for_user_id: 2
    ]

  import Hologram.Test.FeatureHelpers,
    only: [
      await_pending_writes: 2,
      focus_tab: 2,
      hold_mutation_requests: 1,
      open_tab: 2,
      tab_handle: 1
    ]

  import Wallaby.Query, only: [button: 1, css: 2]

  alias Hologram.DB.Instance
  alias Hologram.Test.BrowserSession
  alias Hologram.Test.FeatureHelpers
  alias Hologram.Test.RequestToken
  alias HologramFeatureTests.Entities.Item
  alias HologramFeatureTests.Entities.Todo
  alias HologramFeatureTests.Entities.User
  alias HologramFeatureTests.Jobs.RestockItem
  alias HologramFeatureTests.MutationsPage
  alias HologramFeatureTests.WriteQueuePage
  alias Wallaby.Metadata

  # A session start that gets no answer is retried, as in the other feature tests.
  @moduletag create_session_fn: &BrowserSession.create_session/2

  # Writes as well, so that the next test has something to find.
  defp assert_starts_empty(session) do
    assert_nothing_written()

    session
    |> FeatureHelpers.visit(WriteQueuePage)
    |> assert_has(css("#todos li", count: 0))
    |> click(button("Log in as Alice"))
    |> assert_has(css("#result", text: "logged_in_alice"))
    |> click(button("Create alpha"))
    |> assert_has(css("#todos li", count: 1, text: "alpha 0"))

    assert [%Todo{title: "alpha"}] = await_server_todos(1)
    assert [%User{email: "alice@example.com"}] = DB.read(User)
  end

  defp create_todo(title) do
    %{title: title}
    |> Todo.new()
    |> DB.create!()
  end

  defp replica_id(session) do
    script_result(session, "return globalThis.Hologram.durability.replicaId();")
  end

  # Whichever runs second gets what the first one left, and both get what the module's other features
  # and the other module did.
  feature "starts with an empty database", %{session: session} do
    assert_starts_empty(session)
  end

  feature "starts with an empty database after another feature", %{session: session} do
    assert_starts_empty(session)
  end

  feature "shows a row the server created on the open page", %{session: session} do
    create_todo("alpha")

    session
    |> FeatureHelpers.visit(WriteQueuePage)
    |> mark_this_page_load()
    |> assert_has(css("#todos li", count: 1, text: "alpha 0"))

    create_todo("beta")

    session
    |> assert_has(css("#todos li", count: 2))
    |> assert_has(css("#todos li", text: "beta 0"))
    |> assert_same_page_load()
  end

  # The query and write functions, and the DB alias, come from the case.
  feature "shows a change the test made to a row on the open page", %{session: session} do
    create_todo("alpha")

    session
    |> FeatureHelpers.visit(WriteQueuePage)
    |> mark_this_page_load()
    |> assert_has(css("#todos li", count: 1, text: "alpha 0"))

    Todo
    |> filter(title: "alpha")
    |> one()
    |> DB.read()
    |> put_attribute(title: "beta")
    |> DB.update!()

    session
    |> assert_has(css("#todos li", count: 1, text: "beta 0"))
    |> assert_same_page_load()
  end

  # The request that carries the write is held, and the reload takes it with it, so the write reaches
  # the server out of the queue the browser stored.
  feature "delivers a queued write after a reload", %{session: session} do
    session
    |> FeatureHelpers.visit(WriteQueuePage)
    |> hold_mutation_requests()
    |> click(button("Create alpha"))
    |> assert_has(css("#todos li", text: "alpha 0"))
    |> await_pending_writes(1)

    first_replica_id = replica_id(session)

    assert DB.read(Todo) == []

    session
    |> FeatureHelpers.visit(WriteQueuePage)
    |> assert_has(css("#todos li", count: 1, text: "alpha 0"))

    assert [%Todo{title: "alpha"}] = await_server_todos(1)

    assert [%{seq: 1, status: "confirmed"}] = mutation_record_rows(first_replica_id)
  end

  feature "runs a command, and the job it creates as the session's user", %{session: session} do
    %{name: "widget", stock: 0}
    |> Item.new()
    |> DB.create!()

    session
    |> FeatureHelpers.visit(MutationsPage)
    |> click(button("Log in"))
    |> assert_has(css("#result", text: "logged_in"))

    assert [%User{id: user_id}] = DB.read(User)

    session
    |> wait_for_user_id(user_id)
    |> mark_this_page_load()
    |> click(button("Create restock job"))
    |> assert_has(css("#result", text: "created_restock_job"))
    |> assert_has(css("#items", text: "widget: 1"))
    |> assert_has(css("#jobs", text: "1:done"))
    |> assert_same_page_load()

    assert [%RestockItem{actor_id: ^user_id, status: :done}] = DB.read(RestockItem)
  end

  feature "keeps two tabs of one browser current", %{session: session} do
    leading = FeatureHelpers.visit(session, WriteQueuePage)
    first = tab_handle(leading)
    following = open_tab(leading, WriteQueuePage)

    assert await_sync_sessions(replica_id(following), 1) == 1

    create_todo("alpha")

    following
    |> assert_has(css("#todos li", text: "alpha 0"))
    |> click(button("Create gamma"))
    |> focus_tab(first)
    |> assert_has(css("#todos li", text: "alpha 0"))
    |> assert_has(css("#todos li", text: "gamma 0"))

    assert [%Todo{title: "alpha"}, %Todo{title: "gamma"}] = await_server_todos(2)
  end

  # What ties requests to a test in Ecto's sandbox. Wallaby's own reader of it stands for the app's.
  @sessions [[metadata: %{owner: "a test"}]]
  feature "keeps the metadata Wallaby puts into the user agent", %{session: session} do
    create_todo("alpha")

    session
    |> FeatureHelpers.visit(WriteQueuePage)
    |> assert_has(css("#todos li", count: 1, text: "alpha 0"))

    user_agent = script_result(session, "return navigator.userAgent;")

    assert Metadata.extract(user_agent) == %{owner: "a test"}

    # The marker counts as the one the case adds, not one any test would do with.
    assert user_agent ==
             user_agent
             |> strip_marker()
             |> RequestToken.put(Instance.current!().id)
  end

  defp strip_marker(user_agent), do: String.replace(user_agent, ~r/ HologramTest \([^)]*\)$/, "")
end
