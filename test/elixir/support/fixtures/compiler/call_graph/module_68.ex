# credo:disable-for-this-file Credo.Check.Consistency.ExceptionNames
# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module68 do
  defexception [:schema]

  @impl Exception
  def message(error) do
    inspect(error.schema.__schema__(:type, :my_field))
  end
end
