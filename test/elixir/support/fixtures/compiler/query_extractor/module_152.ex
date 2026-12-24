# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.QueryExtractor.Module152 do
  # Stands for an entity type whose derived fields call the query builders of Module151. The
  # definitions read the fields of an entity type that compiles.

  alias Hologram.Entity.Derived
  alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module151
  alias Hologram.Test.Fixtures.Entity.Module36

  def __derived_definition__(:captures_on_two_lines) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.captures_on_two_lines()
    |> Derived.lower()
  end

  def __derived_definition__(:computed_module) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.computed_module()
    |> Derived.lower()
  end

  def __derived_definition__(:made_by_helper) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.made_by_helper()
    |> Derived.lower()
  end

  def __derived_definition__(:made_in_own_clause) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.made_in_own_clause(&String.length/1)
    |> Derived.lower()
  end

  def __derived_definition__(:not_a_module) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.not_a_module()
    |> Derived.lower()
  end

  def __derived_definition__(:read_module) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.read_module()
    |> Derived.lower()
  end

  def __derived_definition__(:undefined) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.undefined()
    |> Derived.lower()
  end

  def __derived_locations__ do
    %{
      captures_on_two_lines: {"lib/my_app/member.ex", 1},
      computed_module: {"lib/my_app/member.ex", 2},
      made_by_helper: {"lib/my_app/member.ex", 3},
      made_in_own_clause: {"lib/my_app/member.ex", 4},
      not_a_module: {"lib/my_app/member.ex", 5},
      read_module: {"lib/my_app/member.ex", 6},
      undefined: {"lib/my_app/member.ex", 7}
    }
  end
end
