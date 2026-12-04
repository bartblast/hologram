defmodule HologramClusterTests.Migrations.V20260821120000000 do
  @moduledoc false

  use Hologram.Migration

  update_entity_type HologramClusterTests.Entities.Item do
    delete_attribute :memo
  end
end
