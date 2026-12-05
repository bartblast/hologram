defmodule HologramClusterTests.Migrations.V20260814090001000 do
  @moduledoc false

  use Hologram.Migration

  update_entity_type HologramClusterTests.Entities.Item do
    add_attribute :slug, :string, optional: true
  end
end
