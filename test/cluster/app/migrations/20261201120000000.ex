defmodule HologramClusterTests.Migrations.V20261201120000000 do
  @moduledoc false

  use Hologram.Migration

  create_entity_type HologramClusterTests.Entities.Ticket do
    add_attribute :status, :enum, values: [:open, :closed]
    add_attribute :subject, :string
  end
end
