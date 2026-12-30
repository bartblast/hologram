defmodule HologramFeatureTests.Components.JavaScriptInterop.AsyncInitComponent do
  use Hologram.Component
  use Hologram.JS

  prop :await?, :boolean

  state :sum, :integer

  def init(props, component) do
    sum = if props.await?, do: await_value(3), else: 0

    put_state(component, :sum, sum)
  end

  def template do
    ~HOLO"""
    <p>
      Init sum: <strong id="init_sum">{@sum}</strong>
    </p>
    """
  end

  defp await_value(value) do
    :Promise
    |> JS.call(:resolve, [value])
    |> Task.await()
  end
end
