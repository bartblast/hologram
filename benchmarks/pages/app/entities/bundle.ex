defmodule HologramPagesBenchmark.Entities.Bundle do
  use Hologram.Entity

  alias HologramPagesBenchmark.Entities.Product

  attribute :discount, :integer, in: 0..50
  attribute :name, :string, min_length: 3, max_length: 40, format: ~r/^[A-Za-z0-9 ]+$/

  # Set on the seeded bundles only, so seeding finds the ones it made. The bundles page creates
  # its own without one.
  attribute :position, :integer, optional: true

  relationship :lead, Product
  relationship :products, [Product]

  # Public, so every load's browser holds every bundle, and any visitor may create, edit and
  # delete one, which the bundles page's actions do.
  allow :create
  allow :delete
  allow :read
  allow :update
end
