# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.QueryExtractor.Module148 do
  # Stands for an entity type whose derived fields give a struct to a query builder. The definitions
  # read the fields of an entity type that compiles.

  alias Hologram.Entity.Derived
  alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module147
  alias Hologram.Test.Fixtures.Entity.Module36
  alias Hologram.Test.Fixtures.Policy.Readers.Module18

  @blank %Module18{}

  def __derived_definition__(:attribute_struct) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module147.bounded(@blank)
    |> Derived.lower()
  end

  def __derived_definition__(:literal_struct) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module147.bounded(%Module18{})
    |> Derived.lower()
  end

  def __derived_definition__(:row_struct) do
    messages = Derived.field(Module36, [:channel, :messages])

    messages
    |> Module147.bounded(%Module18{id: messages})
    |> Derived.lower()
  end

  def __derived_locations__ do
    %{
      attribute_struct: {"lib/my_app/member.ex", 7},
      literal_struct: {"lib/my_app/member.ex", 9},
      row_struct: {"lib/my_app/member.ex", 11}
    }
  end
end
