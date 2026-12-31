# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.QueryExtractor.Module156 do
  # Helpers a query builder runs for a value, which they get from another module.

  alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module157

  def size, do: Module157.max()

  def size_for(_kind), do: Module157.max()
end
