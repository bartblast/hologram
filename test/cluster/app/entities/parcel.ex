defmodule HologramClusterTests.Entities.Parcel do
  use Hologram.Entity

  alias HologramClusterTests.Entities.Guide
  alias HologramClusterTests.Entities.Parcel

  attribute :label, :string
  attribute :moves, :integer, default: 0
  attribute :sent_at, :datetime, optional: true
  attribute :status, :enum, values: [:packed, :sent]

  relationship :box, Parcel, optional: true
  relationship :guides, [Guide]
  relationship :parts, [Parcel]

  # Anyone may write and read one, as the tab that is recorded has no user.
  allow :create
  allow :delete
  allow :read
  allow :update
end
