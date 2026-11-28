defmodule HologramFeatureTests.ServerExceptionsTest do
  use HologramFeatureTests.TestCase, async: true

  alias Hologram.Assets.ChunkRegistry
  alias HologramFeatureTests.CallGraph.ServerExceptionsPage
  alias HologramFeatureTests.ExceptionBlameFixture
  alias HologramFeatureTests.ExceptionMessageFixture
  alias HologramFeatureTests.ExceptionMessageHelper
  alias HologramFeatureTests.ExceptionModuleFixture

  # The functions the runtime calls on each exception fixture, and the helper function the message
  # fixture's message function calls, each with the type whose chunks hold it.
  @chunk_functions [
    {ExceptionBlameFixture, {ExceptionBlameFixture, :blame, 2}},
    {ExceptionBlameFixture, {ExceptionBlameFixture, :message, 1}},
    {ExceptionMessageFixture, {ExceptionMessageFixture, :message, 1}},
    {ExceptionMessageFixture, {ExceptionMessageHelper, :describe, 1}},
    {ExceptionModuleFixture, {ExceptionModuleFixture, :exception, 1}},
    {ExceptionModuleFixture, {ExceptionModuleFixture, :message, 1}}
  ]

  feature "an exception from the server shows its own message", %{session: session} do
    session
    |> visit(ServerExceptionsPage)
    |> click(button("Show"))
    |> assert_text(css("#message"), "exception message(from init)")
  end

  feature "an exception module from the server builds its exception when raised", %{
    session: session
  } do
    session
    |> visit(ServerExceptionsPage)
    |> click(button("Raise"))
    |> assert_text(css("#raised"), "exception module(raised in an action)")
  end

  feature "an exception from the server is blamed with its own blame function", %{
    session: session
  } do
    session
    |> visit(ServerExceptionsPage)
    |> click(button("Blame"))
    |> assert_text(css("#blamed"), "exception blame(blamed)")
  end

  test "an exception type's functions are defined in one chunk of the type, and in no page bundle or the runtime" do
    page_bundle = read_page_bundle(ServerExceptionsPage)
    runtime_bundle = read_runtime_bundle()

    for {type, function} <- @chunk_functions do
      defining_digests = Enum.filter(chunk_digests(), &chunk_bundle_defines?(&1, function))

      assert [defining_digest] = defining_digests
      assert defining_digest in ChunkRegistry.lookup_type(type)

      refute bundle_defines?(page_bundle, function)
      refute bundle_defines?(runtime_bundle, function)
    end
  end

  test "an exception type with no blame function gets none in its chunks" do
    blame_function = {ExceptionMessageFixture, :blame, 2}

    refute Enum.any?(chunk_digests(), &chunk_bundle_defines?(&1, blame_function))
  end
end
