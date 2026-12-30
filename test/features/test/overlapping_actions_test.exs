defmodule HologramFeatureTests.OverlappingActionsTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.OverlappingActionsPage

  # Both clicks run in one script, so no microtask runs between them, and no action can wait for a
  # promise and go on before the second click.
  defp click_both(session, first_action, second_action) do
    execute_script(session, """
    document.getElementById("first_#{first_action}").click();
    document.getElementById("second_#{second_action}").click();
    """)
  end

  defp server_titles(expected_count) do
    expected_count
    |> await_server_todos()
    |> Enum.map(& &1.title)
  end

  feature "an action that awaits a task keeps its writes from before and after it", %{
    session: session
  } do
    session
    |> visit(OverlappingActionsPage)
    |> click_both("map_then_await", "write_once")
    |> assert_has(css("#todos li", count: 4))
    |> assert_text(css("#todos"), "first-3 0")

    assert server_titles(4) == ["first-1", "first-2", "first-3", "second-1"]
  end

  feature "a write goes with its own action, not one clicked beside it", %{session: session} do
    session = visit(session, OverlappingActionsPage)

    assert_client_error(session, RuntimeError, "second gave up after 3 writes", fn ->
      click_both(session, "map_writes", "map_writes_then_raise")
    end)

    assert_has(session, css("#todos li", count: 3))

    assert server_titles(3) == ["first-1", "first-2", "first-3"]
  end
end
