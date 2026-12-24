defmodule HologramFeatureTests.Entities.Post do
  use Hologram.Entity

  attribute :body, :string
  attribute :deleted, :boolean, default: false

  relationship :parent, __MODULE__, optional: true
  relationship :replies, [__MODULE__], inverse: parent

  derived :live_count, :integer, fn replies ->
    replies
    |> filter(deleted == false)
    |> count()
  end

  derived :live_replies, [__MODULE__], fn replies -> filter(replies, deleted == false) end

  allow :read
end
