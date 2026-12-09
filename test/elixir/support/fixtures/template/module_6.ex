# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Template.Module6 do
  use Hologram.Component

  alias Hologram.Component
  alias Hologram.Test.Fixtures.Template.Module1

  prop :items, :list

  state :count, :integer

  derived :total, :integer, fn items, count -> length(items) + count end

  @impl Component
  def template do
    ~HOLO"""
    <Module1 a={@items} b={@count} c={@count + @total} d={vars} e={@label} ...{@items}>
      {%for item <- @items}<Module1 a={item} />{/for}
    </Module1>
    """
  end

  derived :label, :string, fn total -> "Total: #{total}" end
end
