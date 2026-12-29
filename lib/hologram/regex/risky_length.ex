defmodule Hologram.Regex.RiskyLength do
  @moduledoc """
  Works out for a parsed pattern the length of the shortest text on which a match from one start could
  take more steps than PCRE2's default match limit.

  The browser's RegExp has no such limit, so on a text like that it can freeze the page. The client's
  engine then runs the pattern on the interpreter, which counts the steps.

  The length is an estimate from the pattern's choices, the places where the next character doesn't
  settle how to go on: how often to repeat `a` in `a+a`, or which branch to take in `a|ab`. When the
  rest of the pattern fails, each combination of them can be tried. In `(a+)+b` their number doubles
  with each character, in `a*a*a*b` it grows with the square of the length. A choice that nothing after
  it can fail doesn't count, since nobody comes back to it.

  A length that is too short only makes a match slower than it could be. One that is too long lets the
  browser's RegExp take more steps than the limit.

  WARNING: must give the same tree as the client's `putRiskyLength()` in `regex_risky_length.mjs`, so
  all the numbers are integers.
  """

  # The pattern is first converted to simpler nodes, see convert/2. Each has the items that its matches
  # can start with (:any for a check like \b), whether a match can start with what follows the node
  # (empty?), whether it can take no character (takes_nothing?), and whether it always matches at least
  # that. An end like $ takes no character, but it isn't empty, since it settles what can follow.
  #
  # An item is :any, for one that can match anything, or a map with:
  #
  #   * chars - the characters of a literal, or nil
  #   * description - what the item matches, for AutoPossessifier.item_matches?/2
  #   * end? - whether it's an end like $, which matches only before a newline or nothing
  #   * samples - the sample characters that it matches
  #   * wide? - whether it can match many characters past the samples

  alias Hologram.Regex.AutoPossessifier
  alias Hologram.Regex.CrlfStarts

  @end_types ~c"$Zmz"

  @low_code_points Enum.to_list(0..0xFF)

  # When the branches of an alternation can start with more items than this in all, each branch counts as
  # one that can start like an earlier one, since comparing them would take too long. An empty branch
  # counts as one item. A length that comes out too short because of it only makes a match slower.
  @max_branch_starts 2_000

  # A length above this one is left out. A single unlimited repeat has about as many ways as the text
  # has characters, so it would count as risky from about twice this length, far below the match limit.
  @max_length 500_000

  # The match limit is 10 million, but a pattern takes more than one step for each way to match.
  # Each product stops here, so this value also stands for an unlimited number.
  @max_ways 1_000_000

  @newlines [?\n, ?\v, ?\f, ?\r, 0x85, 0x2028, 0x2029]

  # The characters that the dot doesn't match, by the newline option. With CR LF it checks for the pair.
  @newlines_by_option %{
    any: @newlines,
    anycrlf: [?\n, ?\r],
    cr: [?\r],
    crlf: [],
    lf: [?\n],
    nul: [0]
  }

  @no_cost %{
    choices: 0,
    degree: 0,
    empty_ways: 1,
    peak_degree: 0,
    peak_empty_ways: 1,
    peak_ways: 1,
    walk?: false,
    ways: 1
  }

  # The types of items that match no characters past the samples, or only a few.
  @narrow_types ~c"Rdhsvw"

  # The sample characters by whether the pattern is a Unicode one: the low characters, and then also
  # the ones past them that \h and \v match.
  @samples %{
    false: @low_code_points,
    true:
      @low_code_points ++
        Enum.filter(0x100..0x3000, fn code_point ->
          Enum.any?(~c"hv", &AutoPossessifier.item_matches?(%{type: &1}, code_point))
        end)
  }

  # Looking up the characters of a type takes long.
  @type_samples for {unicode?, samples} <- @samples,
                    type <- ~c"DHRSVWXadhsvw",
                    into: %{},
                    do:
                      {{type, unicode?},
                       samples
                       |> Enum.filter(&AutoPossessifier.item_matches?(%{type: type}, &1))
                       |> MapSet.new()}

  @doc """
  Returns the given tree, with a start option in front that has the number of characters from which on
  the pattern is risky, when there's such a number.

  No verb has the option's name, which is the setting that the engine reads it into. Reads the
  `:caseless`, `:dotall`, `:multiline` and `:ungreedy` options and ignores the others. The newline, ucp
  and unicode settings are the ones in effect, after the pattern's start options. The tree has to be the
  one after `AutoPossessifier`, since a possessive repeat isn't a choice.
  """
  @spec put(tuple, list, %{newline: atom, ucp: boolean, unicode: boolean}) :: tuple
  def put(ast, opts, settings) do
    options =
      opts
      |> AutoPossessifier.initial_options(settings)
      |> Map.put(:newline, settings.newline)

    {pattern, _options} = convert(ast, options)
    cost = pattern_cost(pattern)

    if risky?(cost, @max_length) do
      # It starts below 0, since even an empty text can be risky
      length = shortest_risky_length(cost, -1, @max_length)

      {:concatenation, [{:start_option, "riskyLength", length} | CrlfStarts.list_items(ast)]}
    else
      ast
    end
  end

  # ---- Conversion ----

  defp alternation(branches) do
    %{
      always_matches?: Enum.any?(branches, & &1.always_matches?),
      branches: branches,
      empty?: Enum.any?(branches, & &1.empty?),
      kind: :alternation,
      starts: Enum.flat_map(branches, & &1.starts),
      takes_nothing?: Enum.any?(branches, & &1.takes_nothing?)
    }
  end

  defp atomic(content) do
    %{
      always_matches?: content.always_matches?,
      content: content,
      empty?: content.empty?,
      kind: :atomic,
      starts: content.starts,
      takes_nothing?: content.takes_nothing?
    }
  end

  # An item that takes one character, or more when long? is true.
  defp character(item, long?) do
    %{
      always_matches?: false,
      empty?: false,
      item: item,
      kind: :character,
      long?: long?,
      starts: [item],
      takes_nothing?: match?(%{end?: true}, item)
    }
  end

  # A check that takes no character. What comes next doesn't tell whether it fails, so it starts with
  # :any.
  defp check(always_matches? \\ false) do
    %{sequence([]) | always_matches?: always_matches?, starts: [:any]}
  end

  # Returns the converted node along with the options in effect after it, since an option setting in a
  # branch also applies to the branches after it.
  defp convert({:alternation, branches}, options) do
    {converted_branches, options} = Enum.map_reduce(branches, options, &convert/2)

    {alternation(converted_branches), options}
  end

  defp convert({:anchor, _kind} = node, options) do
    case AutoPossessifier.describe_item(node, options) do
      nil -> {check(), options}
      description -> {character(item(description, options), false), options}
    end
  end

  defp convert({:atomic_group, content}, options) do
    {atomic(convert_group(content, options)), options}
  end

  # It can start with anything
  defp convert({:backreference, _number, _name}, options),
    do: {reference(:backreference), options}

  defp convert({:concatenation, items}, options) do
    {converted_items, options} = Enum.map_reduce(items, options, &convert/2)

    {sequence(converted_items), options}
  end

  defp convert({:conditional, condition, yes, no}, options) do
    converted_condition =
      case condition do
        {:assertion_condition, assertion} -> convert_group(assertion, options)
        _condition -> check(true)
      end

    branches = convert_group({:alternation, [yes, no || {:concatenation, []}]}, options)

    # When the branch that the condition picks fails, the other one isn't tried
    always_matches? = Enum.all?(branches.branches, & &1.always_matches?)

    {sequence([converted_condition, %{branches | always_matches?: always_matches?}]), options}
  end

  defp convert({:lookaround, _direction, _negated?, atomic?, content, _lengths}, options) do
    converted_content = convert_group(content, options)

    # A match can come back to the choices of one that isn't atomic
    checked_content =
      if atomic?, do: atomic(converted_content), else: sequence([converted_content, check()])

    node = %{
      always_matches?: false,
      content: checked_content,
      empty?: true,
      kind: :lookaround,
      starts: [:any],
      takes_nothing?: true
    }

    {node, options}
  end

  # AutoPossessifier doesn't look past it, so a repeat before it still tries each place to stop
  defp convert({:match_start_reset}, options), do: {check(true), options}

  defp convert({:option_group, reset?, set, unset, content}, options) do
    setting = {:option_setting, reset?, set, unset}
    inner_options = AutoPossessifier.apply_option_setting(options, setting)

    {convert_group(content, inner_options), options}
  end

  defp convert({:option_setting, _reset?, _set, _unset} = node, options) do
    {sequence([]), AutoPossessifier.apply_option_setting(options, node)}
  end

  defp convert({:quantifier, _min, 0, _mode, _item}, options), do: {sequence([]), options}

  defp convert({:quantifier, min, max, mode, item}, options) do
    content = convert_group(item, options)

    repeat = %{
      always_matches?: min == 0 or content.always_matches?,
      content: content,
      empty?: min == 0 or content.empty?,
      group?: CrlfStarts.group?(item) and content.kind != :subroutine,
      kind: :repeat,
      # The ungreedy option swaps the meaning of greedy and lazy
      lazy?: mode == if(options.flags.ungreedy, do: "greedy", else: "lazy"),
      max: max,
      min: min,
      possessive?: mode == "possessive",
      starts: content.starts,
      takes_nothing?: min == 0 or content.takes_nothing?
    }

    {repeat, options}
  end

  # The check of the scripts comes at the end
  defp convert({:script_run, atomic?, content}, options) do
    converted_content = convert_group(content, options)
    run = if atomic?, do: atomic(converted_content), else: converted_content

    {sequence([run, check()]), options}
  end

  defp convert({:start_option, _name, _value}, options), do: {sequence([]), options}

  defp convert({:subroutine, _number, _name}, options), do: {reference(:subroutine), options}

  defp convert({:verb, _verb, _name}, options), do: {check(), options}

  defp convert(node, options) do
    if CrlfStarts.group?(node) do
      content = elem(node, tuple_size(node) - 1)

      {convert_group(content, options), options}
    else
      long? = elem(node, 0) in [:grapheme_cluster, :newline_sequence, :single_byte]
      description = AutoPossessifier.describe_item(node, options)

      {character(item(description, options), long?), options}
    end
  end

  # An option setting in a group applies only to the rest of the group.
  defp convert_group(content, options) do
    {converted_content, _options} = convert(content, options)

    converted_content
  end

  defp reference(kind) do
    %{always_matches?: false, empty?: true, kind: kind, starts: [:any], takes_nothing?: true}
  end

  defp sequence(items) do
    %{
      always_matches?: Enum.all?(items, & &1.always_matches?),
      empty?: Enum.all?(items, & &1.empty?),
      items: items,
      kind: :sequence,
      starts: List.foldr(items, [], &starts_before/2),
      takes_nothing?: Enum.all?(items, & &1.takes_nothing?)
    }
  end

  # ---- Items ----

  defp item(nil, _options), do: :any

  defp item(%{type: type}, options) when type in @end_types do
    newlines = if type == ?z, do: [], else: @newlines ++ @newlines_by_option[options.newline]

    %{chars: nil, description: nil, end?: true, samples: MapSet.new(newlines), wide?: false}
  end

  defp item(%{type: ?.}, options) do
    newlines = @newlines_by_option[options.newline]

    item(%{matches: &(&1 not in newlines)}, options)
  end

  defp item(%{chars: chars, negated?: false} = description, _options) do
    %{
      chars: chars,
      description: description,
      end?: false,
      samples: MapSet.new(chars),
      wide?: false
    }
  end

  defp item(description, %{unicode?: unicode?}) do
    narrow? = description[:narrow?] == true or description[:type] in @narrow_types

    %{
      chars: nil,
      description: description,
      end?: false,
      samples: samples(description, unicode?),
      wide?: unicode? and not narrow?
    }
  end

  defp samples(%{type: type}, unicode?), do: @type_samples[{type, unicode?}]

  defp samples(description, unicode?) do
    @samples[unicode?]
    |> Enum.filter(&AutoPossessifier.item_matches?(description, &1))
    |> MapSet.new()
  end

  # AutoPossessifier's own check won't do. It copies PCRE2, which takes \R and \s for disjoint, but not
  # the dot and \n.
  defp share_character?(item_1, item_2) when :any in [item_1, item_2], do: true

  defp share_character?(%{end?: true}, %{end?: true}), do: false

  defp share_character?(%{wide?: true}, %{wide?: true}), do: true

  # A literal's character doesn't have to be a sample
  defp share_character?(%{chars: [_char | _variants] = chars}, %{end?: false} = item) do
    Enum.any?(chars, &AutoPossessifier.item_matches?(item.description, &1))
  end

  defp share_character?(%{end?: false} = item, %{chars: [_char | _variants]} = literal) do
    share_character?(literal, item)
  end

  defp share_character?(item_1, item_2) do
    not MapSet.disjoint?(item_1.samples, item_2.samples)
  end

  defp share_start?(items_1, items_2) do
    Enum.any?(items_1, fn item_1 -> Enum.any?(items_2, &share_character?(item_1, &1)) end)
  end

  # Returns what the node and the rest after it can start with, where next is what the rest can.
  defp starts_before(%{empty?: true, starts: starts}, next), do: starts ++ next

  defp starts_before(%{starts: starts}, _next), do: starts

  # ---- Cost ----

  # The number of ways to match n characters is estimated as ways * C(n + degree, degree), where ways
  # counts as empty_ways * (choices + 1)^n at most: the ways that there are already on an empty text,
  # like the two of a?|b?, and one choice for each character. When a round of a repeat takes
  # characters and also has ways on an empty text, its choices count those too. A cost has the ways,
  # the empty ones and the degree for what comes after the node, which can come back to all the
  # choices in it, and as peak_ways, peak_empty_ways and peak_degree their largest values anywhere in
  # the node, since an atomic group drops its choices at its end. It also has the number of choices,
  # and whether an unlimited repeat walks over the text again after a choice.
  #
  # The scope has what can follow the node, whether nothing after the node can fail, whether a choice
  # comes before it, whether what follows leaves a repeat only one place to stop, and the choices of a
  # call and its ways on an empty text.
  defp cost(%{branches: branches, kind: :alternation}, scope) do
    clash_count = if scope.tail?, do: 0, else: count_clashing_branches(branches, scope.next)

    choice_cost =
      if clash_count > 0 do
        empty_count = Enum.count(branches, & &1.takes_nothing?)

        choice_cost(clash_count + 1, max(1, min(empty_count, clash_count + 1)))
      else
        @no_cost
      end

    branch_scope = %{scope | after_choice?: scope.after_choice? or clash_count > 0}

    branches
    |> Enum.map(&cost(&1, branch_scope))
    |> Enum.reduce(&largest_cost/2)
    |> then(&cost_in_row(choice_cost, &1))
  end

  defp cost(%{content: content, kind: :atomic}, scope) do
    drop_choices(cost(content, %{scope | next: [], tail?: true}))
  end

  defp cost(%{content: content, kind: :lookaround}, scope), do: cost(content, scope)

  defp cost(%{kind: :repeat} = repeat, scope) do
    content_cost =
      repeat.content
      |> cost(repeated_scope(repeat, scope))
      |> repeat_cost(repeat)

    walk? = content_cost.walk? or walks_again?(repeat, scope)

    cond do
      choice?(repeat, scope) ->
        option_count = repeat.max && repeat.max - repeat.min + 1

        # On an empty text an unlimited repeat only has the choice to take an empty round
        empty_way_count = if repeat.content.takes_nothing?, do: option_count || 2, else: 1

        cost_in_row(content_cost, choice_cost(option_count, empty_way_count))

      repeat.possessive? ->
        drop_choices(%{content_cost | walk?: walk?})

      true ->
        %{content_cost | walk?: walk?}
    end
  end

  defp cost(%{items: items, kind: :sequence}, scope) do
    items
    |> list_with_scopes(scope)
    |> sequence_cost(@no_cost)
  end

  # The call can go round any number of times
  defp cost(%{kind: :subroutine}, scope) do
    %{
      @no_cost
      | choices: scope.call_choices,
        empty_ways: scope.call_empty_ways,
        peak_empty_ways: scope.call_empty_ways,
        peak_ways: @max_ways,
        ways: @max_ways
    }
  end

  defp cost(_node, _scope), do: @no_cost

  # Returns the cost of one node after another.
  defp cost_in_row(cost_1, cost_2) do
    %{
      choices: cost_1.choices + cost_2.choices,
      degree: cost_1.degree + cost_2.degree,
      empty_ways: multiply(cost_1.empty_ways, cost_2.empty_ways),
      peak_degree: max(cost_1.peak_degree, cost_1.degree + cost_2.peak_degree),
      peak_empty_ways:
        max(cost_1.peak_empty_ways, multiply(cost_1.empty_ways, cost_2.peak_empty_ways)),
      peak_ways: max(cost_1.peak_ways, multiply(cost_1.ways, cost_2.peak_ways)),
      walk?: cost_1.walk? or cost_2.walk?,
      ways: multiply(cost_1.ways, cost_2.ways)
    }
  end

  # A round that can match nothing is a choice whatever comes next, since taking it and leaving it out
  # both go on from the same place.
  defp choice?(%{possessive?: true}, _scope), do: false

  defp choice?(%{max: count, min: count}, _scope), do: false

  defp choice?(%{content: content}, scope) do
    not scope.tail? and not scope.one_stop? and
      (content.takes_nothing? or share_start?(content.starts, scope.next))
  end

  # The option count is nil for an unlimited repeat.
  defp choice_cost(option_count, empty_way_count) do
    empty_ways = min(empty_way_count, @max_ways)
    empty_cost = %{@no_cost | empty_ways: empty_ways, peak_empty_ways: empty_ways}

    if option_count do
      ways = min(option_count, @max_ways)

      %{empty_cost | choices: option_count - 1, peak_ways: ways, ways: ways}
    else
      %{
        empty_cost
        | choices: 1,
          degree: 1,
          peak_degree: 1,
          peak_ways: empty_ways,
          ways: empty_ways
      }
    end
  end

  defp count_clashes(branches, next) do
    {count, _earlier} =
      Enum.reduce(branches, {0, []}, fn branch, {count, earlier} ->
        starts = starts_before(branch, next)
        {characters, _whole?} = leading_characters(branch)

        clashes? =
          Enum.any?(earlier, fn {earlier_branch, earlier_starts, earlier_characters} ->
            (branch.takes_nothing? and earlier_branch.takes_nothing?) or
              (share_start?(starts, earlier_starts) and
                 not told_apart?(characters, earlier_characters))
          end)

        {if(clashes?, do: count + 1, else: count), [{branch, starts, characters} | earlier]}
      end)

    count
  end

  # Returns the number of branches that can start like an earlier one. Two that can match nothing
  # always do, since both go on from the same place, whatever comes next.
  defp count_clashing_branches(branches, next) do
    start_count = Enum.sum_by(branches, &max(1, length(&1.starts)))

    if start_count > @max_branch_starts,
      do: length(branches) - 1,
      else: count_clashes(branches, next)
  end

  # Nobody comes back to the choices of an atomic part once it's matched.
  defp drop_choices(cost), do: %{cost | degree: 0, empty_ways: 1, ways: 1}

  # Of the branches of an alternation only one is taken at a time.
  defp largest_cost(cost_1, cost_2) do
    %{
      choices: cost_1.choices + cost_2.choices,
      degree: max(cost_1.degree, cost_2.degree),
      empty_ways: max(cost_1.empty_ways, cost_2.empty_ways),
      peak_degree: max(cost_1.peak_degree, cost_2.peak_degree),
      peak_empty_ways: max(cost_1.peak_empty_ways, cost_2.peak_empty_ways),
      peak_ways: max(cost_1.peak_ways, cost_2.peak_ways),
      walk?: cost_1.walk? or cost_2.walk?,
      ways: max(cost_1.ways, cost_2.ways)
    }
  end

  # Returns the items for the single characters that every match of the node starts with, and whether
  # they are the whole match. Ends and lookarounds take no character, so they're left out.
  defp leading_characters(%{kind: :lookaround}), do: {[], true}

  defp leading_characters(%{item: %{end?: true}, kind: :character}), do: {[], true}

  defp leading_characters(%{item: item, kind: :character, long?: long?}), do: {[item], not long?}

  defp leading_characters(%{items: items, kind: :sequence}) do
    {parts, whole?} =
      Enum.reduce_while(items, {[], true}, fn item, {parts, true} ->
        {part, whole?} = leading_characters(item)

        {if(whole?, do: :cont, else: :halt), {[part | parts], whole?}}
      end)

    characters =
      parts
      |> Enum.reverse()
      |> Enum.concat()

    {characters, whole?}
  end

  defp leading_characters(_node), do: {[], false}

  # Returns the items of a sequence, each with its scope.
  defp list_with_scopes(items, scope) do
    {items_with_scopes, _scope} =
      List.foldr(items, {[], scope}, fn item, {following, item_scope} ->
        previous_scope = %{
          item_scope
          | next: starts_before(item, item_scope.next),
            tail?: item_scope.tail? and item.always_matches?
        }

        scope_with_stops = %{item_scope | one_stop?: one_stop?(item, following)}

        {[{item, scope_with_stops} | following], previous_scope}
      end)

    items_with_scopes
  end

  defp multiply(number_1, number_2), do: min(number_1 * number_2, @max_ways)

  # Returns true for a repeat of a single character that has fixed characters after it and then
  # something that neither they nor the repeat match, like \w+@\w. So however many characters the repeat
  # gives back, it finds only one place to go on from.
  defp one_stop?(%{content: %{item: item, kind: :character}, kind: :repeat}, following) do
    fixed =
      Enum.take_while(following, fn {node, _scope} ->
        match?(%{item: %{end?: false}, kind: :character, long?: false}, node)
      end)

    case List.last(fixed) do
      nil ->
        false

      {_node, %{next: next}} ->
        characters = [item | Enum.map(fixed, fn {node, _scope} -> node.item end)]

        next != [] and not share_start?(characters, next)
    end
  end

  defp one_stop?(_node, _following), do: false

  defp pattern_cost(pattern) do
    scope = %{
      after_choice?: false,
      call_choices: 1,
      call_empty_ways: 1,
      next: [],
      one_stop?: false,
      tail?: true
    }

    case cost(pattern, scope) do
      # A pattern with a call has the highest ways. The call can go through any of the choices and the
      # ways on an empty text again, and only now it's known how many there are.
      %{choices: choices, peak_empty_ways: empty_ways, peak_ways: @max_ways} ->
        cost(pattern, %{scope | call_choices: max(1, choices), call_empty_ways: empty_ways})

      cost ->
        cost
    end
  end

  defp power(base, exponent), do: power(base, exponent, 1)

  defp power(_base, 0, product), do: product

  defp power(1, _exponent, product), do: product

  defp power(_base, _exponent, @max_ways), do: @max_ways

  defp power(base, exponent, product), do: power(base, exponent - 1, multiply(product, base))

  # Returns the cost of a repeat that isn't a choice itself, from the cost of what it repeats.
  defp repeat_cost(%{peak_degree: 0, peak_ways: 1} = cost, _repeat), do: cost

  defp repeat_cost(%{degree: 0, ways: 1} = cost, _repeat), do: cost

  # The rounds up to the minimum are the only ones that go on after matching nothing
  defp repeat_cost(cost, %{max: nil} = repeat) do
    required_cost = repeat_cost(cost, %{repeat | max: max(repeat.min, 1)})

    %{
      required_cost
      | choices: round_choices(required_cost.choices, cost.empty_ways),
        peak_ways: @max_ways,
        ways: @max_ways
    }
  end

  defp repeat_cost(cost, %{content: content, max: max}) do
    previous_degree = multiply(cost.degree, max - 1)
    previous_ways = power(cost.ways, max - 1)

    ways = multiply(previous_ways, cost.ways)

    cost =
      cond do
        max == 1 ->
          cost

        # Rounds that can match nothing all have their choices on any text, however short
        content.takes_nothing? ->
          previous_empty_ways = power(cost.empty_ways, max - 1)

          %{
            cost
            | choices: multiply(cost.choices, max),
              empty_ways: multiply(previous_empty_ways, cost.empty_ways),
              peak_empty_ways: multiply(previous_empty_ways, cost.peak_empty_ways)
          }

        true ->
          %{cost | choices: round_choices(cost.choices, cost.empty_ways)}
      end

    %{
      cost
      | degree: multiply(cost.degree, max),
        peak_degree: previous_degree + cost.peak_degree,
        peak_ways: multiply(previous_ways, cost.peak_ways),
        ways: ways
    }
  end

  # What follows a round of a repeat is another round or what comes after the repeat. With a minimum
  # below 2, a failed round after the first one just ends the repeat.
  defp repeated_scope(%{content: content} = repeat, scope) do
    next =
      cond do
        repeat.max == 1 -> scope.next
        repeat.possessive? -> content.starts
        true -> content.starts ++ scope.next
      end

    %{
      scope
      | next: next,
        one_stop?: false,
        tail?: (scope.tail? or repeat.possessive?) and repeat.min < 2
    }
  end

  # Returns the number of choices for each character in a repeat whose rounds take characters. Each of
  # them can start another round, which has all the ways on an empty text again.
  defp round_choices(choices, empty_ways), do: multiply(choices + 1, empty_ways) - 1

  defp sequence_cost([], cost), do: cost

  defp sequence_cost([{item, scope} | rest], cost) do
    after_choice? = scope.after_choice? or cost.degree > 0 or cost.ways > 1

    sequence_cost(rest, cost_in_row(cost, cost(item, %{scope | after_choice?: after_choice?})))
  end

  # Returns true when the two branches have different characters at some position.
  defp told_apart?(characters_1, characters_2) do
    characters_1
    |> Enum.zip(characters_2)
    |> Enum.any?(fn {item_1, item_2} -> not share_character?(item_1, item_2) end)
  end

  # Returns true for an unlimited repeat that goes over the text again for each way to make the choices
  # before it.
  defp walks_again?(repeat, scope) do
    repeat.max == nil and scope.after_choice? and (repeat.lazy? or repeat.group?)
  end

  # ---- Length ----

  # Returns the number of combinations C(length + degree, degree).
  defp combinations(length, degree) do
    {small, large} = Enum.min_max([length, degree])

    Enum.reduce_while(1..small//1, 1, fn index, count ->
      new_count = div(count * (large + index), index)

      {if(new_count < @max_ways, do: :cont, else: :halt), new_count}
    end)
  end

  defp risky?(cost, length) do
    degree = if cost.walk?, do: cost.peak_degree + 1, else: cost.peak_degree

    choice_ways = power(cost.choices + 1, length)

    ways =
      cost.peak_empty_ways
      |> multiply(choice_ways)
      |> min(cost.peak_ways)

    ways * combinations(length, degree) >= @max_ways
  end

  # Bisects between a length that isn't risky and one that is.
  defp shortest_risky_length(_cost, safe_length, risky_length)
       when risky_length - safe_length == 1 do
    risky_length
  end

  defp shortest_risky_length(cost, safe_length, risky_length) do
    length = div(safe_length + risky_length, 2)

    if risky?(cost, length),
      do: shortest_risky_length(cost, safe_length, length),
      else: shortest_risky_length(cost, length, risky_length)
  end
end
