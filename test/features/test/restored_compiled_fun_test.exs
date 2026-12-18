defmodule HologramFeatureTests.RestoredCompiledFunTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.EmptyPage
  alias HologramFeatureTests.RestoredCompiledFunPage

  # Live reload counts as on in the test env, and where it's on, Back checks a snapshot against the
  # server's code on its own. Turned off in the document, so that it checks it as in production.
  # Lasts until the next full page load.
  defp disable_live_reload(session) do
    execute_script(session, "globalThis.Hologram.config.liveReload = false;")
  end

  # The reload leaves a document that holds only the empty page's code, so Back restores the
  # snapshot before the page's own code, and with it the fun's, is loaded.
  feature "a fun of a compiled Erlang module works after it's restored by a back navigation", %{
    session: session
  } do
    session
    |> visit(RestoredCompiledFunPage)
    |> click(button("Put multiplier"))
    |> assert_text(css("#result"), ":multiplier_put")
    |> click(link("Empty page link"))
    |> assert_page(EmptyPage)
    |> mark_document()
    |> reload()
    |> wait_for_unmarked_document()
    |> assert_page(EmptyPage)
    |> disable_live_reload()
    |> go_back()
    |> assert_page(RestoredCompiledFunPage)
    |> assert_text(css("#result"), ":multiplier_put")
    |> click(button("Call multiplier"))
    |> assert_text(css("#result"), "21")
  end

  # Back from a page outside the app loads a new document, which restores the snapshot when it
  # starts. The session runs Chrome with the back/forward cache turned off, and the mark makes the
  # test fail if the browser still brings the page back from that cache.
  @sessions [[capabilities: capabilities_without_back_forward_cache()]]
  feature "a fun of a compiled Erlang module works after it's restored by a new document", %{
    session: session
  } do
    session
    |> visit(RestoredCompiledFunPage)
    |> click(button("Put multiplier"))
    |> assert_text(css("#result"), ":multiplier_put")
    |> mark_document()
    |> click(link("External link"))
    |> assert_text("External Page")
    |> go_back()
    |> assert_page(RestoredCompiledFunPage)
    |> wait_for_unmarked_document()
    |> assert_text(css("#result"), ":multiplier_put")
    |> click(button("Call multiplier"))
    |> assert_text(css("#result"), "21")
  end
end
