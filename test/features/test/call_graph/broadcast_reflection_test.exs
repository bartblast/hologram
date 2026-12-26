defmodule HologramFeatureTests.BroadcastReflectionTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.BroadcastExceptionFixture
  alias HologramFeatureTests.BroadcastSchemaFixture
  alias HologramFeatureTests.CallGraph.BroadcastReflectionPage
  alias HologramFeatureTests.SchemaBroadcaster
  alias HologramFeatureTests.UnnamedSchemaFixture

  @channel :broadcast_reflection

  setup %{session: session} do
    session
    |> visit(BroadcastReflectionPage)
    |> wait_for_own_subscription(@channel)

    :ok
  end

  feature "schema struct", %{session: session} do
    SchemaBroadcaster.broadcast_schema_struct(@channel)

    session
    |> assert_text(css("#received"), "schema struct")
    |> click(button("Read __changeset__/0"))
    |> assert_text(css("#result"), inspect(%{title: :string}))
    |> click(button("Read __schema__/1"))
    |> assert_text(css("#result"), inspect([:title]))
  end

  feature "schema module on its own", %{session: session} do
    SchemaBroadcaster.broadcast_schema_module(@channel)

    session
    |> assert_text(css("#received"), "schema module")
    |> click(button("Read __changeset__/0"))
    |> assert_text(css("#result"), inspect(%{title: :string}))
    |> click(button("Read __schema__/1"))
    |> assert_text(css("#result"), inspect([:title]))
  end

  feature "schema struct passed to a broadcasting helper that doesn't name the schema",
          %{session: session} do
    SchemaBroadcaster.broadcast_given_struct(@channel, %UnnamedSchemaFixture{})

    session
    |> assert_text(css("#received"), "schema struct")
    |> click(button("Read __changeset__/0"))
    |> assert_text(css("#result"), inspect(%{amount: :integer}))
    |> click(button("Read __schema__/1"))
    |> assert_text(css("#result"), inspect([:amount]))
  end

  feature "exception passed to a broadcasting helper that doesn't name it, whose message/1 calls the function of a schema it holds",
          %{session: session} do
    error = %BroadcastExceptionFixture{schema_module: BroadcastSchemaFixture}
    SchemaBroadcaster.broadcast_given_exception(@channel, error)

    session
    |> assert_text(css("#received"), "exception")
    |> click(button("Read message"))
    |> assert_text(css("#result"), inspect("type(string)"))
  end
end
