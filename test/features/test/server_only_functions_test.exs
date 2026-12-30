defmodule HologramFeatureTests.ServerOnlyFunctionsTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.ServerOnlyFunctionsPage

  @error_msg "HologramFeatureTests.ServerOnlyFunctionsPage.action/3 calls :gen_tcp.connect/3, which runs only on the server, so the browser can't run it. Call it from a command or a job instead, and send the client what it needs through an action."

  feature "an action that calls a server-only function raises, naming the two", %{
    session: session
  } do
    assert_client_error session, UndefinedFunctionError, @error_msg, fn ->
      session
      |> visit(ServerOnlyFunctionsPage)
      |> click(button("Connect in browser"))
    end
  end

  feature "the page keeps working after an action rescues the error", %{session: session} do
    session
    |> visit(ServerOnlyFunctionsPage)
    |> click(button("Rescue connect error"))
    |> assert_text(css("#result"), ~s({:rescued, "#{@error_msg}"}))
    |> click(button("Connect on server"))
    |> assert_text(css("#result"), ~s({:received, "hello"}))
  end

  feature "a command that calls server-only functions runs on the server", %{session: session} do
    session
    |> visit(ServerOnlyFunctionsPage)
    |> click(button("Connect on server"))
    |> assert_text(css("#result"), ~s({:received, "hello"}))
  end
end
