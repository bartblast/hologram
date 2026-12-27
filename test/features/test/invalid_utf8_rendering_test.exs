defmodule HologramFeatureTests.InvalidUtf8RenderingTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.InvalidUtf8Rendering.Page1
  alias HologramFeatureTests.InvalidUtf8Rendering.Page2

  defp assert_rendered(session, value_text, split_text) do
    session
    |> assert_text(css("#value"), ~r/^#{value_text}$/u)
    |> assert_has(css("#value[title='#{value_text}']"))
    |> assert_text(css("#split"), ~r/^#{split_text}$/u)
  end

  # The first action changes neither the value nor the halves, so the client renders the same
  # binaries again.
  defp assert_rendered_after_actions(session) do
    session
    |> click(button("Render"))
    |> assert_text(css("#renders"), "1")
    |> assert_rendered("a\uFFFDb", "ażb")
    |> click(button("Change"))
    |> assert_rendered("acaf\uFFFDb", "a€b")
  end

  feature "after a page load", %{session: session} do
    session
    |> visit(Page2)
    |> assert_rendered("a\uFFFDb", "ażb")
    |> assert_rendered_after_actions()
  end

  feature "after a client-side navigation", %{session: session} do
    session
    |> visit(Page1)
    |> mark_document()
    |> click(link("Page 2 link"))
    |> assert_page(Page2)
    |> assert_script_result("return globalThis.__hologramMarkedDocument;", true)
    |> assert_rendered("a\uFFFDb", "ażb")
    |> assert_rendered_after_actions()
  end
end
