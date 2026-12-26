# credo:disable-for-this-file Credo.Check.Readability.Specs
# A worker with no child_spec/1.
defmodule Hologram.Test.Fixtures.Compiler.DynamicCallGate.Module5 do
  # Calls __changeset__/0 on its parameter. Its name doesn't start with start.
  def build(module), do: {:ok, module.__changeset__()}

  # Named like a page's init/3, which runs only on the server. Calls __changeset__/0 on its first
  # parameter.
  def init(module, _component, _server), do: {:ok, module.__changeset__()}

  # Calls __changeset__/0 on its parameter.
  def start_link(module), do: {:ok, module.__changeset__()}

  # Calls __changeset__/0 on its first parameter. There's no start_with_opts/1.
  def start_with_opts(module, _opts), do: {:ok, module.__changeset__()}
end
