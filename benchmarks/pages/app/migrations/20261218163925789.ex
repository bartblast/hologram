defmodule HologramPagesBenchmark.Migrations.V20261218163925789 do
  @moduledoc false

  use Hologram.Migration

  create_entity_type HologramPagesBenchmark.Entities.Product do
    add_attribute :category, :enum,
      values: [:books, :games, :garden, :kitchen, :music, :outdoor, :tools, :toys]

    add_attribute :featured, :boolean, default: false
    add_attribute :name, :string
    add_attribute :position, :integer
    add_attribute :price, :integer
    add_attribute :stock, :integer
  end
end
