defmodule Hologram.Compiler.Context do
  @moduledoc false

  alias Hologram.Compiler.IR

  # clause is the function clause whose head is being encoded, nil outside of one.
  @type t :: %__MODULE__{
          clause: IR.FunctionClause.t() | nil,
          module: module,
          pattern?: bool
        }

  defstruct clause: nil,
            module: nil,
            pattern?: false
end
