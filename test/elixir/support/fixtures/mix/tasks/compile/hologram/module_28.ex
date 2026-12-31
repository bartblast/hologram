# credo:disable-for-this-file Credo.Check.Readability.Specs
# An implementation of the protocol a page calls, for an exception that only the runtime's error code
# names.
defimpl Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module14, for: ArithmeticError do
  def label(_error), do: "arithmetic error"
end
