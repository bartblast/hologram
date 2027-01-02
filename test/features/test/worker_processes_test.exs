defmodule HologramFeatureTests.WorkerProcessesTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.WorkerProcesses.OldCodePage
  alias HologramFeatureTests.WorkerProcesses.Page1
  alias HologramFeatureTests.WorkerProcesses.Page2
  alias HologramFeatureTests.WorkerProcessesPage

  # Takes the runtime's classes the way a page's script gets them, and gives the page the one that it picks
  # a process's slot with. The tests need two workers, also on a device with one core.
  @setup_script """
  let deps;

  globalThis.Hologram.pendingScripts.push({
    digest: "worker-processes-test",
    define: (scriptDeps) => {
      deps = scriptDeps;
    },
  });

  document.dispatchEvent(new CustomEvent("hologram:scriptLoaded"));

  const {threads, workerPool} = deps.ERTS;

  workerPool.maxSize = Math.max(workerPool.maxSize, 2);
  globalThis.workerProcessesTestThreads = threads;
  globalThis.workerProcessesTestDeps = deps;
  """

  feature "messages to a worker and back keep their order", %{session: session} do
    session
    |> visit_with_threads()
    |> click(button("Send to worker and back"))
    |> assert_text(css("#result"), inspect({50, true}))
    |> assert_spawns([[0, 1, 1]])
  end

  feature "messages between two workers keep their order", %{session: session} do
    session
    |> visit_with_threads()
    |> click(button("Send between workers"))
    |> assert_text(css("#result"), inspect({50, true}))
    |> assert_spawns([[0, 1, 1], [0, 2, 1]])
  end

  feature "a PID names the same process in every thread", %{session: session} do
    session
    |> visit_with_threads()
    |> click(button("Compare PIDs"))
    |> assert_text(css("#result"), inspect({{true, false}, {true, false}, false}))
    |> assert_spawns([[0, 1, 1], [0, 2, 1]])
  end

  feature "a link gives the exit reason across threads", %{session: session} do
    session
    |> visit_with_threads()
    |> click(button("Link"))
    |> assert_text(css("#result"), inspect([:my_reason, :my_reason, :my_reason]))
    |> assert_spawns([[0, 1, 3], [0, 2, 1]])
  end

  feature "a process ends with the one in another worker that it's linked to", %{session: session} do
    session
    |> visit_with_threads()
    |> click(button("End linked"))
    |> assert_text(css("#result"), inspect(:my_reason))
    |> assert_spawns([[0, 1, 1], [0, 2, 1]])
  end

  feature "a monitor gives the exit reason across threads, and noproc after the end", %{
    session: session
  } do
    session
    |> visit_with_threads()
    |> click(button("Monitor"))
    |> assert_text(
      css("#result"),
      inspect([{:my_reason, :noproc}, {:my_reason, :noproc}, {:my_reason, :noproc}])
    )
    |> assert_spawns([[0, 1, 3], [0, 2, 1]])
  end

  feature "the spawner hears of a process that ends at once", %{session: session} do
    session
    |> visit_with_threads()
    |> click(button("End at once"))
    |> assert_text(css("#result"), inspect({:my_linked_exit, :my_monitored_exit}))
    |> assert_spawns([[0, 1, 2]])
  end

  feature "a GenServer in a worker answers calls by PID from the page and another worker", %{
    session: session
  } do
    session
    |> visit_with_threads()
    |> click(button("Call server"))
    |> assert_text(css("#result"), inspect({41, 42}))
    |> assert_spawns([[0, 1, 1], [0, 2, 1]])
  end

  # A worker has a console object of its own, so what is recorded is what the page prints.
  feature "the page prints what a process in a worker puts", %{session: session} do
    session
    |> visit_with_threads()
    |> record_console("log")
    |> click(button("Puts"))
    |> assert_text(css("#result"), ":ok")
    |> await_script_result("return globalThis.__printed;", [["from worker"]])
    |> assert_spawns([[0, 1, 1]])
  end

  feature "a process is alive in every thread until it's killed", %{session: session} do
    session
    |> visit_with_threads()
    |> click(button("Check alive"))
    |> assert_text(css("#result"), inspect([{true, false}, {true, false}, {true, false}]))
    |> assert_spawns([[0, 1, 3], [0, 2, 1]])
  end

  feature "a template tells whether a process in a worker is alive", %{session: session} do
    session
    |> visit_with_threads()
    |> assert_text(css("#shown-alive"), "nil")
    |> click(button("Start shown process"))
    |> assert_text(css("#shown-alive"), "true")
    |> click(button("End shown process"))
    |> assert_text(css("#result"), inspect(:my_reason))
    |> assert_text(css("#shown-alive"), "false")
    |> assert_spawns([[0, 1, 1]])
  end

  feature "process info comes from the process's thread, and is nil after the end", %{
    session: session
  } do
    expected = {[messages: [:unread], trap_exit: false], nil}

    session
    |> visit_with_threads()
    |> click(button("Read info"))
    |> assert_text(css("#result"), inspect([expected, expected, expected]))
    |> assert_spawns([[0, 1, 3], [0, 2, 1]])
  end

  # The worker never gets the script of page 2, the only one with :erlang.process_info/2. The call at the
  # end shows that the function is missing there.
  feature "a worker that loaded no page with Process.info/2 gives the info of its process", %{
    session: session
  } do
    session
    |> visit_with_threads(Page1)
    |> click(button("Start process"))
    |> assert_text(css("#result"), inspect(:ok))
    |> execute_script("""
    globalThis.workerProcessesTestDeps.ERTS.workerPool.addScript = () => {};
    """)
    |> click(link("Page 2 link"))
    |> await_page_mount(Page2)
    |> click(button("Read process info"))
    |> assert_text(css("#result"), inspect(status: :waiting, trap_exit: false))
    |> assert_spawns([[0, 1, 1]])
    |> assert_script_result(
      """
      const {ERTS, Type} = globalThis.workerProcessesTestDeps;
      const args = Type.list([Type.atom("my_pid"), Type.atom("status")]);

      return ERTS.workerPool
        .call(1, Type.atom("erlang"), Type.atom("process_info"), args)
        .then(() => null, (error) => error.type);
      """,
      "UndefinedFunctionError"
    )
  end

  feature "a timer is read and cancelled from another thread", %{session: session} do
    expected = {true, true, false, false}

    session
    |> visit_with_threads()
    |> click(button("Cancel timer"))
    |> assert_text(css("#result"), inspect([expected, expected, expected]))
    |> assert_spawns([[0, 1, 3], [0, 2, 1]])
  end

  feature "a link to an ended process of another thread raises or gives an exit signal", %{
    session: session
  } do
    session
    |> visit_with_threads()
    |> click(button("Ended before linking"))
    |> assert_text(
      css("#result"),
      inspect([{:noproc, :noproc}, {:noproc, :noproc}, {:noproc, :noproc}])
    )
    |> assert_spawns([[0, 1, 3], [0, 2, 1]])
  end

  # The last value is whether the page has old code of the module, which only the worker has loaded.
  feature "a worker finds out with its own code table whether its process runs old code", %{
    session: session
  } do
    session
    |> visit_with_threads(OldCodePage)
    |> provide_compiled_module_to_workers(OldCodePage.compile_module())
    |> click(button("Check old code"))
    |> assert_text(css("#result"), inspect({false, true, true, false}))
    |> assert_spawns([[0, 1, 2]])
  end

  # Checks that the page has spawned the processes in real workers, so that no test passes because they ran
  # on the page. Each spawn is [spawner slot, home slot, count]. The ones that a slot has started itself are
  # left out, since the page's actions run in processes too.
  defp assert_spawns(session, expected_spawns) do
    expected_states =
      Enum.map(expected_spawns, fn [_spawner, home, _count] -> [home, "ready"] end)

    assert_script_result(
      session,
      """
      const {slotStates, spawnCounts} = globalThis.workerProcessesTestThreads.snapshot();
      const byHome = (a, b) => a[0] - b[0];

      return {
        spawns: [...spawnCounts]
          .sort(byHome)
          .map(([pair, count]) => [pair & 0xff, pair >>> 8, count])
          .filter(([spawner, home]) => spawner !== home),
        states: [...slotStates].sort(byHome),
      };
      """,
      %{"spawns" => expected_spawns, "states" => expected_states}
    )
  end

  # The client can't turn a BEAM file into its code yet, so the workers load a script that gives their code
  # loader the result.
  # TODO: remove it in #3297, which compiles the file on the client.
  defp provide_compiled_module_to_workers(session, beam) do
    script = """
    const blob = new Blob([#{Jason.encode!(compiled_module_script(beam))}], {
      type: "text/javascript",
    });

    globalThis.workerProcessesTestDeps.ERTS.workerPool.addScript(
      {digest: "compiled-module", path: URL.createObjectURL(blob)},
      false,
    );
    """

    execute_script(session, script)
  end

  defp visit_with_threads(session, page_module \\ WorkerProcessesPage) do
    session
    |> visit(page_module)
    |> await_page_mount(page_module)
    |> execute_script(@setup_script)
  end
end
