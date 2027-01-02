defmodule HologramFeatureTests.LinkedProcessesPage do
  use Hologram.Page
  use Hologram.JS

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  alias Hologram.UI.Link
  alias HologramFeatureTests.LinkedProcessesDestinationPage
  alias HologramFeatureTests.TickServerFixture

  js_import from: "../components/linked_processes/helpers.mjs", as: :helpers

  route "/linked-processes"

  layout HologramFeatureTests.Components.DefaultLayout

  state :answer, :atom
  state :count, :integer

  def init(_params, component, _server) do
    put_state(component, answer: nil, count: 0)
  end

  # A button is clicked by a label the browser driver matches as a substring, so no label here may
  # contain another's.
  def template do
    ~HOLO"""
    <p>
      <button $click="ask_linked_process"> Ask linked process </button>
      <button $click="start_linked_counter"> Start linked counter </button>
      <button $click="start_supervised_counter"> Start supervised counter </button>
      <button $click="start_unlinked_counter"> Start unlinked counter </button>
      <Link to={LinkedProcessesDestinationPage}>Destination link</Link>
    </p>
    <p>
      Answer: <strong id="answer"><code>{inspect(@answer)}</code></strong>
    </p>
    <p>
      Count: <strong id="count"><code>{@count}</code></strong>
    </p>
    """
  end

  # The process answers once the test lets it go.
  def action(:ask_linked_process, _params, component) do
    asker = self()

    spawn_link(fn ->
      :helpers
      |> JS.call(:hold, [])
      |> Task.await()

      send(asker, :answered)
      JS.call(:helpers, :markAnswered, [])
    end)

    receive do
      :answered -> put_state(component, :answer, :answered)
    end
  end

  def action(:show_count, params, component) do
    put_state(component, :count, params.count)
  end

  def action(:start_linked_counter, _params, component) do
    pid = spawn_link(fn -> count_from(1, "linked") end)
    Process.register(pid, :linked_counter)

    component
  end

  def action(:start_supervised_counter, _params, component) do
    children = [{TickServerFixture, &report_count(&1, "supervised")}]
    {:ok, _supervisor} = Supervisor.start_link(children, strategy: :one_for_one)

    component
  end

  def action(:start_unlinked_counter, _params, component) do
    spawn(fn -> count_from(1, "unlinked") end)

    component
  end

  defp count_from(count, counter) do
    Process.sleep(20)
    report_count(count, counter)

    count_from(count + 1, counter)
  end

  defp report_count(count, counter) do
    JS.call(:helpers, :recordCount, [counter, count])
    Hologram.dispatch_action("page", :show_count, count: count)
  end
end
