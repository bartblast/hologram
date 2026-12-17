defmodule HologramFeatureTests.OsTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.OsPage

  feature "System.get_env/1 returns nil for a missing env var", %{session: session} do
    session
    |> visit(OsPage)
    |> click(button("Get missing env var"))
    |> assert_text(css("#result"), "nil")
  end

  feature "System.get_env/1 returns the value System.put_env/2 set", %{session: session} do
    session
    |> visit(OsPage)
    |> click(button("Put and get env var"))
    |> assert_text(css("#result"), ~s("łb"))
  end

  feature "System.get_env/1 returns nil after System.delete_env/1", %{session: session} do
    session
    |> visit(OsPage)
    |> click(button("Delete env var"))
    |> assert_text(css("#result"), "nil")
  end

  feature "System.pid/0 returns 0", %{session: session} do
    session
    |> visit(OsPage)
    |> click(button("Get pid"))
    |> assert_text(css("#result"), ~s("0"))
  end
end
