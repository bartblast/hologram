# A struct with the reflection functions of an Ecto schema, like ReflectionFixture. No app code names
# this module: the test passes a struct of it to a helper that broadcasts what it is given. Naming it
# in app code would silently stop testing that the functions ship for a schema no app code names.
defmodule HologramFeatureTests.UnnamedSchemaFixture do
  defstruct amount: 0

  def __changeset__, do: %{amount: :integer}

  def __schema__(:fields), do: [:amount]
end
