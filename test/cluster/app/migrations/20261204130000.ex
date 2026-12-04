defmodule HologramClusterTests.Migrations.V20261204130000 do
  @moduledoc false

  use Hologram.Migration

  modify_entity HologramClusterTests.Entities.Book do
    reorder_enum_values :status, [:open, :unread, :finished]
  end
end
