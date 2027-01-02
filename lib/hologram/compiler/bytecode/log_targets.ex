defmodule Hologram.Compiler.Bytecode.LogTargets do
  @moduledoc false

  # Finds the modules a compiled function can give the logger as a handler or as a handler's formatter,
  # and the functions it can give Elixir's Logger as a translator. The logger keeps them in its settings
  # and calls them by name for each event, so no code calls them.
  #
  # Nothing tells which of a function's atoms is the handler or the formatter, since the config can be a
  # map, a tuple or a list built in many ways. So each atom of the function counts, and each one of the
  # functions erlc made out of it, like its funs and comprehensions, or that it was made out of with it,
  # since they get values from each other. Most of them name no module or one without the callbacks, and
  # then nothing more gets to the bundle (see Hologram.Compiler.CallGraph.log_handler_vertex/1).
  #
  # A translator is a tuple with its module and function, like {MyApp.Translator, :translate}, so each
  # literal tuple of two atoms counts for it, found in the same functions. Code sets one by calling
  # Logger.add_translator/1, or under the key :translators in the config of Logger's filter.
  #
  # A module whose name comes from elsewhere isn't found here. An Elixir one is when it declares its
  # behaviour and the code names it anywhere. A translator has no behaviour, so it's found only here.

  alias Hologram.Compiler.Bytecode.Atoms
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Context
  alias Hologram.Compiler.FixedOptions

  @handler_setters [
    {:logger, :add_handler, 3},
    {:logger, :add_handlers, 1},
    {:logger_server, :add_handler, 3}
  ]

  @translator_adder {Logger, :add_translator, 1}

  @doc """
  Returns what each of the given functions of a module can give the logger, for the functions that have
  any: the atoms that can be a log handler, as `{:log_handler, atom}`, for a function that calls one that
  adds handlers, and the ones that can be a formatter, as `{:log_formatter, atom}`, for one that has the
  atom `formatter`, the key that a formatter is set under. A function that calls
  `Logger.add_translator/1`, makes a fun of it or has the atom `translators` gets the functions that can
  be a translator, as MFAs.
  The functions must be all the functions of the module. The given calls are the ones each function makes
  and names. A function that isn't among them, or has `:unsupported` there, gets nothing.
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

  # The pairs of atoms in the literals of an operand.
  defp atom_pairs({:literal, term}), do: term_atom_pairs(term)

  defp atom_pairs(operand) when is_tuple(operand) do
    operand
    |> Tuple.to_list()
    |> atom_pairs()
  end

  defp atom_pairs(operands) when is_list(operands), do: Enum.flat_map(operands, &atom_pairs/1)

  defp atom_pairs(_operand), do: []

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
        targets =
          targets(atoms, group_atoms, function_calls) ++
            translators(group, atoms, function_calls),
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

  # A literal can be an improper list.
  defp term_atom_pairs([head | tail]), do: term_atom_pairs(head) ++ term_atom_pairs(tail)

  defp term_atom_pairs({left, right}) when is_atom(left) and is_atom(right), do: [{left, right}]

  defp term_atom_pairs(term) when is_tuple(term) do
    term
    |> Tuple.to_list()
    |> term_atom_pairs()
  end

  defp term_atom_pairs(term) when is_map(term) do
    term
    |> Map.to_list()
    |> term_atom_pairs()
  end

  defp term_atom_pairs(_term), do: []

  defp translators(group, atoms, calls) do
    if :translators in atoms or MapSet.member?(calls, @translator_adder) do
      group
      |> Enum.flat_map(&atom_pairs(&1.body))
      |> Enum.uniq()
      |> Enum.sort()
      |> Enum.map(fn {module, function} -> {module, function, 4} end)
    else
      []
    end
  end
end
