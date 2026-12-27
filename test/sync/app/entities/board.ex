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

  # The one rule whose verdict both a grant and a membership can move. Nothing the test writes goes
  # through it.
  allow :update,
    as: :archive,
    only: [archived],
    to: :viewer,
    when: any(member <- space.members, member.user_id == user_id())

  allow :update,
    as: :rename,
    only: [name],
    when: archived == false and any(member <- space.members, member.user_id == user_id())
end
