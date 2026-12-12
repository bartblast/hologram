# credo:disable-for-this-file Credo.Check.Readability.Specs
# A subtask of a task (WriteBatch.Module15), which anyone may write.
defmodule Hologram.Test.Fixtures.WriteBatch.Module16 do
  use Hologram.Entity

  alias Hologram.Test.Fixtures.WriteBatch.Module15

  attribute :title, :string, optional: true

  relationship :task, Module15, optional: true

  allow :create
  allow :delete
  allow :read
  allow :update
end
