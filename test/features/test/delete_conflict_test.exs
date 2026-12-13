defmodule HologramFeatureTests.DeleteConflictTest do
  # async: false - each test truncates the shared tables.
  use HologramFeatureTests.TestCase, async: false

  alias Hologram.DB
  alias Hologram.Query.Stage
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

  # The browser deletes a track while its writes are held, and the server sets a column of it the
  # browser never gets meanwhile, so the server drops that delete and nothing the browser holds
  # shows the track again. The browser's place in the log passes the dropped batch before the
  # batch's answer comes, so the track is still hidden there when it deletes the album. The album
  # delete is blocked only by the track whose delete lost, which the browser never saw come back,
  # so it loses too instead of being refused.
  feature "a delete blocked by an entity whose delete lost loses too when a frame passes before that answer",
          %{album: album, session: session} do
    create_track(album, "t1")
    await_log_settled()

    session =
      session
      |> open_page("a(t1)")
      |> hold_write_requests_and_answers()
      |> click(button("Delete the first track"))
      |> await_pending_writes(1)
      |> await_local_read("Show the albums", "albums", "a()")

    # The browser's delete is stamped from a clock that counts milliseconds, so the edit is made a
    # little later.
    Process.sleep(2)

    Track
    |> DB.read()
    |> hd()
    |> Stage.put_attribute(:tag, "kept")
    |> DB.update!()

    # The edit's frame reaches the browser first, and it carries nothing of the column.
    create_album("m")
    await_local_read(session, "Show the albums", "albums", "a(); m()")

    replica_id = script_result(session, "return globalThis.Hologram.replicaId;")

    release_write_requests(session)
    await_confirmed_batch(replica_id)

    # The browser's place moves past the dropped batch while its answer is still held. A live frame
    # claims the place its round was read from, below its own change, so it takes the frame of a
    # second album, made once the first one shows, to claim the first one's place.
    create_album("b")
    await_local_read(session, "Show the albums", "albums", "a(); b(); m()")

    create_album("c")
    await_local_read(session, "Show the albums", "albums", "a(); b(); c(); m()")

    # The track is hidden, so the action deletes the album only. Its batch waits behind the held
    # one.
    session
    |> click(button("Delete the album"))
    |> await_pending_writes(2)
    |> release_write_answers()
    |> await_pending_writes(0)

    assert script_result(session, "return globalThis.Hologram.writes.rejected();") == []

    await_local_read(session, "Show the albums", "albums", "a(t1); b(); c(); m()")

    assert [%Album{name: "a"} = kept, %Album{name: "b"}, %Album{name: "c"}, %Album{name: "m"}] =
             Album
             |> DB.read()
             |> Enum.sort_by(& &1.name)

    assert [%Track{title: "t1"} = track] = DB.read(Track)
    assert track.album_id == kept.id
  end

  # Polls the server until it applied the browser's one batch.
  defp await_confirmed_batch(replica_id, attempts_left \\ 100) do
    case write_batch_rows(replica_id) do
      [%{status: "confirmed"}] ->
        :ok

      rows when attempts_left == 0 ->
        flunk("Timed out waiting for a confirmed batch, the server holds #{inspect(rows)}")

      _rows ->
        Process.sleep(50)
        await_confirmed_batch(replica_id, attempts_left - 1)
    end
  end

  defp create_album(name) do
    %{name: name}
    |> Album.new()
    |> DB.create!()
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
