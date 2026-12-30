defmodule HologramFeatureTests.Events.ClickOutsideModifiersPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/events/click-outside-modifiers/:modifier"

  param :modifier, :atom

  layout HologramFeatureTests.Components.DefaultLayout

  state :log, :list

  def init(_params, component, _server) do
    put_state(component, :log, [])
  end

  # Every click on the page is outside each bound element, so only the binding under test is
  # rendered.
  def template do
    ~HOLO"""
    {%if @modifier == :debounce}
      <div $click_outside.debounce(500)={:log, entry: :close}>Debounced</div>
    {/if}
    {%if @modifier == :prevent_default}
      <div $click_outside.prevent_default={:log, entry: :close}>Prevented</div>
    {/if}
    {%if @modifier == :throttle}
      <div $click_outside.throttle(500)={:log, entry: :close}>Throttled</div>
    {/if}
    <p>
      <button $click={:log, entry: :button} id="button">Button</button>
      <label for="checkbox" id="label">Label</label>
      <input $change={:log, entry: :change} id="checkbox" type="checkbox" />
    </p>
    <p>
      Log: <strong id="log"><code>{inspect(Enum.reverse(@log))}</code></strong>
    </p>
    """
  end

  def action(:log, params, component) do
    put_state(component, :log, [params.entry | component.state.log])
  end
end
