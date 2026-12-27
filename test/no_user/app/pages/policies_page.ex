defmodule HologramNoUserTests.PoliciesPage do
  use Hologram.Page
  use Hologram.DB

  alias HologramNoUserTests.Entities.Album
  alias HologramNoUserTests.Entities.Project
  alias HologramNoUserTests.Entities.Report

  route "/policies"

  layout HologramNoUserTests.Components.DefaultLayout

  derived :albums, [Album], &albums_query/0
  derived :projects, [Project], &projects_query/0
  derived :reports, [Report], &reports_query/0

  # The app declares no user entity type, so every check passes nil as the user. The checks run while
  # rendering, so each one ships to the browser and is answered again on every render the stream
  # schedules.
  def template do
    ~HOLO"""
    <p>
      Albums: <strong id="albums"><code>{Enum.map_join(@albums, ",", & &1.title)}</code></strong>
    </p>
    <p>
      Projects: <strong id="projects"><code>{Enum.map_join(@projects, ",", & &1.name)}</code></strong>
    </p>
    <p>
      Deletable projects: <strong id="deletable_projects"><code>{Enum.map_join(allowed(:delete, @projects), ",", & &1.name)}</code></strong>
    </p>
    <p>
      Readable reports: <strong id="readable_reports"><code>{Enum.map_join(allowed(:read, @reports), ",", & &1.title)}</code></strong>
    </p>
    <p>
      Updatable albums: <strong id="updatable_albums"><code>{Enum.map_join(allowed(:update, @albums), ",", & &1.title)}</code></strong>
    </p>
    """
  end

  defp albums_query do
    sort(Album, title)
  end

  defp allowed(operation, entities) do
    Enum.filter(entities, &can?(nil, operation, &1))
  end

  defp projects_query do
    sort(Project, name)
  end

  defp reports_query do
    sort(Report, title)
  end
end
