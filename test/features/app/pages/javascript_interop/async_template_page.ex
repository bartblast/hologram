defmodule HologramFeatureTests.JavaScriptInterop.AsyncTemplatePage do
  use Hologram.Page
  use Hologram.JS

  alias HologramFeatureTests.Components.JavaScriptInterop.AsyncInitComponent

  js_import from: "./helpers.mjs", as: :helpers

  route "/js-interop/async-template"

  layout HologramFeatureTests.Components.DefaultLayout

  state :awaiting_place, :atom
  state :show_component, :boolean

  derived :derived_sum, :integer, fn awaiting_place ->
    if awaiting_place == :derived, do: await_sum(1, 2), else: 0
  end

  def init(_params, component, _server) do
    put_state(component, awaiting_place: nil, show_component: false)
  end

  # The server can't wait for a sum, so no place awaits in the page it renders. The render after an
  # action gets to the code that awaits.
  def template do
    ~HOLO"""
    <p>
      <button $click={:show_component, awaiting_place: :derived}> Await in derived field </button>
    </p>
    <p>
      <button $click={:show_component, awaiting_place: :init}> Await in init </button>
    </p>
    <p>
      <button $click={:show_component, awaiting_place: :template}> Await in template </button>
    </p>
    <p>
      <button $click={:show_component, awaiting_place: nil}> Await nowhere </button>
    </p>
    <p>
      Derived sum: <strong id="derived_sum">{@derived_sum}</strong>
    </p>
    <p>
      Template sum:
      <strong id="template_sum">{%if @awaiting_place == :template}{await_sum(1, 2)}{%else}0{/if}</strong>
    </p>
    {%if @show_component}
      <AsyncInitComponent cid="async_init" await?={@awaiting_place == :init} />
    {/if}
    """
  end

  def action(:show_component, params, component) do
    put_state(component, awaiting_place: params.awaiting_place, show_component: true)
  end

  defp await_sum(a, b) do
    :helpers
    |> JS.call(:asyncSum, [a, b])
    |> Task.await()
  end
end
