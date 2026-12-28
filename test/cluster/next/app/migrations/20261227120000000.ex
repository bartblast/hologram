defmodule HologramClusterTests.Migrations.V20261227120000000 do
  @moduledoc false

  use Hologram.Migration

  update_entity_type HologramClusterTests.Entities.Contact do
    add_attribute :display_name, :string, backfill: "Contact " <> full_name

    delete_attribute :full_name
  end
end
