defmodule HologramFeatureTests.SharedPageCodeTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.Components.SharedPageCode.Catalog
  alias HologramFeatureTests.SharedPageCode.Page1
  alias HologramFeatureTests.SharedPageCode.Page2
  alias HologramFeatureTests.SharedPageCode.Page3

  # Pages 1 and 2 show the catalog component, whose code only they reach, so it's in a file they share.
  # Page 1 starts at entry 1 and page 2 at entry 101. The server renders those, and each next entry is
  # shown by an action of the catalog, whose code is all in the shared file. Page 3 has none of it.

  defp assert_entry(session, index) do
    assert_text(session, css("#entry"), "entry #{index},")
  end

  # Checks that the document on screen fetched the shared file the given number of times.
  defp assert_shared_file_fetches(session, count) do
    script = """
    return performance
      .getEntriesByType("resource")
      .filter(({name}) => name.includes("chunk-#{shared_digest(Page1)}.js")).length;
    """

    assert_script_result(session, script, count)
  end

  # Live reload counts as on in the test env, and where it's on, Back checks a snapshot against the
  # server's code on its own. Turned off in the document, so that it checks it as in production.
  # Lasts until the next full page load.
  defp disable_live_reload(session) do
    execute_script(session, "globalThis.Hologram.config.liveReload = false;")
  end

  # Loads the page on screen as a new document, which holds none of the code the old one loaded for
  # other pages.
  defp load_new_document(session, page_module) do
    session
    |> mark_document()
    |> reload()
    |> wait_for_unmarked_document()
    |> assert_page(page_module)
    |> disable_live_reload()
  end

  # The digest of the file with the catalog's code, among those the document of the given page names.
  defp shared_digest(page_module) do
    [digest] =
      page_module
      |> document_chunk_digests()
      |> Enum.filter(&chunk_bundle_defines?(&1, {Catalog, :entry, 1}))

    digest
  end

  defp show_next(session, index) do
    session
    |> click(button("Show next"))
    |> assert_entry(index)
  end

  test "the documents of both pages name the same file with the shared code" do
    digest = shared_digest(Page1)

    assert shared_digest(Page2) == digest
    refute digest in document_chunk_digests(Page3)

    for mfa <- [{Catalog, :action, 3}, {Catalog, :entry, 1}, {Catalog, :template, 0}] do
      assert chunk_bundle_defines?(digest, mfa)

      refute Page1
             |> read_page_bundle()
             |> bundle_defines?(mfa)

      refute Page2
             |> read_page_bundle()
             |> bundle_defines?(mfa)
    end
  end

  feature "shared code runs on each page after its first load", %{session: session} do
    session
    |> visit(Page1)
    |> assert_entry(1)
    |> show_next(2)
    |> visit(Page2)
    |> assert_entry(101)
    |> show_next(102)
  end

  feature "a navigation to the other page uses the shared code the tab has", %{session: session} do
    session
    |> visit(Page1)
    |> show_next(2)
    |> assert_shared_file_fetches(1)
    |> click(link("Page 2 link"))
    |> assert_page(Page2)
    |> assert_entry(101)
    |> show_next(102)
    |> assert_shared_file_fetches(1)
  end

  feature "a navigation from a page without the shared code loads it", %{session: session} do
    session
    |> visit(Page3)
    |> mark_this_page_load()
    |> assert_shared_file_fetches(0)
    |> click(link("Page 1 link"))
    |> assert_page(Page1)
    |> assert_entry(1)
    |> show_next(2)
    |> assert_shared_file_fetches(1)
    |> assert_same_page_load()
  end

  feature "shared code runs on each page after going back and forward", %{session: session} do
    session
    |> visit(Page1)
    |> disable_live_reload()
    |> show_next(2)
    |> click(link("Page 2 link"))
    |> assert_page(Page2)
    |> show_next(102)
    |> go_back()
    |> assert_page(Page1)
    |> assert_entry(2)
    |> show_next(3)
    |> go_forward()
    |> assert_page(Page2)
    |> assert_entry(102)
    |> show_next(103)
  end

  # Back from a page outside the app loads a new document, which restores the snapshot when it
  # starts. The session runs Chrome with the back/forward cache turned off, and the mark makes the
  # test fail if the browser still brings the page back from that cache.
  @sessions [[capabilities: capabilities_without_back_forward_cache()]]
  feature "shared code runs on a page restored by a new document", %{session: session} do
    session
    |> visit(Page1)
    |> show_next(2)
    |> mark_document()
    |> click(link("External link"))
    |> assert_text("External Page")
    |> go_back()
    |> assert_page(Page1)
    |> wait_for_unmarked_document()
    |> assert_entry(2)
    |> show_next(3)
  end

  feature "shared code runs on a page restored by a document of the other page", %{
    session: session
  } do
    session
    |> visit(Page1)
    |> show_next(2)
    |> click(link("Page 2 link"))
    |> assert_page(Page2)
    |> load_new_document(Page2)
    |> go_back()
    |> assert_page(Page1)
    |> assert_entry(2)
    |> show_next(3)
  end

  # The document has none of the shared code, so the restore loads the files the snapshot names. The
  # second snapshot is taken by that document, which never mounted the page from the server.
  feature "shared code runs on a page restored twice by documents without it", %{
    session: session
  } do
    session
    |> visit(Page1)
    |> show_next(2)
    |> click(link("Page 3 link"))
    |> assert_page(Page3)
    |> load_new_document(Page3)
    |> assert_shared_file_fetches(0)
    |> go_back()
    |> assert_page(Page1)
    |> assert_entry(2)
    |> show_next(3)
    |> assert_shared_file_fetches(1)
    |> click(link("Page 3 link"))
    |> assert_page(Page3)
    |> load_new_document(Page3)
    |> assert_shared_file_fetches(0)
    |> go_back()
    |> assert_page(Page1)
    |> assert_entry(3)
    |> show_next(4)
  end
end
