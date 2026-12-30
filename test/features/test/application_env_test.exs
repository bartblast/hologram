defmodule HologramFeatureTests.ApplicationEnvTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.ApplicationEnvPage

  defp visit_and_put_env(session) do
    session
    |> visit(ApplicationEnvPage)
    |> click(button("Put env"))
    |> assert_text(css("#result"), ":env_put")
  end

  feature "Application.get_env/2 returns the values Application.put_env/3 set in an earlier action",
          %{session: session} do
    session
    |> visit_and_put_env()
    |> click(button("Get env"))
    |> assert_text(css("#result"), inspect({"a", %{b: 2}}))
  end

  feature "Application.get_all_env/1 lists the values Application.put_env/3 set in an earlier action",
          %{session: session} do
    session
    |> visit_and_put_env()
    |> click(button("Get all env"))
    |> assert_text(css("#result"), inspect(fixture_1: "a", fixture_2: %{b: 2}))
  end

  feature "Application.delete_env/2 deletes only the given key", %{session: session} do
    session
    |> visit_and_put_env()
    |> click(button("Delete env"))
    |> assert_text(css("#result"), ":env_deleted")
    |> click(button("Get env"))
    |> assert_text(css("#result"), inspect({nil, %{b: 2}}))
    |> click(button("Get all env"))
    |> assert_text(css("#result"), inspect(fixture_2: %{b: 2}))
  end
end
