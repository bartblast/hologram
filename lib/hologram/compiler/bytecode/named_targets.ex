defmodule Hologram.Compiler.Bytecode.NamedTargets do
  @moduledoc false

  # Finds the functions a compiled function names in its calls of the functions that run the function
  # their args name, like a spawn or a hibernate/3 (see Hologram.Compiler.MFARunners). erlc turns an
  # apply/3 with the module, the function and the args list written out into a call of the function,
  # but leaves a call of any of these a call with its args in registers.
  #
  # The scan goes through the instructions in order, keeping what each register is known to hold (see
  # Hologram.Compiler.Bytecode.RegisterValues). erlc usually sets the atoms and builds the list and
  # the tuple right before the call, so what comes earlier rarely matters. It leaves out what a
  # register already holds, though, so a target is missed when that value comes from a list taken
  # apart by a match, a case branch or a call that always returns it. It's also missed when the list
  # is built before a branch and reused after it, since the branch starts with a label:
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
  alias Hologram.Compiler.Bytecode.RegisterValues
  alias Hologram.Compiler.MFARunners

  @doc """
  Returns the functions the given instructions name in their calls of `naming_mfas/0`, for the calls
  whose module, function and number of args are known.
  """
  @spec list([BeamFile.instruction()]) :: [mfa]
  def list(instructions) do
    {targets, _known} =
      Enum.flat_map_reduce(instructions, %{}, fn instruction, known ->
        {targets(instruction, known), RegisterValues.update(known, instruction)}
      end)

    targets
  end

  @doc """
  Returns the functions that run the function their args name (see `Hologram.Compiler.MFARunners`).
  """
  @spec naming_mfas() :: [mfa]
  def naming_mfas, do: MFARunners.functions()

  defp named_targets({runner_module, runner_function, runner_arity}, known) do
    args = for index <- 0..(runner_arity - 1), do: {:x, index}

    {named_calls, _other_args} =
      MFARunners.split(
        runner_module,
        runner_function,
        args,
        &RegisterValues.value(&1, known)
      )

    for {module, function, named_args, front_args} <- named_calls,
        {:atom, module_name} <- [RegisterValues.value(module, known)],
        {:atom, function_name} <- [RegisterValues.value(function, known)],
        {:list, elements} <- [RegisterValues.value(named_args, known)] do
      {module_name, function_name, front_args + length(elements)}
    end
  end

  defp targets({opcode, _arity, {:extfunc, module, function, arity}}, known)
       when opcode in [:call_ext, :call_ext_only] and is_mfa_runner(module, function, arity),
       do: named_targets({module, function, arity}, known)

  defp targets({:call_ext_last, _arity, {:extfunc, module, function, arity}, _dealloc}, known)
       when is_mfa_runner(module, function, arity),
       do: named_targets({module, function, arity}, known)

  defp targets(_instruction, _known), do: []
end
