defmodule Hologram.Compiler.ClauseHeadEncoder do
  @moduledoc false

  alias Hologram.Commons.StringUtils
  alias Hologram.Compiler.Context
  alias Hologram.Compiler.IR
  alias Hologram.Compiler.JsCode

  # The literal sets of the code being encoded, each list of literals with the number its set
  # got, kept in the process dictionary: a set is declared once, in front of the code that uses
  # it, and the place that needs one is deep inside that code.
  @literal_sets_key {__MODULE__, :literal_sets}

  # The function clauses whose variables were counted, each with the ones that occur in it once,
  # latest first, kept in the process dictionary: every integer segment of a clause asks for them,
  # and counting walks the whole clause.
  @unused_variables_key {__MODULE__, :unused_variables}

  @doc """
  Generates the interpreter registration statement carrying the clause heads of
  the given manually ported Elixir function.

  A manually ported function has no encoded clauses of its own, so its raise
  sites have nothing to report attempted clauses from - this registers the
  heads the server would blame, without their bodies.

  ## Examples

      iex> encode_elixir_function_clause_heads("Code", :ensure_compiled, 1, :public, clauses, context)
      "Interpreter.defineFunctionClauseHeads(\"Code\", \"ensure_compiled\", 1, \"public\", [...]);"
  """
  @spec encode_elixir_function_clause_heads(
          String.t(),
          atom,
          non_neg_integer,
          :public | :private,
          list(IR.FunctionClause.t()),
          Context.t()
        ) :: String.t()
  def encode_elixir_function_clause_heads(
        module_name,
        function,
        arity,
        visibility,
        clauses,
        context
      ) do
    heads_js = encode_as_array(clauses, context, &encode_clause_head/2)

    declare_literal_sets(
      ~s/Interpreter.defineFunctionClauseHeads(#{JsCode.encode_as_string(module_name, true)}, #{JsCode.encode_as_string(Atom.to_string(function), true)}, #{arity}, "#{visibility}", #{heads_js});/,
      context
    )
  after
    # Taken out whatever happens, so nothing collected on the way outlives the statement.
    Process.delete(@literal_sets_key)
    Process.delete(@unused_variables_key)
  end

  @doc """
  Encodes the IR of a param or a guard to JavaScript source code.

  ## Examples

      iex> ir = %IR.ListType{
      ...>   data: [
      ...>     %IR.IntegerType{value: 1},
      ...>     %IR.AtomType{value: :abc}
      ...>   ]
      ...> }
      iex> encode_ir(ir, %Context{})
      "Type.list([Type.integer(1n), Type.atom(\"abc\")])"
  """
  @spec encode_ir(IR.t(), Context.t()) :: String.t()
  def encode_ir(ir, context)

  def encode_ir(%IR.AtomType{value: value}, _context) do
    encode_primitive_type(:atom, value, true)
  end

  # See: https://hexdocs.pm/elixir/Kernel.SpecialForms.html#%3C%3C%3E%3E/1
  def encode_ir(
        %IR.BitstringSegment{value: %IR.StringType{value: value}, modifiers: modifiers},
        context
      ) do
    {value, modifiers} = encode_utf_literal(value, modifiers)

    # Text goes as a string; bytes that are not text go as a bitstring, which the client splices
    # in whole. See encode_bytes/1.
    value_str =
      if String.valid?(value) do
        encode_primitive_type(:string, value, true)
      else
        encode_bytes(value)
      end

    encode_bitstring_segment(value_str, modifiers, context)
  end

  # See: https://hexdocs.pm/elixir/Kernel.SpecialForms.html#%3C%3C%3E%3E/1
  def encode_ir(
        %IR.BitstringSegment{value: value, modifiers: modifiers},
        context
      ) do
    value_ir =
      if unused_integer_segment?(value, modifiers, context) do
        %IR.MatchPlaceholder{}
      else
        value
      end

    value_str = encode_ir(value_ir, context)
    encode_bitstring_segment(value_str, modifiers, context)
  end

  def encode_ir(%IR.BitstringType{segments: segments}, %{pattern?: true} = context) do
    segments
    |> encode_bitstring_segments(context)
    |> StringUtils.wrap("Type.bitstringPattern([", "])")
  end

  def encode_ir(%IR.BitstringType{segments: segments}, %{pattern?: false} = context) do
    segments
    |> encode_bitstring_segments(context)
    |> StringUtils.wrap("Type.bitstring([", "])")
  end

  def encode_ir(%IR.ConsOperator{head: head, tail: tail}, %{pattern?: true} = context) do
    "Type.consPattern(#{encode_ir(head, context)}, #{encode_ir(tail, context)})"
  end

  def encode_ir(%IR.ConsOperator{head: head, tail: tail}, %{pattern?: false} = context) do
    "Interpreter.consOperator(#{encode_ir(head, context)}, #{encode_ir(tail, context)})"
  end

  def encode_ir(%IR.DotOperator{left: left, right: right}, context) do
    "Interpreter.dotOperator(#{encode_ir(left, context)}, #{encode_ir(right, context)})"
  end

  def encode_ir(%IR.FloatType{value: value}, _context) do
    encode_primitive_type(:float, value, false)
  end

  def encode_ir(%IR.IntegerType{value: value}, _context) do
    encode_primitive_type(:integer, "#{value}n", false)
  end

  def encode_ir(%IR.ListType{data: data}, context) do
    data_str = encode_as_array(data, context)
    "Type.list(#{data_str})"
  end

  def encode_ir(%IR.MapType{data: data}, context) do
    data
    |> Enum.sort()
    |> Enum.map_join(", ", fn {key, value} ->
      "[" <> encode_ir(key, context) <> ", " <> encode_ir(value, context) <> "]"
    end)
    |> StringUtils.wrap("Type.map([", "])")
  end

  # Inside a pattern neither side is a value to match the other against - both
  # constrain the term being matched, and a variable on either side binds to
  # that term. So the match is carried into the pattern, to be matched against
  # each of its sides in turn.
  def encode_ir(%IR.MatchOperator{left: left, right: right}, %{pattern?: true} = context) do
    left_js = encode_ir(left, context)
    right_js = encode_ir(right, context)

    "Type.matchPattern(#{left_js}, #{right_js})"
  end

  def encode_ir(%IR.MatchPlaceholder{}, _context) do
    "Type.matchPlaceholder()"
  end

  def encode_ir(
        %IR.RemoteFunctionCall{
          module: %IR.AtomType{value: :erlang},
          function: function,
          args: [_left, _right]
        } = ir,
        context
      )
      when function in [:andalso, :orelse] do
    encode_short_circuit(ir, context)
  end

  def encode_ir(
        %IR.RemoteFunctionCall{
          module: %IR.AtomType{value: module},
          function: function,
          args: args
        },
        context
      ) do
    class_js = JsCode.encode_module_ref(module, context.module)
    key_js = JsCode.encode_as_string("#{Atom.to_string(function)}/#{length(args)}", true)
    args_js = Enum.map_join(args, ", ", &encode_ir(&1, context))

    "#{class_js}[#{key_js}](#{args_js})"
  end

  def encode_ir(%IR.StringType{value: value}, _context) do
    if String.valid?(value) do
      encode_primitive_type(:bitstring, value, true)
    else
      encode_bytes(value)
    end
  end

  def encode_ir(%IR.TupleType{data: data}, context) do
    data_js = encode_as_array(data, context)
    "Type.tuple(#{data_js})"
  end

  def encode_ir(%IR.Variable{name: name, version: version}, %{pattern?: true}) do
    var_name = encode_var_name(name, version)
    ~s/Type.variablePattern("#{var_name}")/
  end

  def encode_ir(%IR.Variable{name: name, version: version}, %{pattern?: false}) do
    encode_var(name, version)
  end

  # The operands on the left side of a blamed and/or chain, each paired with its IR, in front of
  # the given ones. The walk follows the blame tree and takes the IR along with it, so it stops
  # where the blame tree does: a leaf can stand for a whole chain of the same operator, which the
  # server renders as one expression.
  defp collect_blame_operands(
         operator,
         {operator, left, right},
         %IR.RemoteFunctionCall{module: %IR.AtomType{value: :erlang}, args: [left_ir, right_ir]},
         acc
       ) do
    collect_blame_operands(operator, left, left_ir, [{right, right_ir} | acc])
  end

  defp collect_blame_operands(_operator, guard, guard_ir, acc), do: [{guard, guard_ir} | acc]

  # The operands of a chain of calls to the given short-circuit operator, in the order they are
  # evaluated. The operator is associative, the boolean check on each tested operand included, so
  # the way the calls are nested in each other makes no difference to the result.
  defp collect_chain_operands(function, ir, acc \\ [])

  defp collect_chain_operands(
         function,
         %IR.RemoteFunctionCall{
           module: %IR.AtomType{value: :erlang},
           function: function,
           args: [left, right]
         },
         acc
       ) do
    right_acc = collect_chain_operands(function, right, acc)
    collect_chain_operands(function, left, right_acc)
  end

  defp collect_chain_operands(_function, ir, acc), do: [ir | acc]

  # Adds the occurrences of each versioned variable in the given IR to the given counts.
  defp count_variables(%IR.Variable{version: nil}, counts), do: counts

  defp count_variables(%IR.Variable{name: name, version: version}, counts) do
    Map.update(counts, {name, version}, 1, &(&1 + 1))
  end

  defp count_variables(ir, counts) when is_list(ir) do
    Enum.reduce(ir, counts, &count_variables/2)
  end

  defp count_variables(ir, counts) when is_map(ir) do
    ir
    |> Map.values()
    |> count_variables(counts)
  end

  defp count_variables(ir, counts) when is_tuple(ir) do
    ir
    |> Tuple.to_list()
    |> count_variables(counts)
  end

  defp count_variables(_ir, counts), do: counts

  # Puts the declarations of the literal sets collected so far in front of the given statement, in
  # a block that keeps their names to that statement.
  defp declare_literal_sets(statement_js, context) do
    declarations_js =
      @literal_sets_key
      |> Process.get(%{})
      |> encode_literal_set_declarations(context)

    if declarations_js == "" do
      statement_js
    else
      "{\n#{declarations_js}#{statement_js}\n}"
    end
  end

  defp encode_as_array(data, context, encoder \\ &encode_ir/2) do
    data
    |> Enum.map_join(", ", &encoder.(&1, context))
    |> StringUtils.wrap("[", "]")
  end

  defp encode_as_object(properties) do
    properties
    |> Enum.map_join(", ", fn {name, value} -> "#{name}: #{value}" end)
    |> StringUtils.wrap("{", "}")
  end

  # Browsers run on little-endian hardware, so that's what native means on the client.
  defp encode_bitstring_modifier({:endianness, :native}, _context) do
    ~s(endianness: "little")
  end

  # The patterns of a clause head are built before any param is matched, and a computed size can read
  # what the segments before it bind, so it goes as a closure, which the client calls once it gets to
  # the segment.
  defp encode_bitstring_modifier({:size, size}, %{pattern?: true} = context)
       when not is_struct(size, IR.IntegerType) do
    "size: #{encode_closure(size, %{context | pattern?: false})}"
  end

  defp encode_bitstring_modifier({:size, size}, context) do
    "size: #{encode_ir(size, context)}"
  end

  defp encode_bitstring_modifier({:unit, unit}, _context) do
    "unit: #{unit}n"
  end

  defp encode_bitstring_modifier({name, value}, _context) do
    ~s(#{name}: "#{value}")
  end

  defp encode_bitstring_segment(value_str, modifiers, context) do
    modifiers_str =
      modifiers
      |> Enum.map_join(", ", &encode_bitstring_modifier(&1, context))
      |> StringUtils.wrap("{", "}")

    "Type.bitstringSegment(#{value_str}, #{modifiers_str})"
  end

  defp encode_bitstring_segments(segments, context) do
    Enum.map_join(segments, ", ", &encode_ir(&1, context))
  end

  # The JavaScript boolean a short-circuit operator tests the given operand by. An operand that
  # is a chain of the other operator is written with that operator, every one of its operands
  # tested - the last one too, since the chain's result is what gets tested.
  defp encode_boolean_test({:literal_run, subject, literals}, context) do
    encode_literal_set_lookup(subject, literals, context)
  end

  defp encode_boolean_test(
         %IR.RemoteFunctionCall{module: %IR.AtomType{value: :erlang}, function: function} = ir,
         context
       )
       when function in [:andalso, :orelse] do
    function
    |> collect_chain_operands(ir)
    |> group_literal_runs(function)
    |> encode_boolean_tests(function, context)
    |> StringUtils.wrap("(", ")")
  end

  defp encode_boolean_test(ir, context) do
    "Interpreter.toBoolean(#{encode_ir(ir, context)})"
  end

  defp encode_boolean_tests(operands, function, context) do
    Enum.map_join(
      operands,
      short_circuit_operator(function),
      &encode_boolean_test(&1, context)
    )
  end

  # A string literal carries text and nothing else: the client reads it back through UTF-8, so a
  # byte that is not valid UTF-8 has no spelling in one - an escape naming the byte comes back as
  # the UTF-8 bytes of the character it named. A binary holding such a byte travels as the hex of
  # its bytes instead, and the client rebuilds them as they were. Lowercase, which is the one
  # spelling of hex the client writes and the server reads. Linear, like the escaping it replaces.
  defp encode_bytes(binary) do
    ~s/Type.bitstring("#{Base.encode16(binary, case: :lower)}", "hex")/
  end

  # The last operand of a chain, which is the chain's value as it is.
  defp encode_chain_value({:literal_run, subject, literals}, context) do
    "Type.boolean(#{encode_literal_set_lookup(subject, literals, context)})"
  end

  defp encode_chain_value(ir, context), do: encode_ir(ir, context)

  # The clause head is rendered at build time, but which of its parts failed to
  # match is known only at raise time, so each guard leaf travels with its own
  # closure for the client to evaluate. The leaves line up with the guard IR,
  # which carries the same and/or structure they were split at. The operands of
  # a chain are written side by side, so the nesting of the output does not grow
  # with the length of the chain. Only the left side of a chain is taken apart,
  # which is the side `in` and a written-out chain nest on.
  defp encode_clause_blame(%IR.FunctionClause{blame: nil}, _context), do: nil

  defp encode_clause_blame(%IR.FunctionClause{blame: blame} = clause, context) do
    if Hologram.client_stacktraces?() do
      encode_clause_blame_properties(blame, clause.guards, context)
    end
  end

  defp encode_clause_blame_properties(blame, guards_ir, context) do
    params = Enum.map_join(blame.params, ", ", &JsCode.encode_as_string(&1, true))

    guards =
      blame.guards
      |> Enum.zip(guards_ir)
      |> Enum.map_join(", ", fn {guard, guard_ir} ->
        encode_clause_blame_guard(guard, guard_ir, context)
      end)

    encode_as_object(
      params: StringUtils.wrap(params, "[", "]"),
      guards: StringUtils.wrap(guards, "[", "]")
    )
  end

  defp encode_clause_blame_guard(
         {operator, left, right},
         %IR.RemoteFunctionCall{module: %IR.AtomType{value: :erlang}, args: [left_ir, right_ir]},
         context
       ) do
    operands =
      operator
      |> collect_blame_operands(left, left_ir, [{right, right_ir}])
      |> Enum.map_join(", ", fn {operand, operand_ir} ->
        encode_clause_blame_guard(operand, operand_ir, context)
      end)

    encode_as_object(
      operator: JsCode.encode_as_string(operator, true),
      operands: StringUtils.wrap(operands, "[", "]")
    )
  end

  defp encode_clause_blame_guard({:leaf, source}, guard_ir, context) do
    encode_as_object(
      source: JsCode.encode_as_string(source, true),
      test: encode_closure(guard_ir, context)
    )
  end

  defp encode_clause_head(%IR.FunctionClause{} = clause, context) do
    clause_context = %{context | clause: clause}
    params_array = encode_as_array(clause.params, %{clause_context | pattern?: true})

    properties =
      Enum.reject(
        [
          params: "(context) => #{params_array}",
          guards: encode_as_array(clause.guards, clause_context, &encode_closure/2),
          blame: encode_clause_blame(clause, clause_context)
        ],
        fn {_name, value} -> is_nil(value) end
      )

    encode_as_object(properties)
  end

  defp encode_closure(ir, context) do
    "(context) => #{encode_ir(ir, context)}"
  end

  # One constant per literal set, named after the set's number, in the order of the numbers. A
  # set builds its literals on its first lookup, so declaring one costs nothing until it is used.
  defp encode_literal_set_declarations(literal_sets, context) do
    literal_sets
    |> Enum.sort_by(fn {_literals, index} -> index end)
    |> Enum.map_join("", fn {literals, index} ->
      literals_js = encode_as_array(literals, context)

      "const s#{index} = Interpreter.literalSet(() => #{literals_js});\n"
    end)
  end

  # Whether the subject is one of the literals, as a JavaScript boolean. The answer is the one
  # the comparisons of the run would give, with the subject read once.
  defp encode_literal_set_lookup(subject, literals, context) do
    set_name = register_literal_set(literals)
    subject_js = encode_ir(subject, context)

    "#{set_name}.has(#{subject_js})"
  end

  defp encode_primitive_type(type, value, as_string)

  defp encode_primitive_type(type, value, true) do
    value_str = JsCode.encode_as_string(value, true)
    encode_primitive_type(type, value_str, false)
  end

  defp encode_primitive_type(type, value, false) do
    "Type.#{type}(#{value})"
  end

  # :erlang.andalso/2 and :erlang.orelse/2 are operators, and are written with JavaScript's own.
  # The operands of a chain sit side by side, so the nesting of the output does not grow with the
  # length of the chain. Every operand but the last is tested as a boolean. The last one is the
  # chain's value as it is.
  #
  # A literal run counts as one operand, so a chain that is nothing but a run has no operand to
  # test and is the run's value.
  defp encode_short_circuit(%IR.RemoteFunctionCall{function: function} = ir, context) do
    {tested, [last]} =
      function
      |> collect_chain_operands(ir)
      |> group_literal_runs(function)
      |> Enum.split(-1)

    tests_js = encode_boolean_tests(tested, function, context)
    last_js = encode_chain_value(last, context)

    case {function, tested} do
      {_function, []} -> last_js
      {:andalso, _tested} -> "(#{tests_js} ? #{last_js} : Type.boolean(false))"
      {:orelse, _tested} -> "(#{tests_js} ? Type.boolean(true) : #{last_js})"
    end
  end

  # A text literal in a utf8, utf16 or utf32 segment stands for one segment per code point, and its
  # bytes are known at build time, so it's encoded as a binary segment holding them.
  defp encode_utf_literal(value, modifiers) do
    endianness = if modifiers[:endianness] in [:little, :native], do: :little, else: :big

    case modifiers[:type] do
      :utf8 ->
        {value, [type: :binary]}

      type when type in [:utf16, :utf32] ->
        {:unicode.characters_to_binary(value, :utf8, {type, endianness}), [type: :binary]}

      _type ->
        {value, modifiers}
    end
  end

  defp encode_var(name, version) do
    var_name = encode_var_name(name, version)

    if String.match?(var_name, ~r/[^a-zA-Z0-9_]+/) do
      ~s'context.vars["#{var_name}"]'
    else
      "context.vars.#{var_name}"
    end
  end

  defp encode_var_name(name, nil) do
    JsCode.encode_as_string(name, false)
  end

  defp encode_var_name(name, version) do
    JsCode.encode_as_string(name, false) <> "_#{version}"
  end

  # Replaces each literal run among the operands of a chain with one operand that stands for the
  # whole run: {:literal_run, subject, literals}. A literal run is two or more operands in a row
  # of an :erlang.orelse/2 chain that strictly compare the same subject with a literal, which is
  # what `subject in [literals]` expands to in a guard. A run becomes a lookup in a set.
  defp group_literal_runs(operands, :orelse) do
    operands
    |> Enum.chunk_by(&literal_run_subject/1)
    |> Enum.flat_map(&merge_literal_run/1)
  end

  defp group_literal_runs(operands, :andalso), do: operands

  # Whether the given IR is a term written out in the code, with nothing in it to evaluate.
  defp literal?(%IR.AtomType{}), do: true

  defp literal?(%IR.FloatType{}), do: true

  defp literal?(%IR.IntegerType{}), do: true

  defp literal?(%IR.ListType{data: data}), do: Enum.all?(data, &literal?/1)

  defp literal?(%IR.StringType{}), do: true

  defp literal?(%IR.TupleType{data: data}), do: Enum.all?(data, &literal?/1)

  defp literal?(_ir), do: false

  # The subject of a strict comparison with a literal that can be part of a literal run, nil for
  # any other IR. A run reads its subject once where the comparisons read it once each, which
  # changes nothing in a guard, where no expression has side effects.
  defp literal_run_subject(%IR.RemoteFunctionCall{
         module: %IR.AtomType{value: :erlang},
         function: :"=:=",
         args: [subject, literal]
       }) do
    if literal?(literal), do: subject
  end

  defp literal_run_subject(_ir), do: nil

  # Turns operands that share a literal run subject into the run's one operand. A single
  # comparison stays a comparison, and so do operands that are no comparison of that kind.
  defp merge_literal_run([first, _second | _rest] = operands) do
    case literal_run_subject(first) do
      nil ->
        operands

      subject ->
        literals =
          Enum.map(operands, fn %IR.RemoteFunctionCall{args: [_subject, literal]} -> literal end)

        [{:literal_run, subject, literals}]
    end
  end

  defp merge_literal_run(operands), do: operands

  # The name of the set of the given literals: the one it already has when the same literals were
  # looked up in before, a new one otherwise. Sets are numbered in the order they are first used.
  defp register_literal_set(literals) do
    literal_sets = Process.get(@literal_sets_key, %{})

    index =
      case literal_sets do
        %{^literals => index} ->
          index

        %{} ->
          index = map_size(literal_sets)
          Process.put(@literal_sets_key, Map.put(literal_sets, literals, index))

          index
      end

    "s#{index}"
  end

  defp short_circuit_operator(:andalso), do: " && "
  defp short_circuit_operator(:orelse), do: " || "

  # Whether the given bitstring segment is an integer one in a pattern, whose variable is never
  # read. The BEAM doesn't build the integer of such a segment, so one past its integer size limit
  # still matches, and the segment is encoded like one with `_`. A variable's version is unique in a
  # function clause, nested functions included, so a variable that occurs in the outermost clause
  # once is only bound. A variable read only by code the Erlang compiler drops, like `_ = {x, 1}`,
  # still counts as read here, so an integer past the limit fails the match, unlike on the BEAM.
  defp unused_integer_segment?(
         %IR.Variable{name: name, version: version},
         modifiers,
         %Context{clause: %IR.FunctionClause{} = clause, pattern?: true}
       )
       when version != nil do
    modifiers[:type] == :integer and
      clause
      |> unused_variables()
      |> MapSet.member?({name, version})
  end

  defp unused_integer_segment?(_value, _modifiers, _context), do: false

  # The variables that occur in the given function clause once, as {name, version} tuples.
  defp unused_variables(clause) do
    counted_clauses = Process.get(@unused_variables_key, [])

    case List.keyfind(counted_clauses, clause, 0) do
      {_clause, variables} ->
        variables

      nil ->
        variables =
          for {variable, 1} <- count_variables(clause, %{}), into: MapSet.new(), do: variable

        Process.put(@unused_variables_key, [{clause, variables} | counted_clauses])

        variables
    end
  end
end
