defmodule HologramFeatureTests.Queries.Page16 do
  use Hologram.Page
  use Hologram.DB

  alias HologramFeatureTests.Entities.Post

  route "/queries/16"

  layout HologramFeatureTests.Components.DefaultLayout

  # The page's only query: another one could bring the deleted post along.
  derived :posts, [Post], &posts_query/0

  def template do
    ~HOLO"""
    <p>
      Posts: <strong id="posts"><code>{Enum.map_join(@posts, ";", &live_replies/1)}</code></strong>
    </p>
    """
  end

  defp bodies(posts) do
    posts
    |> Enum.map(& &1.body)
    |> Enum.sort()
    |> Enum.join("/")
  end

  defp live_replies(post) do
    Enum.map_join(post.live_replies, ",", &"#{&1.body}=#{bodies(&1.replies)}")
  end

  # The filter counts only the live posts under a reply, and the include asks for all of them.
  defp posts_query do
    Post
    |> filter(body == "starter" and any(reply <- live_replies, reply.live_count > 0))
    |> include(live_replies.replies)
  end
end
