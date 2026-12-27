# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.QueryChains.Module11 do
  # Derived fields whose queries start at an alias and at a module attribute.

  use Hologram.Component
  use Hologram.DB

  alias Hologram.Test.Fixtures.Entity.Module2

  @entity Module2

  derived :from_alias, [Module2], fn ->
    Module2
    |> filter(a == true)
    |> sort(created_at)
    |> take(5)
  end

  derived :from_attribute, [Module2], fn ->
    @entity
    |> filter(b == 1)
    |> sort(a)
    |> take(5)
  end

  @impl Component
  def template do
    ~HOLO""
  end
end
