defmodule HologramFeatureTests.PageBuildTest do
  # async: false - a test changes the data model digest the whole server runs.
  use HologramFeatureTests.TestCase, async: false

  alias Hologram.Entity.Model
  alias HologramFeatureTests.StoppedTabPage
  alias HologramFeatureTests.WriteQueuePage

  # What a tab does when the server it asks for its next page runs another build, before its stream
  # learns of the deploy: it loads the page as a new document, which brings the server's own bundle,
  # instead of filing rows another build rendered.
  #
  # The stream stays connected and has served the tab already, so the tab believes the server runs
  # its own build. A deploy that changed the data model is made by changing the digest the server
  # runs; one that changed the sync protocol alone by changing the version the tab's bundle names.

  @notice_text "This page was updated and needs a reload to keep your data in sync."

  # No build has this digest.
  @unknown_digest "0123456789abcdef0123456789abcdef"

  defp notice, do: css("#hologram-reload-notice", text: @notice_text)

  # The server keeps the model it runs, so only the digest it compares tabs against changes. The
  # document the tab loads next comes with the bundle built against the digest the server really
  # has, which its stream may be stopped for, so these tests don't look for the notice.
  defp deploy_other_data_model(session) do
    {digest, model} = Model.identified()

    on_exit(fn -> :persistent_term.put({Model, :digest}, {digest, model}) end)

    :persistent_term.put({Model, :digest}, {@unknown_digest, model})

    session
  end

  feature "loads the page a link leads to afresh from a server of another data model", %{
    session: session
  } do
    session
    |> visit(StoppedTabPage)
    |> await_local_fill()
    |> deploy_other_data_model()
    |> mark_document()
    |> click(link("Write queue link"))
    |> wait_for_unmarked_document()
    |> assert_page(WriteQueuePage)
  end

  feature "loads the page an action names afresh from a server of another data model", %{
    session: session
  } do
    session
    |> visit(StoppedTabPage)
    |> await_local_fill()
    |> deploy_other_data_model()
    |> mark_document()
    |> click(button("Go to the write queue"))
    |> wait_for_unmarked_document()
    |> assert_page(WriteQueuePage)
  end

  feature "loads the page a link leads to afresh from a server of another protocol", %{
    session: session
  } do
    session
    |> visit(StoppedTabPage)
    |> await_local_fill()
    |> execute_script("globalThis.Hologram.sync.protocolVersion = 0;")
    |> mark_document()
    |> click(link("Write queue link"))
    |> wait_for_unmarked_document()
    |> assert_page(WriteQueuePage)
    |> refute_has(notice())
  end

  feature "navigates in-app on a server of the tab's build", %{session: session} do
    session
    |> visit(StoppedTabPage)
    |> await_local_fill()
    |> mark_this_page_load()
    |> click(link("Write queue link"))
    |> assert_page(WriteQueuePage)
    |> assert_same_page_load()
  end
end
