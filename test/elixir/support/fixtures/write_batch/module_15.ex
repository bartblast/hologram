# credo:disable-for-this-file Credo.Check.Readability.Specs
# A task of a project (WriteBatch.Module14), which may name a second project it came from, and
# which anyone may write.
defmodule Hologram.Test.Fixtures.WriteBatch.Module15 do
  use Hologram.Entity

  alias Hologram.Test.Fixtures.WriteBatch.Module14

  attribute :title, :string, optional: true

  relationship :origin, Module14, optional: true
  relationship :project, Module14, optional: true

  allow :create
  allow :delete
  allow :read
  allow :update
end
