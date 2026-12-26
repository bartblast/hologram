# Only the String.Chars implementation of OwnReflectionFixture calls this module, and passes it a
# module written in the code. A caller passing a module read from state would make the page's bundle
# ship the function called here. The function must not be __schema__/2, which only the message/1 of
# BroadcastExceptionFixture may call on a module it doesn't name.
defmodule HologramFeatureTests.OwnReflectionHelper do
  def fields(module), do: module.__schema__(:fields)
end
