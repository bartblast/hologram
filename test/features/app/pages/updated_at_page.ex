defmodule HologramFeatureTests.UpdatedAtPage do
  use Hologram.Page
  use Hologram.DB

  alias HologramFeatureTests.Entities.Journal

  route "/updated-at"

  layout HologramFeatureTests.Components.DefaultLayout

  state :order, :string

  def init(_params, component, _server) do
    put_state(component, :order, "unread")
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="write_notes"> Write notes </button>
      <button $click="show_order"> Show order </button>
    </p>
    <p>
      Order: <strong id="order"><code>{@order}</code></strong>
    </p>
    """
  end

  # The write runs in the BROWSER, so it carries the moment of the click, however late it's sent.
  def action(:write_notes, _params, component) do
    Journal
    |> filter(title == "a")
    |> one()
    |> DB.read()
    |> put_attribute(:notes, "mine")
    |> DB.update!()

    component
  end

  # Reads the browser's own database: the journals, the one edited last first.
  def action(:show_order, _params, component) do
    journals =
      Journal
      |> sort(updated_at: :desc)
      |> DB.read()

    put_state(component, :order, Enum.map_join(journals, ", ", &"#{&1.title}(#{&1.notes})"))
  end
end
