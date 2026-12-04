defmodule HologramClusterTests.Entities.Trip do
  use Hologram.Entity

  alias HologramClusterTests.Entities.Address
  alias HologramClusterTests.Entities.Guide

  attribute :area, :string
  attribute :name, :string
  attribute :status, :enum, values: [:draft, :booked, :confirmed, :cancelled]

  relationship :address, Address
  relationship :guides, [Guide]
  relationship :leader, Guide, optional: true

  # World-readable, so a synced client is sent these rows at all. Anyone may update one, for the tests
  # that post a batch of writes.
  allow :read
  allow :update
end
