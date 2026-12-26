# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageExFunSizes.Module3 do
  use Hologram.Page

  route "/hologram-test-fixtures-mix-tasks-holo-compiler-pageexfilesizes-module3"

  layout Hologram.Test.Fixtures.LayoutFixture

  # Calls a standard library function, which is compiled, and one that is ported by hand.
  @impl Page
  def template do
    ~HOLO"""
    {Integer.digits(123, 10)}, {Code.ensure_compiled(Integer)}
    """
  end
end
