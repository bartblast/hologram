defmodule Hologram.Regex.CrlfStarts do
  @moduledoc """
  Works out whether a match of a parsed pattern can't start between the CR and LF of a CRLF pair,
  except at the position where the run starts.

  When the newline can be CR LF, PCRE2 moves such a start past the LF, unless the pattern has an
  explicit CR or LF. A pattern whose every branch starts with `^` or `.*` is tried only after a
  newline and never inside a pair, so with multiline `^\\n` finds nothing in `"a\\r\\nb"`, also when
  the newline is any and `^` itself matches between CR and LF. That's one of PCRE2's start
  optimizations, copied on purpose to match the server.

  Another one makes an exception. PCRE2 jumps to the first character that a match can start with, so
  when that can be LF but not CR, it jumps over the CR and does start at the LF: `[\\t-\\f]b` matches
  in `"a\\r\\nb"`. Copied on purpose too. But after a `(*SKIP)` to the LF, or when it tries the LF again
  after a named one without its mark, PCRE2 moves the start past it anyway.

  WARNING: must give the same tree as the client's `putCrlfStarts()` in `regex_crlf_starts.mjs`.
  """

  alias Hologram.Regex.AutoPossessifier

  # PCRE2 stops looking for what a match can start with after this many groups, where each copy of a
  # repeated group counts. The limit also keeps nested repeats fast here.
  @max_visited_groups 1_000

  # Newline conventions with a two-char CR LF sequence.
  @newline_pair_conventions [:any, :anycrlf, :crlf]

  # The shorthands that PCRE2 knows the characters of, and the ones among them that match CR and LF.
  @known_types ~c"DRSWdhsvw"
  @newline_types ~c"DRWsv"

  defguardp is_newline_code_point(code_point) when code_point in [?\n, ?\r]

  @doc """
  Returns the options in effect after an option setting. The letters are the ones of all the options,
  and setting or unsetting x also unsets xx.
  """
  @spec apply_all_options(AutoPossessifier.item_options(), tuple) ::
          AutoPossessifier.item_options()
  def apply_all_options(options, {:option_setting, reset?, set, unset} = setting) do
    added = list_option_letters(set)
    unset_letters = list_option_letters(unset)

    removed =
      if ("x" in added and "xx" not in added) or "x" in unset_letters,
        do: ["xx" | unset_letters],
        else: unset_letters

    kept =
      if reset?,
        do: MapSet.difference(options.letters, MapSet.new(~w(i m n s x xx))),
        else: options.letters

    letters =
      kept
      |> MapSet.union(MapSet.new(added))
      |> MapSet.difference(MapSet.new(removed))

    options
    |> AutoPossessifier.apply_option_setting(setting)
    |> Map.put(:letters, letters)
  end

  @doc """
  Returns true for a possessive repeat of a group that PCRE2 puts in an atomic group. It has an opcode
  of its own for `++`.
  """
  @spec atomic_repeat?(tuple) :: boolean
  def atomic_repeat?({:quantifier, 1, nil, "possessive", _item}), do: false

  def atomic_repeat?({:quantifier, _min, _max, mode, _item}), do: mode == "possessive"

  @doc """
  Returns the item that PCRE2 compiles the given one to, where it matters for what a match can start
  with, or `nil` for a character repeated zero times, which it leaves out.

  PCRE2 also makes `(?!)` a `(*FAIL)`, unless it's repeated.
  """
  @spec compiled_item(tuple, AutoPossessifier.item_options()) :: tuple | nil
  def compiled_item({:quantifier, min, max, mode, item} = node, options) do
    cond do
      not group?(item) ->
        compiled_character_repeat(node, options)

      AutoPossessifier.never_entered?(item) ->
        item

      max == 0 ->
        node

      max == nil and elem(item, 0) == :lookaround ->
        compiled_group_repeat({:quantifier, min, min + 1, mode, item})

      true ->
        compiled_group_repeat(node)
    end
  end

  def compiled_item(node, options) do
    if empty_negative_lookahead?(node, options), do: {:verb, "fail", nil}, else: node
  end

  @doc """
  Returns whether PCRE2 looks at a `.*` that a branch of the pattern starts with to tell where a match
  can start, and the bits of the groups that a backreference points to, in which it doesn't. See
  `referenced?/2`.
  """
  @spec dot_star_rules(tuple) :: {boolean, MapSet.t(integer)}
  def dot_star_rules(ast) do
    ast
    |> scan_pattern()
    |> list_dot_star_rules()
  end

  @doc """
  Returns the first byte that PCRE2 knows every match to start with, as the byte and whether its case
  doesn't matter. Returns `:none` when PCRE2 knows of none, and `nil` for a node that leaves the first
  byte to what comes after it.
  """
  @spec first_code_unit(tuple, AutoPossessifier.item_options()) :: {byte, boolean} | :none | nil
  def first_code_unit({:alternation, branches}, options) do
    # An option setting in a branch also applies to the branches after it
    {[first | rest], _options} =
      Enum.map_reduce(branches, options, fn branch, options ->
        {first_code_unit(branch, options), next_branch_options(branch, options)}
      end)

    if Enum.all?(rest, &(&1 == first)), do: first, else: :none
  end

  def first_code_unit({:anchor, kind}, options) do
    if kind == "lineStart" and options.flags.multiline, do: :none
  end

  def first_code_unit({:concatenation, items}, options) do
    {result, _options} =
      Enum.reduce_while(items, {nil, options}, fn
        item, {nil, options} ->
          {:cont, {first_code_unit(item, options), next_branch_options(item, options)}}

        # PCRE2 forgets the first byte at an optional backreference right after it or after other
        # backreferences, so ()(*COMMIT)a\1?\C and ()(*COMMIT)a\1+\1?\C don't match in "€a". Copied on
        # purpose to match the server.
        {:quantifier, 0, _max, _mode, {:backreference, _number, _name}}, {_byte, options} ->
          {:halt, {:none, options}}

        {:quantifier, _min, _max, _mode, {:backreference, _number, _name}}, acc ->
          {:cont, acc}

        item, acc when elem(item, 0) in [:backreference, :option_setting, :verb] ->
          {:cont, acc}

        _item, acc ->
          {:halt, acc}
      end)

    result
  end

  def first_code_unit({:conditional, {:define_condition}, _yes, _no}, _options), do: nil

  def first_code_unit({:conditional, _condition, _yes, nil}, _options), do: :none

  def first_code_unit({:conditional, _condition, yes, no}, options) do
    first_code_unit({:alternation, [yes, no]}, options)
  end

  def first_code_unit({:option_group, reset?, set, unset, content}, options) do
    setting = {:option_setting, reset?, set, unset}

    first_code_unit(content, AutoPossessifier.apply_option_setting(options, setting))
  end

  def first_code_unit({:quantifier, min, _max, _mode, item}, options) do
    result = first_code_unit(item, options)

    if min == 0 and result != nil, do: :none, else: result
  end

  def first_code_unit({:verb, verb, _name}, _options), do: if(verb == "accept", do: :none)

  def first_code_unit(node, options) when elem(node, 0) in [:class, :literal] do
    case AutoPossessifier.describe_item(node, options) do
      %{chars: [char | variants], negated?: false} when length(variants) < 2 ->
        first_byte(char, options.flags.caseless or variants != [], options.unicode?)

      _other ->
        :none
    end
  end

  def first_code_unit(node, _options)
      when elem(node, 0) in [:lookaround, :match_start_reset, :option_setting, :start_option],
      do: nil

  def first_code_unit(node, options) do
    case list_branches(node) do
      [] -> :none
      _branches -> first_code_unit(elem(node, tuple_size(node) - 1), options)
    end
  end

  @doc """
  Returns true for an item that PCRE2 repeats as a group.
  """
  @spec group?(tuple) :: boolean
  def group?({:subroutine, _number, _name}), do: true

  def group?(node), do: list_branches(node) != []

  @doc """
  Returns whether a match can start with CR and with LF, or `nil` when PCRE2 doesn't know what a match
  can start with. A port of `set_start_bits()` in `pcre2_study.c`. The two can be wrong in a pattern
  with an explicit CR or LF. In any other only a class can match one of the two but not the other.

  PCRE2 gives up at many items, like at a condition or a property, or after 1000 groups. So
  `[\\t-\\f]b|\\p{L}` doesn't match in `"a\\r\\nb"`. It also doesn't always look into a lookahead, see
  `drop_lookaheads_before_character/1`, but it does look into an optional negative one, so
  `(?!\\s)?[\\t-\\f]b` doesn't match there either. Copied on purpose to match the server.
  """
  @spec known_starts(tuple, AutoPossessifier.item_options()) ::
          %{cr?: boolean, lf?: boolean} | nil
  def known_starts(ast, options) do
    case visit(ast, options, %{cr?: false, lf?: false, visited_groups: 0}) do
      {true, state} -> Map.take(state, [:cr?, :lf?])
      _unknown -> nil
    end
  end

  @doc """
  Returns the branches of a group, or an empty list for any other item. An atomic script run has one
  branch, since PCRE2 puts its branches in an atomic group inside it.
  """
  @spec list_branches(tuple) :: list(tuple)
  def list_branches({:conditional, _condition, yes, no}), do: [yes | List.wrap(no)]

  def list_branches({:group, _number, _name, content}), do: list_content_branches(content)

  def list_branches({:lookaround, _direction, _negated?, _atomic?, content, _lengths}) do
    list_content_branches(content)
  end

  def list_branches({:option_group, _reset?, _set, _unset, content}) do
    list_content_branches(content)
  end

  def list_branches({:script_run, true, content}), do: [content]

  def list_branches({:script_run, false, content}), do: list_content_branches(content)

  def list_branches({type, content})
      when type in [:atomic_group, :branch_reset_group, :non_capturing_group] do
    list_content_branches(content)
  end

  def list_branches(_item), do: []

  @doc """
  Returns the items of a concatenation, or the node itself in a list.
  """
  @spec list_items(tuple) :: list(tuple)
  def list_items({:concatenation, items}), do: items

  def list_items(node), do: [node]

  @doc """
  Returns true for a lookaround, also one repeated a fixed number of times, since each copy is a
  lookaround.
  """
  @spec lookaround?(tuple) :: boolean
  def lookaround?({:quantifier, count, count, _mode, item}) when count > 0, do: lookaround?(item)

  def lookaround?(node), do: elem(node, 0) == :lookaround

  @doc """
  Returns the options in effect after the given branch or item. An option setting in a branch also
  applies to the branches after it.
  """
  @spec next_branch_options(tuple, AutoPossessifier.item_options()) ::
          AutoPossessifier.item_options()
  def next_branch_options(branch, options) do
    branch
    |> list_items()
    |> Enum.filter(&(elem(&1, 0) == :option_setting))
    |> Enum.reduce(options, &AutoPossessifier.apply_option_setting(&2, &1))
  end

  @doc """
  Returns true for an item that PCRE2 compiles to nothing, or passes over when it looks for the first
  item of a branch.
  """
  @spec passed_over?(tuple) :: boolean
  def passed_over?({:conditional, _condition, _yes, _no} = node) do
    AutoPossessifier.never_entered?(node)
  end

  def passed_over?({:option_setting, _reset?, _set, _unset}), do: true

  def passed_over?({:quantifier, _min, max, _mode, item}) do
    AutoPossessifier.never_entered?(item) or
      (max == 0 and not match?([_first, _second | _rest], list_branches(item)))
  end

  def passed_over?({:start_option, _name, _value}), do: true

  # One with a name starts with an item that holds the name, except for these
  def passed_over?({:verb, verb, name}), do: name != nil and verb not in ["accept", "fail"]

  def passed_over?(_node), do: false

  @doc """
  Returns the given tree, with a start option in front when a match can't start inside a CRLF pair, or
  another one when it can't only after a `(*SKIP)`.

  No verb has the options' names, which are the settings that the client's engine reads them into.
  Reads the `:no_start_optimize` option and the ones that an option setting can change, like
  `:caseless`, and ignores the others. The newline, ucp and unicode settings are the ones in effect,
  after the pattern's start options.
  """
  @spec put(tuple, list, %{newline: atom, ucp: boolean, unicode: boolean}) :: tuple
  def put(ast, opts, settings) do
    name =
      if settings.newline in @newline_pair_conventions,
        do: crlf_start_option(ast, opts, settings)

    if name,
      do: {:concatenation, [{:start_option, name, nil} | list_items(ast)]},
      else: ast
  end

  @doc """
  Returns whether PCRE2 takes the group for one that a backreference points to. The bits come from
  `dot_star_rules/1`.
  """
  @spec referenced?(integer, MapSet.t(integer)) :: boolean
  def referenced?(number, bits), do: group_bit(number) in bits

  @doc """
  Returns whether PCRE2 skips starts that can't match. The items are the pattern's.
  """
  @spec start_optimized?(list(tuple), list) :: boolean
  def start_optimized?(items, opts) do
    :no_start_optimize not in opts and {:start_option, "NO_START_OPT", nil} not in items
  end

  @doc """
  Returns the options in effect at the start of a pattern, with the letters of all the ones that are
  set.
  """
  @spec start_options(list, %{
          optional(atom) => any,
          ucp: boolean,
          unicode: boolean
        }) :: AutoPossessifier.item_options()
  def start_options(opts, settings) do
    letters = [
      caseless: "i",
      dotall: "s",
      dupnames: "J",
      extended: "x",
      multiline: "m",
      no_auto_capture: "n",
      ungreedy: "U"
    ]

    opts
    |> AutoPossessifier.initial_options(settings)
    |> Map.put(
      :letters,
      for({opt, letter} <- letters, opt in opts, into: MapSet.new(), do: letter)
    )
  end

  @doc """
  Returns true when every branch of the pattern starts with `^` or `.*` the way PCRE2 sees it, so that a
  match can start only at the start of the run or of a line.
  """
  @spec starts_lines?(tuple, list) :: boolean
  def starts_lines?(ast, opts) do
    {dot_star_counts?, bits} = dot_star_rules(ast)
    flags = %{dot_star_counts?: dot_star_counts?, dotall?: :dotall in opts}

    starts_at_line_start?(ast, flags, bits)
  end

  @doc """
  Returns whether the pattern has a verb like `(*COMMIT)` anywhere, start options not included.
  """
  @spec verb?(tuple) :: boolean
  def verb?(ast), do: scan_pattern(ast).verb?

  @doc """
  Returns true for `\\b` and `\\B`.
  """
  @spec word_boundary?(tuple) :: boolean
  def word_boundary?(node) do
    node in [{:anchor, "wordBoundary"}, {:anchor, "nonWordBoundary"}]
  end

  defp add_newlines(%{type: type}, state) when type in @newline_types do
    %{state | cr?: true, lf?: true}
  end

  defp add_newlines(%{low: %MapSet{} = low}, state) do
    %{state | cr?: state.cr? or ?\r in low, lf?: state.lf? or ?\n in low}
  end

  defp add_newlines(_item, state), do: state

  # Returns true for a possessive repeat of a single character that PCRE2 puts in an atomic group, like
  # \d{1,3}+. It writes that out as \d\d{0,2}, and has no possessive opcode for the first part.
  # Characters and classes, as in a{1,3}+, have one for the whole repeat.
  defp atomic_character_repeat?({:quantifier, 1, max, "possessive", item}, options)
       when is_integer(max) and max > 1 do
    case AutoPossessifier.describe_item(item, options) do
      %{chars: chars} -> length(chars) > 2
      %{low: _low} -> false
      _other -> true
    end
  end

  defp atomic_character_repeat?(_node, _options), do: false

  # Only the dotall flag matters here.
  defp apply_option_setting(flags, reset?, set, unset) do
    cond do
      String.contains?(unset, "s") -> %{flags | dotall?: false}
      String.contains?(set, "s") -> %{flags | dotall?: true}
      reset? -> %{flags | dotall?: false}
      true -> flags
    end
  end

  # Returns the item with the options it's read with, or no step for one that's compiled to nothing,
  # along with the options in effect after it.
  defp build_step({:option_setting, _reset?, _set, _unset} = node, options) do
    {[], apply_all_options(options, node)}
  end

  defp build_step({:start_option, _name, _value}, options), do: {[], options}

  defp build_step(node, options) do
    case compiled_item(node, options) do
      nil -> {[], options}
      item -> {[{item, options}], options}
    end
  end

  defp collect({:backreference, number, name}, state) do
    %{state | references: [{number, name} | state.references]}
  end

  defp collect({:class, _negated?, _items} = class, state) do
    %{state | newline?: state.newline? or explicit_newline?(class)}
  end

  defp collect({:class_operation, _operator, operands}, state) do
    %{state | newline?: state.newline? or Enum.any?(operands, &explicit_newline_operand?/1)}
  end

  defp collect({:group, number, name, content}, state) when name != nil do
    group_numbers = Map.update(state.group_numbers, name, [number], &[number | &1])

    collect(content, %{state | group_numbers: group_numbers})
  end

  defp collect({:literal, code_point}, state) when is_newline_code_point(code_point) do
    %{state | newline?: true}
  end

  defp collect({:start_option, name, _value}, state) do
    %{state | names: MapSet.put(state.names, name)}
  end

  defp collect({:verb, verb, _name}, state) do
    %{state | names: MapSet.put(state.names, verb), verb?: true}
  end

  defp collect(node, state) when is_tuple(node) do
    node
    |> Tuple.to_list()
    |> collect(state)
  end

  defp collect(nodes, state) when is_list(nodes) do
    Enum.reduce(nodes, state, &collect/2)
  end

  defp collect(_value, state), do: state

  defp compiled_character_repeat({:quantifier, _min, 0, _mode, _item}, _options), do: nil

  defp compiled_character_repeat({:quantifier, min, max, _mode, item} = node, options) do
    if atomic_character_repeat?(node, options),
      do: {:atomic_group, {:quantifier, min, max, "greedy", item}},
      else: node
  end

  # PCRE2 has opcodes of their own for *+ and ++
  defp compiled_group_repeat({:quantifier, min, max, "possessive", item})
       when max != nil or min > 1 do
    {:atomic_group, {:quantifier, min, max, "greedy", item}}
  end

  defp compiled_group_repeat(node), do: node

  # Returns true for a condition, also a repeated one, unless it's in an atomic group.
  defp conditional?({:conditional, _condition, _yes, _no}), do: true

  defp conditional?({:quantifier, _min, max, _mode, {:conditional, _condition, _yes, _no}} = node) do
    max != 0 and not atomic_repeat?(node)
  end

  defp conditional?(_node), do: false

  # Returns nil over the limit of groups, and false otherwise, along with the state.
  defp count_group(%{visited_groups: @max_visited_groups} = state), do: {nil, state}

  defp count_group(state), do: {false, %{state | visited_groups: state.visited_groups + 1}}

  # Returns the name of the start option for the pattern, or nil for none.
  defp crlf_start_option(ast, opts, settings) do
    state = scan_pattern(ast)

    cond do
      skips_start_inside_crlf?(ast, opts, settings, state) -> "skipsStartInsideCrlf"
      not state.newline? and "skip" in state.names -> "skipsLfAfterSkip"
      true -> nil
    end
  end

  # A step of drop_lookaheads_before_character/1. The accumulator is the kept steps, the next item that
  # counts and whether it takes a character, which is worked out only when there's a lookaround before
  # it.
  defp drop_lookahead_before_character({node, _options} = step, {kept, next, before?}) do
    lookaround? = lookaround?(node)

    cond do
      lookaround? and before? == nil ->
        drop_lookahead_before_character(step, {kept, next, takes_known_character?(next)})

      lookaround? and before? ->
        {kept, next, before?}

      lookaround? or word_boundary?(node) ->
        {[step | kept], next, before?}

      true ->
        {[step | kept], step, nil}
    end
  end

  # Drops the lookaheads before an item that PCRE2 knows takes a character. It doesn't look into those,
  # so (?=\s)a|[\t-\f]b can start with LF but not with CR. It doesn't know that of a class or of a repeat
  # like \s+, so (?=\s)[ab]|[\t-\f]b can start with CR too. Copied on purpose to match the server.
  defp drop_lookaheads_before_character(steps) do
    {kept_steps, _next_step, _before_character?} =
      List.foldr(steps, {[], nil, nil}, &drop_lookahead_before_character/2)

    kept_steps
  end

  # Returns true for (?!), also with option settings inside. PCRE2 leaves out a setting that changes no
  # option, so (?!(?-i)) is empty where i is off, but (?!(?i)) isn't. Copied on purpose to match the
  # server.
  defp empty_negative_lookahead?(
         {:lookaround, "ahead", true, _atomic?, content, _lengths},
         options
       ) do
    content
    |> list_items()
    |> Enum.all?(fn
      {:option_setting, _reset?, _set, _unset} = setting ->
        apply_all_options(options, setting).letters == options.letters

      _item ->
        false
    end)
  end

  defp empty_negative_lookahead?(_node, _options), do: false

  # Returns true for a class with a CR or LF that PCRE2 takes for an explicit one. In a range only
  # the ends count, and a negated class of one character, like [^\n], doesn't count.
  defp explicit_newline?({:class, true, [{:literal, _code_point}]}), do: false

  defp explicit_newline?({:class, true, [{:range, code_point, code_point}]}), do: false

  defp explicit_newline?({:class, _negated?, items}), do: lists_newline?(items)

  # Returns true for an operand of an extended class with a CR or LF that PCRE2 takes for an explicit
  # one. A negated class of one character counts here.
  defp explicit_newline_operand?({:class, _negated?, items}), do: lists_newline?(items)

  defp explicit_newline_operand?({:class_operation, _operator, operands}) do
    Enum.any?(operands, &explicit_newline_operand?/1)
  end

  # Past ASCII, characters in Unicode mode have case forms with other first bytes
  defp first_byte(char, caseless?, true) when char > 127 do
    if caseless? do
      :none
    else
      <<byte, _rest::binary>> = <<char::utf8>>
      {byte, false}
    end
  end

  defp first_byte(char, caseless?, _unicode?), do: {char, caseless?}

  # PCRE2 takes a character with more than two case forms, like a caseless k, for a property, and
  # gives up at an optional one
  defp gives_up?(%{chars: chars, negated?: negated?}, optional?) do
    negated? or (optional? and length(chars) > 2)
  end

  # PCRE2 also gives up at a negated class of characters above U+00FF
  defp gives_up?(%{lists_only_high?: true, negated?: true}, _optional?), do: true

  defp gives_up?(%{low: %MapSet{}}, _optional?), do: false

  defp gives_up?(%{type: type}, _optional?) do
    type not in @known_types and type not in @newline_types
  end

  defp gives_up?(_item, _optional?), do: true

  # PCRE2 keeps the groups inside and the referenced groups as bits of a 32-bit number, and those
  # above 31 all share bit 0. So a backreference to one of them counts as one to each: in a pattern
  # with 40 groups, \32 keeps .* from counting in (.*) as group 40 too. Copied on purpose to match
  # the server.
  defp group_bit(number) when number > 31, do: 0

  defp group_bit(number), do: number

  defp list_content_branches({:alternation, branches}), do: branches

  defp list_content_branches(content), do: [content]

  defp list_dot_star_rules(state) do
    counts? = not Enum.any?(["NO_DOTSTAR_ANCHOR", "prune", "skip"], &(&1 in state.names))

    {counts?, referenced_bits(state)}
  end

  defp list_option_letters(part) do
    ~r/a[DPSTW]?|xx|./
    |> Regex.scan(part)
    |> Enum.flat_map(fn
      ["a"] -> ~w(aD aP aS aT aW)
      ["aP"] -> ~w(aP aT)
      ["xx"] -> ~w(x xx)
      [letter] -> [letter]
    end)
  end

  defp lists_newline?(items) do
    Enum.any?(items, fn
      {:literal, code_point} -> is_newline_code_point(code_point)
      {:range, from, to} -> is_newline_code_point(from) or is_newline_code_point(to)
      _item -> false
    end)
  end

  # Returns true for a lookbehind, except for one of no characters, which PCRE2 takes for a lookahead.
  defp looks_back?({:lookaround, direction, _negated?, _atomic?, _content, lengths}) do
    direction == "behind" and not (is_list(lengths) and Enum.all?(lengths, &(&1 == 0)))
  end

  # Returns the flags in effect after a branch. An option setting in it also applies to the branches
  # after it.
  defp next_branch_flags(branch, flags) do
    branch
    |> list_items()
    |> Enum.reduce(flags, fn
      {:option_setting, reset?, set, unset}, flags ->
        apply_option_setting(flags, reset?, set, unset)

      _item, flags ->
        flags
    end)
  end

  defp referenced_bits(state) do
    state.references
    |> Enum.flat_map(fn
      {nil, name} -> state.group_numbers[name]
      {number, _name} -> [number]
    end)
    |> MapSet.new(&group_bit/1)
  end

  defp scan_pattern(ast) do
    collect(ast, %{
      group_numbers: %{},
      names: MapSet.new(),
      newline?: false,
      references: [],
      verb?: false
    })
  end

  defp skips_start_inside_crlf?(ast, opts, settings, state) do
    cond do
      :no_start_optimize in opts or "NO_START_OPT" in state.names ->
        not state.newline?

      # PCRE2 checks for that before it looks for a ^ or .* at the start, so (?=^)\n doesn't count as
      # starting with ^
      state.newline? and
          match?({?\n, _caseless?}, first_code_unit(ast, start_options(opts, settings))) ->
        false

      not state.newline? and
          known_starts(ast, start_options(opts, settings)) != %{cr?: false, lf?: true} ->
        true

      true ->
        starts_lines?(ast, opts)
    end
  end

  # Returns true when every branch starts with ^ or .*, looking into groups, lookaheads and assertion
  # conditions. As in PCRE2, .* counts only without dotall, and not in an atomic group, an assertion
  # or a group that a backreference points to. A port of is_startline() in pcre2_compile.c.
  defp starts_at_line_start?({:alternation, branches}, flags, bits) do
    {results, _flags} =
      Enum.map_reduce(branches, flags, fn branch, flags ->
        {starts_at_line_start?(branch, flags, bits), next_branch_flags(branch, flags)}
      end)

    Enum.all?(results)
  end

  defp starts_at_line_start?({:anchor, kind}, _flags, _bits), do: kind == "lineStart"

  defp starts_at_line_start?({:atomic_group, content}, flags, bits) do
    starts_at_line_start?(content, without_dot_star(flags), bits)
  end

  defp starts_at_line_start?({:concatenation, items}, flags, bits) do
    {passed_over, rest} = Enum.split_while(items, &passed_over?/1)
    flags = next_branch_flags({:concatenation, passed_over}, flags)

    case rest do
      [item | _rest] -> starts_at_line_start?(item, flags, bits)
      [] -> false
    end
  end

  # PCRE2 doesn't look whether the lookahead is negative, or into a condition that the yes branch
  # starts with, and takes a lookbehind of no characters for a lookahead. Copied on purpose to match
  # the server.
  defp starts_at_line_start?(
         {:conditional,
          {:assertion_condition,
           {:lookaround, _direction, _negated?, _atomic?, content, _lengths} = assertion}, yes,
          _no},
         flags,
         bits
       ) do
    first =
      yes
      |> list_items()
      |> Enum.find(&(not passed_over?(&1)))

    not looks_back?(assertion) and first != nil and not conditional?(first) and
      starts_at_line_start?(content, without_dot_star(flags), bits) and
      starts_at_line_start?(yes, flags, bits)
  end

  defp starts_at_line_start?({:group, number, _name, content}, flags, bits) do
    flags = if referenced?(number, bits), do: without_dot_star(flags), else: flags

    starts_at_line_start?(content, flags, bits)
  end

  defp starts_at_line_start?(
         {:lookaround, "ahead", false, _atomic?, content, _lengths},
         flags,
         bits
       ) do
    starts_at_line_start?(content, without_dot_star(flags), bits)
  end

  defp starts_at_line_start?({:option_group, reset?, set, unset, content}, flags, bits) do
    starts_at_line_start?(content, apply_option_setting(flags, reset?, set, unset), bits)
  end

  # PCRE2 passes only over the first branch of a group repeated 0 times, and judges by the second:
  # (?:x|y){0}^\n doesn't count as starting with ^, but (?:x|^y){0}\n does. Copied on purpose to match
  # the server.
  defp starts_at_line_start?({:quantifier, _min, 0, _mode, item}, flags, bits) do
    group_flags =
      case item do
        {:option_group, reset?, set, unset, _content} ->
          apply_option_setting(flags, reset?, set, unset)

        _item ->
          flags
      end

    case list_branches(item) do
      [first, second | _rest] ->
        starts_at_line_start?(second, next_branch_flags(first, group_flags), bits)

      _one_branch ->
        false
    end
  end

  defp starts_at_line_start?({:quantifier, 0, nil, _mode, {:not_newline}}, flags, _bits) do
    flags.dot_star_counts?
  end

  defp starts_at_line_start?({:quantifier, 0, nil, _mode, {:dot}}, flags, _bits) do
    flags.dot_star_counts? and not flags.dotall?
  end

  # PCRE2 makes (?>x)++ an ordinary possessive group
  defp starts_at_line_start?(
         {:quantifier, 1, nil, "possessive", {:atomic_group, content}},
         flags,
         bits
       ) do
    starts_at_line_start?(content, flags, bits)
  end

  # PCRE2 marks a repeated condition that can match nothing, and doesn't look into it then
  defp starts_at_line_start?(
         {:quantifier, 1, nil, _mode, {:conditional, _condition, _yes, _no} = item},
         flags,
         bits
       ) do
    AutoPossessifier.must_consume?(item) and starts_at_line_start?(item, flags, bits)
  end

  defp starts_at_line_start?({:quantifier, min, _max, _mode, item} = node, flags, bits)
       when min > 0 do
    flags = if atomic_repeat?(node), do: without_dot_star(flags), else: flags

    starts_at_line_start?(item, flags, bits)
  end

  defp starts_at_line_start?({type, content}, flags, bits)
       when type in [:branch_reset_group, :non_capturing_group] do
    starts_at_line_start?(content, flags, bits)
  end

  defp starts_at_line_start?(_node, _flags, _bits), do: false

  # Returns true for a step whose item PCRE2 knows takes a character.
  defp takes_known_character?(nil), do: false

  defp takes_known_character?({{:quantifier, min, max, _mode, item}, options}) do
    takes_known_character?(item, min, max, options)
  end

  defp takes_known_character?({node, options}), do: takes_known_character?(node, 1, 1, options)

  defp takes_known_character?(_item, 0, _max, _options), do: false

  defp takes_known_character?(item, min, max, options) do
    if group?(item) do
      false
    else
      # PCRE2 compiles the first of one or a limited number of repetitions as the item itself
      itself? = min == 1 and max != nil

      case AutoPossessifier.describe_item(item, options) do
        %{chars: chars, negated?: negated?} -> not negated? and (length(chars) < 3 or itself?)
        %{type: type} -> itself? and type in @known_types
        _other -> false
      end
    end
  end

  # The visits return true when every match takes a character by the end of the node, false when what
  # follows matters too, and nil when PCRE2 gives up. With it they return the state: whether a match can
  # start with CR and with LF so far, and the number of visited groups.
  defp visit(node, options, state) do
    case count_group(state) do
      {nil, state} ->
        {nil, state}

      {false, state} ->
        node
        |> list_content_branches()
        |> visit_branches(options, state)
    end
  end

  defp visit_branches(branches, options, state) do
    {result, state, _options} =
      Enum.reduce_while(branches, {true, state, options}, fn branch, {result, state, options} ->
        # An option setting in a branch also applies to the branches after it
        {steps, options} =
          branch
          |> list_items()
          |> Enum.flat_map_reduce(options, &build_step/2)

        visited =
          steps
          |> drop_lookaheads_before_character()
          |> visit_steps(state)

        case visited do
          {nil, state} -> {:halt, {nil, state, options}}
          {branch_result, state} -> {:cont, {result and branch_result, state, options}}
        end
      end)

    {result, state}
  end

  defp visit_character(node, options, optional?, state) do
    item = AutoPossessifier.describe_item(node, options)

    if gives_up?(item, optional?),
      do: {nil, state},
      else: {not optional?, add_newlines(item, state)}
  end

  # Visits copies of a repeated group until the answer is known, or until one visits no group, since
  # the other copies change nothing either then.
  defp visit_copies(_item, 0, _options, state), do: {false, state}

  defp visit_copies(item, count, options, state) do
    case visit_item(item, options, state) do
      {false, ^state} -> {false, state}
      {false, state} -> visit_copies(item, count - 1, options, state)
      result -> result
    end
  end

  # PCRE2 writes a repeated group out: (?:x){2,4} as (?:x)(?:x)(?:(?:x)(?:x)?)?. The copies are only
  # visited here, one after another until the answer is known, since writing them out takes seconds for
  # a few hundred big repeats.
  defp visit_group_repeat({:quantifier, min, max, _mode, item} = node, options, state) do
    case visit_copies(item, min, options, state) do
      {false, state} when max == min or (max == nil and min > 0) ->
        {false, state}

      {false, state} ->
        visit_optional_copies(node, if(max, do: max - min, else: 1), options, state)

      result ->
        result
    end
  end

  # A pattern's branches are an item of their own after a start option
  defp visit_item({:alternation, branches}, options, state) do
    visit_branches(branches, options, state)
  end

  defp visit_item({:anchor, "lineStart"}, options, state) do
    {if(not options.flags.multiline, do: false), state}
  end

  defp visit_item({:anchor, _kind} = node, _options, state) do
    {if(word_boundary?(node), do: false), state}
  end

  defp visit_item({:conditional, _condition, _yes, _no}, _options, state), do: {nil, state}

  defp visit_item({:lookaround, "ahead", false, _atomic?, content, _lengths}, options, state) do
    visit(content, options, state)
  end

  defp visit_item(
         {:lookaround, _direction, _negated?, _atomic?, _content, _lengths},
         _options,
         state
       ) do
    {false, state}
  end

  defp visit_item({:option_group, reset?, set, unset, content}, options, state) do
    setting = {:option_setting, reset?, set, unset}

    visit(content, apply_all_options(options, setting), state)
  end

  defp visit_item({:quantifier, _min, 0, _mode, _item}, _options, state), do: {false, state}

  defp visit_item({:quantifier, min, _max, _mode, item} = node, options, state) do
    if group?(item),
      do: visit_group_repeat(node, options, state),
      else: visit_character(item, options, min == 0, state)
  end

  defp visit_item(node, options, state) do
    case list_branches(node) do
      [] -> visit_character(node, options, false, state)
      _branches -> visit(elem(node, tuple_size(node) - 1), options, state)
    end
  end

  # Each optional copy but the last is in a group with the next ones
  defp visit_optional_copies(node, 1, options, state) do
    case visit_optional_group(node, options, state) do
      {nil, state} -> {nil, state}
      {_result, state} -> {false, state}
    end
  end

  defp visit_optional_copies({:quantifier, _min, _max, _mode, item} = node, count, options, state) do
    with {false, state} <- count_group(state),
         {false, state} <- visit_item(item, options, state) do
      visit_optional_copies(node, count - 1, options, state)
    else
      {true, state} -> {false, state}
      {nil, state} -> {nil, state}
    end
  end

  # PCRE2 looks into the group itself, so into a negative lookahead and a condition too. It gives
  # up at a lookbehind, and puts a condition repeated with *+ in another group.
  defp visit_optional_group({:quantifier, _min, max, mode, item}, options, state) do
    case item do
      {:conditional, {:assertion_condition, assertion}, yes, no}
      when max != nil or mode != "possessive" ->
        yes_branch = {:concatenation, [assertion | list_items(yes)]}

        visit({:alternation, [yes_branch | List.wrap(no)]}, options, state)

      {:lookaround, _direction, _negated?, _atomic?, content, _lengths} ->
        if looks_back?(item), do: {nil, state}, else: visit(content, options, state)

      {:subroutine, _number, _name} ->
        {nil, state}

      _group ->
        visit_item(item, options, state)
    end
  end

  defp visit_steps([], state), do: {false, state}

  defp visit_steps([{node, options} | next_steps], state) do
    case visit_item(node, options, state) do
      {false, state} -> visit_steps(next_steps, state)
      result -> result
    end
  end

  defp without_dot_star(flags), do: %{flags | dot_star_counts?: false}
end
