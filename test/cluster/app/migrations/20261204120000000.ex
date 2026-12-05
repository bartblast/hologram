defmodule HologramClusterTests.Migrations.V20261204120000000 do
  @moduledoc false

  use Hologram.Migration

  create_entity_type HologramClusterTests.Entities.Shelf do
    add_attribute :name, :string
  end

  create_entity_type HologramClusterTests.Entities.Book do
    add_attribute :lent, :boolean
    add_attribute :status, :enum, values: [:unread, :open, :finished]
    add_attribute :title, :string

    add_relationship :shelf, HologramClusterTests.Entities.Shelf
  end
end
