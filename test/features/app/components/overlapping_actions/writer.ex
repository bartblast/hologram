defmodule HologramFeatureTests.Components.OverlappingActions.Writer do
  use Hologram.Component
  use Hologram.DB
  use Hologram.JS

  alias HologramFeatureTests.Entities.Todo

  prop :label, :string

  state :written, :integer

  def init(_props, component, _server) do
    put_state(component, :written, 0)
  end

  # Every clause of action/3 is one function, and :map_then_await awaits a task, so each action
  # here is waiting code: the Enum.map calls run through its waiting copy, which pauses between
  # callbacks. Another component's action clicked in the same script would run in those pauses
  # unless an action keeps the page to itself until it reaches Task.await/1.
  def template do
    ~HOLO"""
    <p>
      <button id="{@cid}_map_then_await" $click="map_then_await"> Map, await, write </button>
      <button id="{@cid}_map_writes" $click="map_writes"> Map writes </button>
      <button id="{@cid}_map_writes_then_raise" $click="map_writes_then_raise">
        Map writes, then raise
      </button>
      <button id="{@cid}_write_once" $click="write_once"> Write once </button>
    </p>
    """
  end

  def action(:map_then_await, _params, component) do
    label = component.props.label

    todos = Enum.map([1, 2], fn index -> create_todo("#{label}-#{index}") end)

    "new Promise(resolve => setTimeout(resolve, 50))"
    |> JS.eval()
    |> Task.await()

    create_todo("#{label}-3")

    put_state(component, :written, length(todos) + 1)
  end

  def action(:map_writes, _params, component) do
    label = component.props.label

    todos = Enum.map([1, 2, 3], fn index -> create_todo("#{label}-#{index}") end)

    put_state(component, :written, length(todos))
  end

  # Raising discards the action's batch, which takes with it any write another action made in it.
  def action(:map_writes_then_raise, _params, component) do
    label = component.props.label

    todos = Enum.map([1, 2, 3], fn index -> create_todo("#{label}-#{index}") end)

    raise "#{label} gave up after #{length(todos)} writes"
  end

  def action(:write_once, _params, component) do
    create_todo("#{component.props.label}-1")

    put_state(component, :written, 1)
  end

  defp create_todo(title) do
    {:ok, todo} =
      %{title: title}
      |> Todo.new()
      |> DB.create()

    todo
  end
end
