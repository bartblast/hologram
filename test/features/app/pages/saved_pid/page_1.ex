defmodule HologramFeatureTests.SavedPid.Page1 do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  alias Hologram.UI.Link
  alias HologramFeatureTests.SavedPid.Page2

  route "/saved-pid/1"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any
  state :saved_pid, :any
  state :saved_text, :any

  def init(_params, component, _server) do
    put_state(component, result: nil, saved_pid: nil, saved_text: nil)
  end

  # Whether a PID is saved is shown without the PID itself, which prints differently once it's of
  # another page load.
  def template do
    ~HOLO"""
    <p>
      <button $click="save_pid"> Save PID </button>
      <button $click="compare_pids"> Compare PIDs </button>
      <Link to={Page2}>Page 2 link</Link>
    </p>
    <p>
      PID saved: <strong id="pid_saved"><code>{inspect(is_pid(@saved_pid))}</code></strong>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:save_pid, _params, component) do
    pid = spawn(&answer/0)

    put_state(component, saved_pid: pid, saved_text: inspect(pid))
  end

  # Whether the process of the saved PID answers, and whether a new process gets the number the saved
  # one had.
  def action(:compare_pids, _params, component) do
    new_pid = spawn(&answer/0)
    has_same_number = inspect(new_pid) == component.state.saved_text

    put_state(component, :result, {answers?(component.state.saved_pid), has_same_number})
  end

  defp answer do
    receive do
      {:question, from} ->
        send(from, :answer)
        answer()
    end
  end

  defp answers?(pid) do
    send(pid, {:question, self()})

    receive do
      :answer -> true
    after
      200 -> false
    end
  end
end
