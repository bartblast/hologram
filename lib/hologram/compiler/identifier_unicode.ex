defmodule Hologram.Compiler.IdentifierUnicode do
  @moduledoc false

  # The server's answers to the questions Elixir's String.Tokenizer asks about the characters of an
  # identifier: where each can stand, and the scripts it belongs to. Its tables are private, so the
  # answers are read from what tokenize/1 returns. Characters below 128 are left out, since the
  # tokenizer handles them in its code.

  @first_code_point 128

  @last_code_point 0x10FFFF

  # No text has surrogates.
  @surrogates 0xD800..0xDFFF

  # The line of the error about one character. No scripts are named when it goes with every script.
  # The server writes a code point above U+FFFF as "****".
  @script_line_regex ~r/^  \\u[0-9A-F*]{4,} .(?: \{([^{}]+)\})?$/u

  @typedoc """
  Where a character can stand: `:start` anywhere in an identifier, `:atom` anywhere too, but the
  identifier it starts is only good as an atom, and `:continue` anywhere but at the start.
  """
  @type class :: :start | :atom | :continue

  @typedoc """
  The first and the last code point of a run, and the class and the scripts of its characters. The
  scripts are `nil` for characters that go with every script.
  """
  @type run :: {non_neg_integer, non_neg_integer, class, [String.t()] | nil}

  @typedoc """
  - `runs` - the sorted runs of the characters an identifier can have
  - `normalizations` - the characters the tokenizer replaces with another one, as `{from, to}`. They
    aren't in the runs.
  - `names` - the names of all the scripts in the runs, in the order the server writes them
  """
  @type answers :: %{
          runs: [run],
          normalizations: [{non_neg_integer, non_neg_integer}],
          names: [String.t()]
        }

  @doc """
  Returns the server's answers for every character from U+0080 up. Takes a few seconds.
  """
  @spec answers() :: answers
  def answers, do: answers(&String.Tokenizer.tokenize/1)

  @doc """
  Returns the answers read from the given `tokenize/1` function. Raises if it returns something
  unexpected for a character.
  """
  @spec answers(([non_neg_integer] -> tuple)) :: answers
  def answers(tokenize) do
    characters =
      for code_point <- @first_code_point..@last_code_point,
          code_point not in @surrogates,
          answer = character_answer(code_point, tokenize),
          do: {code_point, answer}

    {normalized, usable} =
      Enum.split_with(characters, fn {_code_point, answer} ->
        match?({:normalized, _to}, answer)
      end)

    %{
      runs: runs(usable),
      normalizations: Enum.map(normalized, fn {from, {:normalized, to}} -> {from, to} end),
      names: script_names(usable)
    }
  end

  # Returns the class and the scripts of the character, what it's normalized to, or nil when an
  # identifier can't have it.
  #
  # Latin and Greek never mix, so tokenizing a usable character after "aα1" always fails, with an
  # error that names its scripts. The digit keeps a combining mark from composing with the Greek
  # letter.
  defp character_answer(code_point, tokenize) do
    case tokenize.([?a, ?α, ?1, code_point]) do
      {:error, {:unexpected_token, _characters}} ->
        nil

      {:error, {:mixed_script, [?a, ?α, ?1, ^code_point], {_prefix, suffix}}} ->
        {class(code_point, tokenize), scripts(code_point, suffix)}

      {:error, {:mixed_script, [?a, ?α, ?1, normalized], _message}} ->
        {:normalized, normalized}

      result ->
        raise_unexpected(code_point, result)
    end
  end

  defp class(code_point, tokenize) do
    case tokenize.([code_point]) do
      {:identifier, [^code_point], [], 1, false, []} -> :start
      {:atom, [^code_point], [], 1, false, []} -> :atom
      {:error, :empty} -> :continue
      result -> raise_unexpected(code_point, result)
    end
  end

  defp raise_unexpected(code_point, result) do
    raise ArgumentError,
          "unexpected String.Tokenizer result for the character #{code_point}: #{inspect(result)}"
  end

  defp runs(usable) do
    usable
    |> Enum.reduce([], fn
      {code_point, {class, scripts}}, [{first, last, class, scripts} | rest]
      when code_point == last + 1 ->
        [{first, code_point, class, scripts} | rest]

      {code_point, {class, scripts}}, runs ->
        [{code_point, code_point, class, scripts} | runs]
    end)
    |> Enum.reverse()
  end

  # The server writes Latin first and the other scripts in alphabetical order. The client puts the
  # scripts it finds in the order of these names, so it's checked for every character.
  defp script_names(usable) do
    names =
      usable
      |> Enum.flat_map(fn {_code_point, {_class, scripts}} -> scripts || [] end)
      |> Enum.uniq()
      |> Enum.sort_by(&{&1 != "Latin", &1})

    for {code_point, {_class, [_name | _rest] = scripts}} <- usable,
        scripts != Enum.filter(names, &(&1 in scripts)),
        do: raise_unexpected(code_point, scripts)

    names
  end

  # The last line about a character is the one about the last character.
  defp scripts(code_point, suffix) do
    line =
      suffix
      |> List.to_string()
      |> String.split("\n")
      |> Enum.filter(&String.starts_with?(&1, "  \\u"))
      |> List.last("")

    case Regex.run(@script_line_regex, line) do
      [_line, names] -> String.split(names, ",")
      [_line] -> nil
      nil -> raise_unexpected(code_point, suffix)
    end
  end
end
