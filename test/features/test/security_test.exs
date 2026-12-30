defmodule HologramFeatureTests.SecurityTest do
  use HologramFeatureTests.TestCase, async: true

  alias Hologram.Router.Helpers, as: RouterHelpers
  alias HologramFeatureTests.Entities.Todo
  alias HologramFeatureTests.Security.FastPage
  alias HologramFeatureTests.Security.HeldPage
  alias HologramFeatureTests.Security.Page1
  alias HologramFeatureTests.Security.Page2
  alias HologramFeatureTests.Security.Page3
  alias HologramFeatureTests.Security.Page4
  alias HologramFeatureTests.Security.Page5
  alias HologramFeatureTests.Security.SlowPage
  alias HologramFeatureTests.WriteQueuePage

  @connected_script "return globalThis.Hologram?.['sseConnected?'] === true && globalThis.Hologram?.['wsConnected?'] === true;"

  # Has the tab take in no tag another tab posts over the identity channel, by having it read no
  # data from that channel's messages.
  @deaf_to_identity_broadcast_script """
  const data = Object.getOwnPropertyDescriptor(MessageEvent.prototype, "data").get;

  Object.defineProperty(MessageEvent.prototype, "data", {
    configurable: true,
    get() {
      const fromIdentityChannel =
        this.target instanceof BroadcastChannel && this.target.name === "hologram:identity";

      return fromIdentityChannel ? null : data.call(this);
    },
  });
  """

  @identity_tag_script "return globalThis.Hologram.identityTag;"

  @mounted_page_script "return globalThis.Hologram?.mountedPage ?? null;"

  # The page is mounted in an animation frame, which can come after its stream connected.
  @mounted_script "return (globalThis.Hologram?.mountedPage ?? null) !== null;"

  describe "CSRF protection" do
    feature "initial page request is successful", %{session: session} do
      session
      |> visit(Page1)
      |> click(button("Test Action 1"))
      |> assert_text(css("#result"), "101")
    end

    feature "subsequent page request is successful", %{session: session} do
      session
      |> visit(Page1)
      |> click(link("Navigate to Page 2"))
      |> assert_page(Page2)
      |> click(button("Test Action 2"))
      |> assert_text(css("#result"), "301")
    end

    feature "command request is successful when CSRF token is valid", %{session: session} do
      session
      |> visit(Page1)
      |> click(button("Test Command"))
      |> assert_text(css("#result"), "201")
    end

    # A tab with no seal of its user can't recover from a refusal, so it fails as before.
    feature "command request fails when CSRF token is invalid", %{session: session} do
      assert_js_error session,
                      "command failed: 403",
                      fn ->
                        session
                        |> visit(Page1)
                        |> execute_script("""
                        globalThis.Hologram.csrfToken = 'invalid-token-12345';
                        delete globalThis.Hologram.pageUserSeal;
                        """)
                        |> click(button("Test Command"))
                      end
    end

    feature "command request fails when CSRF token is not present", %{session: session} do
      assert_js_error session,
                      "command failed: 403",
                      fn ->
                        session
                        |> visit(Page1)
                        |> execute_script("""
                        delete globalThis.Hologram.csrfToken;
                        delete globalThis.Hologram.pageUserSeal;
                        """)
                        |> click(button("Test Command"))
                      end
    end

    # The seal names the user the session holds, so the server hands the tab its token and the
    # command is sent again.
    feature "command request recovers when CSRF token is invalid and the user seal is present",
            %{session: session} do
      session
      |> visit(Page1)
      |> execute_script("globalThis.Hologram.csrfToken = 'invalid-token-12345';")
      |> click(button("Test Command"))
      |> assert_text(css("#result"), "201")
    end
  end

  # Two tabs loading with no session cookie each start a session of their own, and the browser
  # keeps the cookie of the response that lands last. The tab whose session it dropped moves onto
  # the kept one when its command is refused, and the command runs.
  describe "two tabs loading at once" do
    # The slow page answers last, so its session is the kept one, and it's older than the fast
    # page's: the fast tab's refusal names an identity behind its own.
    feature "commands run in both tabs when the slow page is opened first", %{session: session} do
      tabs = open_tabs_at_once(session, [SlowPage, FastPage])

      assert_commands_run(session, tabs)
    end

    # The kept session is the newer one here.
    feature "commands run in both tabs when the fast page is opened first", %{session: session} do
      tabs = open_tabs_at_once(session, [FastPage, SlowPage])

      assert_commands_run(session, tabs)
    end

    # With the data layer on, the tab whose session was dropped can hear the kept tab post its tag
    # at boot, and move its stream to the kept session before any click. Here it doesn't hear it,
    # so its stream is still attached under the dropped session when its command is refused, and
    # the command runs only once the recovery has reattached the stream under the kept session.
    feature "commands run in both tabs when the stream of the tab whose session was dropped is still attached under it",
            %{session: session} do
      %{
        dropped_session_id: dropped_session_id,
        dropped_tab: fast_tab,
        kept_session_id: kept_session_id,
        kept_tab: held_tab
      } =
        open_tab_in_dropped_session(
          session,
          FastPage,
          &execute_script(&1, @deaf_to_identity_broadcast_script)
        )

      assert identity_tag(session, fast_tab) != identity_tag(session, held_tab)

      session
      |> focus_tab(fast_tab)
      |> assert_has_session_id(dropped_session_id)
      |> click(button("Test Command"))
      |> assert_text(css("#result"), "501")
      |> assert_has_session_id(kept_session_id)

      session
      |> focus_tab(held_tab)
      |> click(button("Test Command"))
      |> assert_text(css("#result"), "601")
    end

    # The tab whose session was dropped leads, since it's up before the held page answers. It holds
    # the token of the dropped session, which the server refuses its writes for.
    feature "a write reaches the server from the leading tab whose session was dropped", %{
      session: session
    } do
      %{dropped_tab: leading_tab} = open_tab_in_dropped_session(session, WriteQueuePage)

      focus_tab(session, leading_tab)

      assert leader?(session)

      session
      |> mark_this_page_load()
      |> click(button("Create alpha"))
      |> assert_text(css("#todos"), "alpha 0")
      |> await_pending_writes(0)
      |> assert_same_page_load()

      assert [%Todo{title: "alpha"}] = await_server_todos(1)
    end

    # The tab that writes is in the kept session, and the leading one sends the write for it.
    feature "a write reaches the server from the other tab when the leading tab's session was dropped",
            %{session: session} do
      %{dropped_tab: leading_tab, kept_tab: writing_tab} =
        open_tab_in_dropped_session(session, WriteQueuePage)

      session
      |> focus_tab(leading_tab)
      |> mark_this_page_load()
      |> focus_tab(writing_tab)
      |> visit(WriteQueuePage)

      refute leader?(session)

      session
      |> click(button("Create alpha"))
      |> assert_text(css("#todos"), "alpha 0")
      |> await_pending_writes(0)
      |> focus_tab(leading_tab)
      |> assert_same_page_load()

      assert leader?(session)
      assert [%Todo{title: "alpha"}] = await_server_todos(1)
    end
  end

  describe "session cookie lost" do
    # The tab that follows goes on with no store once its store write fails, and sends nothing until
    # a stream handshake brings it a pair of its own. That handshake goes out with no session here,
    # so the server starts one, and the write goes out under it.
    feature "a write reaches the server from a visitor's tab with no store that waits for a pair of its own",
            %{session: session} do
      session
      |> visit(WriteQueuePage)
      |> open_tab(WriteQueuePage)

      refute leader?(session)

      session
      |> mark_this_page_load()
      |> fail_store_writes()
      |> delete_session_cookie()
      |> click(button("Create alpha"))
      |> await_memory_mode()
      |> assert_text(css("#todos"), "alpha 0")
      |> await_pending_writes(0)
      |> assert_same_page_load()

      assert [%Todo{title: "alpha"}] = await_server_todos(1)
    end
  end

  describe "XSS protection" do
    feature "text nodes escaping", %{session: session} do
      session
      |> visit(Page3)
      # no escaping
      |> assert_script_result("return window.xss1", true)
      # HTML entities
      |> assert_script_result("return window.xss2", nil)
      # server-side escaping
      |> assert_script_result("return window.xss3", nil)
      |> click(button("Show script #4"))
      # client-side escaping
      |> assert_script_result("return window.xss4", nil)
    end

    feature "attributes escaping", %{session: session} do
      session
      |> visit(Page4)
      # server-side escaping
      |> assert_script_result("return window.xss1", nil)
      |> click(button("Show div #2"))
      # client-side escaping
      |> assert_script_result("return window.xss2", nil)
    end

    feature "form inputs controlled attributes are not escaped", %{session: session} do
      session
      |> visit(Page5)
      |> click(button("Set values"))
      |> assert_input_value("#text_input", "a < b")
      |> assert_input_value("#email_input", "c < d")
      |> assert_input_value("#textarea_input", "d < e")
      |> assert_input_value("#select_input", "b < c")
    end
  end

  defp assert_commands_run(session, %{FastPage => fast_tab, SlowPage => slow_tab}) do
    # The tags the pages were served with, so different ones show the pages loaded in two sessions.
    assert identity_tag(session, fast_tab) != identity_tag(session, slow_tab)

    session
    |> focus_tab(fast_tab)
    |> click(button("Test Command"))
    |> assert_text(css("#result"), "501")

    session
    |> focus_tab(slow_tab)
    |> click(button("Test Command"))
    |> assert_text(css("#result"), "401")
  end

  defp assert_has_session_id(session, session_id) do
    assert current_session_id(session) == session_id

    session
  end

  defp identity_tag(session, tab) do
    session
    |> focus_tab(tab)
    |> script_result(@identity_tag_script)
  end

  # Opens the page in a tab whose session the browser then drops for the one of the held page, opened
  # in another tab. The given function runs on the page's tab before the held page answers.
  defp open_tab_in_dropped_session(session, page_module, prepare \\ & &1) do
    Process.register(self(), HeldPage)

    session = visit(session, "/hologram/ping")

    # The held page's request goes out first and waits on the server, so the other page's request
    # goes out with no session cookie too, and the held page's cookie is the one the browser keeps.
    kept_tab = open_tab_behind(session, HeldPage)
    assert_receive {:held, held_request}, 5_000

    dropped_session_id =
      session
      |> open_tab(page_module)
      |> prepare.()
      |> current_session_id()

    dropped_tab = tab_handle(session)

    send(held_request, :release)

    session
    |> focus_tab(kept_tab)
    |> await_script(@connected_script)
    |> await_script(@mounted_script)

    kept_session_id = current_session_id(session)

    assert dropped_session_id
    assert kept_session_id != dropped_session_id

    %{
      dropped_session_id: dropped_session_id,
      dropped_tab: dropped_tab,
      kept_session_id: kept_session_id,
      kept_tab: kept_tab
    }
  end

  # Opens the pages from one script on a page that starts no session, so their requests go out
  # together with no session cookie, and answers each page's tab once it's mounted and its stream is
  # connected.
  defp open_tabs_at_once(session, page_modules) do
    session = visit(session, "/hologram/ping")
    ping_tab = tab_handle(session)

    paths = Enum.map(page_modules, &RouterHelpers.page_path/1)
    execute_script(session, "arguments[0].forEach((path) => window.open(path));", [paths])

    session
    |> await_tabs(length(page_modules) + 1)
    |> Kernel.--([ping_tab])
    |> Map.new(fn tab ->
      session
      |> focus_tab(tab)
      |> await_script(@connected_script)
      |> await_script(@mounted_script)

      {Module.safe_concat([script_result(session, @mounted_page_script)]), tab}
    end)
  end

  # The browser reports a window when it feels like it, so this waits for all of them.
  defp await_tabs(session, count, attempts_left \\ 100) do
    case window_handles(session) do
      tabs when length(tabs) == count ->
        tabs

      _tabs when attempts_left > 0 ->
        Process.sleep(50)
        await_tabs(session, count, attempts_left - 1)
    end
  end
end
