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

  # Simple single-character escapes valid in all contexts.
  @char_escape_code_points %{?a => 7, ?e => 27, ?f => 12, ?n => 10, ?r => 13, ?t => 9}

  # Anchor and simple assertion escapes outside character classes.
  @escape_anchor_kinds %{
    ?A => "subjectStart",
    ?B => "nonWordBoundary",
    ?G => "matchStart",
    ?Z => "subjectEndBeforeFinalNewline",
    ?b => "wordBoundary",
    ?z => "subjectEnd"
  }

  # Escape letters of shorthand classes, both in and outside character classes.
  @shorthand_letters ~c"DHSVWdhsvw"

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

  defp parse_atom([?\\ | rest], state), do: parse_escape(rest, state)

  defp parse_atom([?[ | rest], state), do: parse_character_class(rest, state)

  defp parse_atom([code_point | rest], state), do: {{:literal, code_point}, rest, state}

  # Parses a braced digit run with the chars past the {, up to the closing }.
  defp parse_braced_digits(chars, digit?, radix) do
    case Enum.split_while(chars, digit?) do
      {[], _rest} -> unsupported()
      {digits, [?} | rest]} -> {List.to_integer(digits, radix), rest}
      {_digits, _rest} -> unsupported()
    end
  end

  defp parse_braced_property_name(chars, state, negated?) do
    case Enum.split_while(chars, &(&1 != ?})) do
      {name, [?} | rest]} -> {{:unicode_property, List.to_string(name), negated?}, rest, state}
      {_name, []} -> unsupported()
    end
  end

  defp parse_capturing_group(chars, state, name) do
    # Groups are numbered by opening parenthesis order
    number = state.group_count + 1
    {content, rest, state} = parse_delimited_content(chars, %{state | group_count: number})

    {{:group, number, name, content}, rest, state}
  end

  # Parses an escape that stands for one char outside a class, with the chars past the backslash.
  # A port of the client's #tryParseCharEscapeCodePoint(false), whose null result is a gap here.
  defp parse_char_escape([char | rest]) when is_map_key(@char_escape_code_points, char) do
    {@char_escape_code_points[char], rest}
  end

  defp parse_char_escape([?x | rest]), do: parse_hex_escape(rest)

  defp parse_char_escape([?o | rest]), do: parse_octal_brace_escape(rest)

  defp parse_char_escape([?c | rest]), do: parse_control_escape(rest)

  defp parse_char_escape([?0 | _rest] = chars), do: parse_octal_escape(chars)

  defp parse_char_escape([char | rest]) do
    if alphanumeric?(char), do: unsupported(), else: {char, rest}
  end

  # \ at the end of the pattern
  defp parse_char_escape([]), do: unsupported()

  # Parses a character class with the chars past the [.
  defp parse_character_class([?^ | rest], state) do
    {items, rest} = parse_class_items(rest, state, false, true, [])
    {{:class, true, items}, rest, state}
  end

  defp parse_character_class(chars, state) do
    {items, rest} = parse_class_items(chars, state, false, true, [])
    {{:class, false, items}, rest, state}
  end

  # Parses a class member char or a range starting with it.
  defp parse_class_char_or_range(chars, in_quote?) do
    {from, after_from} = parse_class_single_code_point(chars, in_quote?)
    {after_markers, in_quote?} = skip_class_quote_markers(after_from, in_quote?)

    case after_markers do
      # - forms a range only outside quoting and between two members, before ] or at the
      # pattern end it's a literal
      [?-, next | after_dash] when not in_quote? and next != ?] ->
        {to_chars, in_quote?} = skip_class_quote_markers([next | after_dash], in_quote?)
        if not in_quote?, do: check_class_range_end(to_chars)
        {to, after_to} = parse_class_single_code_point(to_chars, in_quote?)

        {{:range, from, to}, after_to, in_quote?}

      _no_range ->
        {{:literal, from}, after_markers, in_quote?}
    end
  end

  # Parses an escape that stands for one char inside a class, with the chars past the backslash.
  # A port of the client's #tryParseCharEscapeCodePoint(true), whose null result is a gap here.
  # The escapes shared with the outside of a class come first in the client's method, and none of
  # them starts with a char handled here.
  defp parse_class_char_escape([?b | rest]), do: {8, rest}

  # \8, \9, \g and \k are literal chars inside a class
  defp parse_class_char_escape([char | rest]) when char in ~c"89gk", do: {char, rest}

  defp parse_class_char_escape([char | _rest] = chars) when char in ?0..?7 do
    parse_octal_escape(chars)
  end

  defp parse_class_char_escape(chars), do: parse_char_escape(chars)

  # Takes the class items in reverse order and returns them in order with the chars past the ].
  defp parse_class_items(chars, state, in_quote?, first?, items) do
    {chars, in_quote?} = skip_class_quote_markers(chars, in_quote?)

    case chars do
      [] ->
        unsupported()

      _quoted when in_quote? ->
        {item, rest, in_quote?} = parse_class_char_or_range(chars, true)
        parse_class_items(rest, state, in_quote?, false, [item | items])

      # ] is a literal member when it's the first item, matching PCRE2 behavior
      [?] | rest] when not first? ->
        {Enum.reverse(items), rest}

      _member ->
        {item, rest, in_quote?} = parse_class_member(chars, state)
        parse_class_items(rest, state, in_quote?, false, [item | items])
    end
  end

  # Parses a class member outside \Q...\E quoting, other than the closing ].
  defp parse_class_member([?\\, letter | rest], _state) when letter in @shorthand_letters do
    require_no_class_range(rest)
    {build_shorthand(letter), rest, false}
  end

  defp parse_class_member([?\\, letter | rest], state) when letter in [?p, ?P] do
    {property, rest, _state} = parse_unicode_property(rest, state, letter == ?P)
    require_no_class_range(rest)
    {property, rest, false}
  end

  # A POSIX class, or a char or range when [ doesn't start one
  defp parse_class_member([?[, ?: | _rest] = chars, _state) do
    case try_parse_posix_class(chars) do
      nil -> parse_class_char_or_range(chars, false)
      {posix_class, rest} -> {posix_class, rest, false}
    end
  end

  defp parse_class_member(chars, _state), do: parse_class_char_or_range(chars, false)

  # Parses a single class member char, either plain or produced by an escape. Inside \Q...\E
  # quoting every char is taken literally.
  defp parse_class_single_code_point([code_point | rest], true), do: {code_point, rest}

  # \N, \C, \R and \X are invalid in a class
  defp parse_class_single_code_point([?\\, char | _rest], false) when char in ~c"NCRX" do
    unsupported()
  end

  defp parse_class_single_code_point([?\\ | rest], false), do: parse_class_char_escape(rest)

  defp parse_class_single_code_point([code_point | rest], false), do: {code_point, rest}

  defp parse_class_single_code_point([], _in_quote?), do: unsupported()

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

  defp parse_control_escape([code_point | rest]) do
    upper_cased = if code_point in ?a..?z, do: code_point - 32, else: code_point
    {Bitwise.bxor(upper_cased, 0x40), rest}
  end

  defp parse_control_escape([]), do: unsupported()

  defp parse_delimited_content(chars, state) do
    {content, rest, state} = parse_alternation(chars, state)
    {content, require_group_close(rest), state}
  end

  # Parses a \ddd escape starting with a non-zero digit. Such an escape is a backreference when
  # the group exists, an octal char escape as a fallback, matching PCRE2 behavior.
  defp parse_digit_escape(chars, state) do
    {digits, rest} = Enum.split_while(chars, &digit?/1)
    number = List.to_integer(digits)

    cond do
      # Lenient prescan pass: the total group count isn't known yet
      state.total_groups == nil -> {{:backreference, number, nil}, rest, state}
      number <= state.total_groups -> {{:backreference, number, nil}, rest, state}
      # A single-digit escape is always a backreference
      length(digits) == 1 -> {{:backreference, number, nil}, rest, state}
      # Octal fallback: re-read as an octal escape plus literal digits
      hd(digits) <= ?7 -> parse_octal_literal(chars, state)
      true -> {{:backreference, number, nil}, rest, state}
    end
  end

  # Parses an escape with the chars past the backslash.
  defp parse_escape([char | rest], state) when is_map_key(@escape_anchor_kinds, char) do
    {{:anchor, @escape_anchor_kinds[char]}, rest, state}
  end

  defp parse_escape([?N | rest], state), do: parse_not_newline_escape(rest, state)

  defp parse_escape([letter | rest], state) when letter in @shorthand_letters do
    {build_shorthand(letter), rest, state}
  end

  defp parse_escape([?R | rest], state), do: {{:newline_sequence}, rest, state}

  defp parse_escape([?X | rest], state), do: {{:grapheme_cluster}, rest, state}

  defp parse_escape([?C | rest], state), do: {{:single_byte}, rest, state}

  defp parse_escape([char | _rest] = chars, state) when char in ?1..?9 do
    parse_digit_escape(chars, state)
  end

  # \g and \k references aren't handled yet.
  defp parse_escape([char | _rest], _state) when char in [?g, ?k], do: unsupported()

  defp parse_escape([?K | rest], state), do: {{:match_start_reset}, rest, state}

  defp parse_escape([letter | rest], state) when letter in [?p, ?P] do
    parse_unicode_property(rest, state, letter == ?P)
  end

  defp parse_escape(chars, state) do
    {code_point, rest} = parse_char_escape(chars)
    {{:literal, code_point}, rest, state}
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

  defp parse_hex_escape([?{ | rest]), do: parse_braced_digits(rest, &hex_digit?/1, 16)

  defp parse_hex_escape(chars) do
    case take_digits(chars, &hex_digit?/1, 2) do
      {[], _rest} -> unsupported()
      {digits, rest} -> {List.to_integer(digits, 16), rest}
    end
  end

  defp parse_not_newline_escape([?{, ?U, ?+ | rest], state) do
    {code_point, rest} = parse_braced_digits(rest, &hex_digit?/1, 16)
    {{:literal, code_point}, rest, state}
  end

  # \N{name} isn't supported by PCRE2
  defp parse_not_newline_escape([?{ | _rest], _state), do: unsupported()

  defp parse_not_newline_escape(chars, state), do: {{:not_newline}, chars, state}

  defp parse_octal_brace_escape([?{ | rest]), do: parse_braced_digits(rest, &octal_digit?/1, 8)

  defp parse_octal_brace_escape(_chars), do: unsupported()

  # Parses an octal escape of up to 3 octal digits.
  defp parse_octal_escape(chars) do
    {digits, rest} = take_digits(chars, &octal_digit?/1, 3)
    {List.to_integer(digits, 8), rest}
  end

  defp parse_octal_literal(chars, state) do
    {code_point, rest} = parse_octal_escape(chars)
    {{:literal, code_point}, rest, state}
  end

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

  # Parses a \p or \P property with the chars past the letter: a one-letter name or a braced
  # name, where a leading ^ flips the negation.
  defp parse_unicode_property([?{, ?^ | rest], state, negated?) do
    parse_braced_property_name(rest, state, not negated?)
  end

  defp parse_unicode_property([?{ | rest], state, negated?) do
    parse_braced_property_name(rest, state, negated?)
  end

  defp parse_unicode_property([char | rest], state, negated?) do
    {{:unicode_property, List.to_string([char]), negated?}, rest, state}
  end

  defp parse_unicode_property([], _state, _negated?), do: unsupported()

  # A shorthand, a property or a POSIX class can't end a range, matching PCRE2 behavior.
  defp check_class_range_end([?\\, letter | _rest]) when letter in @shorthand_letters do
    unsupported()
  end

  defp check_class_range_end([?\\, letter | _rest]) when letter in [?p, ?P], do: unsupported()

  defp check_class_range_end([?[, ?: | _rest] = chars) do
    if try_parse_posix_class(chars), do: unsupported(), else: :ok
  end

  defp check_class_range_end(_chars), do: :ok

  # A - after a shorthand or a property forms an invalid range unless it's a literal before ],
  # matching PCRE2 behavior.
  defp require_no_class_range([?-, next | _rest]) when next != ?], do: unsupported()

  defp require_no_class_range(_chars), do: :ok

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

  # Consumes \Q and \E markers inside a class, toggling the quoting state. \Q inside an active
  # quote is not a marker, because the backslash is literal there.
  defp skip_class_quote_markers([?\\, ?Q | rest], false), do: skip_class_quote_markers(rest, true)

  defp skip_class_quote_markers([?\\, ?E | rest], _in_quote?) do
    skip_class_quote_markers(rest, false)
  end

  defp skip_class_quote_markers(chars, in_quote?), do: {chars, in_quote?}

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

  # Scans a [:name:] or [:^name:] POSIX class element. Returns nil when the syntax doesn't form
  # one, in which case [ is a literal class member, matching PCRE2 behavior.
  defp try_parse_posix_class([?[, ?: | chars]) do
    {negated?, chars} =
      case chars do
        [?^ | rest] -> {true, rest}
        rest -> {false, rest}
      end

    case Enum.split_while(chars, &alphanumeric?/1) do
      {name, [?:, ?] | rest]} -> {{:posix_class, List.to_string(name), negated?}, rest}
      _no_posix_class -> nil
    end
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

  defp build_shorthand(letter) do
    {:shorthand, String.downcase(<<letter>>), letter in ?A..?Z}
  end

  # Builds a concatenation from items in reverse order, or the item itself when there's one.
  defp concatenation([item]), do: item

  defp concatenation(items), do: {:concatenation, Enum.reverse(items)}

  defp concatenation_items({:concatenation, items}), do: items

  defp concatenation_items(node), do: [node]

  defp alphanumeric?(char), do: char in ?a..?z or char in ?A..?Z or digit?(char)

  defp digit?(char), do: char in ?0..?9

  defp hex_digit?(char), do: digit?(char) or char in ?a..?f or char in ?A..?F

  defp octal_digit?(char), do: char in ?0..?7

  defp skip_spaces_and_tabs([char | rest]) when char in [?\s, ?\t], do: skip_spaces_and_tabs(rest)

  defp skip_spaces_and_tabs(chars), do: chars

  # Takes up to max_count leading chars that pass the digit check.
  defp take_digits(chars, digit?, max_count) do
    count =
      chars
      |> Enum.take(max_count)
      |> Enum.take_while(digit?)
      |> length()

    Enum.split(chars, count)
  end

  @spec unsupported() :: no_return
  defp unsupported, do: throw(:unsupported)

  defp word_char?(char), do: char in ?a..?z or char in ?A..?Z or char in ?0..?9 or char == ?_
end
