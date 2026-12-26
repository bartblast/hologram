defmodule HologramFeatureTests.Queries.Page15 do
  use Hologram.Page
  use Hologram.DB

  alias HologramFeatureTests.Entities.Message

  route "/queries/15"

  layout HologramFeatureTests.Components.DefaultLayout

  # The page's only query: another one could bring the draft along.
  derived :messages, [Message], &messages_query/0

  def template do
    ~HOLO"""
    <p>
      Messages: <strong id="messages"><code>{Enum.map_join(@messages, ";", &recent_messages/1)}</code></strong>
    </p>
    """
  end

  # The filter reads the draft of the message's channel, and the included recent messages leave it
  # out - two parts of one query needing different rows of one set.
  defp messages_query do
    Message
    |> filter(position > 0 and any(message <- channel.messages, message.position == 0))
    |> include(channel.recent_messages)
    |> sort(position)
  end

  defp recent_messages(message) do
    "#{message.body}=#{Enum.map_join(message.channel.recent_messages, "/", & &1.body)}"
  end
end
