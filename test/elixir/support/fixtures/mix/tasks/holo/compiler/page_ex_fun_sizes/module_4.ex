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

  # Calls a function that the client can run. It can't pause in any OTP version, since a call to one that
  # can makes a longer function.
  def fun_2(x), do: {:calendar.seconds_to_time(x)}
end
