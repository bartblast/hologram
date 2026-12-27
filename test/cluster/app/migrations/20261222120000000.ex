defmodule HologramClusterTests.Migrations.V20261222120000000 do
  @moduledoc false

  use Hologram.Migration

  create_entity_type HologramClusterTests.Entities.Contact do
    add_attribute :first_name, :string
    add_attribute :last_name, :string

    add_relationship :manager, HologramClusterTests.Entities.Contact, optional: true
  end
end
