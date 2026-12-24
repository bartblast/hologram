# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageToMfaPaths.Module6 do
  use Hologram.Page

  route "/hologram-test-fixtures-mix-tasks-holo-compiler-pagetomfapaths-module6"

  layout Hologram.Test.Fixtures.LayoutFixture

  @impl Page
  def template do
    ~HOLO"""
    Module6 template
    {fun_6a(:abc)}
    """
  end

  def fun_6a(term), do: :io_lib.format("~p", [term])
end
