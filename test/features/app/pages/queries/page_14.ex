defmodule HologramFeatureTests.Queries.Page14 do
  use Hologram.Page
  use Hologram.DB

  alias HologramFeatureTests.Entities.Label
  alias HologramFeatureTests.Entities.Message

  route "/queries/14"

  layout HologramFeatureTests.Components.DefaultLayout

  derived :labels, [Label], &labels_query/0
  derived :messages, [Message], &messages_query/0

  def template do
    ~HOLO"""
    <p>
      <button $click="unsend_hi">Unsend hi</button>
    </p>
    <p>
      Sent counts: <strong id="sent_counts"><code>{sent_counts(@labels)}</code></strong>
    </p>
    <p>
      Statuses: <strong id="statuses"><code>{statuses(@messages)}</code></strong>
    </p>
    """
  end

  # Turns the message into a draft, which both its status and its labels' sent counts read.
  def action(:unsend_hi, _params, component) do
    Message
    |> filter(body == "hi")
    |> one()
    |> DB.read()
    |> put_attribute(position: 0)
    |> DB.update!()

    component
  end

  defp labels_query do
    Label
    |> sort(name)
    |> include(sent_count)
  end

  defp messages_query do
    Message
    |> sort(body)
    |> include(status)
  end

  defp sent_counts(labels) do
    Enum.map_join(labels, ",", &"#{&1.name}:#{&1.sent_count}")
  end

  defp statuses(messages) do
    Enum.map_join(messages, ",", &"#{&1.body}:#{&1.status}")
  end
end
