defmodule HologramFeatureTests.ProcessActionsPage do
  use Hologram.Page
  use Hologram.JS

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  alias Hologram.UI.Link
  alias HologramFeatureTests.Components.ProcessActions.Login
  alias HologramFeatureTests.Components.ProcessActions.Recorder
  alias HologramFeatureTests.ProcessActionsDestinationPage

  js_import from: "../components/process_actions/helpers.mjs", as: :helpers

  route "/process-actions"

  layout HologramFeatureTests.Components.ActionsLayout

  # The newest item comes first.
  state :log, :list

  def init(_params, component, _server) do
    put_state(component, :log, [])
  end

  # A button is clicked by a label the browser driver matches as a substring, so no label here may
  # contain another's.
  def template do
    ~HOLO"""
    <p>
      <button $click="ask_component"> Ask component </button>
      <button $click="report_from_callback"> Report from callback </button>
      <button $click="report_from_nested_process"> Report from nested process </button>
      <button $click="report_once_released"> Report once released </button>
      <button $click="report_progress"> Report progress </button>
      <button $click="report_to_component"> Report to component </button>
      <button $click="report_to_layout"> Report to layout </button>
      <button $click="report_to_unknown_cid"> Report to unknown cid </button>
      <button $click="report_while_waiting"> Report while waiting </button>
      <Link to={ProcessActionsDestinationPage}>Destination link</Link>
    </p>
    <div id="log">
      <p>{inspect(Enum.reverse(@log))}</p>
    </div>
    <Recorder cid="recorder" />
    <Login cid="login" />
    """
  end

  # The action waits for the answer, so it ends only if the component's action runs meanwhile.
  def action(:ask_component, _params, component) do
    Hologram.dispatch_action("recorder", :answer, asker: self())

    receive do
      :answered -> append(component, :answered)
    end
  end

  def action(:append, params, component) do
    append(component, params.item)
  end

  def action(:report_from_callback, _params, component) do
    callback = fn -> Hologram.dispatch_action("page", :append, item: :from_callback) end
    JS.call(:window, :setTimeout, [callback, 50])

    append(component, :action_ended)
  end

  # The outer process ends before the inner one reports.
  def action(:report_from_nested_process, _params, component) do
    spawn(fn ->
      outer = self()

      spawn(fn ->
        ref = Process.monitor(outer)

        receive do
          {:DOWN, ^ref, :process, ^outer, _reason} ->
            Hologram.dispatch_action("page", :append, item: :outer_ended)
        end
      end)
    end)

    append(component, :action_ended)
  end

  # The process reports nothing until the test lets it go. The last sleep gives the actions the time
  # to run before the test is told.
  def action(:report_once_released, _params, component) do
    spawn(fn ->
      :helpers
      |> JS.call(:hold, [])
      |> Task.await()

      for step <- 1..3 do
        Hologram.dispatch_action("page", :append, item: step)
        Process.sleep(20)
      end

      Hologram.dispatch_action("recorder", :record, %{a: 1, b: 2})
      Process.sleep(50)

      JS.call(:helpers, :markReported, [])
    end)

    append(component, :action_ended)
  end

  def action(:report_progress, _params, component) do
    spawn(fn ->
      for percent <- [25, 50, 75, 100] do
        Process.sleep(50)
        Hologram.dispatch_action("page", :append, item: percent)
      end
    end)

    append(component, :action_ended)
  end

  def action(:report_to_component, _params, component) do
    spawn(fn -> Hologram.dispatch_action("recorder", :record, %{a: 1, b: 2}) end)

    component
  end

  def action(:report_to_layout, _params, component) do
    spawn(fn -> Hologram.dispatch_action("layout", :layout_action_2, a: 1, b: 2) end)

    component
  end

  def action(:report_to_unknown_cid, _params, component) do
    spawn(fn ->
      result = Hologram.dispatch_action("no_such_cid", :record)
      Process.sleep(50)
      Hologram.dispatch_action("page", :append, item: {:went_on, result})
    end)

    component
  end

  # The process reports long before the action ends. If its action didn't wait, it would run on the
  # state from before this one, which would then overwrite its item.
  def action(:report_while_waiting, _params, component) do
    spawn(fn -> Hologram.dispatch_action("page", :append, item: :from_process) end)
    Process.sleep(200)

    append(component, :action_ended)
  end

  defp append(component, item) do
    put_state(component, :log, [item | component.state.log])
  end
end
