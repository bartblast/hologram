defmodule HologramNoUserTests.Entities.Project do
  use Hologram.Entity

  alias HologramNoUserTests.Entities.Milestone

  attribute :name, :string

  relationship :milestones, [Milestone], inverse: project

  allow :delete, when: none(milestones)
  allow :read
end
