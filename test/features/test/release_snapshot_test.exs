defmodule HologramFeatureTests.ReleaseSnapshotTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.ReleaseSnapshot.Page1
  alias HologramFeatureTests.ReleaseSnapshot.Page2

  @marked_document_script "return globalThis.__hologramMarkedDocument ?? null;"

  # Live reload counts as on in the test env, and where it's on, Back and Forward check a snapshot
  # against the server's code on their own. Turned off in the document, so that they check it as in
  # production. Lasts until the next full page load.
  defp disable_live_reload(session) do
    execute_script(session, "globalThis.Hologram.config.liveReload = false;")
  end

  defp increment_to_3(session) do
    session
    |> click(button("Increment"))
    |> assert_text(css("#count"), "1")
    |> click(button("Increment"))
    |> assert_text(css("#count"), "2")
    |> click(button("Increment"))
    |> assert_text(css("#count"), "3")
  end

  describe "going back to a page" do
    # A reload keeps the earlier entries in the tab's history, and their snapshots come from
    # storage, saved by the code the tab ran before the deploy.
    feature "renders it fresh when the server serves its page under another digest since", %{
      session: session
    } do
      session =
        session
        |> visit(Page1)
        |> increment_to_3()
        |> click(link("Page 2 link"))
        |> assert_page(Page2)
        |> mark_document()
        |> reload()
        |> wait_for_unmarked_document()
        |> assert_page(Page2)
        |> disable_live_reload()

      give_page_another_digest(Page1)

      # The page renders fresh in this document, not in a new one.
      session
      |> mark_document()
      |> go_back()
      |> assert_page(Page1)
      |> assert_text(css("#count"), "0")
      |> assert_script_result(@marked_document_script, true)
    end

    # The control for the test above: a reload within one release keeps restoring the earlier
    # entries from the snapshots in storage.
    feature "restores its state after a reload when the server serves its page under the same digest",
            %{session: session} do
      session
      |> visit(Page1)
      |> increment_to_3()
      |> click(link("Page 2 link"))
      |> assert_page(Page2)
      |> mark_document()
      |> reload()
      |> wait_for_unmarked_document()
      |> assert_page(Page2)
      |> disable_live_reload()
      |> go_back()
      |> assert_page(Page1)
      |> assert_text(css("#count"), "3")
    end

    # The runtime path the document's asset manifest names is what a snapshot is stamped with, so
    # naming another one while leaving the page stamps the snapshot as taken with another runtime.
    feature "renders it fresh when its snapshot was taken with another runtime", %{
      session: session
    } do
      session
      |> visit(Page1)
      |> disable_live_reload()
      |> increment_to_3()
      |> execute_script("""
      const manifest = globalThis.Hologram.assetManifest;
      const path = manifest["hologram/runtime.js"];

      globalThis.__runtimePath = path;

      manifest["hologram/runtime.js"] = path.replace(
        /-([^-]+)\\.js$/,
        (_match, digest) => `-${"0".repeat(digest.length)}.js`,
      );
      """)
      |> click(link("Page 2 link"))
      |> assert_page(Page2)
      |> execute_script(
        ~s/globalThis.Hologram.assetManifest["hologram\/runtime.js"] = globalThis.__runtimePath;/
      )
      |> mark_document()
      |> go_back()
      |> assert_page(Page1)
      |> assert_text(css("#count"), "0")
      |> assert_script_result(@marked_document_script, true)
    end

    feature "restores its state when its snapshot was taken with the same code", %{
      session: session
    } do
      session
      |> visit(Page1)
      |> disable_live_reload()
      |> increment_to_3()
      |> click(link("Page 2 link"))
      |> assert_page(Page2)
      |> go_back()
      |> assert_page(Page1)
      |> assert_text(css("#count"), "3")
    end
  end
end
