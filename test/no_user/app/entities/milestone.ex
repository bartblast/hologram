defmodule HologramNoUserTests.Entities.Milestone do
  use Hologram.Entity

  alias HologramNoUserTests.Entities.Project

  relationship :project, Project

  # No read line, so no browser ever holds a milestone, and only the server can tell whether a
  # project has any.
end
