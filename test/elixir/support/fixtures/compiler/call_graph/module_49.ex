# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module49 do
  @compile {:inline, my_fun_3: 2}

  def my_fun_1(module, schema) do
    module.build(schema)
  end

  def my_fun_2(module, schema) do
    my_fun_3(module, schema)
  end

  defp my_fun_3(module, schema) do
    module.build_inlined(schema)
  end
end
