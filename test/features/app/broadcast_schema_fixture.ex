# A struct with the reflection functions of an Ecto schema, like ReflectionFixture. In the app, only
# SchemaBroadcaster names this module. Naming it in any other app code would silently stop testing
# that the functions ship for a schema only broadcasting code names.
defmodule HologramFeatureTests.BroadcastSchemaFixture do
  defstruct title: "default"

  def __changeset__, do: %{title: :string}

  def __schema__(:fields), do: [:title]

  def __schema__(:type, :title), do: :string
end
