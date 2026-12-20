defmodule HologramPagesBenchmark.Entities.Product do
  use Hologram.Entity

  attribute :category, :enum,
    values: [:books, :games, :garden, :kitchen, :music, :outdoor, :tools, :toys]

  attribute :featured, :boolean, default: false
  attribute :name, :string
  attribute :position, :integer
  attribute :price, :integer
  attribute :stock, :integer

  # Public, so every load's browser holds every product without logging in, and any visitor may
  # feature one, which the featured page's action does.
  allow :read
  allow :update
end
