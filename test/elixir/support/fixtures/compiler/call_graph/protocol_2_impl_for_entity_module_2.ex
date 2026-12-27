# credo:disable-for-this-file Credo.Check.Readability.Specs
defimpl Hologram.Test.Fixtures.Compiler.CallGraph.Protocol2,
  for: Hologram.Test.Fixtures.Entity.Module2 do
  def my_fun(data), do: data.a.__schema__(:fields)
end
