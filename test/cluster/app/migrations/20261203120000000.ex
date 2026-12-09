defmodule HologramClusterTests.Migrations.V20261203120000000 do
  @moduledoc false

  use Hologram.Migration

  create_entity_type HologramClusterTests.Entities.Guide do
    add_attribute :name, :string
  end

  create_entity_type HologramClusterTests.Entities.Trip do
    add_attribute :city, :string
    add_attribute :note, :string, optional: true
    add_attribute :status, :enum, values: [:draft, :booked]
    add_attribute :title, :string

    add_relationship :driver, HologramClusterTests.Entities.Guide, optional: true
    add_relationship :guide, HologramClusterTests.Entities.Guide, optional: true
    add_relationship :leader, HologramClusterTests.Entities.Guide, optional: true
  end
end
