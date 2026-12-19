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
      <button $click="create_with_sticker"> Create with sticker </button>
    </p>
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    """
  end

  # Every write runs in the BROWSER, and gives the relationship the sticker itself, not its id.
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

  # The status is one the docket's update rule refuses, so only its create rule lets the link in.
  def action(:create_with_sticker, _params, component) do
    sticker = read_sticker()

    %{status: "draft"}
    |> Docket.new()
    |> add_relationship(:stickers, sticker)
    |> DB.create!()

    put_state(component, :result, "created")
  end

  defp read_sticker do
    Sticker
    |> one()
    |> DB.read()
  end
end
