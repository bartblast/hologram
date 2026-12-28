defmodule Hologram.Compiler.UnicodeLiterals do
  @moduledoc false

  # The JS literals with the server's answers about Unicode characters, which the runtime bundle
  # carries. They are constants, because reading the answers takes over a second. The answers about
  # identifiers come from Elixir's own tables, so they change only with the Elixir version, when Mix
  # compiles Hologram again anyway. The literals have their own module, because a module can't call its
  # own functions while it compiles.

  alias Hologram.Compiler.UnicodeDifferences

  @identifiers UnicodeDifferences.identifiers_literal()

  @doc """
  Returns the literal of `Hologram.Compiler.UnicodeDifferences.identifiers_literal/0`.
  """
  @spec identifiers() :: String.t()
  def identifiers, do: @identifiers

  @doc """
  Returns the JS of the object for `ERTS.unicodeLiterals`, with every literal under its name.
  """
  @spec js() :: String.t()
  def js, do: "{identifiers:#{@identifiers}}"
end
