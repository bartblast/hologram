defmodule HologramFeatureTests.TemplateSyntax.SVGScriptTextPage do
  use Hologram.Page

  route "/template-syntax/svg-script-text"

  layout HologramFeatureTests.Components.DefaultLayout

  state :script_value, :string, default: "&quot;);window.__svgXss=true//"
  state :style_value, :string, default: "img src=x onerror=window.__svgXss=true "

  # The browser reads a script or a style inside <svg> as markup, so an entity in a value could end the
  # string it's in, and a value after a "<" could start a tag. The first script appends its string on
  # each of its runs, so a second entry means the boot patch rebuilt the element instead of adopting it.
  # The second one keeps what the server's style holds and does, before the client renders.
  def template do
    ~HOLO"""
    <svg>
      <script>
        window.__svgScriptText ??= [];
        window.__svgScriptText.push("{@script_value}");
      </script>
    </svg>
    <svg id="svg_style_text">
      <style id="svg_style_text_sheet">
        #svg_style_text &gt; path \{ fill: rgb(1, 2, 3); --value: "<{@style_value}" \}
      </style>
      <path id="svg_style_text_path" d="M0 0" />
    </svg>
    <script>
      window.__svgStyleText = \{
        fill: getComputedStyle(document.getElementById("svg_style_text_path")).fill,
        text: document.getElementById("svg_style_text_sheet").textContent
      \};
    </script>
    """
  end
end
