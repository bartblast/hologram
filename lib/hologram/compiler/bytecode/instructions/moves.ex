defmodule Hologram.Compiler.Bytecode.Instructions.Moves do
  @moduledoc false

  # Moves, type tests, jumps and select_val (#2278).

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Context
  alias Hologram.Compiler.Bytecode.ExactComparisons
  alias Hologram.Compiler.Bytecode.SmallIntegers
  alias Hologram.Compiler.Bytecode.UnsupportedError
  alias Hologram.Compiler.Encoder

  # The JS predicate of each one-operand type test, with $ standing for the operand.
  # Improper lists are lists too, so a nonempty list is any list but [].
  @type_tests %{
    is_atom: "Type.isAtom($)",
    is_binary: "Type.isBinary($)",
    is_bitstr: "Type.isBitstring($)",
    is_boolean: "Type.isBoolean($)",
    is_float: "Type.isFloat($)",
    is_function: "Type.isAnonymousFunction($)",
    is_integer: "Type.isInteger($)",
    is_list: "Type.isList($)",
    is_map: "Type.isMap($)",
    is_nil: "Type.isEmptyList($)",
    is_nonempty_list: "Type.isNonemptyList($)",
    is_number: "Type.isNumber($)",
    is_pid: "Type.isPid($)",
    is_port: "Type.isPort($)",
    is_reference: "Type.isReference($)",
    is_tuple: "Type.isTuple($)"
  }

  # The JS condition of each equality comparison, with $1 and $2 standing for the operands.
  @comparisons %{
    is_eq: "Interpreter.isEqual($1, $2)",
    is_eq_exact: "Interpreter.isStrictlyEqual($1, $2)",
    is_ne: "!Interpreter.isEqual($1, $2)",
    is_ne_exact: "!Interpreter.isStrictlyEqual($1, $2)"
  }

  # The erlang function of each ordering comparison.
  @ordering_functions %{is_ge: :>=, is_lt: :<}

  @tests Map.keys(@type_tests) ++
           Map.keys(@comparisons) ++
           Map.keys(@ordering_functions) ++
           [:is_function2, :is_tagged_tuple, :is_tuple_of_size, :test_arity]

  @doc """
  Returns the instruction keys this family encodes.
  """
  @spec instructions() :: [atom | {atom, atom}]
  def instructions do
    [:move, :swap, :jump, :select_val, :select_tuple_arity | Enum.map(@tests, &{:test, &1})]
  end

  @doc """
  Returns the JS of the given instruction.
  """
  @spec encode(BeamFile.instruction(), Context.t()) :: {iodata, Context.t()}
  def encode(instruction, context)

  def encode({:move, src, dst}, context) do
    {[src, dst], new_context} = operands(context, [src, dst])
    {"#{dst} = #{src};", new_context}
  end

  def encode({:swap, a, b}, context) do
    {[a, b], new_context} = operands(context, [a, b])
    {"{const t = #{a}; #{a} = #{b}; #{b} = t;}", new_context}
  end

  def encode({:jump, {:f, label}}, context), do: Context.jump(context, label)

  def encode({:test, name, {:f, label}, args}, context) do
    {condition, condition_context} = condition(name, args, context)
    {jump, new_context} = Context.jump(condition_context, label)
    {"if (!(#{condition})) #{jump}", new_context}
  end

  # Every case ends in a jump, so nothing falls through.
  def encode({:select_val, selector, {:f, fail}, {:list, list}} = instruction, context) do
    {selector, selector_context} = Context.operand(context, selector)
    pairs = Enum.chunk_every(list, 2)

    case value_tags(pairs) do
      [:atom] ->
        switch(
          selector_context,
          "Type.atomText(#{selector})",
          pairs,
          fail,
          &encode_atom_case(selector_context, &1, pairs)
        )

      # Relies on the form Type.integer gives each integer: a number inside the safe range, a BigInt
      # beyond it. Floats and all other terms are objects, so they never equal a case value.
      [:integer] ->
        switch(selector_context, selector, pairs, fail, &SmallIntegers.literal/1)

      [:float] ->
        float_chain(selector_context, selector, pairs, fail)

      _other ->
        raise UnsupportedError,
          message:
            "the bytecode compiler can't compile #{inspect(instruction)}, " <>
              "in #{Exception.format_mfa(context.module, context.function, context.arity)}"
    end
  end

  # The validator guarantees a tuple here.
  def encode({:select_tuple_arity, tuple, {:f, fail}, {:list, list}}, context) do
    {tuple, tuple_context} = Context.operand(context, tuple)
    pairs = for [size, label] <- Enum.chunk_every(list, 2), do: [{:size, size}, label]
    switch(tuple_context, "Type.tupleSize(#{tuple})", pairs, fail, &Integer.to_string/1)
  end

  defp condition(name, args, context) when name in [:is_eq_exact, :is_ne_exact] do
    case ExactComparisons.condition(context, args, name == :is_ne_exact) do
      {:ok, js, new_context} -> {js, new_context}
      :error -> general_condition(name, args, context)
    end
  end

  defp condition(name, args, context) when is_map_key(@ordering_functions, name),
    do: SmallIntegers.ordering(context, @ordering_functions[name], args)

  defp condition(name, args, context) when is_map_key(@comparisons, name),
    do: general_condition(name, args, context)

  defp condition(name, [arg], context) when is_map_key(@type_tests, name) do
    {js, new_context} = Context.operand(context, arg)
    {String.replace(@type_tests[name], "$", js), new_context}
  end

  defp condition(:is_function2, [fun, {:integer, arity}], context) do
    {fun, new_context} = Context.operand(context, fun)
    {"Type.isAnonymousFunction(#{fun}) && #{fun}.arity === #{arity}", new_context}
  end

  # A non-integer arity fails the test, as it does in a guard.
  defp condition(:is_function2, [fun, arity], context) do
    {[fun, arity], new_context} = operands(context, [fun, arity])

    {"Type.isAnonymousFunction(#{fun}) && Type.isInteger(#{arity}) && " <>
       "#{fun}.arity === Type.integerToNumber(#{arity})", new_context}
  end

  # An is_tuple and a test_arity in one (see Hologram.Compiler.Bytecode).
  defp condition(:is_tuple_of_size, [term, size], context) do
    {term, new_context} = Context.operand(context, term)
    {"Type.isTupleOfSize(#{term}, #{size})", new_context}
  end

  # The validator guarantees a tuple here.
  defp condition(:test_arity, [tuple, size], context) do
    {tuple, new_context} = Context.operand(context, tuple)
    {"Type.tupleSize(#{tuple}) === #{size}", new_context}
  end

  defp condition(:is_tagged_tuple, [term, size, {:atom, tag}], context) do
    {term, term_context} = Context.operand(context, term)

    {"Type.isRecordTuple(#{term}, #{encode_name(tag)}, #{size})",
     Context.put_alias(term_context, tag)}
  end

  # The JS after case for an atom, with a label more for each other atom it matches (see
  # ExactComparisons.matched_atoms/2), unless the code has a case of its own for that one.
  defp encode_atom_case(context, atom, pairs) do
    context
    |> ExactComparisons.matched_atoms(atom)
    |> Enum.reject(fn matched ->
      matched != atom and Enum.any?(pairs, &match?([{:atom, ^matched}, _label], &1))
    end)
    |> Enum.map_join(": case ", &encode_name/1)
  end

  defp encode_name(atom) do
    atom
    |> Atom.to_string()
    |> Encoder.encode_as_string()
  end

  # A switch would treat 0.0 and -0.0 as one value, so floats are matched with Object.is. The
  # literals are written as Constant.encode/1 writes floats, which keeps -0.0.
  defp float_chain(context, selector, pairs, fail) do
    {branches, branches_context} =
      Enum.map_reduce(pairs, context, fn [{:float, value}, {:f, label}], acc ->
        {jump, new_acc} = Context.jump(acc, label)
        literal = :erlang.float_to_binary(value, [:short])

        condition =
          "Type.isFloat(#{selector}) && Object.is(Type.floatToNumber(#{selector}), #{literal})"

        {"if (#{condition}) #{jump}\n", new_acc}
      end)

    {fail_jump, new_context} = Context.jump(branches_context, fail)
    {[branches, fail_jump], new_context}
  end

  defp general_condition(name, args, context) do
    {[left, right], new_context} = operands(context, args)

    js =
      @comparisons[name]
      |> String.replace("$1", left)
      |> String.replace("$2", right)

    {js, new_context}
  end

  defp switch(context, discriminant, pairs, fail, encode_value) do
    {cases, cases_context} =
      Enum.map_reduce(pairs, context, fn [{tag, value}, {:f, label}], acc ->
        {jump, jump_acc} = Context.jump_statements(acc, label)
        new_acc = if tag == :atom, do: Context.put_alias(jump_acc, value), else: jump_acc
        {"case #{encode_value.(value)}: #{jump}\n", new_acc}
      end)

    {fail_jump, new_context} = Context.jump_statements(cases_context, fail)
    {["switch (", discriminant, ") {\n", cases, "default: ", fail_jump, "\n}"], new_context}
  end

  # The distinct tags of select_val's values, nil for a value that isn't a tagged literal. The BEAM
  # file holds an integer past 128 bits as a literal, which counts as an integer.
  defp value_tags(pairs) do
    pairs
    |> Enum.map(fn
      [{:literal, value}, _label] when is_integer(value) -> :integer
      [{tag, _value}, _label] -> tag
      _pair -> nil
    end)
    |> Enum.uniq()
  end

  defp operands(context, operands),
    do: Enum.map_reduce(operands, context, &Context.operand(&2, &1))
end
