defmodule HologramFeatureTests.Entities.Message do
  use Hologram.Entity

  alias HologramFeatureTests.Entities.Channel
  alias HologramFeatureTests.Entities.Label
  alias HologramFeatureTests.Queries

  @draft_position 0

  attribute :body, :string
  attribute :position, :integer

  relationship :channel, Channel, optional: true
  relationship :labels, [Label]

  derived :later_count, :integer, fn channel, position ->
    Queries.later_count(channel, position)
  end

  derived :status, :enum, [values: [:draft, :sent]], fn position ->
    query(if position > ^@draft_position, do: :sent, else: :draft)
  end

  derived :summary, :string, fn body, channel -> query(body <> " in " <> channel.name) end

  allow :read
  allow :update
end
