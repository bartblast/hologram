# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageToMfaPaths.Module5 do
  use Hologram.Page

  route "/hologram-test-fixtures-mix-tasks-holo-compiler-pagetomfapaths-module5"

  layout Hologram.Test.Fixtures.LayoutFixture

  @impl Page
  def template do
    ~HOLO"""
    Module5 template
    {fun_5a(:abc)}
    """
  end

  def fun_5a(term), do: :io_lib.format("~s", [term])
end
