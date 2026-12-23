defmodule Hologram.Compiler.SpawnFunctions do
  @moduledoc false

  # The functions that run a function named by its module, its name and its args list, which come in
  # that order, in another process: one they start, or for most of Agent's functions the agent. The
  # compiler gives a call that writes all three out an edge to the function it names, so that the
  # function is in the bundle. The node variants count too, since spawning on node() runs on the
  # client. The timer functions spawn the process when the time is up.

  # Each function with the index of its module argument and the number of args it puts before the ones
  # in the args list. erlang:spawn_request/4 is either (Node, Module, Function, Args) or
  # (Module, Function, Args, Options), and is the first when its third argument is an atom
  # (erlang.erl), so it is listed with both indexes.
  @base_arguments %{
    {:erlang, :spawn, 3} => {0, 0},
    {:erlang, :spawn_link, 3} => {0, 0},
    {:erlang, :spawn_monitor, 3} => {0, 0},
    {:erlang, :spawn_opt, 4} => {0, 0},
    {:erlang, :spawn_request, 3} => {0, 0},
    {:erlang, :spawn, 4} => {1, 0},
    {:erlang, :spawn_link, 4} => {1, 0},
    {:erlang, :spawn_monitor, 4} => {1, 0},
    {:erlang, :spawn_opt, 5} => {1, 0},
    {:erlang, :spawn_request, 5} => {1, 0},
    {:proc_lib, :spawn, 3} => {0, 0},
    {:timer, :apply_after, 4} => {1, 0},
    {:timer, :apply_interval, 4} => {1, 0},
    {:timer, :apply_repeatedly, 4} => {1, 0}
  }

  # The functions whose calls give an edge only with pausable execution on. An agent puts its state
  # before the args, and the functions that make a stream put the element there.
  @pausable_arguments %{
    {:proc_lib, :spawn, 4} => {1, 0},
    {:proc_lib, :spawn_link, 3} => {0, 0},
    {:proc_lib, :spawn_link, 4} => {1, 0},
    {:proc_lib, :spawn_opt, 4} => {0, 0},
    {:proc_lib, :spawn_opt, 5} => {1, 0},
    {:proc_lib, :start, 3} => {0, 0},
    {:proc_lib, :start, 4} => {0, 0},
    {:proc_lib, :start, 5} => {0, 0},
    {:proc_lib, :start_link, 3} => {0, 0},
    {:proc_lib, :start_link, 4} => {0, 0},
    {:proc_lib, :start_link, 5} => {0, 0},
    {:proc_lib, :start_monitor, 3} => {0, 0},
    {:proc_lib, :start_monitor, 4} => {0, 0},
    {:proc_lib, :start_monitor, 5} => {0, 0},
    {Agent, :cast, 4} => {1, 1},
    {Agent, :get, 4} => {1, 1},
    {Agent, :get, 5} => {1, 1},
    {Agent, :get_and_update, 4} => {1, 1},
    {Agent, :get_and_update, 5} => {1, 1},
    {Agent, :start, 3} => {0, 0},
    {Agent, :start, 4} => {0, 0},
    {Agent, :start_link, 3} => {0, 0},
    {Agent, :start_link, 4} => {0, 0},
    {Agent, :update, 4} => {1, 1},
    {Agent, :update, 5} => {1, 1},
    {Task, :async, 3} => {0, 0},
    {Task, :async_stream, 4} => {1, 1},
    {Task, :async_stream, 5} => {1, 1},
    {Task, :start, 3} => {0, 0},
    {Task, :start_link, 3} => {0, 0},
    {Task.Supervisor, :async, 4} => {1, 0},
    {Task.Supervisor, :async, 5} => {1, 0},
    {Task.Supervisor, :async_nolink, 4} => {1, 0},
    {Task.Supervisor, :async_nolink, 5} => {1, 0},
    {Task.Supervisor, :async_stream, 5} => {2, 1},
    {Task.Supervisor, :async_stream, 6} => {2, 1},
    {Task.Supervisor, :async_stream_nolink, 5} => {2, 1},
    {Task.Supervisor, :async_stream_nolink, 6} => {2, 1},
    {Task.Supervisor, :start_child, 4} => {1, 0},
    {Task.Supervisor, :start_child, 5} => {1, 0}
  }

  @arguments Map.merge(@base_arguments, @pausable_arguments)

  @functions [{:erlang, :spawn_request, 4} | Map.keys(@arguments)]

  @doc """
  Whether the function with the given module, name and arity is one of the spawn functions.
  """
  defguard is_spawn(module, function, arity) when {module, function, arity} in @functions

  @doc """
  Whether a call of the given spawn function gives an edge to the function it names, with the given
  pausable execution setting.
  """
  @spec followed?(mfa, boolean) :: boolean
  def followed?(mfa, pausable_execution?) do
    pausable_execution? or not is_map_key(@pausable_arguments, mfa)
  end

  @doc """
  Returns the spawn functions.
  """
  @spec functions() :: [mfa]
  def functions, do: Enum.sort(@functions)

  @doc """
  Splits the arguments of a call of the given spawn function into its module argument, its function
  argument, its args list argument, the number of args the spawn function puts before the ones in the
  args list, and the other arguments, in their order. `atom?` tells whether an argument is an atom,
  which tells the two forms of erlang:spawn_request/4 apart. Returns nil for a function that is not a
  spawn function.
  """
  @spec split(module, atom, [arg], (arg -> boolean)) ::
          {arg, arg, arg, non_neg_integer, [arg]} | nil
        when arg: term
  def split(:erlang, :spawn_request, [_arg_1, _arg_2, arg_3, _arg_4] = args, atom?) do
    if atom?.(arg_3), do: split_at(args, 1, 0), else: split_at(args, 0, 0)
  end

  def split(module, function, args, _atom?) do
    case Map.fetch(@arguments, {module, function, length(args)}) do
      {:ok, {index, extra_args_count}} -> split_at(args, index, extra_args_count)
      :error -> nil
    end
  end

  defp split_at(args, index, extra_args_count) do
    {before, [module, function, args_list | rest]} = Enum.split(args, index)
    {module, function, args_list, extra_args_count, before ++ rest}
  end
end
