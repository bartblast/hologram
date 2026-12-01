# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Template.Module8 do
  import Hologram.Template

  alias Hologram.Test.Fixtures.Template.Module1

  def template do
    ~HOLO"<Module1 a={@x} b={vars} />"
  end
end
