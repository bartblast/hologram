defmodule HologramClusterTests.Migrations.V20261205130000000 do
  @moduledoc false

  use Hologram.Migration

  update_entity_type HologramClusterTests.Entities.Ticket do
    add_enum_value :status, :waiting, old_clients_get: :open
  end
end
