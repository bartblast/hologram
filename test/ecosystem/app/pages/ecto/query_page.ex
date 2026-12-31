# Puts an Ecto query into state, and its action turns the query into text: the Inspect implementation of
# Ecto.Query calls __schema__/1 on each schema it reads from the query. No client code of this page may
# name the schemas or call a reflection function: the function has to come with the schemas' chunks.
defmodule HologramEcosystemTests.Ecto.QueryPage do
  use Hologram.Page

  import Ecto.Query, only: [from: 2]

  alias HologramEcosystemTests.Ecto.Comment
  alias HologramEcosystemTests.Ecto.Post

  route "/ecto/query"

  layout HologramEcosystemTests.Components.DefaultLayout

  state :query, :any
  state :text, :string

  def init(_params, component, _server) do
    put_state(component, query: query(), text: "")
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="print"> Print </button>
    </p>
    <p>
      Text: <strong id="text">{@text}</strong>
    </p>
    """
  end

  def action(:print, _params, component) do
    put_state(component, :text, inspect(component.state.query))
  end

  # Only the join names the Comment schema.
  def query do
    from post in Post,
      join: comment in Comment,
      on: comment.post_id == post.id,
      where: post.id == ^1,
      order_by: post.id
  end
end
