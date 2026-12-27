defmodule Hologram.Compiler.Helpers do
  @moduledoc false

  alias Hologram.Commons.Types, as: T

  @doc """
  Returns alias segments list (without the "Elixir" segment at the beginning).

  ## Examples

      iex> alias_segments("Aaa.Bbb")
      [:Aaa, :Bbb]

      iex> alias_segments(Aaa.Bbb)
      [:Aaa, :Bbb]
  """
  @spec alias_segments(binary | module) :: T.alias_segments()
  def alias_segments(term)

  # sobelow_skip ["DOS.StringToAtom"]
  def alias_segments(module_name) when is_binary(module_name) do
    "Elixir.#{module_name}"
    |> Module.split()
    |> Enum.map(&String.to_atom/1)
  end

  # sobelow_skip ["DOS.StringToAtom"]
  def alias_segments(module) do
    module
    |> Module.split()
    |> Enum.map(&String.to_atom/1)
  end

  @doc """
  Builds module atom from alias segments.

  ## Examples

      iex> module([:Aaa, :Bbb])
      Aaa.Bbb
  """
  @spec module(T.alias_segments()) :: module
  def module(alias_segs) do
    [:"Elixir" | alias_segs]
    |> Enum.join(".")
    |> String.to_existing_atom()
  end

  @doc """
  Splits the name erlc gives the function it makes out of an anonymous function or a comprehension:
  into the name, as text, and the arity of the function it was written in. Returns nil for any other
  name.

  ## Examples

      iex> split_nested_function_name(:"-my_fun/1-fun-0-")
      {"my_fun", 1}

      iex> split_nested_function_name(:"-my_fun/1-lc$^0/1-0-")
      {"my_fun", 1}

      iex> split_nested_function_name(:my_fun)
      nil
  """
  @spec split_nested_function_name(atom) :: {String.t(), arity} | nil
  def split_nested_function_name(function) do
    case Regex.run(~r"^-(.+?)/(\d+)-.+-$"s, Atom.to_string(function)) do
      [_match, name, arity] -> {name, String.to_integer(arity)}
      nil -> nil
    end
  end
end
