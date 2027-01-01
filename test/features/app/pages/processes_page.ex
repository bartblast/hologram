defmodule HologramFeatureTests.ProcessesPage do
  use Hologram.Page
  use Hologram.DB
  use Hologram.JS

  alias HologramFeatureTests.Components.ActionWrites.Todos
  alias HologramFeatureTests.CrashServerFixture
  alias HologramFeatureTests.Entities.Todo
  alias HologramFeatureTests.InspectFixtures.ThrowingStruct
  alias HologramFeatureTests.SelfExceptionFixture
  alias HologramFeatureTests.SpecialProcessFixture

  js_import from: "./javascript_interop/helpers.mjs", as: :helpers

  # The spawned processes leave their results here, and a later action reads them. A process of its own
  # owns the table, since each action is a process and the tables it makes go when it ends.
  @table :processes_page_results

  route "/processes"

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
      <button $click="await_in_callback"> Await in callback </button>
      <button $click="await_in_process"> Await in process </button>
      <button $click={:await_through_apply, args: [1, 2]}> Await through apply </button>
      <button $click="catch_linked_crash"> Catch linked crash </button>
      <button $click="click_button_in_process"> Click button in process </button>
      <button id="create_todo" $click="create_todo"> Create todo </button>
      <button $click="create_todo_in_process"> Write in process </button>
      <button $click="crash_gen_server"> Crash GenServer </button>
      <button $click="crash_linked_process"> Crash linked process </button>
      <button $click="crash_task"> Crash task </button>
      <button $click="exchange_messages"> Exchange messages </button>
      <button $click="exit_action"> Exit action </button>
      <button $click="exit_action_with_struct"> End action with struct </button>
      <button $click="exit_process_with_struct"> End process with struct </button>
      <button $click="kill_awaiting_process"> Kill awaiting process </button>
      <button $click="list_processes"> List processes </button>
      <button $click="list_tables"> List tables </button>
      <button $click="monitor_in_action"> Monitor in action </button>
      <button $click="monitor_process"> Monitor process </button>
      <button $click="puts_in_action"> Puts in action </button>
      <button $click="puts_to_process"> Puts to process </button>
      <button $click="read_result"> Read result </button>
      <button $click="receive_in_action"> Receive in action </button>
      <button $click="receive_or_time_out"> Receive or time out </button>
      <button $click="receive_with_timeout"> Receive with timeout </button>
      <button $click="reject_promise"> Reject promise </button>
      <button $click="rescue_callback_error"> Rescue callback error </button>
      <button $click="run_after_action"> Run after action </button>
      <button $click="send_after_delay"> Send after delay </button>
      <button $click="sleep_in_action"> Pause in action </button>
      <button $click="sleep"> Sleep </button>
      <button $click="suspend_special_process"> Suspend special process </button>
      <button $click="suspend_with_erlang"> Suspend with Erlang </button>
      <button $click="throw_struct_in_process"> Throw struct in process </button>
      <button $click="throw_struct_in_task"> Throw struct in task </button>
      <button $click="use_dictionary"> Use dictionary </button>
    </p>
    <Todos cid="todos" />
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  # Only the second item awaits, so the process pauses halfway through the list.
  def action(:await_in_callback, _params, component) do
    callback = fn x -> if x == 2, do: awaited_sum(x, 10), else: x end
    result = ask_process(fn -> Enum.map([1, 2, 3], callback) end)

    put_state(component, :result, result)
  end

  # The process that awaits is spawned first, so its message comes second only if the other process
  # runs while it waits.
  def action(:await_in_process, _params, component) do
    owner = self()

    spawn(fn -> send(owner, {:awaited, awaited_sum(1, 2)}) end)
    spawn(fn -> send(owner, {:computed, Enum.sum([1, 2, 3])}) end)

    message_1 = receive do: (message -> message)
    message_2 = receive do: (message -> message)

    put_state(component, :result, [message_1, message_2])
  end

  # The arguments come from the event, as the Elixir compiler makes a plain call out of an apply/3 whose
  # arguments it knows.
  def action(:await_through_apply, params, component) do
    result =
      ask_process(fn ->
        sum = apply(__MODULE__, :awaited_sum, params.args)

        {sum, is_integer(sum)}
      end)

    put_state(component, :result, result)
  end

  def action(:catch_linked_crash, _params, component) do
    Process.flag(:trap_exit, true)
    pid = spawn_link(fn -> raise "my linked crash" end)

    receive do
      {:EXIT, ^pid, {%RuntimeError{message: message}, stacktrace}} ->
        put_state(component, :result, {:trapped, message, is_list(stacktrace)})
    end
  end

  def action(:click_button_in_process, _params, component) do
    run_in_process(fn ->
      :document
      |> JS.call(:getElementById, ["create_todo"])
      |> JS.call(:click, [])
    end)

    component
  end

  def action(:create_todo, _params, component) do
    {:ok, todo} = create_todo("from action")

    put_state(component, :result, {:created, todo.title})
  end

  def action(:create_todo_in_process, _params, component) do
    run_in_process(fn -> create_todo("from process") end)

    component
  end

  def action(:crash_gen_server, _params, component) do
    {:ok, pid} = GenServer.start(CrashServerFixture, %ThrowingStruct{value: 1})
    ref = Process.monitor(pid)
    GenServer.cast(pid, :crash)

    receive do
      {:DOWN, ^ref, :process, ^pid, {reason, _stacktrace}} ->
        put_state(component, :result, {:down, reason == %SelfExceptionFixture{}, pid})
    end
  end

  # An error with a short reason, since the browser cuts the middle out of a long message.
  def action(:crash_linked_process, _params, component) do
    spawn_link(fn -> :erlang.error(:my_linked_crash) end)
    Process.sleep(:infinity)

    put_state(component, :result, :not_reached)
  end

  # The task runs only once the action waits, so the monitor is there before it ends.
  def action(:crash_task, _params, component) do
    {:ok, pid} = Task.start(fn -> raise SelfExceptionFixture end)
    ref = Process.monitor(pid)

    receive do
      {:DOWN, ^ref, :process, ^pid, {reason, _stacktrace}} ->
        put_state(component, :result, {:down, reason == %SelfExceptionFixture{}, pid})
    end
  end

  def action(:exchange_messages, _params, component) do
    run_in_process(fn ->
      doubler = spawn(fn -> double_numbers(0) end)

      doubled = Enum.map([1, 2, 3], &ask(doubler, {:double, &1}))
      count = ask(doubler, :stop)

      {doubled, count}
    end)

    component
  end

  def action(:exit_action, _params, _component) do
    exit(:my_reason)
  end

  def action(:exit_action_with_struct, _params, _component) do
    exit(%ThrowingStruct{value: 1})
  end

  # The page prints its result, so the result can't have the struct.
  def action(:exit_process_with_struct, _params, component) do
    {pid, ref} = spawn_monitor(fn -> exit(%ThrowingStruct{value: 1}) end)

    receive do
      {:DOWN, ^ref, :process, ^pid, reason} ->
        put_state(component, :result, {:down, reason == %ThrowingStruct{value: 1}})
    end
  end

  # The action awaits a promise made after the one of the killed process and settled as long after it
  # was made, so the first one is settled by then.
  def action(:kill_awaiting_process, _params, component) do
    owner = self()

    {pid, ref} =
      spawn_monitor(fn ->
        send(owner, :started)
        send(owner, {:awaited, awaited_sum(1, 2)})
      end)

    receive do
      :started -> :ok
    end

    Process.exit(pid, :kill)

    reason =
      receive do
        {:DOWN, ^ref, :process, ^pid, reason} -> reason
      end

    later_sum = awaited_sum(3, 4)

    late_message =
      receive do
        message -> message
      after
        0 -> nil
      end

    put_state(component, :result, {reason, later_sum, late_message, Process.alive?(pid)})
  end

  def action(:list_processes, _params, component) do
    {pid, ref} = spawn_monitor(fn -> Process.sleep(:infinity) end)

    pids = Process.list()
    same_count? = length(pids) == :erlang.system_info(:process_count)

    Process.exit(pid, :kill)

    receive do
      {:DOWN, ^ref, :process, ^pid, :killed} -> :ok
    end

    result = %{
      has_self?: self() in pids,
      has_spawned?: pid in pids,
      same_count?: same_count?,
      has_killed?: pid in Process.list()
    }

    put_state(component, :result, result)
  end

  def action(:list_tables, _params, component) do
    run_in_process(fn -> :ets.i() end)

    component
  end

  # The watched process ends only after the action started to wait for the message.
  def action(:monitor_in_action, _params, component) do
    {pid, ref} =
      spawn_monitor(fn ->
        Process.sleep(50)
        exit(:my_reason)
      end)

    receive do
      {:DOWN, ^ref, :process, ^pid, reason} -> put_state(component, :result, {:down, reason})
    end
  end

  # The watched process ends only after the watching one started to wait for the message.
  def action(:monitor_process, _params, component) do
    run_in_process(fn ->
      pid =
        spawn(fn ->
          Process.sleep(50)
          exit(:my_reason)
        end)

      ref = Process.monitor(pid)

      receive do
        {:DOWN, ^ref, :process, ^pid, reason} -> {:down, reason}
      end
    end)

    component
  end

  def action(:puts_in_action, _params, component) do
    put_state(component, :result, puts_to_own_device())
  end

  def action(:puts_to_process, _params, component) do
    run_in_process(fn -> puts_to_own_device() end)

    component
  end

  def action(:read_result, _params, component) do
    put_state(component, :result, :ets.lookup(@table, :result))
  end

  # The process runs only once the action waits, so the message isn't there yet when it gets to receive.
  def action(:receive_in_action, _params, component) do
    owner = self()
    spawn(fn -> send(owner, {:my_message, 123}) end)

    receive do
      {:my_message, value} -> put_state(component, :result, {:received, value})
    end
  end

  def action(:receive_or_time_out, _params, component) do
    result =
      receive do
        :my_message -> :received
      after
        50 -> :timed_out
      end

    put_state(component, :result, result)
  end

  def action(:receive_with_timeout, _params, component) do
    run_in_process(fn ->
      receive do
        :my_message -> :received
      after
        50 -> :timed_out
      end
    end)

    component
  end

  def action(:reject_promise, _params, component) do
    {pid, ref} =
      spawn_monitor(fn ->
        :helpers
        |> JS.call(:rejectLater, ["my rejection"])
        |> Task.await()
      end)

    receive do
      {:DOWN, ^ref, :process, ^pid,
       {%Hologram.JSError{name: name, message: message}, _stacktrace}} ->
        put_state(component, :result, {:down, name, message})
    end
  end

  def action(:rescue_callback_error, _params, component) do
    result =
      ask_process(fn ->
        try do
          :helpers
          |> JS.call(:callLater, [fn -> raise ArgumentError, "my callback error" end])
          |> Task.await()
        rescue
          error in ArgumentError -> {:rescued, error.message}
        end
      end)

    put_state(component, :result, result)
  end

  def action(:run_after_action, _params, component) do
    run_in_process(fn -> :ran end)

    put_state(component, :result, {:in_action, :ets.lookup(@table, :result)})
  end

  def action(:send_after_delay, _params, component) do
    started_at = System.monotonic_time(:millisecond)
    Process.send_after(self(), :my_message, 200)

    receive do
      :my_message -> put_state(component, :result, {:received, waited?(started_at, 200)})
    end
  end

  def action(:sleep, _params, component) do
    run_in_process(fn ->
      started_at = System.monotonic_time(:millisecond)
      result = Process.sleep(200)

      {result, waited?(started_at, 200)}
    end)

    component
  end

  def action(:sleep_in_action, _params, component) do
    started_at = System.monotonic_time(:millisecond)
    result = Process.sleep(200)

    put_state(component, :result, {result, waited?(started_at, 200)})
  end

  def action(:suspend_special_process, _params, component) do
    run_in_process(fn ->
      {:ok, pid} = SpecialProcessFixture.start_link(:my_state)

      :ok = :sys.suspend(pid)
      :ok = :sys.resume(pid)

      {SpecialProcessFixture.ask(pid, :my_message), :sys.get_state(pid)}
    end)

    component
  end

  # The process answers once before the suspend, so it's in its receive when it gets suspended.
  def action(:suspend_with_erlang, _params, component) do
    doubler = spawn(fn -> double_numbers(0) end)
    answer_before = ask(doubler, {:double, 1})

    :erlang.suspend_process(doubler)
    send(doubler, {{:double, 2}, self()})

    answer_while_suspended =
      receive do
        {:reply, ^doubler, reply} -> reply
      after
        50 -> :no_answer
      end

    status = Process.info(doubler, :status)

    :erlang.resume_process(doubler)

    answer_after =
      receive do
        {:reply, ^doubler, reply} -> reply
      end

    result = {answer_before, answer_while_suspended, status, answer_after, ask(doubler, :stop)}

    put_state(component, :result, result)
  end

  def action(:throw_struct_in_process, _params, component) do
    {pid, ref} = spawn_monitor(fn -> throw(%ThrowingStruct{value: 1}) end)

    receive do
      {:DOWN, ^ref, :process, ^pid, {{:nocatch, value}, stacktrace}} ->
        result = {:down, value == %ThrowingStruct{value: 1}, is_list(stacktrace)}
        put_state(component, :result, result)
    end
  end

  # The task runs only once the action waits, so the monitor is there before it ends.
  def action(:throw_struct_in_task, _params, component) do
    {:ok, pid} = Task.start(fn -> throw(%ThrowingStruct{value: 1}) end)
    ref = Process.monitor(pid)

    receive do
      {:DOWN, ^ref, :process, ^pid, {{:nocatch, value}, _stacktrace}} ->
        put_state(component, :result, {:down, value == %ThrowingStruct{value: 1}, pid})
    end
  end

  def action(:use_dictionary, _params, component) do
    owner = self()
    Process.put(:my_key, :from_action)

    spawn(fn ->
      previous_value = Process.put(:my_key, :from_process)
      send(owner, {:in_process, previous_value, Process.get(:my_key)})
    end)

    receive do
      {:in_process, previous_value, value} ->
        put_state(component, :result, {previous_value, value, Process.get(:my_key)})
    end
  end

  def awaited_sum(a, b) do
    :helpers
    |> JS.call(:promiseSum, [a, b])
    |> Task.await()
  end

  defp ask(pid, request) do
    send(pid, {request, self()})

    receive do
      {:reply, ^pid, reply} -> reply
    end
  end

  # Runs the fun in a process of its own and waits for its result.
  defp ask_process(fun) do
    owner = self()
    pid = spawn(fn -> send(owner, {:reply, self(), fun.()}) end)

    receive do
      {:reply, ^pid, reply} -> reply
    end
  end

  defp create_todo(title) do
    %{title: title}
    |> Todo.new()
    |> DB.create()
  end

  defp double_numbers(count) do
    receive do
      {{:double, number}, from} ->
        send(from, {:reply, self(), number * 2})
        double_numbers(count + 1)

      {:stop, from} ->
        send(from, {:reply, self(), count})
    end
  end

  defp own_table(creator) do
    :ets.new(@table, [:named_table, :public])
    send(creator, :table_created)

    Process.sleep(:infinity)
  end

  defp puts_to_own_device do
    owner = self()
    device = spawn(fn -> serve_output(owner) end)

    # credo:disable-for-next-line Credo.Check.Refactor.IoPuts
    result = IO.puts(device, "abc")

    receive do
      {:output, output} -> {result, output}
    end
  end

  defp run_in_process(fun) do
    creator = self()
    spawn(fn -> own_table(creator) end)

    receive do
      :table_created -> :ok
    end

    spawn(fn -> :ets.insert(@table, {:result, fun.()}) end)
  end

  # Answers one request of Erlang's I/O protocol, the way an output device does.
  defp serve_output(owner) do
    receive do
      {:io_request, from, ref, {:put_chars, :unicode, chars}} ->
        send(from, {:io_reply, ref, :ok})
        send(owner, {:output, IO.chardata_to_string(chars)})
    end
  end

  # Less than the full time is enough, since the clock and the timer can differ by a rounding.
  defp waited?(started_at, time) do
    System.monotonic_time(:millisecond) - started_at >= time - 10
  end
end
