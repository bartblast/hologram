defmodule HologramFeatureTests.TemplateSyntax.PublicCommentBlocksPage do
  use Hologram.Page

  route "/template-syntax/public-comment-blocks"

  layout HologramFeatureTests.Components.DefaultLayout

  state :enabled?, :boolean, default: true
  state :items, :list, default: [1, 2]

  def action(:change_state, _params, component) do
    put_state(component, enabled?: false, items: [3, 4, 5])
  end

  # The script runs while the document is still parsing, before the runtime boots, so what it
  # records is the comment the server wrote rather than the client's render of it.
  def template do
    ~HOLO"""
    <div id="public_comment"><!-- a {%if @enabled?}b{%else}c{/if} d{%for item <- @items} {item}{/for} e --><span id="after_comment">after comment</span></div>
    <script>
      window.__publicComment = document.getElementById("public_comment").firstChild.data;
    </script>
    <button $click="change_state">Change state</button>
    """
  end
end
