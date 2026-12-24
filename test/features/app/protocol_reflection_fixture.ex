# No client code names this module: the protocol reflection page puts a struct of it into the state
# in init/3. Its String.Chars implementation calls __changeset__/0 on a module it reads from the
# struct, and is the only code the page can run that calls that function.
defmodule HologramFeatureTests.ProtocolReflectionFixture do
  defstruct [:schema_module]
end

defimpl String.Chars, for: HologramFeatureTests.ProtocolReflectionFixture do
  def to_string(data) do
    fields = Map.keys(data.schema_module.__changeset__())

    "changeset(#{Enum.join(fields, ", ")})"
  end
end
