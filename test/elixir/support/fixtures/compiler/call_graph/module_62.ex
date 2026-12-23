# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module62 do
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module60
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module61

  @compile {:inline, my_fun_2: 1}

  def my_fun_1(arg) do
    arg
    |> my_fun_2()
    |> Supervisor.start_link(strategy: :one_for_one)
  end

  defp my_fun_2(arg) do
    [{Module60, arg}, %{id: :my_child, start: {Module61, :start, [arg, 1]}}]
  end
end
