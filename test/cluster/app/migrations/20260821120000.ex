defmodule HologramClusterTests.Migrations.V20260821120000 do
  @moduledoc false

  use Hologram.Migration

  modify_entity HologramClusterTests.Entities.Item do
    delete_attribute :memo
  end
end
