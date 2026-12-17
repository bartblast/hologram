# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageToMfaPaths.Module4 do
  use Hologram.Page

  route "/hologram-test-fixtures-mix-tasks-holo-compiler-pagetomfapaths-module4"

  layout Hologram.Test.Fixtures.LayoutFixture

  @impl Page
  def template do
    ~HOLO"""
    Module4 template
    {fun_4a(:queue.new())}
    """
  end

  def fun_4a(queue), do: :queue.get(queue)
end
