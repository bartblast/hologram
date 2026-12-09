defmodule HologramFeatureTests.LazyShoePage do
  use Hologram.Page
  use Hologram.DB

  alias HologramFeatureTests.Entities.Shoe

  route "/lazy-shoe/:id"

  param :id, :id

  layout HologramFeatureTests.Components.DefaultLayout

  derived :shoe, Shoe, fn id ->
    Shoe
    |> filter(id == ^id)
    |> one()
  end

  def template do
    ~HOLO"""
    <p>
      Shoe: <strong id="shoe"><code>{@shoe.name}</code></strong>
    </p>
    """
  end
end
