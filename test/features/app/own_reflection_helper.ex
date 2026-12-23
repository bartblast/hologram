# Only the String.Chars implementation of OwnReflectionFixture calls this module, and passes it a
# module written in the code. A caller passing a module read from state would make the page's bundle
# ship the function called here, and the own type scenario would silently stop testing the chunk.
defmodule HologramFeatureTests.OwnReflectionHelper do
  def field_type(module, field), do: module.__schema__(:type, field)
end
