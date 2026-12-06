defmodule HologramFeatureTests.Components.CompoundKey.Badges do
  use Hologram.Component
  use Hologram.DB

  alias HologramFeatureTests.Entities.Badge

  # Answered over the client's own database, like the reactions, so a badge an action wrote is on
  # screen before the server has judged it.
  derived :badges, [Badge], &badges_query/0

  def template do
    ~HOLO"""
    <ul id="badges">
      {%for badge <- @badges}
        <li>{badge.holder}</li>
      {/for}
    </ul>
    """
  end

  defp badges_query do
    sort(Badge, holder)
  end
end
