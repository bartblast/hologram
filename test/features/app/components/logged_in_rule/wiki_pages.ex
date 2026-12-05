defmodule HologramFeatureTests.Components.LoggedInRule.WikiPages do
  use Hologram.Component
  use Hologram.DB

  alias HologramFeatureTests.Entities.User
  alias HologramFeatureTests.Entities.WikiPage

  prop :current_user, User, from_context: {Hologram, :user}

  derived :wiki_pages, [WikiPage], &wiki_pages_query/0

  # Checked while rendering, so the check ships to the browser and is answered there from the
  # logged_in() rule the build carries.
  def template do
    ~HOLO"""
    <p>
      Wiki pages: <strong id="wiki_pages"><code>{titles(@wiki_pages)}</code></strong>
    </p>
    <p>
      Updatable wiki pages: <strong id="updatable_wiki_pages"><code>{titles(Enum.filter(@wiki_pages, &can?(@current_user, :update, &1)))}</code></strong>
    </p>
    """
  end

  defp titles(wiki_pages), do: Enum.map_join(wiki_pages, ",", & &1.title)

  defp wiki_pages_query do
    sort(WikiPage, title)
  end
end
