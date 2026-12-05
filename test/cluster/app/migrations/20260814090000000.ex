defmodule HologramClusterTests.Migrations.V20260814090000000 do
  @moduledoc false

  use Hologram.Migration

  create_entity_type HologramClusterTests.Entities.Item do
    add_attribute :title, :string
  end
end
