defmodule HologramClusterTests.Migrations.V20261118120000000 do
  @moduledoc false

  use Hologram.Migration

  update_entity_type HologramClusterTests.Entities.Item do
    rename_relationship :parent, :container
  end
end
