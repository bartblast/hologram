defmodule Hologram.Regex.TornStarts do
  @moduledoc """
  Works out for a parsed Unicode pattern with `\\C` or a UTF verb whether PCRE2 skips the starts
  inside a character. After a match that ends inside one, which takes a `\\C`, the next run starts
  there. With a UTF verb and no `:unicode` option, the run after an empty match can start inside one
  too, since the server then steps by a byte.

  When PCRE2 knows what a match can start with, it jumps to the next character, since what's left of
  this one can't be the start of any. So `\\S\\C` matches once in `"€€"`, though the `\\S` could take
  the rest of the first €. It's a start optimization, copied on purpose to match the server.

  WARNING: must give the same tree as the client's `putTornStarts()` in `regex_torn_starts.mjs`.
  """

  alias Hologram.Regex.CrlfStarts

  @doc """
  Returns the given tree, with a start option in front that tells the client's engine when PCRE2 skips
  the starts inside a character.

  No verb has the option's name, which is the setting that the engine reads it into. Reads the
  `:no_start_optimize` option and the ones that an option setting can change, like `:caseless`, and
  ignores the others. The ucp and unicode settings are the ones in effect, after the pattern's start
  options.
  """
  @spec put(tuple, list, %{optional(atom) => any, ucp: boolean, unicode: boolean}) :: tuple
  def put(ast, opts, settings) do
    items = CrlfStarts.list_items(ast)
    options = CrlfStarts.start_options(opts, settings)

    if CrlfStarts.start_optimized?(items, opts) and skips_torn_start?(ast, options),
      do: {:concatenation, [{:start_option, "skipsTornStart", nil} | items]},
      else: ast
  end

  # No character starts with a byte that comes later in one, so it doesn't matter which bytes a match
  # can start with
  defp skips_torn_start?(ast, options) do
    is_tuple(CrlfStarts.first_code_unit(ast, options)) or
      CrlfStarts.known_starts(ast, options) != nil
  end
end
