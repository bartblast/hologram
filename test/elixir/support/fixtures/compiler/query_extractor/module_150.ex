# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.QueryExtractor.Module150 do
  # Stands for an entity type whose derived fields call the query builders of Module149. The
  # definitions read the fields of an entity type that compiles.

  alias Hologram.Entity.Derived
  alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module149
  alias Hologram.Test.Fixtures.Entity.Module36

  # Some definitions are refused on purpose, so their calls fail.
  @dialyzer {:nowarn_function, __derived_definition__: 1}

  def __derived_definition__(:equal_keys_literal_last) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module149.equal_keys_literal_last(%{limit: 1, other: 10})
    |> Derived.lower()
  end

  def __derived_definition__(:equal_keys_variable_last) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module149.equal_keys_variable_last(%{limit: 1, other: 10})
    |> Derived.lower()
  end

  def __derived_definition__(:in_closure) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module149.in_closure(%{limit: 1, other: 10})
    |> Derived.lower()
  end

  def __derived_definition__(:in_helper) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module149.in_helper(%{limit: 1, other: 10})
    |> Derived.lower()
  end

  def __derived_definition__(:loose_key) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module149.loose_key(%{1 => 2})
    |> Derived.lower()
  end

  def __derived_definition__(:missing_key) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module149.missing_key(%{limit: 1, other: 10})
    |> Derived.lower()
  end

  def __derived_definition__(:missing_keys) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module149.missing_keys(%{limit: 1, other: 10})
    |> Derived.lower()
  end

  def __derived_definition__(:not_a_map) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module149.not_a_map()
    |> Derived.lower()
  end

  def __derived_definition__(:row_field_held) do
    field = Derived.field(Module36, [:last_read_at])

    Module36
    |> Derived.field([:channel, :messages])
    |> Module149.update(%{limit: 1, other: 10, read_at: field})
    |> Derived.lower()
  end

  def __derived_definition__(:row_field_key) do
    field = Derived.field(Module36, [:last_read_at])

    Module36
    |> Derived.field([:channel, :messages])
    |> Module149.update_key(%{limit: 1, other: 10}, field)
    |> Derived.lower()
  end

  def __derived_definition__(:row_field_map) do
    field = Derived.field(Module36, [:last_read_at])

    Module36
    |> Derived.field([:channel, :messages])
    |> Module149.update(field)
    |> Derived.lower()
  end

  def __derived_definition__(:row_field_nested) do
    field = Derived.field(Module36, [:last_read_at])

    Module36
    |> Derived.field([:channel, :messages])
    |> Module149.update_value(%{limit: 1, other: 10}, [field])
    |> Derived.lower()
  end

  def __derived_definition__(:row_field_value) do
    field = Derived.field(Module36, [:last_read_at])

    Module36
    |> Derived.field([:channel, :messages])
    |> Module149.update_value(%{limit: 1, other: 10}, field)
    |> Derived.lower()
  end

  def __derived_definition__(:several_pairs) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module149.several_pairs(%{limit: 1, other: 10}, :limit)
    |> Derived.lower()
  end

  def __derived_definition__(:struct_missing_key) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module149.struct_missing_key()
    |> Derived.lower()
  end

  def __derived_definition__(:struct_update) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module149.struct_update()
    |> Derived.lower()
  end

  def __derived_definition__(:update) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module149.update(%{limit: 1, other: 10})
    |> Derived.lower()
  end

  def __derived_definition__(:variable_in_map) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module149.variable_in_map(%{limit: 1, other: 10})
    |> Derived.lower()
  end

  def __derived_definition__(:variable_in_value) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module149.variable_in_value(%{limit: 1, other: 10})
    |> Derived.lower()
  end

  def __derived_locations__ do
    %{
      equal_keys_literal_last: {"lib/my_app/member.ex", 1},
      equal_keys_variable_last: {"lib/my_app/member.ex", 2},
      in_closure: {"lib/my_app/member.ex", 3},
      in_helper: {"lib/my_app/member.ex", 4},
      loose_key: {"lib/my_app/member.ex", 5},
      missing_key: {"lib/my_app/member.ex", 6},
      missing_keys: {"lib/my_app/member.ex", 7},
      not_a_map: {"lib/my_app/member.ex", 8},
      row_field_held: {"lib/my_app/member.ex", 9},
      row_field_key: {"lib/my_app/member.ex", 10},
      row_field_map: {"lib/my_app/member.ex", 11},
      row_field_nested: {"lib/my_app/member.ex", 12},
      row_field_value: {"lib/my_app/member.ex", 13},
      several_pairs: {"lib/my_app/member.ex", 14},
      struct_missing_key: {"lib/my_app/member.ex", 15},
      struct_update: {"lib/my_app/member.ex", 16},
      update: {"lib/my_app/member.ex", 17},
      variable_in_map: {"lib/my_app/member.ex", 18},
      variable_in_value: {"lib/my_app/member.ex", 19}
    }
  end
end
