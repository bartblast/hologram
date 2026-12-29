defmodule HologramFeatureTests.IdentityChangeTest do
  # async: false - `live_stream_pids/0` lists every live stream of the node, so a stream another
  # running test opens could be taken for the held one.
  use HologramFeatureTests.TestCase, async: false

  alias Hologram.DB
  alias Hologram.Realtime.SSE
  alias Hologram.Realtime.SubscriptionRegistry
  alias HologramFeatureTests.Entities.Memo
  alias HologramFeatureTests.Entities.Note
  alias HologramFeatureTests.Entities.User
  alias HologramFeatureTests.IdentityChangeDestinationPage
  alias HologramFeatureTests.IdentityChangePage
  alias HologramFeatureTests.IdentityChangeUserPage
  alias HologramFeatureTestsWeb.Plugs.SlowPageBundle

  @stream_connected_script "return globalThis.Hologram?.['sseConnected?'];"

  # Each user reads only the memos they wrote, so what a tab lists says whose rows it holds.
  setup do
    ann = create_user("ann@example.com")
    bob = create_user("bob@example.com")

    create_memo(ann, "ann_memo")
    create_memo(bob, "bob_memo")

    %{ann: ann, bob: bob}
  end

  defp create_memo(author, body) do
    %{author_id: author.id, body: body}
    |> Memo.new()
    |> DB.create!()
  end

  defp create_user(email) do
    %{email: email}
    |> User.new()
    |> DB.create!()
  end

  # Starts each test from a page mounted as Ann. Past it, nothing reloads the page: the tab learns
  # of each change of user from the server, and the page load marked here is still the one shown
  # at the end. The tab follows the login before the reload, so the document mark is what says the
  # reload landed.
  defp log_in_as_ann(session) do
    session
    |> visit(IdentityChangePage)
    |> click(button("Log in as Ann"))
    |> assert_text(css("#result"), "logged_in_as_ann")
    |> mark_document()
    |> reload()
    |> wait_for_unmarked_document()
    |> assert_page(IdentityChangePage)
    |> assert_text(css("#session_user"), "ann@example.com")
    |> assert_text(css("#memos"), ~r/\Aann_memo\z/)
    |> mark_this_page_load()
  end

  defp session_cookie(session) do
    %{"value" => value} =
      session
      |> cookies()
      |> Enum.find(&(&1["name"] == "phoenix_session"))

    value
  end

  # Records every time the page shows another user, or rows other than the given ones. Once the
  # page has shown the user with their rows, a page without either counts too.
  defp watch_for_other_rows(session, email, memos) do
    script = """
    const [email, memos] = arguments;
    globalThis.__otherRows = [];
    let shown = false;

    const check = () => {
      const shownEmail = document.querySelector("#session_user")?.textContent.trim();
      const shownMemos = document.querySelector("#memos")?.textContent.trim();

      if (shownEmail === email && shownMemos === memos) {
        shown = true;
      } else if (shown || (shownEmail ?? email) !== email || (shownMemos ?? memos) !== memos) {
        globalThis.__otherRows.push([shownEmail, shownMemos]);
      }
    };

    new MutationObserver(check).observe(document.documentElement, {
      characterData: true,
      childList: true,
      subtree: true,
    });

    check();
    """

    execute_script(session, script, [email, memos])
  end

  # Answers the notes there are when the wait runs out, for the caller to assert on.
  defp await_server_notes(count \\ 1, attempts_left \\ 100) do
    notes = DB.read(Note)

    if length(notes) < count and attempts_left > 0 do
      Process.sleep(50)
      await_server_notes(count, attempts_left - 1)
    else
      notes
    end
  end

  # A stream held before it subscribes to the announcements has joined the live reload topic but
  # isn't in the subscription registry yet, which it joins only after it subscribes. The killed
  # stream it replaces can stay on the topic for a moment after it's down, since the registry drops
  # it asynchronously, so it's left out by being dead and by being one of those that were there
  # before it was killed.
  defp await_held_stream(session, earlier_pids, attempts_left \\ 200)

  defp await_held_stream(_session, _earlier_pids, 0) do
    raise Wallaby.ExpectationNotMetError,
          "Timed out waiting for a stream held before it subscribes"
  end

  defp await_held_stream(session, earlier_pids, attempts_left) do
    attached =
      SubscriptionRegistry.ets_table_name()
      |> :ets.tab2list()
      |> MapSet.new(fn {_instance_id, entry} -> entry.sse_pid end)

    held? =
      Enum.any?(live_stream_pids(), fn pid ->
        pid not in earlier_pids and Process.alive?(pid) and not MapSet.member?(attached, pid)
      end)

    if held? do
      session
    else
      Process.sleep(50)
      await_held_stream(session, earlier_pids, attempts_left - 1)
    end
  end

  # The command registers its process a moment after the click that sends it.
  defp await_held_command(attempts_left \\ 100) do
    case :global.whereis_name({IdentityChangePage, :push_once_let_go}) do
      :undefined when attempts_left > 0 ->
        Process.sleep(50)
        await_held_command(attempts_left - 1)

      :undefined ->
        flunk("the held command never registered")

      pid ->
        pid
    end
  end

  # Counts the warnings of actions the tab dropped because their reply was made for another user.
  defp record_dropped_actions(session) do
    execute_script(session, """
    globalThis.__droppedActions = 0;
    const warn = console.warn;

    console.warn = (...args) => {
      if (String(args[0]).startsWith("Hologram: dropped the actions of a command's reply")) {
        globalThis.__droppedActions += 1;
      }

      warn(...args);
    };
    """)
  end

  # Counts the warnings of actions the tab dropped because the user changed while they waited to
  # run.
  defp record_dropped_waiting_actions(session) do
    execute_script(session, """
    globalThis.__droppedWaitingActions = 0;
    const warn = console.warn;

    console.warn = (...args) => {
      if (String(args[0]).startsWith("Hologram: dropped an action that was waiting to run")) {
        globalThis.__droppedWaitingActions += 1;
      }

      warn(...args);
    };
    """)
  end

  # Holds the timers of actions delayed by 3 seconds, the delay of the "Delayed note" button, until
  # the test lets them go, so a delayed action can't run before a step the test waits for.
  defp hold_delayed_action_timers(session) do
    execute_script(session, """
    const heldTimers = [];
    const setTimeoutWithoutHold = globalThis.setTimeout;

    globalThis.setTimeout = (callback, delay, ...args) => {
      if (delay === 3000) {
        heldTimers.push(() => callback(...args));
        return 0;
      }

      return setTimeoutWithoutHold(callback, delay, ...args);
    };

    globalThis.__releaseDelayedActionTimers = () => {
      globalThis.setTimeout = setTimeoutWithoutHold;
      heldTimers.splice(0).forEach((release) => release());
    };
    """)
  end

  # Every stream the server runs, the held ones included, as far as it knows.
  defp live_stream_pids do
    for {pid, _value} <- Registry.lookup(Hologram.PubSub, "hologram_live_reload"), do: pid
  end

  # The driver raises on an error the page logs, whichever step it happens to come up in. The page
  # doesn't log the uncaught ones past this.
  defp keep_js_errors_from_the_driver(session) do
    execute_script(session, """
    for (const type of ["error", "unhandledrejection"]) {
      addEventListener(type, (event) => event.preventDefault());
    }
    """)
  end

  # Cuts the tab's stream, and holds its reconnect after its request has carried the tab's cookie
  # but before it listens for changes of user. Until the hold ends, so for the whole of a test, the
  # tab hears of a change made in the meantime from no stream.
  defp hold_stream(session) do
    instance_id =
      session
      |> set_cookie(SSE.subscribe_delay_cookie(), "8000")
      |> current_instance_id()

    await_live_sse_pid(instance_id)

    earlier_pids = live_stream_pids()
    simulate_sse_disconnect(instance_id)

    await_held_stream(session, earlier_pids)
  end

  defp assert_serves_ann(session) do
    session
    |> assert_text(css("#session_user"), "ann@example.com")
    |> assert_text(css("#memos"), ~r/\Aann_memo\z/)
  end

  defp assert_serves_bob(session) do
    session
    |> assert_text(css("#session_user"), "bob@example.com")
    |> assert_text(css("#memos"), ~r/\Abob_memo\z/)
  end

  defp assert_serves_nobody(session) do
    session
    |> assert_text(css("#session_user"), "anonymous")
    |> assert_text(css("#memos"), ~r/\A\z/)
  end

  # The action has either been dropped, or written its note as Bob, which the server takes, so a
  # run without the fix fails fast.
  defp assert_dropped_waiting_action(session) do
    await_dropped_waiting_action_or_note(session)

    session
    |> assert_script_result("return globalThis.__droppedWaitingActions;", 1)
    |> assert_serves_bob()
    |> assert_same_page_load()

    assert DB.read(Note) == []

    session
  end

  defp await_dropped_waiting_action_or_note(session, attempts_left \\ 100) do
    dropped? = script_result(session, "return globalThis.__droppedWaitingActions > 0;")

    cond do
      dropped? or DB.read(Note) != [] ->
        session

      attempts_left > 0 ->
        Process.sleep(50)
        await_dropped_waiting_action_or_note(session, attempts_left - 1)

      true ->
        flunk("the tab neither dropped the action nor wrote its note")
    end
  end

  # The pushed action ran once, as the given user: it read them as the session user, and the note it
  # wrote as them, which the server takes only from its author, landed.
  defp assert_pushed_action_ran_as(session, user) do
    assert_text(session, css("#recorded_user"), user.email)

    assert [%Note{author_id: author_id, body: "pushed_note"}] = await_server_notes()
    assert author_id == user.id

    session
  end

  # The server takes the note only from its author, so it lands only if the tab and the server
  # both take the session user to be the given one.
  defp assert_wrote_as(session, user) do
    click(session, button("Write note"))

    assert [%Note{author_id: author_id}] = await_server_notes()
    assert author_id == user.id

    session
  end

  feature "follows a login in the tab that logs in", %{session: session, bob: bob} do
    session
    |> visit(IdentityChangePage)
    |> assert_serves_nobody()
    |> mark_this_page_load()
    |> click(button("Log in as Bob"))
    |> assert_text(css("#result"), "logged_in_as_bob")
    |> assert_serves_bob()
    |> assert_wrote_as(bob)
    |> assert_same_page_load()
  end

  feature "follows a change of user in the tab that makes it", %{session: session, bob: bob} do
    session
    |> log_in_as_ann()
    |> click(button("Log in as Bob"))
    |> assert_text(css("#result"), "logged_in_as_bob")
    |> assert_serves_bob()
    |> assert_wrote_as(bob)
    |> assert_same_page_load()
  end

  feature "follows a change of user made in another tab", %{session: session, bob: bob} do
    first = log_in_as_ann(session)
    first_handle = tab_handle(first)

    first
    |> open_tab(IdentityChangePage)
    |> click(button("Log in as Bob"))
    |> assert_text(css("#result"), "logged_in_as_bob")
    |> assert_serves_bob()
    |> focus_tab(first_handle)
    |> assert_serves_bob()
    |> assert_wrote_as(bob)
    |> assert_same_page_load()
  end

  feature "follows a logout in the tab that logs out", %{session: session} do
    session
    |> log_in_as_ann()
    |> click(button("Log out"))
    |> assert_text(css("#result"), "logged_out")
    |> assert_serves_nobody()
    |> assert_same_page_load()
  end

  feature "follows a logout made in another tab", %{session: session} do
    first = log_in_as_ann(session)
    first_handle = tab_handle(first)

    first
    |> open_tab(IdentityChangePage)
    |> click(button("Log out"))
    |> assert_text(css("#result"), "logged_out")
    |> assert_serves_nobody()
    |> focus_tab(first_handle)
    |> assert_serves_nobody()
    |> assert_same_page_load()
  end

  # The page Back goes to comes from its snapshot, which carries no mount data, so the reloaded
  # document has to tell the data layer who it was rendered for before that page mounts. The
  # destination's bundle is held back from the navigation on, so the reload fetches it afresh
  # rather than finding it in the browser's cache, and the destination's own script presses Back
  # before it arrives (see IdentityChangeDestinationPage).
  feature "keeps the user and their rows on a Back before the reloaded page mounts", %{
    session: session
  } do
    session
    |> log_in_as_ann()
    |> await_local_fill()
    |> await_durable_writes()
    |> click(button("Put marker"))
    |> assert_text(css("#result"), "marked")
    |> set_cookie(SlowPageBundle.cookie(), "4000")
    |> click(link("Destination link"))
    |> assert_has(css("#destination_title"))
    |> execute_script(
      ~s/sessionStorage.setItem("hologram_back_before_mount", JSON.stringify(arguments[0]));/,
      [["ann@example.com", "ann_memo"]]
    )
    |> mark_document()
    |> reload()
    |> wait_for_unmarked_document()
    |> await_script("return globalThis.__mountedBeforeBack !== undefined;")
    |> assert_script_result("return globalThis.__mountedBeforeBack;", false)
    |> assert_page(IdentityChangePage)
    |> assert_text(css("#result"), "marked")
    |> mark_this_page_load()
    |> assert_text(css("#session_user"), "ann@example.com")
    |> assert_text(css("#memos"), ~r/\Aann_memo\z/)
    |> await_local_fill()
    |> assert_script_result("return globalThis.__otherRows;", [])
    |> assert_same_page_load()
  end

  # Bob's two tabs open together over the store Ann's tab filled, with their reads of it held, so
  # the one that leads refuses Ann's rows while the other has taken up the rows its page carried.
  # Both tabs are Bob's, so neither may show anything but Bob and his rows, at any point.
  #
  # Passes before #1655 too: the drop it watches for is too brief to render here, so the unit tests
  # in durability_test.mjs and tabs_test.mjs are what fail without the fix. This one guards the
  # whole path.
  @sessions 2
  feature "keeps the rows a tab carried when another tab of its user refuses the store", %{
    sessions: [session, bob_session]
  } do
    bob_cookie =
      bob_session
      |> visit(IdentityChangePage)
      |> click(button("Log in as Bob"))
      |> assert_text(css("#result"), "logged_in_as_bob")
      |> session_cookie()

    ann =
      session
      |> log_in_as_ann()
      |> await_local_fill()
      |> await_durable_writes()

    first = tab_handle(ann)

    leading =
      ann
      |> set_cookie("phoenix_session", bob_cookie)
      |> block_store()
      |> open_tab_unmounted(IdentityChangePage)
      |> watch_for_other_rows("bob@example.com", "bob_memo")

    second = tab_handle(leading)

    # The first of Bob's tabs leads his group, and its read of the store is held before the second
    # one opens, so the second follows.
    leading
    |> focus_tab(first)
    |> await_store_read_waiting()
    |> await_leader_locks(:held, 2)

    following =
      leading
      |> open_tab_unmounted(IdentityChangePage)
      |> watch_for_other_rows("bob@example.com", "bob_memo")

    third = tab_handle(following)

    following
    |> focus_tab(first)
    |> await_leader_locks(:pending, 1)
    |> unblock_store()

    for tab <- [second, third] do
      following
      |> focus_tab(tab)
      |> await_page_mount(IdentityChangePage)
      |> await_local_fill()
      |> assert_text(css("#session_user"), "bob@example.com")
      |> assert_text(css("#memos"), ~r/\Abob_memo\z/)
      |> assert_script_result("return globalThis.__otherRows;", [])
    end
  end

  # The anonymous tab's stream is cut and held from coming back until another tab has logged in,
  # so the tab hears of the login from nothing but its reconnect. It must take up Ann as it comes
  # back, rather than go on as a visitor with a stream that now serves Ann.
  feature "follows a change of user a tab's stream missed while it was cut", %{
    session: session
  } do
    anonymous =
      session
      |> visit(IdentityChangePage)
      |> await_local_fill()
      |> assert_text(css("#session_user"), "anonymous")
      |> mark_this_page_load()

    first = tab_handle(anonymous)

    anonymous
    |> set_cookie(SSE.attach_delay_cookie(), "8000")
    |> current_instance_id()
    |> simulate_sse_disconnect()

    logging_in =
      anonymous
      |> open_tab_unmounted(IdentityChangePage)
      |> await_page_mount(IdentityChangePage)

    second = tab_handle(logging_in)

    logging_in
    |> focus_tab(first)
    |> assert_script_result(@stream_connected_script, false)
    |> focus_tab(second)
    |> click(button("Log in as Ann"))
    |> assert_text(css("#result"), "logged_in_as_ann")
    |> focus_tab(first)
    |> assert_text(css("#session_user"), "ann@example.com")
    |> assert_text(css("#memos"), ~r/\Aann_memo\z/)
    |> await_local_fill()
    |> assert_same_page_load()
  end

  # Ann's tab's stream is cut, and its reconnect is held after its request has carried Ann's
  # cookie but before it listens for changes of user, until another tab has logged in as Bob. So
  # the stream comes back serving Ann, having missed the server's word of the login, and the tab
  # sends nothing that a reply naming Bob could answer. It must learn of the login from the tab
  # that made it. The second tab opens only once Ann's stream is held, since a reconnect that came
  # after the login would carry Bob's cookie. The hold stays on for the whole test, so the
  # logging-in tab's own stream can't hear of the login before the login's reply does.
  feature "follows a login in another tab that its reconnecting stream missed", %{
    session: session,
    bob: bob
  } do
    ann = log_in_as_ann(session)
    first = tab_handle(ann)

    logging_in =
      ann
      |> hold_stream()
      |> open_tab_unmounted(IdentityChangePage)
      |> await_page_mount(IdentityChangePage)

    second = tab_handle(logging_in)

    logging_in
    |> focus_tab(first)
    |> assert_script_result(@stream_connected_script, false)
    |> focus_tab(second)
    |> click(button("Log in as Bob"))
    |> assert_text(css("#result"), "logged_in_as_bob")
    |> focus_tab(first)
    |> assert_serves_bob()
    |> assert_same_page_load()
    |> assert_wrote_as(bob)
  end

  # In the tests below, except where one says otherwise, the tab's stream is held, so the reply is
  # the first the tab hears of the change. The action it pushes must run as the user it names.
  feature "runs an action a reply pushes as the user the command changes to", %{
    session: session,
    bob: bob
  } do
    session
    |> log_in_as_ann()
    |> await_local_fill()
    |> hold_stream()
    |> assert_script_result(@stream_connected_script, false)
    |> click(button("Become Bob and push"))
    |> assert_pushed_action_ran_as(bob)
    |> assert_serves_bob()
    |> assert_same_page_load()
  end

  feature "runs an action a reply pushes as the user the command logs in", %{
    session: session,
    bob: bob
  } do
    session
    |> visit(IdentityChangePage)
    |> assert_serves_nobody()
    |> await_local_fill()
    |> mark_this_page_load()
    |> hold_stream()
    |> assert_script_result(@stream_connected_script, false)
    |> click(button("Become Bob and push"))
    |> assert_pushed_action_ran_as(bob)
    |> assert_serves_bob()
    |> assert_same_page_load()
  end

  feature "runs an action a reply pushes as nobody once the command logs out", %{
    session: session
  } do
    session
    |> log_in_as_ann()
    |> await_local_fill()
    |> hold_stream()
    |> assert_script_result(@stream_connected_script, false)
    |> click(button("Become nobody and push"))
    |> assert_text(css("#recorded_user"), "anonymous")
    |> assert_serves_nobody()
    |> assert_same_page_load()

    assert DB.read(Note) == []
  end

  # The login is made in another browser that holds the tab's cookie, since another tab of this one
  # would tell the tab of it. The cookie it leaves is then put in the tab's browser, so the tab
  # learns of the login from the reply to a command that doesn't change the user itself.
  @sessions 2
  feature "runs an action a reply pushes as the user of a login the tab missed", %{
    sessions: [session, other_session],
    bob: bob
  } do
    ann =
      session
      |> log_in_as_ann()
      |> await_local_fill()
      |> hold_stream()

    bob_cookie =
      other_session
      |> visit_as_sibling(ann, IdentityChangePage)
      |> assert_text(css("#session_user"), "ann@example.com")
      |> click(button("Log in as Bob"))
      |> assert_text(css("#result"), "logged_in_as_bob")
      |> session_cookie()

    ann
    |> assert_text(css("#session_user"), "ann@example.com")
    |> assert_script_result(@stream_connected_script, false)
    |> set_cookie("phoenix_session", bob_cookie)
    |> click(button("Only push"))
    |> assert_pushed_action_ran_as(bob)
    |> assert_serves_bob()
    |> assert_same_page_load()
  end

  # The command is sent and answered as Ann, and the tab has moved to Bob by the time its reply
  # lands, so nothing the reply pushes may run. The stream isn't held here.
  feature "drops an action a reply made for the previous user pushes", %{session: session} do
    ann =
      session
      |> log_in_as_ann()
      |> await_local_fill()
      |> record_dropped_actions()
      |> click(button("Push once let go"))

    first = tab_handle(ann)
    command = await_held_command()

    ann
    |> open_tab(IdentityChangePage)
    |> click(button("Log in as Bob"))
    |> assert_text(css("#result"), "logged_in_as_bob")
    |> focus_tab(first)
    |> assert_serves_bob()
    |> assert_text(css("#recorded_user"), "none")

    send(command, :go)

    # The reply has landed once the tab has either run the action or dropped it.
    session
    |> await_script("""
    return globalThis.__droppedActions > 0 ||
      document.querySelector("#recorded_user").textContent.trim() !== "none";
    """)
    |> assert_text(css("#recorded_user"), "none")
    |> assert_script_result("return globalThis.__droppedActions;", 1)
    |> assert_serves_bob()
    |> assert_same_page_load()

    assert DB.read(Note) == []
  end

  # The stream isn't held here. Can pass without the fix: the stream can tell the tab of the login
  # before the reply lands.
  feature "runs an action a reply pushes as the new user with its stream up", %{
    session: session,
    bob: bob
  } do
    session
    |> log_in_as_ann()
    |> await_local_fill()
    |> click(button("Become Bob and push"))
    |> assert_pushed_action_ran_as(bob)
    |> assert_serves_bob()
    |> assert_same_page_load()
  end

  # The page can't render once nobody is signed in, and the tab moves to nobody before the action
  # that leaves the page runs, so the renders around the action raise.
  #
  # Passes before #1888 too, where the action ran before the tab moved. It guards that a render that
  # raises doesn't keep the action from leaving the page.
  feature "leaves a page that needs a user with the action a logout's reply pushes", %{
    session: session
  } do
    session
    |> log_in_as_ann()
    |> visit(IdentityChangeUserPage)
    |> assert_text(css("#session_user"), "ann@example.com")
    |> await_local_fill()
    |> mark_this_page_load()
    |> keep_js_errors_from_the_driver()
    |> hold_stream()
    |> assert_script_result(@stream_connected_script, false)
    |> click(button("Log out"))
    |> assert_page(IdentityChangeDestinationPage)
    |> assert_has(css("#destination_title"))
    |> assert_same_page_load()
  end

  # The action's timer is held until the tab has moved to Bob, however long the login takes.
  feature "drops a delayed action dispatched for the previous user", %{session: session} do
    session
    |> log_in_as_ann()
    |> await_local_fill()
    |> record_dropped_waiting_actions()
    |> hold_delayed_action_timers()
    |> click(button("Delayed note"))
    |> click(button("Log in as Bob"))
    |> assert_serves_bob()
    |> execute_script("globalThis.__releaseDelayedActionTimers();")
    |> assert_dropped_waiting_action()
  end

  # The action waits behind the awaiting one of its component until the test lets that one go,
  # once the tab has moved to Bob. The tab drops it before then, and without the fix the release is
  # what lets it run as Bob.
  feature "drops an action queued behind an awaiting one for the previous user", %{
    session: session
  } do
    session
    |> log_in_as_ann()
    |> await_local_fill()
    |> record_dropped_waiting_actions()
    |> click(button("Hold"))
    |> await_script("return typeof globalThis.__releaseHold === 'function';")
    |> click(button("Write note"))
    |> click(button("Log in as Bob"))
    |> assert_serves_bob()
    |> execute_script("globalThis.__releaseHold();")
    |> assert_dropped_waiting_action()
  end

  # The save of Ann's note fails once the tab has left her group, which leaves the store working.
  # Bob's page is waited for only after that, since it needs a read of the store, which waits behind
  # the held save.
  #
  # The second tab's note goes out through the first tab, which leads. Without the fix the first tab
  # sends its own note under a new replica pair, and takes the second tab's for one already answered.
  feature "sends another tab's write after a save failed during a change of user", %{
    session: session,
    ann: ann
  } do
    first =
      session
      |> log_in_as_ann()
      |> await_local_fill()
      |> await_durable_writes()

    first_handle = tab_handle(first)
    ann_group = script_result(first, "return globalThis.Hologram.durability.group();")
    replica_id = script_result(first, "return globalThis.Hologram.durability.replicaId();")

    first
    |> hold_next_store_write()
    |> click(button("Write note"))
    |> await_held_store_write()
    |> click(button("Log in as Bob"))
    |> await_script("""
    const group = globalThis.Hologram.durability.group();

    return group !== null && group !== #{Jason.encode!(ann_group)};
    """)
    |> fail_held_store_write()
    |> assert_serves_bob()
    |> click(button("Log in as Ann"))
    |> assert_serves_ann()

    assert [%Note{author_id: author_id}] = await_server_notes()
    assert author_id == ann.id

    first
    |> open_tab(IdentityChangePage)
    |> assert_serves_ann()
    |> click(button("Write note"))

    assert [%Note{} = note_1, %Note{} = note_2] = await_server_notes(2)
    assert note_1.author_id == ann.id
    assert note_2.author_id == ann.id

    first
    |> focus_tab(first_handle)
    |> assert_script_result("return globalThis.Hologram.durability.leader();", true)
    |> assert_script_result("return globalThis.Hologram.durability.replicaId();", replica_id)
    |> assert_same_page_load()
  end
end
