# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Policy.Module65 do
  use Hologram.Entity, sync_mode: :lazy

  alias Hologram.Test.Fixtures.Policy.Module5

  relationship :parent, Module5, optional: true

  allow :read, when: parent.parent.public == true
  allow :update, when: parent.parent.author_id == user_id()
  allow :delete, when: parent.parent.priority == 1
end
