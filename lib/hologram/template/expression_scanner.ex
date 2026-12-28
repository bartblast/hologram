defmodule Hologram.Template.ExpressionScanner do
  @moduledoc false

  # Finds the "}" that closes a template expression. It reads the expression byte by byte with
  # Elixir's own lexing rules, since a "}" inside a string, a sigil, a character literal or
  # a comment doesn't close it, and the template tokens hide where those start and end.
  #
  # The state is a stack of contexts, innermost first. It starts with the code of the expression.
  #
  # See: https://github.com/elixir-lang/elixir/blob/main/lib/elixir/src/elixir_tokenizer.erl
  # See: https://github.com/elixir-lang/elixir/blob/main/lib/elixir/src/elixir_interpolation.erl

  alias Hologram.Template.Tokenizer

  # The longest thing matched at once: "?\" and a 4-byte character.
  @lookahead_size 6

  # Mirrors the operators of Elixir's tokenizer and their order, longer ones first. An operator is
  # read whole, so that a "~" in it, like in "=~s", doesn't start a sigil, and a "~" right after
  # it, like in "==~s(a)", does.
  @operators ~w(
    ~~~ ... === !== &&& ||| ^^^ +++ --- <<< >>> ~>> <<~ <~> <|> << >> // ** .. ++ -- <> |> ~> <~
    == =~ != <= >= && || <- :: ->
  )

  @sigil_closing_delimiters %{
    ?/ => ?/,
    ?| => ?|,
    ?" => ?",
    ?' => ?',
    ?( => ?),
    ?[ => ?],
    ?{ => ?},
    ?< => ?>
  }

  # A sigil, string or charlist holds its closing delimiter, a heredoc the quote its delimiter
  # repeats, and each says whether it interpolates.
  @typep context ::
           :code
           | :comment
           | :heredoc_line_start
           | :identifier
           | :number
           | {:heredoc, char, boolean}
           | {:quoted, char, boolean}
           | {:sigil_name, boolean}

  defguardp is_digit(byte) when byte in ?0..?9

  # Any byte of a non-ASCII character counts.
  defguardp is_identifier_byte(byte)
            when byte in ?a..?z or byte in ?A..?Z or is_digit(byte) or byte == ?_ or byte > 127

  defguardp is_quote(byte) when byte in [?", ?']

  defguardp is_uppercase_letter(byte) when byte in ?A..?Z

  @doc """
  Splits the tokens that follow the opening "{" of an expression into the tokens of its content
  and the tokens from its closing "}" on. Returns :error when nothing closes the expression.

  A token that holds both the end of the content and the closing "}" is split in two,
  so the second list always starts with a "}" symbol.

  ## Examples

      iex> split(symbol: "@", string: "a", symbol: "}", string: "b")
      {:ok, [symbol: "@", string: "a"], [symbol: "}", string: "b"]}

      iex> split(string: "?", symbol: "}")
      :error
  """
  @spec split(list(Tokenizer.token())) ::
          {:ok, list(Tokenizer.token()), list(Tokenizer.token())} | :error
  def split(tokens) do
    case content_size([:code], "", tokens, 0) do
      {:ok, size} ->
        {content_tokens, rest_tokens} = split_at(tokens, size, [])
        {:ok, content_tokens, rest_tokens}

      :error ->
        :error
    end
  end

  # The chunk is the text read from the tokens but not scanned yet. It's kept small, so that
  # the template after the expression is never joined.
  @spec content_size(list(context), String.t(), list(Tokenizer.token()), non_neg_integer) ::
          {:ok, non_neg_integer} | :error
  defp content_size(contexts, chunk, [{_type, value} | rest_tokens], size)
       when byte_size(chunk) < @lookahead_size do
    content_size(contexts, chunk <> value, rest_tokens, size)
  end

  defp content_size(_contexts, "", [], _size), do: :error

  defp content_size([:code], "}" <> _rest, _tokens, size), do: {:ok, size}

  defp content_size(contexts, chunk, tokens, size) do
    {new_contexts, step_size} = step(contexts, chunk)
    <<_scanned::binary-size(^step_size), rest_chunk::binary>> = chunk

    content_size(new_contexts, rest_chunk, tokens, size + step_size)
  end

  defp split_at(tokens, 0, acc), do: {Enum.reverse(acc), tokens}

  defp split_at([{type, value} = token | rest_tokens], size, acc) do
    case value do
      <<head::binary-size(^size), tail::binary>> when tail != "" ->
        {Enum.reverse([{type, head} | acc]), [{type, tail} | rest_tokens]}

      _fallback ->
        split_at(rest_tokens, size - byte_size(value), [token | acc])
    end
  end

  # Returns the contexts after the thing the chunk starts with, and the size of that thing in
  # bytes.
  # The size is 0 when the chunk only ends the current context.
  @spec step(list(context), String.t()) :: {list(context), non_neg_integer}
  defp step(contexts, chunk)

  # --- CODE ---

  defp step([:code | outer], "}" <> _rest), do: {outer, 1}

  defp step([:code | _outer] = contexts, "{" <> _rest), do: {[:code | contexts], 1}

  defp step([:code | _outer] = contexts, "#" <> _rest), do: {[:comment | contexts], 1}

  defp step([:code | _outer] = contexts, <<"?\\", char::utf8, _rest::binary>>) do
    {contexts, 2 + utf8_size(char)}
  end

  defp step([:code | _outer] = contexts, <<"?", char::utf8, _rest::binary>>) do
    {contexts, 1 + utf8_size(char)}
  end

  # A quote or bracket after a backslash never opens or closes anything.
  defp step([:code | _outer] = contexts, <<"\\", char::utf8, _rest::binary>>) do
    {contexts, 1 + utf8_size(char)}
  end

  for operator <- @operators do
    defp step([:code | _outer] = contexts, unquote(operator) <> _rest) do
      {contexts, unquote(byte_size(operator))}
    end
  end

  defp step([:code | _outer] = contexts, <<"~", letter, _rest::binary>>)
       when letter in ?a..?z do
    {[{:sigil_name, true} | contexts], 2}
  end

  defp step([:code | _outer] = contexts, <<"~", letter, _rest::binary>>)
       when is_uppercase_letter(letter) do
    {[{:sigil_name, false} | contexts], 2}
  end

  defp step([:code | _outer] = contexts, <<quote, quote, quote, _rest::binary>>)
       when is_quote(quote) do
    {[{:heredoc, quote, true} | contexts], 3}
  end

  defp step([:code | _outer] = contexts, <<quote, _rest::binary>>) when is_quote(quote) do
    {[{:quoted, quote, true} | contexts], 1}
  end

  defp step([:code | _outer] = contexts, <<digit, _rest::binary>>) when is_digit(digit) do
    {[:number | contexts], 1}
  end

  defp step([:code | _outer] = contexts, <<byte, _rest::binary>>) when is_identifier_byte(byte) do
    {[:identifier | contexts], 1}
  end

  # --- IDENTIFIER, NUMBER ---

  defp step([context | _outer] = contexts, <<byte, _rest::binary>>)
       when context in [:identifier, :number] and is_identifier_byte(byte) do
    {contexts, 1}
  end

  # An atom can have a "@" inside its name, like :a@b?.
  defp step([:identifier | _outer] = contexts, "@" <> _rest), do: {contexts, 1}

  # The "?" in "valid?" doesn't start a character literal. A number has no such ending:
  # "1!=~s(a)" is "1 != ~s(a)".
  defp step([:identifier | outer], <<byte, _rest::binary>>) when byte in [??, ?!], do: {outer, 1}

  defp step([context | outer], _chunk) when context in [:identifier, :number], do: {outer, 0}

  # --- COMMENT ---

  defp step([:comment | outer], "\n" <> _rest), do: {outer, 1}

  # --- SIGIL NAME ---

  # Only an uppercase name can have more than one character.
  defp step([{:sigil_name, false} | _outer] = contexts, <<byte, _rest::binary>>)
       when is_uppercase_letter(byte) or is_digit(byte) do
    {contexts, 1}
  end

  defp step([{:sigil_name, interpolates?} | outer], <<quote, quote, quote, _rest::binary>>)
       when is_quote(quote) do
    {[{:heredoc, quote, interpolates?} | outer], 3}
  end

  defp step([{:sigil_name, interpolates?} | outer], <<delimiter, _rest::binary>>)
       when is_map_key(@sigil_closing_delimiters, delimiter) do
    {[{:quoted, @sigil_closing_delimiters[delimiter], interpolates?} | outer], 1}
  end

  defp step([{:sigil_name, _interpolates?} | outer], _chunk), do: {outer, 0}

  # --- HEREDOC ---

  defp step([:heredoc_line_start | _outer] = contexts, <<byte, _rest::binary>>)
       when byte in [?\s, ?\t] do
    {contexts, 1}
  end

  defp step(
         [:heredoc_line_start, {:heredoc, quote, _interpolates?} | outer],
         <<quote, quote, quote, _rest::binary>>
       ) do
    {outer, 3}
  end

  defp step([:heredoc_line_start | outer], _chunk), do: {outer, 0}

  defp step([{:heredoc, _quote, _interpolates?} | _outer] = contexts, "\n" <> _rest) do
    {[:heredoc_line_start | contexts], 1}
  end

  # The escaped newline still starts a line, so only the backslash is read here.
  defp step([{:heredoc, _quote, _interpolates?} | _outer] = contexts, "\\\n" <> _rest) do
    {contexts, 1}
  end

  # --- STRING, CHARLIST, SIGIL ---

  defp step([{:quoted, delimiter, _interpolates?} | outer], <<delimiter, _rest::binary>>) do
    {outer, 1}
  end

  # --- HEREDOC, STRING, CHARLIST, SIGIL ---

  defp step(
         [{type, _delimiter, _interpolates?} | _outer] = contexts,
         <<"\\", char::utf8, _rest::binary>>
       )
       when type in [:heredoc, :quoted] do
    {contexts, 1 + utf8_size(char)}
  end

  defp step([{type, _delimiter, true} | _outer] = contexts, "\#{" <> _rest)
       when type in [:heredoc, :quoted] do
    {[:code | contexts], 2}
  end

  # --- FALLBACK ---

  defp step(contexts, _chunk), do: {contexts, 1}

  defp utf8_size(char), do: byte_size(<<char::utf8>>)
end
