# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Mutation.Module10 do
  use Hologram.Entity

  alias Hologram.Test.Fixtures.Mutation.Module9

  attribute :title, :string, optional: true

  relationship :gate, Module9, optional: true
  relationship :place, Module9, optional: true

  allow :read
  allow :create, when: gate_id == nil or gate.city == "open"
  allow :update, only: [place], when: title == "open"
end
