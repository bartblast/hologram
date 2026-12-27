defmodule Hologram.Regex.LookbehindLengths do
  @moduledoc """
  Works out how many characters each lookbehind of a parsed pattern goes back.

  WARNING: must give the same lengths as the client's `#checkLookbehinds()` in `regex_parser.mjs`.
  Functions are named after its methods so the two read side by side. The checks that only reject
  a pattern are left out, but a repeat without a max, which has no length, throws `:unsupported`
  like the parser does.
  """

  @doc """
  Returns the given tree with the lengths of its lookbehinds, which come in with a unique id in the
  place of the lengths.

  The lengths are a list with a number for each top-level branch, or `[min, max]` when it varies.
  Like in PCRE2, the branches of a variable-length lookbehind all have the min of the shortest. A
  lookbehind that PCRE2 doesn't measure gets nil.
  """
  @spec put(tuple) :: tuple
  def put(ast) do
    state =
      collect_groups(ast, %{
        branch_reset?: false,
        group_ranges: %{},
        groups: %{},
        lengths: %{},
        named_group_numbers: %{}
      })

    put_lengths(ast, check_lookbehinds(ast, state).lengths)
  end

  # Returns the {min, max} number of characters a branch of a lookbehind, or of a group in one, can
  # match.
  defp calculate_branch_length_range(branch, state) do
    branch
    |> list_items()
    # Nothing after these verbs can be reached
    |> Enum.take_while(&(not match?({:verb, verb, _name} when verb in ["accept", "fail"], &1)))
    |> Enum.reduce({{0, 0}, state}, fn node, {{min, max}, state} ->
      {{node_min, node_max}, state} = calculate_node_length_range(node, state)
      {{min + node_min, max + node_max}, state}
    end)
  end

  defp calculate_branches_length_range(branches, state) do
    {ranges, state} = Enum.map_reduce(branches, state, &calculate_branch_length_range/2)
    {mins, maxes} = Enum.unzip(ranges)

    {{Enum.min(mins), Enum.max(maxes)}, state}
  end

  # Like in PCRE2, each group is measured only once, unless the pattern uses (?|, which can give
  # several groups the same number.
  defp calculate_capturing_group_length_range(number, _content, %{group_ranges: ranges} = state)
       when is_map_key(ranges, number) do
    {ranges[number], state}
  end

  defp calculate_capturing_group_length_range(number, content, state) do
    {range, state} =
      content
      |> list_branches()
      |> calculate_branches_length_range(state)

    if state.branch_reset? do
      {range, state}
    else
      {range, %{state | group_ranges: Map.put(state.group_ranges, number, range)}}
    end
  end

  # Returns the length range of a single item in a lookbehind, without its quantifier.
  defp calculate_item_length_range({type, number, name}, state)
       when type in [:backreference, :subroutine] do
    number = number || state.named_group_numbers[name]

    calculate_capturing_group_length_range(number, state.groups[number], state)
  end

  # A DEFINE group is never executed
  defp calculate_item_length_range({:conditional, {:define_condition}, _yes, _no}, state) do
    {{0, 0}, state}
  end

  defp calculate_item_length_range({:conditional, _condition, _yes, _no} = node, state) do
    node
    |> list_conditional_branches()
    |> calculate_branches_length_range(state)
  end

  defp calculate_item_length_range({:group, number, _name, content}, state) do
    calculate_capturing_group_length_range(number, content, state)
  end

  # A lookaround has no length, but the lookbehinds in it are checked when the scan gets to it
  defp calculate_item_length_range(node, state) when elem(node, 0) == :lookaround do
    {{0, 0}, check_lookbehinds(node, state)}
  end

  defp calculate_item_length_range({:newline_sequence}, state), do: {{1, 2}, state}

  defp calculate_item_length_range(node, state)
       when elem(node, 0) in [:anchor, :match_start_reset, :option_setting, :verb] do
    {{0, 0}, state}
  end

  defp calculate_item_length_range(node, state) do
    case plain_group_content(node) do
      {:ok, content} ->
        content
        |> list_branches()
        |> calculate_branches_length_range(state)

      :error ->
        {{1, 1}, state}
    end
  end

  # PCRE2 ignores a quantifier after a lookahead
  defp calculate_node_length_range({:quantifier, _min, _max, _mode, item}, state)
       when elem(item, 0) == :lookaround and elem(item, 1) == "ahead" do
    calculate_item_length_range(item, state)
  end

  # A server with an older PCRE2 can accept what the client rejects
  defp calculate_node_length_range({:quantifier, _min, nil, _mode, _item}, _state) do
    throw(:unsupported)
  end

  defp calculate_node_length_range({:quantifier, min, max, _mode, item}, state) do
    {{item_min, item_max}, state} = calculate_item_length_range(item, state)
    {{item_min * min, item_max * max}, state}
  end

  defp calculate_node_length_range(node, state), do: calculate_item_length_range(node, state)

  defp check_lookbehind(content, id, state) do
    {ranges, state} =
      content
      |> list_branches()
      |> Enum.map_reduce(state, &calculate_branch_length_range/2)

    variable? = Enum.any?(ranges, fn {min, max} -> min != max end)

    min_length =
      ranges
      |> Enum.map(&elem(&1, 0))
      |> Enum.min()

    lengths =
      Enum.map(ranges, fn {_min, max} ->
        if variable? and max > min_length, do: [min_length, max], else: max
      end)

    %{state | lengths: Map.put(state.lengths, id, lengths)}
  end

  defp check_lookbehinds({:alternation, branches}, state) do
    Enum.reduce(branches, state, &check_lookbehinds/2)
  end

  defp check_lookbehinds({:concatenation, items}, state) do
    Enum.reduce(items, state, &check_lookbehinds/2)
  end

  defp check_lookbehinds({:conditional, condition, yes, no}, state) do
    branches = [yes | List.wrap(no)]

    nodes =
      case condition do
        {:assertion_condition, assertion} -> [assertion | branches]
        _condition -> branches
      end

    Enum.reduce(nodes, state, &check_lookbehinds/2)
  end

  defp check_lookbehinds({:group, _number, _name, content}, state) do
    check_lookbehinds(content, state)
  end

  defp check_lookbehinds({:lookaround, "ahead", _negated?, _atomic?, content, _lengths}, state) do
    check_lookbehinds(content, state)
  end

  defp check_lookbehinds({:lookaround, "behind", _negated?, _atomic?, content, id}, state) do
    check_lookbehind(content, id, state)
  end

  defp check_lookbehinds({:quantifier, _min, _max, _mode, item}, state) do
    check_lookbehinds(item, state)
  end

  defp check_lookbehinds(node, state) do
    case plain_group_content(node) do
      {:ok, content} -> check_lookbehinds(content, state)
      :error -> state
    end
  end

  # References through a duplicated number or name go to the first group that received it.
  defp collect_groups({:group, number, name, content}, state) do
    groups = Map.put_new(state.groups, number, content)
    named_group_numbers = Map.put_new(state.named_group_numbers, name, number)

    collect_groups(content, %{state | groups: groups, named_group_numbers: named_group_numbers})
  end

  defp collect_groups({:branch_reset_group, content}, state) do
    collect_groups(content, %{state | branch_reset?: true})
  end

  defp collect_groups(node, state) when is_tuple(node) do
    node
    |> Tuple.to_list()
    |> collect_groups(state)
  end

  defp collect_groups(nodes, state) when is_list(nodes) do
    Enum.reduce(nodes, state, &collect_groups/2)
  end

  defp collect_groups(_value, state), do: state

  defp list_branches({:alternation, branches}), do: branches

  defp list_branches(content), do: [content]

  # Returns the branches of a conditional group. Like in PCRE2, an assertion condition is the first
  # item of the first branch.
  #
  # PCRE2 bug, copied on purpose to match the server: a missing second branch should count as an
  # empty one, but PCRE2 leaves it out. So the lookbehind in (z)?(?<=(?(1)ab))c always goes back 2
  # characters, and doesn't match on "qc", where there's only one. (z)?(?<=(?(1)ab|))c matches.
  defp list_conditional_branches({:conditional, condition, yes, no}) do
    first_branch =
      case condition do
        {:assertion_condition, assertion} -> {:concatenation, [assertion | list_items(yes)]}
        _condition -> yes
      end

    [first_branch | List.wrap(no)]
  end

  defp list_items({:concatenation, items}), do: items

  defp list_items(branch), do: [branch]

  # Returns the content of a group that has no number and no condition.
  defp plain_group_content({type, content})
       when type in [:atomic_group, :branch_reset_group, :non_capturing_group] do
    {:ok, content}
  end

  defp plain_group_content({:option_group, _reset?, _set, _unset, content}), do: {:ok, content}

  defp plain_group_content({:script_run, _atomic?, content}), do: {:ok, content}

  defp plain_group_content(_node), do: :error

  defp put_lengths({:lookaround, "behind", negated?, atomic?, content, id}, lengths) do
    {:lookaround, "behind", negated?, atomic?, put_lengths(content, lengths), lengths[id]}
  end

  defp put_lengths(node, lengths) when is_tuple(node) do
    node
    |> Tuple.to_list()
    |> put_lengths(lengths)
    |> List.to_tuple()
  end

  defp put_lengths(nodes, lengths) when is_list(nodes) do
    Enum.map(nodes, &put_lengths(&1, lengths))
  end

  defp put_lengths(value, _lengths), do: value
end
