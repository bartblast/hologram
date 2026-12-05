# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Policy.Module69 do
  use Hologram.Entity, sync_mode: :lazy

  attribute :public, :boolean, default: false

  allow :read, when: public == true or signed_in()
end
