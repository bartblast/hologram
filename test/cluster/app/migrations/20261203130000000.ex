defmodule HologramClusterTests.Migrations.V20261203130000000 do
  @moduledoc false

  use Hologram.Migration

  # No option, so the tabs of the model before have to reload.
  update_entity_type HologramClusterTests.Entities.Trip do
    delete_attribute :note
  end
end
