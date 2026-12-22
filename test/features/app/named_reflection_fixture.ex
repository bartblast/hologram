# A struct with the two reflection functions of an Ecto schema, like ReflectionFixture, but one that
# client code names.
defmodule HologramFeatureTests.NamedReflectionFixture do
  defstruct value: 0

  def __changeset__, do: %{value: :integer}

  def __schema__(:fields), do: [:value]
end
