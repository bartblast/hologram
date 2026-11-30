defmodule HologramFeatureTests.Entities.Shoe do
  use Hologram.Entity, sync_mode: :lazy

  attribute :category, :string
  attribute :name, :string
  attribute :public, :boolean, default: true

  role :viewer

  allow :read, when: public == true
  allow :read, to: :viewer
end
