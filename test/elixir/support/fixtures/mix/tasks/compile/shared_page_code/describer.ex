# credo:disable-for-this-file Credo.Check.Readability.Specs
# A protocol that Page1 and Page2 call. A page that calls it reaches the implementations for all
# built-in types.
defprotocol Hologram.Test.Fixtures.Mix.Tasks.Compile.SharedPageCode.Describer do
  def describe(value)
end

defimpl Hologram.Test.Fixtures.Mix.Tasks.Compile.SharedPageCode.Describer, for: Integer do
  def describe(_value), do: "integer description"
end

defimpl Hologram.Test.Fixtures.Mix.Tasks.Compile.SharedPageCode.Describer, for: Atom do
  def describe(_value), do: "atom description"
end
