defmodule HologramFeatureTests.DeleteConflictPage do
  use Hologram.Page
  use Hologram.DB

  alias HologramFeatureTests.Entities.Album
  alias HologramFeatureTests.Entities.Track

  route "/delete-conflict"

  layout HologramFeatureTests.Components.DefaultLayout

  state :albums, :string

  def init(_params, component, _server) do
    put_state(component, :albums, "unread")
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="add_track"> Add a track </button>
      <button $click="delete_album"> Delete the album </button>
      <button $click="delete_track"> Delete the first track </button>
      <button $click="rename_track"> Rename the first track </button>
      <button $click="show_albums"> Show the albums </button>
    </p>
    <p>
      Albums: <strong id="albums"><code>{@albums}</code></strong>
    </p>
    """
  end

  # Every write runs in the BROWSER, so one held while offline carries the place the browser's copy
  # stood at when it was made.
  def action(:add_track, _params, component) do
    album = read_album()

    %{album_id: album.id, title: "t3"}
    |> Track.new()
    |> DB.create!()

    component
  end

  # The tracks go first, so the album has no track left pointing at it in this browser's copy.
  def action(:delete_album, _params, component) do
    Track
    |> DB.read()
    |> Enum.each(&DB.delete!/1)

    DB.delete!(read_album())

    component
  end

  def action(:delete_track, _params, component) do
    Track
    |> filter(title: "t1")
    |> one()
    |> DB.read()
    |> DB.delete!()

    component
  end

  def action(:rename_track, _params, component) do
    Track
    |> filter(title: "t1")
    |> one()
    |> DB.read()
    |> put_attribute(:title, "t1 edited")
    |> DB.update!()

    component
  end

  # Reads the browser's own database: each album with its tracks.
  def action(:show_albums, _params, component) do
    tracks =
      Track
      |> sort(title)
      |> DB.read()

    albums =
      Album
      |> sort(name)
      |> DB.read()
      |> Enum.map_join("; ", fn album ->
        titles =
          tracks
          |> Enum.filter(&(&1.album_id == album.id))
          |> Enum.map_join(", ", & &1.title)

        "#{album.name}(#{titles})"
      end)

    put_state(component, :albums, albums)
  end

  defp read_album do
    Album
    |> filter(name: "a")
    |> one()
    |> DB.read()
  end
end
