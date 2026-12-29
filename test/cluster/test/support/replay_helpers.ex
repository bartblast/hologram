defmodule HologramClusterTests.ReplayHelpers do
  @moduledoc """
  Puts a recording from recordings/ back, in the browser and in the migrations database.

  Unlike HologramClusterTests.RecordingHelpers, it isn't copied into released versions.
  """

  import HologramClusterTests.MigrationHelpers
  import HologramClusterTests.RecordingHelpers

  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.ModelHistory
  alias HologramClusterTests.HTTPClient
  alias Wallaby.Browser

  # The stores get the key paths they were recorded with, whatever this build's own look like.
  @restore_script """
  for (const [name, {stores, version}] of Object.entries(databases)) {
    const db = await new Promise((resolve, reject) => {
      const request = indexedDB.open(name, version);

      request.onupgradeneeded = () => {
        for (const [storeName, {keyPath}] of Object.entries(stores)) {
          request.result.createObjectStore(storeName, {keyPath});
        }
      };

      request.onsuccess = () => resolve(request.result);
      request.onerror = () => reject(request.error);
    });

    const transaction = db.transaction(Object.keys(stores), "readwrite");

    const stored = new Promise((resolve, reject) => {
      transaction.oncomplete = () => resolve();
      transaction.onabort = () => reject(transaction.error);
    });

    for (const [storeName, {keyPath, keys, values}] of Object.entries(stores)) {
      const store = transaction.objectStore(storeName);

      // A store with a key path takes no key beside the value.
      values.forEach((value, index) =>
        keyPath === null ? store.put(value, keys[index]) : store.put(value),
      );
    }

    await stored;
    db.close();
  }
  """

  @doc """
  Returns the recorded cookies as the value of a request's cookie header.
  """
  @spec cookie_header(%{String.t() => any}) :: String.t()
  def cookie_header(recording) do
    Enum.map_join(recording["cookies"], "; ", &"#{&1["name"]}=#{&1["value"]}")
  end

  @doc """
  Returns the names of the IndexedDB databases of the page's origin.

  It opens none of them, so it doesn't hold up a delete.
  """
  @spec database_names(Wallaby.Session.t()) :: [String.t()]
  def database_names(session) do
    async_script_result(session, """
    const databases = await indexedDB.databases();

    return databases.map(({name}) => name);
    """)
  end

  @doc """
  Returns the replica id and the number each write batch was recorded under, by the number.
  """
  @spec landed_batches() :: [{String.t(), pos_integer}]
  def landed_batches do
    statement = """
    SELECT "replica_id", "seq" FROM "hologram_system"."write_batch" ORDER BY "seq"
    """

    with_migrations_db(fn ->
      {:ok, %{rows: rows}} = Connection.query(statement)

      Enum.map(rows, fn [replica_id, seq] -> {Codec.decode(replica_id, :uuid), seq} end)
    end)
  end

  @doc """
  Leaves the migrations database as the release the history was recorded from had it: the files up to
  its last version applied, each row with the digest, the time and the Hologram version recorded for
  it.

  The digests are never worked out again, since the current code can give another one than the
  release did, and it's the release's that its tabs send.
  """
  @spec plant_history!([%{String.t() => String.t()}]) :: :ok
  def plant_history!(history) do
    count = length(history)
    current_versions = Enum.map(migrations(), & &1.version)

    if Enum.map(history, & &1["version"]) != Enum.take(current_versions, count) do
      raise "the recorded migrations aren't the first ones of app/migrations: a migration was " <>
              "added before the last recorded one, or one of them was removed. Give the " <>
              "migration that no recording holds a later version than every existing one"
    end

    plant_applied_prefix!(count)

    with_migrations_db(fn -> Enum.each(history, &put_recorded_facts!/1) end)
  end

  @doc """
  Sends the recorded POST request to the given base URL, byte for byte, with the recorded headers and
  cookies, and returns the response.
  """
  @spec post_recorded(String.t(), %{String.t() => any}, %{String.t() => any}) :: %{
          body: String.t(),
          headers: [{String.t(), String.t()}],
          status: pos_integer
        }
  def post_recorded(base_url, recording, request) do
    headers = [{"cookie", cookie_header(recording)} | Map.to_list(request["headers"])]

    HTTPClient.post(base_url <> request["url"], request["body"], headers)
  end

  @doc """
  Gives the session's browser the recorded cookies and IndexedDB databases.

  Leaves it on a page of the same origin that runs no Hologram code, so nothing reads them before
  the next visit.
  """
  @spec restore_browser(Wallaby.Session.t(), %{String.t() => any}) :: Wallaby.Session.t()
  def restore_browser(session, recording) do
    Browser.visit(session, "/external")

    Enum.each(recording["cookies"], fn cookie ->
      Browser.set_cookie(session, cookie["name"], cookie["value"],
        httpOnly: cookie["httpOnly"],
        path: cookie["path"],
        secure: cookie["secure"]
      )
    end)

    async_script_result(session, """
    const databases = #{Jason.encode!(recording["databases"])};

    #{@restore_script}
    """)

    session
  end

  defp put_recorded_facts!(row) do
    statement = """
    UPDATE "hologram_system"."migration"
    SET "applied_at" = $2, "data_model_digest" = $3, "hologram_version" = $4
    WHERE "version" = $1
    """

    {:ok, applied_at, 0} = DateTime.from_iso8601(row["applied_at"])

    params = [
      ModelHistory.encode_version(row["version"]),
      applied_at,
      ModelHistory.encode_digest(row["data_model_digest"]),
      row["hologram_version"]
    ]

    {:ok, %{num_rows: 1}} = Connection.query(statement, params)
  end
end
