defmodule Hologram.Compiler.Bytecode.NamedTargets do
  @moduledoc false

  # Finds the functions a compiled function names in its calls of the functions that run the function
  # their args name, like a spawn or a hibernate/3 (see Hologram.Compiler.MFARunners). erlc turns an
  # apply/3 with the module, the function and the args list written out into a call of the function,
  # but leaves a call of any of these a call with its args in registers.
  #
  # The scan goes through the instructions in order, keeping what each register is known to hold: an
  # atom, a literal, or a list or a tuple with what is known of each element. An instruction it
  # doesn't know makes it forget everything, and so does a label, which other code can jump to.
  # Forgetting is always safe: at worst a target isn't found. erlc usually sets the atoms and builds
  # the list and the tuple right before the call, so what comes earlier rarely matters. It leaves out
  # what a register already holds, though, so a target is missed when that value comes from a list
  # taken apart by a match, a case branch or a call that always returns it. It's also missed when the
  # list is built before a branch and reused after it, since the branch starts with a label:
  #
  #     L = [X], case B of true -> foo:a(L); _ -> timer:tc(m, f, [X]) end
  #
  # Local calls aren't scanned. The timer module passes its own apply_after/4 a send/2 that doesn't
  # exist and that it handles itself, so an edge to it would lead nowhere.
  #
  # TODO: in #2299, when Elixir app modules compile from bytecode, take the targets such calls in
  # Elixir code name from the IR, since this scan can miss them.
  # Hologram.Compiler.DynamicCallSites.list_indirect_calls/1 skips a call with everything written out
  # because of the edge its target gives the call graph, so a target missed here is seen by neither.

  import Hologram.Compiler.MFARunners, only: [is_mfa_runner: 3]

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.MFARunners

  # The instructions that write no register.
  @no_writes [
    :allocate,
    :allocate_heap,
    :allocate_heap_zero,
    :allocate_zero,
    :deallocate,
    :debug_line,
    :executable_line,
    :line,
    :recv_marker_bind,
    :recv_marker_clear,
    :recv_marker_use,
    :test_heap
  ]

  # The tests that hold the register they write among their args.
  @utf_reads [:bs_get_utf8, :bs_get_utf16, :bs_get_utf32]

  @doc """
  Returns the functions the given instructions name in their calls of `naming_mfas/0`, for the calls
  whose module, function and number of args are known.
  """
  @spec list([BeamFile.instruction()]) :: [mfa]
  def list(instructions) do
    {targets, _known} = Enum.flat_map_reduce(instructions, %{}, &scan/2)
    targets
  end

  @doc """
  Returns the functions that run the function their args name (see `Hologram.Compiler.MFARunners`).
  """
  @spec naming_mfas() :: [mfa]
  def naming_mfas, do: MFARunners.functions()

  @doc """
  Returns the names of the instructions that write no register, for the scans that keep what each
  register holds.
  """
  @spec no_writes() :: [atom]
  def no_writes, do: @no_writes

  defp scan({opcode, _arity, {:extfunc, module, function, arity}}, known)
       when opcode in [:call_ext, :call_ext_only] and is_mfa_runner(module, function, arity),
       do: {targets({module, function, arity}, known), %{}}

  defp scan({:call_ext_last, _arity, {:extfunc, module, function, arity}, _dealloc}, known)
       when is_mfa_runner(module, function, arity),
       do: {targets({module, function, arity}, known), %{}}

  defp scan({:move, src, dst}, known), do: {[], put(known, dst, value(src, known))}

  defp scan({:put_list, head, tail, dst}, known) do
    new_value =
      case shape(value(tail, known)) do
        {:list, elements} -> {:list, [value(head, known) | elements]}
        _other -> nil
      end

    {[], put(known, dst, new_value)}
  end

  # erlc leaves out the move of a value the register was just matched with. The code after the test
  # runs only when it succeeded.
  defp scan({:test, :is_eq_exact, _fail, [left, right]}, known),
    do: {[], put_matched(known, left, value(right, known))}

  defp scan({:test, :is_nil, _fail, [operand]}, known),
    do: {[], put_matched(known, operand, {:list, []})}

  # Any other test with a destination has more elements.
  defp scan({:test, name, _fail, _args}, known) when name not in @utf_reads, do: {[], known}

  # Some functions take the module, the function and the args list in a tuple. erlc also builds a
  # tuple in the args list between the cells of the list.
  defp scan({:put_tuple2, dst, {:list, elements}}, known),
    do: {[], put(known, dst, {:tuple, Enum.map(elements, &value(&1, known))})}

  # erlc can swap two registers between building the args and the call, when the function got them in
  # the other order.
  defp scan({:swap, left, right}, known) do
    new_known =
      known
      |> put(left, known[right])
      |> put(right, known[left])

    {[], new_known}
  end

  # They read another arg of the call, like the node, out of a tuple, a list or a map, or compute it,
  # and can come after the args list is built.
  defp scan({:get_tuple_element, _src, _index, dst}, known), do: {[], put(known, dst, nil)}

  defp scan({opcode, _src, dst}, known) when opcode in [:get_hd, :get_tl],
    do: {[], put(known, dst, nil)}

  defp scan({:get_list, _src, head, tail}, known), do: {[], Map.drop(known, [head, tail])}

  defp scan({:get_map_elements, _fail, _src, {:list, keys_dsts}}, known) do
    dsts =
      keys_dsts
      |> Enum.drop(1)
      |> Enum.take_every(2)

    {[], Map.drop(known, dsts)}
  end

  defp scan({:bif, _name, _fail, _args, dst}, known), do: {[], put(known, dst, nil)}

  defp scan({:gc_bif, _name, _fail, _live, _args, dst}, known), do: {[], put(known, dst, nil)}

  # They write the y register that marks the block, and can come after the args list is built.
  defp scan({opcode, dst, _fail}, known) when opcode in [:catch, :try],
    do: {[], put(known, dst, nil)}

  # They clear or renumber y registers, and can come between the args list and the call.
  defp scan(instruction, known) when elem(instruction, 0) in [:init_yregs, :trim],
    do: {[], Map.reject(known, &match?({{:y, _n}, _value}, &1))}

  defp scan(instruction, known) when elem(instruction, 0) in @no_writes, do: {[], known}

  defp scan(_instruction, _known), do: {[], %{}}

  defp put(known, register, nil), do: Map.delete(known, register)

  defp put(known, register, value), do: Map.put(known, register, value)

  # A test writes no register, so one matched with an unknown value keeps what's known.
  defp put_matched(known, _operand, nil), do: known

  defp put_matched(known, {:tr, register, _type}, value), do: put(known, register, value)

  defp put_matched(known, register, value), do: put(known, register, value)

  # What a value is, one level deep, since a literal can be big: an atom, or a list or a tuple with
  # the values of its elements. Nil for anything else.
  defp shape({:literal, term}) when is_atom(term), do: {:atom, term}

  defp shape({:literal, term}) when is_list(term) do
    if List.improper?(term), do: nil, else: {:list, Enum.map(term, &{:literal, &1})}
  end

  defp shape({:literal, term}) when is_tuple(term) do
    elements = Tuple.to_list(term)
    {:tuple, Enum.map(elements, &{:literal, &1})}
  end

  defp shape({:literal, _term}), do: nil

  defp shape(value), do: value

  defp targets({runner_module, runner_function, runner_arity}, known) do
    args = for index <- 0..(runner_arity - 1), do: known[{:x, index}]

    {named_calls, _other_args} = MFARunners.split(runner_module, runner_function, args, &shape/1)

    for {module, function, named_args, front_args} <- named_calls,
        {:atom, module_name} <- [shape(module)],
        {:atom, function_name} <- [shape(function)],
        {:list, elements} <- [shape(named_args)] do
      {module_name, function_name, front_args + length(elements)}
    end
  end

  # What an operand is known to hold, nil when it isn't.
  defp value({:atom, _atom} = value, _known), do: value

  defp value(nil, _known), do: {:list, []}

  defp value({:literal, _term} = value, _known), do: value

  defp value({:tr, register, _type}, known), do: value(register, known)

  defp value({kind, _n} = register, known) when kind in [:x, :y], do: known[register]

  defp value(_operand, _known), do: nil
end
