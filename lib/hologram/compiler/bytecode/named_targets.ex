defmodule Hologram.Compiler.Bytecode.NamedTargets do
  @moduledoc false

  # Finds the functions a compiled function names in its calls of the spawn functions (see
  # Hologram.Compiler.SpawnFunctions), of erlang:hibernate/3, and of the wrappers proc_lib:hibernate/3
  # and Process.hibernate/3, which take the same args and pass them on, so only their caller's code
  # shows the function. erlc turns an apply/3 with the module, the function and the args list written
  # out into a call of the function, but leaves such a spawn or hibernate/3 a call with its args in
  # registers.
  #
  # The scan goes through the instructions in order, keeping what each register is known to hold (see
  # Hologram.Compiler.Bytecode.RegisterValues). erlc usually sets the atoms and builds the list right
  # before the call, so what comes earlier rarely matters. It leaves out what a register already
  # holds, though, so a target is missed when that value comes from a list taken apart by a match, a
  # case branch or a call that always returns it.
  #
  # Local calls aren't scanned. The timer module passes its own apply_after/4 a send/2 that doesn't
  # exist and that it handles itself, so an edge to it would lead nowhere.
  #
  # TODO: in #2299, when Elixir app modules compile from bytecode, take the targets a spelled-out
  # spawn or hibernate/3 in Elixir code names from the IR, since this scan can miss them.
  # Hologram.Compiler.DynamicCallSites.list_indirect_calls/1 skips a written-out spawn because of the
  # edge its target gives the call graph, so a target missed here is seen by neither.

  import Hologram.Compiler.SpawnFunctions, only: [is_spawn: 3]

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.RegisterValues
  alias Hologram.Compiler.SpawnFunctions

  @call_opcodes [:call_ext, :call_ext_last, :call_ext_only]

  # The functions besides the spawn functions that run the function their args name: the module,
  # the function and its args list.
  @other_naming_mfas [
    {:erlang, :hibernate, 3},
    {:proc_lib, :hibernate, 3},
    {Process, :hibernate, 3}
  ]

  @other_naming_extfuncs Enum.map(@other_naming_mfas, &Tuple.insert_at(&1, 0, :extfunc))

  @naming_mfas Enum.sort(@other_naming_mfas ++ SpawnFunctions.functions())

  @doc """
  Returns the functions the given instructions name in their calls of `naming_mfas/0`, for the calls
  whose module, function and number of args are known. The calls of some spawn functions count only
  with pausable execution on (see `Hologram.Compiler.SpawnFunctions.followed?/2`).
  """
  @spec list([BeamFile.instruction()], boolean) :: [mfa]
  def list(instructions, pausable_execution?) do
    {targets, _known} =
      Enum.flat_map_reduce(instructions, %{}, &scan(&1, &2, pausable_execution?))

    targets
  end

  @doc """
  Returns the functions that run the function their args name: the spawn functions (see
  `Hologram.Compiler.SpawnFunctions`), `:erlang.hibernate/3` and its wrappers in `:proc_lib` and
  `Process`.
  """
  @spec naming_mfas() :: [mfa]
  def naming_mfas, do: @naming_mfas

  defp scan(
         {opcode, _arity, {:extfunc, module, function, arity}},
         known,
         pausable_execution?
       )
       when opcode in [:call_ext, :call_ext_only] and is_spawn(module, function, arity),
       do: {spawn_target({module, function, arity}, known, pausable_execution?), %{}}

  defp scan(
         {:call_ext_last, _arity, {:extfunc, module, function, arity}, _dealloc},
         known,
         pausable_execution?
       )
       when is_spawn(module, function, arity),
       do: {spawn_target({module, function, arity}, known, pausable_execution?), %{}}

  defp scan(instruction, known, _pausable_execution?)
       when elem(instruction, 0) in @call_opcodes and
              elem(instruction, 2) in @other_naming_extfuncs,
       do: {target({:erlang, :spawn, 3}, known), %{}}

  defp scan(instruction, known, _pausable_execution?),
    do: {[], RegisterValues.update(known, instruction)}

  defp spawn_target(mfa, known, pausable_execution?) do
    if SpawnFunctions.followed?(mfa, pausable_execution?), do: target(mfa, known), else: []
  end

  # hibernate/3 and its wrappers take the args of erlang:spawn/3, so they split like it.
  defp target({spawn_module, spawn_function, spawn_arity}, known) do
    args = for index <- 0..(spawn_arity - 1), do: known[{:x, index}]

    case SpawnFunctions.split(spawn_module, spawn_function, args, &match?({:atom, _atom}, &1)) do
      {{:atom, module}, {:atom, function}, {:list, args}, extra_args_count, _other_args} ->
        [{module, function, extra_args_count + length(args)}]

      _unknown ->
        []
    end
  end
end
