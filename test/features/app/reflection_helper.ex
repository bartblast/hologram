# Calls a reflection function on its parameter, so its callers decide whether the function ships.
defmodule HologramFeatureTests.ReflectionHelper do
  def build(module), do: module.__changeset__()
end
