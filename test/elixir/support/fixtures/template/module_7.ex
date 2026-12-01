# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Template.Module7 do
  use Hologram.Page

  alias Hologram.Page
  alias Hologram.Test.Fixtures.Template.Module1

  route "/hologram-test-fixtures-template-module7/:id"

  param :id, :integer

  layout Module1

  state :count, :integer

  derived :label, :string, fn id -> "Label #{id}" end

  @impl Page
  def template do
    ~HOLO"<Module1 a={@id} b={@count} c={@label} />"
  end
end
