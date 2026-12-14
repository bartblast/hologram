defmodule Hologram.Compiler.Bytecode.Instructions.Exceptions do
  @moduledoc false

  # Exceptions and stack traces (#2282).

  @doc """
  Returns the instruction keys this family encodes.
  """
  @spec instructions() :: [atom | {atom, atom}]
  def instructions, do: []
end
