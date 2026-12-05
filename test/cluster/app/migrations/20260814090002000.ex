defmodule HologramClusterTests.Migrations.V20260814090002000 do
  @moduledoc false

  use Hologram.Migration

  update_entity_type HologramClusterTests.Entities.Item do
    update_attribute :slug, optional: false
  end
end
