defmodule HologramFeatureTests.LazyLoungePage do
  use Hologram.Page
  use Hologram.DB

  alias Hologram.UI.Link
  alias HologramFeatureTests.Entities.Lounge
  alias HologramFeatureTests.Entities.Remark
  alias HologramFeatureTests.LazyLoungesPage

  route "/lazy-lounge/:id"

  param :id, :id

  layout HologramFeatureTests.Components.DefaultLayout

  derived :lounge, Lounge, fn id ->
    Lounge
    |> filter(id == ^id)
    |> include(remark_count)
    |> one()
  end

  derived :remarks, [Remark], fn id ->
    Remark
    |> filter(lounge_id == ^id)
    |> sort(body)
    |> take(2)
  end

  def template do
    ~HOLO"""
    <p>
      <Link to={LazyLoungesPage}>All lounges</Link>
    </p>
    <p>
      Lounge: <strong id="lounge"><code>{@lounge.name}</code></strong>
    </p>
    <p>
      Remarks: <strong id="remarks"><code>{Enum.map_join(@remarks, ",", & &1.body)}</code></strong>
    </p>
    <p>
      Shown: <strong id="count"><code>{length(@remarks)} of {@lounge.remark_count}</code></strong>
    </p>
    """
  end
end
