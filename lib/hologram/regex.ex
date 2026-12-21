defmodule Hologram.Regex do
  @moduledoc false

  alias Hologram.Regex.AstFormat
  alias Hologram.Regex.Parser

  @doc """
  Converts an exported regex, as `:re.compile/2` returns it with the `:export` option, to the
  form the client reads, where the code is the parsed regex instead of PCRE2's own.

  A server imports that form too, by compiling the source again. Returns the exported regex
  unchanged when its pattern uses a construct the parser doesn't handle.

  WARNING: must build the same tuple as the client's `RegexCompiler.exportedPatternTuple()`
  and `RegexEngine.clientHeader()`.
  """
  @spec to_client_pattern(tuple) :: tuple
  def to_client_pattern({:re_exported_pattern, _header, source, opts, _code} = exported) do
    case Parser.parse(source, opts) do
      {:ok, ast} ->
        code = "S2RP" <> AstFormat.encode(ast)

        # Laid out like Erlang's own header: the magic bytes, the checksum of the code and the
        # version. No Erlang uses version zero, so :re.import/1 compiles the source again
        # instead of reading the code.
        header = <<"re-PCRE2", :erlang.crc32(code)::32, 0, 0>>

        {:re_exported_pattern, header, source, opts, code}

      :error ->
        exported
    end
  end
end
