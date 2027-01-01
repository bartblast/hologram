defmodule HologramFeatureTests.WorkerProcessesPage do
  use Hologram.Page
  use Hologram.JS

  alias HologramFeatureTests.CounterServerFixture

  # Enough that both sides have some on their way at the same time.
  @numbers Enum.to_list(1..50)

  route "/worker-processes"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  # A button is clicked by a label the browser driver matches as a substring, so no label here may
  # contain another's.
  def template do
    ~HOLO"""
    <p>
      <button $click="call_server"> Call server </button>
      <button $click="compare_pids"> Compare PIDs </button>
      <button $click="end_at_once"> End at once </button>
      <button $click="end_linked"> End linked </button>
      <button $click="link"> Link </button>
      <button $click="monitor"> Monitor </button>
      <button $click="puts"> Puts </button>
      <button $click="send_between_workers"> Send between workers </button>
      <button $click="send_to_worker_and_back"> Send to worker and back </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:call_server, _params, component) do
    pick_slot(1)
    {:ok, server} = GenServer.start(CounterServerFixture, 40)

    GenServer.cast(server, {:add, 1})
    from_page = GenServer.call(server, :count)

    from_worker =
      ask_process(2, fn ->
        GenServer.cast(server, {:add, 1})
        GenServer.call(server, :count)
      end)

    put_state(component, :result, {from_page, from_worker})
  end

  # Each PID crosses to the other thread and is compared there with the one that its process or its
  # spawner has.
  def action(:compare_pids, _params, component) do
    owner = self()

    pid_1 = spawn_on(1, fn -> compare_own_pid(owner) end)
    pid_2 = spawn_on(2, fn -> compare_own_pid(owner) end)

    send(pid_1, {:compare, pid_1, pid_2})
    send(pid_2, {:compare, pid_2, pid_1})

    result_1 = receive do: ({:compared, ^pid_1, result} -> result)
    result_2 = receive do: ({:compared, ^pid_2, result} -> result)

    put_state(component, :result, {result_1, result_2, pid_1 == pid_2})
  end

  def action(:end_at_once, _params, component) do
    Process.flag(:trap_exit, true)

    pick_slot(1)
    linked_pid = spawn_link(fn -> exit(:my_linked_exit) end)
    exit_reason = receive do: ({:EXIT, ^linked_pid, reason} -> reason)

    pick_slot(1)
    {monitored_pid, ref} = spawn_monitor(fn -> exit(:my_monitored_exit) end)
    down_reason = receive do: ({:DOWN, ^ref, :process, ^monitored_pid, reason} -> reason)

    put_state(component, :result, {exit_reason, down_reason})
  end

  # Ends the process in worker 2, whose exit signal ends the one in worker 1, which doesn't trap exits.
  def action(:end_linked, _params, component) do
    target = spawn_on(2, &await_exit/0)

    pick_slot(1)

    {pid, ref} =
      spawn_monitor(fn ->
        Process.link(target)
        send(target, {:exit, :my_reason})
        Process.sleep(:infinity)
      end)

    reason = receive do: ({:DOWN, ^ref, :process, ^pid, reason} -> reason)

    put_state(component, :result, reason)
  end

  def action(:link, _params, component) do
    put_state(component, :result, watch_on_each_side(&trap_exit_of/1))
  end

  def action(:monitor, _params, component) do
    put_state(component, :result, watch_on_each_side(&monitor_twice/1))
  end

  def action(:puts, _params, component) do
    # credo:disable-for-next-line Credo.Check.Refactor.IoPuts
    put_state(component, :result, ask_process(1, fn -> IO.puts("from worker") end))
  end

  def action(:send_between_workers, _params, component) do
    owner = self()

    receiver = spawn_on(2, fn -> send(owner, {:received, receive_numbers()}) end)
    spawn_on(1, fn -> send_numbers(receiver) end)

    numbers = receive do: ({:received, numbers} -> numbers)

    put_state(component, :result, {length(numbers), numbers == @numbers})
  end

  def action(:send_to_worker_and_back, _params, component) do
    owner = self()

    pid = spawn_on(1, fn -> send_back(owner, length(@numbers)) end)
    send_numbers(pid)

    numbers = receive_numbers()

    put_state(component, :result, {length(numbers), numbers == @numbers})
  end

  # Runs the function in a process on the slot, and returns its result.
  defp ask_process(slot, fun) do
    owner = self()
    pid = spawn_on(slot, fn -> send(owner, {:answer, self(), fun.()}) end)

    receive do
      {:answer, ^pid, result} -> result
    end
  end

  defp await_exit do
    receive do
      {:exit, reason} -> exit(reason)
    end
  end

  defp compare_own_pid(owner) do
    receive do
      {:compare, own_pid, other_pid} ->
        send(owner, {:compared, self(), {own_pid == self(), other_pid == self()}})
    end
  end

  # The second monitor is made when the process has ended already.
  defp monitor_twice(pid) do
    ref_1 = Process.monitor(pid)
    send(pid, {:exit, :my_reason})
    reason_1 = receive do: ({:DOWN, ^ref_1, :process, ^pid, reason} -> reason)

    ref_2 = Process.monitor(pid)
    reason_2 = receive do: ({:DOWN, ^ref_2, :process, ^pid, reason} -> reason)

    {reason_1, reason_2}
  end

  # Makes the next spawn start its process on the slot: 0 is the page, and the others are the workers. The
  # test puts the runtime's class with the slots into the global.
  defp pick_slot(slot), do: JS.set(:workerProcessesTestThreads, :nextSpawnSlot, slot)

  defp receive_numbers do
    Enum.map(@numbers, fn _number ->
      receive do
        {:number, number} -> number
      end
    end)
  end

  defp send_back(_owner, 0), do: :ok

  defp send_back(owner, count) do
    receive do
      {:number, number} -> send(owner, {:number, number})
    end

    send_back(owner, count - 1)
  end

  defp send_numbers(pid), do: Enum.each(@numbers, &send(pid, {:number, &1}))

  defp spawn_on(slot, fun) do
    pick_slot(slot)
    spawn(fun)
  end

  defp trap_exit_of(pid) do
    Process.flag(:trap_exit, true)
    Process.link(pid)
    send(pid, {:exit, :my_reason})

    receive do
      {:EXIT, ^pid, reason} -> reason
    end
  end

  # Runs the function, which watches the process that it's given and makes it exit, from the page to a
  # worker, from a worker to the page and between two workers. The watcher itself has to make the process
  # exit, since only what one process sends another is sure to arrive in order.
  defp watch_on_each_side(fun) do
    Enum.map([{0, 1}, {1, 0}, {1, 2}], fn {watcher_slot, target_slot} ->
      target = spawn_on(target_slot, &await_exit/0)
      ask_process(watcher_slot, fn -> fun.(target) end)
    end)
  end
end
