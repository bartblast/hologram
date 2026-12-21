defmodule Hologram.Regex do
  @moduledoc false

  alias Hologram.Regex.AstFormat
  alias Hologram.Regex.Parser

  @doc """
  Converts an exported regex, as `:re.compile/2` returns it with the `:export` option, to the
  form the client reads, where the code is the parsed regex instead of PCRE2's own.

  A server imports that form too, by compiling the source again. Returns the exported regex
  unchanged when its pattern uses a construct the parser doesn't handle, when it's in the client's
  form already, or when the server wouldn't import it or its source and options don't compile.

  The parsed regex is made from the source, since only PCRE2 can read its own code. So a tuple in
  Erlang's form whose source or options were changed by hand, and still compile, gives the regex
  of the changed ones, like the client's `:re.import/1` does.

  WARNING: must build the same tuple as the client's `RegexCompiler.exportedPatternTuple()`
  and `RegexEngine.clientHeader()`.
  """
  @spec to_client_pattern(tuple) :: tuple
  def to_client_pattern(exported)

  # The client's own form. Its code stays as it is, since that's what the client imports.
  def to_client_pattern(
        {:re_exported_pattern, <<"re-PCRE2", _checksum::32, 0, 0>>, _source, _opts, _code} =
          exported
      ) do
    exported
  end

  def to_client_pattern({:re_exported_pattern, _header, source, opts, _code} = exported) do
    with true <- importable?(exported),
         {:ok, parsed} <- to_parsed_json(source, opts) do
      code = "S2RP" <> parsed

      # Laid out like Erlang's own header: the magic bytes, the checksum of the code and the
      # version. No Erlang uses version zero, so :re.import/1 compiles the source again
      # instead of reading the code.
      header = <<"re-PCRE2", :erlang.crc32(code)::32, 0, 0>>

      {:re_exported_pattern, header, source, opts, code}
    else
      _unconvertible -> exported
    end
  end

  @doc """
  Returns the parsed form of a regex, given as `:re.compile/2` takes it, as the JSON text the client
  builds the regex from.

  Returns `:error` when the regex doesn't compile, or when it uses a construct the parser doesn't
  handle.
  """
  @spec to_parsed_json(any, any) :: {:ok, String.t()} | :error
  def to_parsed_json(source, opts) do
    # The parser takes only a pattern that compiles.
    with true <- compiles?(source, opts),
         {:ok, ast} <- Parser.parse(source, opts) do
      {:ok, AstFormat.encode(ast)}
    else
      _unparsable -> :error
    end
  end

  # sobelow_skip ["DOS.Regex"]
  defp compiles?(source, opts) do
    is_binary(source) and match?({:ok, _compiled}, :re.compile(source, opts))
  rescue
    ArgumentError -> false
  end

  # Checks the header and the code. The import ignores the source and the options when the code is
  # one the server can read.
  defp importable?(exported) do
    :re.import(exported)

    true
  rescue
    ArgumentError -> false
  end
end
