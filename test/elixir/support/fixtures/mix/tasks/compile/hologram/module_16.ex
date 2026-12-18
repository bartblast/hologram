# credo:disable-for-this-file Credo.Check.Readability.Specs
# A struct type with an implementation of the protocol a page calls, which no page's code names.
defmodule Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module16 do
  defstruct []
end

defimpl Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module14,
  for: Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module16 do
  def label(_struct), do: "struct"
end
