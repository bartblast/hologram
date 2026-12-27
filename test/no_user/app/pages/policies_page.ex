defmodule HologramNoUserTests.PoliciesPage do
  use Hologram.Page
  use Hologram.DB

  alias HologramNoUserTests.Entities.Report

  route "/policies"

  layout HologramNoUserTests.Components.DefaultLayout

  derived :reports, [Report], &reports_query/0

  # The app declares no user entity type, so every check passes nil as the user. The checks run while
  # rendering, so each one ships to the browser and is answered again on every render the stream
  # schedules.
  def template do
    ~HOLO"""
    <p>
      Readable reports: <strong id="readable_reports"><code>{Enum.map_join(allowed(:read, @reports), ",", & &1.title)}</code></strong>
    </p>
    """
  end

  defp allowed(operation, entities) do
    Enum.filter(entities, &can?(nil, operation, &1))
  end

  defp reports_query do
    sort(Report, title)
  end
end
