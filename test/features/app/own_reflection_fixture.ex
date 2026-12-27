# A struct with the reflection functions of an Ecto schema, like ReflectionFixture, whose
# String.Chars implementation passes the struct's own module to a helper that calls __schema__/1 on
# it. No client code names this module: the protocol reflection page puts a struct of it into the
# state in init/3.
defmodule HologramFeatureTests.OwnReflectionFixture do
  defstruct name: "default"

  def __changeset__, do: %{name: :string}

  def __schema__(:fields), do: [:name]
end

defimpl String.Chars, for: HologramFeatureTests.OwnReflectionFixture do
  alias HologramFeatureTests.OwnReflectionFixture
  alias HologramFeatureTests.OwnReflectionHelper

  def to_string(_data) do
    fields = OwnReflectionHelper.fields(OwnReflectionFixture)

    "fields(#{Enum.join(fields, ", ")})"
  end
end
