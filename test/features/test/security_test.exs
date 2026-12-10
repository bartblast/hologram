defmodule HologramFeatureTests.SecurityTest do
  use HologramFeatureTests.TestCase, async: true

  alias Hologram.Router.Helpers, as: RouterHelpers
  alias HologramFeatureTests.Security.FastPage
  alias HologramFeatureTests.Security.Page1
  alias HologramFeatureTests.Security.Page2
  alias HologramFeatureTests.Security.Page3
  alias HologramFeatureTests.Security.Page4
  alias HologramFeatureTests.Security.Page5
  alias HologramFeatureTests.Security.SlowPage

  @connected_script "return globalThis.Hologram?.['sseConnected?'] === true && globalThis.Hologram?.['wsConnected?'] === true;"

  @identity_tag_script "return globalThis.Hologram.identityTag;"

  @mounted_page_script "return globalThis.Hologram?.mountedPage ?? null;"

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

  defp identity_tag(session, tab) do
    session
    |> focus_tab(tab)
    |> script_result(@identity_tag_script)
  end

  # Opens the pages from one script on a page that starts no session, so their requests go out
  # together with no session cookie, and answers each page's tab once its stream is connected.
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
