defmodule HologramClusterTests.Migrations.V20260814090003000 do
  @moduledoc false

  use Hologram.Migration

  update_entity_type HologramClusterTests.Entities.Item do
    add_relationship :parent, HologramClusterTests.Entities.Item, optional: true
  end
end
