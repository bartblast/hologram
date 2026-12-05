defmodule HologramClusterTests.Migrations.V20260820120000000 do
  @moduledoc false

  use Hologram.Migration

  update_entity_type HologramClusterTests.Entities.Item do
    add_attribute :memo, :string, optional: true
  end
end
