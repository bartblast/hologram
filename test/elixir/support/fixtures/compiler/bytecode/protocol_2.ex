# credo:disable-for-this-file Credo.Check.Readability.Specs
# A protocol with an implementation for Any only, which can't pause. Its consolidated dispatcher has
# the implementation hard-coded and never raises.
defprotocol Hologram.Test.Fixtures.Compiler.Bytecode.Protocol2 do
  @fallback_to_any true

  def run(data)
end

defimpl Hologram.Test.Fixtures.Compiler.Bytecode.Protocol2, for: Any do
  def run(data), do: {data}
end
