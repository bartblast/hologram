# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.QueryExtractor.Module151 do
  # Query builders comparing the functions they make.

  import Hologram.Commons.TestUtils, only: [wrap_term: 1]
  import Hologram.Query

  def captures_on_two_lines(messages) do
    first = &String.length/1
    second = &String.length/1

    count =
      [first, second]
      |> Enum.uniq()
      |> length()

    take(messages, ^count)
  end

  def computed_module(messages) do
    module = wrap_term(String)

    count =
      [&module.length/1, &String.length/1]
      |> Enum.uniq()
      |> length()

    take(messages, ^count)
  end

  def made_by_helper(messages) do
    count =
      [__MODULE__.string_length(), &String.length/1]
      |> Enum.uniq()
      |> length()

    take(messages, ^count)
  end

  def made_in_own_clause(messages, function) do
    count =
      [function, &String.length/1]
      |> Enum.uniq()
      |> length()

    take(messages, ^count)
  end

  def not_a_module(messages) do
    module = wrap_term("x")
    count = length([&module.not_a_module_fun/1])

    take(messages, ^count)
  end

  def read_module(messages) do
    count = length([&wrap_term/1])

    take(messages, ^count)
  end

  def string_length, do: &String.length/1

  def undefined(messages) do
    module = wrap_term(String)
    count = length([&module.not_a_function/1])

    take(messages, ^count)
  end
end
