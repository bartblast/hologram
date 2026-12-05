defmodule HologramClusterTests.Entities.Book do
  use Hologram.Entity, sync_mode: :lazy

  alias HologramClusterTests.Entities.Shelf

  attribute :lent, :boolean
  attribute :status, :enum, values: [:open, :unread, :finished]
  attribute :title, :string

  relationship :shelf, Shelf

  # World-readable, so a synced client is sent the rows its queries read.
  allow :read
end
