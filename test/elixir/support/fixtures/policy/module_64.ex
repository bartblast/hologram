# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Policy.Module64 do
  use Hologram.Entity

  alias Hologram.Test.Fixtures.Policy.Module58

  attribute :archived, :boolean, default: false

  relationship :parent, Hologram.Test.Fixtures.Policy.Module64, optional: true
  relationship :project, Module58, optional: true

  allow :read
  allow :create, when: project.archived != true and parent.archived != true
end
