defmodule Hologram.Regex.NeededCharacter do
  @moduledoc """
  Works out the last character that every match of a parsed pattern has.

  The client's engine doesn't search a text that has no such character, which for `\\w+@` would take
  time quadratic to the text's length.

  It's like PCRE2's required code unit, one of its start optimizations. But PCRE2 keeps none for a
  caseless character above U+007F in UTF mode, or a caseless `k` or `s` in UTF mode or with `:ucp`. In
  a text without one it can go on until the match limit. So a risky pattern, see
  `Hologram.Regex.RiskyLength`, gets the character that PCRE2 keeps, to give the server's answer. The
  other one goes in under a name of its own, for the texts too short to reach the limit.

  When PCRE2 also knows the first byte of every match, it looks for the character only after that byte,
  so `"(?:[^"]+)*"` can't match in a text with one quote. Of a longer first character it passes over
  only one byte, and then finds the character itself. And in a pattern that can match only at the start
  of the text it doesn't look for the character when the text has 5,000 bytes or more. A risky pattern
  gets a start option for each of the two.

  A pattern with a verb is handled like a risky one, since a `(*COMMIT)` at a start that PCRE2 passes
  over would end the search. It's marked as one that can match only at the start of the text also
  without a needed character: after a verb gives up a start, a later one could match. When every branch
  starts with `^` or `.*`, and PCRE2 knows no first byte, it tries only the first start and the ones
  after a newline, so `.*?(*THEN)b` doesn't match in `"ab"`. Such a pattern gets the
  `skipsStartInsideLine` option. When PCRE2 knows no first byte and the pattern has a positive
  lookahead, the `requiredByte` option has the byte that it compares with the one that the lookahead
  asks for, see `Hologram.Regex.LaterCharacter.known_code_units/3`. It uses that one only when the two
  differ.

  Any other pattern gets none of this, so when it's run with a match limit, the client can find no
  match where the server gives a limit error, or the other way round.

  WARNING: must give the same tree as the client's `putNeededCharacter()` in
  `regex_needed_character.mjs`.
  """

  alias Hologram.Regex.AutoPossessifier
  alias Hologram.Regex.CrlfStarts
  alias Hologram.Regex.LaterCharacter

  @doc """
  Returns the given tree, with a start option in front that holds the needed character, when knowing
  it can save work or change the answer.

  Only a character after a repeat that can vary in length counts, like `a+`, `a?` or `a{1,9}`, since
  without one a search that finds nothing usually ends soon anyway. A call counts as such a repeat. A
  risky pattern or one with a verb doesn't need the repeat, unless it's anchored, where PCRE2 wants
  one too.

  The option's name tells whether the case variants count too. The client's engine adds them, since
  they depend on the browser's Unicode version. No verb has these names.

  Reads the `:caseless` and `:no_start_optimize` options, in a risky pattern or one with a verb also
  `:anchored` and the ones that an option setting can change, and ignores the others. The ucp and
  unicode settings are the ones in effect, after the pattern's start options.
  """
  @spec put(tuple, list, %{optional(atom) => any, ucp: boolean, unicode: boolean}) :: tuple
  def put(ast, opts, settings) do
    items = CrlfStarts.list_items(ast)

    found = find_character(ast, opts)
    found_after_repeat = if found != nil and found.after_repeat?, do: found.character

    verb? = CrlfStarts.verb?(ast)

    start_options =
      if verb? or Enum.any?(items, &match?({:start_option, "riskyLength", _length}, &1)) do
        {first, required, required_byte} = LaterCharacter.known_code_units(ast, opts, settings)
        anchored? = anchored?(ast, anchor_options(ast, opts, settings))

        kept = kept_character(required, anchored? or :anchored in opts, settings, found)
        short = if found_after_repeat != kept, do: found_after_repeat

        line_options(ast, opts, first, anchored?, verb?) ++
          required_byte_option(required_byte, first, verb?) ++
          exact_options(kept, short, first, anchored?, verb?, settings)
      else
        start_option(found_after_repeat, "neededCharacter", "neededCaselessCharacter")
      end

    if start_options == [], do: ast, else: {:concatenation, start_options ++ items}
  end

  # Returns the options in effect at the start of the pattern, along with what anchored?/2 has to know
  # about a .* in it.
  defp anchor_options(ast, opts, settings) do
    {dot_star_counts?, referenced_bits} = CrlfStarts.dot_star_rules(ast)

    opts
    |> AutoPossessifier.initial_options(settings)
    |> Map.merge(%{dot_star_counts?: dot_star_counts?, referenced_bits: referenced_bits})
  end

  # Returns true when PCRE2 tries a match only at the start of the text, since every branch starts with
  # \A, \G, a ^ that isn't multiline or a .* with dotall. The .* doesn't count in an atomic group, an
  # assertion or a group that a backreference points to. A port of is_anchored() in pcre2_compile.c.
  defp anchored?({:alternation, branches}, options) do
    # An option setting in a branch also applies to the branches after it
    {results, _options} =
      Enum.map_reduce(branches, options, fn branch, options ->
        {anchored?(branch, options), CrlfStarts.next_branch_options(branch, options)}
      end)

    Enum.all?(results)
  end

  defp anchored?({:anchor, "lineStart"}, options), do: not options.flags.multiline

  defp anchored?({:anchor, kind}, _options), do: kind in ["matchStart", "subjectStart"]

  defp anchored?({:atomic_group, content}, options) do
    anchored?(content, without_dot_star(options))
  end

  defp anchored?({:concatenation, items}, options) do
    {passed_over, rest} = Enum.split_while(items, &CrlfStarts.passed_over?/1)

    case rest do
      [item | _rest] ->
        anchored?(item, CrlfStarts.next_branch_options({:concatenation, passed_over}, options))

      [] ->
        false
    end
  end

  # PCRE2 judges a condition that's a lookaround in place of what comes after it
  defp anchored?({:conditional, condition, yes, no}, options) when no != nil do
    first =
      case condition do
        {:assertion_condition, assertion} -> assertion
        _condition -> yes
      end

    anchored?(first, options) and anchored?(no, CrlfStarts.next_branch_options(yes, options))
  end

  defp anchored?({:group, number, _name, content}, options) do
    if CrlfStarts.referenced?(number, options.referenced_bits),
      do: anchored?(content, without_dot_star(options)),
      else: anchored?(content, options)
  end

  defp anchored?({:lookaround, "ahead", false, _atomic?, content, _lengths}, options) do
    anchored?(content, without_dot_star(options))
  end

  defp anchored?({:option_group, _reset?, _set, _unset, content} = group, options) do
    anchored?(content, group_options(group, options))
  end

  # PCRE2 passes only over the first branch of a group repeated 0 times, and judges by the second.
  # Copied on purpose to match the server.
  defp anchored?({:quantifier, _min, 0, _mode, item}, options) do
    case CrlfStarts.list_branches(item) do
      [first, second | _rest] ->
        anchored?(second, CrlfStarts.next_branch_options(first, group_options(item, options)))

      _one_branch ->
        false
    end
  end

  defp anchored?({:quantifier, 0, nil, _mode, item}, options) do
    options.dot_star_counts? and matches_any?(item, options)
  end

  # PCRE2 makes (?>x)++ an ordinary possessive group
  defp anchored?({:quantifier, 1, nil, "possessive", {:atomic_group, content}}, options) do
    anchored?(content, options)
  end

  defp anchored?({:quantifier, min, _max, _mode, item} = node, options) when min > 0 do
    if CrlfStarts.atomic_repeat?(node),
      do: anchored?(item, without_dot_star(options)),
      else: anchored?(item, options)
  end

  defp anchored?({type, content}, options)
       when type in [:branch_reset_group, :non_capturing_group] do
    anchored?(content, options)
  end

  defp anchored?(_node, _options), do: false

  defp apply_option_setting(caseless?, reset?, set, unset) do
    cond do
      String.contains?(unset, "i") -> false
      String.contains?(set, "i") -> true
      reset? -> false
      true -> caseless?
    end
  end

  # Returns the start options for a character that has to be the one that PCRE2 keeps.
  defp exact_options(kept, short, first, anchored?, verb?, settings) do
    flag_option((kept != nil or verb?) and anchored?, "anchored") ++
      flag_option(kept != nil and single_byte?(first, settings), "neededAfterStart") ++
      start_option(server_case(kept, settings), "neededCharacter", "neededCaselessCharacter") ++
      start_option(short, "shortNeededCharacter", "shortNeededCaselessCharacter")
  end

  # Returns the last character that every match has, with whether its case variants count too, and
  # whether it comes after a repeat that can vary in length. last_long is the last one above U+007F
  # whose case matters, or nil. Returns nil when there is none, or when looking for it could skip a
  # match.
  defp find_character(ast, opts) do
    state =
      visit(ast, true, %{
        caseless?: :caseless in opts,
        found: nil,
        off?: :no_start_optimize in opts,
        repeat?: false
      })

    if not state.off?, do: state.found
  end

  defp flag_option(false, _name), do: []

  defp flag_option(true, name), do: [{:start_option, name, nil}]

  # Returns the options in effect inside the group.
  defp group_options({:option_group, reset?, set, unset, _content}, options) do
    AutoPossessifier.apply_option_setting(options, {:option_setting, reset?, set, unset})
  end

  defp group_options(_group, options), do: options

  # Returns the character that PCRE2 looks for in a text before it tries a match, or nil when there's
  # none or only a part of one is known.
  defp kept_character(nil, _anchored?, _settings, _found), do: nil

  defp kept_character({_byte, _caseless?, false}, true, _settings, _found), do: nil

  defp kept_character({byte, caseless?, _after_repeat?} = required, _anchored?, settings, found) do
    if single_byte?(required, settings),
      do: {byte, caseless?},
      else: long_character(byte, found)
  end

  # Returns the start option for a pattern with a verb that PCRE2 tries only at the first start and
  # after a newline. It does that when it knows no first byte.
  defp line_options(ast, opts, nil, false, true) do
    flag_option(CrlfStarts.starts_lines?(ast, opts), "skipsStartInsideLine")
  end

  defp line_options(_ast, _opts, _first, _anchored?, _verb?), do: []

  # Returns the character that takes more than one byte and ends with the given one, when it's the last
  # such one found. PCRE2 has no byte for a caseless one.
  defp long_character(byte, %{last_long: code_point}) when code_point != nil do
    if :binary.last(<<code_point::utf8>>) == byte, do: {code_point, false}
  end

  defp long_character(_byte, _found), do: nil

  # Returns true for an item that PCRE2 compiles like a dot with dotall. One is \C without :unicode.
  defp matches_any?({:single_byte}, options), do: not options.unicode?

  defp matches_any?(item, options) do
    match?(%{type: ?a}, AutoPossessifier.describe_item(item, options))
  end

  defp required_byte_option(byte, nil, true) when byte > 0,
    do: [{:start_option, "requiredByte", byte}]

  defp required_byte_option(_byte, _first, _verb?), do: []

  # Without :unicode and :ucp only ASCII letters have case variants
  defp server_case({byte, true}, %{ucp: false, unicode: false}) when byte >= 0x80 do
    {byte, false}
  end

  defp server_case(character, _settings), do: character

  # Returns true for a code unit that is a whole character.
  defp single_byte?(nil, _settings), do: false

  defp single_byte?({byte, _caseless?, _after_repeat?}, settings) do
    byte < 0x80 or not settings.unicode
  end

  defp start_option(nil, _name, _caseless_name), do: []

  defp start_option({code_point, caseless?}, name, caseless_name) do
    [{:start_option, if(caseless?, do: caseless_name, else: name), code_point}]
  end

  # Returns the state after the node, whose caseless flag is the one in effect there. required? tells
  # whether every match goes through the node.
  #
  # An option setting in a branch also applies to the branches after it.
  defp visit({:alternation, branches}, _required?, state) do
    branches
    |> Enum.reduce(state, &visit(&1, false, &2))
    |> Map.put(:caseless?, state.caseless?)
  end

  # PCRE2 takes [a] for the character itself
  defp visit({:class, false, [item]}, required?, state), do: visit(item, required?, state)

  defp visit({:concatenation, items}, required?, state) do
    Enum.reduce(items, state, &visit(&1, required?, &2))
  end

  defp visit({:conditional, condition, yes, no}, _required?, state) do
    parts =
      case condition do
        {:assertion_condition, assertion} -> [assertion, yes, no]
        _condition -> [yes, no]
      end

    parts
    |> Enum.reject(&is_nil/1)
    |> Enum.reduce(state, &visit_group(&1, false, &2))
  end

  defp visit({:group, _number, _name, content}, required?, state) do
    visit_group(content, required?, state)
  end

  defp visit({:literal, code_point}, true, %{caseless?: caseless?, found: found} = state) do
    last_long =
      if code_point >= 0x80 and not caseless?,
        do: code_point,
        else: found && found.last_long

    character = {code_point, caseless?}

    %{state | found: %{after_repeat?: state.repeat?, character: character, last_long: last_long}}
  end

  defp visit({:lookaround, _direction, _negated?, _atomic?, content, _lengths}, _required?, state) do
    visit_group(content, false, state)
  end

  defp visit({:option_group, reset?, set, unset, content}, required?, state) do
    caseless? = apply_option_setting(state.caseless?, reset?, set, unset)

    content
    |> visit(required?, %{state | caseless?: caseless?})
    |> Map.put(:caseless?, state.caseless?)
  end

  defp visit({:option_setting, reset?, set, unset}, _required?, state) do
    %{state | caseless?: apply_option_setting(state.caseless?, reset?, set, unset)}
  end

  defp visit({:quantifier, min, max, _mode, item}, required?, state) do
    new_state = visit(item, required? and min > 0, state)

    %{new_state | repeat?: new_state.repeat? or max != min}
  end

  defp visit({:script_run, _atomic?, content}, _required?, state) do
    visit_group(content, false, state)
  end

  # After \C a literal can match one byte of a character
  defp visit({:single_byte}, _required?, state), do: %{state | off?: true}

  defp visit({:start_option, "NO_START_OPT", _value}, _required?, state) do
    %{state | off?: true}
  end

  defp visit({:subroutine, _number, _name}, _required?, state), do: %{state | repeat?: true}

  defp visit({:verb, "accept", _name}, _required?, state), do: %{state | off?: true}

  defp visit({type, content}, required?, state)
       when type in [:atomic_group, :non_capturing_group] do
    visit_group(content, required?, state)
  end

  defp visit({:branch_reset_group, content}, _required?, state) do
    visit_group(content, false, state)
  end

  defp visit(_node, _required?, state), do: state

  # An option setting in a group applies only to the rest of the group
  defp visit_group(content, required?, state) do
    content
    |> visit(required?, state)
    |> Map.put(:caseless?, state.caseless?)
  end

  defp without_dot_star(options), do: %{options | dot_star_counts?: false}
end
