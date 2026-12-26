# credo:disable-for-this-file Credo.Check.Readability.Specs
# A worker with child_spec/1.
defmodule Hologram.Test.Fixtures.Compiler.DynamicCallGate.Module6 do
  def child_spec(module), do: %{id: __MODULE__, start: {__MODULE__, :start_link, [module]}}

  # Calls __changeset__/0 on its parameter.
  def start_link(module), do: {:ok, module.__changeset__()}
end
