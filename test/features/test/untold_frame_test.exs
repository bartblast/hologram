defmodule HologramFeatureTests.UntoldFrameTest do
  # async: false - each test truncates the shared tables.
  use HologramFeatureTests.TestCase, async: false

  import Hologram.DB.EntityOperations, only: [update: 3]

  alias Hologram.DB
  alias HologramFeatureTests.Entities.Document
  alias HologramFeatureTests.Entities.Folder
  alias HologramFeatureTests.SyncPage

  # A leading tab stores a frame before it tells the other tabs of it, so one that closes between
  # the two leaves the store with rows no other tab heard of. A frame that names no place, like the
  # earlier frames of a batch, leaves the stored place standing as well, so the place can't tell the
  # store from what the other tabs hold.
  setup do
    truncate_every_entity_table()

    :ok
  end

  # Stands in for a leading tab whose every frame from here on names no place and is told to nobody:
  # the rows are stored, the stored place stays, and no other tab hears of them.
  defp store_frames_untold(session) do
    execute_script(session, """
    const put = IDBObjectStore.prototype.put;

    IDBObjectStore.prototype.put = function (value, key) {
      return this.name === "meta" && ["cursor", "finalSeq"].includes(key)
        ? this.get(key)
        : put.call(this, value, key);
    };

    const post = BroadcastChannel.prototype.postMessage;

    BroadcastChannel.prototype.postMessage = function (message) {
      if (!["frame", "state"].includes(message?.kind)) {
        post.call(this, message);
      }
    };
    """)
  end

  # Stands in for the tab closing before its next frame is stored. What it shows still moves on.
  defp drop_row_writes(session) do
    execute_script(session, """
    const put = IDBObjectStore.prototype.put;

    IDBObjectStore.prototype.put = function (value, key) {
      if (this.name === "entities") {
        return this.get([value.type, value.id]);
      }

      return this.name === "meta" ? this.get(key) : put.call(this, value, key);
    };

    const original = IDBObjectStore.prototype.delete;

    IDBObjectStore.prototype.delete = function (key) {
      return ["entities", "meta"].includes(this.name)
        ? this.get(key)
        : original.call(this, key);
    };
    """)
  end

  defp place(session) do
    script_result(session, "return globalThis.Hologram.durability.cursor();")
  end

  # What the store holds: the titles of its documents, the names of its folders and its place.
  defp stored(session) do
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
        const records = transaction.objectStore("entities").getAll();
        const cursor = transaction.objectStore("meta").get("cursor");

        transaction.onerror = () => reject(transaction.error);

        transaction.oncomplete = () => {
          const rows = (type) =>
            records.result.filter((record) => record.type === type).map((record) => record.row);

          db.close();

          resolve(JSON.stringify({
            documents: rows("#{inspect(Document)}").map((row) => row.title),
            folders: rows("#{inspect(Folder)}").map((row) => row.name).sort(),
            place: cursor.result ?? null,
          }));
        };
      };
    }));
    """

    session
    |> script_result(script)
    |> Jason.decode!()
  end

  # The document is readable only through its folder: it isn't public, and nobody holds a role on
  # it. The tab that takes the lead asks the server for what followed the place it holds, and by
  # then its user reads neither the document nor the folder, so nothing the server sends names the
  # document to a tab that never held it. Only the tab itself can take it out of the store.
  feature "drops a row the tab that led stored and told nobody of", %{session: session} do
    folder =
      %{name: "shut_folder", public: true}
      |> Folder.new()
      |> DB.create!()

    %{name: "kept_folder", public: true}
    |> Folder.new()
    |> DB.create!()

    await_log_settled()

    leading =
      session
      |> visit(SyncPage)
      |> await_local_fill()
      |> await_local_read("Read folder locally", "local_folder", "kept_folder")

    first = tab_handle(leading)

    assert leader?(leading)

    following =
      leading
      |> open_tab(SyncPage)
      |> await_local_fill()
      |> await_local_read("Read folder locally", "local_folder", "kept_folder")

    second = tab_handle(following)

    refute leader?(following)

    following
    |> focus_tab(first)
    |> await_durable_writes()
    |> store_frames_untold()

    %{"place" => stored_place} = stored(leading)

    assert stored_place != nil

    focus_tab(leading, second)

    assert place(following) == stored_place

    focus_tab(following, first)

    %{folder_id: folder.id, public: false, title: "points_at_the_folder"}
    |> Document.new()
    |> DB.create!()

    leading
    |> await_local_read("Read the document's folder locally", "local_document_folder", "linked")
    |> await_durable_writes()

    assert %{"documents" => ["points_at_the_folder"], "place" => ^stored_place} = stored(leading)

    drop_row_writes(leading)

    update(Folder, folder.id, %{public: false})

    leading
    |> await_local_read("Read the document's folder locally", "local_document_folder", "missing")
    |> await_durable_writes()

    assert %{"documents" => ["points_at_the_folder"], "place" => ^stored_place} = stored(leading)

    survivor =
      leading
      |> close_tab(second)
      |> await_leader()

    %{name: "kept_folder", public: true}
    |> Folder.new()
    |> DB.create!()

    survivor
    |> await_local_read("Read folder locally", "local_folder", "kept_folder,kept_folder")
    |> await_durable_writes()

    assert %{"documents" => [], "folders" => ["kept_folder", "kept_folder"]} = stored(survivor)

    survivor
    |> mark_document()
    |> reload()
    |> wait_for_unmarked_document()
    |> await_local_fill()
    |> click(button("Read folder locally"))
    |> assert_text(css("#local_folder"), "kept_folder,kept_folder")
    |> click(button("Read the document's folder locally"))
    |> assert_text(css("#local_document_folder"), "missing")
  end
end
