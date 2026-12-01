defmodule HologramFeatureTests.ServerExceptionsTest do
  use HologramFeatureTests.TestCase, async: true

  alias Hologram.Assets.ChunkRegistry
  alias HologramFeatureTests.CallGraph.ServerExceptionsPage
  alias HologramFeatureTests.ExceptionMessageFixture
  alias HologramFeatureTests.ExceptionMessageHelper

  feature "an exception from the server shows its own message", %{session: session} do
    session
    |> visit(ServerExceptionsPage)
    |> click(button("Show"))
    |> assert_text(css("#message"), "exception message(from init)")
  end

  test "an exception type's message function is defined in one chunk of the type, and in no page bundle or the runtime" do
    page_bundle = read_page_bundle(ServerExceptionsPage)
    runtime_bundle = read_runtime_bundle()

    # The message function and the helper function it calls.
    functions = [
      {ExceptionMessageFixture, :message, 1},
      {ExceptionMessageHelper, :describe, 1}
    ]

    for function <- functions do
      defining_digests = Enum.filter(chunk_digests(), &chunk_bundle_defines?(&1, function))

      assert [defining_digest] = defining_digests
      assert defining_digest in ChunkRegistry.lookup_type(ExceptionMessageFixture)

      refute bundle_defines?(page_bundle, function)
      refute bundle_defines?(runtime_bundle, function)
    end
  end
end
