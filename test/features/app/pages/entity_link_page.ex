defmodule HologramFeatureTests.EntityLinkPage do
  use Hologram.Page
  use Hologram.DB

  alias HologramFeatureTests.Entities.Docket
  alias HologramFeatureTests.Entities.Sticker

  route "/entity-link"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :string

  def init(_params, component, _server) do
    put_state(component, :result, "none")
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="add_sticker"> Add sticker </button>
      <button $click="delete_sticker"> Delete sticker </button>
    </p>
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    """
  end

  # Both writes run in the BROWSER, and give the relationship the sticker itself, not its id.
  def action(:add_sticker, _params, component) do
    sticker = read_sticker()

    Docket
    |> one()
    |> DB.read()
    |> add_relationship(:stickers, sticker)
    |> DB.update!()

    put_state(component, :result, "added")
  end

  def action(:delete_sticker, _params, component) do
    sticker = read_sticker()

    Docket
    |> one()
    |> DB.read()
    |> delete_relationship(:stickers, sticker)
    |> DB.update!()

    put_state(component, :result, "deleted")
  end

  defp read_sticker do
    Sticker
    |> one()
    |> DB.read()
  end
end
