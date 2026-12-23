defmodule Hologram.Compiler.Bytecode.NamedTargets do
  @moduledoc false

  # Finds the functions a compiled function names in its calls of the functions that run the function
  # their args name, like a spawn or a hibernate/3 (see Hologram.Compiler.MFARunners). erlc turns an
  # apply/3 with the module, the function and the args list written out into a call of the function,
  # but leaves a call of any of these a call with its args in registers.
  #
  # The scan goes through the instructions in order, keeping what each register is known to hold: an
  # atom or a list of a known length. An instruction it doesn't know makes it forget everything, and
  # so does a label, which other code can jump to. Forgetting is always safe: at worst a target
  # isn't found. erlc usually sets the atoms and builds the list right before the call, so what
  # comes earlier rarely matters. It leaves out what a register already holds, though, so a target
  # is missed when that value comes from a list taken apart by a match, a case branch or a call
  # that always returns it.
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
       do: {target({module, function, arity}, known), %{}}

  defp scan({:call_ext_last, _arity, {:extfunc, module, function, arity}, _dealloc}, known)
       when is_mfa_runner(module, function, arity),
       do: {target({module, function, arity}, known), %{}}

  defp scan({:move, src, dst}, known), do: {[], put(known, dst, value(src, known))}

  defp scan({:put_list, _head, tail, dst}, known) do
    new_value =
      case value(tail, known) do
        {:list, length} -> {:list, length + 1}
        _other -> nil
      end

    {[], put(known, dst, new_value)}
  end

  # erlc leaves out the move of a value the register was just matched with. The code after the test
  # runs only when it succeeded.
  defp scan({:test, :is_eq_exact, _fail, [left, right]}, known),
    do: {[], put_matched(known, left, value(right, known))}

  defp scan({:test, :is_nil, _fail, [operand]}, known),
    do: {[], put_matched(known, operand, {:list, 0})}

  # erlc builds a tuple in the args list between the cells of the list.
  defp scan({:put_tuple2, dst, _elements}, known), do: {[], put(known, dst, nil)}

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

  defp target({runner_module, runner_function, runner_arity}, known) do
    args = for index <- 0..(runner_arity - 1), do: known[{:x, index}]

    case MFARunners.split(runner_module, runner_function, args, &match?({:atom, _atom}, &1)) do
      {{:atom, module}, {:atom, function}, {:list, length}, front_args, _other_args} ->
        [{module, function, front_args + length}]

      _unknown ->
        []
    end
  end

  # What an operand is known to hold, nil when it isn't.
  defp value({:atom, _atom} = value, _known), do: value

  defp value(nil, _known), do: {:list, 0}

  defp value({:literal, term}, _known) when is_list(term) do
    if List.improper?(term), do: nil, else: {:list, length(term)}
  end

  defp value({:tr, register, _type}, known), do: value(register, known)

  defp value({kind, _n} = register, known) when kind in [:x, :y], do: known[register]

  defp value(_operand, _known), do: nil
end
