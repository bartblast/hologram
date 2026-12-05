defmodule HologramClusterTests.Migrations.V20261205120000000 do
  @moduledoc false

  use Hologram.Migration

  update_entity_type HologramClusterTests.Entities.Ticket do
    reorder_enum_values :status, [:archived, :open, :closed]
  end
end
