# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module2 do
  def raising_guard_without_next_clause(x) when hd(x) === 1, do: :first
end
