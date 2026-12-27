defmodule Hologram.Query.Expression do
  @moduledoc false

  # Lowers what a query stage was written with to the data form Hologram.Query.Stage takes. Inside
  # a query a bare name is something the entity declares, and anything from the surrounding Elixir
  # code is pinned with ^ - so the lowering reads names as names and passes a pinned expression
  # through as the caller's code, evaluated where the stage is called. Literals need nothing.
  #
  # It runs at expansion, before the queried entity is known (a stage may be called on a query
  # held in a variable), so it judges the spelling only. Whether a name is declared, and whether a
  # value suits it, stays with the stage, which judges the data it is given.

  alias Hologram.Query.Stage
  alias Hologram.Query.Words

  @comparison_operators [:!=, :<, :<=, :==, :>, :>=]

  # What a predicate lowering says, for a policy condition and for a filter. A condition judges one
  # row and may name the acting user, a filter queries rows and takes keyword equalities - the rest
  # of the vocabulary is shared, so the two lowerings are one, told apart by these.
  @condition_names %{
    bindings: [],
    kind: :condition,
    new_row: false,
    operand: "a literal, an attribute, a path, user_id() or a pinned expression",
    row: "the entity",
    runtime: "a condition built at runtime goes whole into when: ^predicates",
    shapes:
      "a comparison (==, !=, <, <=, >, >=, in, not in), a search (starts_with, contains), logged_in(), comparisons joined with and, alternatives joined with or, a quantifier over a relationship's rows (any, none, all), or a pinned list of predicates",
    subject: "a condition",
    user_value: "user_id()"
  }

  # The bindings are the rows the quantifiers around a condition bound, nearest first - none at the
  # top of a filter or a policy condition, so their count is how deep the condition is nested.
  @filter_names %{
    bindings: [],
    kind: :filter,
    new_row: false,
    operand: "a literal, an attribute, a path or a pinned expression",
    row: "the queried entity",
    runtime: "a filter built at runtime goes whole into filter(^predicates)",
    shapes:
      "a comparison (==, !=, <, <=, >, >=, in, not in), a search (starts_with, contains), comparisons joined with and, alternatives joined with or, a quantifier over a relationship's rows (any, none, all), a keyword list of equalities, or a pinned list of predicates",
    subject: "a filter",
    user_value: "^user_id"
  }

  @inclusion_names %{stage: "include", names: "a relationship", spelled: "a bare name or a path"}

  @keyword_value_description "a keyword predicate value is a literal or a pinned expression"

  @ordering_names %{stage: "sort", names: "an attribute", spelled: "a bare name"}

  # The meta key marking a bare name the surrounding code reads a value through, though no variable
  # holds it where the query macros expand - see mark_pinnable/1.
  @pinnable_key :hologram_pinnable

  # The condition words asking about the row a change leads to, and the functions of the same
  # meaning they're likely written as.
  @new_row_words [:can, :has_role]

  @new_row_functions %{
    can?: {:can, "can(:update, new(project))"},
    has_role?: {:has_role, "has_role(:member, new(project))"}
  }

  @quantifiers [:all, :any, :none]

  @range_operators [:.., :..//]

  @search_operators [:contains, :starts_with]

  # The operators that compare a field with itself true wherever the field is set - an ordering
  # comparison taking equality, and a search, which a string passes against itself.
  @set_field_operators [:<=, :>=, :contains, :starts_with]

  # Elixir's own string functions a search is likely written as - refused with the operator that
  # says it, since they compare bytes and the operator ignores case and accents by default.
  @string_functions %{contains?: :contains, starts_with?: :starts_with}

  @doc """
  Lowers the bound argument of `take/2` or `skip/2`, named by the given stage, to what the
  stage function takes: an integer literal, or the pinned expression itself.

  Raises Hologram.CompileError, located at the argument, on anything else.
  """
  @spec bound(Macro.t(), atom, Macro.Env.t()) :: Macro.t()
  def bound({:^, _meta, [expr]}, _stage, _env), do: expr

  def bound(ast, stage, env) do
    if integer_literal?(ast) do
      ast
    else
      compile_error!(
        "#{stage} takes an integer or a pinned expression, got: #{Macro.to_string(ast)}#{pin_suffix(ast)}",
        ast,
        env
      )
    end
  end

  @doc false
  @spec compile_error!(String.t(), Macro.t(), Macro.Env.t()) :: no_return
  def compile_error!(message, ast, env) do
    raise Hologram.CompileError, message: message, file: env.file, line: line(ast, env)
  end

  @doc """
  Lowers the `when:` condition of an `allow` line to the AST of what
  `Hologram.Query.Stage.predicate_triples!/2` takes: a keyword list of attribute names and operator
  tuples, or the pinned expression itself.

  Accepts a pinned expression (`^predicates`), a comparison of a bare attribute name or a path with
  a literal, another bare attribute name, a path, `user_id()` or a pinned value (`==`, `!=`, `<`,
  `<=`, `>`, `>=`), membership in a list literal, a range literal or a pinned expression (`in`),
  negated membership in a list literal or a pinned expression (`not in`), comparisons and
  memberships joined with `and`, and alternatives joined with `or`, `and` binding tighter and
  parentheses grouping. A chain of `or`s lowers to one `{:or, alternatives}` entry, each
  alternative the keyword list its side lowers to. `user_id()` lowers to the actor sentinel,
  `{:actor}`, and a bare name on the right side of a comparison to an attribute operand,
  `{:attribute, name}` - another attribute of the same row. A path - a dot chain through
  relationships to an attribute of the row at its end, `project.archived` - lowers to the list of
  its names, `[:project, :archived]`, as a predicate's key on the left side and inside an attribute
  operand on the right. A search - `starts_with(name, term)` or `contains(name, term)`, its term
  an operand like a comparison's, optionally with `mode: :exact` - lowers to a
  `{name, {operator, term}}` entry for the default loose match and to a
  `{name, {operator, term, mode: :exact}}` entry for an exact one, the operator `:starts_with` or
  `:contains`. A quantifier - `any`, `none` or `all` over a relationship's rows - lowers as it does
  in a filter (see `predicates/2`), and its condition may name `user_id()` too. `logged_in()` -
  whether the rule is checked for a user - lowers to `{:logged_in}`, an entry of its own standing
  where a pair does: alone, as a side of `and`, in an alternative and in a quantifier's condition.

  With `new_row?` true, for an update line, `new(name)` reads the name on the row after the change,
  which the data form holds one level above the rule's own row: `{:outer, levels, name}`, levels
  being one more than the quantifiers around it. `new(project.archived)` and `new(project).archived`
  are one path, and either stands wherever a name or a quantifier's source does.

  Raises Hologram.CompileError, located at the offending node, on `new()` without `new_row?`, on
  `new()` around anything but a name or a path of the rule's own row, on a keyword list (naming the
  expression to write when it holds equalities only), on a pinned list as one side of `and` or
  `or`, on a quantifier refused as a filter refuses it, on a comparison or a search reading the
  same attribute of the same row on both sides (naming what it always answers, and the pin when
  its right side starts at a variable of the surrounding code), on a pinned name or path on the
  right side of a comparison or a search whose first name no variable of the surrounding code holds
  (naming the field it reads without the pin, and `user_id()` for `^user_id`), on a search with
  an option other than `mode: :loose` or `mode: :exact` or with a pinned option, on
  `String.starts_with?/2` and `String.contains?/2` (naming the search operator), on `logged_in`
  with arguments or without parentheses, on `logged_in?()`, on a comparison with `logged_in()` on
  either side, on `user_id() != nil` and `nil != user_id()` (naming `logged_in()`), and on anything
  else.
  """
  @spec condition(Macro.t(), Macro.Env.t(), boolean) :: Macro.t()
  def condition(ast, env, new_row? \\ false) do
    lower_condition(ast, env, new_row?)
  rescue
    error in Hologram.CompileError ->
      reraise Words.add_backfill_only_hint(error, ast), __STACKTRACE__
  end

  @doc """
  Returns the hints `Hologram.Query.Stage.predicate_triples!/3` can add to its refusal of a name
  the given `when:` condition wrote - what `predicate_hints/2` returns for a filter's predicates.
  Takes a condition `condition/3` lowered without raising.
  """
  @spec condition_hints(Macro.t(), Macro.Env.t()) :: list(Hologram.Query.Stage.name_hint())
  def condition_hints(ast, env), do: predicate_hints(ast, env)

  @doc """
  Returns the relationships a bare name or a path names, in order - nil for anything else.

  A path is a dot chain with no parentheses over a bare name, so a call (`tasks.owner()`,
  `Foo.bar`) is not one, and neither is a chain over `__MODULE__` or another special form, which
  names the surrounding code rather than the entity.
  """
  @spec hops(Macro.t()) :: list(atom) | nil
  def hops(ast) do
    case reversed_hops(ast) do
      nil -> nil
      reversed -> Enum.reverse(reversed)
    end
  end

  @doc """
  Lowers the spec argument of `include/2` to the AST of what `Hologram.Query.Stage.include/2`
  takes: a relationship name, or a shape list of names and `{name, nested_spec}` pairs.

  A relationship is a bare name (`owner`) and a nested one a path (`tasks.owner`), lowering to
  `:owner` and `[tasks: [:owner]]`. A list holds names, paths, pinned elements and keyword entries
  pairing a relationship with a pinned nested spec (`[owner, tasks.owner, project: ^nested]`).
  Paths sharing a first hop merge in the order they first appear, so `[tasks.owner, tasks.project]`
  lowers to `[tasks: [:owner, :project]]`, and a bare name beside a path through it is absorbed by
  the path. A pinned spec passes through.

  Raises Hologram.CompileError, located at the offending node, on an atom where a bare name goes
  (naming the bare spelling), on a pinned name or path - the spec, an element or a keyword entry's
  nested spec - whose first name no variable of the surrounding code holds (naming the spelling
  without the pin), on a keyword entry nesting a name or a list (naming the path), on any other
  unpinned keyword entry (naming the derived field that narrows a set), and on anything else.
  """
  @spec inclusion(Macro.t(), Macro.Env.t()) :: Macro.t()
  def inclusion({:^, _meta, [_expr]} = ast, env), do: pinned_include!(ast, env)

  def inclusion(list, env) when is_list(list) do
    list
    |> Enum.map(&include_element!(&1, env))
    |> merge_includes()
  end

  def inclusion(ast, env) do
    case include_element!(ast, env) do
      {:path, [name]} -> name
      element -> merge_includes([element])
    end
  end

  @doc """
  Returns the hints `Hologram.Query.Stage.include/3` can add to its refusal of a name the given
  `include/2` spec wrote: for a bare name the surrounding code holds a variable of, alone or as an
  element of a list, the pin it most likely forgot. Takes a spec `inclusion/2` lowered without
  raising.

  A path gets none - a relationship chosen at runtime is one name - and neither does a bare name a
  path in the same list starts at, nor a derived field's argument, which pinned is a field of the
  row, which an include can't name.
  """
  @spec inclusion_hints(Macro.t(), Macro.Env.t()) :: list(Hologram.Query.Stage.name_hint())
  def inclusion_hints({:^, _meta, [_expr]}, _env), do: []

  # A bare name a path in the list starts at merges into that path, which would still name it once
  # pinned, so the pin would fix nothing.
  def inclusion_hints(list, env) when is_list(list) do
    path_roots =
      list
      |> Enum.map(&hops/1)
      |> Enum.flat_map(fn
        [root, _next | _rest] -> [root]
        _hops -> []
      end)

    list
    |> Enum.reject(&(bare_name?(&1) and elem(&1, 0) in path_roots))
    |> Enum.flat_map(&include_name_hints(&1, env))
  end

  def inclusion_hints(ast, env), do: include_name_hints(ast, env)

  @doc """
  Marks the given bare name as one the surrounding code reads a value through, though no variable
  holds it where the query macros expand - a derived field's argument, which its query pins to read
  the row's field. A refusal that names a forgotten pin on a variable names it on a marked name too.
  Takes a bare name only.
  """
  @spec mark_pinnable(Macro.t()) :: Macro.t()
  def mark_pinnable({name, meta, context}) when is_atom(name) and is_atom(context) do
    {name, Keyword.put(meta, @pinnable_key, true), context}
  end

  @doc """
  Lowers an argument naming entity vocabulary to the name: a bare name lowers to its atom and a
  pinned expression to the expression. The given map holds the stage, what it names and how a name
  is spelled there, for the messages.

  Raises Hologram.CompileError, located at the argument, on an atom where a bare name goes (naming
  the bare spelling), on a pinned bare name no variable of the surrounding code holds (naming the
  bare spelling) and on anything else.
  """
  @spec name!(Macro.t(), map, Macro.Env.t()) :: Macro.t()
  def name!({:^, _meta, [_expr]} = ast, names, env), do: pinned_name!(ast, names, env)

  def name!({name, _meta, context}, _names, _env) when is_atom(name) and is_atom(context),
    do: name

  def name!(ast, names, env), do: name_error!(ast, names, env)

  @doc false
  # The given names as source code writes them in a list: a field name bare, as an entity type
  # writes it, and anything no bare name spells - a module, a quoted atom, a string, nil - as
  # inspect/1 spells it. A value that is no proper list is spelled by inspect/1 whole.
  @spec source_names(any) :: String.t()
  def source_names(names) when is_list(names) do
    if List.improper?(names) do
      inspect(names)
    else
      "[" <> Enum.map_join(names, ", ", &source_name/1) <> "]"
    end
  end

  def source_names(value), do: inspect(value)

  @doc false
  # Raises Hologram.CompileError, located at the `|`, for a list of names written in place with a
  # tail (`[title | rest]`), which parses as one element. The hint pins the whole list, its bare
  # names written as the atoms they lower to, since a pinned list is the surrounding code's.
  @spec improper_names_error!(list, String.t(), Macro.Env.t()) :: no_return
  def improper_names_error!(names, stage, env) do
    pinned = Enum.map(names, &pinned_list_element/1)

    compile_error!(
      "#{stage} takes a proper list of fields, got: #{Macro.to_string(names)} - a list whose tail comes from the surrounding code is pinned whole: ^#{Macro.to_string(pinned)}",
      List.last(names),
      env
    )
  end

  @doc """
  Returns whether the given node is `new()` of a name or a path, with any names dotted after it.
  """
  @spec new_path?(Macro.t()) :: boolean
  def new_path?(ast), do: new_call?(ast) and new_hops(ast) != nil

  @doc """
  Returns whether the given pinned node reads a value where it is written - false for a pinned bare
  name or path whose first name no variable of the surrounding code holds.
  """
  @spec pin_holds_value?(Macro.t(), Macro.Env.t()) :: boolean
  def pin_holds_value?({:^, _meta, [expr]}, env) do
    hops(expr) == nil or pinned_value?(root_name(expr), env)
  end

  @doc """
  Raises Hologram.CompileError, located at the given node, for a `new()` written anywhere but the
  condition of an update line.
  """
  @spec new_row_error!(Macro.t(), Macro.Env.t()) :: no_return
  def new_row_error!(ast, env) do
    compile_error!(
      "new() works only in the when: condition of an allow :update line, with the operation written as that atom, got: #{Macro.to_string(ast)}",
      ast,
      env
    )
  end

  @doc """
  Lowers the spec argument of `sort/2` to the AST of what `Hologram.Query.Stage.sort/2`
  takes: an attribute name, or a list of names and `{name, direction}` pairs.

  An attribute is a bare name (`priority`), lowering to `:priority`. A list holds names and pairs,
  keyword syntax included (`[title, priority: :desc]`), a direction is an atom or pinned, and a
  name or the whole spec may be pinned.

  Raises Hologram.CompileError, located at the offending node, on an atom where a bare name goes
  (naming the bare spelling), on a pinned bare name no variable of the surrounding code holds - as
  the spec or as a name in it - (naming the bare spelling), on a direction that is neither an atom
  nor pinned, and on anything else in a name position.
  """
  @spec ordering(Macro.t(), Macro.Env.t()) :: Macro.t()
  def ordering(ast, env) do
    lower_ordering(ast, env)
  rescue
    error in Hologram.CompileError ->
      reraise Words.add_backfill_only_hint(error, ast), __STACKTRACE__
  end

  @doc """
  Returns the hints `Hologram.Query.Stage.sort/3` can add to its refusal of a name the given
  `sort/2` spec wrote: for a bare name the surrounding code holds a variable of, the pin it most
  likely forgot. Takes a spec `ordering/2` lowered without raising.

  A derived field's argument gets none - pinned, it is a field of the row, which a sort can't name.
  """
  @spec ordering_hints(Macro.t(), Macro.Env.t()) :: list(Hologram.Query.Stage.name_hint())
  def ordering_hints({:^, _meta, [_expr]}, _env), do: []

  def ordering_hints(list, env) when is_list(list),
    do: Enum.flat_map(list, &ordering_entry_hints(&1, env))

  def ordering_hints(ast, env), do: sort_name_hints(ast, env)

  @doc """
  Lowers the options argument of `paginate/2` to what the stage function takes: a keyword list
  whose values are integer literals or pinned, or the pinned expression itself. The option names
  are the stage's to judge.

  Raises Hologram.CompileError, located at the offending node, on anything else.
  """
  @spec pagination(Macro.t(), Macro.Env.t()) :: Macro.t()
  def pagination({:^, _meta, [expr]}, _env), do: expr

  def pagination(list, env) when is_list(list), do: Enum.map(list, &pagination_option!(&1, env))

  def pagination(ast, env), do: pagination_error!(ast, env)

  @doc """
  Lowers the predicates argument of `filter/2` to the AST of what `Hologram.Query.Stage.filter/2`
  takes: a keyword list of attribute names and operator tuples, or the pinned expression itself.

  Accepts a pinned expression (`^predicates`), a keyword list of equalities whose values are
  literals or pinned (`project_id: ^project_id, status: :todo`), a comparison of a bare attribute
  name or a path with a literal, another bare attribute name, a path or a pinned value (`==`, `!=`,
  `<`, `<=`, `>`, `>=`), membership in a list literal, a range literal or a pinned expression
  (`in`), negated membership in a list literal or a pinned expression (`not in`), comparisons and
  memberships joined with `and`, and alternatives joined with `or`, `and` binding tighter and
  parentheses grouping. A chain of `or`s lowers to one `{:or, alternatives}` entry, each
  alternative the keyword list its side lowers to. A bare name on the right side of a comparison
  lowers to an attribute operand, `{:attribute, name}` - another attribute of the same row.
  A path - a dot chain through relationships to an attribute of the row at its end,
  `channel.archived` - lowers to the list of its names, `[:channel, :archived]`, as a predicate's
  key on the left side and inside an attribute operand on the right. A search lowers the way it
  does in `condition/3`.

  A quantifier - `any`, `none` or `all` over a relationship's rows, with a condition binding one of
  them (`any(message <- messages, message.author_id == ^id)`) or with the relationship alone
  (`any(messages)`) - lowers to an `{quantifier, {source, predicates}}` entry. The source is the
  list of relationships its dot chain names, and the predicates are its condition lowered with the
  bound row as the row they are about: `message.author_id` lowers to `:author_id`. A name of a row
  above - a bare name, which is the queried row's, or a name bound by an enclosing quantifier -
  lowers to `{:outer, levels, name}`, the number of quantifiers between them, and a source read
  from such a row to `{:outer, levels, list}`.

  Raises Hologram.CompileError, located at the offending node, on a keyword list or a pinned list as
  one side of `and` or `or` or as a quantifier's condition, on a quantifier written without a
  binding beside its condition, with a binding and no condition, as `all` with no condition, with
  a name already bound around it, or with a source that is pinned or no relationship, on a bound
  row compared whole, on a comparison or a search reading the same attribute of the same row on
  both sides (naming what it always answers, and the pin when its right side starts at a variable
  of the surrounding code), on a pinned name or path on the right side of a comparison or a search
  whose first name no variable of the surrounding code holds (naming the field it reads without the
  pin - the queried row's, or the bound row's through the name a quantifier around it binds), on a
  search the way `condition/3` refuses one, on `user_id()`, which only a policy condition names,
  on `logged_in()`, which only a policy condition asks, and on anything else.
  """
  @spec predicates(Macro.t(), Macro.Env.t()) :: Macro.t()
  def predicates(ast, env) do
    lower_predicates(ast, env)
  rescue
    error in Hologram.CompileError ->
      reraise Words.add_backfill_only_hint(error, ast), __STACKTRACE__
  end

  @doc """
  Returns the hints `Hologram.Query.Stage.filter/3` can add to its refusal of a name the given
  `filter/2` predicates wrote, as the queried entity is only known when the query is built. A name
  or path on the right side of a comparison or a search whose first name the surrounding code holds
  a variable of, or names an argument of a derived field (see `mark_pinnable/1`), gets the pin it
  most likely forgot. So does a comparison's left side when its right side is a name or a path too,
  the pinned value moved to the right side - `search == title` is most likely `title == ^search`.
  A name bound by a quantifier around it is that row, and gets no pin. A name written inside a
  quantifier - either side of a comparison, a search's attribute and term, a membership's
  attribute - also carries how it is spelled to read it on each row in scope, so a refusal can name
  the row that declares it. A path gets none.

  Takes predicates `predicates/2` lowered without raising.
  """
  @spec predicate_hints(Macro.t(), Macro.Env.t()) :: list(Hologram.Query.Stage.name_hint())
  def predicate_hints({:^, _meta, [_expr]}, _env), do: []

  def predicate_hints(list, _env) when is_list(list), do: []

  def predicate_hints(ast, env), do: clause_hints(ast, [], env)

  @doc """
  Returns what a comparison or a search of a field with itself is refused with, following what was
  written: that it compares the given field with itself, and what it always answers - true, false,
  or whether the field is set, which `!= nil` says plainly. The nil rules decide the answer - `==`
  and `!=` take nil as a value, while an ordering comparison and a search match no row where either
  side is nil.
  """
  @spec self_comparison(atom, String.t()) :: String.t()
  def self_comparison(operator, field) do
    self_comparison(operator, field, self_comparison_fix(operator, field))
  end

  # A filter means the same rows whoever asks, so it can't name the acting user the way a policy
  # condition does - the acting user's id is a value of the surrounding code, pinned like any other.
  # Hologram.Query.Stage refuses the actor leaf in the same words when it is pinned in.
  @spec acting_user_error!(Macro.t(), Macro.Env.t()) :: no_return
  defp acting_user_error!(ast, env) do
    compile_error!(
      "a filter can't name the acting user - only a policy condition can, got: #{Macro.to_string(ast)} - to filter by a user's id, pin a variable holding it: ^user_id",
      ast,
      env
    )
  end

  # A path joins the slot of its first hop, or opens one where it first appears - so paths sharing
  # a first hop merge, a bare name is a path with no tail, and elements that are not paths keep
  # their place. The slots are held newest first, and merge_includes/1 reverses them.
  defp add_include_path(slots, hop, tail) do
    case Enum.find_index(slots, &match?({:path_group, ^hop, _tails}, &1)) do
      nil ->
        [{:path_group, hop, tails_of(tail)} | slots]

      index ->
        List.update_at(slots, index, fn {:path_group, ^hop, tails} ->
          {:path_group, hop, tails ++ tails_of(tail)}
        end)
    end
  end

  # The hint binds the row under the name already written, or under row.
  @spec all_condition_error!(Macro.t(), String.t(), Macro.t(), Macro.Env.t()) :: no_return
  defp all_condition_error!(ast, row, source, env) do
    compile_error!(
      "all takes a condition - all over no condition says nothing, got: #{Macro.to_string(ast)} - write all(#{row} <- #{Macro.to_string(source)}, #{row}.<attribute> == ...)",
      ast,
      env
    )
  end

  # A chain of ors is one disjunction, grouped or not - Elixir reads a or b or c as (a or b) or c,
  # and a or (b or c) says the same thing - so an or on either side contributes its alternatives
  # rather than a disjunction of its own.
  defp alternatives!({:or, _meta, [left, right]}, names, env) do
    alternatives!(left, names, env) ++ alternatives!(right, names, env)
  end

  defp alternatives!(ast, names, env), do: [side!(ast, :or, names, env)]

  # A path names an attribute of the row its relationships lead to, so it stands where an attribute
  # does, as the list of its names. __MODULE__ and the other special forms are values, never names.
  defp attribute!(ast, names, env, hint \\ "") do
    case reference!(ast, names, env) do
      nil ->
        compile_error!(
          "the left side of a comparison names an attribute of #{names.row} or a path to one, got: #{Macro.to_string(ast)}#{hint}",
          ast,
          env
        )

      reference ->
        reference
    end
  end

  # A bare name or a path as a keyword value is a forgotten pin or a comparison with another
  # attribute, which is an expression - the hint names the expression, unless the name is the key's
  # own, where only the pin can be meant.
  defp attribute_comparison_hint(key, {key, _meta, _context}), do: ""

  defp attribute_comparison_hint(key, value) do
    subject = if bare_name?(value), do: "an attribute", else: "a path"

    ", and a comparison with #{subject} is written as an expression: #{Macro.to_string({:==, [], [{key, [], nil}, value]})}"
  end

  # __MODULE__, __DIR__ and the other special forms have the shape of a bare name, but they name
  # the surrounding code rather than the entity, so they are values to pin.
  defp bare_name?({name, _meta, context}) when is_atom(name) and is_atom(context) do
    name_string = Atom.to_string(name)

    not (String.starts_with?(name_string, "__") and String.ends_with?(name_string, "__"))
  end

  defp bare_name?(_ast), do: false

  # A quantifier binds its related row to a bare name nothing around it bound already - a name bound
  # twice would leave the outer row unreachable inside. A binding written as a literal carries no
  # line, so its refusal is located at the quantifier.
  defp binding_name!(binding, names, env, quantifier_ast) do
    cond do
      not bare_name?(binding) ->
        compile_error!(
          "a quantifier binds its related row to a bare name, got: #{Macro.to_string(binding)}",
          located(binding, quantifier_ast),
          env
        )

      elem(binding, 0) in names.bindings ->
        compile_error!(
          "#{elem(binding, 0)} is already bound by an enclosing quantifier - name this row differently",
          binding,
          env
        )

      true ->
        elem(binding, 0)
    end
  end

  @spec bound_row_error!(atom, String.t(), Macro.t(), Macro.Env.t()) :: no_return
  defp bound_row_error!(name, fix, ast, env) do
    compile_error!("#{name} is a bound row - #{fix}", ast, env)
  end

  # The hints of a condition the lowering took, walked the way predicate_list!/3 walks it - the
  # bindings being the rows the quantifiers around it bound, nearest first. A membership's right
  # side is a value, never a name.
  defp clause_hints({operator, _meta, [left, right]}, bindings, env) when operator in [:and, :or],
    do: clause_hints(left, bindings, env) ++ clause_hints(right, bindings, env)

  defp clause_hints({operator, _meta, [left, right]}, bindings, env)
       when operator in @comparison_operators do
    operand_hint = name_hint(:operand, right, bindings, pin_fix(right, bindings, env, :operand))
    key_hint = name_hint(:key, left, bindings, key_fix(operator, left, right, bindings, env))

    Enum.reject([operand_hint, key_hint], &is_nil/1)
  end

  defp clause_hints({:not, _meta, [{:in, _in_meta, [left, _right]}]}, bindings, _env),
    do: membership_hints(left, bindings)

  defp clause_hints({:in, _meta, [left, _right]}, bindings, _env),
    do: membership_hints(left, bindings)

  defp clause_hints(
         {quantifier, _meta,
          [{:<-, _arrow_meta, [{name, _name_meta, _context}, _source]}, condition]},
         bindings,
         env
       )
       when quantifier in @quantifiers do
    clause_hints(condition, [name | bindings], env)
  end

  defp clause_hints({operator, _meta, [left, right | _opts]}, bindings, env)
       when operator in @search_operators do
    operand_hint = name_hint(:operand, right, bindings, pin_fix(right, bindings, env, :operand))
    key_hint = name_hint(:key, left, bindings, nil)

    Enum.reject([operand_hint, key_hint], &is_nil/1)
  end

  defp clause_hints(_ast, _bindings, _env), do: []

  # A pinned operand is the surrounding code's value, unless no variable holds it.
  defp comparison_operand!({:^, _meta, [_expr]} = ast, names, env),
    do: pinned_operand!(ast, names, env)

  # The acting user is a value only a policy condition can name - a filter means the same rows
  # whoever asks, so value!/4, keyword_value!/3 and membership!/3 refuse user_id() there. A
  # paren-less user_id in a condition is almost always the call missing its parens - a policy line's
  # module body rarely binds a variable of that name - so it is refused as that rather than as a
  # forgotten pin.
  defp comparison_operand!({:user_id, _meta, []}, %{kind: :condition}, _env),
    do: Macro.escape({:actor})

  defp comparison_operand!({:user_id, _meta, context} = ast, %{kind: :condition}, env)
       when is_atom(context) do
    compile_error!("paren-less user_id - did you mean user_id()?", ast, env)
  end

  # Inside a query a bare name is something the entity declares, so on the right side of a
  # comparison it is another attribute of the same row, and a path an attribute of the row its
  # relationships lead to. Whether the entity declares them, and whether the two sides compare, is
  # the stage's to judge.
  defp comparison_operand!(ast, names, env) do
    case reference!(ast, names, env) do
      nil -> value!(ast, "a comparison operand is #{names.operand}", names, env)
      reference -> {:attribute, reference}
    end
  end

  # The shapes a keyword value took in the data form: an operator tuple, a membership list, a range.
  defp data_form?({operator, _operand}) when is_atom(operator), do: true

  defp data_form?({:{}, _meta, _elems}), do: true

  defp data_form?(list) when is_list(list), do: true

  defp data_form?({operator, _meta, _bounds}) when operator in @range_operators, do: true

  defp data_form?(_value), do: false

  defp direction!({:^, _meta, [expr]}, _env), do: expr

  defp direction!(direction, _env) when is_atom(direction), do: direction

  # A bare name is most likely a direction that lost its colon, so only an attribute is told to be pinned.
  defp direction!(ast, env) do
    suffix = if match?({:@, _meta, [_attribute]}, ast), do: pin_suffix(ast), else: ""

    compile_error!(
      "a direction is :asc, :desc or a pinned expression, got: #{Macro.to_string(ast)}#{suffix}",
      ast,
      env
    )
  end

  # A value a keyword entry can be read as an equality with - anything else (an operator tuple, a
  # list) meant another operator, and an equality hint would mislead.
  defp equality_hint_operand?({:^, _meta, [_expr]}), do: true

  defp equality_hint_operand?({:user_id, _meta, []}), do: true

  defp equality_hint_operand?(value), do: literal?(value)

  # The expression a data-form keyword value is spelled as - concrete where the shape says which
  # operator it is, generic where it does not.
  defp expression_hint(key, {operator, operand}) when operator in @comparison_operators do
    written_as({operator, [], [{key, [], nil}, operand]})
  end

  defp expression_hint(key, {:in, operand}) do
    written_as({:in, [], [{key, [], nil}, operand]})
  end

  defp expression_hint(key, {:not_in, operand}) do
    written_as({:not, [], [{:in, [], [{key, [], nil}, operand]}]})
  end

  defp expression_hint(key, {operator, operand}) when operator in @search_operators do
    written_as({operator, [], [{key, [], nil}, operand]})
  end

  defp expression_hint(key, {:{}, _meta, [operator, operand, [mode: mode] = opts]})
       when operator in @search_operators and mode in [:exact, :loose] do
    written_as({operator, [], [{key, [], nil}, operand, opts]})
  end

  defp expression_hint(key, list) when is_list(list) do
    written_as({:in, [], [{key, [], nil}, list]})
  end

  defp expression_hint(key, {operator, _meta, _bounds} = range)
       when operator in @range_operators do
    written_as({:in, [], [{key, [], nil}, range]})
  end

  defp expression_hint(_key, _value) do
    "a comparison, a membership or a range is written as an expression"
  end

  # What a pinned operand no variable holds is refused with: its first name is a row a quantifier
  # binds, whose fields read through it, or in a policy condition the acting user's id, or else a
  # field of the queried row - or, inside a quantifier, of the row the nearest one binds.
  defp extra_pin_message(ast, expr, root, rest, names) do
    pinned = Macro.to_string(ast)
    spelled = Macro.to_string(expr)

    cond do
      root in names.bindings ->
        field = if rest == [], do: "#{root}.<attribute>", else: spelled

        "#{pinned} pins #{root}, the row a quantifier binds - its fields read without a pin: #{field}"

      root == :user_id and rest == [] and names.kind == :condition ->
        "#{pinned} pins user_id, which no variable holds here - the acting user's id is user_id()"

      true ->
        reading =
          "#{pinned} pins #{root}, which no variable holds here - inside #{names.subject} a name without a pin reads a field of #{names.row}: #{spelled}"

        case names.bindings do
          [] ->
            reading

          [binding | _bindings] ->
            "#{reading} - or of the row #{binding} binds, through its name: #{binding}.#{spelled}"
        end
    end
  end

  defp flipped(:<), do: :>

  defp flipped(:<=), do: :>=

  defp flipped(:>), do: :<

  defp flipped(:>=), do: :<=

  defp flipped(operator), do: operator

  # A bare name where only a value goes - a membership element, a range bound, a keyword value - is
  # most likely a variable missing its pin, and a path where a keyword value goes a field of one.
  # The given fix, when there is one, names what the name can mean there instead.
  @spec forgotten_pin!(Macro.t(), String.t(), map, Macro.Env.t(), String.t()) :: no_return
  defp forgotten_pin!(ast, description, names, env, fix) do
    spelled = Macro.to_string(ast)
    reading = if bare_name?(ast), do: "an attribute of", else: "a path through"

    compile_error!(
      "#{spelled} reads as #{reading} #{names.row}, and #{description} - a value from the surrounding code is pinned: ^#{spelled}#{fix}",
      ast,
      env
    )
  end

  # Whether a new() call stands anywhere in the given node, a pinned expression being the
  # surrounding code's own.
  defp holds_new_call?({:^, _meta, _args}), do: false

  defp holds_new_call?({:new, _meta, args}) when is_list(args), do: true

  defp holds_new_call?({left, meta, args}) when is_list(meta),
    do: holds_new_call?(left) or holds_new_call?(args)

  defp holds_new_call?({left, right}), do: holds_new_call?(left) or holds_new_call?(right)

  defp holds_new_call?(list) when is_list(list), do: Enum.any?(list, &holds_new_call?/1)

  defp holds_new_call?(_ast), do: false

  # A list element of an include spec: a pinned element keeps its place, a keyword entry with a
  # pinned value pairs a relationship with a nested spec chosen at runtime, and a bare name or a path
  # joins the merge.
  defp include_element!({:^, _meta, [_expr]} = ast, env),
    do: {:in_place, pinned_include!(ast, env)}

  defp include_element!({key, {:^, _meta, [_expr]} = pin}, env) when is_atom(key),
    do: {:in_place, {key, pinned_include!(pin, env, "#{key}.")}}

  # A keyword entry naming relationships is a nesting attempt, refused with the paths it means, and
  # any other one an attempt to narrow the set, which a derived field does.
  defp include_element!({key, value}, env) when is_atom(key) do
    case written_paths(key, value) do
      nil -> narrowed_include_error!(key, value, env)
      paths -> nested_include_error!(key, value, paths, env)
    end
  end

  defp include_element!(ast, env) do
    case hops(ast) do
      nil -> name_error!(ast, @inclusion_names, env)
      hops -> {:path, hops}
    end
  end

  # An include names relationships of the queried row only, so the hint's depth is always 0.
  defp include_name_hints({name, meta, _context} = ast, env) do
    if bare_name?(ast) and variable?(ast, env) and not Keyword.get(meta, @pinnable_key, false) do
      [{:include, 0, name, "a value from the surrounding code is pinned: ^#{name}", []}]
    else
      []
    end
  end

  defp include_name_hints(_ast, _env), do: []

  # An integer, or one with a sign - a signed number is a call in the AST, but reads as a literal.
  defp integer_literal?(value) when is_integer(value), do: true

  defp integer_literal?({sign, _meta, [number]}) when sign in [:+, :-] and is_integer(number),
    do: true

  defp integer_literal?(_ast), do: false

  # A value of the surrounding code goes on the right side of a comparison, so a left side reading
  # one, compared with a name, is most likely the two swapped - the operator flipped with them. A
  # right side reading one too keeps its own fix, which the stage names first when that side is no
  # attribute either - one that is an attribute leaves the key's fix to name.
  defp key_fix(operator, left, right, bindings, env) do
    with true <- written_name(right, bindings) != nil or other_row_field?(left, right),
         fix when fix != nil <- pin_fix(left, bindings, env, :key) do
      swapped = Macro.to_string({flipped(operator), [], [right, {:^, [], [left]}]})

      "#{fix}, on the right side: #{swapped}"
    else
      _no_fix -> nil
    end
  end

  defp keyword_entry!({key, value}, env) when is_atom(key) do
    {key, {:==, keyword_value!(key, value, env)}}
  end

  defp keyword_entry!({_key, _value} = entry, env) do
    compile_error!(
      "a keyword predicate names an attribute with an atom, got: #{Macro.to_string(entry)}",
      entry,
      env
    )
  end

  defp keyword_entry!(entry, env) do
    compile_error!(
      "a keyword predicate is attribute: value, got: #{Macro.to_string(entry)}#{listed_comparison_hint(entry)}",
      entry,
      env
    )
  end

  # A condition is an expression, so a keyword list is the old spelling - refused with the
  # expression it means when every entry is an equality, which is the only thing an entry can say
  # unambiguously.
  @spec keyword_list_error!(list, Macro.Env.t()) :: no_return
  defp keyword_list_error!(list, env) do
    equalities? =
      list != [] and
        Enum.all?(list, fn
          {key, value} when is_atom(key) -> equality_hint_operand?(value)
          _entry -> false
        end)

    hint =
      if equalities? do
        expression =
          Enum.map_join(list, " and ", fn {key, value} ->
            Macro.to_string({:==, [], [{key, [], nil}, value]})
          end)

        " - write it as an expression: #{expression}"
      else
        ""
      end

    compile_error!(
      "a condition is an expression, got: #{Macro.to_string(list)}#{hint}",
      list,
      env
    )
  end

  # A keyword predicate means equality, so the data form's other shapes are refused where they are
  # written, with the expression that says the same thing. Only a written-out value is judged: a
  # pinned one is an equality operand whatever it holds, and the stage refuses one that can't be.
  defp keyword_value!(_key, {:^, _meta, [expr]}, _env), do: pinned_value(expr)

  defp keyword_value!(key, value, env) do
    cond do
      literal?(value) ->
        value

      call = user_id_call(value) ->
        acting_user_error!(call, env)

      bare_name?(value) or path?(value) ->
        forgotten_pin!(
          value,
          @keyword_value_description,
          @filter_names,
          env,
          attribute_comparison_hint(key, value)
        )

      data_form?(value) ->
        compile_error!(
          "a keyword predicate is an equality, got: #{Macro.to_string([{key, value}])} - #{expression_hint(key, value)}",
          value,
          env
        )

      true ->
        operand_error!(@keyword_value_description, value, env)
    end
  end

  defp line({_name, meta, _args}, env) when is_list(meta), do: Keyword.get(meta, :line, env.line)

  defp line(_ast, env), do: env.line

  defp listed_comparison_hint({operator, _meta, [_left, _right]})
       when operator in @comparison_operators or operator in [:in, :not] do
    " - join comparisons with and"
  end

  defp listed_comparison_hint({operator, _meta, args})
       when operator in @search_operators and is_list(args) do
    " - join comparisons with and"
  end

  defp listed_comparison_hint(_entry), do: ""

  # An atom (nil, true and false included), a number, a string, a module name, or a number with a
  # sign - a signed number is a call in the AST, but reads, and evaluates, as a literal.
  defp literal?(value) when is_atom(value) or is_number(value) or is_binary(value), do: true

  defp literal?({:__aliases__, _meta, _segments}), do: true

  defp literal?({sign, _meta, [number]}) when sign in [:+, :-] and is_number(number), do: true

  defp literal?(_value), do: false

  # One name stands bare, several are a path.
  defp local_name([name]), do: name

  defp local_name(names), do: names

  # A node carrying its own line locates a refusal at itself, any other at the given fallback.
  defp located({_name, meta, _args} = ast, _fallback) when is_list(meta), do: ast

  defp located(_ast, fallback), do: fallback

  defp lower_condition({:^, _meta, [expr]}, _env, _new_row?), do: expr

  defp lower_condition(list, env, _new_row?) when is_list(list),
    do: keyword_list_error!(list, env)

  defp lower_condition(ast, env, new_row?),
    do: predicate_list!(ast, %{@condition_names | new_row: new_row?}, env)

  defp lower_ordering({:^, _meta, [_expr]} = ast, env),
    do: pinned_name!(ast, @ordering_names, env)

  defp lower_ordering(list, env) when is_list(list), do: Enum.map(list, &ordering_entry!(&1, env))

  defp lower_ordering(ast, env), do: name!(ast, @ordering_names, env)

  defp lower_predicates({:^, _meta, [expr]}, _env), do: expr

  defp lower_predicates(list, env) when is_list(list),
    do: Enum.map(list, &keyword_entry!(&1, env))

  # Only a whole filter is told to pin an attribute, since a part of one takes no pinned list.
  defp lower_predicates({:@, _meta, [_attribute]} = ast, env) do
    unsupported!(ast, @filter_names, env, pin_suffix(ast))
  end

  defp lower_predicates(ast, env), do: predicate_list!(ast, @filter_names, env)

  defp membership!({:^, _meta, [expr]}, _names, _env), do: expr

  defp membership!(list, names, env) when is_list(list) do
    Enum.map(
      list,
      &value!(&1, "a membership element is a literal or a pinned expression", names, env)
    )
  end

  defp membership!({operator, meta, bounds}, names, env) when operator in @range_operators do
    {operator, meta, Enum.map(bounds, &range_bound!(&1, names, env))}
  end

  defp membership!({:user_id, _meta, []} = ast, %{kind: :filter}, env),
    do: acting_user_error!(ast, env)

  defp membership!(ast, names, env) do
    if new_in_value?(ast, names), do: new_value_error!(ast, names, env)

    compile_error!(
      "a membership operand is a list, a range or a pinned expression, got: #{Macro.to_string(ast)} - a value from the surrounding code is pinned: #{pin_hint(ast)}",
      ast,
      env
    )
  end

  defp membership_hints(left, bindings) do
    key_hint = name_hint(:key, left, bindings, nil)

    if key_hint, do: [key_hint], else: []
  end

  defp merge_includes(elements) do
    elements
    |> Enum.reduce([], fn
      {:path, [hop | tail]}, slots -> add_include_path(slots, hop, tail)
      {:in_place, ast}, slots -> [{:in_place, ast} | slots]
    end)
    |> Enum.reverse()
    |> Enum.map(fn
      {:in_place, ast} -> ast
      {:path_group, hop, []} -> hop
      {:path_group, hop, tails} -> {hop, merge_includes(Enum.map(tails, &{:path, &1}))}
    end)
  end

  # An atom where a bare name goes is the old spelling, refused with the new one - other than nil,
  # true and false, which name nothing.
  @spec name_error!(Macro.t(), map, Macro.Env.t()) :: no_return
  defp name_error!(atom, names, env) when is_atom(atom) and atom not in [nil, true, false] do
    compile_error!(
      "#{names.stage} names #{names.names} with a bare name, got: #{inspect(atom)} - write #{atom}",
      atom,
      env
    )
  end

  defp name_error!(ast, names, env) do
    compile_error!(
      "#{names.stage} names #{names.names} with #{names.spelled}, or with a pinned expression when the name comes from the surrounding code, got: #{Macro.to_string(ast)}#{pin_suffix(ast)}",
      ast,
      env
    )
  end

  # The hint for a name written in the given position - nil when it is no name, or when it has
  # neither a fix nor a row of its own to be read on differently.
  defp name_hint(position, ast, bindings, fix) do
    with name when name != nil <- written_name(ast, bindings) do
      spellings = row_spellings(ast, bindings)

      if fix != nil or spellings != [] do
        {position, length(bindings), name, fix, spellings}
      end
    end
  end

  # A name's pin fix: none for a row a quantifier binds, the argument for a derived field's, the
  # pin for a variable's.
  defp name_pin_fix(ast, bindings, env, position) do
    {root, meta, _context} = root_node = root_name(ast)
    pinned = if position == :key, do: "read pinned", else: "read pinned: #{pin_hint(ast)}"

    cond do
      root in bindings ->
        nil

      Keyword.get(meta, @pinnable_key, false) ->
        "#{root} is an argument of the derived field's function, #{pinned}"

      variable?(root_node, env) and position == :key ->
        "a value from the surrounding code is pinned"

      variable?(root_node, env) ->
        "a value from the surrounding code is pinned: #{pin_hint(ast)}"

      true ->
        nil
    end
  end

  @spec narrowed_include_error!(atom, Macro.t(), Macro.Env.t()) :: no_return
  defp narrowed_include_error!(key, value, env) do
    compile_error!(
      "include takes names and paths, got: #{Macro.to_string([{key, value}])} - a narrowed, ordered or bounded set is a derived field: derived :open_tasks, [Task], fn tasks -> filter(tasks, ...) end",
      value,
      env
    )
  end

  # The data form has no negated range, so a range here could only fail when the query is built,
  # in words about an operator nobody wrote.
  defp negated_membership!({operator, _meta, _bounds} = ast, _names, env)
       when operator in @range_operators do
    compile_error!(
      "a negated membership takes a list or a pinned expression, got: #{Macro.to_string(ast)}",
      ast,
      env
    )
  end

  defp negated_membership!(ast, names, env), do: membership!(ast, names, env)

  @spec nested_include_error!(atom, Macro.t(), list(String.t()), Macro.Env.t()) :: no_return
  defp nested_include_error!(key, value, paths, env) do
    hint =
      case paths do
        [path] -> "write it as a path: #{path}"
        paths -> "write each as a path: #{Enum.join(paths, ", ")}"
      end

    compile_error!(
      "include nests with a path, got: #{Macro.to_string([{key, value}])} - #{hint}",
      value,
      env
    )
  end

  # Whether the given node is a new() call, or a dot chain over one.
  defp new_call?({:new, _meta, args}) when is_list(args), do: true

  defp new_call?({{:., _dot_meta, [left, field]}, _meta, []}) when is_atom(field),
    do: new_call?(left)

  defp new_call?(_ast), do: false

  # The names a new() call reads, those inside it and any dotted after it - nil when it holds
  # anything but a name or a path.
  defp new_hops(ast) do
    case reversed_new_hops(ast) do
      nil -> nil
      reversed -> Enum.reverse(reversed)
    end
  end

  defp new_hops!(ast, names, env) do
    if not names.new_row, do: new_row_error!(ast, env)

    case new_hops(ast) do
      nil ->
        compile_error!(
          "new() takes a field of the row being updated, or a path through its to-one relationships, got: #{Macro.to_string(ast)}",
          ast,
          env
        )

      [root | _rest] = hops ->
        if root in names.bindings do
          compile_error!(
            "new() reads the row being updated, and #{root} is a row a quantifier binds, got: #{Macro.to_string(ast)}",
            ast,
            env
          )
        end

        hops
    end
  end

  # A name of the row after the change, one level past the quantifiers around it.
  defp new_reference!(ast, names, env) do
    ast
    |> new_hops!(names, env)
    |> local_name()
    |> scoped_name(length(names.bindings) + 1)
  end

  # A role held on, or an operation granted on, the row the change leads to, as a data-form entry
  # keyed by the word and what it asks for. Each stands where it can be answered on the update as a
  # whole: at the top of a condition or in an alternative, never about a row a quantifier binds.
  defp new_row_check!({word, _meta, args} = ast, names, env) do
    cond do
      not names.new_row ->
        compile_error!(
          "#{word} works only in the when: condition of an allow :update line, with the operation written as that atom, got: #{Macro.to_string(ast)}",
          ast,
          env
        )

      names.bindings != [] ->
        compile_error!(
          "#{word} stands at the top of a condition or in an or, not inside a quantifier, got: #{Macro.to_string(ast)}",
          ast,
          env
        )

      true ->
        new_row_entry!(ast, word, args, names, env)
    end
  end

  # A stored row is named only for what can be written with it, so its hint never suggests a target
  # that is no relationship or a role that is no role.
  defp new_row_entry!(ast, word, [asked, target], names, env) do
    cond do
      new_call?(target) ->
        hops = new_hops!(target, names, env)

        {{word, new_row_asked!(asked, word, ast, env)}, hops}

      hops(target) != nil and new_row_asked?(asked) ->
        new_row_asked!(asked, word, ast, env)
        stored_target_error!(ast, word, asked, target, env)

      true ->
        new_row_shape_error!(ast, word, env)
    end
  end

  defp new_row_entry!(ast, word, _args, _names, env), do: new_row_shape_error!(ast, word, env)

  @spec new_row_shape_error!(Macro.t(), atom, Macro.Env.t()) :: no_return
  defp new_row_shape_error!(ast, word, env) do
    compile_error!(
      "#{word} takes #{new_row_asked_noun(word)} and new() of a relationship - #{new_row_example(word)} - got: #{Macro.to_string(ast)}",
      ast,
      env
    )
  end

  defp new_row_asked?({:^, _meta, [_expr]}), do: true

  defp new_row_asked?(asked), do: is_atom(asked) and asked not in [nil, true, false]

  # A pinned bare name no variable holds is the atom written with a pin it doesn't take.
  defp new_row_asked!({:^, _meta, [expr]} = pinned, word, _ast, env) do
    if not pin_holds_value?(pinned, env) do
      [root | rest] = hops(expr)
      fix = if rest == [], do: "an atom: #{inspect(root)}", else: "an atom or a pinned expression"

      compile_error!(
        "#{Macro.to_string(pinned)} pins #{root}, which no variable holds here - #{word} names #{new_row_asked_noun(word)} with #{fix}",
        pinned,
        env
      )
    end

    expr
  end

  defp new_row_asked!(atom, _word, _ast, _env)
       when is_atom(atom) and atom not in [nil, true, false],
       do: atom

  defp new_row_asked!(asked, word, ast, env) do
    compile_error!(
      "#{word} names #{new_row_asked_noun(word)} with an atom or a pinned expression, got: #{Macro.to_string(asked)} in #{Macro.to_string(ast)}",
      ast,
      env
    )
  end

  defp new_row_asked_noun(:can), do: "an operation"

  defp new_row_asked_noun(:has_role), do: "a role"

  defp new_row_example(:can), do: "can(:update, new(project))"

  defp new_row_example(:has_role), do: "has_role(:member, new(project))"

  # A value is known where the line is written, and new() reads a field of a row that isn't, so no
  # pin around it would compile. Where new() can't be written at all, that is what's refused.
  @spec new_value_error!(Macro.t(), map, Macro.Env.t()) :: no_return
  defp new_value_error!(ast, names, env) do
    if not names.new_row, do: new_row_error!(ast, env)

    compile_error!(
      "new() stands alone on one side of a comparison, not inside a list, a range or another expression, got: #{Macro.to_string(ast)}",
      ast,
      env
    )
  end

  # Whether a new() call stands in the given value of a policy condition, outside any pin. In a
  # filter a call of new is the surrounding code's own function.
  defp new_in_value?(ast, %{kind: :condition}), do: holds_new_call?(ast)

  defp new_in_value?(_ast, _names), do: false

  # Whether the given node is the new() a policy condition reads the row after the change with. In
  # a filter it's the surrounding code's own function, whose pin the refusals name.
  defp new_word?(ast, %{kind: :condition}), do: new_call?(ast)

  defp new_word?(_ast, _names), do: false

  # Whether the right side is a new() of a field other than the one the left side starts at: a left
  # side no entity declares is read as a value only when the right side doesn't read that same name.
  defp other_row_field?(left, right) do
    with true <- new_call?(right),
         [right_root | _right_rest] <- new_hops(right),
         [left_root | _left_rest] <- hops(left) do
      left_root != right_root
    else
      _no_field -> false
    end
  end

  @spec operand_error!(String.t(), Macro.t(), Macro.Env.t()) :: no_return
  defp operand_error!(description, ast, env) do
    compile_error!(
      "#{description}, got: #{Macro.to_string(ast)} - a value from the surrounding code is pinned: #{pin_hint(ast)}",
      ast,
      env
    )
  end

  defp option_value!({:^, _meta, [expr]}, _env), do: expr

  defp option_value!(ast, env) do
    if integer_literal?(ast) do
      ast
    else
      compile_error!(
        "a paginate option takes an integer or a pinned expression, got: #{Macro.to_string(ast)}#{pin_suffix(ast)}",
        ast,
        env
      )
    end
  end

  # An atom key is keyword syntax (`priority: :desc`), which cannot be told from a written-out
  # `{:priority, :desc}`, so a pair's key is an atom or a name.
  defp ordering_entry!({key, direction}, env) do
    {ordering_key!(key, env), direction!(direction, env)}
  end

  defp ordering_entry!(ast, env), do: name!(ast, @ordering_names, env)

  defp ordering_entry_hints({key, _direction}, env), do: sort_name_hints(key, env)

  defp ordering_entry_hints(ast, env), do: sort_name_hints(ast, env)

  defp ordering_key!(key, _env) when is_atom(key), do: key

  defp ordering_key!(ast, env), do: name!(ast, @ordering_names, env)

  @spec pagination_error!(Macro.t(), Macro.Env.t()) :: no_return
  defp pagination_error!(ast, env) do
    compile_error!(
      "paginate takes page: and size: options or a pinned expression, got: #{Macro.to_string(ast)}#{pin_suffix(ast)}",
      ast,
      env
    )
  end

  defp pagination_option!({key, value}, env) when is_atom(key),
    do: {key, option_value!(value, env)}

  defp pagination_option!(entry, env), do: pagination_error!(entry, env)

  defp path?(ast), do: match?([_hop, _name | _rest], hops(ast))

  # The pin a name or a path most likely forgot, when its first name is a derived field's argument
  # or a variable of the surrounding code rather than a row a quantifier binds - nil otherwise. The
  # key's fix names where the pinned value goes after it.
  defp pin_fix(ast, bindings, env, position) do
    if hops(ast), do: name_pin_fix(ast, bindings, env, position)
  end

  # ^ binds looser than a call or a dot, and tighter than any other operator, so only an operator
  # expression needs parentheses to be pinned whole. A module attribute reads as a name: ^@max.
  defp pin_hint({operator, _meta, args} = ast)
       when is_atom(operator) and is_list(args) and operator != :@ do
    if Macro.operator?(operator, length(args)) do
      "^(#{Macro.to_string(ast)})"
    else
      "^#{Macro.to_string(ast)}"
    end
  end

  defp pin_hint(ast), do: "^#{Macro.to_string(ast)}"

  defp pin_suffix(ast) do
    if literal?(ast) do
      ""
    else
      " - a value from the surrounding code is pinned: #{pin_hint(ast)}"
    end
  end

  # pinned_name!/3 for an include, which takes a path too - under a keyword entry the nested spec's
  # path, written after its key.
  defp pinned_include!({:^, _meta, [expr]} = ast, env, prefix \\ "") do
    case hops(expr) do
      [_root | _rest] ->
        root_node = root_name(expr)

        if not pinned_value?(root_node, env) do
          {root, _meta, _context} = root_node

          compile_error!(
            "#{Macro.to_string(ast)} pins #{root}, which no variable holds here - include names a relationship with a bare name or a path, without the pin: #{prefix}#{Macro.to_string(expr)}",
            ast,
            env
          )
        end

        expr

      nil ->
        expr
    end
  end

  # A pinned bare name reads a variable of the surrounding code, so where none of that name is bound
  # it can only be a name written with a pin it doesn't take - unless a macro marked it to fall back
  # to a call - refused with the bare spelling, before Elixir's refusal of an undefined variable,
  # which says nothing about the query.
  defp pinned_name!({:^, _meta, [expr]} = ast, names, env) do
    if bare_name?(expr) and not pinned_value?(expr, env) do
      compile_error!(
        "#{Macro.to_string(ast)} pins #{Macro.to_string(expr)}, which no variable holds here - #{names.stage} names #{names.names} with a bare name, without the pin: #{Macro.to_string(expr)}",
        ast,
        env
      )
    end

    expr
  end

  # A pinned name or path on the right side of a comparison reads a variable of the surrounding
  # code, so where none is bound under its first name - and no macro marked it to fall back to a
  # call - it can only be a field written with a pin it doesn't take - refused with the spelling that
  # reads the field: bare for the queried row, and through the bound name for a row a quantifier
  # around it binds. A first name the surrounding code holds is its variable, even where a
  # quantifier binds the same name.
  defp pinned_operand!({:^, _meta, [expr]} = ast, names, env) do
    case hops(expr) do
      [root | rest] ->
        if not pinned_value?(root_name(expr), env) do
          compile_error!(extra_pin_message(ast, expr, root, rest, names), ast, env)
        end

      nil ->
        :ok
    end

    pinned_value(expr)
  end

  # A pinned value stands where the lowering writes notation of its own, like an attribute
  # reference, so the stage takes it through a function that lets only a value pass.
  defp pinned_value(expr) do
    quote do: Stage.pinned_value(unquote(expr))
  end

  # Whether the surrounding code reads a value through the bare name: a variable, looked up the way
  # Macro.Env.has_var?/2 keys it - by the counter a macro's hygiene gave it, or else by its context
  # - or a name marked pinnable.
  defp pinnable?({_name, meta, _context} = ast, env) do
    Keyword.get(meta, @pinnable_key, false) or variable?(ast, env)
  end

  # Whether a pinned bare name reads a value: one the surrounding code reads, or one a macro marked
  # if_undefined: :apply, which Elixir expands to a call of that name where no variable holds it.
  defp pinned_value?({_name, meta, _context} = ast, env) do
    Keyword.get(meta, :if_undefined) == :apply or pinnable?(ast, env)
  end

  defp predicate_list!({:and, _meta, [left, right]}, names, env) do
    side!(left, :and, names, env) ++ side!(right, :and, names, env)
  end

  defp predicate_list!({:or, _meta, [_left, _right]} = ast, names, env) do
    [{:or, alternatives!(ast, names, env)}]
  end

  defp predicate_list!({:not, _meta, [{:in, _in_meta, [left, right]}]}, names, env) do
    [{attribute!(left, names, env), {:not_in, negated_membership!(right, names, env)}}]
  end

  defp predicate_list!({:in, _meta, [left, right]}, names, env) do
    [{attribute!(left, names, env), {:in, membership!(right, names, env)}}]
  end

  defp predicate_list!({operator, _meta, [left, right]} = ast, names, env)
       when operator in @comparison_operators do
    validate_no_logged_in_comparison!(ast, names, env)
    attribute = attribute!(left, names, env)
    operand = comparison_operand!(right, names, env)
    validate_distinct_sides!(ast, attribute, operand, names, env)

    [{attribute, {operator, operand}}]
  end

  defp predicate_list!({quantifier, _meta, args} = ast, names, env)
       when quantifier in @quantifiers and is_list(args) do
    [{quantifier, quantified!(ast, names, env)}]
  end

  defp predicate_list!({operator, _meta, args} = ast, names, env)
       when operator in @search_operators and is_list(args) do
    [search!(ast, names, env)]
  end

  defp predicate_list!(
         {{:., _dot_meta, [{:__aliases__, _alias_meta, [:String]}, function]}, _meta, args} = ast,
         names,
         env
       )
       when is_map_key(@string_functions, function) and is_list(args) do
    string_function_error!(ast, Map.fetch!(@string_functions, function), args, names, env)
  end

  # Whether a user is logged in is a question about the acting user, which only a policy condition
  # asks - a filter means the same rows whoever asks, and the read rules are what decide what a
  # visitor reads.
  defp predicate_list!({:logged_in, _meta, args} = ast, %{kind: :filter}, env)
       when is_list(args) do
    compile_error!(
      "a filter can't ask whether a user is logged in - only a policy condition can, got: #{Macro.to_string(ast)} - the read rules decide what a visitor reads",
      ast,
      env
    )
  end

  defp predicate_list!({:logged_in, _meta, []}, %{kind: :condition}, _env),
    do: [Macro.escape({:logged_in})]

  defp predicate_list!({:logged_in, _meta, args} = ast, %{kind: :condition}, env)
       when is_list(args) do
    compile_error!(
      "logged_in takes no arguments, got: #{Macro.to_string(ast)} - write logged_in()",
      ast,
      env
    )
  end

  # The rule words take no question mark, like can and has_role.
  defp predicate_list!({:logged_in?, _meta, args} = ast, %{kind: :condition}, env)
       when is_list(args) do
    compile_error!(
      "logged_in? isn't available in a condition - write logged_in(), got: #{Macro.to_string(ast)}",
      ast,
      env
    )
  end

  # A paren-less logged_in standing as a whole clause is the call missing its parens, as a
  # paren-less user_id is - on a comparison's left side it stays an attribute name.
  defp predicate_list!({:logged_in, _meta, context} = ast, %{kind: :condition}, env)
       when is_atom(context) do
    compile_error!("paren-less logged_in - did you mean logged_in()?", ast, env)
  end

  defp predicate_list!({word, _meta, args} = ast, %{kind: :condition} = names, env)
       when word in @new_row_words and is_list(args) do
    [new_row_check!(ast, names, env)]
  end

  # Where the word can't be written either, the refusal doesn't suggest it.
  defp predicate_list!({word, _meta, args} = ast, %{kind: :condition} = names, env)
       when is_map_key(@new_row_functions, word) and is_list(args) do
    fix =
      if names.new_row and names.bindings == [],
        do: " - #{new_row_function_fix(word, args)}",
        else: ""

    compile_error!(
      "#{word} isn't available in a condition#{fix}, got: #{Macro.to_string(ast)}",
      ast,
      env
    )
  end

  defp predicate_list!(ast, names, env), do: unsupported!(ast, names, env, "")

  # The hint for a call of Hologram.Auth's function. A user it names and the values can? takes have
  # no place in a condition, which asks about the acting user and the row as it stands, so the hint
  # says what the suggestion leaves out.
  defp new_row_function_fix(word, args) do
    {replacement, example} = Map.fetch!(@new_row_functions, word)
    {names_user, passes_values, asked_args} = call_parts(word, args)

    dropped_note(names_user, passes_values) <> suggested_call(replacement, example, asked_args)
  end

  defp call_parts(:can?, [_user, asked, target, _values]), do: {true, true, [asked, target]}

  defp call_parts(:can?, [first, second, third]) do
    if plain_atom?(first) or values_literal?(third),
      do: {false, true, [first, second]},
      else: {true, false, [second, third]}
  end

  defp call_parts(:has_role?, [first, role, target]) do
    if plain_atom?(first),
      do: {false, false, [first, role, target]},
      else: {true, false, [role, target]}
  end

  # A role in second place, an atom, a module or a pin, means what stands first is the user.
  defp call_parts(:has_role?, [first, second]) do
    if not plain_atom?(first) and role_operand?(second),
      do: {true, false, [second]},
      else: {false, false, [first, second]}
  end

  defp call_parts(_word, args), do: {false, false, args}

  defp role_operand?({:^, _meta, _args}), do: true

  defp role_operand?({:__aliases__, _meta, _parts}), do: true

  defp role_operand?(ast), do: is_atom(ast) and not is_nil(ast) and not is_boolean(ast)

  defp values_literal?({:%{}, _meta, _pairs}), do: true

  defp values_literal?(ast), do: Keyword.keyword?(ast)

  defp dropped_note(true, true),
    do: "a condition asks only about the acting user and passes no values, so "

  defp dropped_note(true, false), do: "a condition asks only about the acting user, so "

  defp dropped_note(false, true), do: "a condition passes no values, so "

  defp dropped_note(false, false), do: ""

  # The call with its own operation or role and target when a plain atom and a row say what it asks,
  # since suggesting other ones would change that. Anything else, a pin among them, only the word's
  # spelling can answer.
  defp suggested_call(replacement, example, [asked, target | _rest]) do
    cond do
      not plain_atom?(asked) -> "write it like #{example}"
      new_path?(target) -> "write #{Macro.to_string({replacement, [], [asked, target]})}"
      hops(target) != nil -> stored_target_fix(replacement, asked, target)
      true -> "write it like #{example}"
    end
  end

  defp suggested_call(_replacement, example, _args), do: "write it like #{example}"

  # An atom that prints with a colon: not nil, a boolean or one spelled as a module.
  defp plain_atom?(value) do
    is_atom(value) and
      value
      |> inspect()
      |> String.starts_with?(":")
  end

  # A quantifier takes a relationship alone, or a row bound to one and a condition reading it. The
  # binding and the relationship are judged before a missing condition, so a hint never names a
  # spelling that is refused itself.
  defp quantified!({quantifier, _meta, args} = ast, names, env) do
    case args do
      [{:<-, _arrow_meta, [binding, source]}, condition] ->
        name = binding_name!(binding, names, env, ast)
        lowered_source = source!(source, names, env)
        inner_names = %{names | bindings: [name | names.bindings]}

        {lowered_source, quantifier_condition!(condition, inner_names, env, ast)}

      [{:<-, _arrow_meta, [binding, source]}] ->
        name = binding_name!(binding, names, env, ast)
        _lowered_source = source!(source, names, env)

        if quantifier == :all do
          all_condition_error!(ast, Atom.to_string(name), source, env)
        end

        compile_error!(
          "#{Macro.to_string(ast)} binds a row no condition reads - write #{quantifier}(#{Macro.to_string(source)})",
          ast,
          env
        )

      [source] ->
        lowered_source = source!(source, names, env)

        if quantifier == :all do
          all_condition_error!(ast, "row", source, env)
        end

        {lowered_source, []}

      [source, _condition] ->
        unbound_condition_error!(ast, quantifier, source, names, env)

      _args when quantifier == :all ->
        compile_error!(
          "all takes a row bound to a relationship and a condition - all(task <- tasks, task.done == true) - got: #{Macro.to_string(ast)}",
          ast,
          env
        )

      _args ->
        compile_error!(
          "#{quantifier} takes a relationship, or a row bound to one and a condition - #{quantifier}(messages), #{quantifier}(message <- messages, message.author_id == #{names.user_value}) - got: #{Macro.to_string(ast)}",
          ast,
          env
        )
    end
  end

  # A condition reads the row its quantifier bound, which a list of predicates has no spelling for -
  # one built at runtime is a whole filter or policy condition in the data form. A list literal
  # carries no line, so the refusal is located at the quantifier.
  defp quantifier_condition!(condition, names, env, quantifier_ast) when is_list(condition) do
    quantifier_condition_error!(condition, quantifier_ast, names, env)
  end

  defp quantifier_condition!({:^, _meta, [_expr]} = condition, names, env, _quantifier_ast) do
    quantifier_condition_error!(condition, condition, names, env)
  end

  defp quantifier_condition!(condition, names, env, _quantifier_ast),
    do: predicate_list!(condition, names, env)

  @spec quantifier_condition_error!(Macro.t(), Macro.t(), map, Macro.Env.t()) :: no_return
  defp quantifier_condition_error!(ast, location_ast, names, env) do
    compile_error!(
      "a quantifier's condition is an expression, got: #{Macro.to_string(ast)} - #{names.runtime}",
      location_ast,
      env
    )
  end

  # A pinned bound stays as it's written, since a range takes only integers and holds no notation of
  # the lowering's own.
  defp range_bound!({:^, _meta, [expr]}, _names, _env), do: expr

  defp range_bound!(ast, names, env) do
    value!(ast, "a range bound is a literal or a pinned expression", names, env)
  end

  # A name as the row it is read on spells it, and how many quantifiers out that row is - nil for
  # anything that is no name, and a refusal for a row a quantifier binds, compared whole.
  defp reference!(ast, names, env) do
    if new_word?(ast, names),
      do: new_reference!(ast, names, env),
      else: written_reference!(ast, names, env)
  end

  defp reversed_hops({name, _meta, context} = ast) when is_atom(name) and is_atom(context) do
    if bare_name?(ast), do: [name], else: nil
  end

  defp reversed_hops({{:., _dot_meta, [left, field]}, meta, []}) when is_atom(field) do
    with true <- Keyword.get(meta, :no_parens, false),
         [_hop | _rest] = left_hops <- reversed_hops(left) do
      [field | left_hops]
    else
      _not_a_path -> nil
    end
  end

  defp reversed_hops(_ast), do: nil

  defp reversed_new_hops({:new, _meta, [arg]}), do: reversed_hops(arg)

  defp reversed_new_hops({:new, _meta, _args}), do: nil

  defp reversed_new_hops({{:., _dot_meta, [left, field]}, meta, []}) do
    left_hops = reversed_new_hops(left)

    if Keyword.get(meta, :no_parens, false) and left_hops != nil, do: [field | left_hops]
  end

  # The bare name a reference starts at - the reference is a bare name or a dot chain over one.
  defp root_name({name, _meta, context} = ast) when is_atom(name) and is_atom(context), do: ast

  defp root_name({:new, _meta, [arg]}), do: root_name(arg)

  defp root_name({{:., _dot_meta, [left, _field]}, _meta, []}), do: root_name(left)

  # The row a dot chain's first name reads on: a row a quantifier around the condition bound, as many
  # out as its place among the bindings, or else the queried row, as many out as there are bindings.
  defp root_row(root, bindings) do
    case Enum.find_index(bindings, &(&1 == root)) do
      nil -> {:queried, length(bindings)}
      index -> {:bound, index}
    end
  end

  # How a name inside a quantifier is spelled to read it on each row in scope, nearest first -
  # through the name each quantifier bound its row to, then bare for the queried row - so the stage
  # can name the spelling for the row that declares it, when the one written doesn't. A path, and a
  # name at the top of a filter, get none. A bare name a quantifier binds reads that row, so where
  # the name is one, the queried row has no spelling.
  defp row_spellings(ast, [_binding | _bindings] = bindings) do
    [root | rest] = hops = hops(ast)

    case if(root in bindings, do: rest, else: hops) do
      [name] ->
        bare = if name in bindings, do: [], else: [Atom.to_string(name)]

        Enum.map(bindings, &"#{&1}.#{name}") ++ bare

      _path ->
        []
    end
  end

  defp row_spellings(_ast, []), do: []

  # A name of the row the condition is about stands as it is, and one of a row above is wrapped with
  # how many quantifiers out it lies.
  defp scoped_name(name, levels) do
    name
    |> written_scoped(levels)
    |> Macro.escape()
  end

  # A search names the attribute it reads, the term it looks for, and optionally how the two are
  # matched - loosely, with case and accents folded, unless mode: :exact asks for the bytes. The
  # default mode is left out of the data form.
  defp search!({operator, _meta, args} = ast, names, env) do
    {left, right, mode} =
      case args do
        [left, right] -> {left, right, :loose}
        [left, right, opts] -> {left, right, search_mode!(opts, operator, env, ast)}
        _args -> search_arity_error!(ast, operator, env)
      end

    attribute = attribute!(left, names, env)
    operand = comparison_operand!(right, names, env)
    validate_distinct_sides!(ast, attribute, operand, names, env)

    search =
      if mode == :exact,
        do: {:{}, [], [operator, operand, [mode: :exact]]},
        else: {operator, operand}

    {attribute, search}
  end

  @spec search_arity_error!(Macro.t(), atom, Macro.Env.t()) :: no_return
  defp search_arity_error!(ast, operator, env) do
    compile_error!(
      "#{operator} takes an attribute, a search term and, optionally, mode: :exact - #{operator}(name, ^term) or #{operator}(name, ^term, mode: :exact) - got: #{Macro.to_string(ast)}",
      ast,
      env
    )
  end

  # The mode decides which value a search reads - the stored one or its folded form - so it is part
  # of the query's shape, and is written in place rather than pinned.
  defp search_mode!([mode: mode], _operator, _env, _ast) when mode in [:exact, :loose], do: mode

  defp search_mode!([mode: {:^, _meta, [_expr]} = mode], operator, env, _ast) do
    compile_error!(
      "#{operator} takes its mode option written in place, got: mode: #{Macro.to_string(mode)} - the mode decides what the query reads, so write mode: :loose or mode: :exact",
      mode,
      env
    )
  end

  defp search_mode!({:^, _meta, [_expr]} = opts, operator, env, _ast) do
    compile_error!(
      "#{operator} takes its mode option written in place, got: #{Macro.to_string(opts)} - the mode decides what the query reads, so write mode: :loose or mode: :exact",
      opts,
      env
    )
  end

  defp search_mode!(opts, operator, env, ast) do
    compile_error!(
      "#{operator} takes one option, mode: :loose (the default) or mode: :exact, got: #{Macro.to_string(opts)}",
      located(opts, ast),
      env
    )
  end

  defp self_comparison(operator, field, fix) do
    "compares #{field} with itself, #{self_comparison_answer(operator, field)}#{fix}"
  end

  defp self_comparison_answer(:==, _field), do: "which is always true"

  defp self_comparison_answer(operator, _field) when operator in [:!=, :<, :>],
    do: "which is always false"

  defp self_comparison_answer(operator, field) when operator in @set_field_operators,
    do: "which only says #{field} isn't nil"

  defp self_comparison_fix(operator, field) when operator in @set_field_operators,
    do: " - write #{field} != nil"

  defp self_comparison_fix(_operator, _field), do: ""

  # A keyword list and a pinned list are each a whole filter, so neither is one side of an and or
  # an or - the stage it would be joined to is a second filter call, and a disjunction holding one
  # is written in the data form whole. A condition takes no keyword list at all, so there one is
  # refused as the old spelling. Inside a quantifier's condition either is refused as its condition,
  # in a policy condition too - an equality hint there would name the row the quantifier is about.
  defp side!(ast, _operator, %{bindings: [_binding | _bindings]} = names, env)
       when is_list(ast) or (is_tuple(ast) and elem(ast, 0) == :^),
       do: quantifier_condition_error!(ast, ast, names, env)

  defp side!(ast, _operator, %{kind: :condition}, env) when is_list(ast),
    do: keyword_list_error!(ast, env)

  defp side!(ast, operator, names, env) when is_list(ast),
    do: whole_side!(ast, operator, names, env)

  defp side!({:^, _meta, [_expr]} = ast, operator, names, env),
    do: whole_side!(ast, operator, names, env)

  defp side!(ast, _operator, names, env), do: predicate_list!(ast, names, env)

  # A sort names attributes of the queried row only, so the hint's depth is always 0.
  defp sort_name_hints({name, meta, _context} = ast, env) do
    if bare_name?(ast) and variable?(ast, env) and not Keyword.get(meta, @pinnable_key, false) do
      [{:sort, 0, name, "a value from the surrounding code is pinned: ^#{name}", []}]
    else
      []
    end
  end

  defp sort_name_hints(_ast, _env), do: []

  # A source names the relationships to a set, read on the bound row its dot chain starts at or on
  # the queried row - always a list, since even one relationship is a list of hops.
  defp source!({:^, _meta, [_expr]} = ast, _names, env) do
    compile_error!(
      "a quantifier's source is a relationship written in place, got: #{Macro.to_string(ast)}",
      ast,
      env
    )
  end

  defp source!(ast, names, env) do
    if new_word?(ast, names) do
      ast
      |> new_hops!(names, env)
      |> scoped_name(length(names.bindings) + 1)
    else
      written_source!(ast, names, env)
    end
  end

  # A role or an operation on the stored row has an option of its own, which says it plainly.
  @spec stored_target_error!(Macro.t(), atom, Macro.t(), Macro.t(), Macro.Env.t()) :: no_return
  defp stored_target_error!(ast, word, asked, target, env) do
    compile_error!(
      "#{word} reads the row a change leads to, got: #{Macro.to_string(ast)} - #{stored_target_fix(word, asked, target)}",
      ast,
      env
    )
  end

  defp stored_target_fix(word, asked, target) do
    asked_spelled = Macro.to_string(asked)
    target_spelled = Macro.to_string(target)
    {option, scope} = stored_option(word)

    "write #{word}(#{asked_spelled}, new(#{target_spelled})), and the stored row goes in #{option}: {#{asked_spelled}, #{target_spelled}}, which #{scope}, so an or needs one allow line per alternative"
  end

  defp stored_option(:can), do: {"via", "applies to the whole line"}

  defp stored_option(:has_role),
    do: {"to", "applies to the whole line and holds on any one of its roles"}

  # String.starts_with?/2 and String.contains?/2 compare bytes, and the query operators ignore case
  # and accents unless asked not to, so the refusal names both spellings with what was written.
  @spec string_function_error!(Macro.t(), atom, list(Macro.t()), map, Macro.Env.t()) :: no_return
  defp string_function_error!(ast, operator, args, names, env) do
    Enum.each(args, &validate_hinted_new!(&1, names, env))

    written_args = Enum.map_join(args, ", ", &Macro.to_string/1)

    compile_error!(
      "String.#{operator}?/2 isn't available in #{names.subject} - write #{operator}(#{written_args}), which ignores case and accents, or #{operator}(#{written_args}, mode: :exact) to match byte for byte",
      ast,
      env
    )
  end

  defp tails_of([]), do: []

  defp tails_of(tail), do: [tail]

  # The hint names the given source, so a new() that can't be written there is refused first.
  @spec unbound_condition_error!(Macro.t(), atom, Macro.t(), map, Macro.Env.t()) :: no_return
  defp unbound_condition_error!(ast, quantifier, source, names, env) do
    validate_hinted_new!(source, names, env)

    compile_error!(
      "a quantifier binds the related row its condition reads, got: #{Macro.to_string(ast)} - write #{quantifier}(row <- #{Macro.to_string(source)}, ...) and read the row as row.<attribute>",
      ast,
      env
    )
  end

  @spec unsupported!(Macro.t(), map, Macro.Env.t(), String.t()) :: no_return
  defp unsupported!(ast, names, env, hint) do
    compile_error!(
      "unsupported expression in #{names.subject}: #{Macro.to_string(ast)} - #{names.subject} is #{names.shapes}#{hint}",
      ast,
      env
    )
  end

  # The user_id() call written anywhere in a keyword value the data form spells - an operator
  # tuple's operand, a membership list's element, a range bound - so the reason comes before the
  # hint for the expression it means, which would only be refused in turn. A pinned expression is
  # the surrounding code's own, so it is not looked into.
  defp user_id_call({:^, _meta, [_expr]}), do: nil

  defp user_id_call({:user_id, _meta, []} = call), do: call

  defp user_id_call(list) when is_list(list), do: Enum.find_value(list, &user_id_call/1)

  defp user_id_call({left, right}), do: user_id_call(left) || user_id_call(right)

  defp user_id_call({:{}, _meta, elems}), do: user_id_call(elems)

  defp user_id_call({operator, _meta, bounds}) when operator in @range_operators,
    do: user_id_call(bounds)

  defp user_id_call(_ast), do: nil

  # A refusal whose hint repeats the given node refuses first a new() that can't be written there:
  # on a line for another operation, around a value or inside a larger expression.
  defp validate_hinted_new!(ast, names, env) do
    cond do
      not new_in_value?(ast, names) -> :ok
      new_call?(ast) -> new_hops!(ast, names, env)
      true -> new_value_error!(ast, names, env)
    end
  end

  # Both sides naming the same field of the same row tell nothing about the row but whether the
  # field is set. The lowering spells each row its own way - a name of the row a condition is about
  # as it is, one of a row above wrapped in {:outer, levels, name} - so equal names are one field,
  # and the same name on two rows stays two. A pinned operand names no field. When the right side
  # starts at a variable of the surrounding code, or at a name marked pinnable, the pin it forgot is
  # the likelier meaning, so the fix names it - unless a quantifier around the comparison bound that
  # name to its row, which the variable can't be read as there.
  defp validate_distinct_sides!(
         {operator, _meta, [left, right | _opts]} = ast,
         name,
         operand,
         names,
         env
       ) do
    if operand == {:attribute, name} do
      field = Macro.to_string(left)
      {root, _meta, _context} = root_node = root_name(right)

      fix =
        if not new_call?(right) and root not in names.bindings and pinnable?(root_node, env) do
          " - a value from the surrounding code is pinned: #{pin_hint(right)}"
        else
          self_comparison_fix(operator, field)
        end

      compile_error!(
        "#{Macro.to_string(ast)} #{self_comparison(operator, field, fix)}",
        ast,
        env
      )
    end
  end

  # logged_in() is a condition of its own, never a side of a comparison, and user_id() != nil is how
  # asking whether a user is logged in is likely written - each refused in a condition with the
  # condition to write. A filter asks about no user, so it gets neither hint.
  defp validate_no_logged_in_comparison!(
         {operator, _meta, [left, right]},
         %{kind: :condition} = names,
         env
       ) do
    logged_in_fix = " - logged_in() is a condition of its own, write it without a comparison"
    user_id_fix = " - to ask whether a user is logged in, write logged_in()"

    cond do
      logged_in_call?(left) ->
        attribute!(left, names, env, logged_in_fix)

      logged_in_call?(right) ->
        compile_error!(
          "a comparison operand is #{names.operand}, got: #{Macro.to_string(right)}#{logged_in_fix}",
          right,
          env
        )

      user_id_not_nil?(operator, left, right) ->
        attribute!(left, names, env, user_id_fix)

      true ->
        :ok
    end
  end

  defp validate_no_logged_in_comparison!(_ast, _names, _env), do: :ok

  defp user_id_not_nil?(:!=, {:user_id, _meta, []}, nil), do: true

  defp user_id_not_nil?(:!=, nil, {:user_id, _meta, []}), do: true

  defp user_id_not_nil?(_operator, _left, _right), do: false

  defp logged_in_call?({:logged_in, _meta, args}) when is_list(args), do: true

  defp logged_in_call?(_ast), do: false

  defp value!({:^, _meta, [expr]}, _description, _names, _env), do: pinned_value(expr)

  defp value!({:user_id, _meta, []} = ast, _description, %{kind: :filter}, env),
    do: acting_user_error!(ast, env)

  defp value!(ast, description, names, env) do
    cond do
      new_in_value?(ast, names) -> new_value_error!(ast, names, env)
      literal?(ast) -> ast
      bare_name?(ast) -> forgotten_pin!(ast, description, names, env, "")
      true -> operand_error!(description, ast, env)
    end
  end

  defp source_name(name) when is_atom(name) and name not in [nil, true, false] do
    if Macro.classify_atom(name) == :identifier, do: Atom.to_string(name), else: inspect(name)
  end

  defp source_name(value), do: inspect(value)

  # An element of a list of names as it reads once the whole list is pinned - a bare name as the
  # atom it lowers to, a pinned expression without its pin, the tail after a `|` as written but
  # unpinned.
  defp pinned_list_element({:|, meta, [last, tail]}),
    do: {:|, meta, [pinned_list_element(last), unpinned(tail)]}

  defp pinned_list_element({:^, _meta, [expr]}), do: expr

  defp pinned_list_element({name, _meta, _context} = ast) when is_atom(name) do
    if bare_name?(ast), do: name, else: ast
  end

  defp pinned_list_element(ast), do: ast

  defp unpinned({:^, _meta, [expr]}), do: expr

  defp unpinned(ast), do: ast

  # Whether a variable of the surrounding code is bound under the bare name, looked up the way
  # Macro.Env.has_var?/2 keys it - by the counter a macro's hygiene gave it, or else by its context.
  defp variable?({name, meta, context}, env) do
    Macro.Env.has_var?(env, {name, Keyword.get(meta, :counter, context)})
  end

  @spec whole_side!(Macro.t(), :and | :or, map, Macro.Env.t()) :: no_return
  defp whole_side!(ast, :and, %{kind: :condition}, env) do
    compile_error!(
      "a pinned list of predicates is a whole condition, not one side of and, got: #{Macro.to_string(ast)} - put the other comparisons in the list",
      ast,
      env
    )
  end

  defp whole_side!(ast, :and, %{kind: :filter}, env) do
    compile_error!(
      "a keyword list or a pinned list of predicates is a whole filter, not one side of and, got: #{Macro.to_string(ast)} - pass it to a filter call of its own",
      ast,
      env
    )
  end

  defp whole_side!(ast, :or, %{kind: :condition}, env) do
    compile_error!(
      "a pinned list of predicates is a whole condition, not one side of or, got: #{Macro.to_string(ast)} - put the whole disjunction in the list: [or: [predicates, predicates]]",
      ast,
      env
    )
  end

  defp whole_side!(ast, :or, %{kind: :filter}, env) do
    compile_error!(
      "a keyword list or a pinned list of predicates is a whole filter, not one side of or, got: #{Macro.to_string(ast)} - write the alternative as an expression, or put the whole disjunction in a pinned list: [or: [predicates, predicates]]",
      ast,
      env
    )
  end

  defp written_as(expression), do: "write it as an expression: #{Macro.to_string(expression)}"

  # The name a reference is written as in the data form - its row's, wrapped with how many
  # quantifiers out that row is - or nil for anything that is no name, and for a bound row alone.
  # reference!/3 lowers through it, so a hint names what the lowering wrote.
  defp written_name(ast, bindings) do
    case hops(ast) do
      [root | rest] = hops ->
        case root_row(root, bindings) do
          {:queried, levels} -> written_scoped(local_name(hops), levels)
          {:bound, _levels} when rest == [] -> nil
          {:bound, levels} -> written_scoped(local_name(rest), levels)
        end

      nil ->
        nil
    end
  end

  # The paths a keyword value naming relationships would be written as - nil when the value names
  # anything else.
  defp written_paths(prefix, atom) when is_atom(atom) and atom not in [nil, true, false],
    do: ["#{prefix}.#{atom}"]

  defp written_paths(prefix, [_element | _rest] = list) do
    paths = Enum.map(list, &written_paths(prefix, &1))

    if Enum.any?(paths, &is_nil/1), do: nil, else: List.flatten(paths)
  end

  defp written_paths(prefix, {key, value}) when is_atom(key),
    do: written_paths("#{prefix}.#{key}", value)

  defp written_paths(prefix, ast) do
    case hops(ast) do
      nil -> nil
      hops -> [Enum.join([prefix | hops], ".")]
    end
  end

  defp written_reference!(ast, names, env) do
    case {written_name(ast, names.bindings), hops(ast)} do
      {nil, [root]} ->
        bound_row_error!(root, "compare one of its attributes: #{root}.<attribute>", ast, env)

      {name, _hops} ->
        if name, do: Macro.escape(name)
    end
  end

  defp written_scoped(name, 0), do: name

  defp written_scoped(name, levels), do: {:outer, levels, name}

  defp written_source!(ast, names, env) do
    case hops(ast) do
      nil ->
        compile_error!(
          "a quantifier's source is a relationship or a path to one, got: #{Macro.to_string(ast)}",
          ast,
          env
        )

      [root | rest] = hops ->
        case root_row(root, names.bindings) do
          {:queried, levels} ->
            scoped_name(hops, levels)

          {:bound, _levels} when rest == [] ->
            bound_row_error!(
              root,
              "a quantifier's source is a relationship: #{root}.<relationship>",
              ast,
              env
            )

          {:bound, levels} ->
            scoped_name(rest, levels)
        end
    end
  end
end
