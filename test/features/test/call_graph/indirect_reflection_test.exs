defmodule HologramFeatureTests.IndirectReflectionTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.CallGraph.IndirectReflectionPage

  feature "__changeset__/0 on a module read from state, in a function called through a variable",
          %{session: session} do
    session
    |> visit(IndirectReflectionPage)
    |> click(button("Build through a variable"))
    |> assert_text(css("#result"), inspect(%{name: :string}))
  end
end
