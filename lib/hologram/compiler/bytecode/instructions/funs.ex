defmodule Hologram.Compiler.Bytecode.Instructions.Funs do
  @moduledoc false

  # Funs (#2283).

  @doc """
  Returns the instruction keys this family encodes.
  """
  @spec instructions() :: [atom | {atom, atom}]
  def instructions, do: []
end
