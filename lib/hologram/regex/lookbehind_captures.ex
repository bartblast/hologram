defmodule Hologram.Regex.LookbehindCaptures do
  @moduledoc """
  Works out whether a group in a lookbehind of a parsed pattern can capture other text in the
  browser's RegExp than in PCRE2.

  Both take the top-level branches in order. PCRE2 then matches a branch forward, from the farthest
  start its length allows to the nearest, so it picks the longest match. RegExp matches it backward
  and picks the first match it finds. For example, `(?<=(a|ba))c` on "bac" captures "ba" in PCRE2
  and "a" in RegExp. The captures of a negated lookbehind can be seen only when it's the
  condition of a conditional group, which always runs on the interpreter.

  WARNING: must give the same tree as the client's `putLookbehindCaptures()` in
  `regex_lookbehind_captures.mjs`. Functions are named after its functions so the two read side by
  side.
  """

  @doc """
  Returns the given tree, with a start option in front when a group in a lookbehind can capture other
  text, so that the client's engine runs the pattern on the interpreter.

  No verb has the option's name. Reads the `:multiline` and `:ungreedy` options and ignores the
  others.
  """
  @spec put(tuple, list) :: tuple
  def put(ast, opts) do
    # An inline option counts for the whole pattern. The ungreedy option swaps the meaning of greedy
    # and lazy
    context = %{
      greedy?: :ungreedy not in opts and not sets_option?(ast, "U"),
      multiline?: :multiline in opts or sets_option?(ast, "m")
    }

    if has_node?(ast, &unsafe_lookbehind?(&1, context)) do
      {:concatenation, [{:start_option, "unsafeLookbehindCapture", nil} | list_items(ast)]}
    else
      ast
    end
  end

  defp add_max(max_1, max_2) when :infinity in [max_1, max_2], do: :infinity

  defp add_max(max_1, max_2), do: max_1 + max_2

  defp atomic?({:atomic_group, _content}), do: true

  defp atomic?({:quantifier, _min, _max, "possessive", _item}), do: true

  defp atomic?(_node), do: false

  # Returns true when RegExp can try two branches of an alternation in the other order. V8 sorts
  # literal branches by their first character when there are more than two branches, as if only one of
  # them could match. That's wrong in a lookbehind, where (?<=(x|ba|a))c on "bac" captures "a" instead
  # of "ba".
  defp can_swap_branches?(branches, branch_1, branch_2) do
    length(branches) > 2 and
      Enum.all?(
        list_items(branch_1) ++ list_items(branch_2),
        &match?({:literal, _code_point}, &1)
      )
  end

  # Returns true when the groups in a top-level branch of a lookbehind capture the same text in RegExp
  # as in PCRE2.
  defp captures_same_text?(branch, context) do
    measures =
      branch
      |> list_items()
      |> Enum.map(&measure(&1, context))

    case Enum.drop_while(measures, &(not &1.captures?)) do
      [] ->
        true

      tail_measures ->
        # With a fixed length from the first group on, what comes before it can't move the groups
        tail = join_measures(tail_measures)

        # RegExp reads the translation of an atomic group or a possessive quantifier in the wrong
        # direction here. In a lookahead it reads them right, but those are rare enough to not tell
        # apart
        # TODO: remove when they work in a native lookbehind
        not has_node?(branch, &atomic?/1) and
          ((tail.min == tail.max and tail.ordered?) or join_measures(measures).ordered?)
    end
  end

  defp downcase_ascii(code_point) when code_point in ?A..?Z, do: code_point + 32

  defp downcase_ascii(code_point), do: code_point

  # Returns true when two branches can't both match text that ends at the same position, going by the
  # literals at their ends. Only ASCII characters are told apart, since others can match each other
  # caselessly.
  defp exclusive_branches?(branch_1, branch_2) do
    [branch_1, branch_2]
    |> Enum.map(&reversed_items/1)
    |> Enum.zip()
    |> Enum.take_while(&match?({{:literal, _code_point_1}, {:literal, _code_point_2}}, &1))
    |> Enum.any?(fn {{:literal, code_point_1}, {:literal, code_point_2}} ->
      code_point_1 < 128 and code_point_2 < 128 and
        downcase_ascii(code_point_1) != downcase_ascii(code_point_2)
    end)
  end

  defp fixed_measure(length) do
    %{captures?: false, max: length, min: length, ordered?: true}
  end

  # Returns true when a node of the tree passes the test.
  defp has_node?(node, test) when is_tuple(node) do
    test.(node) or
      node
      |> Tuple.to_list()
      |> has_node?(test)
  end

  defp has_node?(nodes, test) when is_list(nodes), do: Enum.any?(nodes, &has_node?(&1, test))

  defp has_node?(_value, _test), do: false

  # Measures nodes matched one after another, see measure/2. Two of varying length can share the text
  # between them in more than one way.
  defp join_measures(measures) do
    %{
      captures?: Enum.any?(measures, & &1.captures?),
      max: Enum.reduce(measures, 0, &add_max(&1.max, &2)),
      min: Enum.sum_by(measures, & &1.min),
      ordered?:
        Enum.all?(measures, & &1.ordered?) and Enum.count(measures, &(&1.min != &1.max)) < 2
    }
  end

  defp list_branches({:alternation, branches}), do: branches

  defp list_branches(node), do: [node]

  defp list_items({:concatenation, items}), do: items

  defp list_items(node), do: [node]

  # Measures a node in a lookbehind:
  # - captures?: whether it has a group whose capture is kept
  # - min, max: how many characters it can match. The max can be :infinity, which is greater than any
  #   number in the order of terms too
  # - ordered?: whether RegExp, matching backward, tries its longer matches before its shorter ones,
  #   and picks the same captures as PCRE2 among the matches of the same length. False also when that
  #   can't be told.
  #
  # A node that always runs on the interpreter gets the measure of one character, which doesn't
  # matter.
  defp measure({:alternation, branches}, context), do: measure_alternation(branches, context)

  defp measure({:anchor, _kind}, _context), do: fixed_measure(0)

  # Its length is the same for all the ways to match the lookbehind, but not known here
  defp measure({:backreference, _number, _name}, _context) do
    %{captures?: false, max: :infinity, min: 0, ordered?: true}
  end

  defp measure({:concatenation, items}, context) do
    items
    |> Enum.map(&measure(&1, context))
    |> join_measures()
  end

  defp measure({:group, _number, _name, content}, context) do
    %{measure(content, context) | captures?: true}
  end

  # Matched the same way in both, from the position it's at. A lookbehind in a lookbehind is checked
  # on its own
  defp measure({:lookaround, _direction, negated?, _atomic?, content, _lengths}, context) do
    %{fixed_measure(0) | captures?: not negated? and measure(content, context).captures?}
  end

  defp measure({:newline_sequence}, _context) do
    %{captures?: false, max: 2, min: 1, ordered?: true}
  end

  defp measure({:option_group, _reset?, _set, _unset, content}, context) do
    measure(content, context)
  end

  defp measure({:option_setting, _reset?, _set, _unset}, _context), do: fixed_measure(0)

  defp measure({:quantifier, _min, _max, _mode, _item} = quantifier, context) do
    measure_quantifier(quantifier, context)
  end

  defp measure({type, content}, context) when type in [:atomic_group, :non_capturing_group] do
    measure(content, context)
  end

  defp measure(_node, _context), do: fixed_measure(1)

  defp measure_alternation(branches, context) do
    measures = Enum.map(branches, &measure(&1, context))
    captures? = Enum.any?(measures, & &1.captures?)

    max =
      measures
      |> Enum.map(& &1.max)
      |> Enum.max()

    min =
      measures
      |> Enum.map(& &1.min)
      |> Enum.min()

    %{
      captures?: captures?,
      max: max,
      min: min,
      ordered?: (not captures? and min == max) or ordered_branches?(branches, measures, context)
    }
  end

  defp measure_quantifier({:quantifier, min, max, mode, item}, context) do
    item = measure(item, context)
    longest_first? = min == max or (context.greedy? and mode == "greedy")
    total_max = multiply_max(item.max, max)
    total_min = item.min * min

    %{
      captures?: item.captures?,
      max: total_max,
      min: total_min,
      ordered?:
        (not item.captures? and total_min == total_max) or
          (longest_first? and ordered_rounds?(item, min, max))
    }
  end

  defp multiply_max(:infinity, _count), do: :infinity

  # The length of an unlimited repeat doesn't matter. It can only be of or in a lookahead, or after a
  # verb, which always runs on the interpreter
  defp multiply_max(_max, nil), do: 0

  defp multiply_max(max, count), do: max * count

  # Returns true when each branch is ordered, and each earlier branch is tried before it in both, or
  # can't match where it does.
  defp ordered_branches?(branches, measures, context) do
    entries = Enum.zip(branches, measures)

    entries
    |> Enum.with_index()
    |> Enum.all?(fn {{_branch, measure} = later, index} ->
      measure.ordered? and
        entries
        |> Enum.take(index)
        |> Enum.all?(&ordered_pair?(&1, later, branches, context))
    end)
  end

  defp ordered_pair?({earlier, earlier_measure}, {later, later_measure}, branches, context) do
    exclusive_branches?(earlier, later) or
      (later_measure.min > 0 and earlier_measure.max == 0 and
         starts_at_subject_start?(earlier, context)) or
      (earlier_measure.min >= later_measure.max and
         not can_swap_branches?(branches, earlier, later))
  end

  # Returns true when the rounds of a repeat are ordered, given the measure of its item. PCRE2 keeps
  # the captures of the rightmost round and RegExp those of the leftmost one. RegExp also drops an
  # optional round that matches nothing.
  defp ordered_rounds?(item, min, 1) do
    item.ordered? and (min == 1 or not item.captures? or item.min > 0)
  end

  defp ordered_rounds?(item, _min, _max), do: not item.captures? and item.min == item.max

  defp reversed_items(node) do
    node
    |> list_items()
    |> Enum.reverse()
  end

  # Returns true when an inline option setting turns the option with the given letter on.
  defp sets_option?(ast, letter) do
    has_node?(ast, fn
      {:option_group, _reset?, set, _unset, _content} -> String.contains?(set, letter)
      {:option_setting, _reset?, set, _unset} -> String.contains?(set, letter)
      _node -> false
    end)
  end

  # Returns true when a branch can only match from the start of the subject. There, a branch that
  # takes a character can't match in a lookbehind too.
  defp starts_at_subject_start?(branch, context) do
    case list_items(branch) do
      [{:anchor, "subjectStart"} | _rest] -> true
      [{:anchor, "lineStart"} | _rest] -> not context.multiline?
      _items -> false
    end
  end

  defp unsafe_lookbehind?({:lookaround, "behind", false, _atomic?, content, _lengths}, context) do
    content
    |> list_branches()
    |> Enum.any?(&(not captures_same_text?(&1, context)))
  end

  defp unsafe_lookbehind?(_node, _context), do: false
end
