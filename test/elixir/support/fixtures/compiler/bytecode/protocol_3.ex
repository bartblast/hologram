# credo:disable-for-this-file Credo.Check.Readability.Specs
# A protocol with a single implementation, which can't pause. Its consolidated dispatcher has the
# implementation hard-coded.
defprotocol Hologram.Test.Fixtures.Compiler.Bytecode.Protocol3 do
  def run(data)
end

defimpl Hologram.Test.Fixtures.Compiler.Bytecode.Protocol3, for: Integer do
  def run(data), do: {data}
end
