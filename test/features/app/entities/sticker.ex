defmodule HologramFeatureTests.Entities.Sticker do
  use Hologram.Entity

  attribute :name, :string

  allow :read
end
