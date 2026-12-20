defmodule HologramPagesBenchmark.Migrations.V20261218165110464 do
  @moduledoc false

  use Hologram.Migration

  create_entity_type HologramPagesBenchmark.Entities.Bundle do
    add_attribute :discount, :integer, in: 0..50
    add_attribute :name, :string, format: ~r/^[A-Za-z0-9 ]+$/, max_length: 40, min_length: 3
    add_attribute :position, :integer, optional: true
    add_relationship :lead, HologramPagesBenchmark.Entities.Product
    add_relationship :products, [HologramPagesBenchmark.Entities.Product]
  end
end
