defmodule Hologram.Compiler.Transformer do
  @moduledoc false

  if Application.compile_env(:hologram, :debug_transformer) do
    use Interceptor.Annotated,
      config: %{
        {Hologram.Compiler.Transformer, :transform, 2} => [
          on_success: {Hologram.Compiler.Transformer, :debug, 3},
          on_error: {Hologram.Compiler.Transformer, :debug, 3}
        ]
      }
  end

  alias Hologram.Compiler.AST
  alias Hologram.Compiler.ClauseBlame
  alias Hologram.Compiler.Context
  alias Hologram.Compiler.Helpers
  alias Hologram.Compiler.IR
  alias Hologram.Regex, as: HologramRegex

  @doc """
  Transforms Elixir AST to Hologram IR.

  ## Examples

      iex> ast = quote do {1, 2, 3} end
      {:{}, [], [1, 2, 3]}
      iex> transform(ast)
      %IR.TupleType{data: [%IR.IntegerType{value: 1}, %IR.IntegerType{value: 2}, %IR.IntegerType{value: 3}]}
  """
  @intercept true
  @spec transform(AST.t(), Context.t()) :: IR.t()
  def transform(ast, context)

  def transform({{:., _meta_2, [function]}, meta_1, args}, context) do
    %IR.AnonymousFunctionCall{
      function: transform(function, context),
      args: transform_list(args, context),
      line: meta_1[:line]
    }
  end

  def transform({:fn, _meta, clauses}, context) do
    clauses_ir = Enum.map(clauses, &transform_anonymous_function_clause(&1, context))

    arity =
      clauses_ir
      |> hd()
      |> Map.fetch!(:params)
      |> Enum.count()

    %IR.AnonymousFunctionType{
      arity: arity,
      clauses: clauses_ir
    }
  end

  # Local function capture
  def transform({:&, meta, [{:/, _meta_2, [{function_ast, _meta_3, nil}, arity]}]}, context) do
    function_ast
    |> transform_function_capture(arity, meta, context)
    |> Map.put(:captured_function, function_ast)
    |> Map.put(:captured_module, context.module)
  end

  # Remote Elixir function capture
  def transform(
        {:&, meta,
         [
           {:/, _meta_2,
            [
              {{:., _meta_3, [{:__aliases__, _meta_4, module_segments}, function]} = function_ast,
               _meta_5, []},
              arity
            ]}
         ]},
        context
      ) do
    function_ast
    |> transform_function_capture(arity, meta, context)
    |> Map.put(:captured_function, function)
    |> Map.put(:captured_module, Module.safe_concat(module_segments))
  end

  # Remote Erlang function capture
  def transform(
        {:&, meta,
         [
           {:/, _meta_2,
            [
              {{:., _meta_3, [module, function]} = function_ast, _meta_4, []},
              arity
            ]}
         ]},
        context
      )
      when is_atom(module) and is_atom(function) do
    function_ast
    |> transform_function_capture(arity, meta, context)
    |> Map.put(:captured_function, function)
    |> Map.put(:captured_module, module)
  end

  # Remote function capture with variable module
  def transform({:&, meta, [{:/, _meta_2, [{function_ast, _meta_3, []}, arity]}]}, context) do
    transform_function_capture(function_ast, arity, meta, context)
  end

  # Param capture
  # sobelow_skip ["DOS.BinToAtom"]
  def transform({:&, _meta, [index]}, _context) when is_integer(index) do
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    transform_variable(:"$#{index}", nil)
  end

  # Param capture
  # sobelow_skip ["DOS.BinToAtom"]
  def transform({:capture, meta, nil}, _context) do
    case Keyword.get(meta, :counter) do
      {_module, index} ->
        # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
        transform_variable(:"$#{index}", nil)

      _fallback ->
        transform_variable(:capture, meta)
    end
  end

  # Anonymous function capture
  def transform({:&, meta, body}, context) do
    arity = determine_function_capture_arity(body, 0)
    args = build_function_capture_args(arity, meta)
    ast = {:fn, meta, [{:->, meta, [args, {:__block__, [], body}]}]}

    transform(ast, context)
  end

  def transform(value, _context) when is_atom(value) do
    %IR.AtomType{value: value}
  end

  def transform({:<<>>, meta, segments}, context) do
    segments_ir =
      segments
      |> Enum.map(&transform_bitstring_segment(&1, context))
      |> flatten_bitstring_segments()
      |> filter_out_empty_bitstring_segments()

    %IR.BitstringType{segments: segments_ir, line: meta[:line]}
  end

  def transform({:__block__, _meta, exprs}, context) do
    exprs_ir = Enum.map(exprs, &transform(&1, context))
    %IR.Block{expressions: exprs_ir}
  end

  def transform({:case, meta, [condition, [do: clauses]]}, context) do
    %IR.Case{
      condition: transform(condition, context),
      clauses: transform_list(clauses, context),
      line: meta[:line]
    }
  end

  def transform({:->, _meta_1, [[{:when, _meta_2, [match, guards]}], body]}, context) do
    %IR.Clause{
      match: transform(match, %{context | pattern?: true}),
      guards: transform_guards(guards, context),
      body: transform(body, context)
    }
  end

  def transform({:->, _meta, [[match], body]}, context) do
    %IR.Clause{
      match: transform(match, %{context | pattern?: true}),
      guards: [],
      body: transform(body, context)
    }
  end

  def transform({:<-, _meta_1, [{:when, _meta_2, [match, guards]}, body]}, context) do
    %IR.Clause{
      match: transform(match, %{context | pattern?: true}),
      guards: transform_guards(guards, context),
      body: transform(body, context)
    }
  end

  def transform({:<-, _meta, [match, body]}, context) do
    %IR.Clause{
      match: transform(match, %{context | pattern?: true}),
      guards: [],
      body: transform(body, context)
    }
  end

  def transform({:for, meta, parts}, context) when is_list(parts) do
    initial_acc = %{
      qualifiers: [],
      collectable: %IR.ListType{data: []},
      unique: %IR.AtomType{value: false},
      mapper: nil,
      reducer: nil,
      unused?: true
    }

    %{
      qualifiers: qualifiers,
      collectable: collectable,
      unique: unique,
      mapper: mapper,
      reducer: reducer,
      unused?: unused?
    } =
      Enum.reduce(
        parts,
        initial_acc,
        &transform_comprehension_part(&1, &2, context)
      )

    %IR.Comprehension{
      qualifiers: Enum.reverse(qualifiers),
      collectable: collectable,
      unique: unique,
      mapper: mapper,
      reducer: reducer,
      line: meta[:line],
      unused?: unused?
    }
  end

  def transform({:for, meta, module}, _context) when not is_list(module) do
    transform_variable(:for, meta)
  end

  def transform({:cond, _meta, [[do: clauses]]}, context) do
    clauses_ir = Enum.map(clauses, &build_cond_clause_ir(&1, context))

    # The BEAM reports a cond that matched no clause at the last clause's line.
    {:->, last_clause_meta, _parts} = List.last(clauses)

    %IR.Cond{clauses: clauses_ir, line: last_clause_meta[:line]}
  end

  def transform([{:|, _meta, [head, tail]}], context) do
    %IR.ConsOperator{
      head: transform(head, context),
      tail: transform(tail, context)
    }
  end

  def transform({{:., _meta_2, [{marker, _meta_3, _module} = left, right]}, meta, []}, context)
      when marker != :__aliases__ do
    if {:no_parens, true} in meta do
      %IR.DotOperator{
        left: transform(left, context),
        right: transform(right, context),
        line: meta[:line]
      }
    else
      transform_remote_function_call(left, right, [], meta, context)
    end
  end

  def transform(value, _context) when is_float(value) do
    %IR.FloatType{value: value}
  end

  def transform(
        {marker, meta_1, [{:when, _meta_2, [{name, _meta_3, params}, guards]}, [do: body]]},
        context
      )
      when marker in [:def, :defp] do
    transform_function_definition(marker, name, params, guards, body, meta_1, context)
  end

  def transform({marker, meta_1, [{name, _meta_2, params}, [do: body]]}, context)
      when marker in [:def, :defp] and (is_list(params) or is_nil(params)) do
    transform_function_definition(marker, name, List.wrap(params), nil, body, meta_1, context)
  end

  def transform({marker, meta_1, [{name, _meta_2, module}, [do: body]]}, context)
      when marker in [:def, :defp] and is_atom(module) do
    transform_function_definition(marker, name, [], nil, body, meta_1, context)
  end

  def transform(value, _context) when is_integer(value) do
    %IR.IntegerType{value: value}
  end

  def transform(list, context) when is_list(list) do
    if has_cons_operator?(list) do
      transform_list_with_cons_operator(list, context)
    else
      %IR.ListType{data: transform_list(list, context)}
    end
  end

  def transform({:defmacro, _meta, _args}, _context) do
    %IR.IgnoredExpression{type: :public_macro_definition}
  end

  def transform({:defmacrop, _meta, _args}, _context) do
    %IR.IgnoredExpression{type: :private_macro_definition}
  end

  # Map with cons operator (map update) is transformed to map update operator IR.
  # The line comes from the | operator, which is the line the BEAM reports.
  def transform({:%{}, _meta_1, [{:|, meta_2, [map, data]}]}, context) do
    transform_map_update(map, data, meta_2, context)
  end

  def transform({:%{}, _meta, data}, context) do
    data_ir =
      Enum.map(data, fn {key, value} ->
        {transform(key, context), transform(value, context)}
      end)

    %IR.MapType{data: data_ir}
  end

  def transform({:=, meta, [left, right]}, context) do
    %IR.MatchOperator{
      left: transform(left, %{context | pattern?: true}),
      right: transform(right, context),
      line: meta[:line]
    }
  end

  # Module is transformed to atom type.
  def transform({:__aliases__, meta, [:"Elixir" | alias_segs]}, context) do
    transform({:__aliases__, meta, alias_segs}, context)
  end

  # Module is transformed to atom type.
  def transform({:__aliases__, _meta, alias_segs}, context) do
    alias_segs
    |> Helpers.module()
    |> transform(context)
  end

  # Module attributes are expanded by beam_file package, but we still need them for templates.
  def transform({:@, _meta_1, [{name, _meta_2, expr}]}, _context) when not is_list(expr) do
    %IR.ModuleAttributeOperator{name: name}
  end

  def transform({:defmodule, _meta, [module, [do: body]]}, context) do
    %IR.ModuleDefinition{
      module: transform(module, context),
      body: transform(body, context)
    }
  end

  def transform(value, _context) when is_pid(value) do
    %IR.PIDType{value: value}
  end

  def transform({:^, _meta, [variable_ast]}, context) do
    %IR.PinOperator{variable: transform(variable_ast, context)}
  end

  def transform(value, _context) when is_port(value) do
    %IR.PortType{value: value}
  end

  def transform(value, _context) when is_reference(value) do
    %IR.ReferenceType{value: value}
  end

  def transform(value, _context) when is_binary(value) do
    %IR.StringType{value: value}
  end

  # Struct with cons operator (struct update) is transformed to map update operator IR,
  # since the BEAM checks no struct there (as of Elixir 1.20) and Elixir already refuses unknown fields.
  # The line comes from the | operator, which is the line the BEAM reports.
  def transform({:%, _meta_1, [_module, {:%{}, _meta_2, [{:|, meta_3, [map, data]}]}]}, context) do
    transform_map_update(map, data, meta_3, context)
  end

  # Struct without cons operator inside a pattern is transformed into map IR in place.
  def transform({:%, _meta, [module, {:%{}, meta, data}]}, %Context{pattern?: true} = context) do
    new_data = [{:__struct__, module} | data]
    transform({:%{}, meta, new_data}, context)
  end

  # Struct without cons operator not in a pattern is transformed to __struct__/1 remote function call.
  def transform(
        {:%, meta_1, [module, {:%{}, _meta_2, data}]},
        %Context{pattern?: false} = context
      ) do
    %IR.RemoteFunctionCall{
      module: transform(module, context),
      function: :__struct__,
      args: [transform(data, context)],
      line: meta_1[:line]
    }
  end

  def transform({:try, meta, [opts]}, context) do
    initial_acc = %{
      body: nil,
      rescue_clauses: [],
      catch_clauses: [],
      else_clauses: [],
      after_block: nil
    }

    %{
      body: body,
      rescue_clauses: rescue_clauses,
      catch_clauses: catch_clauses,
      else_clauses: else_clauses,
      after_block: after_block
    } =
      Enum.reduce(
        opts,
        initial_acc,
        &transform_try_opt(&1, &2, context)
      )

    %IR.Try{
      body: body,
      rescue_clauses: rescue_clauses,
      catch_clauses: catch_clauses,
      else_clauses: else_clauses,
      after_block: after_block,
      line: meta[:line]
    }
  end

  def transform({:with, meta, parts}, context) when is_list(parts) do
    {clauses_ast, [[{:do, do_part}, {:else, else_clauses}]]} = Enum.split(parts, -1)

    %IR.With{
      clauses: Enum.map(clauses_ast, &transform_with_clause(&1, context)),
      else_clauses: Enum.map(else_clauses, &transform_with_else_clause(&1, context)),
      body: transform(do_part, context),
      line: meta[:line]
    }
  end

  # A regex literal is expanded to an exported regex. Its parts are the regex's own values here,
  # since binaries, atoms, lists and pairs stand for themselves in an AST.
  def transform(
        {:{}, _meta, [:re_exported_pattern, _header, _source, _opts, _code] = data},
        context
      ) do
    data
    |> List.to_tuple()
    |> HologramRegex.to_client_pattern()
    |> Tuple.to_list()
    |> build_tuple_type_ir(context)
  end

  def transform({:{}, _meta, data}, context) do
    build_tuple_type_ir(data, context)
  end

  def transform({_el_1, _el_2} = data, context) do
    data
    |> Tuple.to_list()
    |> build_tuple_type_ir(context)
  end

  # --- PRESERVE ORDER (BEGIN) ---

  def transform({{:., _meta_2, [module, function]}, meta_1, args}, context) do
    transform_remote_function_call(module, function, args, meta_1, context)
  end

  # __STACKTRACE__ is a special form available inside rescue/catch clauses.
  # In rescue/catch clause scope it evaluates to the stacktrace captured on
  # the error being handled.
  def transform({:__STACKTRACE__, _meta, _module}, _context) do
    %IR.Stacktrace{}
  end

  def transform({name, meta, module}, _context) when is_atom(name) and not is_list(module) do
    transform_variable(name, meta)
  end

  def transform({function, meta, args}, context) when is_atom(function) and is_list(args) do
    %IR.LocalFunctionCall{
      function: function,
      args: transform_list(args, context),
      line: meta[:line]
    }
  end

  # --- PRESERVE ORDER (END) ---

  @doc """
  Prints debug info for intercepted transform/2 calls.
  """
  @spec debug(
          {module, atom, list(AST.t() | Context.t())},
          IR.t() | %{__struct__: FunctionClauseError},
          integer
        ) :: :ok
  def debug({_module, _function, [ast, context] = _args}, result, _start_timestamp) do
    # credo:disable-for-lines:10 /Credo.Check.Refactor.IoPuts|Credo.Check.Warning.IoInspect/
    IO.puts("\nTRANSFORM...............................\n")
    IO.puts("ast")
    IO.inspect(ast)
    IO.puts("")
    IO.puts("context")
    IO.inspect(context)
    IO.puts("")
    IO.puts("result")
    IO.inspect(result)
    IO.puts("\n........................................\n")
  end

  defp build_cond_clause_ir({:->, _meta, [[condition], body]}, context) do
    %IR.CondClause{
      condition: transform(condition, context),
      body: transform(body, context)
    }
  end

  defp build_function_capture_args(0, _meta), do: []

  # sobelow_skip ["DOS.BinToAtom"]
  defp build_function_capture_args(arity, meta) do
    arg_meta = Keyword.put(meta, :version, nil)

    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    Enum.map(1..arity, &{:"$#{&1}", arg_meta, nil})
  end

  defp build_try_catch_clause(kind, value, guards, body, context) do
    pattern_context = %{context | pattern?: true}

    kind_ir =
      if kind do
        transform(kind, pattern_context)
      else
        %IR.AtomType{value: :throw}
      end

    guards_ir =
      if guards do
        transform_guards(guards, context)
      else
        []
      end

    %IR.TryCatchClause{
      kind: kind_ir,
      value: transform(value, pattern_context),
      guards: guards_ir,
      body: transform(body, context)
    }
  end

  defp build_try_rescue_clause(variable, modules, body, context) do
    variable_ir =
      if variable do
        transform(variable, context)
      else
        nil
      end

    %IR.TryRescueClause{
      variable: variable_ir,
      modules: transform_list(modules, context),
      body: transform(body, context)
    }
  end

  defp build_tuple_type_ir(data, context) do
    %IR.TupleType{data: transform_list(data, context)}
  end

  defp determine_function_capture_arity({:&, _meta, [index]}, arity)
       when is_integer(index) and index > arity,
       do: index

  defp determine_function_capture_arity(ast, arity) when is_list(ast) do
    Enum.reduce(ast, arity, &determine_function_capture_arity/2)
  end

  defp determine_function_capture_arity({_marker, _meta, children}, arity)
       when is_list(children) do
    determine_function_capture_arity(children, arity)
  end

  defp determine_function_capture_arity(_ast, arity), do: arity

  defp filter_out_empty_bitstring_segments(segments) do
    Enum.reject(segments, &match?(%IR.BitstringSegment{value: %IR.StringType{value: ""}}, &1))
  end

  defp flatten_bitstring_segments(segments) do
    segments
    |> Enum.reduce([], fn segment, acc ->
      case segment do
        %IR.BitstringSegment{value: %IR.BitstringType{segments: nested_segments}} ->
          Enum.reverse(nested_segments) ++ acc

        segment ->
          [segment | acc]
      end
    end)
    |> Enum.reverse()
  end

  defp has_cons_operator?([]), do: false

  defp has_cons_operator?(list) do
    match?({:|, _meta, _args}, List.last(list))
  end

  # An integer literal in a float segment stands for the float with the same value,
  # so <<1::float>> = <<1.0::float>> matches on the BEAM. A pinned integer doesn't,
  # and only the compiler can tell the two apart.
  defp maybe_convert_float_segment_integer_literal(%IR.IntegerType{value: value} = ir, :float) do
    integer_to_float_type(value, ir)
  end

  defp maybe_convert_float_segment_integer_literal(
         %IR.LocalFunctionCall{function: :-, args: [%IR.IntegerType{value: value}]} = ir,
         :float
       ) do
    integer_to_float_type(-value, ir)
  end

  defp maybe_convert_float_segment_integer_literal(
         %IR.LocalFunctionCall{function: :+, args: [%IR.IntegerType{value: value}]} = ir,
         :float
       ) do
    integer_to_float_type(value, ir)
  end

  defp maybe_convert_float_segment_integer_literal(ir, _type), do: ir

  # An integer outside the float range stays an integer.
  defp integer_to_float_type(value, ir) do
    %IR.FloatType{value: :erlang.float(value)}
  rescue
    ArgumentError -> ir
  end

  defp maybe_add_default_bitstring_type_modifier(modifiers, value) do
    if Keyword.has_key?(modifiers, :type) do
      modifiers
    else
      case value do
        %IR.FloatType{} ->
          [{:type, :float} | modifiers]

        %IR.StringType{value: value} ->
          [{:type, string_literal_segment_type(value)} | modifiers]

        _value ->
          [{:type, :integer} | modifiers]
      end
    end
  end

  # A literal with bytes that aren't valid UTF-8 can't be a utf8 segment, so the BEAM splices its
  # bytes in as a binary.
  defp string_literal_segment_type(value) do
    if String.valid?(value), do: :utf8, else: :binary
  end

  defp transform_anonymous_function_clause(
         {:->, meta_1, [[{:when, _meta_2, params_and_guards}], body]},
         context
       ) do
    {guards, params} = List.pop_at(params_and_guards, -1)

    %IR.FunctionClause{
      params: transform_list(params, %{context | pattern?: true}),
      guards: transform_guards(guards, context),
      body: transform(body, context),
      line: meta_1[:line]
    }
  end

  defp transform_anonymous_function_clause({:->, meta, [params, body]}, context) do
    %IR.FunctionClause{
      params: transform_list(params, %{context | pattern?: true}),
      guards: [],
      body: transform(body, context),
      line: meta[:line]
    }
  end

  defp transform_bitstring_modifiers({:-, _meta, [left, right]}, context, modifiers) do
    new_modifiers = transform_bitstring_modifiers(left, context, modifiers)
    transform_bitstring_modifiers(right, context, new_modifiers)
  end

  defp transform_bitstring_modifiers({:*, _meta, [size, unit]}, context, modifiers) do
    size = transform(size, context)
    [{:unit, unit} | [{:size, size} | modifiers]]
  end

  defp transform_bitstring_modifiers({:big, _meta, _data}, _context, modifiers) do
    [{:endianness, :big} | modifiers]
  end

  defp transform_bitstring_modifiers({:binary, _meta, _data}, _context, modifiers) do
    [{:type, :binary} | modifiers]
  end

  defp transform_bitstring_modifiers({:bits, _meta, _data}, _context, modifiers) do
    [{:type, :bitstring} | modifiers]
  end

  defp transform_bitstring_modifiers({:bitstring, _meta, _data}, _context, modifiers) do
    [{:type, :bitstring} | modifiers]
  end

  defp transform_bitstring_modifiers({:bytes, _meta, _data}, _context, modifiers) do
    [{:type, :binary} | modifiers]
  end

  defp transform_bitstring_modifiers({:float, _meta, _data}, _context, modifiers) do
    [{:type, :float} | modifiers]
  end

  defp transform_bitstring_modifiers({:integer, _meta, _data}, _context, modifiers) do
    [{:type, :integer} | modifiers]
  end

  defp transform_bitstring_modifiers({:little, _meta, _data}, _context, modifiers) do
    [{:endianness, :little} | modifiers]
  end

  defp transform_bitstring_modifiers({:native, _meta, _data}, _context, modifiers) do
    [{:endianness, :native} | modifiers]
  end

  defp transform_bitstring_modifiers({:signed, _meta, _data}, _context, modifiers) do
    [{:signedness, :signed} | modifiers]
  end

  defp transform_bitstring_modifiers({:size, _meta, [size]}, context, modifiers) do
    [{:size, transform(size, context)} | modifiers]
  end

  defp transform_bitstring_modifiers({:unit, _meta, [unit]}, _context, modifiers) do
    [{:unit, unit} | modifiers]
  end

  defp transform_bitstring_modifiers({:unsigned, _meta, _data}, _context, modifiers) do
    [{:signedness, :unsigned} | modifiers]
  end

  defp transform_bitstring_modifiers({:utf8, _meta, _data}, _context, modifiers) do
    [{:type, :utf8} | modifiers]
  end

  defp transform_bitstring_modifiers({:utf16, _meta, _data}, _context, modifiers) do
    [{:type, :utf16} | modifiers]
  end

  defp transform_bitstring_modifiers({:utf32, _meta, _data}, _context, modifiers) do
    [{:type, :utf32} | modifiers]
  end

  defp transform_bitstring_modifiers(size, context, modifiers) do
    [{:size, transform(size, context)} | modifiers]
  end

  defp transform_bitstring_segment({:"::", _meta, [left, right]}, context) do
    value = transform(left, context)

    modifiers =
      right
      |> transform_bitstring_modifiers(context, [])
      |> maybe_add_default_bitstring_type_modifier(value)

    %IR.BitstringSegment{
      value: maybe_convert_float_segment_integer_literal(value, modifiers[:type]),
      modifiers: modifiers
    }
  end

  defp transform_bitstring_segment(ast, context) do
    value = transform(ast, context)
    modifiers = maybe_add_default_bitstring_type_modifier([], value)

    %IR.BitstringSegment{value: value, modifiers: modifiers}
  end

  defp transform_comprehension_part({:<-, _meta, _args} = ast, acc, context) do
    clause = transform(ast, context)
    %{acc | qualifiers: [clause | acc.qualifiers]}
  end

  defp transform_comprehension_part({:<<>>, meta, parts} = ast, acc, context)
       when is_list(parts) do
    case List.last(parts) do
      {:<-, _arrow_meta, [last_segment, source]} ->
        match_ast = {:<<>>, meta, List.replace_at(parts, -1, last_segment)}

        generator = %IR.ComprehensionBitstringGenerator{
          match: transform(match_ast, context),
          body: transform(source, context)
        }

        %{acc | qualifiers: [generator | acc.qualifiers]}

      _last_segment ->
        filter = %IR.ComprehensionFilter{expression: transform(ast, context)}
        %{acc | qualifiers: [filter | acc.qualifiers]}
    end
  end

  defp transform_comprehension_part(opts, acc, context) when is_list(opts) do
    Enum.reduce(opts, acc, &transform_comprehension_opt(&1, &2, context))
  end

  defp transform_comprehension_part(filter, acc, context) do
    filter = %IR.ComprehensionFilter{expression: transform(filter, context)}
    %{acc | qualifiers: [filter | acc.qualifiers]}
  end

  defp transform_comprehension_opt(
         {:do, {:__block__, [], [[{:->, _meta, _body} | _clauses_tail] = clauses]}},
         acc,
         context
       ) do
    reducer = %{acc.reducer | clauses: transform_list(clauses, context)}
    %{acc | reducer: reducer}
  end

  defp transform_comprehension_opt({:do, block}, acc, context) do
    %{acc | mapper: transform(block, context)}
  end

  # Elixir adds "into: []" to a comprehension whose result is used, unless it has an :into or a
  # :reduce already, so one with neither has an unused result.
  defp transform_comprehension_opt({:into, collectable}, acc, context) do
    %{acc | collectable: transform(collectable, context), unused?: false}
  end

  defp transform_comprehension_opt({:reduce, initial_value}, acc, context) do
    reducer = %{
      initial_value: transform(initial_value, context),
      clauses: []
    }

    %{acc | reducer: reducer, unused?: false}
  end

  defp transform_comprehension_opt({:uniq, unique}, acc, context) do
    %{acc | unique: transform(unique, context)}
  end

  defp transform_function_capture(function_ast, arity, meta, context) do
    args = build_function_capture_args(arity, meta)
    ast = {:fn, meta, [{:->, meta, [args, {:__block__, [], [{function_ast, meta, args}]}]}]}
    transform(ast, context)
  end

  defp transform_function_definition(marker, name, params, guards, body, meta, context) do
    visibility =
      if marker == :def do
        :public
      else
        :private
      end

    guards_asts =
      if guards do
        split_guards(guards)
      else
        []
      end

    guards_ir = Enum.map(guards_asts, &transform(&1, context))
    params_ir = transform_list(params, %{context | pattern?: true})

    %IR.FunctionDefinition{
      name: name,
      arity: Enum.count(params_ir),
      visibility: visibility,
      clause: %IR.FunctionClause{
        params: params_ir,
        guards: guards_ir,
        body: transform(body, context),
        line: meta[:line],
        blame: ClauseBlame.build(params, guards_asts)
      }
    }
  end

  defp split_guards({:when, _meta, [guard, rest]}) do
    [guard | split_guards(rest)]
  end

  defp split_guards(ast) do
    [ast]
  end

  defp transform_guards(ast, context) do
    ast
    |> split_guards()
    |> Enum.map(&transform(&1, context))
  end

  defp transform_list(list, context) do
    list
    |> List.wrap()
    |> Enum.map(&transform(&1, context))
  end

  defp transform_list_with_cons_operator(list, context) do
    list
    |> Enum.reverse()
    |> Enum.reduce(nil, fn
      {:|, _meta, [head, tail]}, nil ->
        %IR.ConsOperator{
          head: transform(head, context),
          tail: transform(tail, context)
        }

      item, acc ->
        %IR.ConsOperator{
          head: transform(item, context),
          tail: acc
        }
    end)
  end

  defp transform_map_update(map, data, meta, context) do
    data_ir =
      Enum.map(data, fn {key, value} ->
        {transform(key, context), transform(value, context)}
      end)

    %IR.MapUpdateOperator{
      map: transform(map, context),
      data: data_ir,
      line: meta[:line]
    }
  end

  defp transform_remote_function_call(module, function, args, meta, context) do
    %IR.RemoteFunctionCall{
      module: transform(module, context),
      function: function,
      args: transform_list(args, context),
      line: meta[:line]
    }
  end

  defp transform_try_catch_clause(
         {:->, _meta_1, [[{:when, _meta_2, [kind, value, guards]}], body]},
         context
       ) do
    build_try_catch_clause(kind, value, guards, body, context)
  end

  defp transform_try_catch_clause(
         {:->, _meta_1, [[{:when, _meta_2, [value, guards]}], body]},
         context
       ) do
    build_try_catch_clause(nil, value, guards, body, context)
  end

  defp transform_try_catch_clause({:->, _meta, [[kind, value], body]}, context) do
    build_try_catch_clause(kind, value, nil, body, context)
  end

  defp transform_try_catch_clause({:->, _meta, [[value], body]}, context) do
    build_try_catch_clause(nil, value, nil, body, context)
  end

  defp transform_try_opt({:after, block}, acc, context) do
    %{acc | after_block: transform(block, context)}
  end

  defp transform_try_opt({:catch, clauses}, acc, context) do
    catch_clauses = Enum.map(clauses, &transform_try_catch_clause(&1, context))
    %{acc | catch_clauses: catch_clauses}
  end

  defp transform_try_opt({:do, block}, acc, context) do
    %{acc | body: transform(block, context)}
  end

  defp transform_try_opt({:else, clauses}, acc, context) do
    %{acc | else_clauses: transform_list(clauses, context)}
  end

  defp transform_try_opt({:rescue, clauses}, acc, context) do
    rescue_clauses = Enum.map(clauses, &transform_try_rescue_clause(&1, context))
    %{acc | rescue_clauses: rescue_clauses}
  end

  defp transform_try_rescue_clause(
         {:->, _meta_1, [[{:in, _meta_2, [variable, modules]}], body]},
         context
       ) do
    build_try_rescue_clause(variable, modules, body, context)
  end

  defp transform_try_rescue_clause(
         {:->, _meta_1, [[{:__aliases__, _meta_2, _segments} = module], body]},
         context
       ) do
    build_try_rescue_clause(nil, [module], body, context)
  end

  defp transform_try_rescue_clause({:->, _meta_1, [[modules], body]}, context)
       when is_list(modules) do
    build_try_rescue_clause(nil, modules, body, context)
  end

  defp transform_try_rescue_clause({:->, _meta_1, [[variable], body]}, context) do
    build_try_rescue_clause(variable, [], body, context)
  end

  # sobelow_skip ["DOS.BinToAtom"]
  defp transform_variable(name, meta) when is_list(meta) do
    case to_string(name) do
      # Elixir 1.20+ expands captures into an anonymous function whose generated params are
      # all named :"_&", with the :capture metadata holding the original &N index. Normalize
      # them to the same :"$N" variables that source-code captures produce.
      "_&" ->
        # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
        %IR.Variable{name: :"$#{Keyword.fetch!(meta, :capture)}", version: nil}

      _other ->
        transform_variable(name, Keyword.get(meta, :version))
    end
  end

  defp transform_variable(name, version) do
    case to_string(name) do
      "_" <> _rest ->
        %IR.MatchPlaceholder{}

      _fallback ->
        %IR.Variable{name: name, version: version}
    end
  end

  defp transform_with_clause(
         {:<-, _meta_1, [{:when, _meta_2, [match, guards]}, expr]},
         context
       ) do
    %IR.WithMatchClause{
      match: transform(match, %{context | pattern?: true}),
      guards: transform_guards(guards, context),
      expression: transform(expr, context)
    }
  end

  defp transform_with_clause({:<-, _meta, [match, expr]}, context) do
    %IR.WithMatchClause{
      match: transform(match, %{context | pattern?: true}),
      guards: [],
      expression: transform(expr, context)
    }
  end

  defp transform_with_clause(clause, context) do
    %IR.WithBareClause{
      expression: transform(clause, context)
    }
  end

  defp transform_with_else_clause(
         {:->, _meta_1, [[{:when, _meta_2, [match, guards]}], body]},
         context
       ) do
    %IR.Clause{
      match: transform(match, %{context | pattern?: true}),
      guards: transform_guards(guards, context),
      body: transform(body, context)
    }
  end

  defp transform_with_else_clause({:->, _meta, [[match], body]}, context) do
    %IR.Clause{
      match: transform(match, %{context | pattern?: true}),
      guards: [],
      body: transform(body, context)
    }
  end
end
