# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.QueryExtractor.Module149 do
  # Query builders updating maps and structs.

  import Hologram.Commons.TestUtils, only: [wrap_term: 1]
  import Hologram.Query

  defstruct limit: 1, other: 2

  def equal_keys_literal_last(messages, opts) do
    key = wrap_term(:limit)
    updated = %{opts | key => 2, :limit => 3}

    take(messages, ^updated.limit)
  end

  def equal_keys_variable_last(messages, opts) do
    key = wrap_term(:limit)
    updated = %{opts | :limit => 2, key => 3}

    take(messages, ^updated.limit)
  end

  def in_closure(messages, opts) do
    updated =
      [1, 2]
      |> Enum.map(fn x -> %{opts | limit: x + 2} end)
      |> hd()

    take(messages, ^updated.limit)
  end

  def in_helper(messages, opts) do
    updated = with_limit(opts, 3)

    take(messages, ^updated.limit)
  end

  def loose_key(messages, opts) do
    updated = %{wrap_term(opts) | 1.0 => 3}

    take(messages, ^updated[1])
  end

  def missing_key(messages, opts) do
    updated = with_misspelled_limit(opts)

    take(messages, ^updated.limit)
  end

  def missing_keys(messages, opts) do
    updated = %{wrap_term(opts) | limit: 3, second: 1, first: 2}

    take(messages, ^updated.limit)
  end

  def not_a_map(messages) do
    updated = %{wrap_term([1]) | limit: 3}

    take(messages, ^updated.limit)
  end

  def several_pairs(messages, opts, key) do
    updated = %{opts | key => 3, :other => 20}
    limit = updated.limit + updated.other

    take(messages, ^limit)
  end

  def struct_missing_key(messages) do
    struct = wrap_term(%__MODULE__{limit: 1})
    updated = %{struct | limti: 3}

    take(messages, ^updated.limit)
  end

  # The struct is built here, since the type checker warns about a struct update of a value it
  # doesn't know to be that struct.
  def struct_update(messages) do
    struct = %__MODULE__{limit: 1, other: 10}
    updated = %__MODULE__{struct | limit: 3}
    limit = if updated == wrap_term(%__MODULE__{limit: 3, other: 10}), do: 1, else: 2

    take(messages, ^limit)
  end

  def update(messages, opts) do
    updated = %{opts | limit: 3}
    limit = updated.limit + updated.other

    take(messages, ^limit)
  end

  def update_key(messages, opts, key) do
    updated = %{opts | key => 3}

    take(messages, ^updated.limit)
  end

  def update_value(messages, opts, value) do
    updated = %{opts | other: value}

    take(messages, ^updated.limit)
  end

  def variable_in_map(messages, opts) do
    updated = %{(original = opts) | limit: 3}
    limit = original.limit + updated.limit

    take(messages, ^limit)
  end

  def variable_in_value(messages, opts) do
    updated = %{opts | limit: limit = 3}
    sum = limit + updated.limit

    take(messages, ^sum)
  end

  defp with_limit(opts, limit), do: %{opts | limit: limit}

  # The update is the whole body, so the line the refusal names can only be its own.
  defp with_misspelled_limit(opts) do
    %{wrap_term(opts) | limti: 3}
  end
end
