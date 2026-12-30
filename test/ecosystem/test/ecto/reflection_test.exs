defmodule HologramEcosystemTests.Ecto.ReflectionTest do
  use HologramEcosystemTests.TestCase, async: false

  alias Hologram.Reflection
  alias HologramEcosystemTests.Bundles
  alias HologramEcosystemTests.Ecto.ClosedPage
  alias HologramEcosystemTests.Ecto.Comment
  alias HologramEcosystemTests.Ecto.OpenPage
  alias HologramEcosystemTests.Ecto.ParamPage
  alias HologramEcosystemTests.Ecto.Post
  alias HologramEcosystemTests.Ecto.QueryPage
  alias HologramEcosystemTests.Ecto.Tag

  defp read_bundles(page) do
    Bundles.page(page) <> Bundles.runtime()
  end

  test "a real Ecto schema is known as one" do
    assert Reflection.ecto_schema?(Tag)
  end

  test "a page that calls no reflection function on its schema gets none" do
    bundle = read_bundles(ClosedPage)

    refute Bundles.defines?(bundle, {Tag, :__changeset__, 0})
    refute Bundles.defines?(bundle, {Tag, :__schema__, 1})
    refute Bundles.defines?(bundle, {Tag, :__schema__, 2})
  end

  test "a page whose client code calls a reflection function on its schema gets it" do
    bundle = read_bundles(OpenPage)

    assert Bundles.defines?(bundle, {Tag, :__changeset__, 0})
  end

  feature "the reflection function runs on the client", %{session: session} do
    session
    |> visit(OpenPage)
    |> click(button("Reflect"))
    |> assert_text(css("#fields"), "id,name")
  end

  test "a page that gets its schema only as a param holds none of its reflection functions" do
    bundle = read_bundles(ParamPage)

    refute Bundles.defines?(bundle, {Tag, :__changeset__, 0})
  end

  feature "the reflection function runs on a schema from a page param", %{session: session} do
    session
    |> visit(ParamPage, schema: Tag)
    |> click(button("Reflect"))
    |> assert_text(css("#fields"), "id,name")
  end

  test "a page that prints a query holds none of its schemas' reflection functions, their chunks do" do
    bundle = read_bundles(QueryPage)

    refute Bundles.defines?(bundle, {Post, :__schema__, 1})
    refute Bundles.defines?(bundle, {Comment, :__schema__, 1})

    chunk_digests = Bundles.chunk_digests()

    assert Enum.any?(chunk_digests, &Bundles.chunk_defines?(&1, {Post, :__schema__, 1}))
    assert Enum.any?(chunk_digests, &Bundles.chunk_defines?(&1, {Comment, :__schema__, 1}))
  end

  feature "a query is printed the way the server prints it", %{session: session} do
    session
    |> visit(QueryPage)
    |> click(button("Print"))
    |> assert_text(css("#text"), inspect(QueryPage.query()))
  end
end
