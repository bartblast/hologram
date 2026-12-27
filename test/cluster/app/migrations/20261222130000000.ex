defmodule HologramClusterTests.Migrations.V20261222130000000 do
  @moduledoc false

  use Hologram.Migration

  update_entity_type HologramClusterTests.Entities.Contact do
    add_attribute :full_name, :string, backfill: first_name <> " " <> last_name

    add_attribute :manager_name, :string,
      optional: true,
      backfill: manager.first_name <> " " <> manager.last_name

    delete_attribute :first_name
    delete_attribute :last_name
  end
end
