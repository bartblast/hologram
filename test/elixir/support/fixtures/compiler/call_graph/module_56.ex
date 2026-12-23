# credo:disable-for-this-file Credo.Check.Consistency.ExceptionNames
# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module56 do
  defexception [:schema]

  @impl Exception
  def message(error) do
    inspect(error.schema.__changeset__())
  end
end
