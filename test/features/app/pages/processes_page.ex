defmodule HologramFeatureTests.ProcessesPage do
  use Hologram.Page
  use Hologram.DB
  use Hologram.JS

  alias HologramFeatureTests.Components.ActionWrites.Todos
  alias HologramFeatureTests.Entities.Todo
  alias HologramFeatureTests.SpecialProcessFixture

  # The spawned processes leave their results here, and a later action reads them.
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
      <button $click="click_button_in_process"> Click button in process </button>
      <button id="create_todo" $click="create_todo"> Create todo </button>
      <button $click="create_todo_in_process"> Write in process </button>
      <button $click="exchange_messages"> Exchange messages </button>
      <button $click="list_tables"> List tables </button>
      <button $click="monitor_process"> Monitor process </button>
      <button $click="puts_to_process"> Puts to process </button>
      <button $click="read_own_dictionary"> Read own dictionary </button>
      <button $click="read_result"> Read result </button>
      <button $click="receive_in_action"> Receive in action </button>
      <button $click="receive_with_timeout"> Receive with timeout </button>
      <button $click="run_after_action"> Run after action </button>
      <button $click="sleep"> Sleep </button>
      <button $click="suspend_special_process"> Suspend special process </button>
      <button $click="use_dictionary"> Use dictionary </button>
    </p>
    <Todos cid="todos" />
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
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

  def action(:exchange_messages, _params, component) do
    run_in_process(fn ->
      doubler = spawn(fn -> double_numbers(0) end)

      doubled = Enum.map([1, 2, 3], &ask(doubler, {:double, &1}))
      count = ask(doubler, :stop)

      {doubled, count}
    end)

    component
  end

  def action(:list_tables, _params, component) do
    run_in_process(fn -> :ets.i() end)

    component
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

  def action(:puts_to_process, _params, component) do
    run_in_process(fn ->
      owner = self()
      device = spawn(fn -> serve_output(owner) end)

      # credo:disable-for-next-line Credo.Check.Refactor.IoPuts
      result = IO.puts(device, "abc")

      receive do
        {:output, output} -> {result, output}
      end
    end)

    component
  end

  def action(:read_own_dictionary, _params, component) do
    put_state(component, :result, {:own, Process.get(:my_key)})
  end

  def action(:read_result, _params, component) do
    put_state(component, :result, :ets.lookup(@table, :result))
  end

  # No message ever comes, so the receive has to wait, which an action can't do.
  def action(:receive_in_action, _params, component) do
    receive do
      :my_message -> put_state(component, :result, :received)
    end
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

  def action(:run_after_action, _params, component) do
    run_in_process(fn -> :ran end)

    put_state(component, :result, {:in_action, :ets.lookup(@table, :result)})
  end

  def action(:sleep, _params, component) do
    run_in_process(fn ->
      started_at = System.monotonic_time(:millisecond)
      result = Process.sleep(200)
      elapsed = System.monotonic_time(:millisecond) - started_at

      # Less than the full time, since the clock and the timer can differ by a rounding.
      {result, elapsed >= 190}
    end)

    component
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

  def action(:use_dictionary, _params, component) do
    Process.put(:my_key, :from_action)

    run_in_process(fn ->
      previous_value = Process.put(:my_key, :from_process)

      {previous_value, Process.get(:my_key)}
    end)

    component
  end

  defp ask(pid, request) do
    send(pid, {request, self()})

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

  # The action owns the table, so it outlives the process.
  defp run_in_process(fun) do
    :ets.new(@table, [:named_table, :public])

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
end
