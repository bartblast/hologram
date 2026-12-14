defmodule Hologram.Compiler.Bytecode.Instructions.Binaries do
  @moduledoc false

  # Binaries (#2281).

  @doc """
  Returns the instruction keys this family encodes.
  """
  @spec instructions() :: [atom | {atom, atom}]
  def instructions, do: []
end
