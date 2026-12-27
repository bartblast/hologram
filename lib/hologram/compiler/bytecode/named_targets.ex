defmodule Hologram.Compiler.Bytecode.NamedTargets do
  @moduledoc false

  # Finds the functions a compiled function names in its calls of the functions that run the function
  # their args name, like a spawn or a hibernate/3 (see Hologram.Compiler.MFARunners). erlc turns an
  # apply/3 with the module, the function and the args list written out into a call of the function,
  # but leaves a call of any of these a call with its args in registers. A function named that way can
  # run the function its own args name, like in Task.start(:timer, :tc, [MyModule, :run, [x]]), and so
  # can an apply/3, which stays data here, so what a call names is followed to any depth.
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
  # So is one with a value that is built before another call and used after it, since a call makes the
  # scan forget what the registers hold:
  #
  #     L = [X], foo:a(), timer:tc(m, f, L)
  #
  # Local calls aren't scanned. The timer module passes its own apply_after/4 a send/2 that doesn't
  # exist and that it handles itself, so an edge to it would lead nowhere.
  #
  # An Elixir module built with its IR gets the targets its IR shows too (see
  # Hologram.Compiler.DynamicCallSites.list_named_targets/1), so a target missed here is lost only
  # when the IR doesn't have it written out either. An Erlang module has this scan alone.

  import Hologram.Compiler.MFARunners, only: [is_mfa_runner: 3]

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.RegisterValues
  alias Hologram.Compiler.MFARunners

  @doc """
  Returns the functions the given instructions name in their calls of `naming_mfas/0`, for the calls
  whose module, function and number of args are known, and the functions those run in turn when they
  run the function their args name.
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

    {functions, _values} =
      MFARunners.named_functions(
        runner_module,
        runner_function,
        args,
        &RegisterValues.value(&1, known),
        :unknown
      )

    functions
  end

  defp targets({opcode, _arity, {:extfunc, module, function, arity}}, known)
       when opcode in [:call_ext, :call_ext_only] and is_mfa_runner(module, function, arity),
       do: named_targets({module, function, arity}, known)

  defp targets({:call_ext_last, _arity, {:extfunc, module, function, arity}, _dealloc}, known)
       when is_mfa_runner(module, function, arity),
       do: named_targets({module, function, arity}, known)

  defp targets(_instruction, _known), do: []
end
