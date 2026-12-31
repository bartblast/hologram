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

  alias Hologram.Compiler.RegexUnicode
  alias Hologram.Regex.AutoPossessifier
  alias Hologram.Regex.ClassFolding
  alias Hologram.Regex.CrlfStarts
  alias Hologram.Regex.LaterCharacter
  alias Hologram.Regex.LookbehindCaptures
  alias Hologram.Regex.LookbehindLengths
  alias Hologram.Regex.MinimumLength
  alias Hologram.Regex.NeededCharacter
  alias Hologram.Regex.RiskyLength
  alias Hologram.Regex.TornStarts

  defmodule State do
    @moduledoc false

    defstruct extended: false,
              extended_more: false,
              group_count: 0,
              has_atomic_group: false,
              has_reference: false,
              has_single_byte: false,
              lookbehind_count: 0,
              newline: :lf,
              no_auto_capture: false,
              recursion_names: [],
              recursion_word?: false,
              ucp: false,
              unicode: false

    @type t :: %__MODULE__{
            extended: boolean,
            extended_more: boolean,
            group_count: non_neg_integer,
            has_atomic_group: boolean,
            has_reference: boolean,
            has_single_byte: boolean,
            lookbehind_count: non_neg_integer,
            newline: :any | :anycrlf | :cr | :crlf | :lf | :nul,
            no_auto_capture: boolean,
            recursion_names: [String.t()],
            recursion_word?: boolean,
            ucp: boolean,
            unicode: boolean
          }
  end

  # Alpha assertion names accepted in the (*name:...) form, each mapped to the node it produces
  # without the content.
  @alpha_assertions %{
    "asr" => {:script_run, true},
    "atomic" => {:atomic_group},
    "atomic_script_run" => {:script_run, true},
    "napla" => {:lookaround, "ahead", false, false},
    "naplb" => {:lookaround, "behind", false, false},
    "negative_lookahead" => {:lookaround, "ahead", true, true},
    "negative_lookbehind" => {:lookaround, "behind", true, true},
    "nla" => {:lookaround, "ahead", true, true},
    "nlb" => {:lookaround, "behind", true, true},
    "non_atomic_positive_lookahead" => {:lookaround, "ahead", false, false},
    "non_atomic_positive_lookbehind" => {:lookaround, "behind", false, false},
    "pla" => {:lookaround, "ahead", false, true},
    "plb" => {:lookaround, "behind", false, true},
    "positive_lookahead" => {:lookaround, "ahead", false, true},
    "positive_lookbehind" => {:lookaround, "behind", false, true},
    "script_run" => {:script_run, false},
    "sr" => {:script_run, false}
  }

  # Terminators of the delimited names that follow \k, matching each opening delimiter.
  @k_reference_terminators %{?< => ?>, ?' => ?', ?{ => ?}}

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

  # The binary operators of extended character classes, without & (intersection), which binds
  # tighter than these.
  @extended_class_operators %{?+ => "or", ?- => "subtract", ?^ => "xor", ?| => "or"}

  # Whitespace chars ignored in extended mode outside character classes, which are the ones with
  # the Unicode Pattern_White_Space property.
  @extended_whitespace [
    ?\s,
    ?\t,
    ?\n,
    ?\v,
    ?\f,
    ?\r,
    0x85,
    0x200E,
    0x200F,
    0x2028,
    0x2029
  ]

  # What a pattern has to contain, without ucp and the NUL newline, for the repeats that PCRE2 makes
  # possessive on its own to change a match: a \C, \R, \S, a Unicode property, a subroutine call or a
  # character above U+00FF, as itself (its first UTF-8 byte is C4 or higher) or as an escape like
  # \x{100} or \400. An atomic group counts too, also one that PCRE2 makes of a possessive repeat of a
  # group, but the parser notes those itself in the state. Most patterns have none and skip the check.
  @auto_possessified_source_pattern "\\\\[CNPRSgopx0-7]|\\(\\?(?:[&R\\d]|[+-]\\d|P>)|[\\xC4-\\xFF]"

  # Newline conventions with a two-char CR LF sequence.
  @newline_pair_conventions [:any, :anycrlf, :crlf]

  # Single chars that alone form a complete newline, per convention.
  @newline_singles %{
    any: [?\n, ?\v, ?\f, ?\r, 0x85, 0x2028, 0x2029],
    anycrlf: [?\n, ?\r],
    cr: [?\r],
    crlf: [],
    lf: [?\n],
    nul: [0]
  }

  # Start-of-pattern verbs that select a newline convention.
  @newline_verbs %{
    "ANY" => :any,
    "ANYCRLF" => :anycrlf,
    "CR" => :cr,
    "CRLF" => :crlf,
    "LF" => :lf,
    "NUL" => :nul
  }

  # Chars PCRE2 skips in a braced property name, also before its ^.
  @skipped_property_name_chars [?\s, ?\t, ?\n, ?\v, ?\f, ?\r, ?-, ?_]

  # The largest value PCRE2 takes for a LIMIT_ verb.
  @max_limit 4_294_967_289

  # The most code units PCRE2 takes for the name of a verb, which are bytes on the BEAM.
  @max_verb_name_length 255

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

  # Backtracking control verb words and the verb kinds they map to.
  @verb_kinds %{
    "ACCEPT" => "accept",
    "COMMIT" => "commit",
    "F" => "fail",
    "FAIL" => "fail",
    "MARK" => "mark",
    "PRUNE" => "prune",
    "SKIP" => "skip",
    "THEN" => "then"
  }

  @doc """
  Parses the given pattern with the given `:re.compile/2` options.

  Reads the `:unicode`, `:ucp`, `:never_utf`, `:extended`, `:no_auto_capture`, `:caseless`,
  `:no_start_optimize` and `{:newline, type}` options, in a pattern where PCRE2 can change a match by
  making a repeat possessive also `:dotall`, `:multiline` and `:ungreedy`, in a pattern with a
  lookbehind also `:multiline` and `:ungreedy`, in a pattern with a lookahead also `:anchored` and
  `:multiline`, in one that can reach the match limit or has a verb also `:anchored`, `:dotall`,
  `:dupnames`, `:multiline` and `:ungreedy`, and when the newline can be CR LF, or in a Unicode pattern
  with a `\\C` or a UTF verb, also `:dotall`, `:dupnames`, `:multiline` and `:ungreedy`. Ignores the
  others. Returns `:error` when the pattern uses a construct the parser doesn't handle.
  """
  @spec parse(binary, list) :: {:ok, tuple} | :error
  def parse(source, opts) do
    start_option_names = start_option_names(source)

    with {:ok, unicode?} <- unicode_mode(start_option_names, opts),
         {:ok, chars} <- chars(source, unicode?) do
      state = %State{
        extended: :extended in opts,
        newline: newline_option(opts),
        no_auto_capture: :no_auto_capture in opts,
        ucp: :ucp in opts or "UCP" in start_option_names,
        unicode: unicode?
      }

      {pattern_ast, end_state} = parse_pattern(chars, state)

      # Comes before every pass, since none of them knows the {:recursion_word, word} condition
      parsed_ast = put_recursion_conditions(pattern_ast, end_state)

      ast =
        if end_state.lookbehind_count > 0,
          do: LookbehindLengths.put(parsed_ast),
          else: parsed_ast

      settings = Map.take(end_state, [:newline, :ucp, :unicode])

      torn_starts? = end_state.has_single_byte and unicode?

      # These three have to come first: PCRE2 compiles a repeat that's possessive in the pattern in
      # another way than one that it makes possessive itself
      crlf_ast = CrlfStarts.put(ast, opts, settings)

      measured_ast = put_minimum_length(crlf_ast, opts, torn_starts?, end_state)

      # With a UTF verb a global run can step into a character also without \C. With the :unicode option
      # too no step does that, and then the setting has no effect, but the client's parser can't tell.
      torn_ast =
        if torn_starts? or utf_verb?(start_option_names),
          do: TornStarts.put(measured_ast, opts, settings),
          else: measured_ast

      # Comes after CrlfStarts, which reads the newlines in an extended class
      folded_ast = fold_class_operations(torn_ast, source, opts, settings)

      possessified_ast =
        if "NO_AUTO_POSSESS" not in start_option_names and auto_possessified?(source, end_state),
          do: AutoPossessifier.run(folded_ast, opts, settings),
          else: folded_ast

      # This one and RiskyLength come after AutoPossessifier, since a possessive repeat counts there
      marked_ast =
        if end_state.lookbehind_count > 0,
          do: LookbehindCaptures.put(possessified_ast, opts),
          else: possessified_ast

      final_ast =
        marked_ast
        |> RiskyLength.put(opts, settings)
        |> put_risky_minimum_length(opts, end_state)
        |> NeededCharacter.put(opts, settings)
        |> LaterCharacter.put(opts, settings)

      {:ok, final_ast}
    end
  catch
    :unsupported -> :error
  end

  defp auto_possessified?(source, state) do
    state.ucp or state.newline == :nul or state.has_atomic_group or
      :re.run(source, @auto_possessified_source_pattern, [{:capture, :none}]) == :match
  end

  # Only an extended class needs the folding
  defp fold_class_operations(ast, source, opts, settings) do
    if String.contains?(source, "(?["), do: ClassFolding.run(ast, opts, settings), else: ast
  end

  defp put_minimum_length(ast, opts, torn_starts?, state) do
    if torn_starts? or state.has_reference,
      do:
        MinimumLength.put(ast, opts, %{
          risky?: false,
          torn_starts?: torn_starts?,
          unicode: state.unicode
        }),
      else: ast
  end

  defp put_recursion_conditions(ast, state) do
    if state.recursion_word?,
      do: resolve_recursion_words(ast, state.recursion_names),
      else: ast
  end

  # AutoPossessifier changes only the modes of repeats that the minimum length doesn't depend on, so it
  # can be worked out after it too
  defp put_risky_minimum_length(
         {:concatenation, [{:start_option, "riskyLength", _length} | items]} = ast,
         opts,
         state
       ) do
    if Enum.any?(items, &match?({:start_option, "minLength", _length}, &1)),
      do: ast,
      else:
        MinimumLength.put(ast, opts, %{risky?: true, torn_starts?: false, unicode: state.unicode})
  end

  defp put_risky_minimum_length(ast, _opts, _state), do: ast

  defp start_option_names(source) do
    {start_options, _rest} =
      source
      |> :binary.bin_to_list()
      |> scan_start_options([])

    Enum.map(start_options, fn {:start_option, name, _value} -> name end)
  end

  # A UTF start option switches byte input to UTF-8, unless the never_utf option forbids it.
  defp unicode_mode(start_option_names, opts) do
    utf_verb? = utf_verb?(start_option_names)

    cond do
      :unicode in opts -> {:ok, true}
      utf_verb? and :never_utf in opts -> :error
      true -> {:ok, utf_verb?}
    end
  end

  defp utf_verb?(start_option_names) do
    Enum.any?(start_option_names, &(&1 in ["UTF", "UTF8"]))
  end

  defp chars(source, true) do
    case :unicode.characters_to_list(source) do
      chars when is_list(chars) -> {:ok, chars}
      _error -> :error
    end
  end

  defp chars(source, false), do: {:ok, :binary.bin_to_list(source)}

  # The last newline option wins, matching :re behavior.
  defp newline_option(opts) do
    Enum.reduce(opts, :lf, fn
      {:newline, type}, _newline -> type
      _opt, newline -> newline
    end)
  end

  # The last newline verb wins, also over the compile option.
  defp newline_start_option(start_options, newline) do
    Enum.reduce(start_options, newline, fn {:start_option, name, _value}, newline ->
      Map.get(@newline_verbs, name, newline)
    end)
  end

  # Parses the content of a (*name:...) alpha assertion, with the chars past the colon.
  defp parse_alpha_assertion(word, chars, state) do
    case @alpha_assertions[word] do
      {:lookaround, direction, negated?, atomic?} ->
        parse_lookaround(chars, state, direction, negated?, atomic?)

      node ->
        atomic? = state.has_atomic_group or node == {:atomic_group}

        {content, rest, state} =
          parse_delimited_content(chars, %{state | has_atomic_group: atomic?})

        {Tuple.insert_at(node, tuple_size(node), content), rest, state}
    end
  end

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

  # Parses the digits of a braced escape and the closing }, with the chars at the first digit. No
  # digits followed by a space or tab are read as 0, matching PCRE2 behavior, which only \N{U+ } can
  # have.
  defp parse_braced_digits([?} | _rest], _digit?, _radix), do: unsupported()

  defp parse_braced_digits(chars, digit?, radix) do
    {digits, rest} = Enum.split_while(chars, digit?)

    case skip_spaces_and_tabs(rest) do
      [?} | rest] -> {List.to_integer([?0 | digits], radix), rest}
      _invalid -> unsupported()
    end
  end

  # Parses a (?|...) branch reset group, with the chars past the |. Each top-level branch restarts
  # group numbering from the same base, matching PCRE2 behavior.
  defp parse_branch_reset(chars, state) do
    parse_branch_reset_branches(chars, state, state.group_count, state.group_count, [])
  end

  defp parse_branch_reset_branches(chars, state, base_group_count, max_group_count, branches) do
    {branch, rest, state} =
      parse_concatenation(chars, %{state | group_count: base_group_count}, [])

    max_group_count = max(max_group_count, state.group_count)
    branches = [branch | branches]

    case rest do
      [?| | rest] ->
        parse_branch_reset_branches(rest, state, base_group_count, max_group_count, branches)

      _end ->
        content =
          case branches do
            [branch] -> branch
            branches -> {:alternation, Enum.reverse(branches)}
          end

        state = %{state | group_count: max_group_count}

        {{:branch_reset_group, content}, require_group_close(rest), state}
    end
  end

  defp parse_braced_property_name(chars, state, negated?) do
    kept_chars = Enum.drop_while(chars, &(&1 in @skipped_property_name_chars))

    case Enum.split_while(kept_chars, &(&1 != ?})) do
      {[?^ | name], [?} | rest]} ->
        {build_unicode_property(name, not negated?), rest, state}

      {name, [?} | rest]} ->
        {build_unicode_property(name, negated?), rest, state}

      {_name, []} ->
        unsupported()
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
  defp parse_character_class(chars, state) do
    {negated?, after_start} = parse_class_start(chars, state, false)
    {items, rest} = parse_class_items(after_start, state)
    {{:class, negated?, items}, rest, state}
  end

  # Parses the condition of a conditional group, with the chars past the condition's (.
  # An assertion's parentheses are the condition's own. When they start a comment, the assertion
  # comes later, after everything PCRE2 ignores between items.
  defp parse_condition([char | _rest] = chars, state) when char in [??, ?*] do
    with [?( | rest] <- skip_ignored([?( | chars], state),
         {{:lookaround, _direction, _negated?, _atomic?, _content, _lengths} = assertion, rest,
          state} <- parse_group(rest, state) do
      {{:assertion_condition, assertion}, rest, state}
    else
      _other -> unsupported()
    end
  end

  defp parse_condition([delimiter | rest], state) when delimiter in [?<, ?'] do
    terminator = if delimiter == ?<, do: ?>, else: ?'
    {name, rest} = parse_subpattern_name(rest, state, terminator)

    {{:group_condition, nil, name}, require_group_close(rest), state}
  end

  defp parse_condition([?R, ?& | rest], state) do
    {name, rest} = parse_subpattern_name(rest, state, ?))
    {{:recursion_condition, nil, name}, rest, state}
  end

  # Not a group's name, even when a group has it
  defp parse_condition([?V, ?E, ?R, ?S, ?I, ?O, ?N, char | rest], state) when char != ?) do
    parse_version_condition([char | rest], state)
  end

  defp parse_condition(chars, state) do
    case try_parse_group_number(chars, state) do
      nil ->
        {word, rest} = parse_subpattern_name(chars, state, ?))
        parse_word_condition(word, rest, state)

      {number, rest} ->
        {{:group_condition, number, nil}, require_group_close(rest), state}
    end
  end

  # Parses a (?(condition)yes|no) conditional group, with the chars past the condition's (.
  defp parse_conditional(chars, state) do
    {condition, after_condition, condition_state} = parse_condition(chars, state)
    {content, rest, state} = parse_delimited_content(after_condition, condition_state)

    case content do
      {:alternation, [yes, no]} -> {{:conditional, condition, yes, no}, rest, state}
      # More than two branches, which the server rejects
      {:alternation, _branches} -> unsupported()
      yes -> {{:conditional, condition, yes, nil}, rest, state}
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

  # Ports the \N branch of the client's #parseClassSingleCodePoint. A plain \N is invalid in a class.
  defp parse_class_char_escape([?N | rest]) do
    try_parse_named_code_point(rest) || unsupported()
  end

  defp parse_class_char_escape(chars), do: parse_char_escape(chars)

  # Parses the class members up to the closing ] and returns them with the chars past it. Like in
  # PCRE2, the range state tells what a - or a char means after what was read so far, where a set
  # is a shorthand, a property or a POSIX class:
  # - none: at the class start or after a finished range, a - is a plain char
  # - char: after a char that can start a range
  # - started: after a char and a -, the next char ends the range
  # - set: after a set
  # - set_dash: after a set and a -, where only the closing ] is valid
  # Quote markers and ignored chars don't change it. The - is added as a literal, which it stays
  # when the class ends right after it.
  #
  # ] is a literal member when it's the first item, matching PCRE2 behavior.
  defp parse_class_items([?] | rest], state) do
    parse_class_items(rest, state, false, :char, [{:literal, ?]}])
  end

  defp parse_class_items(chars, state), do: parse_class_items(chars, state, false, :none, [])

  # Takes the items in reverse order
  defp parse_class_items([?\\, ?E | rest], state, _in_quote?, range_state, items) do
    parse_class_items(rest, state, false, range_state, items)
  end

  defp parse_class_items([char | rest], state, true, range_state, items) do
    {range_state, items} = add_class_char(char, range_state, items)
    parse_class_items(rest, state, true, range_state, items)
  end

  defp parse_class_items([?\\, ?Q | rest], state, false, range_state, items) do
    parse_class_items(rest, state, true, range_state, items)
  end

  # Extended-more mode ignores unescaped spaces and tabs in classes
  defp parse_class_items([char | rest], %{extended_more: true} = state, false, range_state, items)
       when char in [?\s, ?\t] do
    parse_class_items(rest, state, false, range_state, items)
  end

  defp parse_class_items([?] | rest], _state, false, _range_state, items) do
    {Enum.reverse(items), rest}
  end

  defp parse_class_items([?- | rest], state, false, :char, items) do
    parse_class_items(rest, state, false, :started, [{:literal, ?-} | items])
  end

  defp parse_class_items([?- | rest], state, false, :set, items) do
    parse_class_items(rest, state, false, :set_dash, [{:literal, ?-} | items])
  end

  defp parse_class_items([_char | _rest] = chars, state, false, range_state, items) do
    {member, rest} = parse_class_member(chars, state)

    {range_state, items} =
      case member do
        {:literal, code_point} -> add_class_char(code_point, range_state, items)
        set -> add_class_set(set, range_state, items)
      end

    parse_class_items(rest, state, false, range_state, items)
  end

  defp parse_class_items([], _state, _in_quote?, _range_state, _items), do: unsupported()

  # Parses a single unquoted class member, a char or a set.
  defp parse_class_member([?\\, letter | rest], _state) when letter in @shorthand_letters do
    {build_shorthand(letter), rest}
  end

  defp parse_class_member([?\\, letter | rest], state) when letter in [?p, ?P] do
    {property, rest, _state} = parse_unicode_property(rest, state, letter == ?P)
    {property, rest}
  end

  defp parse_class_member([?\\ | rest], _state) do
    {code_point, rest} = parse_class_char_escape(rest)
    {{:literal, code_point}, rest}
  end

  # A POSIX class, or a literal [ when it doesn't start one
  defp parse_class_member([?[, ?: | after_opener] = chars, _state) do
    try_parse_posix_class(chars) || {{:literal, ?[}, [?: | after_opener]}
  end

  defp parse_class_member([code_point | rest], _state), do: {{:literal, code_point}, rest}

  # Consumes the chars before the first class member and returns whether the class is negated with
  # the chars past them. The ^ can come after chars that are ignored, matching PCRE2 behavior. A
  # second ^ is the first member, and so is the content of a non-empty quote.
  defp parse_class_start([?\\, ?E | rest], state, negated?) do
    parse_class_start(rest, state, negated?)
  end

  defp parse_class_start([?\\, ?Q, ?\\, ?E | rest], state, negated?) do
    parse_class_start(rest, state, negated?)
  end

  defp parse_class_start([char | rest], %{extended_more: true} = state, negated?)
       when char in [?\s, ?\t] do
    parse_class_start(rest, state, negated?)
  end

  defp parse_class_start([?^ | rest], state, false), do: parse_class_start(rest, state, true)

  defp parse_class_start(chars, _state, negated?), do: {negated?, chars}

  # Takes the items in reverse order. A quantifier after ignored chars applies to the item before
  # them, matching PCRE2 behavior.
  defp parse_concatenation(chars, state, items) do
    case skip_ignored(chars, state) do
      [char | _rest] = chars when char in [?|, ?)] ->
        {concatenation(items), chars, state}

      [] ->
        {concatenation(items), [], state}

      # \Q...\E quoting: quoted chars are literal atoms, so a quantifier after \E applies to the
      # last quoted char, matching PCRE2 behavior
      [?\\, ?Q | rest] ->
        {items, rest} = parse_quoted(rest, items)
        parse_concatenation(rest, state, items)

      # [[:<:]] (word start) and [[:>:]] (word end)
      [?[, ?[, ?:, char, ?:, ?], ?] | rest] when char in [?<, ?>] ->
        {items, state} = add_word_edge_items(char, state, items)
        parse_concatenation(rest, state, items)

      chars ->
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

      # PCRE2 wraps a quantified (*ACCEPT) in a non-capturing group
      {{min, max, mode, rest}, [{:verb, "accept", _name} = verb | items]} ->
        item = {:non_capturing_group, verb}
        parse_concatenation(rest, state, [{:quantifier, min, max, mode, item} | items])

      # The server checked that the item is repeatable, so one that isn't means the pattern was
      # misread
      {{_min, _max, _mode, _rest}, [last_item | _items]}
      when elem(last_item, 0) in [:quantifier, :anchor, :verb, :match_start_reset] ->
        unsupported()

      {{min, max, mode, rest}, [last_item | items]} ->
        atomic? = state.has_atomic_group or (mode == "possessive" and group?(last_item))
        state = %{state | has_atomic_group: atomic?}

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

  # Parses a \ddd escape starting with a non-zero digit. Like in PCRE2, it's a backreference when
  # it has a single digit, starts with 8 or 9, or that many groups are already open. Otherwise it's
  # an octal char escape, and the digits past it are literals.
  defp parse_digit_escape(chars, state) do
    {digits, rest} = Enum.split_while(chars, &digit?/1)
    number = List.to_integer(digits)

    if length(digits) > 1 and hd(digits) <= ?7 and number > state.group_count do
      parse_octal_literal(chars, state)
    else
      {{:backreference, number, nil}, rest, %{state | has_reference: true}}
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

  defp parse_escape([?C | rest], state) do
    {{:single_byte}, rest, %{state | has_single_byte: true}}
  end

  defp parse_escape([char | _rest] = chars, state) when char in ?1..?9 do
    parse_digit_escape(chars, state)
  end

  defp parse_escape([?g | rest], state), do: parse_g_reference(rest, state)

  defp parse_escape([?k | rest], state), do: parse_k_reference(rest, state)

  defp parse_escape([?K | rest], state), do: {{:match_start_reset}, rest, state}

  defp parse_escape([letter | rest], state) when letter in [?p, ?P] do
    parse_unicode_property(rest, state, letter == ?P)
  end

  defp parse_escape(chars, state) do
    {code_point, rest} = parse_char_escape(chars)
    {{:literal, code_point}, rest, state}
  end

  defp parse_group(chars, state) do
    parse_in_option_scope(state, fn state ->
      case chars do
        [?* | rest] ->
          parse_verb(rest, state)

        [?? | rest] ->
          parse_group_extension(rest, state)

        _no_extension when state.no_auto_capture ->
          {content, rest, state} = parse_delimited_content(chars, state)
          {{:non_capturing_group, content}, rest, state}

        _no_extension ->
          parse_capturing_group(chars, state, nil)
      end
    end)
  end

  # Parses an extended character class (?[...]), with the chars past the [. It's an ordinary class
  # when it's a single operand without brackets, like (?[ \d ]), and otherwise a class_operation
  # node, also for (?[ [a] ]), which PCRE2 never compiles as the character itself.
  defp parse_extended_class(chars, state) do
    # The bracketed classes in it ignore spaces and tabs whatever the options are.
    # parse_in_option_scope/2 restores the option.
    state = %{state | extended_more: true}

    case parse_extended_class_expression(chars, state) do
      {{:class, _negated?, _items} = class, [?], ?) | rest]} ->
        if starts_with_extended_class_bracket?(chars),
          do: {{:class_operation, "or", [class]}, rest, state},
          else: {class, rest, state}

      {operation, [?], ?) | rest]} ->
        {operation, rest, state}

      _invalid ->
        unsupported()
    end
  end

  # Parses what's in the brackets of an extended class or in the parentheses in it, and returns it
  # with the chars at the closing one, like the functions for its parts return the chars at the next
  # one that isn't ignored.
  defp parse_extended_class_expression(chars, state) do
    {left, rest} = parse_extended_class_intersection(chars, state)
    parse_extended_class_expression(rest, state, left)
  end

  defp parse_extended_class_expression([char | rest], state, left)
       when is_map_key(@extended_class_operators, char) do
    {right, rest} = parse_extended_class_intersection(rest, state)
    operation = {:class_operation, @extended_class_operators[char], [left, right]}

    parse_extended_class_expression(rest, state, operation)
  end

  defp parse_extended_class_expression(chars, _state, node), do: {node, chars}

  defp parse_extended_class_intersection(chars, state) do
    {left, rest} = parse_extended_class_negatable(chars, state, 0)
    parse_extended_class_intersection(rest, state, left)
  end

  defp parse_extended_class_intersection([?& | rest], state, left) do
    {right, rest} = parse_extended_class_negatable(rest, state, 0)
    parse_extended_class_intersection(rest, state, {:class_operation, "and", [left, right]})
  end

  defp parse_extended_class_intersection(chars, _state, node), do: {node, chars}

  # Parses an operand with the ! operators before it
  defp parse_extended_class_negatable(chars, state, not_count) do
    case skip_extended_class_ignored(chars) do
      [?! | rest] ->
        parse_extended_class_negatable(rest, state, not_count + 1)

      chars ->
        {operand, rest} = parse_extended_class_operand(chars, state)
        {negate_extended_class_operand(operand, not_count), skip_extended_class_ignored(rest)}
    end
  end

  defp parse_extended_class_operand([?( | rest], state) do
    case parse_extended_class_expression(rest, state) do
      {node, [?) | rest]} -> {node, rest}
      _invalid -> unsupported()
    end
  end

  defp parse_extended_class_operand([?[ | rest] = chars, state) do
    case try_parse_posix_class(chars) do
      nil ->
        {class, rest, _state} = parse_character_class(rest, state)
        {class, rest}

      {posix_class, rest} ->
        {{:class, false, [posix_class]}, rest}
    end
  end

  defp parse_extended_class_operand([?\\ | _rest] = chars, state) do
    {member, rest} = parse_class_member(chars, state)
    {{:class, false, [member]}, rest}
  end

  defp parse_extended_class_operand(_chars, _state), do: unsupported()

  # Parses a \g reference (\gn, \g{n} or \g{name}, or a \g<...> or \g'...' subroutine call), with
  # the chars past the g. A number can have a + or - sign, which makes it relative.
  defp parse_g_reference([?{ | rest], state) do
    number_result =
      rest
      |> skip_spaces_and_tabs()
      |> try_parse_group_number(state)

    case number_result do
      nil ->
        {name, rest} = parse_subpattern_name(rest, state, ?})
        {{:backreference, nil, name}, rest, %{state | has_reference: true}}

      {number, rest} ->
        case skip_spaces_and_tabs(rest) do
          [?} | rest] -> {{:backreference, number, nil}, rest, %{state | has_reference: true}}
          _invalid -> unsupported()
        end
    end
  end

  defp parse_g_reference([delimiter | rest], state) when delimiter in [?<, ?'] do
    terminator = if delimiter == ?<, do: ?>, else: ?'

    case try_parse_group_number(rest, state) do
      nil ->
        {name, rest} = parse_subpattern_name(rest, state, terminator)
        {{:subroutine, nil, name}, rest, %{state | has_reference: true}}

      {number, [^terminator | rest]} ->
        {{:subroutine, number, nil}, rest, %{state | has_reference: true}}

      {_number, _rest} ->
        unsupported()
    end
  end

  defp parse_g_reference(chars, state) do
    case try_parse_group_number(chars, state) do
      nil -> unsupported()
      {number, rest} -> {{:backreference, number, nil}, rest, %{state | has_reference: true}}
    end
  end

  # Parses a group form starting with (?, with the chars past the ?.
  defp parse_group_extension([?: | rest], state) do
    {content, rest, state} = parse_delimited_content(rest, state)
    {{:non_capturing_group, content}, rest, state}
  end

  defp parse_group_extension([?> | rest], state) do
    {content, rest, state} = parse_delimited_content(rest, %{state | has_atomic_group: true})
    {{:atomic_group, content}, rest, state}
  end

  defp parse_group_extension([char | rest], state) when char in [?=, ?!] do
    parse_lookaround(rest, state, "ahead", char == ?!, true)
  end

  # (?* is a non-atomic positive lookahead
  defp parse_group_extension([?* | rest], state) do
    parse_lookaround(rest, state, "ahead", false, false)
  end

  # (?<* is a non-atomic positive lookbehind
  defp parse_group_extension([?<, char | rest], state) when char in [?=, ?!, ?*] do
    parse_lookaround(rest, state, "behind", char == ?!, char != ?*)
  end

  defp parse_group_extension([?< | rest], state), do: parse_named_group(rest, state, ?>)

  defp parse_group_extension([?' | rest], state), do: parse_named_group(rest, state, ?')

  defp parse_group_extension([?P, ?< | rest], state), do: parse_named_group(rest, state, ?>)

  defp parse_group_extension([?P, ?= | rest], state) do
    {name, rest} = parse_subpattern_name(rest, state, ?))
    {{:backreference, nil, name}, rest, %{state | has_reference: true}}
  end

  defp parse_group_extension([?P, ?> | rest], state) do
    {name, rest} = parse_subpattern_name(rest, state, ?))
    {{:subroutine, nil, name}, rest, %{state | has_reference: true}}
  end

  defp parse_group_extension([?R, ?) | rest], state),
    do: {{:subroutine, 0, nil}, rest, %{state | has_reference: true}}

  # A numbered subroutine call comes before the option settings, since (?-1) is one and (?-i) isn't
  defp parse_group_extension([char | _rest] = chars, state) when char in ?0..?9 do
    parse_numbered_subroutine(chars, state)
  end

  defp parse_group_extension([sign, digit | _rest] = chars, state)
       when sign in [?+, ?-] and digit in ?0..?9 do
    parse_numbered_subroutine(chars, state)
  end

  defp parse_group_extension([?& | rest], state) do
    {name, rest} = parse_subpattern_name(rest, state, ?))
    {{:subroutine, nil, name}, rest, %{state | has_reference: true}}
  end

  defp parse_group_extension([?( | rest], state), do: parse_conditional(rest, state)

  defp parse_group_extension([?[ | rest], state), do: parse_extended_class(rest, state)

  # (?) is an option setting without letters
  defp parse_group_extension([char | _rest] = chars, state) when char in ~c"iJmnsUxa^-)" do
    parse_option_setting(chars, state)
  end

  defp parse_group_extension([?| | rest], state), do: parse_branch_reset(rest, state)

  defp parse_group_extension(_chars, _state), do: unsupported()

  defp parse_hex_escape([?{ | rest]) do
    rest
    |> skip_spaces_and_tabs()
    |> parse_braced_digits(&hex_digit?/1, 16)
  end

  defp parse_hex_escape(chars) do
    case take_digits(chars, &hex_digit?/1, 2) do
      {[], _rest} -> unsupported()
      {digits, rest} -> {List.to_integer(digits, 16), rest}
    end
  end

  # Runs the given parse function on the state and restores the parse options the parsed item's
  # content changed, matching PCRE2 behavior.
  defp parse_in_option_scope(state, parse_item) do
    case parse_item.(state) do
      # Inline option settings persist to the end of the enclosing group
      {{:option_setting, _reset, _set, _unset}, _rest, _inner_state} = result ->
        result

      {node, rest, inner_state} ->
        restored_state = %{
          inner_state
          | extended: state.extended,
            extended_more: state.extended_more,
            no_auto_capture: state.no_auto_capture
        }

        {node, rest, restored_state}
    end
  end

  # Parses a \k<name>, \k'name' or \k{name} reference, with the chars past the k.
  defp parse_k_reference([delimiter | rest], state)
       when is_map_key(@k_reference_terminators, delimiter) do
    {name, rest} = parse_subpattern_name(rest, state, @k_reference_terminators[delimiter])
    {{:backreference, nil, name}, rest, %{state | has_reference: true}}
  end

  defp parse_k_reference(_chars, _state), do: unsupported()

  defp parse_lookaround(chars, state, direction, negated?, atomic?) do
    {content, rest, content_state} = parse_delimited_content(chars, state)
    {node, new_state} = build_lookaround(direction, negated?, atomic?, content, content_state)
    {node, rest, new_state}
  end

  # Parses a named capturing group, with the chars at the name start.
  defp parse_named_group(chars, state, terminator) do
    {name, rest} = parse_subpattern_name(chars, state, terminator)

    # Only these can be the name that an R or R<digits> condition tests
    names =
      if recursion_word?(name), do: [name | state.recursion_names], else: state.recursion_names

    parse_capturing_group(rest, %{state | recursion_names: names}, name)
  end

  defp parse_numbered_subroutine(chars, state) do
    {number, rest} = try_parse_group_number(chars, state)
    {{:subroutine, number, nil}, require_group_close(rest), %{state | has_reference: true}}
  end

  # Parses \N (not-newline), which a quantifier can follow, or the \N{U+hhhh} code point form, with
  # the chars past the N.
  defp parse_not_newline_escape(chars, state) do
    case try_parse_named_code_point(chars) do
      {code_point, rest} -> {{:literal, code_point}, rest, state}
      nil -> {{:not_newline}, require_no_char_name(chars), state}
    end
  end

  defp parse_octal_brace_escape([?{ | rest]) do
    rest
    |> skip_spaces_and_tabs()
    |> parse_braced_digits(&octal_digit?/1, 8)
  end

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

  defp parse_option_setting([?^ | chars], state) do
    {set, rest} = scan_option_letters(chars, [])

    case rest do
      # A hyphen after (?^ is invalid
      [?- | _rest] -> unsupported()
      rest -> finish_option_setting(rest, state, true, set, "")
    end
  end

  defp parse_option_setting(chars, state) do
    case scan_option_letters(chars, []) do
      {set, [?- | rest]} ->
        {unset, rest} = scan_option_letters(rest, [])
        finish_option_setting(rest, state, false, set, unset)

      {set, rest} ->
        finish_option_setting(rest, state, false, set, "")
    end
  end

  defp parse_pattern(chars, state) do
    {start_options, chars} = scan_start_options(chars, [])
    newline = newline_start_option(start_options, state.newline)
    {node, rest, state} = parse_alternation(chars, %{state | newline: newline})

    # Only an unmatched ) can stop the top-level alternation before the end
    if rest != [], do: unsupported()

    if start_options == [] do
      {node, state}
    else
      {{:concatenation, start_options ++ concatenation_items(node)}, state}
    end
  end

  # Parses a subpattern name followed by the given terminator. Like in PCRE2, spaces and tabs can
  # stand around a name in braces, and the chars are at the first of them, or at the name start.
  # PCRE2 has already checked the name, so in UTF mode any non-ASCII code point counts as a name
  # char.
  defp parse_subpattern_name(chars, state, ?}) do
    {name, rest} =
      chars
      |> skip_spaces_and_tabs()
      |> take_subpattern_name(state)

    case skip_spaces_and_tabs(rest) do
      [?} | rest] -> {name, rest}
      _invalid -> unsupported()
    end
  end

  defp parse_subpattern_name(chars, state, terminator) do
    case take_subpattern_name(chars, state) do
      {name, [^terminator | rest]} -> {name, rest}
      _invalid -> unsupported()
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
  defp parse_unicode_property([?{ | rest], state, negated?) do
    parse_braced_property_name(rest, state, negated?)
  end

  defp parse_unicode_property([char | rest], state, negated?) do
    {build_unicode_property([char], negated?), rest, state}
  end

  defp parse_unicode_property([], _state, _negated?), do: unsupported()

  # Parses a (*VERB) or (*VERB:name) backtracking control verb or a (*name:...) alpha assertion,
  # with the chars past the *. (*:name) is a mark.
  defp parse_verb(chars, state) do
    {word_chars, rest} = Enum.split_while(chars, &word_char?/1)
    word = List.to_string(word_chars)

    case rest do
      [?: | _rest] when word == "" ->
        parse_verb_name(rest, state, "mark")

      _rest when is_map_key(@verb_kinds, word) ->
        parse_verb_name(rest, state, @verb_kinds[word])

      [?: | rest] when is_map_key(@alpha_assertions, word) ->
        parse_alpha_assertion(word, rest, state)

      _other ->
        unsupported()
    end
  end

  # Parses the optional :name of a verb, which takes every char up to the ), and the ).
  defp parse_verb_name([?: | chars], state, kind) do
    {name_chars, rest} = Enum.split_while(chars, &(&1 != ?)))
    if code_unit_count(name_chars, state.unicode) > @max_verb_name_length, do: unsupported()

    name = if name_chars == [], do: nil, else: List.to_string(name_chars)

    {{:verb, kind, name}, require_group_close(rest), state}
  end

  defp parse_verb_name(chars, state, kind) do
    {{:verb, kind, nil}, require_group_close(chars), state}
  end

  # In UTF mode the code units are the UTF-8 bytes of the chars, and otherwise each char is a byte.
  defp code_unit_count(chars, true) do
    chars
    |> List.to_string()
    |> byte_size()
  end

  defp code_unit_count(chars, false), do: length(chars)

  # Parses a (?(VERSION>=n.m) or (?(VERSION=n.m) condition, with the chars at the > or =.
  defp parse_version_condition([?>, ?= | rest], state) do
    finish_version_condition(rest, state, true)
  end

  defp parse_version_condition([?= | rest], state),
    do: finish_version_condition(rest, state, false)

  defp parse_version_condition(_chars, _state), do: unsupported()

  # Parses the bare word of a condition: DEFINE, R with an optional number, or a group name, with the
  # chars past it. R and R<digits> are a recursion test, unless the pattern has a group with that name,
  # which can come later, so resolve_recursion_words/2 settles them.
  defp parse_word_condition("DEFINE", chars, state), do: {{:define_condition}, chars, state}

  defp parse_word_condition(word, chars, state) do
    if recursion_word?(word),
      do: {{:recursion_word, word}, chars, %{state | recursion_word?: true}},
      else: {{:group_condition, nil, word}, chars, state}
  end

  # Applies the parse-affecting inline option letters to the state. The i, m, s and U options only
  # affect matching and are handled by the engines from the tree.
  defp apply_option_letters(state, reset?, set, unset) do
    state
    |> reset_options(reset?)
    |> set_options(set)
    |> unset_options(unset)
  end

  # (?^ resets i, m, n, s and x to their defaults
  defp reset_options(state, true) do
    %{state | extended: false, extended_more: false, no_auto_capture: false}
  end

  defp reset_options(state, false), do: state

  defp set_options(state, set) do
    if String.contains?(set, "x") do
      %{
        state
        | extended: true,
          extended_more: String.contains?(set, "xx"),
          no_auto_capture: state.no_auto_capture or String.contains?(set, "n")
      }
    else
      %{state | no_auto_capture: state.no_auto_capture or String.contains?(set, "n")}
    end
  end

  defp unset_options(state, unset) do
    unset_x? = String.contains?(unset, "x")

    %{
      state
      | extended: state.extended and not unset_x?,
        extended_more: state.extended_more and not unset_x?,
        no_auto_capture: state.no_auto_capture and not String.contains?(unset, "n")
    }
  end

  # Adds a char to the class items, which are in reverse order, and returns them with the range
  # state after it. A char after a started range replaces the range's start and the - with the
  # range.
  defp add_class_char(to, :started, [_dash, {:literal, from} | items]) when to >= from do
    {:none, [{:range, from, to} | items]}
  end

  # The server checked the ranges, so a backwards range, or a char after a set and a -, means the
  # pattern was misread
  defp add_class_char(_code_point, range_state, _items)
       when range_state in [:started, :set_dash] do
    unsupported()
  end

  defp add_class_char(code_point, _range_state, items) do
    {:char, [{:literal, code_point} | items]}
  end

  # Adds a shorthand, a property or a POSIX class to the class items, like add_class_char/3. It
  # can't be next to the - of a range, matching PCRE2 behavior.
  defp add_class_set(_set, range_state, _items) when range_state in [:started, :set_dash] do
    unsupported()
  end

  defp add_class_set(set, _range_state, items), do: {:set, [set | items]}

  # Adds the items [[:<:]] or [[:>:]] stands for to the items, which are in reverse order. Like in
  # PCRE2, they are a \b and a lookaround for one word char, and a quantifier after them applies to
  # the lookaround only. The word char is a property with ucp, because the options that limit \w to
  # ASCII don't limit it. Returns the state too, which counts the lookbehinds.
  defp add_word_edge_items(char, state, items) do
    direction = if char == ?<, do: "ahead", else: "behind"
    word_char = if state.ucp, do: {:unicode_property, "Xwd", false}, else: build_shorthand(?w)

    {lookaround, state} = build_lookaround(direction, false, true, word_char, state)

    {[lookaround, {:anchor, "wordBoundary"} | items], state}
  end

  defp require_group_close([?) | rest]), do: rest

  defp require_group_close(_chars), do: unsupported()

  # Returns the chars past the N of a plain \N. A { there has to start a quantifier, since PCRE2
  # doesn't support \N{name}.
  defp require_no_char_name([?{ | rest] = chars) do
    if try_parse_brace_bounds(rest), do: chars, else: unsupported()
  end

  defp require_no_char_name(chars), do: chars

  # Scans the option letters, an a alone or with one of D, P, S, T and W after it included.
  defp scan_option_letters([?a, char | rest], letters) when char in ~c"DPSTW" do
    scan_option_letters(rest, [char, ?a | letters])
  end

  defp scan_option_letters([char | rest], letters) when char in ~c"aiJmnsUx" do
    scan_option_letters(rest, [char | letters])
  end

  defp scan_option_letters(chars, letters) do
    letters_string =
      letters
      |> Enum.reverse()
      |> List.to_string()

    {letters_string, chars}
  end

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
      {[], _rest} ->
        :error

      {digits, rest} ->
        value = List.to_integer(digits)
        if value > @max_limit, do: :error, else: {:ok, value, rest}
    end
  end

  defp scan_start_option_value(chars), do: {:ok, nil, chars}

  defp scan_version_number(chars) do
    case Enum.split_while(chars, &digit?/1) do
      {[], _rest} -> unsupported()
      {digits, rest} -> {List.to_integer(digits), rest}
    end
  end

  defp skip_comment(chars) do
    case Enum.drop_while(chars, &(&1 != ?))) do
      [?) | rest] -> rest
      [] -> unsupported()
    end
  end

  # Skips what PCRE2 ignores between the parts of an extended class: spaces and tabs, \E without a
  # preceding \Q and empty \Q\E quotes.
  defp skip_extended_class_ignored([char | rest]) when char in [?\s, ?\t] do
    skip_extended_class_ignored(rest)
  end

  defp skip_extended_class_ignored([?\\, ?E | rest]), do: skip_extended_class_ignored(rest)

  defp skip_extended_class_ignored([?\\, ?Q, ?\\, ?E | rest]) do
    skip_extended_class_ignored(rest)
  end

  defp skip_extended_class_ignored(chars), do: chars

  # Skips whitespace and # comments in extended mode, outside character classes. A comment ends
  # after the pattern's newline.
  defp skip_extended_whitespace([char | rest], newline) when char in @extended_whitespace do
    skip_extended_whitespace(rest, newline)
  end

  defp skip_extended_whitespace([?# | rest], newline) do
    rest
    |> skip_line_comment(newline)
    |> skip_extended_whitespace(newline)
  end

  defp skip_extended_whitespace(chars, _newline), do: chars

  # Skips everything PCRE2 ignores between items: \E without a preceding \Q, empty \Q\E quotes,
  # (?#...) comments, and whitespace and # comments in extended mode.
  defp skip_ignored(chars, state) do
    case if(state.extended, do: skip_extended_whitespace(chars, state.newline), else: chars) do
      [?\\, ?E | rest] ->
        skip_ignored(rest, state)

      [?\\, ?Q, ?\\, ?E | rest] ->
        skip_ignored(rest, state)

      [?(, ??, ?# | rest] ->
        rest
        |> skip_comment()
        |> skip_ignored(state)

      chars ->
        chars
    end
  end

  # Skips a # comment with the newline that ends it, with the chars past the #. Without a newline
  # the comment runs to the end of the pattern.
  defp skip_line_comment([?\r, ?\n | rest], newline) when newline in @newline_pair_conventions do
    rest
  end

  defp skip_line_comment([char | rest], newline) do
    if char in @newline_singles[newline], do: rest, else: skip_line_comment(rest, newline)
  end

  defp skip_line_comment([], _newline), do: []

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

  defp brace_bounds([], _comma?, [], _rest), do: nil

  # Two numbers without a comma
  defp brace_bounds(_min_digits, false, [_digit | _digits], _rest), do: nil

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

  # Scans a group number, absolute or relative to the groups opened so far, with the chars at its
  # sign or first digit. Returns nil when the chars don't start one. A port of the client's
  # #tryParseGroupNumber.
  defp try_parse_group_number([sign, digit | rest], state)
       when sign in [?+, ?-] and digit in ?0..?9 do
    {digits, rest} = Enum.split_while([digit | rest], &digit?/1)
    {relative_group_number(sign, List.to_integer(digits), state), rest}
  end

  defp try_parse_group_number([digit | _rest] = chars, _state) when digit in ?0..?9 do
    {digits, rest} = Enum.split_while(chars, &digit?/1)
    {List.to_integer(digits), rest}
  end

  defp try_parse_group_number(_chars, _state), do: nil

  # Parses the \N{U+hhh...} form of \N, with the chars past the N. Returns nil for the other forms.
  defp try_parse_named_code_point([?{ | rest]) do
    case skip_spaces_and_tabs(rest) do
      [?U, ?+ | rest] -> parse_braced_digits(rest, &hex_digit?/1, 16)
      _no_code_point -> nil
    end
  end

  defp try_parse_named_code_point(_chars), do: nil

  # Scans a [:name:] or [:^name:] POSIX class element. Returns nil when the syntax doesn't form
  # one, in which case [ is a literal class member, matching PCRE2 behavior. The client's parser
  # also reads names with other chars, the [.name.] and [=name=] elements, and any of them used as
  # a whole class. They aren't read here, because the server rejects all such patterns.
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

  defp try_parse_posix_class(_chars), do: nil

  defp try_parse_quantifier(chars, state) do
    case quantifier_bounds(chars) do
      nil ->
        nil

      {min, max, rest} ->
        # Ignored chars can stand between the bounds and the ? or + that sets the mode
        case skip_ignored(rest, state) do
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

  defp finish_option_setting([?: | rest], state, reset?, set, unset) do
    {content, rest, state} =
      parse_delimited_content(rest, apply_option_letters(state, reset?, set, unset))

    {{:option_group, reset?, set, unset, content}, rest, state}
  end

  defp finish_option_setting([?) | rest], state, reset?, set, unset) do
    state = apply_option_letters(state, reset?, set, unset)
    {{:option_setting, reset?, set, unset}, rest, state}
  end

  defp finish_option_setting(_chars, _state, _reset?, _set, _unset), do: unsupported()

  defp finish_version_condition(chars, state, gte?) do
    {major, after_major} = scan_version_number(chars)

    {minor, rest} =
      case after_major do
        [?. | after_dot] -> scan_version_number(after_dot)
        _no_minor -> {0, after_major}
      end

    {{:version_condition, gte?, major, minor}, require_group_close(rest), state}
  end

  # Builds a lookaround. A lookbehind gets a unique id in the place of its lengths, which
  # LookbehindLengths replaces after the parse, since a reference in it can point forward.
  defp build_lookaround("behind", negated?, atomic?, content, state) do
    id = state.lookbehind_count
    node = {:lookaround, "behind", negated?, atomic?, content, id}

    {node, %{state | lookbehind_count: id + 1}}
  end

  defp build_lookaround("ahead", negated?, atomic?, content, state) do
    {{:lookaround, "ahead", negated?, atomic?, content, nil}, state}
  end

  defp build_shorthand(letter) do
    {:shorthand, String.downcase(<<letter>>), letter in ?A..?Z}
  end

  defp build_unicode_property(name, negated?) do
    spelling = List.to_string(name)

    case RegexUnicode.canonical_name(spelling) do
      {:ok, canonical_name} -> {:unicode_property, canonical_name, negated?}
      :error -> unsupported()
    end
  end

  # Builds a concatenation from items in reverse order, or the item itself when there's one.
  defp concatenation([item]), do: item

  defp concatenation(items), do: {:concatenation, Enum.reverse(items)}

  defp concatenation_items({:concatenation, items}), do: items

  defp concatenation_items(node), do: [node]

  defp alphanumeric?(char), do: char in ?a..?z or char in ?A..?Z or digit?(char)

  defp digit?(char), do: char in ?0..?9

  defp group?(item) do
    elem(item, 0) in [
      :atomic_group,
      :branch_reset_group,
      :group,
      :lookaround,
      :non_capturing_group,
      :option_group,
      :script_run
    ]
  end

  defp hex_digit?(char), do: digit?(char) or char in ?a..?f or char in ?A..?F

  # Pairs of ! cancel out, so one or two are enough. The client can't take more, since a long run would
  # nest too deep.
  defp negate_extended_class_operand(operand, 0), do: operand

  defp negate_extended_class_operand(operand, not_count) when rem(not_count, 2) == 1 do
    {:class_operation, "not", [operand]}
  end

  defp negate_extended_class_operand(operand, _not_count) do
    {:class_operation, "not", [{:class_operation, "not", [operand]}]}
  end

  defp octal_digit?(char), do: char in ?0..?7

  defp recursion_word?(word), do: word =~ ~r/\AR[0-9]*\z/

  # Resolves a relative group number against the groups opened so far.
  defp relative_group_number(?-, offset, state), do: state.group_count + 1 - offset

  defp relative_group_number(?+, offset, state), do: state.group_count + offset

  # Turns each {:recursion_word, word} condition in the given tree into a test of the group with that
  # name, when the pattern has one, or into a recursion test.
  defp resolve_recursion_words({:recursion_word, "R" <> digits = word}, names) do
    if word in names do
      {:group_condition, nil, word}
    else
      # Like in PCRE2, zero stands for any recursion
      number = String.to_integer("0" <> digits)
      {:recursion_condition, if(number > 0, do: number), nil}
    end
  end

  defp resolve_recursion_words(node, names) when is_tuple(node) do
    node
    |> Tuple.to_list()
    |> resolve_recursion_words(names)
    |> List.to_tuple()
  end

  defp resolve_recursion_words(nodes, names) when is_list(nodes) do
    Enum.map(nodes, &resolve_recursion_words(&1, names))
  end

  defp resolve_recursion_words(value, _names), do: value

  defp skip_spaces_and_tabs([char | rest]) when char in [?\s, ?\t], do: skip_spaces_and_tabs(rest)

  defp skip_spaces_and_tabs(chars), do: chars

  # Tells whether the first operand of an extended class is in brackets or parentheses, with the chars
  # past the class's own [. PCRE2 reads a POSIX class like an escape.
  defp starts_with_extended_class_bracket?(chars) do
    case skip_extended_class_ignored(chars) do
      [?( | _rest] -> true
      [?[ | _rest] = chars -> try_parse_posix_class(chars) == nil
      _no_bracket -> false
    end
  end

  # Takes up to max_count leading chars that pass the digit check.
  defp take_digits(chars, digit?, max_count) do
    count =
      chars
      |> Enum.take(max_count)
      |> Enum.take_while(digit?)
      |> length()

    Enum.split(chars, count)
  end

  defp take_subpattern_name(chars, state) do
    name_char? = fn char -> word_char?(char) or (state.unicode and char > 127) end

    case Enum.split_while(chars, name_char?) do
      {[], _rest} -> unsupported()
      {name, rest} -> {List.to_string(name), rest}
    end
  end

  @spec unsupported() :: no_return
  defp unsupported, do: throw(:unsupported)

  defp word_char?(char), do: char in ?a..?z or char in ?A..?Z or char in ?0..?9 or char == ?_
end
