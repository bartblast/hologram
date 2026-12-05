defmodule HologramFeatureTests.Entities.WikiPage do
  use Hologram.Entity

  attribute :public, :boolean, default: false
  attribute :title, :string

  # A visitor reads only the public pages, and any signed-in user reads and updates every page.
  allow :read, when: public == true or signed_in()
  allow :update, when: signed_in()
end
