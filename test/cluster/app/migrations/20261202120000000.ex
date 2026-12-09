defmodule HologramClusterTests.Migrations.V20261202120000000 do
  @moduledoc false

  use Hologram.Migration

  update_entity_type HologramClusterTests.Entities.Ticket do
    rename_attribute :subject, :title
    add_enum_value :status, :archived
  end
end
