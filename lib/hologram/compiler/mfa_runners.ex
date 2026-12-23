defmodule Hologram.Compiler.MFARunners do
  @moduledoc false

  # The functions that run a function named by its module, its name and its args list, which come in
  # that order. The compiler gives a call that writes all three out an edge to the function it names,
  # so that the function is in the bundle. The node variants count too, since spawning on node() runs
  # on the client. The spawn functions run it in a new process, the timer functions when the time is
  # up, and the hibernate functions when the process wakes up.
  #
  # :erlang.apply/3 is left out: the encoder replaces its calls, and erlc turns one with everything
  # written out into a call of the function.

  # Each function with the index of its module argument, or :by_third_arg when it has two forms:
  # erlang:spawn_request/4 is either (Node, Module, Function, Args) or
  # (Module, Function, Args, Options), and is the first when its third argument is an atom
  # (erlang.erl).
  @runners %{
    {:erlang, :hibernate, 3} => 0,
    {:erlang, :spawn, 3} => 0,
    {:erlang, :spawn, 4} => 1,
    {:erlang, :spawn_link, 3} => 0,
    {:erlang, :spawn_link, 4} => 1,
    {:erlang, :spawn_monitor, 3} => 0,
    {:erlang, :spawn_monitor, 4} => 1,
    {:erlang, :spawn_opt, 4} => 0,
    {:erlang, :spawn_opt, 5} => 1,
    {:erlang, :spawn_request, 3} => 0,
    {:erlang, :spawn_request, 4} => :by_third_arg,
    {:erlang, :spawn_request, 5} => 1,
    {:proc_lib, :hibernate, 3} => 0,
    {:proc_lib, :spawn, 3} => 0,
    {:timer, :apply_after, 4} => 1,
    {:timer, :apply_interval, 4} => 1,
    {:timer, :apply_repeatedly, 4} => 1,
    {Process, :hibernate, 3} => 0
  }

  @functions @runners
             |> Map.keys()
             |> Enum.sort()

  @doc """
  Whether the function with the given module, name and arity runs the function its args name.
  """
  defguard is_mfa_runner(module, function, arity)
           when is_map_key(@runners, {module, function, arity})

  @doc """
  Returns the functions that run the function their args name, sorted.
  """
  @spec functions() :: [mfa]
  def functions, do: @functions

  @doc """
  Splits the arguments of a call of the given function into its module argument, its function
  argument, its args list argument and the other arguments, in their order. `atom?` tells whether
  an argument is an atom, which tells the two forms of erlang:spawn_request/4 apart. Returns nil for
  a function that doesn't run the function its args name.
  """
  @spec split(module, atom, [arg], (arg -> boolean)) :: {arg, arg, arg, [arg]} | nil
        when arg: term
  def split(module, function, args, atom?) do
    case Map.fetch(@runners, {module, function, length(args)}) do
      {:ok, :by_third_arg} ->
        third_arg = Enum.at(args, 2)
        index = if atom?.(third_arg), do: 1, else: 0
        split_at(args, index)

      {:ok, index} ->
        split_at(args, index)

      :error ->
        nil
    end
  end

  defp split_at(args, index) do
    {before, [module, function, args_list | rest]} = Enum.split(args, index)
    {module, function, args_list, before ++ rest}
  end
end
