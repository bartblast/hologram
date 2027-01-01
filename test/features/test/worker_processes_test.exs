defmodule HologramFeatureTests.WorkerProcessesTest do
  use HologramFeatureTests.TestCase, async: true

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

  defp visit_with_threads(session) do
    session
    |> visit(WorkerProcessesPage)
    |> await_page_mount(WorkerProcessesPage)
    |> execute_script(@setup_script)
  end
end
