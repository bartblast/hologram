defmodule HologramFeatureTests.IOPage do
  use Hologram.Page

  import Hologram.Commons.TestUtils, only: [wrap_term: 1]

  alias HologramFeatureTests.WaitingStructFixture

  route "/io"

  layout HologramFeatureTests.Components.DefaultLayout

  state :click_count, :integer
  state :result, :any

  def init(_params, component, _server) do
    put_state(component, click_count: 0, result: nil)
  end

  # A button is clicked by a label the browser driver matches as a substring, so no label here may
  # contain another's.
  def template do
    ~HOLO"""
    <p>
      <button $click="build_decreasing_range"> Build decreasing range </button>
      <button $click="collect_warning"> Collect warning </button>
      <button $click="dbg"> Dbg </button>
      <button $click="dbg_wide_term"> Debug wide term </button>
      <button $click="display"> Display </button>
      <button $click="format"> Format text </button>
      <button $click="format_badly"> Format badly </button>
      <button $click="format_invalid_control"> Format invalid control </button>
      <button $click="format_to_stderr_badly"> Format to stderr badly </button>
      <button $click="format_wrong_type"> Format wrong type </button>
      <button $click="gets"> Gets </button>
      <button $click="inspect"> Inspect term </button>
      <button $click="inspect_to_ending_process"> Inspect to ending process </button>
      <button $click="inspect_to_group_leader"> Inspect to group leader </button>
      <button $click="inspect_to_process"> Inspect to process </button>
      <button $click="inspect_to_unknown_device"> Inspect to unknown device </button>
      <button $click="inspect_wide_term"> Inspect wide term </button>
      <button $click="inspect_with_deprecated_option"> Inspect with deprecated option </button>
      <button $click="inspect_with_label"> Inspect with label </button>
      <button $click="list_narrow_page"> List narrow page </button>
      <button $click="list_page"> List page </button>
      <button $click="list_table"> List table </button>
      <button $click="puts"> Puts line </button>
      <button $click="puts_to_dead_process"> Puts to dead process </button>
      <button $click="puts_to_stderr"> Puts to stderr </button>
      <button $click="puts_to_unknown_device"> Puts to unknown device </button>
      <button $click="warn"> Warn plainly </button>
      <button $click="warn_once"> Warn once </button>
      <button $click="warn_once_to_process"> Warn with waiting function </button>
      <button $click="warn_struct_to_process"> Warn with waiting struct </button>
      <button $click="warn_to_process"> Warn to process </button>
      <button $click="warn_with_env"> Warn with env </button>
      <button $click="warn_with_keyword_list"> Warn with keyword list </button>
      <button $click="warn_with_stacktrace"> Warn with stacktrace </button>
      <button $click="write"> Write </button>
    </p>
    <p>
      Result: <strong id="result" style="white-space: pre-wrap">{inspect(@result)}</strong>
    </p>
    """
  end

  def action(:build_decreasing_range, _params, component) do
    Range.new(3, 1)

    count_click(component)
  end

  def action(:collect_warning, _params, component) do
    {result, [diagnostic]} =
      Code.with_diagnostics(fn ->
        IO.warn("abc", file: "lib/example.ex", line: 7)
      end)

    put_state(
      component,
      :result,
      {result, diagnostic.severity, diagnostic.message, diagnostic.file, diagnostic.position}
    )
  end

  def action(:dbg, _params, component) do
    result =
      [1, 2, 3]
      |> Enum.map(&(&1 * 2))
      |> Enum.sum()
      # credo:disable-for-next-line Credo.Check.Warning.Dbg
      |> dbg()

    put_state(component, :result, result)
  end

  def action(:dbg_wide_term, _params, component) do
    # credo:disable-for-next-line Credo.Check.Warning.Dbg
    dbg(Enum.to_list(1..30))

    component
  end

  def action(:display, _params, component) do
    put_state(component, :result, :erlang.display(1.5))
  end

  def action(:format, _params, component) do
    put_state(component, :result, :io.format("~p and ~ts~n", [{:a, 1.5}, "żó"]))
  end

  def action(:format_badly, _params, component) do
    :io.format("~p~n", [])

    component
  end

  def action(:format_invalid_control, _params, component) do
    :io.format("~y", [1])

    component
  end

  def action(:format_to_stderr_badly, _params, component) do
    :io.fwrite(:standard_error, "~s", [[300]])

    component
  end

  def action(:format_wrong_type, _params, component) do
    :io.format("~s", [1.5])

    component
  end

  def action(:gets, _params, component) do
    put_state(component, :result, IO.gets("Name? "))
  end

  def action(:inspect, _params, component) do
    # credo:disable-for-next-line Credo.Check.Warning.IoInspect
    IO.inspect({:a, 1.5, "b"})

    component
  end

  def action(:inspect_to_ending_process, _params, component) do
    device =
      spawn(fn ->
        receive do
          {:io_request, _from, _ref, _request} -> :ok
        end
      end)

    result =
      try do
        # credo:disable-for-next-line Credo.Check.Warning.IoInspect
        IO.inspect(device, {:a, 1.5, "b"}, [])
      rescue
        error in ErlangError -> {:rescued, error.original}
      end

    put_state(component, :result, result)
  end

  def action(:inspect_to_group_leader, _params, component) do
    device = start_device()
    Process.group_leader(self(), device)

    # credo:disable-for-next-line Credo.Check.Warning.IoInspect
    result = IO.inspect({:a, 1.5, "b"}, label: "my label")

    put_state(component, :result, {result, stop_device(device)})
  end

  def action(:inspect_to_process, _params, component) do
    device = start_device()

    # credo:disable-for-next-line Credo.Check.Warning.IoInspect
    result = IO.inspect(device, {:a, 1.5, "b"}, [])

    put_state(component, :result, {result, stop_device(device)})
  end

  def action(:inspect_to_unknown_device, _params, component) do
    # credo:disable-for-next-line Credo.Check.Warning.IoInspect
    IO.inspect(:my_device, {:a, 1.5, "b"}, [])

    component
  end

  def action(:inspect_wide_term, _params, component) do
    1..30
    |> Enum.to_list()
    # credo:disable-for-next-line Credo.Check.Warning.IoInspect
    |> IO.inspect()

    component
  end

  def action(:inspect_with_deprecated_option, _params, component) do
    # The spec of inspect leaves this option out, so without wrap_term/1 Dialyzer reports the call.
    # credo:disable-for-next-line Credo.Check.Warning.IoInspect
    IO.inspect(~c"abc", wrap_term(char_lists: :as_lists))

    component
  end

  def action(:inspect_with_label, _params, component) do
    # credo:disable-for-next-line Credo.Check.Warning.IoInspect
    IO.inspect({:a, 1.5, "b"}, label: "my label")

    component
  end

  def action(:list_narrow_page, _params, component) do
    put_state(component, :result, with_table(&:ets.i(&1, 3, 20)))
  end

  def action(:list_page, _params, component) do
    put_state(component, :result, with_table(&:ets.i(&1, 3)))
  end

  def action(:list_table, _params, component) do
    put_state(component, :result, with_table(&:ets.i(&1)))
  end

  def action(:puts, _params, component) do
    # credo:disable-for-next-line Credo.Check.Refactor.IoPuts
    put_state(component, :result, IO.puts("abc"))
  end

  def action(:puts_to_dead_process, _params, component) do
    # No process ever gets this PID.
    pid = :erlang.list_to_pid(~c"<0.32767.0>")

    # credo:disable-for-next-line Credo.Check.Refactor.IoPuts
    IO.puts(pid, "abc")

    component
  end

  def action(:puts_to_stderr, _params, component) do
    # credo:disable-for-next-line Credo.Check.Refactor.IoPuts
    IO.puts(:stderr, "abc")

    component
  end

  def action(:puts_to_unknown_device, _params, component) do
    # credo:disable-for-next-line Credo.Check.Refactor.IoPuts
    IO.puts(:my_device, "abc")

    component
  end

  def action(:warn, _params, component) do
    IO.warn(["a", ?b, ["c"]])

    component
  end

  def action(:warn_once, _params, component) do
    IO.warn_once(:my_key, fn -> "abc" end, 2)

    count_click(component)
  end

  def action(:warn_once_to_process, _params, component) do
    device = start_device()
    stderr = replace_stderr(device)
    result = IO.warn_once(:my_key, &await_message/0, 2)
    replace_stderr(stderr)

    put_state(component, :result, {result, stop_device(device)})
  end

  def action(:warn_struct_to_process, _params, component) do
    device = start_device()
    stderr = replace_stderr(device)
    result = IO.warn(%WaitingStructFixture{name: "abc"}, [])
    replace_stderr(stderr)

    put_state(component, :result, {result, stop_device(device)})
  end

  def action(:warn_to_process, _params, component) do
    device = start_device()
    stderr = replace_stderr(device)
    result = IO.warn("abc", file: "lib/example.ex", line: 7)
    replace_stderr(stderr)

    put_state(component, :result, {result, stop_device(device)})
  end

  def action(:warn_with_env, _params, component) do
    IO.warn("abc", __ENV__)

    component
  end

  def action(:warn_with_keyword_list, _params, component) do
    IO.warn("abc",
      file: ~c"lib/example.ex",
      line: 7,
      module: MyApp.Example,
      function: {:main, 1}
    )

    component
  end

  def action(:warn_with_stacktrace, _params, component) do
    IO.warn("abc", [
      {__MODULE__, :my_fun, 2, [file: ~c"lib/my_file.ex", line: 12]},
      {MyApp.Example, :main, 1, [file: ~c"lib/example.ex", line: 7]}
    ])

    component
  end

  def action(:write, _params, component) do
    IO.write("ab")
    IO.write("c\n")

    component
  end

  # The message comes from another process, since one that's already there is read without a wait.
  defp await_message do
    owner = self()
    ref = make_ref()
    spawn(fn -> send(owner, {ref, "abc"}) end)

    receive do
      {^ref, message} -> message
    end
  end

  # Shows how many clicks were handled, since a click that prints nothing leaves no other trace.
  defp count_click(component) do
    click_count = component.state.click_count + 1

    put_state(component, click_count: click_count, result: click_count)
  end

  # Makes warnings print to the given process, and returns the one they printed to before.
  defp replace_stderr(pid) do
    previous_pid = Process.whereis(:standard_error)
    Process.unregister(:standard_error)
    Process.register(pid, :standard_error)

    previous_pid
  end

  # Answers the requests of Erlang's I/O protocol, the way an output device does, and keeps their texts.
  defp serve_output(texts) do
    receive do
      {:io_request, from, ref, {:put_chars, :unicode, chars}} ->
        send(from, {:io_reply, ref, :ok})
        serve_output([IO.chardata_to_string(chars) | texts])

      {:stop, from} ->
        send(from, {:texts, self(), Enum.reverse(texts)})
    end
  end

  defp start_device, do: spawn(fn -> serve_output([]) end)

  # Returns the texts the process was asked to print.
  defp stop_device(device) do
    send(device, {:stop, self()})

    receive do
      {:texts, ^device, texts} -> texts
    end
  end

  defp with_table(fun) do
    table = :ets.new(:my_table, [:ordered_set])
    :ets.insert(table, [{1, :a}, {2, "abcdef"}, {3, :c}, {4, :d}])

    result = fun.(table)
    :ets.delete(table)

    result
  end
end
