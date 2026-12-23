defmodule HologramFeatureTests.IOPage do
  use Hologram.Page

  route "/io"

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
      <button $click="dbg"> Dbg </button>
      <button $click="display"> Display </button>
      <button $click="format"> Format text </button>
      <button $click="format_badly"> Format badly </button>
      <button $click="format_invalid_control"> Format invalid control </button>
      <button $click="format_to_stderr_badly"> Format to stderr badly </button>
      <button $click="format_wrong_type"> Format wrong type </button>
      <button $click="gets"> Gets </button>
      <button $click="inspect"> Inspect term </button>
      <button $click="inspect_to_unknown_device"> Inspect to unknown device </button>
      <button $click="inspect_with_label"> Inspect with label </button>
      <button $click="puts"> Puts line </button>
      <button $click="puts_to_dead_process"> Puts to dead process </button>
      <button $click="puts_to_stderr"> Puts to stderr </button>
      <button $click="puts_to_unknown_device"> Puts to unknown device </button>
      <button $click="warn"> Warn </button>
      <button $click="write"> Write </button>
    </p>
    <p>
      Result: <strong id="result">{inspect(@result)}</strong>
    </p>
    """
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

  def action(:inspect_to_unknown_device, _params, component) do
    # credo:disable-for-next-line Credo.Check.Warning.IoInspect
    IO.inspect(:my_device, {:a, 1.5, "b"}, [])

    component
  end

  def action(:inspect_with_label, _params, component) do
    # credo:disable-for-next-line Credo.Check.Warning.IoInspect
    IO.inspect({:a, 1.5, "b"}, label: "my label")

    component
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

  def action(:write, _params, component) do
    IO.write("ab")
    IO.write("c\n")

    component
  end
end
