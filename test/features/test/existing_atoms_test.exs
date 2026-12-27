defmodule HologramFeatureTests.ExistingAtomsTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.ExistingAtoms.Page1
  alias HologramFeatureTests.ExistingAtoms.Page2

  feature "finds a name that is only matched on in code that hasn't run", %{session: session} do
    session
    |> visit(Page2)
    |> click(button("Matched name"))
    |> assert_text(css("#result"), "{:existing_atoms_archived, :existing_atoms_archived}")
  end

  feature "finds the name of a function in the bundle", %{session: session} do
    session
    |> visit(Page2)
    |> click(button("Client function name"))
    |> assert_text(css("#result"), "{:client_label, :client_label}")
  end

  feature "finds the name of a module in the bundle", %{session: session} do
    session
    |> visit(Page2)
    |> click(button("Module name"))
    |> assert_text(
      css("#result"),
      "{HologramFeatureTests.ExistingAtomsFixture, HologramFeatureTests.ExistingAtomsFixture}"
    )
  end

  # The names of the runtime's atoms are in a chunk that only the pages that look up atoms load.
  feature "finds a name that only the runtime's code has", %{session: session} do
    session
    |> visit(Page2)
    |> click(button("Runtime-only name"))
    |> assert_text(css("#result"), "{:counter_not_integer, :counter_not_integer}")
  end

  feature "refuses the name of a function that only the server has", %{session: session} do
    session
    |> visit(Page2)
    |> assert_text(css("#label"), "server")
    |> click(button("Server function name"))
    |> assert_text(css("#result"), "{:refused, :refused}")
  end

  feature "refuses an unknown name", %{session: session} do
    session
    |> visit(Page2)
    |> click(button("Unknown name"))
    |> assert_text(css("#result"), "{:refused, :refused}")
  end

  feature "refuses an unknown module name", %{session: session} do
    session
    |> visit(Page2)
    |> click(button("Unknown module name"))
    |> assert_text(css("#result"), "{:refused, :refused}")
  end

  feature "after a client-side navigation from a page that looks up no atoms", %{
    session: session
  } do
    session
    |> visit(Page1)
    |> mark_document()
    |> click(link("Page 2 link"))
    |> assert_page(Page2)
    |> assert_script_result("return globalThis.__hologramMarkedDocument;", true)
    |> click(button("Matched name"))
    |> assert_text(css("#result"), "{:existing_atoms_archived, :existing_atoms_archived}")
    |> click(button("Server function name"))
    |> assert_text(css("#result"), "{:refused, :refused}")
  end

  feature "finds a name that only the runtime's code has after a client-side navigation", %{
    session: session
  } do
    session
    |> visit(Page1)
    |> mark_document()
    |> click(link("Page 2 link"))
    |> assert_page(Page2)
    |> assert_script_result("return globalThis.__hologramMarkedDocument;", true)
    |> click(button("Runtime-only name"))
    |> assert_text(css("#result"), "{:counter_not_integer, :counter_not_integer}")
  end
end
