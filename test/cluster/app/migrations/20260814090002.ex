defmodule HologramClusterTests.Migrations.V20260814090002 do
  @moduledoc false

  use Hologram.Migration

  modify_entity HologramClusterTests.Entities.Item do
    modify_attribute :slug, optional: false
  end
end
