# credo:disable-for-this-file Credo.Check.Readability.Specs
# A protocol that falls back to Any, with an implementation for one built-in type and none for a
# struct.
defprotocol Hologram.Test.Fixtures.Compiler.Bytecode.Protocol1 do
  @fallback_to_any true

  def run(data)
end

defimpl Hologram.Test.Fixtures.Compiler.Bytecode.Protocol1, for: Integer do
  def run(data), do: data
end

defimpl Hologram.Test.Fixtures.Compiler.Bytecode.Protocol1, for: Any do
  def run(data), do: data
end
