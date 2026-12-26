defmodule HologramFeatureTests.CallGraph.ProtocolErrorsTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.CallGraph.ProtocolErrorsPage

  # The browser's message must be the server's, which lists the protocol's implementations.
  defp assert_server_message(session, button_text, fun) do
    message =
      Protocol.UndefinedError
      |> assert_raise(fun)
      |> Exception.message()

    assert message =~ "This protocol is implemented for: "

    session
    |> visit(ProtocolErrorsPage)
    |> assert_client_error(Protocol.UndefinedError, message, fn ->
      click(session, button(button_text))
    end)
  end

  feature "protocol of the standard library", %{session: session} do
    assert_server_message(session, "Enum", &ProtocolErrorsPage.map_unsupported/0)
  end

  feature "protocol of the app", %{session: session} do
    assert_server_message(session, "App protocol", &ProtocolErrorsPage.format_unsupported/0)
  end
end
