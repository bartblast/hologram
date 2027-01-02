defmodule Hologram.Compiler.Bytecode.LogTargets do
  @moduledoc false

  # Finds the modules a compiled function can give the logger as a handler or as a handler's formatter.
  # The logger keeps them in its settings and calls them by name for each event, so no code names their
  # functions.
  #
  # Nothing tells which of a function's atoms is the handler or the formatter, since the config can be a
  # map, a tuple or a list built in many ways. So each atom of the function counts, and each one of the
  # functions erlc made out of it, like its funs and comprehensions, or that it was made out of with it,
  # since they get values from each other. Most of them name no module or one without the callbacks, and
  # then nothing more gets to the bundle (see Hologram.Compiler.CallGraph.log_handler_vertex/1).
  #
  # A module whose name comes from elsewhere isn't found here. An Elixir one is when it declares its
  # behaviour and the code names it anywhere.

  alias Hologram.Compiler.Bytecode.Atoms
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Context
  alias Hologram.Compiler.FixedOptions

  @handler_setters [
    {:logger, :add_handler, 3},
    {:logger, :add_handlers, 1},
    {:logger_server, :add_handler, 3}
  ]

  @doc """
  Returns what each of the given functions of a module can give the logger, for the functions that have
  any: the atoms that can be a log handler, as `{:log_handler, atom}`, for a function that calls one that
  adds handlers, and the ones that can be a formatter, as `{:log_formatter, atom}`, for one that has the
  atom `formatter`, the key that a formatter is set under. The functions must be all the functions of the
  module. The given calls are the ones each function makes and names. A function that isn't among them,
  or has `:unsupported` there, gets nothing.
  """
  @spec list([BeamFile.function_info()], %{
          {atom, arity} => MapSet.t(Context.call()) | :unsupported
        }) :: %{{atom, arity} => [Context.call()]}
  def list(functions, calls) do
    functions
    |> Enum.group_by(&FixedOptions.source_function(&1.name, &1.arity))
    |> Enum.flat_map(fn {_source, group} -> group_targets(group, calls) end)
    |> Map.new()
  end

  defp adds_handler?(calls), do: Enum.any?(@handler_setters, &MapSet.member?(calls, &1))

  # The targets of the functions whose code is written in one function.
  defp group_targets(group, calls) do
    functions_with_atoms = Enum.map(group, &{{&1.name, &1.arity}, Atoms.list(&1.body)})

    group_atoms =
      functions_with_atoms
      |> Enum.flat_map(fn {_function, atoms} -> atoms end)
      |> Enum.uniq()
      |> Enum.sort()

    for {function, atoms} <- functions_with_atoms,
        %MapSet{} = function_calls <- [calls[function]],
        targets = targets(atoms, group_atoms, function_calls),
        targets != [],
        do: {function, targets}
  end

  defp targets(atoms, group_atoms, calls) do
    handlers =
      if adds_handler?(calls), do: Enum.map(group_atoms, &{:log_handler, &1}), else: []

    formatters =
      if :formatter in atoms,
        do: for(atom <- group_atoms, atom != :formatter, do: {:log_formatter, atom}),
        else: []

    handlers ++ formatters
  end
end
