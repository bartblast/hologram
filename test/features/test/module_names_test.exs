defmodule HologramFeatureTests.ModuleNamesTest do
  use HologramFeatureTests.TestCase, async: true
  alias HologramFeatureTests.ModuleNamesPage

  feature "underscore and dot modules keep their own functions", %{session: session} do
    session
    |> visit(ModuleNamesPage)
    |> click(button("Underscore"))
    |> assert_text(css("#result"), "Foo_Bar")
    |> click(button("Dot"))
    |> assert_text(css("#result"), "Foo.Bar")
  end

  feature "module name that isn't a valid JS identifier", %{session: session} do
    session
    |> visit(ModuleNamesPage)
    |> click(button("Dash"))
    |> assert_text(css("#result"), "Dash-Mod")
  end
end
