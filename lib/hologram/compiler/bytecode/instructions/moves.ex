defmodule Hologram.Compiler.Bytecode.Instructions.Moves do
  @moduledoc false

  # Moves, type tests, jumps and select_val (#2278).

  @doc """
  Returns the instruction keys this family encodes.
  """
  @spec instructions() :: [atom | {atom, atom}]
  def instructions, do: []
end
