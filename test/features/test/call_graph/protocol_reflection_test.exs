defmodule HologramFeatureTests.ProtocolReflectionTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.CallGraph.ProtocolReflectionPage

  feature "__changeset__/0 on a module a struct holds, in the struct's protocol implementation",
          %{session: session} do
    session
    |> visit(ProtocolReflectionPage)
    |> click(button("Print struct"))
    |> assert_text(css("#result"), inspect("changeset(name)"))
  end

  feature "__schema__/1 on a module an exception holds, in the exception's message/1",
          %{session: session} do
    session
    |> visit(ProtocolReflectionPage)
    |> click(button("Read message"))
    |> assert_text(css("#result"), inspect("fields(name)"))
  end

  feature "__schema__/2 on a struct's own module, in a function its protocol implementation passes it to",
          %{session: session} do
    session
    |> visit(ProtocolReflectionPage)
    |> click(button("Print own struct"))
    |> assert_text(css("#result"), inspect("type(string)"))
  end
end
