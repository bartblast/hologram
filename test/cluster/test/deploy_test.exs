defmodule HologramClusterTests.DeployTest do
  # async: false - the scenario owns the whole migrations database, and the peers it boots.
  use HologramClusterTests.TestCase, async: false

  import HologramClusterTests.MigrationHelpers

  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias HologramClusterTests.ContactsPage
  alias HologramClusterTests.Entities.Contact

  # The proxy logs an error for each request it gets while no peer runs, which is expected here.
  @moduletag :capture_log

  # Two production peers boot one after another, which can take long on a loaded runner.
  @moduletag timeout: 240_000

  @poll_interval 50

  # The app as it's after the deploy (see app_paths/0 in mix.exs), built from a copy of this run's
  # build, so that the deps aren't compiled again. The copy is beside the original, since the links
  # in a build are relative.
  setup_all do
    build_path = Mix.Project.build_path()
    next_build_path = build_path <> "_next"

    # A run that got killed leaves its folder behind.
    File.rm_rf!(next_build_path)
    on_exit(fn -> File.rm_rf!(next_build_path) end)

    File.cp_r!(build_path, next_build_path)

    # Without HOLOGRAM_START the test env builds no JavaScript bundles.
    {output, status} =
      System.cmd("mix", ["compile", "--warnings-as-errors"],
        env: [
          {"HOLOGRAM_START", "1"},
          {"MIX_BUILD_PATH", next_build_path},
          {"MIX_ENV", "test"},
          {"NEXT_BUILD", "1"}
        ],
        stderr_to_stdout: true
      )

    assert status == 0, "The build of the newer version failed:\n#{output}"

    %{next_build_path: next_build_path}
  end

  setup do
    reset_migrations_database!()

    :ok
  end

  # Waits for what the script awaits.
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

  # Polls until the function returns the expected value.
  defp await_value(expected, fun, attempts_left \\ 400) do
    case fun.() do
      ^expected ->
        :ok

      value when attempts_left == 0 ->
        flunk("Timed out waiting for #{inspect(expected)}, the last value was #{inspect(value)}")

      _value ->
        Process.sleep(@poll_interval)
        await_value(expected, fun, attempts_left - 1)
    end
  end

  defp database_names(session) do
    names =
      async_script_result(session, """
      const databases = await indexedDB.databases();

      return databases.map(({name}) => name).filter((name) => name.startsWith("hologram."));
      """)

    assert is_list(names), "Expected the databases to be listed, got: #{inspect(names)}"

    names
  end

  # How many batches wait in the queue of the given database.
  defp queued_count(session, database_name) do
    async_script_result(session, """
    const result = (request) =>
      new Promise((resolve, reject) => {
        request.onsuccess = () => resolve(request.result);
        request.onerror = () => reject(request.error);
      });

    const db = await result(indexedDB.open("#{database_name}"));

    try {
      return await result(db.transaction("queue").objectStore("queue").count());
    } finally {
      db.close();
    }
    """)
  end

  # Routes the page's own request to the deployed port the agent holds, and the rest to the one that
  # served the last page. A page's first request after its document is for a script, and by then the
  # tab has left the page before it, so a page never reaches the peer deployed after it.
  defp route_by_page(session, ports) do
    put_routing_policy(session, fn %{path: path}, _cluster_facts ->
      Agent.get_and_update(ports, &route_path(path, &1))
    end)
  end

  defp route_path("/contacts", %{deployed: deployed} = ports), do: {deployed, ports}

  defp route_path(path, %{deployed: deployed, serving: serving} = ports) do
    if String.ends_with?(path, ".js"),
      do: {deployed, %{ports | serving: deployed}},
      else: {serving, ports}
  end

  defp stored_display_names do
    statement = ~s(SELECT "display_name" FROM "hologram_data"."#{Mapper.table_name(Contact)}")

    with_migrations_db(fn ->
      {:ok, %{rows: rows}} = Connection.query(statement)

      Enum.map(rows, fn [display_name] -> display_name end)
    end)
  end

  feature "a write an old page queued lands after a deploy, sent by a page of the new version", %{
    next_build_path: next_build_path,
    session: session
  } do
    old_peer = start_migration_peer(1)

    ports =
      start_supervised!({Agent, fn -> %{deployed: old_peer.port, serving: old_peer.port} end})

    start_supervised!({Proxy, upstreams: [old_peer.port]})

    session
    |> route_by_page(ports)
    |> visit(ContactsPage)

    await_value(1, fn -> length(database_names(session)) end)
    [old_database] = database_names(session)

    stop_peer(old_peer)

    session
    |> click(button("Add contact"))
    |> assert_text(css("#contacts"), "Ann Lee")

    await_value(1, fn -> queued_count(session, old_database) end)

    new_peer = start_migration_peer(2, build_path: next_build_path)
    Agent.update(ports, &%{&1 | deployed: new_peer.port})

    # The old page can't have sent it, since nothing it requests reaches the new peer.
    assert stored_display_names() == []

    session
    |> visit(ContactsPage)
    |> assert_text(css("#contacts"), "Contact Ann Lee")

    assert stored_display_names() == ["Contact Ann Lee"]

    assert Enum.any?(
             Proxy.log(),
             &(&1.path == "/hologram/write" and &1.upstream == new_peer.port)
           )

    await_value(false, fn -> old_database in database_names(session) end)
  end
end
