defmodule HologramFeatureTests.LazyReconnectTest do
  # async: false - each test truncates the shared tables, and one the operations log.
  use HologramFeatureTests.TestCase, async: false

  import Hologram.DB.EntityOperations, only: [delete: 2, update: 3]

  alias Hologram.Auth
  alias Hologram.Auth.RoleGrant
  alias Hologram.DB
  alias Hologram.Realtime.SSE
  alias HologramFeatureTests.Entities.Memo
  alias HologramFeatureTests.Entities.Note
  alias HologramFeatureTests.Entities.ProjectMember
  alias HologramFeatureTests.Entities.Shoe
  alias HologramFeatureTests.Entities.User
  alias HologramFeatureTests.LazyListPage
  alias HologramFeatureTests.LazyTotalsPage

  # How long a reconnect is held from attaching, so that what a test changes meanwhile certainly
  # lands while the stream is down.
  @attach_delay_ms 2_000

  @stream_connected_script "return globalThis.Hologram?.['sseConnected?'];"

  setup do
    truncate_entity_tables([Memo, Note, ProjectMember, RoleGrant, Shoe, User])
  end

  defp create_shoe(category, name, opts \\ []) do
    %{category: category, name: name, public: Keyword.get(opts, :public, true)}
    |> Shoe.new()
    |> DB.create!()
  end

  defp session_user do
    User
    |> DB.read()
    |> Enum.find(&(&1.email == "session@example.com"))
  end

  # Opens the running shoes and waits until the session keeps them current.
  defp visit_running_shoes(session, page_module, params, held_shoes) do
    session
    |> visit(page_module, params)
    |> await_local_fill()
    |> await_stored_rows(Shoe, held_shoes)
    |> mark_this_page_load()
  end

  # Cuts the stream, runs the changes once the browser noticed, and waits until it is back.
  defp while_disconnected(session, fun) do
    session
    |> set_cookie(SSE.attach_delay_cookie(), to_string(@attach_delay_ms))
    |> current_instance_id()
    |> simulate_sse_disconnect()

    await_script(session, "return globalThis.Hologram?.['sseConnected?'] === false;")

    fun.()

    session
    |> assert_script_result(@stream_connected_script, false)
    |> await_script(@stream_connected_script)
  end

  feature "shows what changed while the stream was down", %{session: session} do
    boot = create_shoe("hiking", "boot")
    clog = create_shoe("running", "clog")
    loafer = create_shoe("running", "loafer")
    mover = create_shoe("running", "mover")
    runner = create_shoe("running", "runner")
    sandal = create_shoe("running", "sandal")

    session =
      visit_running_shoes(
        session,
        LazyListPage,
        [category: "running"],
        [clog, loafer, mover, runner, sandal]
      )

    assert_text(session, css("#shoes"), ~r/^clog,loafer,mover,runner,sandal$/)

    reconnected =
      while_disconnected(session, fn ->
        update(Shoe, boot.id, category: "running")
        update(Shoe, clog.id, name: "zori")
        update(Shoe, loafer.id, public: false)
        update(Shoe, mover.id, category: "hiking")
        delete(Shoe, sandal.id)
        create_shoe("hiking", "unseen")
        create_shoe("running", "racer")
      end)

    reconnected
    |> assert_text(css("#shoes"), ~r/^boot,racer,runner,zori$/)
    |> assert_same_page_load()
  end

  # The browser holds the rows it lost access to and the ones deleted until it presents them to the
  # new session, which must have them dropped from its store.
  feature "drops from the browser the rows it may no longer hold", %{session: session} do
    loafer = create_shoe("running", "loafer")
    runner = create_shoe("running", "runner")
    sandal = create_shoe("running", "sandal")

    session
    |> visit_running_shoes(LazyListPage, [category: "running"], [loafer, runner, sandal])
    |> while_disconnected(fn ->
      update(Shoe, loafer.id, public: false)
      delete(Shoe, sandal.id)
    end)
    |> assert_text(css("#shoes"), ~r/^runner$/)
    |> await_stored_rows(Shoe, [runner])
    |> assert_same_page_load()
  end

  # The rows the browser already holds as they stand aren't sent again.
  feature "is sent only the rows that changed or are new", %{session: session} do
    runner = create_shoe("running", "runner")
    sandal = create_shoe("running", "sandal")
    trainer = create_shoe("running", "trainer")

    session =
      session
      |> visit_running_shoes(LazyListPage, [category: "running"], [runner, sandal, trainer])
      |> record_sent_rows()

    reconnected =
      while_disconnected(session, fn ->
        update(Shoe, sandal.id, name: "slipper")
        create_shoe("running", "racer")
      end)

    reconnected
    |> assert_text(css("#shoes"), ~r/^racer,runner,slipper,trainer$/)
    |> assert_same_page_load()

    racer =
      Shoe
      |> DB.read()
      |> Enum.find(&(&1.name == "racer"))

    assert sent_row_ids(reconnected, Shoe) == Enum.sort([racer.id, sandal.id])
  end

  feature "follows a role granted and one revoked while the stream was down",
          %{session: session} do
    granted = create_shoe("running", "granted", public: false)
    revoked = create_shoe("running", "revoked", public: false)
    runner = create_shoe("running", "runner")

    session
    |> visit(LazyListPage, category: "running")
    |> click(button("Log in"))
    |> assert_text(css("#result"), "logged_in")

    user = session_user()
    Auth.grant_role(user, :viewer, revoked)

    session
    |> visit_running_shoes(LazyListPage, [category: "running"], [revoked, runner])
    |> assert_text(css("#shoes"), ~r/^revoked,runner$/)
    |> while_disconnected(fn ->
      Auth.grant_role(user, :viewer, granted)
      Auth.revoke_role(user, :viewer, revoked)
    end)
    |> assert_text(css("#shoes"), ~r/^granted,runner$/)
    |> await_stored_rows(Shoe, [granted, runner])
    |> assert_same_page_load()
  end

  feature "shows a total that changed while the stream was down", %{session: session} do
    shoes = Enum.map(~w(a b c d), &create_shoe("running", &1))

    session
    |> visit_running_shoes(
      LazyTotalsPage,
      [initial_category: "running"],
      Enum.take(shoes, 3)
    )
    |> assert_text(css("#totals"), ~r/^3 of 4$/)
    |> while_disconnected(fn -> create_shoe("running", "e") end)
    |> assert_text(css("#totals"), ~r/^3 of 5$/)
    |> assert_text(css("#shoes"), ~r/^a,b,c$/)
    |> await_stored_rows(Shoe, Enum.take(shoes, 3))
    |> assert_same_page_load()
  end

  feature "keeps the list current after a reconnect", %{session: session} do
    runner = create_shoe("running", "runner")

    session =
      session
      |> visit_running_shoes(LazyListPage, [category: "running"], [runner])
      |> while_disconnected(fn -> update(Shoe, runner.id, name: "sprinter") end)
      |> assert_text(css("#shoes"), ~r/^sprinter$/)

    create_shoe("running", "racer")

    assert_text(session, css("#shoes"), ~r/^racer,sprinter$/)

    update(Shoe, runner.id, name: "trainer")

    session
    |> assert_text(css("#shoes"), ~r/^racer,trainer$/)
    |> assert_same_page_load()
  end

  # Emptying the operations log is the lever for a start-over, as in the resync tests: the browser
  # names a place the log can't speak for, so it is filled again. The fill brings no shoes, and its
  # end must not take away the ones the browser holds. The sync requests are held, so the session
  # can't answer for the shoes before the fill is over, and the frames to see it start over.
  feature "keeps the lazy rows through a start-over and drops the ones gone", %{session: session} do
    runner = create_shoe("running", "runner")
    sandal = create_shoe("running", "sandal")

    session
    |> visit_running_shoes(LazyListPage, [category: "running"], [runner, sandal])
    |> hold_sync_frames()
    |> hold_sync_requests()
    |> while_disconnected(fn ->
      truncate_oplog()
      delete(Shoe, sandal.id)
    end)
    |> await_held_all_marker()
    |> assert_no_place()
    |> release_sync_frames()
    |> await_local_fill()
    |> assert_text(css("#shoes"), ~r/^runner,sandal$/)
    |> await_held_sync_request()
    |> release_sync_requests()
    |> assert_text(css("#shoes"), ~r/^runner$/)
    |> await_stored_rows(Shoe, [runner])
    |> assert_same_page_load()
  end
end
