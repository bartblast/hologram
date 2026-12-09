defmodule HologramClusterTests.Migrations.V20260901120000000 do
  @moduledoc false

  use Hologram.Migration

  create_entity_type HologramClusterTests.Entities.User do
    add_attribute :email, :string
  end

  set_user_entity_type HologramClusterTests.Entities.User
end
