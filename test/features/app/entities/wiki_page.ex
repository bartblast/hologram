defmodule HologramFeatureTests.Entities.WikiPage do
  use Hologram.Entity

  attribute :public, :boolean, default: false
  attribute :title, :string

  # A visitor reads only the public pages, and any logged-in user reads and updates every page.
  allow :read, when: public == true or logged_in()
  allow :update, when: logged_in()
end
