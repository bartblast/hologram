defmodule Hologram.Compiler.SpawnFunctions do
  @moduledoc false

  # The functions that start a process running a function named by its module, its name and its args
  # list, which come in that order. The compiler gives a call that writes all three out an edge to
  # the function it names, so that the function is in the bundle. The node variants count too, since
  # spawning on node() runs on the client. The timer functions spawn the process when the time is up.

  # Each function with the index of its module argument. erlang:spawn_request/4 is either
  # (Node, Module, Function, Args) or (Module, Function, Args, Options), and is the first when its
  # third argument is an atom (erlang.erl), so it is listed with both indexes.
  @module_indexes %{
    {:erlang, :spawn, 3} => 0,
    {:erlang, :spawn_link, 3} => 0,
    {:erlang, :spawn_monitor, 3} => 0,
    {:erlang, :spawn_opt, 4} => 0,
    {:erlang, :spawn_request, 3} => 0,
    {:erlang, :spawn, 4} => 1,
    {:erlang, :spawn_link, 4} => 1,
    {:erlang, :spawn_monitor, 4} => 1,
    {:erlang, :spawn_opt, 5} => 1,
    {:erlang, :spawn_request, 5} => 1,
    {:timer, :apply_after, 4} => 1,
    {:timer, :apply_interval, 4} => 1,
    {:timer, :apply_repeatedly, 4} => 1
  }

  @functions [{:erlang, :spawn_request, 4} | Map.keys(@module_indexes)]

  @doc """
  Whether the function with the given module, name and arity is one of the spawn functions.
  """
  defguard is_spawn(module, function, arity) when {module, function, arity} in @functions

  @doc """
  Returns the spawn functions.
  """
  @spec functions() :: [mfa]
  def functions, do: Enum.sort(@functions)

  @doc """
  Splits the arguments of a call of the given spawn function into its module argument, its function
  argument, its args list argument and the other arguments, in their order. `atom?` tells whether
  an argument is an atom, which tells the two forms of erlang:spawn_request/4 apart. Returns nil for
  a function that is not a spawn function.
  """
  @spec split(module, atom, [arg], (arg -> boolean)) :: {arg, arg, arg, [arg]} | nil
        when arg: term
  def split(:erlang, :spawn_request, [_arg_1, _arg_2, arg_3, _arg_4] = args, atom?) do
    if atom?.(arg_3), do: split_at(args, 1), else: split_at(args, 0)
  end

  def split(module, function, args, _atom?) do
    case Map.fetch(@module_indexes, {module, function, length(args)}) do
      {:ok, index} -> split_at(args, index)
      :error -> nil
    end
  end

  defp split_at(args, index) do
    {before, [module, function, args_list | rest]} = Enum.split(args, index)
    {module, function, args_list, before ++ rest}
  end
end
