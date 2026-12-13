defmodule HologramFeatureTests.SealedWritesTest do
  # async: false - each test truncates the shared table.
  use HologramFeatureTests.TestCase, async: false

  alias HologramFeatureTests.EmptyPage
  alias HologramFeatureTests.Entities.Todo
  alias HologramFeatureTests.SealedWritesPage

  setup do
    truncate_entity_tables([Todo])
  end

  # The sync stream renders the page again on its frames, and each render raises once more, so the
  # test doesn't touch the browser after the first error: assert_client_error/4 would read the page
  # after it and meet the next one.
  feature "a write goes out when the render of its action's result raises", %{session: session} do
    assert_js_error session, "render broken", fn ->
      session
      |> visit(SealedWritesPage)
      |> click(button("Add and break the render"))
    end

    assert [%Todo{title: "broken"}] = await_server_todos(1)
  end

  # The action's await takes 3 seconds and the test waits up to 5 more for the row, so the result
  # settles on the page navigated to.
  feature "a write goes out when its action resolves after the page was left", %{
    session: session
  } do
    session
    |> visit(SealedWritesPage)
    |> click(button("Add and await"))
    |> click(link("Empty page link"))
    |> assert_page(EmptyPage)

    assert [%Todo{title: "awaited"}] = await_server_todos(1)
  end
end
