defmodule HologramFeatureTests.TemplateSyntax.ScriptTextPage do
  use Hologram.Page

  route "/template-syntax/script-text"

  layout HologramFeatureTests.Components.DefaultLayout

  state :value, :string, default: "/script"

  # The first script's text holds escape sequences JavaScript has to read, not the template. The
  # second one's text starts a tag the value goes on with, so the two together spell the script's
  # end tag. Each script appends its string on each of its runs, so a second entry means the boot
  # patch rebuilt the element instead of adopting it.
  def template do
    ~HOLO"""
    <script>
      window.__scriptTextEscapes ??= [];
      window.__scriptTextEscapes.push("a\nb \"c\" d\\e");
    </script>
    <script>
      window.__scriptTextTag ??= [];
      window.__scriptTextTag.push("<{@value}>");
    </script>
    """
  end
end
