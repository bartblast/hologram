defmodule HologramFeatureTests.Rendering.LeadingLineBreakPage do
  use Hologram.Page

  route "/rendering/leading-line-break"

  layout HologramFeatureTests.Components.DefaultLayout

  state :changing_value, :string
  state :count, :integer
  state :crlf_value, :string
  state :value, :string

  def init(_params, component, _server) do
    put_state(component,
      changing_value: "\ninitial",
      count: 0,
      crlf_value: "\r\nvalue",
      value: "\nvalue"
    )
  end

  # The script records the text of each element as the browser parsed it. It runs while the page
  # parses, before Hologram starts.
  def template do
    ~HOLO"""
    <div id="elements">
      <pre id="pre_text">
    text</pre>
      <textarea id="textarea_text">
    text</textarea>
      <listing id="listing_text">
    text</listing>
      <{"pre"} id="dynamic_tag_text">
    text</{"pre"}>
      <pre id="pre_value">{@value}</pre>
      <textarea id="textarea_value">{@value}</textarea>
      <listing id="listing_value">{@value}</listing>
      <{"pre"} id="dynamic_tag_value">{@value}</{"pre"}>
      <pre id="pre_crlf_value">{@crlf_value}</pre>
      <pre id="pre_changing_value">{@changing_value}</pre>
    </div>
    <p>
      <button $click="change">Change</button>
    </p>
    <p id="count">{@count}</p>
    <script>
      window.parsedTexts = Object.fromEntries(
        Array.from(document.querySelectorAll("#elements > *"), (element) => [element.id, element.textContent])
      );
    </script>
    """
  end

  def action(:change, _params, component) do
    put_state(component, changing_value: "\nchanged", count: component.state.count + 1)
  end
end
