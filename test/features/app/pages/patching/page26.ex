defmodule HologramFeatureTests.Patching.Page26 do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/patching/26"

  layout HologramFeatureTests.Components.DefaultLayout

  state :outside_click_count, :integer
  state :result, :any
  state :shown?, :boolean
  state :updated?, :boolean

  def init(_params, component, _server) do
    put_state(component,
      outside_click_count: 0,
      result: nil,
      shown?: true,
      updated?: false
    )
  end

  # A form control's name becomes a property of the form that hides the form's own property or
  # method of that name, so these names hide the ones the client uses to take the form over and
  # patch it.
  def template do
    ~HOLO"""
    {%if @shown?}
      <form
        id="form"
        class={if(@updated?, do: "updated", else: "initial")}
        data-initial={if(@updated?, do: nil, else: "yes")}
        data-updated={if(@updated?, do: "yes", else: nil)}
        $click_outside="count_outside_click"
        $submit="submit"
      >
        {%if @updated?}
          <input type="text" id="first_added" name="first_added" value="a" />
        {/if}

        <input type="text" id="field_tagName" name="tagName" />
        <input type="text" id="field_nodeType" name="nodeType" />
        <input type="text" id="field_childNodes" name="childNodes" />
        <input type="text" id="field_attributes" name="attributes" />
        <input type="text" id="field_parentNode" name="parentNode" />
        <input type="text" id="field_nextSibling" name="nextSibling" />
        <input type="text" id="field_insertBefore" name="insertBefore" />
        <input type="text" id="field_appendChild" name="appendChild" />
        <input type="text" id="field_removeChild" name="removeChild" />
        <input type="text" id="field_setAttribute" name="setAttribute" />
        <input type="text" id="field_removeAttribute" name="removeAttribute" />
        <input type="text" id="field_addEventListener" name="addEventListener" />
        <input type="text" id="field_removeEventListener" name="removeEventListener" />
        <input type="text" id="field_contains" name="contains" />

        {%if @updated?}
          <input type="text" id="last_added" name="last_added" value="z" />
        {/if}

        <button type="button" id="update" $click="toggle_updated">Update</button>
        <button type="submit" id="submit">Submit</button>
      </form>
    {/if}

    <p>
      <button id="outside">Outside</button>
      <button id="toggle_form" $click="toggle_form">Toggle form</button>
    </p>

    <p>
      Outside clicks: <strong id="outside_click_count"><code>{inspect(@outside_click_count)}</code></strong>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    <p>
      Shown: <strong id="shown"><code>{inspect(@shown?)}</code></strong>
    </p>
    <p>
      Updated: <strong id="updated"><code>{inspect(@updated?)}</code></strong>
    </p>
    """
  end

  def action(:count_outside_click, _params, component) do
    put_state(component, :outside_click_count, component.state.outside_click_count + 1)
  end

  def action(:submit, params, component) do
    put_state(component, :result, params.event)
  end

  def action(:toggle_form, _params, component) do
    put_state(component, :shown?, !component.state.shown?)
  end

  def action(:toggle_updated, _params, component) do
    put_state(component, :updated?, !component.state.updated?)
  end
end
