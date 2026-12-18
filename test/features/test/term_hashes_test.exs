defmodule HologramFeatureTests.TermHashesTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.TermHashesPage

  feature ":erlang.phash/2 gives the BEAM's hash of a nested term", %{session: session} do
    session
    |> visit(TermHashesPage)
    |> click(button("phash/2"))
    |> assert_text(css("#result"), "1145080766")
  end

  feature ":erlang.phash2/2 gives the BEAM's hash of a nested term", %{session: session} do
    session
    |> visit(TermHashesPage)
    |> click(button("phash2/2"))
    |> assert_text(css("#result"), "876640154")
  end
end
