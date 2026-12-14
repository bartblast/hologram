defmodule Hologram.Compiler.Bytecode.Instructions.Calls do
  @moduledoc false

  # Calls, returns and BIFs (#2279).

  @doc """
  Returns the instruction keys this family encodes.
  """
  @spec instructions() :: [atom | {atom, atom}]
  def instructions, do: []
end
