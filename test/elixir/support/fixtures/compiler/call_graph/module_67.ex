# credo:disable-for-this-file Credo.Check.Readability.Specs
# Lists children by child specs that don't write out their start functions.
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module67 do
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module64

  @compile {:inline, my_fun_3: 1}

  def my_fun_1(module, arg) do
    Supervisor.start_link([%{id: :my_child, start: {module, :start, [arg, 1]}}],
      strategy: :one_for_one
    )
  end

  def my_fun_2(args) do
    args
    |> my_fun_3()
    |> Supervisor.start_link(strategy: :one_for_one)
  end

  defp my_fun_3(args), do: [%{id: :my_child, start: {Module64, :start, args}}]
end
