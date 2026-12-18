defmodule Hologram.Compiler.Bytecode.UnsupportedError do
  @moduledoc false

  # Raised when the bytecode compiler can't compile an instruction or a literal yet.

  defexception [:message]
end
