defmodule Hologram.Compiler.Bytecode.Instructions.Collections do
  @moduledoc false

  # Tuples, lists and maps (#2280).

  @doc """
  Returns the instruction keys this family encodes.
  """
  @spec instructions() :: [atom | {atom, atom}]
  def instructions, do: []
end
