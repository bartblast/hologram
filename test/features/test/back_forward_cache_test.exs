defmodule HologramFeatureTests.BackForwardCacheTest do
  use HologramFeatureTests.TestCase, async: true

  alias Hologram.Realtime
  alias HologramFeatureTests.Navigation.Page1, as: NavigationPage
  alias HologramFeatureTests.Realtime.Page39, as: RealtimePage
  alias HologramFeatureTests.SessionRestore.AccountPage
  alias HologramFeatureTests.SessionRestore.LoginPage

  # These tests cover a page the browser brings back from its back/forward cache, as the same
  # document. The tests where Back loads a new document, which restores the page's snapshot, turn
  # the cache off with capabilities_without_back_forward_cache/0.
  #
  # Each test tries again when Back loaded a new document, because Chrome doesn't promise to keep a
  # page: now and then it drops a Hologram page from the cache, and gives as the reason that a
  # script ran in it. Trying again can't hide a bug in how a page comes back, since what the page
  # shows is checked only after the browser did bring it back, and a failed check isn't tried again.
  #
  # The pages are left for /external, since another Hologram page opened in the same tab always
  # keeps the first one out of the cache.

  # No other test file broadcasts on this channel, since the files run at the same time.
  @channel {:room, 45}
  @max_attempts 10

  @not_restored_reasons_script """
  const entry = performance.getEntriesByType("navigation")[0];
  return JSON.stringify(entry.notRestoredReasons ?? null);
  """

  # The flag is kept in session storage, since a page that reloads itself once it's back loses
  # everything its document held.
  @brought_back_script """
  return sessionStorage.getItem("broughtBack") === "true";
  """

  # Without the flag, a document that still has its mark is the old one just before its pageshow
  # event, so how the browser returned isn't known yet.
  @returned_script """
  return sessionStorage.getItem("broughtBack") === "true" ||
    globalThis.__hologramMarkedDocument !== true;
  """

  @watch_return_script """
  sessionStorage.removeItem("broughtBack");
  addEventListener("pageshow", (event) => {
    if (event.persisted) sessionStorage.setItem("broughtBack", "true");
  });
  """

  defp brought_back?(session) do
    session
    |> await_script(@returned_script)
    |> script_result(@brought_back_script)
  end

  # Leaves the page for a page outside the app, watching how the browser returns to it.
  defp leave(session) do
    session
    |> mark_document()
    |> execute_script(@watch_return_script)
    |> visit("/external")
    |> assert_text("External Page")
  end

  # Runs the function, which opens a page, leaves it with leave/1 and goes back to it, until the
  # browser brought the page back from its cache. Returns what the function returned that time.
  defp until_brought_back(session, fun, attempts_left \\ @max_attempts) do
    result = fun.()

    cond do
      brought_back?(session) ->
        result

      attempts_left > 1 ->
        until_brought_back(session, fun, attempts_left - 1)

      true ->
        raise Wallaby.ExpectationNotMetError,
              "The browser never brought the page back from its back/forward cache in " <>
                "#{@max_attempts} attempts, last notRestoredReasons: " <>
                script_result(session, @not_restored_reasons_script)
    end
  end

  feature "a page keeps its state and still works", %{session: session} do
    until_brought_back(session, fn ->
      session
      |> visit(NavigationPage)
      |> click(button("Put page 1 result A"))
      |> assert_text("Page 1 result A")
      |> leave()
      |> go_back()
      |> assert_page(NavigationPage)
    end)

    session
    |> assert_script_result("return globalThis.__hologramMarkedDocument === true;", true)
    |> assert_text("Page 1 result A")
    |> click(button("Put page 1 result B"))
    |> assert_text("Page 1 result B")
  end

  feature "a page's stream closes on leaving and reopens on the return", %{session: session} do
    instance_id =
      until_brought_back(session, fn ->
        visit(session, RealtimePage)

        instance_id = current_instance_id(session)
        wait_for_connection(instance_id)

        leave(session)

        # Shows that the stream reopened on the way back, not that it stayed open all along.
        wait_for_no_connection(instance_id, 5_000)

        session
        |> go_back()
        |> assert_page(RealtimePage)

        instance_id
      end)

    wait_for_connection(instance_id)
    assert current_instance_id(session) == instance_id

    wait_for_own_subscription(session, @channel)
    Realtime.broadcast_action(@channel, :show, message: "delivered after the return")

    assert_text(session, css("#received"), "delivered after the return")
  end

  @sessions 2
  feature "a page reloads itself when another user logged in meanwhile", %{
    sessions: [session, other_session]
  } do
    other_session
    |> visit(LoginPage)
    |> click(button("Log in as Alice"))
    |> assert_text(css("#result"), "logged in as alice")

    until_brought_back(session, fn ->
      # An earlier attempt leaves the session logged in, and the page has to start logged out. The
      # cookie can only be deleted while the browser is on the domain.
      session
      |> visit("/external")
      |> delete_session_cookie()
      |> visit(AccountPage)
      |> assert_text(css("#user"), "anonymous")
      |> click(button("Put marker"))
      |> assert_text(css("#marker"), "set")
      |> leave()
      |> share_session_cookie(other_session)
      |> go_back()
      |> assert_page(AccountPage)
    end)

    session
    |> assert_text(css("#user"), "alice")
    |> assert_text(css("#marker"), "none")
  end
end
