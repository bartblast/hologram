# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Policy.Module68 do
  use Hologram.Entity, sync_mode: :lazy

  allow :read, when: logged_in()
end
