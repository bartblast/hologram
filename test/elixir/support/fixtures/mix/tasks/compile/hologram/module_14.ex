# credo:disable-for-this-file Credo.Check.Readability.Specs
# A protocol a page calls, with an implementation for a built-in type.
defprotocol Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module14 do
  def label(data)
end

defimpl Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module14, for: Integer do
  def label(_data), do: "integer"
end
