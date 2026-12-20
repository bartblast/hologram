defmodule Hologram.Regex.Parser do
  @moduledoc """
  Parses a regex pattern into the same tree the client's regex parser builds
  (`RegexParser` in `regex_parser.mjs`), as tuples that `Hologram.Regex.AstFormat` writes as
  compact JSON.

  The pattern must be one the server's PCRE2 compiled with the same options, since the parser
  leaves out every check that only rejects a pattern. `:error` means the pattern uses a construct
  the parser doesn't handle, never that the pattern is invalid.

  WARNING: must build the same tree as the client's RegexParser. Functions are named after its
  methods so the two read side by side.
  """

  defmodule State do
    @moduledoc false

    defstruct extended: false,
              extended_more: false,
              group_count: 0,
              no_auto_capture: false,
              total_groups: nil,
              unicode: false

    @type t :: %__MODULE__{
            extended: boolean,
            extended_more: boolean,
            group_count: non_neg_integer,
            no_auto_capture: boolean,
            total_groups: non_neg_integer | nil,
            unicode: boolean
          }
  end

  # Whitespace chars ignored in extended mode outside character classes.
  @extended_whitespace [?\s, ?\t, ?\n, ?\v, ?\f, ?\r]

  # Option verbs recognized at the start of a pattern. The LIMIT_ verbs take an =number value.
  @start_option_verbs [
    "ANY",
    "ANYCRLF",
    "BSR_ANYCRLF",
    "BSR_UNICODE",
    "CR",
    "CRLF",
    "LF",
    "LIMIT_DEPTH",
    "LIMIT_HEAP",
    "LIMIT_MATCH",
    "LIMIT_RECURSION",
    "NO_AUTO_POSSESS",
    "NO_DOTSTAR_ANCHOR",
    "NO_JIT",
    "NO_START_OPT",
    "NOTEMPTY",
    "NOTEMPTY_ATSTART",
    "NUL",
    "UCP",
    "UTF",
    "UTF8"
  ]

  @doc """
  Parses the given pattern with the given `:re.compile/2` options.

  Reads the `:unicode`, `:never_utf`, `:extended` and `:no_auto_capture` options and ignores
  the others. Returns `:error` when the pattern uses a construct the parser doesn't handle.
  """
  @spec parse(binary, list) :: {:ok, tuple} | :error
  def parse(source, opts) do
    with {:ok, unicode?} <- unicode_mode(source, opts),
         {:ok, chars} <- chars(source, unicode?) do
      state = %State{
        extended: :extended in opts,
        no_auto_capture: :no_auto_capture in opts,
        unicode: unicode?
      }

      # Parsing is done in two passes, like the client's parser: whether \12 is a backreference
      # or an octal escape depends on the number of groups in the whole pattern, so the prescan
      # only counts them.
      {_prescan_ast, prescan_state} = parse_pattern(chars, state)
      {ast, _state} = parse_pattern(chars, %{state | total_groups: prescan_state.group_count})

      {:ok, ast}
    end
  catch
    :unsupported -> :error
  end

  # A UTF start option switches byte input to UTF-8, unless the never_utf option forbids it.
  defp unicode_mode(source, opts) do
    {start_options, _rest} =
      source
      |> :binary.bin_to_list()
      |> scan_start_options([])

    utf_option? =
      Enum.any?(
        start_options,
        &match?({:start_option, name, _value} when name in ["UTF", "UTF8"], &1)
      )

    cond do
      :unicode in opts -> {:ok, true}
      utf_option? and :never_utf in opts -> :error
      true -> {:ok, utf_option?}
    end
  end

  defp chars(source, true) do
    case :unicode.characters_to_list(source) do
      chars when is_list(chars) -> {:ok, chars}
      _error -> :error
    end
  end

  defp chars(source, false), do: {:ok, :binary.bin_to_list(source)}

  defp parse_alternation(chars, state) do
    {branch, rest, state} = parse_concatenation(chars, state, [])
    parse_alternation_branches(rest, state, [branch])
  end

  defp parse_alternation_branches([?| | chars], state, branches) do
    {branch, rest, state} = parse_concatenation(chars, state, [])
    parse_alternation_branches(rest, state, [branch | branches])
  end

  defp parse_alternation_branches(chars, state, [branch]), do: {branch, chars, state}

  defp parse_alternation_branches(chars, state, branches) do
    {{:alternation, Enum.reverse(branches)}, chars, state}
  end

  defp parse_atom([?. | rest], state), do: {{:dot}, rest, state}

  defp parse_atom([?^ | rest], state), do: {{:anchor, "lineStart"}, rest, state}

  defp parse_atom([?$ | rest], state), do: {{:anchor, "lineEnd"}, rest, state}

  defp parse_atom([?( | rest], state), do: parse_group(rest, state)

  # Character classes and escapes aren't handled yet.
  defp parse_atom([char | _rest], _state) when char in [?[, ?\\], do: unsupported()

  defp parse_atom([code_point | rest], state), do: {{:literal, code_point}, rest, state}

  defp parse_capturing_group(chars, state, name) do
    # Groups are numbered by opening parenthesis order
    number = state.group_count + 1
    {content, rest, state} = parse_delimited_content(chars, %{state | group_count: number})

    {{:group, number, name, content}, rest, state}
  end

  # Takes the items in reverse order.
  defp parse_concatenation(chars, state, items) do
    chars = if state.extended, do: skip_extended_whitespace(chars), else: chars

    case chars do
      [char | _rest] when char in [?|, ?)] ->
        {concatenation(items), chars, state}

      [] ->
        {concatenation(items), chars, state}

      # Comments are invisible: a quantifier after one applies to the item before it, matching
      # PCRE2 behavior
      [?(, ??, ?# | rest] ->
        rest
        |> skip_comment()
        |> parse_concatenation(state, items)

      # \Q...\E quoting: quoted chars are literal atoms, so a quantifier after \E applies to the
      # last quoted char, matching PCRE2 behavior
      [?\\, ?Q | rest] ->
        {items, rest} = parse_quoted(rest, items)
        parse_concatenation(rest, state, items)

      # \E without a preceding \Q is ignored
      [?\\, ?E | rest] ->
        parse_concatenation(rest, state, items)

      _other ->
        parse_concatenation_item(chars, state, items)
    end
  end

  defp parse_concatenation_item(chars, state, items) do
    case {try_parse_quantifier(chars, state), items} do
      {nil, _items} ->
        {atom, rest, state} = parse_atom(chars, state)
        parse_concatenation(rest, state, [atom | items])

      {{_min, _max, _mode, _rest}, []} ->
        unsupported()

      {{min, max, mode, rest}, [last_item | items]} ->
        parse_concatenation(rest, state, [{:quantifier, min, max, mode, last_item} | items])
    end
  end

  defp parse_delimited_content(chars, state) do
    {content, rest, state} = parse_alternation(chars, state)
    {content, require_group_close(rest), state}
  end

  # Verbs aren't handled yet.
  defp parse_group([?* | _rest], _state), do: unsupported()

  defp parse_group(chars, state) do
    {node, rest, inner_state} =
      case chars do
        [?? | rest] ->
          parse_group_extension(rest, state)

        _no_extension when state.no_auto_capture ->
          {content, rest, inner_state} = parse_delimited_content(chars, state)
          {{:non_capturing_group, content}, rest, inner_state}

        _no_extension ->
          parse_capturing_group(chars, state, nil)
      end

    restored_state = %{
      inner_state
      | extended: state.extended,
        extended_more: state.extended_more,
        no_auto_capture: state.no_auto_capture
    }

    {node, rest, restored_state}
  end

  # Parses a group form starting with (?, with the chars past the ?.
  defp parse_group_extension([?: | rest], state) do
    {content, rest, state} = parse_delimited_content(rest, state)
    {{:non_capturing_group, content}, rest, state}
  end

  defp parse_group_extension([?> | rest], state) do
    {content, rest, state} = parse_delimited_content(rest, state)
    {{:atomic_group, content}, rest, state}
  end

  # Every other (? form isn't handled yet.
  defp parse_group_extension(_chars, _state), do: unsupported()

  defp parse_pattern(chars, state) do
    {start_options, chars} = scan_start_options(chars, [])
    {node, rest, state} = parse_alternation(chars, state)

    # Only an unmatched ) can stop the top-level alternation before the end
    if rest != [], do: unsupported()

    if start_options == [] do
      {node, state}
    else
      {{:concatenation, start_options ++ concatenation_items(node)}, state}
    end
  end

  # Adds the quoted chars up to \E or the pattern end as literals, in reverse order.
  defp parse_quoted([?\\, ?E | rest], items), do: {items, rest}

  defp parse_quoted([], items), do: {items, []}

  defp parse_quoted([code_point | rest], items) do
    parse_quoted(rest, [{:literal, code_point} | items])
  end

  defp require_group_close([?) | rest]), do: rest

  defp require_group_close(_chars), do: unsupported()

  # Scans the (*VERB) option settings at the start of a pattern, stopping at the first construct
  # that isn't a valid start option.
  defp scan_start_options([?(, ?* | rest] = chars, start_options) do
    {word, rest} = Enum.split_while(rest, &word_char?/1)
    name = List.to_string(word)

    with true <- name in @start_option_verbs,
         {:ok, value, [?) | rest]} <- scan_start_option_value(rest),
         # The LIMIT_ verbs require a value, the other verbs don't take one
         true <- String.starts_with?(name, "LIMIT_") == (value != nil) do
      scan_start_options(rest, [{:start_option, name, value} | start_options])
    else
      _invalid -> {Enum.reverse(start_options), chars}
    end
  end

  defp scan_start_options(chars, start_options), do: {Enum.reverse(start_options), chars}

  defp scan_start_option_value([?= | rest]) do
    case Enum.split_while(rest, &digit?/1) do
      {[], _rest} -> :error
      {digits, rest} -> {:ok, List.to_integer(digits), rest}
    end
  end

  defp scan_start_option_value(chars), do: {:ok, nil, chars}

  defp skip_comment(chars) do
    case Enum.drop_while(chars, &(&1 != ?))) do
      [?) | rest] -> rest
      [] -> unsupported()
    end
  end

  defp skip_extended_whitespace([char | rest]) when char in @extended_whitespace do
    skip_extended_whitespace(rest)
  end

  defp skip_extended_whitespace([?# | rest]) do
    rest
    |> Enum.drop_while(&(&1 != ?\n))
    |> skip_extended_whitespace()
  end

  defp skip_extended_whitespace(chars), do: chars

  # Scans a {n}, {n,}, {n,m} or {,m} bounds spec, with the chars past the {. Spaces and tabs
  # around the numbers are allowed, matching PCRE2 behavior. Returns nil when the braces don't
  # form a valid spec, in which case { is a literal, matching PCRE2 behavior.
  defp try_parse_brace_bounds(chars) do
    {min_digits, after_min} =
      chars
      |> skip_spaces_and_tabs()
      |> Enum.split_while(&digit?/1)

    {comma?, before_max} =
      case skip_spaces_and_tabs(after_min) do
        [?, | rest] -> {true, skip_spaces_and_tabs(rest)}
        rest -> {false, rest}
      end

    {max_digits, after_max} = Enum.split_while(before_max, &digit?/1)

    case skip_spaces_and_tabs(after_max) do
      [?} | rest] -> brace_bounds(min_digits, comma?, max_digits, rest)
      _invalid -> nil
    end
  end

  defp brace_bounds([], false, _max_digits, _rest), do: nil

  defp brace_bounds([], true, [], _rest), do: nil

  defp brace_bounds(min_digits, comma?, max_digits, rest) do
    min = if min_digits == [], do: 0, else: List.to_integer(min_digits)

    max =
      cond do
        not comma? -> min
        max_digits == [] -> nil
        true -> List.to_integer(max_digits)
      end

    {min, max, rest}
  end

  defp try_parse_quantifier(chars, state) do
    case quantifier_bounds(chars) do
      nil ->
        nil

      {min, max, rest} ->
        rest = if state.extended, do: skip_extended_whitespace(rest), else: rest

        case rest do
          [?? | rest] -> {min, max, "lazy", rest}
          [?+ | rest] -> {min, max, "possessive", rest}
          rest -> {min, max, "greedy", rest}
        end
    end
  end

  defp quantifier_bounds([?* | rest]), do: {0, nil, rest}

  defp quantifier_bounds([?+ | rest]), do: {1, nil, rest}

  defp quantifier_bounds([?? | rest]), do: {0, 1, rest}

  defp quantifier_bounds([?{ | rest]), do: try_parse_brace_bounds(rest)

  defp quantifier_bounds(_chars), do: nil

  # Builds a concatenation from items in reverse order, or the item itself when there's one.
  defp concatenation([item]), do: item

  defp concatenation(items), do: {:concatenation, Enum.reverse(items)}

  defp concatenation_items({:concatenation, items}), do: items

  defp concatenation_items(node), do: [node]

  defp digit?(char), do: char in ?0..?9

  defp skip_spaces_and_tabs([char | rest]) when char in [?\s, ?\t], do: skip_spaces_and_tabs(rest)

  defp skip_spaces_and_tabs(chars), do: chars

  @spec unsupported() :: no_return
  defp unsupported, do: throw(:unsupported)

  defp word_char?(char), do: char in ?a..?z or char in ?A..?Z or char in ?0..?9 or char == ?_
end
