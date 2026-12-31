defmodule Hologram.Regex.LaterCharacter do
  @moduledoc """
  Works out for a parsed pattern whether PCRE2 misses the matches with no second letter.

  When PCRE2 doesn't know what a match starts with, it takes a letter that a lookahead at the start
  asks for. It then looks for the last letter that every match has only after the first one, unless
  the two are the same. It compares them without looking at their case, so in caseless `(?=a)b?A` it
  takes `a` and `A` for two letters, and doesn't match in `"a"`. It's a bug of PCRE2, copied to match
  the server.

  The letters have to be exactly the ones that PCRE2 finds, since with another one real matches would
  be lost. So the functions here are ports of the ones in `pcre2_compile.c`.

  With the `:anchored` compile option PCRE2 looks for the last letter only when a repeat with a
  variable count comes before it. In `(?=a)(?:|b)A` there's none, but it still takes `a` and `A` for
  two characters, so it only misses a match at the last character.

  A code unit is a byte here, given with whether its case doesn't matter and whether a repeat with a
  variable count comes before it in the pattern. It's `:none` when PCRE2 knows of none, and `nil`
  when no item has set it yet.

  WARNING: must give the same tree as the client's `putLaterCharacter()` in
  `regex_later_character.mjs`.
  """

  # TODO: once an OTP release has the fix for https://github.com/PCRE2Project/pcre2/issues/1216, remove
  # put/3 with the functions that only it uses, and move known_code_units/3 with its own to
  # Hologram.Regex.NeededCharacter.

  alias Hologram.Regex.AutoPossessifier
  alias Hologram.Regex.CrlfStarts

  # Groups that PCRE2 marks when they can match nothing and are repeated with +. It turns an atomic
  # group repeated with ++ into a plain group first.
  @markable_group_types [:branch_reset_group, :non_capturing_group, :option_group]

  @typedoc """
  A byte, whether its case doesn't matter and whether a repeat with a variable count comes before it.
  """
  @type code_unit :: {byte, boolean, boolean}

  defguardp is_known(code_unit) when is_tuple(code_unit)

  @doc """
  Returns the given tree, with a start option in front when PCRE2 misses the matches with no second
  letter.

  The option holds that letter, and its name tells whether the letter's case doesn't matter. No verb
  has these names. Reads the `:anchored` and `:no_start_optimize` options and the ones that an option
  setting can change, like `:caseless`, and ignores the others. The ucp and unicode settings are the
  ones in effect, after the pattern's start options.
  """
  @spec put(tuple, list, %{optional(atom) => any, ucp: boolean, unicode: boolean}) :: tuple
  def put(ast, opts, settings) do
    items = CrlfStarts.list_items(ast)
    options = CrlfStarts.start_options(opts, settings)

    with true <- CrlfStarts.start_optimized?(items, opts),
         asserted when is_known(asserted) <- asserted_letter(ast, options, false),
         {first, required, _byte} when is_known(required) and not is_known(first) <-
           pattern_code_units(ast, options),
         true <- same_letter?(asserted, required) do
      {:concatenation, [start_option(required, :anchored in opts) | items]}
    else
      _no_match_missed -> ast
    end
  end

  @doc """
  Returns the first code unit that PCRE2 knows every match of the given tree to start with, and the last
  one that it knows every match to have after it. Each is `nil` when PCRE2 knows of none.

  The third value is the byte that PCRE2 compares with the one that a lookahead at the start asks for:
  it keeps the value of the last one it required, also when it finds that a match can go without it.
  It's 0 when there was none, or when the pattern has no positive lookahead.

  They can be the first and the last byte of a character that takes more than one. Reads the same
  options as `put/3`, except for `:anchored`.
  """
  @spec known_code_units(tuple, list, %{
          optional(atom) => any,
          ucp: boolean,
          unicode: boolean
        }) :: {code_unit | nil, code_unit | nil, byte}
  def known_code_units(ast, opts, settings) do
    if ast
       |> CrlfStarts.list_items()
       |> CrlfStarts.start_optimized?(opts) do
      {first, required, required_byte} =
        pattern_code_units(ast, CrlfStarts.start_options(opts, settings))

      {or_else(first, nil), or_else(required, nil), required_byte}
    else
      {nil, nil, 0}
    end
  end

  # Returns the letter that the first item of a branch asks for, see asserted_letter/3.
  #
  # A pattern's branches are an item of their own after a start option.
  defp asserted_item_letter({:alternation, _branches} = node, options, lookahead?) do
    asserted_letter(node, options, lookahead?)
  end

  defp asserted_item_letter(
         {:lookaround, "ahead", false, _atomic?, content, _lengths},
         options,
         _lookahead?
       ) do
    asserted_letter(content, options, true)
  end

  defp asserted_item_letter(
         {:option_group, reset?, set, unset, content},
         options,
         lookahead?
       ) do
    group_options = CrlfStarts.apply_all_options(options, {:option_setting, reset?, set, unset})

    asserted_letter(content, group_options, lookahead?)
  end

  defp asserted_item_letter({:quantifier, 0, _max, _mode, _item}, _options, _lookahead?), do: nil

  # PCRE2 marks a group repeated with + that can match nothing with an opcode of its own, which
  # find_firstassertedcu() doesn't look into
  defp asserted_item_letter({:quantifier, 1, nil, _mode, item}, options, lookahead?)
       when elem(item, 0) in @markable_group_types do
    if AutoPossessifier.must_consume?(item), do: asserted_item_letter(item, options, lookahead?)
  end

  defp asserted_item_letter(
         {:quantifier, 1, nil, "possessive", {:atomic_group, _content} = item},
         options,
         lookahead?
       ) do
    if AutoPossessifier.must_consume?(item), do: asserted_item_letter(item, options, lookahead?)
  end

  defp asserted_item_letter({:quantifier, _min, _max, _mode, item}, options, lookahead?) do
    asserted_item_letter(item, options, lookahead?)
  end

  defp asserted_item_letter(node, options, true) when elem(node, 0) in [:class, :literal] do
    case describe_character(node, options) do
      %{first: {byte, _caseless?, _after_repeat?} = letter}
      when byte in ?A..?Z or byte in ?a..?z ->
        letter

      _other ->
        nil
    end
  end

  defp asserted_item_letter(node, options, lookahead?)
       when elem(node, 0) in [
              :atomic_group,
              :branch_reset_group,
              :group,
              :non_capturing_group,
              :script_run
            ] do
    asserted_letter(group_content(node), options, lookahead?)
  end

  defp asserted_item_letter(_node, _options, _lookahead?), do: nil

  # Returns the letter that a lookahead at the start of every branch asks for, or nil. A port of
  # find_firstassertedcu(). Characters that aren't ASCII letters don't matter here.
  defp asserted_letter(node, options, lookahead?) do
    # An option setting in a branch also applies to the branches after it
    {letters, _options} =
      node
      |> list_alternatives()
      |> Enum.map_reduce(options, &branch_asserted_letter(&1, &2, lookahead?))

    case Enum.uniq(letters) do
      [letter] -> letter
      _different_letters -> nil
    end
  end

  # Returns the letter of a branch, along with the options in effect after it.
  defp branch_asserted_letter(branch, options, lookahead?) do
    {result, options} =
      branch
      |> CrlfStarts.list_items()
      |> Enum.reduce({:not_found, options}, fn
        {:option_setting, _reset?, _set, _unset} = setting, {result, options} ->
          {result, CrlfStarts.apply_all_options(options, setting)}

        item, {:not_found, options} ->
          compiled = CrlfStarts.compiled_item(item, options)

          if compiled == nil or skipped?(compiled),
            do: {:not_found, options},
            else: {{:found, asserted_item_letter(compiled, options, lookahead?)}, options}

        _item, acc ->
          acc
      end)

    case result do
      {:found, letter} -> {letter, options}
      :not_found -> {nil, options}
    end
  end

  # Returns the state after a branch, which has its first and required code unit and the options in
  # effect after it. A port of compile_branch().
  #
  # For an item that can be left out, PCRE2 goes back to the values that it saved before the item. Some
  # items don't save them, so it goes back further there: after (?=a)b?Ax? it still requires A, but
  # with caseless and unicode not after (?=a)b?As?, since s has three case forms. Copied on purpose,
  # since it decides which matches the server misses.
  defp branch_code_units(branch, options, context) do
    state = %{
      context: context,
      first: nil,
      options: options,
      required: :none,
      # The value of the last required code unit, also when it's no longer required
      required_byte: 0,
      saved_first: nil,
      saved_required: :none,
      saved_required_byte: 0
    }

    branch
    |> CrlfStarts.list_items()
    |> Enum.reduce(state, fn item, state ->
      new_state = read_item(item, state)

      %{new_state | required_byte: required_byte(new_state.required, new_state.required_byte)}
    end)
  end

  # Returns the first and last byte of the character that an item stands for, or nil when it's not a
  # single character, or one that PCRE2 has no bytes for: a caseless one takes more than one byte, or
  # has more than two case forms.
  defp describe_character(node, options) do
    case AutoPossessifier.describe_item(node, options) do
      %{chars: [char | variants], negated?: false} when length(variants) < 2 ->
        caseless? = options.flags.caseless or variants != []
        bytes = if options.unicode?, do: <<char::utf8>>, else: <<char>>

        if not caseless? or byte_size(bytes) == 1 do
          %{
            first: {:binary.first(bytes), caseless?, false},
            last: {:binary.last(bytes), caseless?, false},
            single_byte?: byte_size(bytes) == 1
          }
        end

      _other ->
        nil
    end
  end

  # Returns the first and the required code unit of a pattern or a group, along with the context after
  # it. The required one is the last that every match has. A port of compile_regex().
  #
  # The context has the names that scan_pattern/1 finds and whether the items read so far have a repeat
  # with a variable count.
  defp group_code_units(node, options, context) do
    # An option setting in a branch also applies to the branches after it
    {[group | rest], {_options, new_context}} =
      node
      |> list_alternatives()
      |> Enum.map_reduce({options, context}, fn branch, {options, context} ->
        state = branch_code_units(branch, options, context)

        {{state.first, state.required, state.required_byte}, {state.options, state.context}}
      end)

    {first, required, required_byte} = Enum.reduce(rest, group, &merge_branch/2)

    {first, required, required_byte, new_context}
  end

  defp group_content(node), do: elem(node, tuple_size(node) - 1)

  defp list_alternatives({:alternation, branches}), do: branches

  defp list_alternatives(node), do: [node]

  # Marks a code unit that comes after the items read so far.
  defp mark_repeat({byte, caseless?, after_repeat?}, context) do
    {byte, caseless?, after_repeat? or context.after_repeat?}
  end

  defp mark_repeat(code_unit, _context), do: code_unit

  # The first code unit of a branch is one that the branch requires too
  defp merge_branch({branch_first, branch_required, _byte}, {first, required, required_byte}) do
    {merged_first, required} =
      cond do
        first == branch_first -> {first, required}
        is_known(first) -> {:none, or_else(required, first)}
        true -> {:none, required}
      end

    branch_required =
      if not is_known(merged_first) and is_known(branch_first),
        do: or_else(branch_required, branch_first),
        else: branch_required

    {
      merged_first,
      merge_required(required, branch_required),
      required_byte(required, required_byte)
    }
  end

  # Only whether a repeat comes before them can differ
  defp merge_required({byte, caseless?, after_repeat_1?}, {byte, caseless?, after_repeat_2?}) do
    {byte, caseless?, after_repeat_1? or after_repeat_2?}
  end

  defp merge_required(_required_1, _required_2), do: :none

  defp or_else(code_unit, _default) when is_known(code_unit), do: code_unit

  defp or_else(_code_unit, default), do: default

  # Returns the first and the required code unit of a pattern. With an (*ACCEPT) PCRE2 requires none,
  # but it keeps the first one.
  defp pattern_code_units(ast, options) do
    scan = scan_pattern(ast)

    context = %{after_repeat?: false, shared_names: scan.shared}

    # A pattern's branches are an item of their own after a start option
    last_item =
      ast
      |> CrlfStarts.list_items()
      |> List.last()

    pattern = if match?({:alternation, _branches}, last_item), do: last_item, else: ast

    {first, required, required_byte, _context} = group_code_units(pattern, options, context)

    cond do
      scan.accept? -> {first, :none, 0}
      scan.lookahead? -> {first, required, required_byte}
      true -> {first, required, 0}
    end
  end

  defp positive_lookahead?({:quantifier, _min, _max, _mode, item}), do: positive_lookahead?(item)

  defp positive_lookahead?({:lookaround, direction, negated?, _atomic?, _content, _lengths}) do
    direction == "ahead" and not negated?
  end

  defp read_character(node, state) do
    case AutoPossessifier.describe_item(node, state.options) do
      # One with more than two case forms, like k with unicode, is a property for PCRE2
      %{chars: [_char_1, _char_2, _char_3 | _rest], negated?: false} when state.first == nil ->
        %{state | first: :none, saved_first: :none}

      %{chars: [_char_1, _char_2, _char_3 | _rest], negated?: false} ->
        state

      %{chars: _chars, negated?: false} ->
        node
        |> describe_character(state.options)
        |> set_character(state)

      _other ->
        read_unknown(state)
    end
  end

  # Returns the state after a group.
  defp read_group(node, options, state) do
    {first, required, _byte, context} = group_code_units(node, options, state.context)
    saved_state = %{save(state) | context: context}

    if state.first == nil and first != nil do
      %{
        saved_state
        | first: first,
          required: or_else(required, state.required),
          saved_first: :none
      }
    else
      group_required = or_else(required, mark_repeat(first, state.context))

      %{saved_state | required: or_else(group_required, state.required)}
    end
  end

  # Returns the state after an item of a branch.
  defp read_item({:anchor, "lineEnd"}, state), do: state

  defp read_item({:anchor, "lineStart"}, state) do
    if state.options.flags.multiline and state.first == nil,
      do: %{state | first: :none, saved_first: :none},
      else: state
  end

  defp read_item({:anchor, _kind}, state), do: save(state)

  # PCRE2 doesn't save the first code unit at a name that several groups share
  defp read_item({:backreference, _number, name}, %{first: nil} = state) do
    if name in state.context.shared_names,
      do: %{state | first: :none},
      else: %{state | first: :none, saved_first: :none}
  end

  defp read_item({:backreference, _number, _name}, state), do: state

  # Only for the repeats in it, since a match can go without it
  defp read_item({:conditional, condition, yes, nil}, state) do
    {_first, _required, _byte, context} =
      condition
      |> yes_branch(yes)
      |> group_code_units(state.options, state.context)

    new_state = %{state | context: context}

    if condition == {:define_condition}, do: new_state, else: read_unknown(new_state)
  end

  defp read_item({:conditional, condition, yes, no}, state) do
    read_group({:alternation, [yes_branch(condition, yes), no]}, state.options, state)
  end

  # Also reads the content of the other lookarounds, for the repeats in them
  defp read_item({:lookaround, direction, negated?, _atomic?, content, _lengths}, state) do
    {first, required, _byte, context} = group_code_units(content, state.options, state.context)
    saved_state = %{save(state) | context: context}

    if direction == "ahead" and not negated? and is_known(first) and is_known(required),
      do: %{saved_state | required: required},
      else: saved_state
  end

  defp read_item({:option_group, reset?, set, unset, content}, state) do
    options = CrlfStarts.apply_all_options(state.options, {:option_setting, reset?, set, unset})

    read_group(content, options, state)
  end

  defp read_item({:option_setting, _reset?, _set, _unset} = setting, state) do
    %{state | options: CrlfStarts.apply_all_options(state.options, setting)}
  end

  defp read_item({:quantifier, min, max, _mode, item}, state) do
    new_state = read_repeat(item, min, state)

    if min == max,
      do: new_state,
      else: put_in(new_state.context.after_repeat?, true)
  end

  defp read_item({:start_option, _name, _value}, state), do: state

  defp read_item({:subroutine, _number, _name}, state) do
    first = state.first || :none

    %{state | first: first, saved_first: first}
  end

  # No first code unit can come after an (*ACCEPT)
  defp read_item({:verb, "accept", _name}, state), do: %{state | first: state.first || :none}

  defp read_item({:verb, _verb, _name}, state), do: state

  defp read_item(node, state) when elem(node, 0) in [:class, :literal] do
    read_character(node, state)
  end

  defp read_item({:match_start_reset}, state), do: save(state)

  defp read_item(node, state) do
    if CrlfStarts.group?(node) do
      node
      |> group_content()
      |> read_group(state.options, state)
    else
      read_unknown(state)
    end
  end

  # Returns the state after a repeated item.
  defp read_repeat(item, 0, state) do
    new_state = read_item(item, state)

    %{
      new_state
      | first: new_state.saved_first,
        required: new_state.saved_required,
        required_byte: new_state.saved_required_byte
    }
  end

  defp read_repeat(item, 1, state), do: read_item(item, state)

  # The second copy comes after the first one
  defp read_repeat(item, _min, state) do
    new_state = read_item(item, state)

    if elem(item, 0) in [:class, :literal] do
      case describe_character(item, state.options) do
        %{last: last, single_byte?: true} ->
          %{new_state | required: mark_repeat(last, state.context)}

        _other ->
          new_state
      end
    else
      if state.first == nil and is_known(new_state.first),
        do: %{new_state | required: or_else(new_state.required, new_state.first)},
        else: new_state
    end
  end

  # Reads an item that can match different characters.
  defp read_unknown(state), do: save(%{state | first: state.first || :none})

  # Returns true when the two are the two cases of the same letter, and the case of one
  # doesn't matter. The first one has to be an ASCII letter.
  defp same_letter?(
         {letter, asserted_caseless?, _asserted_after_repeat?},
         {byte, required_caseless?, _required_after_repeat?}
       ) do
    Bitwise.bxor(letter, byte) == ?a - ?A and (asserted_caseless? or required_caseless?)
  end

  defp required_byte({byte, _caseless?, _after_repeat?}, _last_byte), do: byte

  defp required_byte(_none, last_byte), do: last_byte

  defp save(state) do
    %{
      state
      | saved_first: state.first,
        saved_required: state.required,
        saved_required_byte: state.required_byte
    }
  end

  defp scan_node({:group, number, name, content}, state) when name != nil do
    numbers = Map.put_new(state.numbers, name, number)

    shared = if numbers[name] == number, do: state.shared, else: MapSet.put(state.shared, name)

    scan_node(content, %{state | numbers: numbers, shared: shared})
  end

  defp scan_node({:lookaround, "ahead", false, _atomic?, content, _lengths}, state) do
    scan_node(content, %{state | lookahead?: true})
  end

  defp scan_node({:verb, "accept", _name}, state), do: %{state | accept?: true}

  defp scan_node(node, state) when is_tuple(node) do
    node
    |> Tuple.to_list()
    |> scan_node(state)
  end

  defp scan_node(nodes, state) when is_list(nodes), do: Enum.reduce(nodes, state, &scan_node/2)

  defp scan_node(_value, state), do: state

  # Returns whether the pattern has an (*ACCEPT), after which PCRE2 requires no code unit, whether it
  # has a positive lookahead, and the names that groups with different numbers share.
  defp scan_pattern(ast) do
    scan_node(ast, %{accept?: false, lookahead?: false, numbers: %{}, shared: MapSet.new()})
  end

  defp set_character(nil, %{first: nil} = state) do
    %{
      state
      | first: :none,
        required: :none,
        saved_first: :none,
        saved_required: state.required,
        saved_required_byte: state.required_byte
    }
  end

  defp set_character(character, %{first: nil} = state) do
    required =
      if character.single_byte?,
        do: state.required,
        else: mark_repeat(character.last, state.context)

    %{
      state
      | first: character.first,
        required: required,
        saved_first: :none,
        saved_required: state.required,
        saved_required_byte: state.required_byte
    }
  end

  defp set_character(nil, state), do: save(state)

  defp set_character(character, state) do
    %{save(state) | required: mark_repeat(character.last, state.context)}
  end

  # Returns true for an item that PCRE2 passes over when it looks for the first one of a branch, also
  # a word boundary, a negative lookahead or a lookbehind.
  defp skipped?(node) do
    CrlfStarts.passed_over?(node) or CrlfStarts.word_boundary?(node) or
      (CrlfStarts.lookaround?(node) and not positive_lookahead?(node))
  end

  defp start_option({_byte, _caseless?, false}, true),
    do: {:start_option, "laterAnyCharacter", nil}

  defp start_option({byte, true, _after_repeat?}, _anchored?) do
    {:start_option, "laterCaselessCharacter", byte}
  end

  defp start_option({byte, false, _after_repeat?}, _anchored?) do
    {:start_option, "laterCharacter", byte}
  end

  # PCRE2 puts the condition's lookaround in front of the yes branch.
  defp yes_branch({:assertion_condition, assertion}, yes) do
    {:concatenation, [assertion | CrlfStarts.list_items(yes)]}
  end

  defp yes_branch(_condition, yes), do: yes
end
