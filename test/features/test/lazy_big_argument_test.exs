defmodule HologramFeatureTests.LazyBigArgumentTest do
  # async: false - each test truncates the shared tables.
  use HologramFeatureTests.TestCase, async: false

  alias Hologram.DB
  alias HologramFeatureTests.Entities.Shoe
  alias HologramFeatureTests.LazyBigArgumentPage

  setup do
    truncate_entity_tables([Shoe])
  end

  defp create_shoe(category, name) do
    %{category: category, name: name}
    |> Shoe.new()
    |> DB.create!()
  end

  # The endpoint's Plug.Parsers takes at most 1,000,000 bytes of JSON. The browser holds no running
  # shoe before the query is answered, so only the answer can show it.
  feature "answers a query whose argument is over the JSON limit of the endpoint",
          %{session: session} do
    boot = create_shoe("hiking", "boot")
    create_shoe("running", "racer")

    session
    |> visit(LazyBigArgumentPage)
    |> await_local_fill()
    |> await_stored_rows(Shoe, [boot])
    |> mark_this_page_load()
    |> assert_text(css("#shoes"), ~r/^boot$/)
    |> click(button("Exclude big category"))
    |> assert_text(css("#shoes"), ~r/^boot,racer$/)
    |> refute_has(css("#loading"))
    |> assert_same_page_load()
  end
end
