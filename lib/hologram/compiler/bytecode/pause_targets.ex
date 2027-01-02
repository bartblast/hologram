defmodule Hologram.Compiler.Bytecode.PauseTargets do
  @moduledoc false

  # Lists what each function of a module calls, which decides whether the function can pause (see
  # Hologram.Compiler.PausableFunctions).
  #
  # Bytecode.list_calls/2 doesn't fit here: it also lists what a function only names, like the
  # lambdas it makes funs of, the formatters of its errors and the functions its calls of timer:tc/3,
  # spawn/3 and the like name. The function itself calls none of them. The ones named in such calls are
  # called by the function that runs them (see Hologram.Compiler.MFARunners), so that one decides
  # whether the call can pause.

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.UnicodeTables

  # The instructions that call a function known only at run time, and those that make up a receive:
  # one with a clause has loop_rec, and one without has wait, wait_timeout (with an after) or, with
  # `after 0`, only timeout.
  @pausing_opcodes [
    :apply,
    :apply_last,
    :call_fun,
    :call_fun2,
    :loop_rec,
    :timeout,
    :wait,
    :wait_timeout
  ]

  # The functions that call a function known only at run time, or stop the process for a while.
  @pausing_mfas [
    {:erlang, :apply, 2},
    {:erlang, :apply, 3},
    {:erlang, :hibernate, 0},
    {:erlang, :hibernate, 3},
    {:erlang, :yield, 0}
  ]

  @type targets :: MapSet.t(mfa) | :pauses

  @doc """
  Returns the functions each function of the given module calls, itself included when it calls
  itself, or `:pauses` for one that can pause whatever they do: it calls a fun, applies a function,
  has a receive, hibernates or yields.

  A protocol's function that dispatches to an implementation gives `:pauses` too, even when it
  applies nothing: the Erlang compiler hard-codes the callee in a consolidated protocol with a
  single implementation. The rebuild after an edit relies on it (see
  `Mix.Tasks.Compile.Hologram`): the walk from an edited implementation stops at the protocol's
  functions, so whether they can pause must not depend on the implementation.

  The module's functions the BEAM implements in C have no entry, but a call of one is listed like any
  other, and so is `++` or `--`. The other operators and the guards aren't, since each has an
  instruction of its own and the BEAM implements them all in C. The table lookups of `:unicode_util`
  call nothing, since each one is compiled to a call on a JS class (see
  `Hologram.Compiler.Bytecode.UnicodeTables`).
  """
  @spec list(BeamFile.t()) :: %{{atom, arity} => targets}
  def list(%BeamFile{module: module} = beam_file) do
    lookups = UnicodeTables.lookups(beam_file)
    protocol? = MapSet.member?(beam_file.exports, {:__protocol__, 1})

    for %{name: name, arity: arity, body: body} <- beam_file.functions,
        not :erlang.is_builtin(module, name, arity),
        into: %{} do
      function = {name, arity}

      targets =
        if MapSet.member?(lookups, function), do: MapSet.new(), else: function_targets(body)

      if protocol? and dispatches?(targets, module),
        do: {function, :pauses},
        else: {function, targets}
    end
  end

  @doc """
  Returns whether a function with the given instructions can pause whatever the functions it calls
  do: it calls a fun, applies a function, has a receive, hibernates or yields.
  """
  @spec pauses?([BeamFile.instruction()]) :: boolean
  def pauses?(instructions), do: Enum.any?(instructions, &(target(&1) == :pauses))

  # Of a protocol's functions, only the ones that dispatch call impl_for!/1.
  defp dispatches?(:pauses, _protocol), do: true

  defp dispatches?(targets, protocol), do: MapSet.member?(targets, {protocol, :impl_for!, 1})

  defp function_targets(instructions) do
    if pauses?(instructions) do
      :pauses
    else
      for instruction <- instructions,
          mfa = target(instruction),
          into: MapSet.new(),
          do: mfa
    end
  end

  # nil for an instruction that calls nothing.
  defp target(instruction)
       when is_tuple(instruction) and elem(instruction, 0) in @pausing_opcodes,
       do: :pauses

  # An instruction with no args is a bare atom.
  defp target(instruction) when instruction in @pausing_opcodes, do: :pauses

  defp target({opcode, _arity, mfa}) when opcode in [:call, :call_only], do: mfa

  defp target({:call_last, _arity, mfa, _dealloc}), do: mfa

  defp target({opcode, _arity, {:extfunc, module, name, arity}})
       when opcode in [:call_ext, :call_ext_only],
       do: external_target({module, name, arity})

  defp target({:call_ext_last, _arity, {:extfunc, module, name, arity}, _dealloc}),
    do: external_target({module, name, arity})

  defp target(_instruction), do: nil

  defp external_target(mfa) when mfa in @pausing_mfas, do: :pauses

  defp external_target(mfa), do: mfa
end
