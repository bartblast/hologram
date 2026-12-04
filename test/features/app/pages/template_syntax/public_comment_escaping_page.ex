defmodule HologramFeatureTests.TemplateSyntax.PublicCommentEscapingPage do
  use Hologram.Page

  route "/template-syntax/public-comment-escaping"

  layout HologramFeatureTests.Components.DefaultLayout

  state :value, :string, default: "1 < 2"

  def action(:change_value, _params, component) do
    put_state(component, :value, "3 > 2")
  end

  # Each character the server escapes, in the comment's own text and in the value. The script runs
  # while the document is still parsing, before the runtime boots, so what it records is the
  # comment the server wrote rather than the client's render of it.
  def template do
    ~HOLO"""
    <div id="public_comment"><!-- a & b <br /> "c" 'd' {@value} --></div>
    <script>
      window.__publicComment = document.getElementById("public_comment").firstChild.data;
    </script>
    <button $click="change_value">Change value</button>
    """
  end
end
