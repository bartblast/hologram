defmodule HologramClusterTests.Migrations.V20261205140000000 do
  @moduledoc false

  use Hologram.Migration

  create_entity_type HologramClusterTests.Entities.Parcel do
    add_attribute :label, :string
    add_attribute :moves, :integer, default: 0
    add_attribute :sent_at, :datetime, optional: true
    add_attribute :status, :enum, values: [:packed, :sent]

    add_relationship :box, HologramClusterTests.Entities.Parcel, optional: true
    add_relationship :guides, [HologramClusterTests.Entities.Guide]
    add_relationship :parts, [HologramClusterTests.Entities.Parcel]
  end
end
