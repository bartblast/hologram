defmodule HologramFeatureTests.Entities.Remark do
  use Hologram.Entity, sync_mode: :lazy

  alias HologramFeatureTests.Entities.Lounge

  attribute :body, :string
  attribute :public, :boolean, default: true

  relationship :lounge, Lounge
  relationship :parent, __MODULE__, optional: true
  relationship :replies, [__MODULE__], inverse: parent

  derived :reply_count, :integer, fn replies -> count(replies) end

  allow :read, when: public == true
  allow :read, to: {:member, lounge}
end
