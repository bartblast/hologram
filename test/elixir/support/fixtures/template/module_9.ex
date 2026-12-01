# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Template.Module9 do
  use Hologram.Component

  alias Hologram.Test.Fixtures.Template.Module1

  prop :item, :integer

  derived :label, :integer, fn item -> item end

  state :count, :integer
end
