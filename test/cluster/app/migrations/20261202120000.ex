defmodule HologramClusterTests.Migrations.V20261202120000 do
  @moduledoc false

  use Hologram.Migration

  modify_entity HologramClusterTests.Entities.Ticket do
    rename_attribute :subject, :title
    add_enum_value :status, :archived
  end
end
