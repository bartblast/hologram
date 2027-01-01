defmodule Hologram.Compiler.Bytecode.ErrorHandlers do
  @moduledoc false

  # Finds the modules a compiled function sets as the error handler of its process, in calls like
  # process_flag(error_handler, my_handler). Process.flag/2 compiles to the same call. No code calls
  # the handler's undefined_function/3 and undefined_lambda/3, which the runtime runs in place of a
  # function or a fun without code.
  #
  # The flag and the module come in registers, so the scan goes through the instructions in order,
  # keeping what each register is known to hold (see Hologram.Compiler.Bytecode.RegisterValues). A
  # module that comes from a variable isn't found, like in the call that sets back the handler that
  # an earlier process_flag/2 returned. Neither is one that an if or a case in the call picks, since
  # the scan forgets the registers where its branches meet, nor one given to Process.flag/2 through
  # apply/3.

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Context
  alias Hologram.Compiler.Bytecode.RegisterValues

  @call_opcodes [:call_ext, :call_ext_last, :call_ext_only]

  @setter {:erlang, :process_flag, 2}

  @doc """
  Returns the modules that the given instructions set as the error handler of the process, as
  `{:error_handler, module}`. The default one, `:error_handler`, is left out, since the client
  runtime answers for it itself.
  """
  @spec list([BeamFile.instruction()]) :: [Context.call()]
  def list(instructions) do
    {handlers, _known} =
      Enum.flat_map_reduce(instructions, %{}, fn instruction, known ->
        {handlers(instruction, known), RegisterValues.update(known, instruction)}
      end)

    handlers
  end

  @doc """
  Returns the function whose calls set the error handler.
  """
  @spec setter() :: mfa
  def setter, do: @setter

  defp handlers(instruction, known) when elem(instruction, 0) in @call_opcodes do
    {setter_module, setter_function, setter_arity} = @setter

    with {:extfunc, ^setter_module, ^setter_function, ^setter_arity} <- elem(instruction, 2),
         {:atom, :error_handler} <- RegisterValues.value({:x, 0}, known),
         {:atom, handler} when handler != :error_handler <- RegisterValues.value({:x, 1}, known) do
      [{:error_handler, handler}]
    else
      _other -> []
    end
  end

  defp handlers(_instruction, _known), do: []
end
