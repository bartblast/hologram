defmodule HologramFeatureTests.Events.ClickOutsideMenuPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  alias Hologram.UI.Link
  alias HologramFeatureTests.Events.ClickOutsidePage

  route "/events/click-outside-menu"

  layout HologramFeatureTests.Components.DefaultLayout

  state :log, :list
  state :open?, :boolean

  def init(_params, component, _server) do
    put_state(component, log: [], open?: false)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="toggle" $click_outside="close" id="menu">Menu</button>
    </p>
    {%if @open?}
      <div $click={:log, entry: :list} id="list">
        <Link to={ClickOutsidePage}>Click outside page</Link>
        <button $click={:log, entry: :button} id="list_button">Button</button>
        <button id="list_popover_button" popovertarget="popover">Popover</button>
        <form $submit={:log, entry: :submit}>
          <button id="list_submit" type="submit">Submit</button>
        </form>
        <input $change={:log, entry: :change} id="list_checkbox" type="checkbox" />
      </div>
    {/if}
    <div id="popover" popover="auto">Popover content</div>
    <p>
      <button $click={:set_open, value: !@open?} id="set_open">Set open</button>
      <button $click.stop_propagation={:log, entry: :stopped} id="stopped">Stopped</button>
      <label for="outside_checkbox" id="outside_label">Label</label>
      <input $change={:log, entry: :change} id="outside_checkbox" type="checkbox" />
    </p>
    <p>
      Log: <strong id="log"><code>{inspect(Enum.reverse(@log))}</code></strong>
    </p>
    """
  end

  def action(:close, _params, component) do
    put_state(component, log: [:close | component.state.log], open?: false)
  end

  def action(:log, params, component) do
    put_state(component, :log, [params.entry | component.state.log])
  end

  def action(:set_open, params, component) do
    put_state(component, log: [:set_open | component.state.log], open?: params.value)
  end

  def action(:toggle, _params, component) do
    put_state(component, :open?, !component.state.open?)
  end
end
