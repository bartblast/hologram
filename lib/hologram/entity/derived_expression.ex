defmodule Hologram.Entity.DerivedExpression do
  @moduledoc false

  # Lowers the function of a derived field to the body its definition function runs. The function's
  # arguments name fields of the row, which has no values while the definition is built, so every
  # place the body reads one is rewritten to Hologram.Entity.Derived.field/2 - a stand-in that
  # becomes a query over the row's set, a name of the row in a condition, or a row to read further
  # through. What the body computes with them is rewritten to the Derived calls that build a
  # definition: <> to concat/1, if to if_value/3, and a condition to condition/2, its comparisons
  # lowered to the filter data form here, so Stage judges them at resolution as it judges a filter.
  #
  # Inside a query a bare name is the queried row's, so the rewrite reads the body in two modes: an
  # Elixir position (the body, a stage's source, a pinned expression) reads the arguments, a query
  # position (a stage's other arguments, outside a pin) is left to the Hologram.Query macros as
  # written.
  #
  # A body whose outermost part is a query stage is a query, and so is one query(...) wraps, which an
  # operator or if needs. A module attribute is pinned in a query wherever it stands, so there a pin is
  # read in an Elixir position too.
  #
  # A body whose outermost part calls a query builder is Elixir instead: the call's arguments take
  # fields, constants, module attributes written plain and other such calls, but nothing only a query
  # computes, at any depth.
  #
  # A derived field is computed by the database, so anything else is refused at its line: Elixir
  # over a row is a plain def in the module. A def a derived body calls is a query builder, held to
  # the query vocabulary by the build's walk.

  alias Hologram.Entity.Derived
  alias Hologram.Query.Expression
  alias Hologram.Query.Words

  @comparison_operators [:!=, :<, :<=, :==, :>, :>=]

  # The applications shipped with Elixir itself - a call into one computes in Elixir, never in a
  # query, and so does a call into an Erlang module.
  @elixir_apps [:eex, :elixir, :ex_unit, :iex, :logger, :mix]

  # Forms that are no call, named as written rather than by an arity.
  @special_forms [
    :%,
    :%{},
    :&,
    :<<>>,
    :^,
    :__block__,
    :case,
    :cond,
    :fn,
    :for,
    :quote,
    :receive,
    :try,
    :unless,
    :unquote,
    :with,
    :{}
  ]

  @quantifiers [:all, :any, :none]

  # What only a query computes, so a call's arguments don't take it outside one.
  @query_operators [:<>, :and, :if, :in, :not, :or | @comparison_operators]

  # The two-argument functions use Hologram.DB reserves for query words.
  @reserved_names [:average, :inverse, :most_common, :sum]

  # What the refusal of a call to a function named like a query stage goes on with. It's also how a
  # refusal that says so already is told, so one nested in another such call says it once.
  @query_word_hint_start " here, so wrap the whole body in query(...) for the query word "

  @search_operators [:contains, :starts_with]

  # The meta key marking a call the lowering read as a query stage, so qualify_stages/1 can tell it
  # from a call to a function of the same name.
  @stage_key :hologram_stage

  # The query stages a derived body reads its rows with, by the number of arguments each takes.
  @stages [count: 1, filter: 2, include: 2, one: 1, skip: 2, sort: 2, take: 2]

  # Each comparison operator with the one that compares the same with the sides swapped.
  @turned_operators %{!=: :!=, <: :>, <=: :>=, ==: :==, >: :<, >=: :<=}

  @vocabulary_reason "a derived field is query vocabulary, evaluated by the database - Elixir over a row is a plain def in the module, called where the row is used"

  @doc """
  Lowers the given derived field's function to the names its head binds, the body its definition
  function runs and whether that body calls a query builder - a function of another module, of a
  module the entity type imports it from, or of the entity type's own.

  The env is the declaration's, and `end_env` the one at the end of the module, where an import
  written below the declaration is in force. `defines?` tells whether the module defines the given
  function, which is known only once its body has run, and `attribute_values` holds what the module
  attributes the function reads (see `module_attributes/1`) held at the declaration.

  `query(...)` around the whole body marks it as a query, and what it wraps is lowered as the body. A
  body whose outermost part is an operator or `if` needs it, and one whose outermost part is a query
  stage is a query without it. A module attribute is always pinned in a query, and a literal can be. A
  body of only a module attribute is a constant, which takes no pin.

  An argument read in the body becomes a `Hologram.Entity.Derived.field/2` call naming the field, a
  dot chain on one names the path, a pipe is unpiped, a module attribute becomes its value, and an
  alias its module. `<>` becomes `Derived.concat/1` over its flattened operands, `if` becomes
  `Derived.if_value/3`, and a condition - all `query(...)` wraps, or the condition of `if` - becomes
  `Derived.condition/2` over its comparisons in the filter data form.

  A local call named like a query stage is that stage, marked for `qualify_stages/1`, unless the
  module defines a function of that name and arity or imports one from a module other than
  Hologram.Query. Then it calls that function, at any depth, but inside `query(...)` it's still the
  stage. Any other local call is a query builder, which the module imports or defines.

  A body whose outermost part is a call to such a function, rather than a stage, is Elixir unless
  `query(...)` wraps it. Its arguments, and those of the calls in them, take fields, constants, module
  attributes without a pin and other such calls.

  Raises Hologram.CompileError, located at the offending node, on anything else: an operator or `if`
  as the outermost part of a body without `query(...)`, or a query stage, an operator or `if` in the
  arguments of such a call (each naming `query(...)`, unless the lowering refuses the body inside it
  too, which is raised instead), a pin in those arguments or around the whole body (naming the plain
  spelling), a module attribute without a pin in a query (naming the pinned spelling), a local
  binding, a call into Elixir's or Erlang's own modules, an imported one included, a local call to a
  function the module neither defines nor imports, that it both defines and imports, that it imports
  from two modules (naming them), or that an import below the declaration brings in, a call the
  module's function named like a query stage can't take (naming where that function comes from), a
  function of Hologram.Query that is no stage a derived body calls, a query builder where a value
  goes, a query starting from an entity type, a condition anywhere but as all `query(...)` wraps and
  in `if`, a comparison of something that is no field, a comparison of a field with itself (naming
  what it always answers), `query(...)` around only a part of the body, or beside a `query/1` the
  module defines or imports, a pipe into `query` without parentheses when it does neither, a pinned
  field where its plain name reads it, `user_id()` in a query, a pinned name or path on the right
  side of a query's comparison or search whose first name is a row a quantifier binds or no argument
  (naming the spelling that reads the field), and a name no argument binds, located at the head.
  """
  @spec function(
          Macro.t(),
          Macro.t(),
          Macro.Env.t(),
          Macro.Env.t(),
          ({atom, arity} -> boolean),
          %{atom => any}
        ) :: {list(atom), Macro.t(), boolean}
  def function(
        name,
        {:fn, meta, [{:->, arrow_meta, [args, body]}]},
        env,
        end_env,
        defines?,
        attribute_values
      ) do
    names = Enum.map(args, fn {arg_name, _meta, _context} -> arg_name end)
    regrouped_body = Macro.prewalk(body, &regroup_pipe/1)

    state = %{
      attribute_values: attribute_values,
      bindings: [],
      body: regrouped_body,
      defines?: defines?,
      elixir_body?: false,
      end_env: end_env,
      env: env,
      field: "derived field #{Macro.to_string(name)} in #{inspect(env.module)}",
      head_line: arrow_meta[:line] || meta[:line] || env.line,
      marked?: false,
      names: names,
      plain_attributes?: false
    }

    lowered_body = body(regrouped_body, state)

    {names, lowered_body, builder_call?(lowered_body)}
  rescue
    error in Hologram.CompileError ->
      reraise Words.add_backfill_only_hint(error, body), __STACKTRACE__
  end

  @doc """
  Returns the module attributes the given derived field's function reads, each name with the AST of
  its first read.
  """
  @spec module_attributes(Macro.t()) :: %{atom => Macro.t()}
  def module_attributes(definition) do
    {_definition, reads} =
      Macro.prewalk(definition, %{}, fn
        {:@, _meta, [{name, _name_meta, context}]} = ast, reads
        when is_atom(name) and is_atom(context) ->
          {ast, Map.put_new(reads, name, ast)}

        ast, reads ->
          {ast, reads}
      end)

    reads
  end

  @doc """
  Returns the given lowered body with its query stages called through Hologram.Query, so they need no
  import, which a function of the same name the module defines or imports would conflict with.
  """
  @spec qualify_stages(Macro.t()) :: Macro.t()
  def qualify_stages(lowered_body) do
    Macro.prewalk(lowered_body, fn ast ->
      if stage_call?(ast) do
        {stage, marked_meta, args} = ast

        # The walk goes on into the dot call, so a mark left on it would be rewritten forever.
        meta = Keyword.delete(marked_meta, @stage_key)

        {{:., meta, [Hologram.Query, stage]}, meta, args}
      else
        ast
      end
    end)
  end

  @doc """
  Validates that the given derived field's function holds no unquote or unquote_splicing of its own.
  The function is read once the module body has run, when what an unquote names is gone. One in a
  macro's quote around the whole declaration has been filled in before.

  Returns :ok, or raises Hologram.CompileError located at the unquote.
  """
  @spec validate_no_unquote!(Macro.t(), Macro.t(), Macro.Env.t()) :: :ok
  def validate_no_unquote!(name, definition, env) do
    Macro.prewalk(definition, fn ast ->
      if unquote_name = unquote_name(ast) do
        compile_error!(
          "derived field #{Macro.to_string(name)} in #{inspect(env.module)} uses #{unquote_name} - a derived field's function reads a value of the module body through a module attribute, pinned in a query: ^@name",
          ast,
          %{env: env}
        )
      end

      ast
    end)

    :ok
  end

  # Adds what the name of the given call stands for and how to write the query word, unless the refusal
  # of a call in its arguments says so already.
  defp add_query_word_hint(error, {name, _meta, args}, taken_by, state) do
    if String.contains?(error.message, @query_word_hint_start) do
      error
    else
      message =
        "#{error.message} - #{name}/#{length(args)} is #{taken_by_description(taken_by)}#{@query_word_hint_start}#{name}#{query_remedy(state)}"

      %{error | message: message}
    end
  end

  # Elixir refuses a call to a name two imports bring in too. A reserved name can't be called
  # unqualified at all, so the refusal says which import to change.
  @spec ambiguous_import_error!(atom, arity, Macro.metadata(), list(module), map) :: no_return
  defp ambiguous_import_error!(name, arity, meta, modules, state) do
    if name in @reserved_names and Hologram.Query in modules do
      others =
        modules
        |> List.delete(Hologram.Query)
        |> Enum.map_join(", ", &inspect/1)

      compile_error!(
        "#{state.field} calls #{name}/#{arity}, imported from #{others}, which is reserved for a query word by use Hologram.DB - rename the function or leave it out of the import",
        {name, meta, []},
        state
      )
    end

    compile_error!(
      "#{state.field} calls #{name}/#{arity}, imported from #{Enum.map_join(modules, " and ", &inspect/1)} - call it through its module or leave it out of all but one import",
      {name, meta, []},
      state
    )
  end

  defp body(ast, state) do
    if marker = find_marker(ast), do: validate_query_untaken!(marker, state)

    validate_marker_parentheses!(ast, state)

    {inner, marked?} =
      case marked_inner(ast) do
        {inner} -> {inner, true}
        nil -> {ast, false}
      end

    if nested_marker = find_marker(inner) do
      compile_error!(
        "#{state.field} holds query(...) in a part of its body - query(...) wraps the whole body of a derived field, got: #{Macro.to_string(ast)}",
        nested_marker,
        state
      )
    end

    body_expression(inner, %{state | marked?: marked?})
  end

  # The whole body: a condition, which makes a boolean field, or anything an Elixir position takes.
  # Unless query(...) wraps it, its outermost part decides how it's read: one that calls a function is
  # Elixir, an operator or if is refused, and a module attribute is a constant, which takes no pin.
  defp body_expression({:__block__, _meta, [ast]}, state), do: body_expression(ast, state)

  defp body_expression({:|>, _meta, [left, right]}, state) do
    left
    |> Macro.pipe(right, 0)
    |> body_expression(state)
  end

  defp body_expression(ast, %{marked?: true} = state) do
    if condition?(ast), do: condition_call(ast, state), else: elixir_position(ast, :query, state)
  end

  # What the pin holds is read as the whole body first, so dropping the pin is only told when that is
  # taken.
  defp body_expression({:^, _meta, [expr]} = pin, state) do
    body_expression(expr, %{state | body: expr})

    drop_pin_error!(pin, state)
  end

  defp body_expression(ast, state) do
    cond do
      query_operator?(ast) ->
        unmarked_operator_error!(ast, state)

      function_call?(ast, state) ->
        validate_unmixed!(ast, state)

        elixir_position(ast, :query, %{state | elixir_body?: true, plain_attributes?: true})

      module_attribute?(ast) ->
        module_attribute_value(ast, state)

      true ->
        elixir_position(ast, :query, state)
    end
  end

  # An argument of a query builder takes a list written out, like any other literal. A list elsewhere
  # stands only on the right side of in. A value <> or if computes from the row is refused, since the
  # builder builds its query before any row is read.
  defp builder_argument({:__block__, _meta, [ast]}, state), do: builder_argument(ast, state)

  defp builder_argument({:|>, _meta, [left, right]}, state) do
    left
    |> Macro.pipe(right, 0)
    |> builder_argument(state)
  end

  defp builder_argument({:^, _meta, [expr]} = pin, state) when is_list(expr) do
    cond do
      not written_out?(expr) -> elixir_position(pin, :query, state)
      state.elixir_body? -> drop_pin_error!(pin, state)
      true -> builder_argument(expr, state)
    end
  end

  defp builder_argument(ast, state) do
    cond do
      computed_value?(ast) ->
        compile_error!(
          "#{state.field} passes #{Macro.to_string(ast)} to a query builder - a query builder takes fields, constants and queries, not a value computed from the row",
          ast,
          state
        )

      is_list(ast) and written_out?(ast) ->
        Macro.expand_literals(ast, state.env)

      true ->
        elixir_position(ast, :query, state)
    end
  end

  # Whether the given lowered body calls a query builder - the build resolves such a body by
  # following the builder, so it is told which fields need that. A builder stands only where a query
  # goes: as the body, or as the source of a stage, which can itself be an operand of <> or a branch of
  # if. The lowering names a builder of another module by the module itself, an imported one included,
  # where the calls it writes itself name Hologram.Entity.Derived by its alias, and the module's own
  # builder stays a local call. An attribute's value can be a special form, like a map, and a signed
  # number is an operator's call.
  defp builder_call?({{:., _dot_meta, [module, _function]}, _meta, args})
       when is_atom(module) and is_list(args),
       do: true

  defp builder_call?({{:., _dot_meta, [_derived, :concat]}, _meta, [operands]}),
    do: Enum.any?(operands, &builder_call?/1)

  defp builder_call?({{:., _dot_meta, [_derived, :if_value]}, _meta, [_condition | branches]}),
    do: Enum.any?(branches, &builder_call?/1)

  defp builder_call?({name, _meta, args} = ast) when is_atom(name) and is_list(args) do
    if stage_call?(ast) do
      builder_call?(hd(args))
    else
      name not in @special_forms and not Macro.operator?(name, length(args))
    end
  end

  defp builder_call?(_lowered_body), do: false

  # The module a query builder call goes to - refused when the call computes in Elixir instead: a
  # call into Elixir's or Erlang's own modules, or on what is no module - or names a query stage
  # through its module.
  defp builder_module!({{:., _dot_meta, [target, function]}, _meta, args} = ast, state) do
    module = remote_module(target, state)
    spelled = "#{Macro.to_string(target)}.#{function}/#{length(args)}"

    if module == nil or own_module?(module) do
      vocabulary_error!("calls #{spelled}", ast, state)
    end

    if module == Hologram.Query do
      compile_error!(
        "#{state.field} calls #{spelled} - a derived field calls the query stages unqualified: #{function}(...)",
        ast,
        state
      )
    end

    module
  end

  @spec compile_error!(String.t(), Macro.t(), map) :: no_return
  defp compile_error!(message, ast, state) do
    raise Hologram.CompileError, message: message, file: state.env.file, line: line(ast, state)
  end

  defp computed_value?({:<>, _meta, [_left, _right]}), do: true

  defp computed_value?({:if, _meta, [_condition, clauses]}), do: do_clause?(clauses)

  defp computed_value?(_ast), do: false

  defp concat_operands({:<>, _meta, [left, right]}),
    do: concat_operands(left) ++ concat_operands(right)

  defp concat_operands(ast), do: [ast]

  defp condition?({operator, _meta, [_left, _right]})
       when operator in @comparison_operators or operator in [:and, :in, :or],
       do: true

  defp condition?({:not, _meta, [{:in, _in_meta, [_left, _right]}]}), do: true

  defp condition?(_ast), do: false

  defp condition_call(ast, state) do
    predicates = predicates(ast, state)

    quote do
      Derived.condition(unquote(state.env.module), unquote(predicates))
    end
  end

  # The name a comparison reads on its left: an argument, or a dot chain on one - the row's own
  # names, so the condition reads as a filter over the row. A refusal is located at the comparison,
  # since a value carries no line of its own.
  defp condition_name!(ast, comparison, state) do
    value = unpinned!(ast, state)
    path = field_path(value, state)

    cond do
      path != nil ->
        name_of(path)

      literal?(value) or module_attribute?(value) or pinned_struct?(ast) ->
        compile_error!(
          "#{state.field} compares #{Macro.to_string(ast)} on the left - a comparison reads a field on its left and what it is compared with on its right#{turned_comparison(comparison, state)}",
          comparison,
          state
        )

      true ->
        compile_error!(
          "#{state.field} compares #{Macro.to_string(ast)} - compare a derived field instead: declare #{Macro.to_string(ast)} as one and read it here",
          comparison,
          state
        )
    end
  end

  # What a comparison reads on its right: a value, a ^@attribute or another field of the row.
  defp condition_operand!(ast, comparison, state) do
    validate_attribute_pinned!(ast, state)

    value = unpinned!(ast, state)

    cond do
      module_attribute?(value) ->
        module_attribute_value(value, state)

      literal?(value) or pinned_struct?(ast) ->
        value

      path = field_path(value, state) ->
        {:attribute, name_of(path)}

      remote_call?(ast) ->
        scalar_builder_error!(ast, state)

      local_call?(ast) ->
        local_call(ast, :scalar, state)

      true ->
        compile_error!(
          "#{state.field} compares with #{Macro.to_string(ast)} - the other side of a comparison is a value, a ^@attribute or a field",
          comparison,
          state
        )
    end
  end

  defp described_use({name, _meta, args}) when is_atom(name) and is_list(args) do
    case Atom.to_string(name) do
      "sigil_" <> letter -> "uses the sigil ~#{letter}"
      _spelled when name in @special_forms -> "uses #{name}"
      spelled -> "calls #{spelled}/#{length(args)}"
    end
  end

  defp described_use(ast), do: "holds #{Macro.to_string(ast)}"

  defp do_clause?(clauses) when is_list(clauses),
    do: Enum.any?(clauses, &match?({:do, _then}, &1))

  defp do_clause?(_clauses), do: false

  @spec drop_pin_error!(Macro.t(), map) :: no_return
  defp drop_pin_error!({:^, _meta, [expr]} = pin, state) do
    spelled = Macro.to_string(expr)

    compile_error!(
      "#{state.field} pins #{spelled} outside a query - a value is written plain there, so drop the pin: #{spelled}",
      pin,
      state
    )
  end

  defp elixir_position({:|>, _meta, [left, right]}, where, state) do
    left
    |> Macro.pipe(right, 0)
    |> elixir_position(where, state)
  end

  defp elixir_position({:@, _meta, [{_name, _name_meta, context}]} = ast, _where, state)
       when is_atom(context) do
    validate_attribute_pinned!(ast, state)

    module_attribute_value(ast, state)
  end

  # What the pin holds is read first, so dropping the pin is only told when that is taken.
  defp elixir_position({:^, _meta, [expr]} = pin, where, %{elixir_body?: true} = state) do
    elixir_position(expr, where, state)

    drop_pin_error!(pin, state)
  end

  defp elixir_position({:^, _meta, [_expr]} = ast, where, state) do
    value = unpinned!(ast, state)

    if pinned_struct?(ast),
      do: value,
      else: elixir_position(value, where, %{state | plain_attributes?: true})
  end

  defp elixir_position({:__aliases__, _meta, _segments} = ast, _where, state) do
    compile_error!(
      "#{state.field} reads #{Macro.to_string(ast)} - a derived field's query starts from a relationship of the row, so write it through an argument",
      ast,
      state
    )
  end

  defp elixir_position({name, _meta, context}, _where, state)
       when is_atom(name) and is_atom(context) do
    if name in state.names do
      field_call([name], state)
    else
      unbound_error!(name, state)
    end
  end

  defp elixir_position({{:., _dot_meta, [_left, _field]}, _meta, []} = ast, where, state) do
    case Expression.hops(ast) do
      [root | _rest] = path when is_atom(root) ->
        if root in state.names, do: field_call(path, state), else: unbound_error!(root, state)

      nil ->
        remote_call(ast, where, state)
    end
  end

  defp elixir_position({{:., _dot_meta, [_module, _function]}, _meta, args} = ast, where, state)
       when is_list(args) do
    remote_call(ast, where, state)
  end

  defp elixir_position({:<>, _meta, [_left, _right]} = ast, _where, state) do
    operands =
      ast
      |> concat_operands()
      |> Enum.map(&elixir_position(&1, :scalar, state))

    quote do
      Derived.concat(unquote(operands))
    end
  end

  defp elixir_position({:if, _meta, [_condition, clauses]} = ast, where, state)
       when is_list(clauses) do
    if do_clause?(clauses), do: if_call(ast, state), else: local_call(ast, where, state)
  end

  defp elixir_position({:=, _meta, [left, _right]} = ast, _where, state) do
    compile_error!(
      "#{state.field} binds #{Macro.to_string(left)} - a derived field's body is one expression, with nothing bound along the way",
      ast,
      state
    )
  end

  defp elixir_position({:__block__, _meta, expressions}, where, state)
       when is_list(expressions) do
    case Enum.find(expressions, &match?({:=, _meta, [_left, _right]}, &1)) do
      nil when length(expressions) == 1 ->
        elixir_position(hd(expressions), where, state)

      nil ->
        compile_error!(
          "#{state.field} has a body of #{length(expressions)} expressions - a derived field's body is one expression",
          hd(expressions),
          state
        )

      binding ->
        elixir_position(binding, where, state)
    end
  end

  defp elixir_position({operator, _meta, [_left, _right]} = ast, _where, state)
       when operator in @comparison_operators or operator in [:and, :in, :or] do
    misplaced_condition_error!(ast, state)
  end

  defp elixir_position({:not, _meta, [{:in, _in_meta, [_left, _right]}]} = ast, _where, state) do
    misplaced_condition_error!(ast, state)
  end

  defp elixir_position({sign, _meta, [number]} = ast, _where, _state)
       when sign in [:+, :-] and is_number(number),
       do: ast

  defp elixir_position({stage, meta, [source | rest] = args} = ast, where, state)
       when is_atom(stage) and is_list(args) do
    arity = length(args)

    cond do
      {stage, arity} not in @stages ->
        local_call(ast, where, state)

      taken_by = not state.marked? && stage_taken_by(ast, state) ->
        taken_stage_call(ast, taken_by, where, state)

      true ->
        use_stage_import(stage, meta, arity, state)

        {stage, Keyword.put(meta, @stage_key, true),
         [elixir_position(source, :query, state) | Enum.map(rest, &query_position(&1, state))]}
    end
  end

  defp elixir_position({name, _meta, []} = ast, where, state) when is_atom(name) do
    local_call(ast, where, state)
  end

  defp elixir_position(ast, _where, _state)
       when is_atom(ast) or is_number(ast) or is_binary(ast),
       do: ast

  defp elixir_position(ast, _where, state) when is_list(ast) do
    compile_error!(
      "#{state.field} holds the list #{Macro.to_string(ast)} - a list of values stands only on the right side of in",
      ast,
      state
    )
  end

  defp elixir_position(ast, _where, state) do
    vocabulary_error!(described_use(ast), ast, state)
  end

  # A name use Hologram.DB reserves says so itself, since the module's own function of that name
  # has to be renamed, which the refusal of a call into Hologram.Query wouldn't tell.
  defp expand_reserved(Hologram.Query, {name, _meta, [_left, _right]} = ast, state)
       when name in @reserved_names do
    Macro.expand(ast, %{state.env | line: line(ast, state)})
  end

  defp expand_reserved(_module, ast, _state), do: ast

  defp field_call(path, state) do
    quote do
      Derived.field(unquote(state.env.module), unquote(path))
    end
  end

  # The path of fields an argument or a dot chain on one reads - nil for anything else.
  defp field_path({name, _meta, context}, state) when is_atom(name) and is_atom(context) do
    if name in state.names, do: [name], else: unbound_error!(name, state)
  end

  defp field_path({{:., _dot_meta, [_left, _field]}, _meta, []} = ast, state) do
    case Expression.hops(ast) do
      [root | _rest] = path when is_atom(root) ->
        if root in state.names, do: path, else: unbound_error!(root, state)

      nil ->
        nil
    end
  end

  defp field_path(_ast, _state), do: nil

  # The outermost query(...) in the given code, piped or not, or nil when it holds none. Each pipe is
  # unpiped on the way, since the right side of one is a call short of its first argument.
  defp find_marker(ast) do
    {_ast, marker} =
      Macro.prewalk(ast, nil, fn node, marker ->
        call = unpiped(node)

        {call, marker || if(match?({:query, _meta, [_inner]}, call), do: call)}
      end)

    marker
  end

  # Whether the given outermost part of a body calls a function, so the body is Elixir: one of another
  # module, or a local one, which a query stage is only when its name is taken.
  defp function_call?({{:., _dot_meta, [_left, _name]}, _meta, args} = ast, _state)
       when is_list(args),
       do: args != [] or Expression.hops(ast) == nil

  defp function_call?(ast, state) do
    if named_like_stage?(ast), do: stage_taken_by(ast, state) != nil, else: local_call?(ast)
  end

  defp if_call({:if, _meta, [condition, clauses]} = ast, state) do
    if not condition?(condition) do
      compile_error!(
        "#{state.field} branches on #{Macro.to_string(condition)} - the condition of if compares fields with ==, !=, <, <=, >, >=, in and not in, joined by and and or",
        ast,
        state
      )
    end

    if not Keyword.keyword?(clauses) or Keyword.keys(clauses) -- [:do, :else] != [] do
      vocabulary_error!("uses if with #{Macro.to_string(clauses)}", ast, state)
    end

    then_branch = elixir_position(Keyword.fetch!(clauses, :do), :scalar, state)
    else_branch = elixir_position(Keyword.get(clauses, :else), :scalar, state)
    condition = condition_call(condition, state)

    quote do
      Derived.if_value(unquote(condition), unquote(then_branch), unquote(else_branch))
    end
  end

  @spec import_below_error!(Macro.t(), map) :: no_return
  defp import_below_error!({name, _meta, args} = ast, state) do
    compile_error!(
      "#{state.field} calls #{name}/#{length(args)}, which an import changes between the field and the end of the module - put the import at the top of the module",
      ast,
      state
    )
  end

  # Whether an import written below the declaration brings in the function the given local call names.
  # The body is read by the imports at the declaration, so the call would silently mean something else
  # than the same call at the end of the module.
  defp import_below?({name, meta, args}, state) do
    arity = length(args)

    importing_modules(state.end_env, name, meta, arity) --
      importing_modules(state.env, name, meta, arity) != []
  end

  # Resolved through expand_import/5 rather than looked up, since the call is written out as a
  # remote one: the expansion is what tells the compiler the import is used, so it doesn't warn
  # that it is unused. A stage name gets here only when it's a function's, so the import of the stage
  # is left out, or the two would be ambiguous.
  defp imported_module(name, meta, arity, state) do
    env = if {name, arity} in @stages, do: without_query_import(state.env), else: state.env

    case Macro.Env.expand_import(env, meta, name, arity, allow_locals: false) do
      {:function, module, _name} ->
        module

      {:macro, module, _expander} ->
        module

      {:error, {:ambiguous, modules}} ->
        ambiguous_import_error!(name, arity, meta, modules, state)

      {:error, _reason} ->
        nil
    end
  end

  # The modules the given env imports the function from, Hologram.Query left out, whose import of a
  # query word changes nothing. The call's own meta counts too, since code from a macro's quote
  # carries the imports in force there.
  defp importing_modules(env, name, meta, arity) do
    expansion =
      env
      |> without_query_import()
      |> Macro.Env.expand_import(meta, name, arity, allow_locals: false)

    modules =
      case expansion do
        {:function, module, _name} -> [module]
        {:macro, module, _expander} -> [module]
        {:error, {:ambiguous, modules}} -> modules
        {:error, _reason} -> []
      end

    List.delete(modules, Hologram.Query)
  end

  # The node's line, or the declaration's for a node that carries none - a literal list or tuple.
  defp line({_head, meta, _args}, state) when is_list(meta), do: meta[:line] || state.env.line

  defp line(_ast, state), do: state.env.line

  # A value written out: an atom, a string or a number, a signed one included - -1 is a call to -
  # in the AST.
  defp literal?({sign, _meta, [number]}) when sign in [:+, :-], do: is_number(number)

  defp literal?(ast), do: is_atom(ast) or is_number(ast) or is_binary(ast)

  # A local call that isn't read as a query stage calls a function the module imports or its own. An
  # import from another module of the project is a query builder like any call into it, one from
  # Elixir or Erlang computes in Elixir, and a stage the module imports from Hologram.Query but a
  # derived body can't call stays refused. A call to the module's own function is a query builder
  # too, and one to a function the module neither defines nor imports is Elixir the body can't compute.
  defp local_call({name, meta, args} = ast, where, state) do
    arity = length(args)

    if name in @special_forms or sigil?(name) or Macro.operator?(name, arity) do
      vocabulary_error!(described_use(ast), ast, state)
    end

    validate_unambiguous!(ast, state)

    cond do
      import_below?(ast, state) ->
        import_below_error!(ast, state)

      module = imported_module(name, meta, arity, state) ->
        expand_reserved(module, ast, state)

        if module == Hologram.Query or own_module?(module) do
          vocabulary_error!(described_use(ast), ast, state)
        end

        # An import requires its module, but one from a macro's quote doesn't require it in this module,
        # which a call to a macro through its module needs.
        call_meta = Keyword.put(meta, :required, true)

        elixir_position({{:., meta, [module, name]}, call_meta, args}, where, state)

      true ->
        own_builder_call(ast, where, state)
    end
  end

  # A call written without a module that local_call/3 judges: what the AST spells as a call but is
  # a stage, an operator, a special form, a sigil or an alias is judged where it is met.
  defp local_call?({name, _meta, args}) when is_atom(name) and is_list(args) do
    arity = length(args)

    name not in [:__aliases__ | @special_forms] and {name, arity} not in @stages and
      not sigil?(name) and not Macro.operator?(name, arity)
  end

  defp local_call?(_ast), do: false

  # What query(...) wraps, in a tuple since the wrapped expression can be nil, or nil when the given
  # code isn't marked.
  defp marked_inner({:__block__, _meta, [ast]}), do: marked_inner(ast)

  defp marked_inner(ast) do
    case unpiped(ast) do
      {:query, _meta, [inner]} -> {inner}
      _other -> nil
    end
  end

  # How to write a body that has to be a query as a whole, the given calls in it being to functions named
  # like a query stage. Such a call can be meant for the function, so how to call that is told too.
  defp marker_remedy(taken_calls, state) do
    words =
      taken_calls
      |> Enum.map(fn {{name, _meta, args}, taken_by} ->
        {function, remedy} =
          if taken_by == :definition,
            do: {"", "rename it to call it there"},
            else: {"the one ", "call that one through its module"}

        "#{name}/#{length(args)} is the query word, not #{function}#{taken_by_description(taken_by)} (#{remedy})"
      end)
      |> Enum.uniq()
      |> Enum.join(", and ")

    pins =
      state.body
      |> plain_attributes()
      |> Enum.map_join(", ", &"^@#{&1}")

    Enum.join([
      "wrap the whole body in query(...)",
      if(words != "", do: ", where #{words}"),
      query_remedy(state),
      if(pins != "", do: ", and pin its module attributes there: #{pins}")
    ])
  end

  # The right side of in: a list of values and ^@attributes, or a ^@attribute holding the list.
  defp membership!(ast, comparison, state) do
    value = membership_value!(ast, ast, comparison, state)

    cond do
      module_attribute?(value) -> module_attribute_value(value, state)
      is_list(value) -> Enum.map(value, &membership_element!(&1, ast, comparison, state))
      true -> membership_error!(ast, comparison, state)
    end
  end

  defp membership_element!(element, list, comparison, state) do
    value = membership_value!(element, list, comparison, state)

    cond do
      module_attribute?(value) -> module_attribute_value(value, state)
      literal?(value) or pinned_struct?(element) -> value
      pinned?(list) and struct_literal?(value) -> value
      true -> membership_error!(list, comparison, state)
    end
  end

  @spec membership_error!(Macro.t(), Macro.t(), map) :: no_return
  defp membership_error!(ast, comparison, state) do
    compile_error!(
      "#{state.field} looks a field up in #{Macro.to_string(ast)} - the right side of in is a list of values or a ^@attribute",
      comparison,
      state
    )
  end

  # A field doesn't stand on the right side of in, pinned or not, so a pinned one isn't told to drop the
  # pin.
  defp membership_value!({:^, _meta, [expr]} = pin, list, comparison, state) do
    if field_path(expr, state), do: membership_error!(list, comparison, state)

    unpinned!(pin, state)
  end

  defp membership_value!(ast, _list, _comparison, state) do
    validate_attribute_pinned!(ast, state)

    ast
  end

  @spec misplaced_condition_error!(Macro.t(), map) :: no_return
  defp misplaced_condition_error!(ast, state) do
    compile_error!(
      "#{state.field} holds the condition #{Macro.to_string(ast)} where a value goes - a condition stands as all that query(...) wraps or as the condition of if",
      ast,
      state
    )
  end

  defp module_attribute?({:@, _meta, [{_name, _name_meta, context}]}) when is_atom(context),
    do: true

  defp module_attribute?(_ast), do: false

  # The value the attribute held where the field is declared.
  defp module_attribute_value({:@, _meta, [{name, _name_meta, _context}]} = ast, state) do
    case Map.fetch(state.attribute_values, name) do
      {:ok, value} -> Macro.escape(value)
      :error -> ast
    end
  end

  defp name_of([name]), do: name

  defp name_of(path), do: path

  defp named_like_stage?({name, _meta, args}) when is_atom(name) and is_list(args),
    do: {name, length(args)} in @stages

  defp named_like_stage?(_ast), do: false

  defp or_alternatives({:or, _meta, [left, right]}),
    do: or_alternatives(left) ++ or_alternatives(right)

  defp or_alternatives(ast), do: [ast]

  # The arguments are read first, so what one of them refuses is raised before the call's own refusal.
  defp own_builder_call({name, meta, args} = ast, where, state) do
    arity = length(args)
    lowered_args = Enum.map(args, &builder_argument(&1, state))

    if not state.defines?.({name, arity}) do
      vocabulary_error!("calls #{name}/#{arity}", ast, state)
    end

    if where == :scalar do
      compile_error!(
        "#{state.field} calls #{name}/#{arity} where a value goes - a call to a query builder builds a query, so it stands where a query goes",
        ast,
        state
      )
    end

    {name, meta, lowered_args}
  end

  defp own_module?(module) do
    erlang_module? =
      module
      |> Atom.to_string()
      |> String.starts_with?("Elixir.")
      |> Kernel.not()

    elixir_app? =
      Code.ensure_loaded?(module) and
        match?({:ok, app} when app in @elixir_apps, :application.get_application(module))

    erlang_module? or elixir_app?
  end

  defp pinned?(ast), do: match?({:^, _meta, [_expr]}, ast)

  # Whether the given code is a pin on a struct written out, like ^%Date{...}, which a query takes only
  # pinned.
  defp pinned_struct?({:^, _meta, [expr]}), do: struct_literal?(expr)

  defp pinned_struct?(_ast), do: false

  # A pinned value of a query is known when the definition is built: an argument, a chain on one, an
  # @attribute or a literal, whose aliases are those at the field.
  defp pinned!(ast, state) do
    cond do
      module_attribute?(ast) ->
        module_attribute_value(ast, state)

      written_out?(ast) ->
        Macro.expand_literals(ast, state.env)

      path = field_path(ast, state) ->
        field_call(path, state)

      true ->
        compile_error!(
          "#{state.field} pins #{Macro.to_string(ast)} - a pinned value in a derived field's query is an argument, a chain on one, an @attribute or a literal",
          ast,
          state
        )
    end
  end

  # The names of the module attributes the given code reads without a pin, each once.
  defp plain_attributes(ast) do
    {_ast, names} =
      Macro.prewalk(ast, [], fn
        {:^, _meta, [_expr]}, names ->
          {nil, names}

        node, names ->
          if module_attribute?(node) do
            {:@, _meta, [{name, _name_meta, _context}]} = node

            {nil, [name | names]}
          else
            {node, names}
          end
      end)

    names
    |> Enum.reverse()
    |> Enum.uniq()
  end

  # A condition in the filter data form, its names the row's: comparisons and memberships joined by
  # and into a list, by or into a disjunction of lists.
  defp predicates({:and, _meta, [left, right]}, state),
    do: predicates(left, state) ++ predicates(right, state)

  defp predicates({:or, _meta, [_left, _right]} = ast, state) do
    alternatives =
      ast
      |> or_alternatives()
      |> Enum.map(&predicates(&1, state))

    [{:or, alternatives}]
  end

  defp predicates({:not, _meta, [{:in, _in_meta, [left, right]}]} = ast, state),
    do: [{condition_name!(left, ast, state), {:not_in, membership!(right, ast, state)}}]

  defp predicates({:in, _meta, [left, right]} = ast, state),
    do: [{condition_name!(left, ast, state), {:in, membership!(right, ast, state)}}]

  # Both sides naming the same field tell nothing about the row but whether the field is set,
  # refused in the words a filter's comparison is.
  defp predicates({operator, _meta, [left, right]} = ast, state)
       when operator in @comparison_operators do
    name = condition_name!(left, ast, state)
    operand = condition_operand!(right, ast, state)

    if operand == {:attribute, name} do
      compile_error!(
        "#{state.field} #{Expression.self_comparison(operator, Macro.to_string(left))}",
        ast,
        state
      )
    end

    [{name, {operator, operand}}]
  end

  defp predicates(ast, state) do
    compile_error!(
      "#{state.field} joins #{Macro.to_string(ast)} into a condition - a condition compares fields with ==, !=, <, <=, >, >=, in and not in, joined by and and or",
      ast,
      state
    )
  end

  # The module the given env imports query/1 from, or nil. The call's own meta counts too, since code
  # from a macro's quote carries the imports in force there.
  defp query_import(env, meta) do
    case Macro.Env.expand_import(env, meta, :query, 1, allow_locals: false) do
      {:function, module, _name} -> module
      {:macro, module, _expander} -> module
      {:error, {:ambiguous, [module | _modules]}} -> module
      {:error, _reason} -> nil
    end
  end

  # Without a do clause if is a function of the module.
  defp query_operator?({:if, _meta, args}) when is_list(args),
    do: match?([_condition, _clauses], args) and do_clause?(List.last(args))

  defp query_operator?({operator, _meta, args}) when is_list(args),
    do: operator in @query_operators

  defp query_operator?(_ast), do: false

  # What the given unmarked body holds of a query: its first part only a query computes, or nil, and its
  # calls to functions named like a query stage, each with what takes the name. Of a stage only the source
  # is walked, since its other arguments hold the queried row's words.
  defp query_parts(body, state) do
    {_body, {query_part, taken_calls}} =
      Macro.prewalk(body, {nil, []}, fn node, {query_part, taken_calls} ->
        call = unpiped_call(node)

        cond do
          query_operator?(call) ->
            {call, {query_part || call, taken_calls}}

          not named_like_stage?(call) ->
            {call, {query_part, taken_calls}}

          taken_by = stage_taken_by(call, state) ->
            {call, {query_part, [{call, taken_by} | taken_calls]}}

          true ->
            {_stage, _meta, [source | _rest]} = call

            # In a list, since the walk goes on below the node put in place of this one.
            {[source], {query_part || call, taken_calls}}
        end
      end)

    {query_part, Enum.reverse(taken_calls)}
  end

  defp query_position({:^, meta, [expr]}, state), do: {:^, meta, [pinned!(expr, state)]}

  # A quantifier's condition reads the row it binds through the bound name, which no argument is.
  defp query_position(
         {quantifier, meta, [{:<-, arrow_meta, [binding, source]}, condition]},
         state
       )
       when quantifier in @quantifiers do
    inner_state =
      case binding do
        {name, _meta, context} when is_atom(name) and is_atom(context) ->
          %{state | bindings: [name | state.bindings]}

        _binding ->
          state
      end

    {quantifier, meta,
     [
       {:<-, arrow_meta, [query_position(binding, state), query_position(source, state)]},
       query_position(condition, inner_state)
     ]}
  end

  # The right side of a comparison is where a bare name reads a field, so a pinned name no argument
  # binds, or one a quantifier binds, is most likely that field written with a pin it doesn't take.
  defp query_position({operator, meta, [left, {:^, pin_meta, [expr]} = pin | opts]}, state)
       when (operator in @comparison_operators and opts == []) or
              (operator in @search_operators and length(opts) <= 1) do
    case Expression.hops(expr) do
      [root | rest] ->
        if root not in state.names do
          pinned_field_error!(pin, expr, root, rest, state)
        end

      nil ->
        nil
    end

    {operator, meta,
     [
       query_position(left, state),
       {:^, pin_meta, [pinned!(expr, state)]} | Enum.map(opts, &query_position(&1, state))
     ]}
  end

  # The filter's own refusal of user_id() would tell the developer to pin a user's id, which a
  # derived query can't do either - its value is the same whoever reads it, the reason the stage
  # gives a pinned actor in a derived query too.
  defp query_position({:user_id, _meta, []} = ast, state) do
    compile_error!(
      "#{state.field} names user_id() - a derived field's query can't name the acting user, only a policy condition can, since a derived value is the same whoever reads it",
      ast,
      state
    )
  end

  defp query_position({:__aliases__, _meta, _segments} = ast, state) do
    Macro.expand(ast, state.env)
  end

  # An argument read in a query, unpinned, is the queried row's name - the argument itself is read
  # pinned. The definition function binds no variable to it, so it is marked for the query macros,
  # whose refusal of a forgotten pin then names it as it names a variable's.
  defp query_position({name, _meta, context} = ast, state)
       when is_atom(name) and is_atom(context) do
    if name in state.names, do: Expression.mark_pinnable(ast), else: ast
  end

  defp query_position({head, meta, args}, state) when is_list(args) do
    {query_position(head, state), meta, Enum.map(args, &query_position(&1, state))}
  end

  defp query_position({left, right}, state) do
    {query_position(left, state), query_position(right, state)}
  end

  defp query_position(list, state) when is_list(list),
    do: Enum.map(list, &query_position(&1, state))

  defp query_position(ast, _state), do: ast

  # What a refusal naming query(...) goes on with when the module has a query/1, which the marker can't
  # stand beside, so wrapping the body needs that renamed too.
  defp query_remedy(state) do
    case query_taken_by([], state) do
      nil ->
        ""

      :definition ->
        ", and rename the module's own query/1, which can't stand beside it"

      {:import, module} ->
        ", and rename query/1 imported from #{inspect(module)}, which can't stand beside it, or leave it out of the import"
    end
  end

  # What else a call to query/1 with the given meta could mean: the module's own function, or one
  # imported at the field or below it. Nil when there is none.
  defp query_taken_by(meta, state) do
    if state.defines?.({:query, 1}) do
      :definition
    else
      module = query_import(state.env, meta) || query_import(state.end_env, meta)

      if module, do: {:import, module}
    end
  end

  # The given pipe with a pipe on its right side moved to its left, as Elixir reads it: a |> (b |> c) is
  # (a |> b) |> c. Any other code is returned as given.
  defp regroup_pipe({:|>, meta, [left, {:|>, _right_meta, [middle, last]}]}),
    do: regroup_pipe({:|>, meta, [{:|>, meta, [left, middle]}, last]})

  defp regroup_pipe(ast), do: ast

  # A call into another module is a query builder, standing where a query goes, its arguments read
  # as the body is.
  defp remote_call(ast, :scalar, state), do: scalar_builder_error!(ast, state)

  defp remote_call({{:., dot_meta, [_target, function]}, meta, args} = ast, :query, state) do
    module = builder_module!(ast, state)

    {{:., dot_meta, [module, function]}, meta, Enum.map(args, &builder_argument(&1, state))}
  end

  defp remote_call?({{:., _dot_meta, [_module, _function]}, _meta, args}) when is_list(args),
    do: true

  defp remote_call?(_ast), do: false

  defp remote_module({:__aliases__, _meta, _segments} = ast, state),
    do: Macro.expand(ast, state.env)

  defp remote_module(module, _state) when is_atom(module), do: module

  defp remote_module(_target, _state), do: nil

  @spec scalar_builder_error!(Macro.t(), map) :: no_return
  defp scalar_builder_error!(
         {{:., _dot_meta, [target, function]}, _meta, args} = ast,
         state
       ) do
    builder_module!(ast, state)

    compile_error!(
      "#{state.field} calls #{Macro.to_string(target)}.#{function}/#{length(args)} where a value goes - a call to another module builds a query, so it stands where a query goes",
      ast,
      state
    )
  end

  defp sigil?(name) do
    name
    |> Atom.to_string()
    |> String.starts_with?("sigil_")
  end

  defp stage_call?({name, meta, args}) when is_atom(name) and is_list(meta) and is_list(args),
    do: Keyword.has_key?(meta, @stage_key)

  defp stage_call?(_ast), do: false

  # What function a call named like a query stage goes to outside query(...), where a function wins
  # over the word: the module's own, or one it imports. Nil when the call is the stage, which it also
  # is in code from a quote that imports it from Hologram.Query, since Elixir takes a quote's import
  # over the module's functions.
  defp stage_taken_by({name, meta, args} = ast, state) do
    arity = length(args)

    validate_unambiguous!(ast, state)

    if import_below?(ast, state), do: import_below_error!(ast, state)

    modules = importing_modules(state.env, name, meta, arity)

    cond do
      modules != [] -> {:import, modules}
      List.keyfind(meta[:imports] || [], arity, 0) == {arity, Hologram.Query} -> nil
      state.defines?.({name, arity}) -> :definition
      true -> nil
    end
  end

  # A struct written out, with nothing in it to compute.
  defp struct_literal?({:%, _meta, [_module, _fields]} = ast), do: written_out?(ast)

  defp struct_literal?(_ast), do: false

  defp taken_by_description(:definition), do: "the module's own function"

  defp taken_by_description({:import, modules}),
    do: "imported from #{Enum.map_join(modules, " and ", &inspect/1)}"

  # A call to a function named like a query stage. What can't be read as one is most likely written
  # for the stage, so the refusal says what the name stands for and how to write the stage. The source
  # is read before that, since what is refused in it says nothing about this call, and a placeholder
  # stands for it in the call, so nested calls are read once.
  defp taken_stage_call({name, meta, [source | rest]}, taken_by, where, state) do
    lowered_source = builder_argument(source, state)

    {function, call_meta, [nil | lowered_rest]} =
      taken_stage_call_without_source({name, meta, [nil | rest]}, taken_by, where, state)

    {function, call_meta, [lowered_source | lowered_rest]}
  end

  defp taken_stage_call_without_source(ast, taken_by, where, state) do
    local_call(ast, where, state)
  rescue
    error in Hologram.CompileError ->
      reraise add_query_word_hint(error, ast, taken_by, state), __STACKTRACE__
  end

  # A pinned name a quantifier binds is that row, whose fields read without a pin, and one no
  # argument binds is either a field of the row the head forgot or the queried row's field.
  @spec pinned_field_error!(Macro.t(), Macro.t(), atom, list(atom), map) :: no_return
  defp pinned_field_error!(pin, expr, root, rest, state) do
    spelled = Macro.to_string(expr)
    pinned = if rest == [], do: root, else: "#{root} in #{Macro.to_string(pin)}"

    message =
      if root in state.bindings do
        field = if rest == [], do: "#{root}.<attribute>", else: spelled

        "#{state.field} pins #{pinned}, the row a quantifier binds - its fields read without a pin: #{field}"
      else
        reading =
          "#{state.field} pins #{pinned}, which is no argument of its function - add it to the head to read the row's field, or drop the pin to read the queried row's: #{spelled}"

        case state.bindings do
          [] ->
            reading

          [binding | _bindings] ->
            "#{reading} - or the row #{binding} binds, through its name: #{binding}.#{spelled}"
        end
      end

    compile_error!(message, pin, state)
  end

  # What the refusal of a value on the left of a comparison goes on with when the right side is a field:
  # the same comparison the other way round, with a module attribute pinned.
  defp turned_comparison({operator, _meta, [left, right]}, state)
       when is_map_key(@turned_operators, operator) do
    hops = Expression.hops(right)

    if hops != nil and hd(hops) in state.names do
      value = if module_attribute?(left), do: {:^, [], [left]}, else: left

      ": #{Macro.to_string({@turned_operators[operator], [], [right, value]})}"
    end
  end

  defp turned_comparison(_comparison, _state), do: nil

  # A name no argument binds is a field the head forgot, so the refusal is located at the head.
  @spec unbound_error!(atom, map) :: no_return
  defp unbound_error!(name, state) do
    raise Hologram.CompileError,
      message:
        "#{name} is not an argument of the function of #{state.field} - add it to the head to read the field",
      file: state.env.file,
      line: state.head_line
  end

  # A body whose outermost part is an operator or if has to be a query as a whole.
  @spec unmarked_operator_error!(Macro.t(), map) :: no_return
  defp unmarked_operator_error!({operator, _meta, args} = ast, state) do
    {_query_part, taken_calls} = query_parts(ast, state)

    validate_marked!(ast, taken_calls, state)

    spelled =
      if match?({:not, [{:in, _in_meta, _in_args}]}, {operator, args}),
        do: "not in",
        else: operator

    compile_error!(
      "#{state.field} starts with #{spelled}, which only a query computes - #{marker_remedy(taken_calls, state)}",
      ast,
      state
    )
  end

  # What a pin in an Elixir position of a query holds: an @attribute or a literal, judged by the
  # position as if it weren't pinned. A field needs no pin there, since no other row's names are in
  # reach. A literal's aliases are those at the field. Any other code is returned as given.
  defp unpinned!({:^, _meta, [expr]} = pin, state) do
    cond do
      module_attribute?(expr) ->
        expr

      written_out?(expr) ->
        Macro.expand_literals(expr, state.env)

      field_path(expr, state) ->
        spelled = Macro.to_string(expr)

        compile_error!(
          "#{state.field} pins #{spelled} where its plain name reads the field - drop the pin: #{spelled}",
          pin,
          state
        )

      true ->
        compile_error!(
          "#{state.field} pins #{Macro.to_string(expr)} - a pin here takes an @attribute or a literal",
          pin,
          state
        )
    end
  end

  defp unpinned!(ast, _state), do: ast

  # The call the given pipe makes, with the left side as its first argument. Any other code is returned
  # as given.
  defp unpiped({:|>, _meta, [left, {form, call_meta, args}]}) when is_list(args),
    do: {form, call_meta, [left | args]}

  defp unpiped(ast), do: ast

  # The call the given pipe makes, as unpiped/1 gives it, a right side without parentheses included.
  defp unpiped_call({:|>, _meta, [left, {name, name_meta, context}]})
       when is_atom(name) and is_atom(context),
       do: {name, name_meta, [left]}

  defp unpiped_call(ast), do: unpiped(ast)

  # The unquote the given node is, if it's one - row.unquote(name) spells it as a call through the row.
  defp unquote_name({name, _meta, [_expr]}) when name in [:unquote, :unquote_splicing], do: name

  defp unquote_name({{:., _dot_meta, [_left, :unquote]}, _meta, [_expr]}), do: :unquote

  defp unquote_name(_ast), do: nil

  # The definition function calls the stage through its module, which doesn't count as a use of the
  # module's own import of it, so the import is resolved here, or the compiler warns it is unused.
  # Another import of the name, which query(...) wins over, isn't used, so it's left out. An import
  # below the field counts when there is none at the field, since the stage is the same either way.
  defp use_stage_import(stage, meta, arity, state) do
    if not use_stage_import?(state.env, stage, meta, arity),
      do: use_stage_import?(state.end_env, stage, meta, arity)

    :ok
  end

  # Whether the given env imports the stage from Hologram.Query, the import being counted as used then.
  defp use_stage_import?(env, stage, meta, arity) do
    query_import? = &match?({Hologram.Query, _functions}, &1)

    query_env = %{
      env
      | functions: Enum.filter(env.functions, query_import?),
        macros: Enum.filter(env.macros, query_import?)
    }

    # Code from a macro's quote carries the imports in force there, which would win over the module's.
    stage_meta = Keyword.delete(meta, :imports)

    expansion = Macro.Env.expand_import(query_env, stage_meta, stage, arity, allow_locals: false)

    not match?({:error, _reason}, expansion)
  end

  # A module attribute is the surrounding code's, so a query takes it pinned wherever it stands, the
  # same as in a stage's arguments.
  defp validate_attribute_pinned!(ast, state) do
    if module_attribute?(ast) and not state.plain_attributes? do
      spelled = Macro.to_string(ast)

      compile_error!(
        "#{state.field} reads #{spelled} without a pin - a module attribute is pinned in a query: ^#{spelled}",
        ast,
        state
      )
    end

    :ok
  end

  # Reads an unmarked body as if query(...) wrapped it, before a refusal that says to wrap it. What the
  # lowering refuses there too is raised instead, since wrapping wouldn't help. A module attribute may be
  # plain, as the refusal says to pin it.
  defp validate_marked!(ast, taken_calls, state) do
    marked_state = %{state | marked?: true, plain_attributes?: true}

    Enum.each(taken_calls, fn {call, taken_by} ->
      validate_word_arguments!(call, taken_by, marked_state)
    end)

    body_expression(ast, marked_state)

    :ok
  end

  # A pipe into query without parentheses is no marker. It calls the query/1 the module defines or
  # imports, and with none it's most likely the marker, so the refusal names the spelling that is one.
  defp validate_marker_parentheses!(ast, state) do
    Macro.prewalk(ast, fn
      {:|>, _meta, [_left, {:query, query_meta, context} = query]} = pipe when is_atom(context) ->
        if query_taken_by(query_meta, state) == nil do
          compile_error!(
            "#{state.field} pipes into query without parentheses - write it with them: |> query()",
            query,
            state
          )
        end

        pipe

      node ->
        node
    end)

    :ok
  end

  # A query/1 the module defines or imports would be called by the same code the marker is written
  # with, so letting either win would silently change what the body means.
  defp validate_query_untaken!({:query, meta, _args} = marker, state) do
    conflict =
      case query_taken_by(meta, state) do
        nil ->
          nil

        :definition ->
          "define query/1 beside it - rename the function"

        {:import, module} ->
          "import query/1 from #{inspect(module)} beside it - rename the function or leave it out of the import"
      end

    if conflict do
      compile_error!(
        "#{state.field} uses query(...), which marks a derived field's body as a query, so this module can't #{conflict}",
        marker,
        state
      )
    end
  end

  # A name the module both defines and imports, at the field or below it, is refused, as Elixir
  # refuses to call one: picking either would silently compute the field with a function that may not
  # be the one meant. A call from a quote that imports the name has only that meaning.
  defp validate_unambiguous!({name, meta, args} = ast, state) do
    arity = length(args)

    modules =
      [state.env, state.end_env]
      |> Enum.flat_map(&importing_modules(&1, name, meta, arity))
      |> Enum.uniq()

    if modules != [] and not List.keymember?(meta[:imports] || [], arity, 0) and
         state.defines?.({name, arity}) do
      compile_error!(
        "#{state.field} calls #{name}/#{arity}, which the module both defines and imports from #{Enum.map_join(modules, " and ", &inspect/1)} - rename the function or leave it out of the import",
        ast,
        state
      )
    end

    :ok
  end

  # A body that calls a function holds nothing only a query computes, or it has to be a query as a whole.
  defp validate_unmixed!(ast, state) do
    {query_part, taken_calls} = query_parts(ast, state)

    if query_part do
      validate_marked!(ast, taken_calls, state)

      compile_error!(
        "#{state.field} mixes a function call with query words, got: #{Macro.to_string(state.body)} - #{marker_remedy(taken_calls, state)}",
        query_part,
        state
      )
    end

    :ok
  end

  # What is refused in the arguments of a call to a function named like a query stage, read as that stage's,
  # is most likely written for the stage, so it's told what the name stands for. A placeholder stands for the
  # source, since what is refused in it says nothing about this call.
  defp validate_word_arguments!({name, meta, [_source | rest]} = call, taken_by, state) do
    elixir_position({name, meta, [nil | rest]}, :query, state)

    :ok
  rescue
    error in Hologram.CompileError ->
      reraise add_query_word_hint(error, call, taken_by, state), __STACKTRACE__
  end

  @spec vocabulary_error!(String.t(), Macro.t(), map) :: no_return
  defp vocabulary_error!(what, ast, state) do
    # A word in the refused code itself is named before one elsewhere in the body, which function/6
    # would add.
    hint = Words.backfill_only_hint(ast)

    compile_error!("#{state.field} #{what} - #{@vocabulary_reason}#{hint}", ast, state)
  end

  defp without_query_import(env) do
    %{
      env
      | functions: List.keydelete(env.functions, Hologram.Query, 0),
        macros: List.keydelete(env.macros, Hologram.Query, 0)
    }
  end

  # Whether the given code is a value with nothing in it to compute. A signed number is a call to its
  # sign in the AST, which Elixir doesn't count as a literal.
  defp written_out?(ast) do
    ast
    |> Macro.prewalk(fn
      {sign, _meta, [number]} when sign in [:+, :-] and is_number(number) -> number
      node -> node
    end)
    |> Macro.quoted_literal?()
  end
end
