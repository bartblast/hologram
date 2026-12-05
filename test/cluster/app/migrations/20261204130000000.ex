defmodule HologramClusterTests.Migrations.V20261204130000000 do
  @moduledoc false

  use Hologram.Migration

  update_entity_type HologramClusterTests.Entities.Book do
    reorder_enum_values :status, [:open, :unread, :finished]
  end
end
