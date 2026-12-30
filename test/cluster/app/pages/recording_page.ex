defmodule HologramClusterTests.RecordingPage do
  @moduledoc """
  The page whose messages test/recorder_test.exs records. Its two buttons queue a batch each, and
  together the batches hold every kind of write.
  """

  use Hologram.Page
  use Hologram.DB

  alias HologramClusterTests.Entities.Parcel

  route "/recording"

  layout HologramClusterTests.Components.DefaultLayout

  derived :parcels, [Parcel], &parcels_query/0

  def template do
    ~HOLO"""
    <p>Parcels: <strong id="parcels">{Enum.map_join(@parcels, ",", &"#{&1.label}:#{&1.moves}")}</strong></p>
    <button $click="create">Create parcels</button>
    <button $click="change">Change parcels</button>
    """
  end

  def action(:create, _params, component) do
    box = create_parcel(label: "Box")
    create_parcel(label: "Lamp", box_id: box.id)
    create_parcel(label: "Rug")

    component
  end

  def action(:change, _params, component) do
    [box, lamp, rug] = DB.read(parcels_query())

    box
    |> put_attribute(:status, :sent)
    |> put_attribute(:sent_at, ~U[2026-12-01 10:00:00.000000Z])
    |> increment(:moves, 2)
    |> add_relationship(:parts, lamp)
    |> DB.update!()

    DB.delete!(rug)

    component
  end

  defp create_parcel(values) do
    [status: :packed]
    |> Keyword.merge(values)
    |> Parcel.new()
    |> DB.create!()
  end

  defp parcels_query do
    sort(Parcel, label)
  end
end
