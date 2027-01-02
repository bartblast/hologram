# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageExFunSizes.Module5 do
  use Hologram.Page

  route "/hologram-test-fixtures-mix-tasks-holo-compiler-pageexfilesizes-module5"

  layout Hologram.Test.Fixtures.LayoutFixture

  @impl Page
  def template do
    ~HOLO"""
    {fun_1(@fun)}
    """
  end

  # Calls a fun, so it can pause.
  def fun_1(fun), do: {fun.(1)}
end
