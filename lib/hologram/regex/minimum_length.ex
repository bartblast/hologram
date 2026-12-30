defmodule Hologram.Regex.MinimumLength do
  @moduledoc """
  Works out for a parsed pattern the number of characters that PCRE2 finds every match to have at
  least, when that can change a match. PCRE2 gives up when there are fewer bytes left.

  One case is a Unicode pattern with `\\C`, which can start inside a character: `\\S*\\C{2}` matches
  once in `"b\\u212A"`. The other one is a mistake of PCRE2 with a backreference inside the group that
  it points to. It ignores a branch that has one, except for the first branch, though an optional
  backreference can match nothing. So `(aa|b\\1?)` has 2 characters at least and doesn't match `"b"`.
  The backreference can also be in another group that the group calls or references, like in
  `(aa|b\\2?)(ccc|d\\1)` on `"bdb"`. PCRE2 makes the same mistake with a call to a group that is around
  it in the pattern, when the match isn't in that group: `(?2)(x|(bbbb|c(?1)))` has 5 characters at
  least and doesn't match `"cxx"`, since the first call ignores the branch with the `c`. Copied on
  purpose to match the server.

  A risky pattern, see `Hologram.Regex.RiskyLength`, gets the number in any case. On a text that is too
  short PCRE2 gives no match at once, where the client's engine could reach the match limit first.

  WARNING: must give the same tree as the client's `putMinimumLength()` in
  `regex_minimum_length.mjs`.
  """

  alias Hologram.Regex.AutoPossessifier
  alias Hologram.Regex.CrlfStarts

  # PCRE2 works out no minimum length with a backreference to a group above this number.
  @max_backreference 128

  # The longest minimum length that PCRE2 keeps.
  @max_length 0xFFFF

  # PCRE2 gives up on the minimum length after this many groups, where each copy of a repeated group
  # counts. The limit also keeps nested repeats fast here.
  @max_visited_groups 1_001

  @doc """
  Returns the given tree, with a start option in front that has the least number of characters, when
  the client's engine needs it.

  No verb has the option's name, which is the setting that the engine reads it into. Reads the
  `:no_start_optimize` option and ignores the others. The unicode setting is the one in effect, after
  the pattern's start options, `torn_starts?` tells whether a match can start inside a character, and
  `risky?` whether the pattern is a risky one.
  """
  @spec put(tuple, list, %{risky?: boolean, torn_starts?: boolean, unicode: boolean}) :: tuple
  def put(ast, opts, settings) do
    items = CrlfStarts.list_items(ast)

    with true <- CrlfStarts.start_optimized?(items, opts),
         {length, can_be_too_long?} = measure_minimum_length(ast, settings.unicode),
         true <- needed?(length, can_be_too_long?, settings) do
      {:concatenation, [{:start_option, "minLength", length} | items]}
    else
      false -> ast
    end
  end

  defp add_new(numbers, number) do
    if number in numbers, do: numbers, else: [number | numbers]
  end

  # The functions that end with _length below return the least number of characters that PCRE2 finds
  # the node to match, along with the state. The number is nil when PCRE2 gives up, and :recursive for
  # a call or a backreference to a group that it's in. The scope has the groups around the item in the
  # pattern, the called ones that are open, all the ones that the match is in, whether the item is in a
  # later copy of a repeated group, which isn't in the group that a call finds, and whether a
  # backreference led to the item.

  defp branch_length(branch, scope, state) do
    branch
    |> CrlfStarts.list_items()
    |> Enum.reduce_while({0, false, state}, fn item, {length, recursive?, state} ->
      case item_length(item, scope, state) do
        {nil, state} ->
          {:halt, {nil, recursive?, state}}

        {:recursive, state} ->
          {:cont, {length, true, state}}

        {item_length, state} when length + item_length >= @max_length ->
          {:halt, {@max_length, recursive?, state}}

        {item_length, state} ->
          {:cont, {length + item_length, recursive?, state}}
      end
    end)
  end

  defp branches_length(_branches, _scope, %{visited_groups: @max_visited_groups} = state) do
    {nil, state}
  end

  defp branches_length(branches, scope, state) do
    initial_state = %{state | previous_call: nil, visited_groups: state.visited_groups + 1}

    {length, end_state} =
      Enum.reduce_while(branches, {:unset, initial_state}, fn branch, {length, state} ->
        case branch_length(branch, scope, state) do
          {nil, _recursive?, state} ->
            {:halt, {nil, state}}

          {branch_length, recursive?, state} ->
            length = shorter_branch(length, branch_length, recursive?)
            {if(length == 0, do: :halt, else: :cont), {length, state}}
        end
      end)

    {length, %{end_state | previous_call: state.previous_call}}
  end

  defp call_length({:subroutine, number, name}, scope, state) do
    [target | _rest] = numbers_of(number, name, state)

    case state.previous_call do
      {^target, length} ->
        {length, state}

      _other_call ->
        case called_group_length(target, scope, state) do
          {:recursive, state} -> {:recursive, state}
          {length, state} -> {length, %{state | previous_call: {target, length}}}
        end
    end
  end

  defp called_group_length(number, scope, state) do
    if number in scope.enclosing or number in scope.chain do
      # A call can't make a match shorter than PCRE2 thinks when the match is in the called group, since
      # the group around the call matches at least as much
      miscounted? = scope.referenced? or number not in scope.entered

      {:recursive, %{state | can_be_too_long?: state.can_be_too_long? or miscounted?}}
    else
      %{ancestors: ancestors, content: content, marked?: marked?} = state.groups[number]

      if marked? do
        {0, state}
      else
        content
        |> list_branches()
        |> branches_length(
          %{
            chain: [number | scope.chain],
            copy?: false,
            enclosing: [number | ancestors],
            entered: [number | scope.entered],
            referenced?: scope.referenced?
          },
          state
        )
      end
    end
  end

  # Collects the groups by number, the numbers of the groups with each name, the last one first, the
  # numbers and names of the backreferences, and whether the pattern has a (*ACCEPT) or a (?|. A group
  # has the numbers of the groups around it. Returns the node too, without the number of a group that
  # isn't the first one with it.
  defp collect({:backreference, number, name} = node, _scope, state) do
    {node, %{state | references: [{number, name} | state.references]}}
  end

  defp collect({:group, number, name, content}, scope, state) do
    first? = not is_map_key(state.groups, number)

    group =
      if first? do
        %{
          ancestors: scope.ancestors,
          content: content,
          duplicate?: scope.copied?,
          # Then PCRE2 marks the copy that a call finds
          marked?: scope.marked?
        }
      else
        %{state.groups[number] | duplicate?: true}
      end

    group_state = %{
      state
      | groups: Map.put(state.groups, number, group),
        names: Map.update(state.names, name, [number], &add_new(&1, number))
    }

    inner_scope = %{scope | ancestors: [number | scope.ancestors], marked?: false}
    {content, end_state} = collect(content, inner_scope, group_state)

    if first? do
      # The groups inside have no numbers either when they aren't the first ones
      {{:group, number, name, content}, put_in(end_state.groups[number].content, content)}
    else
      {{:group, nil, name, content}, end_state}
    end
  end

  defp collect({:quantifier, min, max, mode, item} = node, scope, state) do
    item_scope = %{
      scope
      | copied?: scope.copied? or (max || min) > 1,
        marked?: min < 2 and marks_unlimited_copy?(node)
    }

    {item, state} = collect(item, item_scope, state)

    {{:quantifier, min, max, mode, item}, state}
  end

  defp collect({:verb, "accept", _name} = node, _scope, state) do
    {node, %{state | accept?: true}}
  end

  defp collect(node, scope, state) when is_tuple(node) do
    branch_reset? = state.branch_reset? or elem(node, 0) == :branch_reset_group

    {values, state} =
      node
      |> Tuple.to_list()
      |> collect(scope, %{state | branch_reset?: branch_reset?})

    {List.to_tuple(values), state}
  end

  defp collect(nodes, scope, state) when is_list(nodes) do
    Enum.map_reduce(nodes, state, &collect(&1, %{scope | marked?: false}, &2))
  end

  defp collect(value, _scope, state), do: {value, state}

  defp copies_length(_item, 0, _scope, state), do: {0, state}

  defp copies_length(item, count, scope, state) do
    with {length, state} when is_integer(length) <- item_length(item, scope, state),
         {rest_length, state} when is_integer(rest_length) <-
           copies_length(item, count - 1, %{scope | copy?: true}, state) do
      {length + rest_length, state}
    end
  end

  defp item_length({:backreference, number, name}, scope, state) do
    reference_length(number, name, scope, state)
  end

  defp item_length({:conditional, _condition, _yes, nil}, _scope, state), do: {0, state}

  defp item_length({:conditional, _condition, yes, no}, scope, state) do
    branches_length([yes, no], scope, state)
  end

  defp item_length({:group, number, _name, content}, scope, state) do
    enclosing =
      if number == nil or scope.copy?, do: scope.enclosing, else: [number | scope.enclosing]

    entered = if number == nil, do: scope.entered, else: [number | scope.entered]

    content
    |> list_branches()
    |> branches_length(%{scope | enclosing: enclosing, entered: entered}, state)
  end

  defp item_length(
         {:lookaround, _direction, _negated?, _atomic?, _content, _lengths},
         _scope,
         state
       ) do
    {0, state}
  end

  defp item_length({:quantifier, _min, _max, _mode, _item} = node, scope, state) do
    repeat_length(node, scope, state)
  end

  # Without unicode PCRE2 compiles \C to an item that matches any character
  defp item_length({:single_byte}, _scope, state) do
    {if(state.unicode?, do: nil, else: 1), state}
  end

  defp item_length({:subroutine, _number, _name} = node, scope, state) do
    call_length(node, scope, state)
  end

  defp item_length(node, scope, state) do
    if CrlfStarts.group?(node) do
      # PCRE2 looks at a call that is alone in a group as if there were no group
      case only_call(node) do
        nil ->
          node
          |> elem(tuple_size(node) - 1)
          |> list_branches()
          |> branches_length(scope, state)

        call ->
          call_length(call, scope, state)
      end
    else
      {if(AutoPossessifier.must_consume?(node), do: 1, else: 0), state}
    end
  end

  defp list_branches(content) do
    items =
      content
      |> CrlfStarts.list_items()
      |> Enum.reject(&(elem(&1, 0) == :start_option))

    case items do
      [{:alternation, branches}] -> branches
      _items -> [content]
    end
  end

  # Returns true for an unlimited repeat of a group that can match nothing. PCRE2 marks its last copy,
  # and takes the length of that one for 0. It never marks a script run, or an atomic group that isn't
  # in a possessive repeat.
  defp marks_unlimited_copy?({:quantifier, _min, nil, mode, item}) do
    CrlfStarts.group?(item) and not AutoPossessifier.must_consume?(item) and
      elem(item, 0) != :script_run and (elem(item, 0) != :atomic_group or mode == "possessive")
  end

  defp marks_unlimited_copy?(_node), do: false

  # PCRE2 looks at an atomic group on its own: it doesn't remember the last call from outside, and a call
  # to a group around it stays inside.
  defp maybe_atomic_length(false, measure, state), do: measure.(state)

  defp maybe_atomic_length(true, measure, state) do
    {length, end_state} = measure.(%{state | previous_call: nil})

    {if(length == :recursive, do: 0, else: length),
     %{end_state | previous_call: state.previous_call}}
  end

  # Returns the number of characters that PCRE2 finds every match to have at least, or 0 when it
  # doesn't know, and whether it could have ignored a branch that it shouldn't. A port of
  # find_minlength() in pcre2_study.c, which counts too much at times, see the module doc.
  defp measure_minimum_length(ast, unicode?) do
    # The whole pattern is group 0
    {marked_ast, state} =
      collect(ast, %{ancestors: [0], copied?: false, marked?: false}, %{
        accept?: false,
        branch_reset?: false,
        can_be_too_long?: false,
        groups: %{},
        names: %{},
        previous_call: nil,
        reference_lengths: %{},
        references: [],
        unicode?: unicode?,
        visited_groups: 0
      })

    max_reference =
      state.references
      |> Enum.flat_map(fn {number, name} -> numbers_of(number, name, state) end)
      |> Enum.max(fn -> 0 end)

    if state.accept? or not AutoPossessifier.must_consume?(ast) or
         max_reference > @max_backreference do
      {0, false}
    else
      {length, end_state} =
        marked_ast
        |> list_branches()
        |> branches_length(
          %{chain: [], copy?: false, enclosing: [0], entered: [0], referenced?: false},
          state
        )

      {length || 0, end_state.can_be_too_long?}
    end
  end

  defp needed?(length, _can_be_too_long?, %{risky?: true}), do: length > 0

  # Any start but the one at the end has a byte left
  defp needed?(length, can_be_too_long?, settings) do
    length > 1 and (can_be_too_long? or settings.torn_starts?)
  end

  defp numbers_of(nil, name, state), do: Enum.reverse(state.names[name])

  defp numbers_of(number, _name, _state), do: [number]

  # Returns the call that a group consists of, or nil for any other group. Option settings and
  # characters repeated 0 times compile to nothing, and (?1){1} to the call itself.
  defp only_call({:atomic_group, _content}), do: nil

  defp only_call({:script_run, _atomic?, _content}), do: nil

  defp only_call(node) do
    items =
      node
      |> elem(tuple_size(node) - 1)
      |> CrlfStarts.list_items()
      |> Enum.reject(fn
        {:option_setting, _reset?, _set, _unset} -> true
        {:quantifier, _min, 0, _mode, item} -> not CrlfStarts.group?(item)
        _item -> false
      end)

    case items do
      [{:subroutine, _number, _name} = call] ->
        call

      [{:quantifier, 1, 1, mode, {:subroutine, _number, _name} = call}]
      when mode != "possessive" ->
        call

      _items ->
        nil
    end
  end

  # PCRE2 keeps the length of each referenced group, and 0 for one that the first reference is in, so
  # only the branch with that reference is ignored
  defp reference_length(number, name, scope, state) do
    case numbers_of(number, name, state) do
      [_first, _second | _rest] when state.branch_reset? -> {0, state}
      numbers -> shortest_reference_length(numbers, nil, scope, state)
    end
  end

  defp referenced_group_length(number, _scope, state)
       when is_map_key(state.reference_lengths, number) do
    {state.reference_lengths[number], state}
  end

  defp referenced_group_length(number, scope, state) do
    {result, state} =
      if state.branch_reset? and state.groups[number].duplicate?,
        do: {0, state},
        else: called_group_length(number, %{scope | referenced?: true}, state)

    {result, store_reference_length(state, number, result)}
  end

  defp repeat_length({:quantifier, _min, 0, _mode, _item}, _scope, state), do: {0, state}

  defp repeat_length(
         {:quantifier, min, _max, _mode, {:backreference, number, name}},
         scope,
         state
       ) do
    case reference_length(number, name, scope, state) do
      {length, state} when is_integer(length) -> {length * min, state}
      result -> result
    end
  end

  defp repeat_length({:quantifier, 0, _max, _mode, _item}, _scope, state), do: {0, state}

  # PCRE2 compiles the first of one or a limited number of repetitions as the item itself, so with
  # unicode it gives up at \C{1,2} but not at \C+ or \C{2}
  defp repeat_length(
         {:quantifier, min, max, _mode, {:single_byte}},
         _scope,
         %{unicode?: true} = state
       ) do
    {if(min > 1 or max == nil, do: min), state}
  end

  # PCRE2 copies a repeated call without a group around the copies, except for the last one of (?1)+
  # and for the atomic group of a possessive repeat with a limit
  defp repeat_length({:quantifier, 1, nil, _mode, {:subroutine, _number, _name}}, _scope, state) do
    {0, state}
  end

  defp repeat_length(
         {:quantifier, min, max, mode, {:subroutine, _number, _name} = call},
         scope,
         state
       ) do
    atomic? = mode == "possessive" and max != nil

    case maybe_atomic_length(atomic?, &call_length(call, scope, &1), state) do
      {length, state} when is_integer(length) -> {length * min, state}
      result -> result
    end
  end

  defp repeat_length({:quantifier, min, _max, _mode, item} = node, scope, state) do
    if CrlfStarts.group?(item),
      do: repeated_group_length(node, scope, state),
      else: {if(AutoPossessifier.must_consume?(item), do: min, else: 0), state}
  end

  defp repeated_group_length({:quantifier, min, _max, mode, item} = node, scope, state) do
    last_marked? = marks_unlimited_copy?(node)

    cond do
      last_marked? and min == 1 ->
        {0, state}

      # PCRE2 keeps the length of a capturing group for the copies after it
      elem(item, 0) == :group and not state.branch_reset? ->
        {length, state} = item_length(item, scope, state)
        {length && length * min, state}

      true ->
        copy_count = if last_marked?, do: min - 1, else: min

        # The group of a possessive repeat is an atomic one, or one that PCRE2 looks at as a group also
        # with only a call in it
        maybe_atomic_length(
          mode == "possessive",
          &copies_length(item, copy_count, scope, &1),
          state
        )
    end
  end

  # Returns the shorter length of the two, where the first one is of the branches so far.
  defp shorter_branch(:unset, branch_length, _recursive?), do: branch_length

  defp shorter_branch(length, _branch_length, true), do: length

  defp shorter_branch(length, branch_length, false), do: min(length, branch_length)

  # The groups all have the name of the reference. The length is of the ones so far.
  defp shortest_reference_length([], length, _scope, state), do: {length, state}

  defp shortest_reference_length([number | rest], length, scope, state) do
    case referenced_group_length(number, scope, state) do
      {result, state} when result in [nil, :recursive, 0] -> {result, state}
      {result, state} -> shortest_reference_length(rest, min(length, result), scope, state)
    end
  end

  defp store_reference_length(state, _number, nil), do: state

  defp store_reference_length(state, number, :recursive) do
    store_reference_length(state, number, 0)
  end

  defp store_reference_length(state, number, length) do
    # PCRE2 forgets the lengths of the groups after the one that it keeps a length for
    kept_lengths = Map.filter(state.reference_lengths, fn {other, _length} -> other < number end)

    %{state | reference_lengths: Map.put(kept_lengths, number, length)}
  end
end
