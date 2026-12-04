defmodule HologramFeatureTests.TemplateSyntax.JSONScriptInterpolationPage do
  use Hologram.Page

  route "/template-syntax/json-script-interpolation"

  layout HologramFeatureTests.Components.DefaultLayout

  state :document, :string
  state :name, :string
  state :next_document, :string
  state :next_name, :string
  state :swapped?, :boolean, default: false

  # A closing script tag, a comment opener, each kind of quote, a template literal expression opener,
  # a backslash and a line break: everything the escaping has to carry through intact, and the
  # sequences it must not let end the element or hide its end tag.
  #
  # The documents are encoded here, since JSON.encode!/1 runs only on the server.
  def init(_params, component, _server) do
    value = ~s(</script><script>window.__xss = true</script><!-- "a" 'b' `c` ${d} e\\f\ng)

    put_state(component,
      document: JSON.encode!(%{"@type" => "Product", "name" => "document 1 #{value}"}),
      name: "skeleton 1 #{value}",
      next_document: JSON.encode!(%{"@type" => "Product", "name" => "document 2 #{value}"}),
      next_name: "skeleton 2 #{value}"
    )
  end

  # The last script runs while the document is still parsing, before the runtime boots, so the
  # elements it keeps are the ones the server wrote.
  def template do
    ~HOLO"""
    <button $click="swap" id="swap_button">Swap</button>
    <div id="result">swapped? = {@swapped?}</div>
    <script type="application/ld+json" id="document">{@document}</script>
    <script type="application/ld+json" id="skeleton">
      \{"@type": "Product", "name": "{@name}", "description": "about {@name}"\}
    </script>
    <script>
      window.__jsonScripts = \{
        document: document.getElementById("document"),
        skeleton: document.getElementById("skeleton")
      \};
    </script>
    """
  end

  def action(:swap, _params, component) do
    put_state(component,
      document: component.state.next_document,
      name: component.state.next_name,
      swapped?: true
    )
  end
end
