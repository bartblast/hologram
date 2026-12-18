# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module47 do
  @compile {:inline, my_fun_3: 1}

  def my_fun_1(module) do
    module.__changeset__()
  end

  def my_fun_2(module) do
    my_fun_3(module)
  end

  defp my_fun_3(module) do
    module.__schema__(:fields)
  end
end
