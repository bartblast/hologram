defmodule Hologram.Compiler.UnicodeLiterals do
  @moduledoc false

  # The JS literals with the server's answers about Unicode characters, which the runtime bundle
  # carries. The answers about identifiers are a constant, because reading them takes over a second.
  # They come from Elixir's own tables, so they change only with the Elixir version, when Mix compiles
  # Hologram again anyway. The answers about graphemes can change with an OTP patch, when it doesn't,
  # so they're read when an app is built. The literals have their own module, because a module can't
  # call its own functions while it compiles.

  alias Hologram.Compiler.GraphemeUnicode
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
  def js, do: "{identifiers:#{@identifiers},graphemes:#{GraphemeUnicode.literal()}}"
end
