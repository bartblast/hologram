defmodule HologramNoUserTests.RelatedRulesTest do
  # async: false - each test truncates the shared tables.
  use HologramNoUserTests.TestCase, async: false

  alias Hologram.DB
  alias HologramNoUserTests.Entities.Album
  alias HologramNoUserTests.Entities.Milestone
  alias HologramNoUserTests.Entities.Project
  alias HologramNoUserTests.Entities.Track
  alias HologramNoUserTests.PoliciesPage

  # A project's delete rule reads its milestones, which no browser may hold, so the browser answers
  # it from the server's verdict on each project. An album's update rule reads its tracks, which
  # every browser may hold, so the browser answers it from the tracks it was sent. Both the verdicts
  # and the tracks have to come even though the app declares no user entity type.
  setup do
    truncate_every_entity_table()
  end

  defp create_album(title) do
    %{title: title}
    |> Album.new()
    |> DB.create!()
  end

  defp create_milestone(project) do
    %{project_id: project.id}
    |> Milestone.new()
    |> DB.create!()
  end

  defp create_project(name) do
    %{name: name}
    |> Project.new()
    |> DB.create!()
  end

  defp create_track(album, draft) do
    %{album_id: album.id, draft: draft}
    |> Track.new()
    |> DB.create!()
  end

  feature "refuses deleting a project over milestones the browser doesn't hold", %{
    session: session
  } do
    alpha = create_project("alpha")
    create_project("beta")
    create_milestone(alpha)

    assert_server_render(PoliciesPage, projects: "alpha,beta", deletable_projects: "beta")

    session
    |> visit(PoliciesPage)
    |> await_local_fill()
    |> assert_text(css("#projects"), ~r/^alpha,beta$/)
    |> assert_text(css("#deletable_projects"), ~r/^beta$/)
  end

  feature "allows updating an album over the tracks the page brought", %{session: session} do
    alpha = create_album("alpha")
    beta = create_album("beta")
    create_track(alpha, true)
    create_track(beta, false)

    assert_server_render(PoliciesPage, albums: "alpha,beta", updatable_albums: "alpha")

    session
    |> drop_sync_frames_on_load()
    |> visit(PoliciesPage)
    |> await_dropped_fill()
    |> assert_text(css("#albums"), ~r/^alpha,beta$/)
    |> assert_text(css("#updatable_albums"), ~r/^alpha$/)
    # Holding no place says no fill landed, so the tracks came with the page.
    |> assert_no_place()
  end

  feature "refuses deleting a project given a milestone after the page loaded", %{
    session: session
  } do
    project = create_project("gamma")

    assert_server_render(PoliciesPage, projects: "gamma", deletable_projects: "gamma")

    session
    |> visit(PoliciesPage)
    |> await_local_fill()
    |> assert_text(css("#projects"), ~r/^gamma$/)
    |> assert_text(css("#deletable_projects"), ~r/^gamma$/)
    |> mark_this_page_load()

    create_milestone(project)

    session
    |> assert_text(css("#deletable_projects"), ~r/^$/)
    |> assert_text(css("#projects"), ~r/^gamma$/)
    |> assert_same_page_load()
  end

  feature "allows updating an album given a draft track after the page loaded", %{
    session: session
  } do
    album = create_album("delta")

    assert_server_render(PoliciesPage, albums: "delta", updatable_albums: "")

    session
    |> visit(PoliciesPage)
    |> await_local_fill()
    |> assert_text(css("#albums"), ~r/^delta$/)
    |> assert_text(css("#updatable_albums"), ~r/^$/)
    |> mark_this_page_load()

    create_track(album, true)

    session
    |> assert_text(css("#updatable_albums"), ~r/^delta$/)
    |> assert_text(css("#albums"), ~r/^delta$/)
    |> assert_same_page_load()
  end
end
