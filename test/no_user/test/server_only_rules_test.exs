defmodule HologramNoUserTests.ServerOnlyRulesTest do
  # async: false - each test truncates the shared tables.
  use HologramNoUserTests.TestCase, async: false

  alias Hologram.DB
  alias HologramNoUserTests.Entities.Report
  alias HologramNoUserTests.PoliciesPage

  # A report's read rule reads a server-only attribute, a value the server never sends to a browser.
  # So the browser answers can? from the server's verdict on each report it was sent, which has to
  # come even though the app declares no user entity type.
  setup do
    truncate_every_entity_table()
  end

  defp create_report(title, reviewed) do
    %{reviewed: reviewed, title: title}
    |> Report.new()
    |> DB.create!()
  end

  feature "lists a reviewed report held when the page loads", %{session: session} do
    create_report("alpha", true)
    create_report("beta", false)

    assert_server_render(PoliciesPage, readable_reports: "alpha")

    session
    |> visit(PoliciesPage)
    |> await_local_fill()
    |> assert_text(css("#readable_reports"), ~r/^alpha$/)
  end

  feature "lists a report reviewed after the page loaded", %{session: session} do
    report = create_report("gamma", false)

    session
    |> visit(PoliciesPage)
    |> await_local_fill()
    |> assert_text(css("#readable_reports"), ~r/^$/)
    |> mark_this_page_load()

    DB.update!(Report, report.id, reviewed: true)

    session
    |> assert_text(css("#readable_reports"), ~r/^gamma$/)
    |> assert_same_page_load()
  end
end
