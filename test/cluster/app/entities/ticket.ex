defmodule HologramClusterTests.Entities.Ticket do
  use Hologram.Entity, sync_mode: :lazy

  attribute :status, :enum, values: [:archived, :open, :closed, :waiting]
  attribute :title, :string

  # World-readable, so a synced client is sent the rows its queries read.
  allow :read
end
