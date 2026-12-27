defmodule HologramSyncTests.Entities.Board do
  use Hologram.Entity

  alias HologramSyncTests.Entities.Card
  alias HologramSyncTests.Entities.Space

  attribute :archived, :boolean, default: false
  attribute :name, :string, unique: true

  relationship :cards, [Card], inverse: board
  relationship :space, Space

  role :viewer

  allow :read, to: :viewer

  allow :read,
    when: archived == false and any(member <- space.members, member.user_id == user_id())

  allow :read_roles, to: :viewer

  allow :update,
    as: :rename,
    only: [name],
    when: archived == false and any(member <- space.members, member.user_id == user_id())
end
