defmodule HologramFeatureTests.ServerOnlyImplTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.CallGraph.ServerOnlyImplPage

  feature "an implementation that calls a server-only function raises in the browser, naming the two",
          %{session: session} do
    expected_msg =
      "String.Chars.HologramFeatureTests.ServerOnlyReport.to_string/1 calls Hologram.DB.sql/1, which runs only on the server, so the browser can't run it. Call it from a command or a job instead, and send the client what it needs through an action."

    assert_client_error session, UndefinedFunctionError, expected_msg, fn ->
      session
      |> visit(ServerOnlyImplPage)
      |> click(button("Print in browser"))
    end
  end

  feature "an implementation that calls a server-only function runs on the server", %{
    session: session
  } do
    session
    |> visit(ServerOnlyImplPage)
    |> click(button("Print on server"))
    |> assert_text(css("#result"), "server(1)")
  end
end
