defmodule HologramClusterTests.RecordingHelpers do
  @moduledoc """
  What test/recorder_test.exs reads from the browser and the database.

  This file and the recorder are copied into released versions, to record those too. So they may
  only use what the test support and the library of v0.13.0 already have.
  """

  use Hologram.DB

  alias HologramClusterTests.Entities.Parcel

  @poll_interval 50

  # openDatabase() gives null for a database that got deleted after it was listed, since opening it
  # would otherwise create it again.
  @database_functions """
  const result = (request) =>
    new Promise((resolve, reject) => {
      request.onsuccess = () => resolve(request.result);
      request.onerror = () => reject(request.error);
    });

  const openDatabase = async (name) => {
    const request = indexedDB.open(name);
    let isMissing = false;

    request.onupgradeneeded = () => {
      isMissing = true;
      request.transaction.abort();
    };

    try {
      return await result(request);
    } catch (error) {
      if (isMissing) return null;
      throw error;
    }
  };

  const mapDatabases = async (fun) => {
    const results = [];

    for (const {name} of await indexedDB.databases()) {
      const db = await openDatabase(name);
      if (db === null) continue;

      try {
        results.push([name, await fun(db)]);
      } finally {
        db.close();
      }
    }

    return results;
  };
  """

  # A value JSON can't hold as it is fails the dump, or the recording would silently differ from
  # what the browser had.
  @dump_script """
  #{@database_functions}

  const assertPlain = (value) => {
    if (value === null || ["boolean", "string"].includes(typeof value)) return;
    if (Number.isFinite(value) && !Object.is(value, -0)) return;

    const isPlain =
      Array.isArray(value) ||
      (typeof value === "object" &&
        Object.getPrototypeOf(value) === Object.prototype);

    if (!isPlain) throw new Error(`JSON can't hold ${String(value)}`);

    Object.values(value).forEach(assertPlain);
  };

  const databases = await mapDatabases(async (db) => {
    const stores = {};

    for (const name of db.objectStoreNames) {
      const store = db.transaction(name).objectStore(name);

      const [keys, values] = await Promise.all([
        result(store.getAllKeys()),
        result(store.getAll()),
      ]);

      stores[name] = {keyPath: store.keyPath, keys, values};
    }

    assertPlain(stores);

    return {stores, version: db.version};
  });

  return JSON.stringify(Object.fromEntries(databases));
  """

  @queued_count_script """
  #{@database_functions}

  const counts = await mapDatabases((db) =>
    db.objectStoreNames.contains("queue")
      ? result(db.transaction("queue").objectStore("queue").count())
      : 0,
  );

  return counts.reduce((sum, [_name, count]) => sum + count, 0);
  """

  @doc """
  Runs the body of an async JavaScript function in the session's page and returns what it returns.

  Raises when the script throws.
  """
  @spec async_script_result(Wallaby.Session.t(), String.t()) :: any
  def async_script_result(session, script) do
    async_script = """
    const done = arguments[arguments.length - 1];

    (async () => {
      #{script}
    })().then(
      (value) => done({value}),
      (error) => done({error: String(error)}),
    );
    """

    case session.driver.execute_script_async(session, async_script) do
      {:ok, %{"error" => error}} -> raise "the script failed: #{error}"
      {:ok, result} -> result["value"]
    end
  end

  @doc """
  Blocks until the function returns the expected value, and raises when it doesn't in about a
  minute.
  """
  @spec await_value(any, (-> any), non_neg_integer) :: :ok
  def await_value(expected, fun, attempts_left \\ 1_200) do
    case fun.() do
      ^expected ->
        :ok

      value when attempts_left == 0 ->
        raise "timed out waiting for #{inspect(expected)}, the last value was #{inspect(value)}"

      _value ->
        Process.sleep(@poll_interval)
        await_value(expected, fun, attempts_left - 1)
    end
  end

  @doc """
  Returns every IndexedDB database of the page's origin by its name: the version, and each store's
  key path, keys and values.
  """
  @spec dump_databases(Wallaby.Session.t()) :: %{String.t() => map}
  def dump_databases(session) do
    session
    |> async_script_result(@dump_script)
    |> Jason.decode!()
  end

  @doc """
  Returns how many batches wait in the queues of all the IndexedDB databases of the page's origin.
  """
  @spec queued_count(Wallaby.Session.t()) :: non_neg_integer
  def queued_count(session) do
    async_script_result(session, @queued_count_script)
  end

  @doc """
  Returns the stored parcels, sorted by label, with the labels of the parcels they're related to.

  It reads the database of the node it runs on, so call it on a peer.
  """
  @spec stored_parcels() :: [%{atom => any}]
  def stored_parcels do
    parcels =
      Parcel
      |> sort(label)
      |> include([box, parts])
      |> DB.read()

    Enum.map(parcels, fn parcel ->
      %{
        box: parcel.box && parcel.box.label,
        label: parcel.label,
        moves: parcel.moves,
        parts: Enum.map(parcel.parts, & &1.label),
        sent_at: parcel.sent_at,
        status: parcel.status
      }
    end)
  end
end
