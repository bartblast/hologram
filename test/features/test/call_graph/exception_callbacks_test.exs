defmodule HologramFeatureTests.ExceptionCallbacksTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.CallGraph.ClientExceptionBlamePage
  alias HologramFeatureTests.CallGraph.ServerExceptionCallbacksPage
  alias HologramFeatureTests.CallGraph.ServerExceptionsPage
  alias HologramFeatureTests.ExceptionBlameFixture
  alias HologramFeatureTests.ExceptionCallbackFixture

  @callbacks [
    {ExceptionBlameFixture, :blame, 2},
    {ExceptionCallbackFixture, :exception, 1},
    {KeyError, :blame, 2}
  ]

  feature "an exception module from the server is raised with its own exception function", %{
    session: session
  } do
    session
    |> visit(ServerExceptionCallbacksPage)
    |> click(button("Raise module"))
    |> assert_text(css("#result"), "exception callback(20)")
  end

  feature "an exception from the server is blamed with its own blame function", %{
    session: session
  } do
    session
    |> visit(ServerExceptionCallbacksPage)
    |> click(button("Blame custom error"))
    |> assert_text(css("#result"), "from init, blamed")
  end

  feature "a blamed KeyError from the server suggests a close key", %{session: session} do
    {blamed, _stacktrace} =
      Exception.blame(:error, %KeyError{key: :nmae, term: %{name: 1}}, [])

    message = Exception.message(blamed)
    assert message =~ "Did you mean"

    # The page renders the message's line breaks and runs of spaces as one space.
    expected =
      message
      |> String.split()
      |> Enum.join(" ")

    session
    |> visit(ServerExceptionCallbacksPage)
    |> click(button("Blame key error"))
    |> assert_text(css("#result"), expected)
  end

  # Its blame/2 has no chunk, since it raises in the browser for a missing module.
  feature "an UndefinedFunctionError from the server is blamed without raising", %{
    session: session
  } do
    session
    |> visit(ServerExceptionCallbacksPage)
    |> click(button("Blame undefined function error"))
    |> assert_text(
      css("#result"),
      "function HologramFeatureTests.MissingModule.run/0 is undefined (module HologramFeatureTests.MissingModule is not available)"
    )
  end

  feature "an exception client code names is blamed with its own blame function", %{
    session: session
  } do
    session
    |> visit(ClientExceptionBlamePage)
    |> click(button("Blame"))
    |> assert_text(css("#result"), "from action, blamed")
  end

  test "the document of a page whose state holds an exception names the chunks of its callbacks" do
    named_digests = document_chunk_digests(ServerExceptionCallbacksPage)

    for callback <- @callbacks do
      assert Enum.any?(named_digests, &chunk_bundle_defines?(&1, callback))
    end
  end

  test "the document of a page that isn't sent an exception names no chunk of its callbacks" do
    named_digests = document_chunk_digests(ServerExceptionsPage)

    for callback <- @callbacks do
      refute Enum.any?(named_digests, &chunk_bundle_defines?(&1, callback))
    end
  end
end
