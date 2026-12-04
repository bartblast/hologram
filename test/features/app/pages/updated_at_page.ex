defmodule HologramFeatureTests.UpdatedAtPage do
  use Hologram.Page
  use Hologram.DB

  alias HologramFeatureTests.Entities.Journal

  route "/updated-at"

  layout HologramFeatureTests.Components.DefaultLayout

  state :order, :string
  state :updated_at, :string

  def init(_params, component, _server) do
    put_state(component, order: "unread", updated_at: "unread")
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="write_notes"> Write notes </button>
      <button $click="write_title"> Write title </button>
      <button $click="show_order"> Show order </button>
      <button $click="show_updated_at"> Show updated at </button>
    </p>
    <p>
      Order: <strong id="order"><code>{@order}</code></strong>
    </p>
    <p>
      Updated at: <strong id="updated_at"><code>{@updated_at}</code></strong>
    </p>
    """
  end

  # Both writes run in the BROWSER, so they carry the moment of the click, however late they're sent.
  def action(:write_notes, _params, component) do
    "a"
    |> read_journal()
    |> put_attribute(:notes, "mine")
    |> DB.update!()

    component
  end

  def action(:write_title, _params, component) do
    "a"
    |> read_journal()
    |> put_attribute(:title, "a2")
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

  # Reads the browser's own database: the time of the last edit of the journal edited last.
  def action(:show_updated_at, _params, component) do
    journal =
      Journal
      |> sort(updated_at: :desc)
      |> one()
      |> DB.read()

    put_state(component, :updated_at, DateTime.to_iso8601(journal.updated_at))
  end

  defp read_journal(title) do
    Journal
    |> filter(title == ^title)
    |> one()
    |> DB.read()
  end
end
