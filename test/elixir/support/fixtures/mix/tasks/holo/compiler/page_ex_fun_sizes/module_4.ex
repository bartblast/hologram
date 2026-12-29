# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageExFunSizes.Module4 do
  use Hologram.Page

  route "/hologram-test-fixtures-mix-tasks-holo-compiler-pageexfilesizes-module4"

  layout Hologram.Test.Fixtures.LayoutFixture

  @impl Page
  def template do
    ~HOLO"""
    {fun_1(@x)}, {fun_2(@x)}
    """
  end

  # Calls a function that only the server can run.
  def fun_1(x), do: {:gen_tcp.close(x)}

  # Calls a function that the client can run.
  def fun_2(x), do: {:calendar.gregorian_seconds_to_datetime(x)}
end
