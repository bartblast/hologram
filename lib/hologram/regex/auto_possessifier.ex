defmodule Hologram.Regex.AutoPossessifier do
  @moduledoc """
  Makes repeats possessive that PCRE2 makes possessive on its own, because it finds that what follows
  can't match what they repeat, or nothing follows. A port of `pcre2_auto_possess.c`.

  In most patterns giving characters back to such a repeat never finds another match, so it stays as
  it is, which keeps it fast in a JS regex. It's changed only where the match can differ:

    * PCRE2 takes some items for disjoint that do share a character. It makes the repeat in `\\R*\\s`
      possessive, which then takes both newlines of `"\\n\\n"` and leaves none for `\\s`, so nothing
      matches. That's a PCRE2 bug, copied on purpose to match the server.

    * PCRE2 forgets that it entered a group when it checks a branch of it that isn't the last, or
      what follows an optional group. At the end of an atomic group it then takes the repeat for one
      inside the group, with nothing after it. It makes `a*` in `a*(?>b?|c)a` possessive, though the
      group can match nothing and an `a` follows, so `"aa"` doesn't match. That's a PCRE2 bug, copied
      on purpose too.

    * With a subroutine call the match can go on elsewhere from what PCRE2 takes for the end of the
      pattern. It makes `a*` in `c(?R)a|a*` possessive, though the call goes on with an `a`. Copied on
      purpose too.

    * After a `\\C` in Unicode mode a repeat can start inside a character, and a shorter one can end
      where the next item matches.

  WARNING: must make the same repeats possessive as the client's `autoPossessify()` in
  `regex_auto_possessifier.mjs`.
  """

  # The tree is written out as steps in pattern order, as PCRE2's compiled code is: :stop, which ends
  # the check since nothing is known about what it matches, {:open | :alternative | :close, group_id}
  # and {:item, item}.

  # Items that take a character whatever follows them.
  @consuming_item_types [
    :class,
    :class_operation,
    :dot,
    :grapheme_cluster,
    :literal,
    :newline_sequence,
    :not_newline,
    :shorthand,
    :single_byte,
    :unicode_property
  ]

  # Low characters with a case variant past the low ones have these ones as the variants.
  @high_variants_of_low_chars [0x178, 0x17F, 0x39C, 0x3BC, 0x1E9E, 0x212A, 0x212B]

  @low_code_points 0..0xFF

  # The pairs in @type_exclusions that do share a character: a dot matches a CR when the newline is LF,
  # \R a CR like the dot and \s do, and \S matches spaces and newlines past ASCII, like U+00A0 and
  # U+0085.
  @misjudged_types %{?. => ~c"R", ?R => ~c".s", ?S => ~c"Rhv", ?h => ~c"S", ?v => ~c"S"}

  # Max number of comparisons in one pattern, matching PCRE2 behavior.
  @max_comparisons 1000

  @max_code_point 0x10FFFF

  # Every character that can have a case variant.
  @cased_chars [0x0..0xD7FF, 0xE000..@max_code_point]
               |> Enum.flat_map(& &1)
               |> List.to_string()
               |> :re.run("[\\p{L&}\\p{Mn}\\p{Nl}\\p{So}]+", [
                 :global,
                 :unicode,
                 {:capture, :first, :binary}
               ])
               |> elem(1)
               |> IO.iodata_to_binary()

  # The shorthands that share no character with each type are in the autoposstab table in
  # pcre2_auto_possess.c. The types are named after their escapes, except: ?. the dot without dotall,
  # ?a any character, ?$ the end of a line without multiline and ?m with it.
  @type_exclusions %{
    ?. => ~c"Rz",
    ?D => ~c"dz",
    ?H => ~c"hz",
    ?R => ~c"dsw.hz",
    ?S => ~c"sRhvZz$m",
    ?V => ~c"Rvz",
    ?W => ~c"dwz",
    ?X => ~c"z",
    ?a => ~c"z",
    ?d => ~c"DsWRhvZz$m",
    ?h => ~c"dSwRHvz",
    ?s => ~c"dSwz",
    ?v => ~c"dSwhVz",
    ?w => ~c"sWRhvZz$m"
  }

  # The property names with a set of their own in PCRE2, which has rules for them.
  @special_properties %{
    "LC" => :cased,
    "Xan" => :alphanumeric,
    "Xps" => :space,
    "Xsp" => :space,
    "Xuc" => :universal,
    "Xwd" => :word
  }

  # The categories checked against each special property: two general ones that hold its characters,
  # then a general and a particular one that share some with it. The last is Po for the word
  # characters, as in PCRE2, though the underscore is Pc. So PCRE2 makes the repeat in
  # \p{Xwd}*\p{Pc} possessive, and "a_" doesn't match. That's a PCRE2 bug, copied on purpose to match
  # the server.
  @special_property_categories %{
    alphanumeric: {"L", "N", "N", "Nl"},
    space: {"Z", "Z", "C", "Cc"},
    word: {"L", "N", "P", "Po"}
  }

  @typedoc """
  The options in effect at an item: the letters of the ASCII options, which keep some items from
  ucp, the options that a setting inside the pattern can change, and the ones for the whole pattern.
  """
  @type item_options :: %{
          optional(atom) => any,
          ascii: MapSet.t(String.t()),
          flags: %{atom => boolean},
          ucp?: boolean,
          unicode?: boolean
        }

  @typedoc "What PCRE2 knows of an operand of an extended class, see `fold_class_operand/3`"
  @type class_extent :: %{
          kind: :any | :compound | :listed | :none,
          low: MapSet.t(byte),
          low_kept?: boolean,
          matches: (non_neg_integer -> boolean),
          negated?: boolean,
          property?: boolean
        }

  @doc """
  Returns the options in effect after an option setting. The x, J and n option letters are left out,
  since the parser handles them.
  """
  @spec apply_option_setting(item_options, tuple) :: item_options
  def apply_option_setting(options, {:option_setting, reset?, set, unset}) do
    # (?^ resets i, m and s to their defaults
    initial_flags =
      if reset? do
        %{options.flags | caseless: false, dotall: false, multiline: false}
      else
        options.flags
      end

    letters = [{"i", :caseless}, {"m", :multiline}, {"s", :dotall}, {"U", :ungreedy}]

    flags =
      for {letters_part, value} <- [{set, true}, {unset, false}],
          {letter, flag} <- letters,
          String.contains?(letters_part, letter),
          reduce: initial_flags do
        acc -> Map.put(acc, flag, value)
      end

    ascii =
      options.ascii
      |> MapSet.union(ascii_kinds(set))
      |> MapSet.difference(ascii_kinds(unset))

    %{options | ascii: ascii, flags: flags}
  end

  @doc """
  Describes what an item outside a class matches. Returns `nil` for one that PCRE2 has no rules for.
  """
  @spec describe_item(tuple, item_options) :: map | nil
  def describe_item({:anchor, "lineEnd"}, state) do
    %{type: if(state.flags.multiline, do: ?m, else: ?$)}
  end

  def describe_item({:anchor, "subjectEnd"}, _state), do: %{type: ?z}

  def describe_item({:anchor, "subjectEndBeforeFinalNewline"}, _state), do: %{type: ?Z}

  def describe_item({:class, negated?, items}, state), do: describe_class(items, negated?, state)

  def describe_item({:class_operation, _operator, _operands} = node, state) do
    node
    |> fold_class_operand(state)
    |> describe_extent(state)
  end

  def describe_item({:dot}, state), do: %{type: if(state.flags.dotall, do: ?a, else: ?.)}

  def describe_item({:grapheme_cluster}, _state), do: %{type: ?X}

  def describe_item({:literal, code_point}, state) do
    describe_literal(code_point, false, state)
  end

  def describe_item({:newline_sequence}, _state), do: %{type: ?R}

  def describe_item({:not_newline}, _state), do: %{type: ?.}

  def describe_item({:shorthand, <<letter>> = name, negated?} = node, state) do
    property = %{"d" => "Nd", "s" => "Xsp", "w" => "Xwd"}[name]

    if property && read_with_ucp?(node, state) do
      describe_property(property, negated?, false)
    else
      %{type: if(negated?, do: letter - 32, else: letter)}
    end
  end

  def describe_item({:unicode_property, name, negated?}, state) do
    describe_property(name, negated?, state.flags.caseless)
  end

  def describe_item(_node, _state), do: nil

  @doc """
  Folds an operand of an extended class, a class or another operation, the way PCRE2 does: it moves a
  negation down into the classes and drops the operands that change nothing. A port of
  `fold_negation()`, `fold_binary()` and the functions that call them in `pcre2_compile_class.c`.

  Returns what PCRE2 knows of the operand:

    * `:kind` - what it knows of the characters past the low ones: `:any` when all of them match,
      `:none` when none do, `:listed` for a class that lists them or has a property, and `:compound`
      when PCRE2 is left with more than one class.
    * `:low` - the characters up to U+00FF that match.
    * `:low_kept?` - whether PCRE2 keeps the low characters. The classes in an operand share this, so
      a dropped one counts too.
    * `:matches` - a function that tells whether a code point matches.
    * `:negated?` and `:property?` - whether the class that is left is negated and has a property.
  """
  @spec fold_class_operand(tuple, item_options, boolean) :: class_extent
  def fold_class_operand(node, options, negate? \\ false)

  def fold_class_operand({:class, negated?, items}, options, negate?) do
    class_extent(items, negated? != negate?, options)
  end

  def fold_class_operand({:class_operation, "not", [operand]}, options, negate?) do
    fold_class_operand(operand, options, not negate?)
  end

  def fold_class_operand({:class_operation, "or", [operand]}, options, negate?) do
    fold_class_operand(operand, options, negate?)
  end

  # PCRE2 negates both operands of a negated xor, and then the result
  def fold_class_operand({:class_operation, "xor", [left, right]}, options, negate?) do
    extent =
      combine_extents(
        :xor,
        fold_class_operand(left, options, negate?),
        fold_class_operand(right, options, negate?)
      )

    if negate?, do: negate_extent(extent), else: extent
  end

  def fold_class_operand({:class_operation, operator, [left, right]}, options, negate?) do
    combine_extents(
      if(operator == "or" != negate?, do: :or, else: :and),
      fold_class_operand(left, options, negate?),
      fold_class_operand(right, options, negate? != (operator == "subtract"))
    )
  end

  @doc """
  Returns the options in effect at the start of a pattern. The settings are the ones in effect after
  its start options.
  """
  @spec initial_options(list, %{optional(atom) => any, ucp: boolean, unicode: boolean}) ::
          item_options
  def initial_options(opts, settings) do
    %{
      ascii: MapSet.new(),
      flags: Map.new([:caseless, :dotall, :multiline, :ungreedy], &{&1, &1 in opts}),
      ucp?: settings.ucp,
      unicode?: settings.unicode
    }
  end

  @doc """
  Returns true when an item, as `describe_item/2` describes it, matches the given code point. Also true
  when PCRE2 can't tell.
  """
  @spec item_matches?(map, non_neg_integer) :: boolean
  def item_matches?(%{chars: chars, negated?: negated?}, code_point) do
    code_point in chars != negated?
  end

  def item_matches?(%{matches: matches}, code_point), do: matches.(code_point)

  def item_matches?(%{type: ?z}, _code_point), do: false

  # The end of a line comes before any newline here, whatever the newline option
  def item_matches?(%{type: type}, code_point) when type in ~c"$RZ" do
    item_matches?(%{type: ?v}, code_point)
  end

  def item_matches?(%{type: type}, code_point) when type in ~c"DHSVWdhsvw" do
    :re.run(<<code_point::utf8>>, <<?\\, type>>, [:unicode, {:capture, :none}]) == :match
  end

  def item_matches?(_item, _code_point), do: true

  @doc """
  Returns true when PCRE2 finds that the node can't match the empty string. False doesn't mean that
  it can, since PCRE2 doesn't look into calls and references.
  """
  @spec must_consume?(tuple) :: boolean
  def must_consume?({:alternation, branches}), do: Enum.all?(branches, &must_consume?/1)

  def must_consume?({:concatenation, items}) do
    items
    |> Enum.take_while(&(not match?({:verb, "accept", _name}, &1)))
    |> Enum.any?(&must_consume?/1)
  end

  def must_consume?({:conditional, _condition, _yes, nil}), do: false

  def must_consume?({:conditional, _condition, yes, no}) do
    must_consume?(yes) and must_consume?(no)
  end

  def must_consume?({:lookaround, _dir, _negated?, _atomic?, _content, _lengths}), do: false

  def must_consume?({:quantifier, min, _max, _mode, item}), do: min > 0 and must_consume?(item)

  def must_consume?(node) do
    if group?(node) do
      node
      |> Tuple.to_list()
      |> List.last()
      |> must_consume?()
    else
      elem(node, 0) in @consuming_item_types
    end
  end

  @doc """
  Returns true for a group whose repeat PCRE2 ignores, since its condition is always false and it
  has no other branch.
  """
  @spec never_entered?(tuple) :: boolean
  def never_entered?({:conditional, {:define_condition}, _yes, nil}), do: true

  def never_entered?({:conditional, {:version_condition, gte?, major, minor}, _yes, nil}) do
    [server_major, server_minor] =
      ~r/^(\d+)\.(\d+)/
      |> Regex.run(to_string(:re.version()), capture: :all_but_first)
      |> Enum.map(&String.to_integer/1)

    if gte? do
      {server_major, server_minor} < {major, minor}
    else
      {server_major, server_minor} != {major, minor}
    end
  end

  def never_entered?(_item), do: false

  @doc """
  Returns the given tree with the repeats PCRE2 makes possessive marked as possessive, where that can
  change the match.

  Reads the `:caseless`, `:dotall`, `:multiline` and `:ungreedy` options and ignores the others. The
  newline, ucp and unicode settings are the ones in effect, after the pattern's start options.
  """
  @spec run(tuple, list, %{newline: atom, ucp: boolean, unicode: boolean}) :: tuple
  def run(ast, opts, settings) do
    initial_state =
      opts
      |> initial_options(settings)
      |> Map.merge(%{
        groups: %{},
        item_steps: %{},
        newline: settings.newline,
        single_byte?: false,
        step_count: 0,
        steps: [],
        subroutine?: false
      })

    state = write(ast, [], initial_state)

    put_possessive(ast, [], possessive_paths(state))
  end

  defp possessive_paths(state) do
    steps = Enum.reverse(state.steps)

    context = %{
      groups: state.groups,
      newline: state.newline,
      steps: List.to_tuple(steps),
      subroutine?: state.subroutine?
    }

    any_can_differ? = state.subroutine? or (state.single_byte? and state.unicode?)

    # A repeat in a repeated group is there more than once, and the tree has one node for all of
    # them, so it has to hold for each. PCRE2 judges each on its own: in (?:\R*){2}\s it makes only the
    # second repeat possessive, so "\n\n" matches here but not on the server.
    {verdicts, _count} =
      steps
      |> Enum.with_index(1)
      |> Enum.reduce({%{}, 0}, fn
        {{:item, %{path: path} = item}, next_index}, {verdicts, count} when is_list(path) ->
          tally = %{count: count, misjudged?: any_can_differ?}

          {verdict, new_tally} =
            item
            |> Map.put(:next_index, next_index)
            |> followed_by_others(next_index, false, context, tally)

          {Map.update(
             verdicts,
             path,
             {verdict, new_tally.misjudged?},
             fn {other_verdict, misjudged?} ->
               {other_verdict and verdict, misjudged? or new_tally.misjudged?}
             end
           ), new_tally.count}

        # PCRE2 writes \d{1,3}+ or a caseless k{1,3}+ as (?>\d\d{0,2}), where the check of the
        # second repeat ends at once
        {{:item, %{checked_alone?: true}}, _next_index}, {verdicts, count} ->
          {verdicts, count + 1}

        _step, acc ->
          acc
      end)

    for {path, {true, true}} <- verdicts, into: MapSet.new(), do: path
  end

  # A path holds the indexes that lead to a node, the last one first.
  defp put_possessive({:quantifier, min, max, mode, item} = node, path, paths) do
    mode = if MapSet.member?(paths, path), do: "possessive", else: mode

    put_elem(
      {:quantifier, min, max, mode, item},
      4,
      put_possessive(elem(node, 4), [4 | path], paths)
    )
  end

  defp put_possessive(node, path, paths) when is_tuple(node) do
    node
    |> Tuple.to_list()
    |> put_possessive(path, paths)
    |> List.to_tuple()
  end

  defp put_possessive(nodes, path, paths) when is_list(nodes) do
    nodes
    |> Enum.with_index()
    |> Enum.map(fn {node, index} -> put_possessive(node, [index | path], paths) end)
  end

  defp put_possessive(value, _path, _paths), do: value

  # ---- Steps ----

  defp write({:alternation, _branches} = node, path, state) do
    write_group(:plain, node, path, %{}, state)
  end

  defp write({:concatenation, items}, path, state) do
    write_all(items, [1 | path], state)
  end

  defp write({:option_setting, _reset?, _set, _unset} = node, _path, state) do
    apply_option_setting(state, node)
  end

  defp write({:quantifier, _min, max, _mode, item} = node, path, state) do
    cond do
      group?(item) ->
        write_repeated_group(node, path, state)

      # PCRE2 puts a repeated call in a group
      elem(item, 0) == :subroutine ->
        write_repeated_group(put_elem(node, 4, {:non_capturing_group, item}), path, state)

      # PCRE2 leaves out an item repeated zero times
      max == 0 ->
        state

      true ->
        item
        |> write([4 | path], state)
        |> put_repeat(node, path)
    end
  end

  defp write({:start_option, _name, _value}, _path, state), do: state

  defp write({:single_byte}, _path, state), do: push(%{state | single_byte?: true}, :stop)

  defp write({:subroutine, _number, _name}, _path, state) do
    push(%{state | subroutine?: true}, :stop)
  end

  defp write(node, path, state) do
    if group?(node),
      do: write_group_node(node, path, %{}, state),
      else: write_item(node, path, state)
  end

  # A node's step is the same in every copy of a repeated group, and describing a class takes long.
  defp write_item(_node, path, %{item_steps: item_steps} = state)
       when is_map_key(item_steps, path) do
    push(state, item_steps[path])
  end

  defp write_item(node, path, state) do
    step =
      case describe_item(node, state) do
        nil -> :stop
        item -> {:item, item}
      end

    push(%{state | item_steps: Map.put(state.item_steps, path, step)}, step)
  end

  defp write_all(nodes, path, state) do
    nodes
    |> Enum.with_index()
    |> Enum.reduce(state, fn {node, index}, state -> write(node, [index | path], state) end)
  end

  defp group?(node) do
    elem(node, 0) in [
      :atomic_group,
      :branch_reset_group,
      :conditional,
      :group,
      :lookaround,
      :non_capturing_group,
      :option_group,
      :script_run
    ]
  end

  defp push(state, step) do
    %{state | step_count: state.step_count + 1, steps: [step | state.steps]}
  end

  defp put_repeat(%{steps: [:stop | _rest]} = state, _node, _path), do: state

  defp put_repeat(%{steps: [{:item, item} | rest]} = state, node, path) do
    {:quantifier, min, max, mode, _item} = node

    possessive? = mode == "possessive"
    class? = is_map_key(item, :narrow?)

    # PCRE2 takes a character with more than two case forms, like a caseless k, for a property
    type_or_property? = not class? and length(Map.get(item, :chars, [])) not in [1, 2]

    # PCRE2 checks a class with a fixed count too
    checked? = not possessive? and (min != max or (class? and max > 1))

    item =
      Map.merge(item, %{
        checked_alone?: possessive? and min == 1 and max not in [nil, 1] and type_or_property?,
        greedy?: mode == "greedy" != state.flags.ungreedy,
        optional?: min == 0,
        path: if(checked?, do: path)
      })

    %{state | steps: [{:item, item} | rest]}
  end

  # The group's own data is merged from the given repeat, which says how the group is repeated.
  defp write_group(kind, content, path, repeat, state) do
    group_id = state.step_count

    {starts, inner_state} =
      content
      |> branches(path)
      |> Enum.with_index()
      |> Enum.map_reduce(enter_group(group_id, path, repeat, state), fn
        {{branch, branch_path}, 0}, acc ->
          {acc.step_count, write(branch, branch_path, acc)}

        {{branch, branch_path}, _index}, acc ->
          {acc.step_count + 1, write(branch, branch_path, push(acc, {:alternative, group_id}))}
      end)

    close_group(
      %{inner_state | ascii: state.ascii, flags: state.flags},
      group_id,
      Map.merge(%{kind: kind, starts: starts}, repeat)
    )
  end

  defp enter_group(group_id, path, repeat, state) do
    group_state = push(state, {:open, group_id})

    case repeat do
      %{setting: setting} ->
        apply_option_setting(group_state, setting)

      %{condition: {:assertion_condition, assertion}} ->
        write(assertion, [1, 1 | path], group_state)

      _no_setting_or_lookaround ->
        group_state
    end
  end

  defp branches({:alternation, branches}, path) do
    branches
    |> Enum.with_index()
    |> Enum.map(fn {branch, index} -> {branch, [index, 1 | path]} end)
  end

  # The branches of a conditional, whose path is the conditional's
  defp branches({:yes_no, yes, nil}, path), do: [{yes, [2 | path]}]

  defp branches({:yes_no, yes, no}, path), do: [{yes, [2 | path]}, {no, [3 | path]}]

  defp branches(content, path), do: [{content, path}]

  defp close_group(state, group_id, group) do
    group = Map.put(group, :end, state.step_count)

    push(%{state | groups: Map.put(state.groups, group_id, group)}, {:close, group_id})
  end

  defp write_group_node({:atomic_group, content}, path, repeat, state) do
    # The loop is atomic already when it's possessive
    kind = if repeat[:possessive?], do: :plain, else: :atomic

    write_group(kind, content, [1 | path], repeat, state)
  end

  defp write_group_node({:branch_reset_group, content}, path, repeat, state) do
    write_group(:plain, content, [1 | path], repeat, state)
  end

  defp write_group_node({:conditional, condition, yes, no}, path, repeat, state) do
    repeat = Map.put(repeat, :condition, condition)

    write_group(:conditional, {:yes_no, yes, no}, path, repeat, state)
  end

  defp write_group_node({:group, _number, _name, content}, path, repeat, state) do
    write_group(:capture, content, [3 | path], repeat, state)
  end

  defp write_group_node(
         {:lookaround, "ahead", _negated?, true, content, _lengths},
         path,
         _repeat,
         state
       ) do
    write_group(:lookahead, content, [4 | path], %{}, state)
  end

  defp write_group_node(
         {:lookaround, _dir, _negated?, _atomic?, content, _lengths},
         path,
         _repeat,
         state
       ) do
    write_group(:lookaround, content, [4 | path], %{}, state)
  end

  defp write_group_node({:non_capturing_group, content}, path, repeat, state) do
    write_group(:plain, content, [1 | path], repeat, state)
  end

  defp write_group_node({:option_group, reset?, set, unset, content}, path, repeat, state) do
    repeat = Map.put(repeat, :setting, {:option_setting, reset?, set, unset})

    write_group(:plain, content, [4 | path], repeat, state)
  end

  defp write_group_node({:script_run, _atomic?, content}, path, repeat, state) do
    write_group(:script_run, content, [2 | path], repeat, state)
  end

  # PCRE2 writes a group out once for each repetition it counts, and each copy adds to the number of
  # comparisons.
  defp write_repeated_group({:quantifier, min, max, mode, item}, path, state) do
    if never_entered?(item) do
      write_group_node(item, [4 | path], %{}, state)
    else
      write_repetitions(item, min, max, mode, path, state)
    end
  end

  defp write_repetitions(item, _min, 0, _mode, path, state) do
    write_group_node(item, [4 | path], %{}, push(state, :stop))
  end

  defp write_repetitions(item, min, nil, mode, path, state) when elem(item, 0) == :lookaround do
    write_repetitions(item, min, min + 1, mode, path, state)
  end

  defp write_repetitions(item, min, nil, "possessive", path, state) when min < 2 do
    write_group_node(item, [4 | path], %{closed?: true, possessive?: true}, state)
  end

  defp write_repetitions(item, min, nil, "possessive", path, state) do
    write_wrapped(%{kind: :atomic}, state, fn state ->
      state = write_copies(item, min - 1, path, state)
      write_repetitions(item, 1, nil, "possessive", path, state)
    end)
  end

  defp write_repetitions(item, min, max, "possessive", path, state) do
    write_wrapped(%{kind: :atomic}, state, &write_repetitions(item, min, max, nil, path, &1))
  end

  defp write_repetitions(item, min, nil, _mode, path, state) do
    # PCRE2 doesn't look into a loop that can go round without taking a character, unless it repeats
    # an atomic group
    closed? = elem(item, 0) != :atomic_group and not must_consume?(item)
    loop = %{closed?: closed?, loop?: true, optional?: min == 0}

    write_group_node(item, [4 | path], loop, write_copies(item, min - 1, path, state))
  end

  defp write_repetitions(item, min, max, _mode, path, state) do
    write_optional_copies(item, max - min, path, write_copies(item, min, path, state))
  end

  defp write_copies(_item, count, _path, state) when count < 1, do: state

  defp write_copies(item, count, path, state) do
    write_copies(item, count - 1, path, write_group_node(item, [4 | path], %{}, state))
  end

  # Each optional copy but the last is in a group of its own with the copies after it, like
  # (?:a(?:a(?:a)?)?)? for (?:a){0,3}.
  defp write_optional_copies(_item, 0, _path, state), do: state

  defp write_optional_copies(item, 1, path, state) do
    write_group_node(item, [4 | path], %{optional?: true}, state)
  end

  defp write_optional_copies(item, count, path, state) do
    write_wrapped(%{kind: :plain, optional?: true}, state, fn state ->
      write_optional_copies(
        item,
        count - 1,
        path,
        write_group_node(item, [4 | path], %{}, state)
      )
    end)
  end

  defp write_wrapped(group, state, write_content) do
    group_id = state.step_count

    state
    |> push({:open, group_id})
    |> write_content.()
    |> close_group(group_id, Map.put(group, :starts, [group_id + 1]))
  end

  # What the ASCII option letters keep from ucp, as their second letters: the shorthands with D, S
  # and W, the POSIX classes with P and the digit ones with T.
  defp ascii_kinds(letters) do
    ~r/a[DPSTW]?/
    |> Regex.scan(letters)
    |> Enum.flat_map(fn
      ["a"] -> ["D", "P", "S", "T", "W"]
      ["aP"] -> ["P", "T"]
      ["a" <> kind] -> [kind]
    end)
    |> MapSet.new()
  end

  # ---- Check of what follows a repeat ----

  # Returns true when no way to go on from the given step can match a character of the repeated item,
  # with the tally: the number of comparisons made so far, and whether this check went wrong as PCRE2
  # does: it passed two items that PCRE2 wrongly takes for disjoint, or ended at an atomic group that
  # PCRE2 forgot it entered. A check in one of a group's branches is a comparison of its own, with the
  # entered group forgotten, matching PCRE2 behavior.
  defp followed_by_others(base, index, entered?, context, tally) do
    new_tally = %{tally | count: tally.count + 1}

    if new_tally.count >= @max_comparisons,
      do: {false, new_tally},
      else: follow(base, index, entered?, context, new_tally)
  end

  defp follow(base, index, _entered?, %{steps: steps}, tally) when index >= tuple_size(steps) do
    {base.greedy?, tally}
  end

  defp follow(base, index, entered?, context, tally) do
    case elem(context.steps, index) do
      :stop ->
        {false, tally}

      {:alternative, group_id} ->
        follow(base, context.groups[group_id].end, entered?, context, tally)

      {:close, group_id} ->
        case leave_group(context.groups[group_id], base, entered?, context) do
          :next ->
            follow(base, index + 1, entered?, context, tally)

          verdict ->
            {verdict, note_forgotten_group(context.groups[group_id], base, entered?, tally)}
        end

      {:open, group_id} ->
        follow_into_group(context.groups[group_id], base, context, tally)

      {:item, item} ->
        follow_item(item, base, index, entered?, context, tally)
    end
  end

  defp follow_item(item, base, index, entered?, context, tally) do
    if disjoint?(base, item) do
      misjudged? = tally.misjudged? or misjudged?(base, item, context.newline)
      new_tally = %{tally | misjudged?: misjudged?}

      if item[:optional?],
        do: follow(base, index + 1, entered?, context, new_tally),
        else: {true, new_tally}
    else
      {false, tally}
    end
  end

  defp leave_group(_group, %{greedy?: false}, _entered?, _context), do: false

  defp leave_group(%{loop?: true}, _base, _entered?, _context), do: false

  defp leave_group(%{kind: kind}, _base, entered?, _context) when kind in [:atomic, :lookahead] do
    not entered?
  end

  # A subroutine call can go on elsewhere from the end of the group
  defp leave_group(%{kind: :capture}, _base, _entered?, %{subroutine?: true}), do: false

  defp leave_group(%{kind: :lookaround}, _base, _entered?, _context), do: false

  defp leave_group(%{kind: :script_run}, %{chars: _chars, negated?: false}, _entered?, _context) do
    :next
  end

  defp leave_group(%{kind: :script_run}, _base, _entered?, _context), do: false

  defp leave_group(_group, _base, _entered?, _context), do: :next

  # The check started before the group, but PCRE2 forgot that it entered it
  defp note_forgotten_group(%{kind: :atomic, starts: [start | _starts]}, base, false, tally)
       when start >= base.next_index do
    %{tally | misjudged?: true}
  end

  defp note_forgotten_group(_group, _base, _entered?, tally), do: tally

  defp follow_into_group(%{closed?: true}, _base, _context, tally), do: {false, tally}

  defp follow_into_group(%{kind: kind} = group, base, context, tally)
       when kind in [:atomic, :capture, :plain] do
    {starts, [last_start]} = Enum.split(group.starts, -1)
    starts_to_check = if group[:optional?], do: [group.end + 1 | starts], else: starts

    case all_followed_by_others(base, starts_to_check, context, tally) do
      {true, new_tally} -> follow(base, last_start, true, context, new_tally)
      {false, new_tally} -> {false, new_tally}
    end
  end

  defp follow_into_group(_group, _base, _context, tally), do: {false, tally}

  defp all_followed_by_others(_base, [], _context, tally), do: {true, tally}

  defp all_followed_by_others(base, [start | rest], context, tally) do
    case followed_by_others(base, start, false, context, tally) do
      {true, new_tally} -> all_followed_by_others(base, rest, context, new_tally)
      {false, new_tally} -> {false, new_tally}
    end
  end

  # ---- Items ----

  defp read_with_ucp?({type, name, _negated?}, state) do
    kinds =
      cond do
        type == :shorthand -> [String.upcase(name)]
        name in ["digit", "xdigit"] -> ["P", "T"]
        true -> ["P"]
      end

    state.ucp? and not Enum.any?(kinds, &(&1 in state.ascii))
  end

  defp describe_literal(code_point, negated?, state) do
    variants = if state.flags.caseless, do: case_variants(code_point, state), else: []

    %{chars: [code_point | variants], negated?: negated?}
  end

  # Outside Unicode mode only ASCII letters have case variants, unless ucp is on
  defp case_variants(code_point, %{ucp?: false, unicode?: false}) do
    cond do
      code_point in ?A..?Z -> [code_point + 32]
      code_point in ?a..?z -> [code_point - 32]
      true -> []
    end
  end

  defp case_variants(code_point, _state) do
    class = "\\x{#{Integer.to_string(code_point, 16)}}"

    case :re.run(@cased_chars, class, [
           :caseless,
           :global,
           :unicode,
           {:capture, :first, :binary}
         ]) do
      {:match, matches} ->
        for [<<variant::utf8>>] <- matches, variant != code_point, do: variant

      :nomatch ->
        []
    end
  end

  # PCRE2 compiles \p{Any} like (?s). and \P{Any} like an empty class
  defp describe_property("Any", false, _caseless?), do: %{type: ?a}

  defp describe_property("Any", true, _caseless?) do
    %{low: MapSet.new(), matches: fn _code_point -> false end, narrow?: true}
  end

  defp describe_property(name, negated?, caseless?) do
    property = property_kind(name, caseless?)

    %{
      matches: property_matcher(property, name, negated?, caseless?),
      negated?: negated?,
      property: property,
      value: property_value(name)
    }
  end

  # Reads the kind from the name that stands for the property, as the parser gives it.
  defp property_kind(name, caseless?) do
    cond do
      special = @special_properties[name] -> special
      caseless? and name in ["Ll", "Lt", "Lu"] -> :cased
      String.starts_with?(name, ["sc=", "scx="]) -> :script
      name =~ ~r/^[CLMNPSZ][a-z]?$/ -> :category
      true -> :other
    end
  end

  # PCRE2's check has no rules for the characters of other properties, and only knows the
  # underscore among the word characters that aren't alphanumeric
  defp property_matcher(property, _name, _negated?, _caseless?)
       when property in [:other, :universal] do
    fn _code_point -> true end
  end

  defp property_matcher(:word, _name, negated?, _caseless?) do
    matcher("[#{if negated?, do: "^"}\\p{L}\\p{N}_]", [])
  end

  defp property_matcher(_property, name, negated?, caseless?) do
    matcher("\\#{if negated?, do: "P", else: "p"}{#{name}}", caseless_opts(caseless?))
  end

  # PCRE2 compares scripts by their value only, so it takes sc=Grek and scx=Grek for one property,
  # though the second one has more characters.
  defp property_value("sc=" <> script), do: script

  defp property_value("scx=" <> script), do: script

  defp property_value(name), do: name

  defp caseless_opts(true), do: [:caseless]

  defp caseless_opts(false), do: []

  # Returns a function that tells whether the given pattern of one item matches a code point.
  # A single item can't backtrack, so no pattern makes the regex slow.
  # sobelow_skip ["DOS.Regex"]
  defp matcher(source, opts) do
    {:ok, regex} = :re.compile(source, [:dollar_endonly, :unicode | opts])

    &matches_char?(regex, &1)
  end

  defp matches_char?(regex, code_point) do
    :re.run(<<code_point::utf8>>, regex, [{:capture, :none}]) == :match
  end

  # ---- Classes ----

  # Describes a class the way PCRE2 compiles it.
  defp describe_class([{:literal, code_point}], negated?, state) do
    describe_literal(code_point, negated?, state)
  end

  defp describe_class([{:range, code_point, code_point}], negated?, state) do
    describe_literal(code_point, negated?, state)
  end

  defp describe_class([_first, _second] = items, false, state) do
    # Two characters that are each other's only case variant are a caseless literal. For [kK] and [sS]
    # PCRE2 counts the Unicode variants, like the Kelvin sign, also outside Unicode mode.
    with [first, second] when first not in ~c"KSks" <- Enum.flat_map(items, &single_code_point/1),
         [^second] <- case_variants(first, state) do
      %{chars: [first, second], negated?: false}
    else
      _other -> describe_listed_class(items, false, state)
    end
  end

  defp describe_class(items, negated?, state), do: describe_listed_class(items, negated?, state)

  defp single_code_point({:literal, code_point}), do: [code_point]

  defp single_code_point({:range, code_point, code_point}), do: [code_point]

  defp single_code_point(_item), do: []

  defp describe_listed_class(items, negated?, state) do
    items
    |> class_extent(negated?, state)
    |> describe_extent(state)
  end

  # PCRE2 has a rule for a compound class only next to a character
  defp describe_extent(%{kind: :compound, matches: matches}, _state) do
    %{low: nil, matches: matches, narrow?: false}
  end

  defp describe_extent(%{kind: kind, low: low} = extent, state) do
    if kind == :any and MapSet.size(low) == 256 do
      %{type: ?a}
    else
      %{
        lists_only_high?: kind == :listed and not extent.property? and not extent.low_kept?,
        low: if(not extent.property?, do: low),
        matches: extent.matches,
        narrow?: kind == :none or (kind == :any and not state.unicode?),
        negated?: extent.negated?
      }
    end
  end

  # Describes a class without the rules for one character and for a pair of case variants, which PCRE2
  # doesn't use in an extended class. Returns the same as fold_class_operand/3.
  defp class_extent(items, negated?, state) do
    extent = listed_extent(items, negated?, state)

    Map.merge(extent, %{
      low_kept?: keeps_low?(extent, items, negated?, state),
      negated?: negated?
    })
  end

  # Outside Unicode mode there's nothing past the low characters, apart from case variants with ucp.
  # In a class with properties PCRE2 checks those against them only.
  defp listed_extent(items, negated?, %{unicode?: false} = state) do
    {properties, others} = Enum.split_with(items, &(member_ranges(&1, state) == :property))
    property? = properties != []

    # PCRE2 takes them for listed also here by a negated set, like \D or [:^alpha:]
    lists_wide? = Enum.any?(others, &(member_ranges(&1, state) == [{0x100, @max_code_point}]))

    low = low_chars(items, negated?, state)

    kind =
      cond do
        property? -> :listed
        negated? != lists_wide? or MapSet.size(low) == 256 -> :any
        true -> :none
      end

    matches_wide =
      if property? do
        wide_regex = class_regex(properties, negated?, %{state | unicode?: true})

        &matches_char?(wide_regex, &1)
      else
        fn _code_point -> kind == :any end
      end

    %{
      kind: kind,
      low: low,
      matches: &if(&1 in @low_code_points, do: &1 in low, else: matches_wide.(&1)),
      property?: property?
    }
  end

  defp listed_extent(items, negated?, state) do
    folds? = fold_matcher(items, state.flags.caseless)

    {covers_wide?, property?, extended?} =
      items
      |> Enum.map(&member_ranges(&1, state))
      |> wide_extent(folds?)

    regex = class_regex(items, negated?, state)
    matches = &matches_char?(regex, &1)

    low = low_chars(items, negated?, state)

    kind =
      cond do
        extended? -> :listed
        negated? != covers_wide? -> :any
        true -> :none
      end

    %{kind: kind, low: low, matches: matches, property?: property?}
  end

  # Combines two operands of an extended class. PCRE2 combines the low characters also when it drops one
  # of the operands.
  defp combine_extents(operator, left, right) do
    {low, matches} =
      case operator do
        :and ->
          {MapSet.intersection(left.low, right.low), &(left.matches.(&1) and right.matches.(&1))}

        :or ->
          {MapSet.union(left.low, right.low), &(left.matches.(&1) or right.matches.(&1))}

        :xor ->
          {MapSet.symmetric_difference(left.low, right.low),
           &(left.matches.(&1) != right.matches.(&1))}
      end

    %{
      remaining_extent(operator, left, right)
      | low: low,
        low_kept?: left.low_kept? or right.low_kept?,
        matches: matches
    }
  end

  # Returns the operand that PCRE2 is left with.
  defp remaining_extent(:and, %{kind: :any}, right), do: right

  defp remaining_extent(:and, left, %{kind: :any}), do: left

  defp remaining_extent(:and, %{kind: :none} = left, _right), do: left

  defp remaining_extent(:and, _left, %{kind: :none} = right), do: right

  defp remaining_extent(operator, %{kind: :none}, right) when operator != :and, do: right

  defp remaining_extent(operator, left, %{kind: :none}) when operator != :and, do: left

  defp remaining_extent(:or, %{kind: :any} = left, _right), do: left

  defp remaining_extent(:or, _left, %{kind: :any} = right), do: right

  defp remaining_extent(:xor, %{kind: :any}, right), do: negate_extent(right)

  defp remaining_extent(:xor, left, %{kind: :any}), do: negate_extent(left)

  defp remaining_extent(_operator, left, _right), do: %{left | kind: :compound}

  defp negate_extent(%{kind: kind, low: low, matches: matches, negated?: negated?} = extent) do
    %{
      extent
      | kind: Map.get(%{any: :none, none: :any}, kind, kind),
        low: for(char <- @low_code_points, char not in low, into: MapSet.new(), do: char),
        matches: &(not matches.(&1)),
        negated?: not negated?
    }
  end

  # Returns what PCRE2 knows of the characters past the low ones: whether the class lists all of them,
  # whether it has a property that matters, and whether it lists only some of them.
  defp wide_extent(member_ranges, folds?) do
    ranges =
      member_ranges
      |> Enum.reject(&(&1 == :property))
      |> Enum.concat()

    if wide_start(@max_code_point + 1, ranges, folds?) <= 0x100 do
      # Properties don't matter when everything past the low characters is listed
      {true, false, false}
    else
      property? = :property in member_ranges

      {false, property?, property? or lists_wide?(ranges, folds?)}
    end
  end

  # Returns whether PCRE2 keeps the low characters of a class. A property on its own doesn't count, and
  # neither does a class that matches everything.
  defp keeps_low?(%{kind: :any, low: low}, _items, _negated?, _state), do: MapSet.size(low) < 256

  defp keeps_low?(%{kind: :none, low: low}, _items, _negated?, _state), do: MapSet.size(low) > 0

  defp keeps_low?(%{property?: true}, items, _negated?, state) do
    case Enum.reject(items, &(member_ranges(&1, state) == :property)) do
      [] ->
        false

      others ->
        others
        |> low_chars(false, state)
        |> Enum.any?()
    end
  end

  defp keeps_low?(%{low: low}, _items, negated?, _state) do
    MapSet.size(low) != if(negated?, do: 256, else: 0)
  end

  # Outside Unicode mode a low character is a single byte.
  defp low_chars(items, negated?, state) do
    regex = class_regex(items, negated?, state)

    @low_code_points
    |> Enum.filter(fn char ->
      subject = if state.unicode?, do: <<char::utf8>>, else: <<char>>

      :re.run(subject, regex, [{:capture, :none}]) == :match
    end)
    |> MapSet.new()
  end

  # Returns a function that tells whether a code point is listed, a case variant of a listed one
  # included. Only characters and ranges have case variants.
  defp fold_matcher(items, caseless?) do
    foldable_items = Enum.filter(items, &(elem(&1, 0) in [:literal, :range]))

    if caseless? and foldable_items != [] do
      matcher(class_source(foldable_items, false), [:caseless])
    else
      fn _code_point -> false end
    end
  end

  defp lists_wide?(ranges, folds?) do
    Enum.any?(ranges, fn {_from, to} -> to > 0xFF end) or
      Enum.any?(@high_variants_of_low_chars, folds?)
  end

  # The regex holds a single class, so matching it can't backtrack.
  # sobelow_skip ["DOS.Regex"]
  defp class_regex(items, negated?, state) do
    mode_opts = for {opt, true} <- [ucp: state.ucp?, unicode: state.unicode?], do: opt
    ascii_options = Enum.map_join(state.ascii, &"(?a#{&1})")

    {:ok, regex} =
      :re.compile(
        ascii_options <> class_source(items, negated?),
        caseless_opts(state.flags.caseless) ++ mode_opts
      )

    regex
  end

  # The lowest code point from which on everything is listed, in the given ranges or by a case
  # variant.
  defp wide_start(start, _ranges, _folds?) when start <= 0x100, do: start

  defp wide_start(start, ranges, folds?) do
    last = start - 1

    case Enum.find(ranges, fn {from, to} -> from <= last and last <= to end) do
      {from, _to} -> wide_start(from, ranges, folds?)
      nil -> if folds?.(last), do: wide_start(last, ranges, folds?), else: start
    end
  end

  # The ranges PCRE2 keeps for a class member past the low characters.
  defp member_ranges({:literal, code_point}, _state), do: [{code_point, code_point}]

  defp member_ranges({:range, from, to}, _state), do: [{from, to}]

  defp member_ranges({:shorthand, letter, negated?}, _state) when letter in ["h", "v"] do
    space_ranges(letter, negated?)
  end

  defp member_ranges({:unicode_property, "Any", false}, _state), do: [{0, @max_code_point}]

  defp member_ranges({:unicode_property, "Any", true}, _state), do: []

  defp member_ranges({:unicode_property, _name, _negated?}, _state), do: :property

  # A shorthand or a POSIX class
  defp member_ranges({_type, name, negated?} = member, state) do
    cond do
      name != "ascii" and read_with_ucp?(member, state) ->
        if name == "blank", do: space_ranges("h", negated?), else: :property

      negated? ->
        [{0x100, @max_code_point}]

      true ->
        []
    end
  end

  # The ranges of \h and \v past the low characters, or what is between them.
  defp space_ranges(letter, negated?) do
    ranges =
      case letter do
        "h" ->
          [
            {0x1680, 0x1680},
            {0x180E, 0x180E},
            {0x2000, 0x200A},
            {0x202F, 0x202F},
            {0x205F, 0x205F},
            {0x3000, 0x3000}
          ]

        "v" ->
          [{0x2028, 0x2029}]
      end

    if negated? do
      starts = [0x100 | Enum.map(ranges, fn {_from, to} -> to + 1 end)]
      ends = Enum.map(ranges, fn {from, _to} -> from - 1 end)

      Enum.zip(starts, Enum.concat(ends, [@max_code_point]))
    else
      ranges
    end
  end

  defp class_source(items, negated?) do
    "[#{if negated?, do: "^"}#{Enum.map_join(items, &member_source/1)}]"
  end

  defp member_source({:literal, code_point}), do: char_source(code_point)

  defp member_source({:posix_class, name, negated?}) do
    "[:#{if negated?, do: "^"}#{name}:]"
  end

  defp member_source({:range, from, to}), do: "#{char_source(from)}-#{char_source(to)}"

  defp member_source({:shorthand, letter, negated?}) do
    "\\#{if negated?, do: String.upcase(letter), else: letter}"
  end

  defp member_source({:unicode_property, name, negated?}) do
    "\\#{if negated?, do: "P", else: "p"}{#{name}}"
  end

  defp char_source(code_point), do: "\\x{#{Integer.to_string(code_point, 16)}}"

  # ---- Rules for two items ----

  # Returns true when PCRE2 finds that no character matches both items. False doesn't mean that
  # there is one, only that PCRE2 has no rule for the pair.
  defp disjoint?(%{chars: chars, negated?: false}, next) do
    not Enum.any?(chars, &item_matches?(next, &1))
  end

  defp disjoint?(base, %{chars: chars, negated?: false}) do
    not Enum.any?(chars, &item_matches?(base, &1))
  end

  defp disjoint?(%{narrow?: true} = base, next), do: low_disjoint?(base, next, next)

  defp disjoint?(base, %{narrow?: true} = next), do: low_disjoint?(next, base, next)

  defp disjoint?(%{property: _property}, %{type: ?z}), do: true

  defp disjoint?(%{property: _left} = base, %{property: _right} = next) do
    properties_disjoint?(base, next)
  end

  defp disjoint?(%{type: base_type}, %{type: next_type}) do
    next_type in Map.get(@type_exclusions, base_type, [])
  end

  defp disjoint?(_base, _next), do: false

  # PCRE2 keeps no low characters for a class that lists only higher ones, so it doesn't see that a
  # negated one matches them all
  defp low_disjoint?(_narrow, %{lists_only_high?: true} = other, next) do
    Map.get(next, :optional?, false) or not other.negated?
  end

  defp low_disjoint?(narrow, %{low: %MapSet{} = low}, _next) do
    MapSet.disjoint?(narrow.low, low)
  end

  defp low_disjoint?(narrow, %{type: type} = other, _next) when type in ~c"DSWdsw" do
    not Enum.any?(narrow.low, &item_matches?(other, &1))
  end

  defp low_disjoint?(_narrow, _other, _next), do: false

  # Returns true when two items that PCRE2 takes for disjoint can share a character. Also true for some
  # pairs of properties that share none, which are rare or on the interpreter anyway.
  defp misjudged?(%{property: _left} = base, %{property: _right} = next, _newline) do
    # PCRE2 takes \P{L} and \P{N} for disjoint, and scripts that share characters
    base.property != :category or next.property != :category or
      (base.negated? and next.negated?)
  end

  # The check of a character leaves out the marks among the word characters
  defp misjudged?(%{property: :word, negated?: false}, next, _newline), do: next[:type] != ?z

  defp misjudged?(_base, %{property: :word, negated?: false}, _newline), do: true

  # PCRE2 doesn't check whether the newline option makes $ match before a NUL, or before a newline
  # that \S matches
  defp misjudged?(%{type: ?S}, %{type: type}, newline) when type in ~c"$Zm" do
    newline in [:any, :nul]
  end

  defp misjudged?(%{chars: chars, negated?: false}, %{type: type}, newline)
       when type in ~c"$Zm" do
    newline == :nul and 0 in chars
  end

  # PCRE2 takes [ab] and an optional [^\x{100}\x{200}] for disjoint, since it keeps no low characters
  # for a class that lists only higher ones
  defp misjudged?(%{narrow?: true}, %{lists_only_high?: true, negated?: true}, _newline), do: true

  defp misjudged?(%{lists_only_high?: true, negated?: true}, %{narrow?: true}, _newline), do: true

  defp misjudged?(%{type: base_type}, %{type: next_type}, _newline) do
    next_type in Map.get(@misjudged_types, base_type, [])
  end

  defp misjudged?(_base, _next, _newline), do: false

  # Follows the propposstab table in pcre2_auto_possess.c
  defp properties_disjoint?(%{property: :other}, _right), do: false

  defp properties_disjoint?(_left, %{property: :other}), do: false

  defp properties_disjoint?(%{property: :script} = left, %{property: :script} = right) do
    left.value == right.value != (left.negated? == right.negated?)
  end

  defp properties_disjoint?(%{property: :category} = left, %{property: :category} = right) do
    same_sign? = left.negated? == right.negated?

    case {left, right} do
      {%{value: <<_left>>}, %{value: <<_right>>}} ->
        left.value == right.value != same_sign?

      {%{value: <<general>>}, %{value: <<first, _second>>}} ->
        not right.negated? and first != general == same_sign?

      {%{value: <<first, _second>>}, %{value: <<general>>}} ->
        not left.negated? and first != general == same_sign?

      _both_particular ->
        left.value == right.value != same_sign?
    end
  end

  defp properties_disjoint?(%{property: property} = left, %{property: property} = right) do
    left.negated? != right.negated?
  end

  defp properties_disjoint?(%{property: :category} = category, special) do
    category_disjoint?(special, category)
  end

  defp properties_disjoint?(special, %{property: :category} = category) do
    category_disjoint?(special, category)
  end

  defp properties_disjoint?(left, right) do
    case Enum.sort([left.property, right.property]) do
      [:alphanumeric, :cased] ->
        left.negated? != right.negated?

      [first, second] ->
        :space in [first, second] and
          Enum.any?([first, second], &(&1 in [:alphanumeric, :cased, :word])) and
          not left.negated? and not right.negated?
    end
  end

  defp category_disjoint?(%{property: property} = special, %{negated?: false, value: value})
       when is_map_key(@special_property_categories, property) do
    {first, second, general, particular} = @special_property_categories[property]
    shared = if byte_size(value) == 1, do: general, else: particular

    outside? =
      String.first(value) not in [first, second] and
        (value != shared or special.negated?)

    outside? != special.negated?
  end

  defp category_disjoint?(_special, _category), do: false
end
