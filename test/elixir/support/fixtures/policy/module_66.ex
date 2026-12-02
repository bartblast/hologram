# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Policy.Module66 do
  use Hologram.Entity, sync_mode: :lazy

  attribute :public, :boolean, default: false

  role :viewer

  allow :read, when: public == true
  allow :read, to: :viewer
end
