defmodule Hologram.Compiler.Bytecode.OnDemandServers do
  @moduledoc false

  # Tells which of the servers that the client starts on demand a compiled function names. The client
  # starts such a server the first time something asks for its name (see lib/hologram/kernel.ex), so
  # code that names it needs the function that starts it, which no code calls.
  #
  # elixir_config isn't among them, since code also names it to read settings without the server. The
  # call graph has edges from the functions that call it instead (see Hologram.Compiler.CallGraph).

  alias Hologram.Compiler.Bytecode.BeamFile

  @starters %{
    elixir_sup: {:hologram_kernel, :start_elixir_sup, 0},
    erl_signal_server: {:hologram_kernel, :start_erl_signal_server, 0},
    global_name_server: {:hologram_kernel, :start_global_name_server, 0},
    kernel_sup: {:hologram_kernel, :start_kernel_sup, 0}
  }

  @doc """
  Returns the function that starts the server with the given name on the client, or nil when naming
  it isn't enough to need one: the client starts no such server on demand, or it's elixir_config.
  """
  @spec starter(atom) :: mfa | nil
  def starter(name), do: @starters[name]

  @doc """
  Returns the functions that start the servers whose names the given instructions have as an operand,
  or in a literal. Each function is listed once.
  """
  @spec starters([BeamFile.instruction()]) :: [mfa]
  def starters(instructions) do
    instructions
    |> collect_from_operand([])
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp collect_from_operand({:atom, atom}, acc), do: collect_from_term(atom, acc)

  defp collect_from_operand({:literal, term}, acc), do: collect_from_term(term, acc)

  defp collect_from_operand(operand, acc) when is_tuple(operand) do
    operand
    |> Tuple.to_list()
    |> collect_from_operand(acc)
  end

  defp collect_from_operand(operands, acc) when is_list(operands) do
    Enum.reduce(operands, acc, &collect_from_operand/2)
  end

  defp collect_from_operand(_operand, acc), do: acc

  # A literal can be an improper list.
  defp collect_from_term([head | tail], acc) do
    collect_from_term(tail, collect_from_term(head, acc))
  end

  defp collect_from_term(term, acc) when is_tuple(term) do
    term
    |> Tuple.to_list()
    |> collect_from_term(acc)
  end

  defp collect_from_term(term, acc) when is_map(term) do
    term
    |> Map.to_list()
    |> collect_from_term(acc)
  end

  defp collect_from_term(term, acc) when is_atom(term) do
    case starter(term) do
      nil -> acc
      starter -> [starter | acc]
    end
  end

  defp collect_from_term(_term, acc), do: acc
end
