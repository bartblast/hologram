defmodule HologramFeatureTests.JavaScriptInterop.AsyncTemplatePage do
  use Hologram.Page
  use Hologram.JS

  js_import from: "./helpers.mjs", as: :helpers

  route "/js-interop/async-template"

  layout HologramFeatureTests.Components.DefaultLayout

  state :show_sum, :boolean

  def init(_params, component, _server) do
    put_state(component, :show_sum, false)
  end

  # The server can't wait for the sum, so it renders the page without it. The render after the action
  # gets to the function that awaits.
  def template do
    ~HOLO"""
    <p>
      <button $click="show_sum"> Show sum </button>
    </p>
    {%if @show_sum}
      <p>Sum: {await_sum(1, 2)}</p>
    {/if}
    """
  end

  def action(:show_sum, _params, component) do
    put_state(component, :show_sum, true)
  end

  defp await_sum(a, b) do
    :helpers
    |> JS.call(:asyncSum, [a, b])
    |> Task.await()
  end
end
