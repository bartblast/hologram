defmodule HologramClusterTests.Migrations.V20260820120000 do
  @moduledoc false

  use Hologram.Migration

  change_entity HologramClusterTests.Entities.Item do
    add_attribute :memo, :string, optional: true
  end
end
