defmodule HologramClusterTests.Migrations.V20261205120000 do
  @moduledoc false

  use Hologram.Migration

  modify_entity HologramClusterTests.Entities.Ticket do
    reorder_enum_values :status, [:archived, :open, :closed]
  end
end
