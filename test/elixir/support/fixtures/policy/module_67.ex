# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Policy.Module67 do
  use Hologram.Entity, sync_mode: :lazy

  attribute :status, :enum, values: [:draft, :paid, :sent]

  allow :read, when: status == :sent
end
