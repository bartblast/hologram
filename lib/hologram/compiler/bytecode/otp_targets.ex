defmodule Hologram.Compiler.Bytecode.OtpTargets do
  @moduledoc false

  # Finds what a compiled function gives OTP to run: the module in a call that starts a server, like
  # gen_server:start_link(my_server, Args, []) (see Hologram.Compiler.OtpBehaviours.start_functions/0).
  # No code calls the callbacks of the module.
  #
  # The module of a call comes in a register, so the scan goes through the instructions in order,
  # keeping what each register is known to hold (see Hologram.Compiler.Bytecode.RegisterValues). A
  # module that comes from a variable isn't found.

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Context
  alias Hologram.Compiler.Bytecode.RegisterValues
  alias Hologram.Compiler.OtpBehaviours

  @call_opcodes [:call_ext, :call_ext_last, :call_ext_only]

  @start_functions OtpBehaviours.start_functions()

  @doc """
  Returns the modules that the given instructions start servers with, as `{:otp, module}`.
  """
  @spec list([BeamFile.instruction()]) :: [Context.call()]
  def list(instructions) do
    {targets, _known} =
      Enum.flat_map_reduce(instructions, %{}, fn instruction, known ->
        {targets(instruction, known), RegisterValues.update(known, instruction)}
      end)

    targets
  end

  # The handler of a gen_event is a module or a tuple of a module and an id.
  defp module(operand, :handler, known) do
    case RegisterValues.value(operand, known) do
      {:tuple, [module, _id]} -> module(module, :module, known)
      _other -> module(operand, :module, known)
    end
  end

  defp module(operand, :module, known) do
    case RegisterValues.value(operand, known) do
      {:atom, module} -> [{:otp, module}]
      _other -> []
    end
  end

  defp module(operand, :new_handler, known) do
    case RegisterValues.value(operand, known) do
      {:tuple, [handler, _args]} -> module(handler, :handler, known)
      _other -> []
    end
  end

  defp started_module(mfa, args, known) do
    case @start_functions do
      %{^mfa => {index, kind}} ->
        args
        |> Enum.at(index)
        |> module(kind, known)

      _other_functions ->
        []
    end
  end

  defp targets(instruction, known)
       when elem(instruction, 0) in @call_opcodes do
    case elem(instruction, 2) do
      {:extfunc, module, function, arity} ->
        args = Enum.map(0..(arity - 1)//1, &{:x, &1})
        started_module({module, function, arity}, args, known)

      _other_function ->
        []
    end
  end

  defp targets(_instruction, _known), do: []
end
