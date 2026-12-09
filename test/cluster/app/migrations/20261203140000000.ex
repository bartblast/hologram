defmodule HologramClusterTests.Migrations.V20261203140000000 do
  @moduledoc false

  use Hologram.Migration

  create_entity_type HologramClusterTests.Entities.Address do
    add_attribute :city, :string
  end

  update_entity_type HologramClusterTests.Entities.Trip do
    add_relationship :address, HologramClusterTests.Entities.Address, backfill: create(city: city)
    delete_attribute :city, old_clients_get: address.city

    add_attribute :area, :string, min_length: 0, backfill: coalesce(at(split(title, ": "), 0), "")
    add_attribute :name, :string, min_length: 0, backfill: coalesce(at(split(title, ": "), 1), "")
    delete_attribute :title, old_clients_get: area <> ": " <> name

    # No option on :cancelled, so the tabs of the model before don't see the rows holding it.
    add_enum_value :status, :confirmed, old_clients_get: :booked
    add_enum_value :status, :cancelled

    delete_relationship :driver, old_clients_get: leader

    update_relationship :guide, type: [HologramClusterTests.Entities.Guide], optional: false
    rename_relationship :guide, :guides
  end
end
