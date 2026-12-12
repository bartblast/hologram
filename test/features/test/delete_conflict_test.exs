defmodule HologramFeatureTests.DeleteConflictTest do
  # async: false - each test truncates the shared tables.
  use HologramFeatureTests.TestCase, async: false

  alias Hologram.DB
  alias HologramFeatureTests.DeleteConflictPage
  alias HologramFeatureTests.Entities.Album
  alias HologramFeatureTests.Entities.Track

  setup do
    truncate_every_entity_table()

    album =
      %{name: "a"}
      |> Album.new()
      |> DB.create!()

    {:ok, album: album}
  end

  # The first browser deletes the album and its tracks while its writes are held, the second one
  # edits a track meanwhile, then the held batch reaches the server. The edited track is newer than
  # the delete, so it stays, and so does the album it points at, which the first browser never saw
  # it pointing at after the edit. The other track goes, and the batch isn't refused.
  @sessions 2
  feature "a delete loses to an entity edited after the deleter's copy",
          %{album: album, sessions: [session_1, session_2]} do
    create_track(album, "t1")
    create_track(album, "t2")
    await_log_settled()

    session_1 = open_page(session_1, "a(t1, t2)")
    session_2 = open_page(session_2, "a(t1, t2)")

    session_1
    |> hold_write_requests()
    |> click(button("Delete the album"))
    |> await_pending_writes(1)

    # The browser's delete is stamped from a clock that counts milliseconds, so the edit is made a
    # little later.
    Process.sleep(2)

    session_2
    |> click(button("Rename the first track"))
    |> await_pending_writes(0)

    session_1
    |> release_writes()
    |> await_pending_writes(0)
    |> await_local_read("Show the albums", "albums", "a(t1 edited)")

    await_local_read(session_2, "Show the albums", "albums", "a(t1 edited)")

    assert [%Album{name: "a"}] = DB.read(Album)
    assert [%Track{title: "t1 edited"}] = DB.read(Track)
  end

  # The second browser adds a track to the album while its writes are held, the first one deletes
  # the album meanwhile, then the held batch reaches the server. The album was deleted after the
  # second browser's copy, so the track brings it back.
  @sessions 2
  feature "a write pointing at an entity deleted after the writer's copy brings it back",
          %{sessions: [session_1, session_2]} do
    await_log_settled()

    session_1 = open_page(session_1, "a()")
    session_2 = open_page(session_2, "a()")

    session_2
    |> hold_write_requests()
    |> click(button("Add a track"))
    |> await_pending_writes(1)

    session_1
    |> click(button("Delete the album"))
    |> await_pending_writes(0)

    assert DB.read(Album) == []

    session_2
    |> release_writes()
    |> await_pending_writes(0)
    |> await_local_read("Show the albums", "albums", "a(t3)")

    await_local_read(session_1, "Show the albums", "albums", "a(t3)")

    assert [%Album{name: "a"} = restored] = DB.read(Album)
    assert [%Track{title: "t3"} = track] = DB.read(Track)
    assert track.album_id == restored.id
  end

  defp create_track(album, title) do
    %{album_id: album.id, title: title}
    |> Track.new()
    |> DB.create!()
  end

  defp open_page(session, shown) do
    session
    |> visit(DeleteConflictPage)
    |> await_local_fill()
    |> await_local_read("Show the albums", "albums", shown)
  end
end
