defmodule HologramFeatureTests.ErrorCodeTest do
  use HologramFeatureTests.TestCase, async: true

  alias Hologram.Router.Helpers, as: RouterHelpers
  alias HologramFeatureTests.ErrorCodeFixture
  alias HologramFeatureTests.ErrorCodePage

  @overlay css("#hologram-uncaught-error-overlay")

  @page_file "app/pages/error_code_page.ex"

  @result css("#result")

  # How the browser asked for the error bundle, one entry per request.
  @requests_script """
  return performance
    .getEntriesByType("resource")
    .filter((entry) => entry.name.includes("/hologram/runtime-errors-"))
    .map((entry) => entry.initiatorType);
  """

  # The browser prints the message of an uncaught error to the console and passes the same one to
  # the listeners of the window's error event, so it's read there.
  defp assert_uncaught(session, button_text, module, message) do
    execute_script(session, """
    window.addEventListener("error", (event) => {
      window.__reported__ = event.message;
    });
    """)

    assert_client_error session, module, message, fn ->
      click(session, button(button_text))
    end

    banner = "** (#{inspect(module)}) #{message}"
    reported = script_result(session, "return window.__reported__;")

    assert reported =~ banner <> "\n"
    assert reported =~ @page_file

    session
    |> assert_text(@overlay, banner)
    |> assert_text(@overlay, @page_file)
  end

  defp bad_argument_msg, do: build_argument_error_msg(1, "not a bitstring")

  # Keeps the runtime's warnings about the error bundle in window.__warnings__.
  defp record_warnings(session) do
    execute_script(session, """
    const original = console.warn;
    window.__warnings__ = [];

    console.warn = (...args) => {
      if (String(args[0]).includes("the code for error messages")) {
        window.__warnings__.push(args[0]);
      } else {
        original(...args);
      }
    };
    """)
  end

  describe "without an error" do
    test "no tag of the document names the error bundle" do
      html = fetch_html(RouterHelpers.page_path(ErrorCodePage))

      # The asset manifest names it, for the runtime to find it.
      assert html =~ ~r"hologram/runtime-errors-\w+\.js"
      refute html =~ ~r"<(link|script)[^>]*runtime-errors"
    end

    feature "the first render doesn't wait for the error bundle", %{session: session} do
      session
      |> hold_error_script_on_load()
      |> visit(ErrorCodePage)
      |> click(button("No error"))
      |> assert_text(@result, ":no_error")
      |> await_script_result("return globalThis.__heldErrorScript ?? null;", %{
        "async" => true,
        "fetchPriority" => "low",
        "mountedPage" => inspect(ErrorCodePage)
      })
      |> assert_script_result(@requests_script, [])
    end

    feature "the error bundle is fetched, but its functions aren't defined", %{session: session} do
      session
      |> visit(ErrorCodePage)
      |> await_script("return typeof globalThis.Hologram.pendingErrorCode === 'function';")
      |> click(button("No error"))
      |> assert_text(@result, ":no_error")
      |> assert_script_result("return typeof globalThis.Hologram.pendingErrorCode;", "function")
      |> assert_script_result(@requests_script, ["script"])
    end
  end

  feature "an error after the error bundle arrived sends no other request", %{session: session} do
    session
    |> visit(ErrorCodePage)
    |> await_script("return typeof globalThis.Hologram.pendingErrorCode === 'function';")
    |> assert_uncaught("Bad argument", ArgumentError, bad_argument_msg())
    |> assert_script_result(@requests_script, ["script"])
  end

  describe "before the error bundle arrived" do
    setup %{session: session} do
      session
      |> hold_error_script_on_load()
      |> visit(ErrorCodePage)
      |> assert_script_result(@requests_script, [])

      :ok
    end

    feature "an uncaught error has its full message", %{session: session} do
      session
      |> assert_uncaught("Bad argument", ArgumentError, bad_argument_msg())
      |> assert_script_result(@requests_script, ["xmlhttprequest"])
    end

    feature "a rescued error has its full message", %{session: session} do
      session
      |> click(button("Rescued bad argument"))
      |> assert_text(@result, inspect({:rescued, bad_argument_msg()}))
      |> assert_script_result(@requests_script, ["xmlhttprequest"])
    end
  end

  describe "with the error bundle's file gone" do
    setup %{session: session} do
      session
      |> hide_error_bundle()
      |> visit(ErrorCodePage)
      |> record_warnings()

      :ok
    end

    feature "an uncaught error says what went wrong", %{session: session} do
      assert_uncaught(session, "Bad argument", ArgumentError, "argument error")
    end

    feature "an uncaught error has the message its own module builds", %{session: session} do
      assert_uncaught(session, "Own message", ErrorCodeFixture, "own message with code 7")
    end

    feature "errors are rescued, with one warning for all of them", %{session: session} do
      session
      |> click(button("Rescued bad argument"))
      |> assert_text(@result, ~s({:rescued, "argument error"}))
      |> click(button("Rescued own message"))
      |> assert_text(@result, ~s({:rescued, "own message with code 7"}))
      |> assert_script_result("return window.__warnings__.length;", 1)
    end
  end
end
