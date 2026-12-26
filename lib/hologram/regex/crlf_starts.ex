defmodule Hologram.Regex.CrlfStarts do
  @moduledoc """
  Works out whether a match of a parsed pattern can't start between the CR and LF of a CRLF pair,
  except at the position where the run starts.

  When the newline can be CR LF, PCRE2 moves such a start past the LF, unless the pattern has an
  explicit CR or LF. A pattern whose every branch starts with `^` or `.*` is tried only after a
  newline and never inside a pair, so with multiline `^\\n` finds nothing in `"a\\r\\nb"`, also when
  the newline is any and `^` itself matches between CR and LF. That's one of PCRE2's start
  optimizations, copied on purpose to match the server.

  Not copied: the server does start at an LF when a match can start with LF but not with CR, like
  `[\\t-\\f]b` in `"a\\r\\nb"`.

  WARNING: must give the same tree as the client's `putCrlfStarts()` in `regex_crlf_starts.mjs`.
  """

  alias Hologram.Regex.AutoPossessifier

  # Newline conventions with a two-char CR LF sequence.
  @newline_pair_conventions [:any, :anycrlf, :crlf]

  defguardp is_newline_code_point(code_point) when code_point in [?\n, ?\r]

  @doc """
  Returns the given tree, with a start option in front when a match can't start inside a CRLF pair.

  No verb has the option's name, which is the setting that the client's engine reads it into. Reads
  the `:dotall` and `:no_start_optimize` options and ignores the others. The newline is the one in
  effect, after the pattern's start options.
  """
  @spec put(tuple, list, atom) :: tuple
  def put(ast, opts, newline) do
    if newline in @newline_pair_conventions and skips_start_inside_crlf?(ast, opts) do
      {:concatenation, [{:start_option, "skipsStartInsideCrlf", nil} | list_items(ast)]}
    else
      ast
    end
  end

  # Returns true for a possessive repeat that PCRE2 puts in an atomic group. It has an opcode of its
  # own for ++.
  defp atomic_repeat?({:quantifier, 1, nil, "possessive", _item}), do: false

  defp atomic_repeat?({:quantifier, _min, _max, mode, _item}), do: mode == "possessive"

  # Only the dotall flag matters here.
  defp apply_option_setting(flags, reset?, set, unset) do
    cond do
      String.contains?(unset, "s") -> %{flags | dotall?: false}
      String.contains?(set, "s") -> %{flags | dotall?: true}
      reset? -> %{flags | dotall?: false}
      true -> flags
    end
  end

  defp collect({:backreference, number, name}, state) do
    %{state | references: [{number, name} | state.references]}
  end

  defp collect({:class, _negated?, _items} = class, state) do
    %{state | newline?: state.newline? or explicit_newline?(class)}
  end

  defp collect({:group, number, name, content}, state) when name != nil do
    group_numbers = Map.update(state.group_numbers, name, [number], &[number | &1])

    collect(content, %{state | group_numbers: group_numbers})
  end

  defp collect({:literal, code_point}, state) when is_newline_code_point(code_point) do
    %{state | newline?: true}
  end

  defp collect({type, name, _value}, state) when type in [:start_option, :verb] do
    %{state | names: MapSet.put(state.names, name)}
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

  # Returns true for a condition, also a repeated one, unless it's in an atomic group.
  defp conditional?({:conditional, _condition, _yes, _no}), do: true

  defp conditional?({:quantifier, _min, max, _mode, {:conditional, _condition, _yes, _no}} = node) do
    max != 0 and not atomic_repeat?(node)
  end

  defp conditional?(_node), do: false

  # Returns true for a class with a CR or LF that PCRE2 takes for an explicit one. In a range only
  # the ends count, and a negated class of one character, like [^\n], doesn't count.
  defp explicit_newline?({:class, true, [{:literal, _code_point}]}), do: false

  defp explicit_newline?({:class, true, [{:range, code_point, code_point}]}), do: false

  defp explicit_newline?({:class, _negated?, items}) do
    Enum.any?(items, fn
      {:literal, code_point} -> is_newline_code_point(code_point)
      {:range, from, to} -> is_newline_code_point(from) or is_newline_code_point(to)
      _item -> false
    end)
  end

  # PCRE2 keeps the groups inside and the referenced groups as bits of a 32-bit number, and those
  # above 31 all share bit 0. So a backreference to one of them counts as one to each: in a pattern
  # with 40 groups, \32 keeps .* from counting in (.*) as group 40 too. Copied on purpose to match
  # the server.
  defp group_bit(number) when number > 31, do: 0

  defp group_bit(number), do: number

  # Returns the branches of a group, or an empty list for any other item. An atomic script run has one
  # branch, since PCRE2 puts its branches in an atomic group inside it.
  defp list_branches({:conditional, _condition, yes, no}), do: [yes | List.wrap(no)]

  defp list_branches({:group, _number, _name, content}), do: list_content_branches(content)

  defp list_branches({:lookaround, _direction, _negated?, _atomic?, content, _lengths}) do
    list_content_branches(content)
  end

  defp list_branches({:option_group, _reset?, _set, _unset, content}) do
    list_content_branches(content)
  end

  defp list_branches({:script_run, true, content}), do: [content]

  defp list_branches({:script_run, false, content}), do: list_content_branches(content)

  defp list_branches({type, content})
       when type in [:atomic_group, :branch_reset_group, :non_capturing_group] do
    list_content_branches(content)
  end

  defp list_branches(_item), do: []

  defp list_content_branches({:alternation, branches}), do: branches

  defp list_content_branches(content), do: [content]

  defp list_items({:concatenation, items}), do: items

  defp list_items(node), do: [node]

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

  # Returns true for an item that PCRE2 compiles to nothing, or passes over when it looks for the
  # first item of a branch.
  defp passed_over?({:conditional, _condition, _yes, _no} = node) do
    AutoPossessifier.never_entered?(node)
  end

  defp passed_over?({:option_setting, _reset?, _set, _unset}), do: true

  defp passed_over?({:quantifier, _min, max, _mode, item}) do
    AutoPossessifier.never_entered?(item) or
      (max == 0 and not match?([_first, _second | _rest], list_branches(item)))
  end

  defp passed_over?({:start_option, _name, _value}), do: true

  # One with a name starts with an item that holds the name, except for these
  defp passed_over?({:verb, verb, name}), do: name != nil and verb not in ["accept", "fail"]

  defp passed_over?(_node), do: false

  defp referenced_bits(state) do
    state.references
    |> Enum.flat_map(fn
      {nil, name} -> state.group_numbers[name]
      {number, _name} -> [number]
    end)
    |> MapSet.new(&group_bit/1)
  end

  defp skips_start_inside_crlf?(ast, opts) do
    state =
      collect(ast, %{group_numbers: %{}, names: MapSet.new(), newline?: false, references: []})

    cond do
      not state.newline? ->
        true

      :no_start_optimize in opts or "NO_START_OPT" in state.names ->
        false

      starts_with_lf(ast) ->
        false

      true ->
        flags = %{
          dot_star_counts?:
            not Enum.any?(["NO_DOTSTAR_ANCHOR", "prune", "skip"], &(&1 in state.names)),
          dotall?: :dotall in opts
        }

        starts_at_line_start?(ast, flags, referenced_bits(state))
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
          {:assertion_condition, {:lookaround, direction, _negated?, _atomic?, content, lengths}},
          yes, _no},
         flags,
         bits
       ) do
    first =
      yes
      |> list_items()
      |> Enum.find(&(not passed_over?(&1)))

    zero_length? = is_list(lengths) and Enum.all?(lengths, &(&1 == 0))

    (direction == "ahead" or zero_length?) and first != nil and not conditional?(first) and
      starts_at_line_start?(content, without_dot_star(flags), bits) and
      starts_at_line_start?(yes, flags, bits)
  end

  defp starts_at_line_start?({:group, number, _name, content}, flags, bits) do
    flags = if group_bit(number) in bits, do: without_dot_star(flags), else: flags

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

  # Returns true when PCRE2 knows that every match starts with LF. It checks for that before it looks
  # for a ^ or .* at the start, so (?=^)\n doesn't count as starting with ^. Returns nil for a node
  # that leaves the first character to what comes after it.
  defp starts_with_lf({:alternation, branches}) do
    [first | rest] = Enum.map(branches, &starts_with_lf/1)

    if Enum.all?(rest, &(&1 == first)), do: first, else: false
  end

  defp starts_with_lf({:anchor, kind}), do: if(kind == "lineStart", do: false)

  defp starts_with_lf({:class, false, [{:literal, code_point}]}), do: code_point == ?\n

  defp starts_with_lf({:class, false, [{:range, ?\n, ?\n}]}), do: true

  defp starts_with_lf({:concatenation, items}) do
    items
    |> Enum.map(&starts_with_lf/1)
    |> Enum.find(&(&1 != nil))
  end

  defp starts_with_lf({:conditional, {:define_condition}, _yes, _no}), do: nil

  defp starts_with_lf({:conditional, _condition, _yes, nil}), do: false

  defp starts_with_lf({:conditional, _condition, yes, no}) do
    starts_with_lf({:alternation, [yes, no]})
  end

  defp starts_with_lf({:literal, code_point}), do: code_point == ?\n

  defp starts_with_lf({:quantifier, min, _max, _mode, item}) do
    result = starts_with_lf(item)

    if min == 0 and result, do: false, else: result
  end

  defp starts_with_lf({:verb, verb, _name}), do: if(verb == "accept", do: false)

  defp starts_with_lf(node)
       when elem(node, 0) in [:lookaround, :match_start_reset, :option_setting, :start_option],
       do: nil

  defp starts_with_lf(node) do
    case list_branches(node) do
      [] -> false
      _branches -> starts_with_lf(elem(node, tuple_size(node) - 1))
    end
  end

  defp without_dot_star(flags), do: %{flags | dot_star_counts?: false}
end
