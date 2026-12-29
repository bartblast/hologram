defmodule Hologram.Compiler.UnicodeLiterals do
  @moduledoc false

  # The JS literals with the server's answers about Unicode characters. The answers about identifiers
  # and regex properties are constants, because reading them takes over a second. The literals have
  # their own module, because a module can't call its own functions while it compiles.
  #
  # The answers about identifiers come from Elixir's own tables, so they change only with the Elixir
  # version, when Mix compiles Hologram again anyway. The ones about regex properties come from
  # PCRE2, which can change with an update of Erlang/OTP that doesn't make Mix compile Hologram again.
  # The regex and the unassigned literal are two parts of one answer, split with the help of Erlang's
  # own Unicode tables, so each is right only together with the other one from here. The answers about
  # graphemes can change with an OTP patch too, so they're read when an app is built.

  alias Hologram.Compiler.GraphemeUnicode
  alias Hologram.Compiler.UnicodeDifferences

  @identifiers UnicodeDifferences.identifiers_literal()

  @re_version :re.version()

  @regex UnicodeDifferences.regex_literal()

  @unassigned UnicodeDifferences.unassigned_literal()

  @doc """
  Returns the given literal, or the one the function builds when the running PCRE2 isn't the version
  the literal was built with.
  """
  @spec current(String.t(), String.t(), (-> String.t())) :: String.t()
  def current(literal, re_version, build_fun) do
    if :re.version() == re_version, do: literal, else: build_fun.()
  end

  @doc """
  Returns the literal of `Hologram.Compiler.UnicodeDifferences.identifiers_literal/0`.
  """
  @spec identifiers() :: String.t()
  def identifiers, do: @identifiers

  @doc """
  Returns the JS of the object for `ERTS.unicodeLiterals`, with the literals the runtime bundle
  carries under their names.
  """
  @spec js() :: String.t()
  def js, do: "{identifiers:#{@identifiers},graphemes:#{GraphemeUnicode.literal()}}"

  @doc """
  Returns the literal of `Hologram.Compiler.UnicodeDifferences.regex_literal/0`.
  """
  @spec regex() :: String.t()
  def regex, do: current(@regex, @re_version, &UnicodeDifferences.regex_literal/0)

  @doc """
  Returns the literal of `Hologram.Compiler.UnicodeDifferences.unassigned_literal/0`.
  """
  @spec unassigned() :: String.t()
  def unassigned, do: current(@unassigned, @re_version, &UnicodeDifferences.unassigned_literal/0)
end
