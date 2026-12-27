# credo:disable-for-this-file Credo.Check.Readability.Specs
defimpl Hologram.Test.Fixtures.Compiler.CallGraph.Protocol2,
  for: Hologram.Test.Fixtures.Compiler.CallGraph.Module53 do
  def my_fun(data), do: data.schema.__changeset__()
end
