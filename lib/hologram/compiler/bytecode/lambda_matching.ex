defmodule Hologram.Compiler.Bytecode.LambdaMatching do
  @moduledoc false

  # Finds the lambdas of a rewritten module (see Hologram.Compiler.Bytecode.ServerOnlyDefaults) that
  # run the same code as the original's of the same name and arity. Only those can run a fun the
  # server made: when the rewrite changes which branches run, erlc can give a lambda with other code,
  # or with other captured values, the name and the arity of one of the original's.
  #
  # Comparing a lambda's own code isn't enough, since erlc also specialises a private function for the
  # args it's called with, so the private functions and the lambdas it reaches have to match too, all
  # the way down.
  #
  # Exported functions aren't followed, however they're called, and neither are the private ones only
  # they reach. erlc can't specialise an exported function for its callers, so it never runs code made
  # for other values, and its result is the browser's own, as for any other caller there. When erlc
  # writes what an exported function always returns into a caller, the caller's own code shows it.

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.ServerOnlyDefaults

  # The instructions that change nothing about what the code returns: source locations, and the heap
  # space to have free.
  @ignored_opcodes [:debug_line, :executable_line, :line, :test_heap]

  @constant_tags [:atom, :float, :integer, :literal]

  @doc """
  Returns the functions of the rewritten module, lambdas included, whose code is the original's apart
  from the hidden values it holds, and which reach only such private functions and lambdas. `hidden`
  is what `Hologram.Compiler.Bytecode.ServerOnlyDefaults.list_hidden/1` returns for the original.

  What the code does with a hidden value doesn't matter. A function whose code can't be told to be
  the same is left out.
  """
  @spec matching(BeamFile.t(), BeamFile.t(), [{module, %{atom => term}}]) ::
          MapSet.t({atom, arity})
  def matching(%BeamFile{} = original, %BeamFile{} = rewritten, hidden) do
    original_functions = Map.new(original.functions, &{{&1.name, &1.arity}, &1})

    candidates =
      for %{name: name, arity: arity} = function <- rewritten.functions,
          original_function = original_functions[{name, arity}],
          same_code?(normalize(original_function), normalize(function), hidden),
          into: %{},
          do: {{name, arity}, private_references(function.body, rewritten.exports)}

    candidates
    |> drop_unmatched_callers()
    |> Map.keys()
    |> MapSet.new()
  end

  # Drops the functions that refer to one that isn't among the given ones, until none does.
  defp drop_unmatched_callers(functions) do
    kept =
      Map.filter(functions, fn {_function, references} ->
        Enum.all?(references, &is_map_key(functions, &1))
      end)

    if map_size(kept) == map_size(functions), do: kept, else: drop_unmatched_callers(kept)
  end

  defp local_reference({opcode, _arity, {_module, name, arity}})
       when opcode in [:call, :call_only],
       do: {name, arity}

  defp local_reference({:call_last, _arity, {_module, name, arity}, _dealloc}), do: {name, arity}

  defp local_reference({:make_fun3, {_module, name, arity}, _index, _old_uniq, _dst, _env}),
    do: {name, arity}

  defp local_reference(_instruction), do: nil

  # The function's instructions without what can differ between two compiles of the same code: the
  # labels are numbered by first appearance, and what doesn't change what the code does is dropped.
  defp normalize(function) do
    {instructions, _labels} =
      function.body
      |> Enum.reject(&(is_tuple(&1) and elem(&1, 0) in @ignored_opcodes))
      |> Enum.map_reduce(%{function.entry => 1, function.fail => 2}, &normalize_instruction/2)

    instructions
  end

  # The tag only says which kind of fun is called, for a faster call.
  defp normalize_instruction({:call_fun2, _tag, arity, fun}, labels) do
    {new_fun, new_labels} = normalize_operand(fun, labels)
    {{:call_fun2, arity, new_fun}, new_labels}
  end

  defp normalize_instruction({:label, label}, labels) do
    {number, new_labels} = number_label(label, labels)
    {{:label, number}, new_labels}
  end

  # The index and the old uniq belong to the fun's identity, not to its code.
  defp normalize_instruction({:make_fun3, mfa, _index, _old_uniq, dst, env}, labels) do
    {new_operands, new_labels} = normalize_operand([dst, env], labels)
    {{:make_fun3, mfa, new_operands}, new_labels}
  end

  defp normalize_instruction(instruction, labels), do: normalize_operand(instruction, labels)

  # Every constant gets the same shape, since hiding one can change its tag. The empty list is a bare
  # nil, and the atom nil is {:atom, nil}.
  defp normalize_operand(nil, labels), do: {{:value, []}, labels}

  defp normalize_operand({tag, term}, labels) when tag in @constant_tags,
    do: {{:value, term}, labels}

  # {:f, 0} is no label.
  defp normalize_operand({:f, label}, labels) when label != 0 do
    {number, new_labels} = number_label(label, labels)
    {{:f, number}, new_labels}
  end

  defp normalize_operand({:tr, register, _type}, labels), do: {register, labels}

  defp normalize_operand(operands, labels) when is_list(operands),
    do: Enum.map_reduce(operands, labels, &normalize_operand/2)

  defp normalize_operand(operand, labels) when is_tuple(operand) do
    {operands, new_labels} =
      operand
      |> Tuple.to_list()
      |> normalize_operand(labels)

    {List.to_tuple(operands), new_labels}
  end

  defp normalize_operand(operand, labels), do: {operand, labels}

  defp number_label(label, labels) do
    case labels do
      %{^label => number} ->
        {number, labels}

      _labels ->
        number = map_size(labels) + 1
        {number, Map.put(labels, label, number)}
    end
  end

  # The private functions, lambdas included, that the given instructions call or make funs of.
  defp private_references(instructions, exports) do
    for instruction <- instructions,
        function = local_reference(instruction),
        not MapSet.member?(exports, function),
        uniq: true,
        do: function
  end

  defp same_code?(originals, rewrittens, hidden)
       when is_list(originals) and is_list(rewrittens) do
    length(originals) == length(rewrittens) and
      originals
      |> Enum.zip(rewrittens)
      |> Enum.all?(fn {original, rewritten} -> same_code?(original, rewritten, hidden) end)
  end

  defp same_code?({:value, original}, {:value, rewritten}, hidden),
    do: ServerOnlyDefaults.hidden_match?(original, rewritten, hidden)

  defp same_code?(original, rewritten, hidden) when is_tuple(original) and is_tuple(rewritten),
    do: same_code?(Tuple.to_list(original), Tuple.to_list(rewritten), hidden)

  defp same_code?(original, rewritten, _hidden), do: original === rewritten
end
