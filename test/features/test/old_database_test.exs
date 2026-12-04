defmodule HologramFeatureTests.OldDatabaseTest do
  # async: false - each test truncates the shared table.
  use HologramFeatureTests.TestCase, async: false

  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias HologramFeatureTests.Entities.Todo
  alias HologramFeatureTests.WriteQueuePage

  # What a page load does with the database an older bundle left in this browser: it sends the
  # writes queued there, and deletes it once nothing is left in it and no tab has it open.
  #
  # One bundle is all there is here, so the old database is made by hand: the page's own one is
  # copied under another sync protocol, with an earlier opening time, and the page's own queue is
  # emptied. The write's request is held until the reload takes it, so what reaches the server
  # afterwards came out of the copy.
  setup do
    table = ~s("hologram_data"."#{Mapper.table_name(Todo)}")

    {:ok, _result} = Connection.query("TRUNCATE #{table}", [])

    :ok
  end

  # The browser reports a window when it feels like it, so this waits for it to be there.
  defp await_other_tab(session, handle, attempts_left \\ 100) do
    case window_handles(session) -- [handle] do
      [other] ->
        other

      [] when attempts_left > 0 ->
        Process.sleep(50)
        await_other_tab(session, handle, attempts_left - 1)
    end
  end

  # Waits for what the script awaits, which `script_result/2` doesn't.
  defp async_script_result(session, script) do
    async_script = """
    const done = arguments[arguments.length - 1];

    (async () => {
      #{script}
    })().then(done, (error) => done(`failed: ${error}`));
    """

    {:ok, value} = session.driver.execute_script_async(session, async_script)

    value
  end

  # Counts the deletes this page gives up since a tab has the database open, from here on.
  defp count_refused_deletes(session, name) do
    execute_script(
      session,
      """
      const name = arguments[0];
      const request = navigator.locks.request.bind(navigator.locks);

      globalThis.__refusedDeletes = 0;

      navigator.locks.request = (lockName, options, callback) =>
        request(lockName, options, (lock) => {
          if (lockName === `${name}.open` && lock === null) {
            globalThis.__refusedDeletes += 1;
          }

          return callback(lock);
        });
      """,
      [name]
    )
  end

  defp database_listed?(session, name) do
    result =
      async_script_result(
        session,
        "return (await indexedDB.databases()).some((database) => database.name === '#{name}');"
      )

    assert is_boolean(result), "Expected the databases to be listed, got: #{inspect(result)}"

    result
  end

  defp await_no_database(session, name, attempts_left \\ 100) do
    cond do
      database_listed?(session, name) == false ->
        session

      attempts_left == 0 ->
        flunk("Timed out waiting for #{name} to be deleted")

      true ->
        Process.sleep(50)
        await_no_database(session, name, attempts_left - 1)
    end
  end

  # What a tab of the old bundle does while it has its database open.
  defp hold_open_lock(session, name) do
    "granted" =
      async_script_result(session, """
      return new Promise((resolve) => {
        navigator.locks.request("#{name}.open", {mode: "shared"}, () => {
          resolve("granted");

          return new Promise(() => {});
        });
      });
      """)

    session
  end

  # Moves what the page queued into a database of an older bundle, and returns that one's name.
  defp move_queue_to_old_database(session) do
    "hologram." <> _rest =
      async_script_result(session, """
      const result = (request) =>
        new Promise((resolve, reject) => {
          request.onsuccess = () => resolve(request.result);
          request.onerror = () => reject(request.error);
        });

      const completion = (transaction) =>
        new Promise((resolve, reject) => {
          transaction.oncomplete = resolve;
          transaction.onabort = () => reject(transaction.error);
        });

      const [{name: ownName}] = (await indexedDB.databases()).filter(({name}) =>
        name.startsWith("hologram."),
      );

      // No bundle speaks protocol 0, so nothing else opens a database of this name.
      const [prefix, layout, , dataModelDigest] = ownName.split(".");
      const oldName = `${prefix}.${layout}.0.${dataModelDigest}`;

      const own = await result(indexedDB.open(ownName));
      const storeNames = [...own.objectStoreNames];
      const reading = own.transaction(storeNames, "readonly");

      const stores = await Promise.all(
        storeNames.map(async (storeName) => {
          const store = reading.objectStore(storeName);

          const [keys, values] = await Promise.all([
            result(store.getAllKeys()),
            result(store.getAll()),
          ]);

          return {keyPath: store.keyPath, keys, storeName, values};
        }),
      );

      const opening = indexedDB.open(oldName, own.version);

      opening.onupgradeneeded = () => {
        for (const {keyPath, storeName} of stores) {
          opening.result.createObjectStore(storeName, {keyPath});
        }
      };

      const old = await result(opening);
      const writing = old.transaction(storeNames, "readwrite");

      for (const {keyPath, keys, storeName, values} of stores) {
        values.forEach((value, index) =>
          writing
            .objectStore(storeName)
            .put(value, ...(keyPath === null ? [keys[index]] : [])),
        );
      }

      writing.objectStore("meta").put(1, "openedAt");

      await completion(writing);

      const clearing = own.transaction(["queue"], "readwrite");

      clearing.objectStore("queue").clear();

      await completion(clearing);

      old.close();
      own.close();

      return oldName;
      """)
  end

  defp open_external_tab(session) do
    handle = tab_handle(session)

    execute_script(session, "window.open('/external');")

    session
    |> focus_tab(await_other_tab(session, handle))
    |> await_script(
      # The tab starts on about:blank, whose document is complete too.
      "return location.pathname === '/external' && document.readyState === 'complete';"
    )
  end

  defp reconnect(session) do
    session
    |> current_instance_id()
    |> simulate_sse_disconnect()

    session
  end

  defp visit_and_queue_write(session) do
    session
    |> visit(WriteQueuePage)
    |> await_local_fill()
    |> hold_mutation_requests()
    |> click(button("Create alpha"))
    |> assert_text(css("#todos"), "alpha 0")
    |> await_pending_writes(1)
    |> await_durable_writes()
  end

  defp reload_page(session) do
    session
    |> mark_document()
    |> reload()
    |> wait_for_unmarked_document()
    |> assert_page(WriteQueuePage)
  end

  feature "sends the writes queued in an old database and deletes it", %{session: session} do
    visit_and_queue_write(session)

    replica_id = script_result(session, "return globalThis.Hologram.durability.replicaId();")
    name = move_queue_to_old_database(session)

    assert database_listed?(session, name)
    assert DB.read(Todo) == []

    reload_page(session)

    assert [%Todo{title: "alpha"}] = await_server_todos(1)

    # Nothing of it was in the page's own queue, and it went out as the old bundle would send it.
    assert_script_result(session, "return globalThis.Hologram.durability.storedBatches();", 0)
    assert [%{seq: 1, result: %{"status" => "confirmed"}}] = mutation_record_rows(replica_id)

    session
    |> await_no_database(name)
    |> assert_text(css("#todos"), "alpha 0")
  end

  feature "keeps an old database until no tab has it open", %{session: session} do
    visit_and_queue_write(session)

    name = move_queue_to_old_database(session)
    page = tab_handle(session)

    other =
      session
      |> open_external_tab()
      |> hold_open_lock(name)
      |> tab_handle()

    session
    |> focus_tab(page)
    |> reload_page()

    # The tab holding the database open leads no group, so it doesn't send the write.
    assert [%Todo{title: "alpha"}] = await_server_todos(1)

    # The stream opening wakes the sender, which finds the queue empty and tries the delete.
    session
    |> count_refused_deletes(name)
    |> reconnect()
    |> await_script("return globalThis.__refusedDeletes > 0;")

    assert database_listed?(session, name)

    session
    |> focus_tab(other)
    |> close_tab(page)
    |> reconnect()
    |> await_no_database(name)
  end
end
