# credo:disable-for-this-file Credo.Check.Readability.Specs
# A worker with no child_spec/1.
defmodule Hologram.Test.Fixtures.Compiler.DynamicCallGate.Module5 do
  # Calls __changeset__/0 on its parameter.
  def start_link(module), do: {:ok, module.__changeset__()}
end
