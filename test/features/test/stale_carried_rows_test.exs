defmodule HologramFeatureTests.StaleCarriedRowsTest do
  # async: false - each test truncates the shared tables.
  use HologramFeatureTests.TestCase, async: false

  import Hologram.Query, only: [add_relationship: 3]

  alias Hologram.DB
  alias HologramFeatureTests.AnsweredPairsPage
  alias HologramFeatureTests.Entities.Binder
  alias HologramFeatureTests.Entities.Decal

  # A page carries the rows its render read, and a starting tab files them before it reads the
  # store. A change that lands between the two, which another tab of the browser has stored
  # meanwhile, is in the store and not on the page - and the leading tab, which heard it already,
  # posts it to nobody again. So a tab that joins has to take the stored copy over its page's.
  #
  # The second tab's runtime is held, which holds it between its page's render and its read of the
  # store. Its page bundle isn't: the runtime reads the store without it.
  setup do
    truncate_every_entity_table()

    binder =
      %{name: "main", note: "a"}
      |> Binder.new()
      |> DB.create!()

    decal =
      %{name: "red"}
      |> Decal.new()
      |> DB.create!()

    {:ok, binder: binder, decal: decal}
  end

  # How long the second tab's runtime is held, which is how long it is starting after its page was
  # rendered.
  @runtime_hold_ms 6_000

  # The first tab, up and holding the page's rows, with the runtime armed for the next tab. Armed
  # at 0 first, so the browser doesn't keep the runtime the first tab fetches.
  defp open_first_tab(session) do
    session
    |> visit("/external")
    |> simulate_slow_runtime(0)
    |> visit(AnsweredPairsPage)
    |> await_local_fill()
    |> assert_text(css("#binders"), "main(a)[]")
    |> simulate_slow_runtime(@runtime_hold_ms)
  end

  # A second tab on the same page, rendered with the rows as they are now and not started yet.
  # Answers its handle. The browser puts the new tab in front, and a tab behind gets no animation
  # frames, which the render of a synced change waits for, so the first tab goes back in front.
  defp open_second_tab(first) do
    first_handle = tab_handle(first)
    handle = open_tab_behind(first, AnsweredPairsPage)

    first
    |> focus_tab(first_handle)
    |> await_tab_behind_rendered()

    handle
  end

  # The change reached the first tab, which stored it before showing it, while the second tab was
  # still starting: what the tab shows from here on it can only have got from the store.
  defp await_first_tab_showing(first, text) do
    first
    |> assert_text(css("#binders"), text)
    |> await_durable_writes()

    refute tab_behind_started?(first)

    first
  end

  # What the store holds: the binder's record, and the seq of the place, which leads the cursor.
  defp stored_binder_and_place(session, binder) do
    script = """
    return indexedDB.databases().then((databases) => new Promise((resolve, reject) => {
      const name = databases
        .map((database) => database.name)
        .find((name) => name.startsWith("hologram."));

      const opening = indexedDB.open(name);

      opening.onerror = () => reject(opening.error);

      opening.onsuccess = () => {
        const db = opening.result;
        const transaction = db.transaction(["entities", "meta"]);

        const record = transaction
          .objectStore("entities")
          .get(["#{inspect(Binder)}", "#{binder.id}"]);

        const cursor = transaction.objectStore("meta").get("cursor");

        transaction.onerror = () => reject(transaction.error);

        transaction.oncomplete = () => {
          db.close();
          resolve(JSON.stringify([record.result, Number(cursor.result.split(".")[0])]));
        };
      };
    }));
    """

    session
    |> script_result(script)
    |> Jason.decode!()
  end

  # A frame can carry a row read later than the place it names, so the place stored with the binder
  # can be below its last change. A later frame moves the place on.
  defp await_place_past_binder(session, binder, attempts_left \\ 100)

  defp await_place_past_binder(session, binder, 0) do
    raise Wallaby.ExpectationNotMetError,
          "Timed out waiting for the stored place to reach the binder's last change, the store " <>
            "holds #{inspect(stored_binder_and_place(session, binder))}"
  end

  defp await_place_past_binder(session, binder, attempts_left) do
    [record, place] = stored_binder_and_place(session, binder)

    if record["row"]["note"] == "b" and place >= record["row"]["server_updated_seq"] do
      session
    else
      Process.sleep(50)
      await_place_past_binder(session, binder, attempts_left - 1)
    end
  end

  feature "shows a value the store holds past the page's render", %{
    binder: binder,
    session: session
  } do
    first = open_first_tab(session)
    second = open_second_tab(first)

    DB.update!(Binder, binder.id, note: "b")

    first
    |> await_first_tab_showing("main(b)[]")
    |> focus_tab(second)
    |> await_page_mount(AnsweredPairsPage)
    |> assert_text(css("#binders"), "main(b)[]")
  end

  feature "lists a member the store holds past the page's render", %{
    binder: binder,
    decal: decal,
    session: session
  } do
    first = open_first_tab(session)
    second = open_second_tab(first)

    binder
    |> add_relationship(:decals, decal.id)
    |> DB.update!()

    first
    |> await_first_tab_showing("main(a)[red]")
    |> focus_tab(second)
    |> await_page_mount(AnsweredPairsPage)
    |> assert_text(css("#binders"), "main(a)[red]")
  end

  # A leading tab greets the server from the stored place, and is sent only what moved after it. So
  # the decal's change, which moves the place past the binder's, leaves the second tab nothing but the
  # store to get the binder's change from, and the point its page's render read at says to take it.
  #
  # The first tab goes to a page in no group rather than closing, so it can tell that no tab leads
  # anymore. The second one hasn't asked for the lead by then, so it gets it as it joins.
  feature "shows a value the store holds past the page's render in a tab that leads", %{
    binder: binder,
    decal: decal,
    session: session
  } do
    first = open_first_tab(session)
    second = open_second_tab(first)

    DB.update!(Binder, binder.id, note: "b")

    await_first_tab_showing(first, "main(b)[]")

    DB.update!(Decal, decal.id, name: "blue")

    await_place_past_binder(first, binder)

    refute tab_behind_started?(first)

    first
    |> visit("/external")
    |> await_leader_locks(:held, 0)
    |> focus_tab(second)
    |> await_page_mount(AnsweredPairsPage)
    |> assert_text(css("#binders"), "main(b)[]")
    |> await_script("return globalThis.Hologram.durability.leader();")
  end

  # What the page's copy does once kept: the next frame writing the row stores it whole, so the
  # change it lacks is lost from the store as well. The second tab mounts, and restores the store
  # right after, before the first one closes, so it joined as a follower.
  #
  # The leading tab's catch-up must not bring the binder whole, which would hide the loss. So the
  # first decal change moves the stored place past the binder's change, and the second, once shown,
  # says the catch-up is over and the binder's next change comes as a frame of its own.
  feature "stores a later change beside the one the page's render missed", %{
    binder: binder,
    decal: decal,
    session: session
  } do
    first = open_first_tab(session)
    first_handle = tab_handle(first)
    second = open_second_tab(first)

    DB.update!(Binder, binder.id, note: "b")

    await_first_tab_showing(first, "main(b)[]")

    DB.update!(Decal, decal.id, name: "blue")

    await_place_past_binder(first, binder)

    refute tab_behind_started?(first)

    leading =
      first
      |> focus_tab(second)
      |> await_page_mount(AnsweredPairsPage)
      |> focus_tab(first_handle)
      |> close_tab(second)
      |> await_script("return globalThis.Hologram.durability.leader();")

    DB.update!(Decal, decal.id, name: "green")

    assert_text(leading, css("#decals"), ~r/^green$/)

    DB.update!(Binder, binder.id, name: "top")

    [record, _place] =
      leading
      |> assert_text(css("#binders"), ~r/^top\(/)
      |> await_durable_writes()
      |> stored_binder_and_place(binder)

    assert %{"name" => "top", "note" => "b"} = record["row"]
  end
end
