# credo:disable-for-this-file Credo.Check.Readability.Specs
# A project its tasks (WriteBatch.Module15) and boards (WriteBatch.Module17) point at, which anyone
# may write, and read unless it's hidden.
defmodule Hologram.Test.Fixtures.WriteBatch.Module14 do
  use Hologram.Entity

  attribute :code, :string, optional: true, unique: true
  attribute :due_on, :date, optional: true, unique: true
  attribute :hidden, :boolean, default: false
  attribute :name, :string, optional: true

  allow :create
  allow :delete
  allow :read, when: hidden == false
  allow :update
end
