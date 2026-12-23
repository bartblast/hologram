defmodule Hologram.Compiler.MFARunners do
  @moduledoc false

  # The functions that run a function named by its module, its name and its args list, which come in
  # that order. The compiler gives a call that writes all three out an edge to the function it names,
  # so that the function is in the bundle. The ones that take a node or a list of nodes count too,
  # since a call on node() runs on the client. Some run it in the calling process, like timer:tc/3,
  # others in a new process, when a time is up or when the process wakes up.
  #
  # :erlang.apply/3 is left out: the encoder replaces its calls, and erlc turns one with everything
  # written out into a call of the function. The Elixir compiler inlines the functions of Kernel,
  # Node and Process below to the ones of :erlang, so only calls from Erlang modules name them.

  # Each function with the index of its module argument, or :by_third_arg when it has two forms. Both
  # erlang:spawn_request/4 and rpc:multicall/4 take either a node or nodes first,
  # (Node, Module, Function, Args), or something else last, (Module, Function, Args, Options), and
  # the form is the first when the third argument is an atom (erlang.erl, rpc.erl).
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
    {:erpc, :call, 4} => 1,
    {:erpc, :call, 5} => 1,
    {:erpc, :cast, 4} => 1,
    {:erpc, :multicall, 4} => 1,
    {:erpc, :multicall, 5} => 1,
    {:erpc, :multicast, 4} => 1,
    {:erpc, :send_request, 4} => 1,
    {:erpc, :send_request, 6} => 1,
    {:net, :broadcast, 3} => 0,
    {:net, :call, 4} => 1,
    {:net, :cast, 4} => 1,
    {:pool, :pspawn, 3} => 0,
    {:pool, :pspawn_link, 3} => 0,
    {:proc_lib, :hibernate, 3} => 0,
    {:proc_lib, :spawn, 3} => 0,
    {:proc_lib, :spawn, 4} => 1,
    {:proc_lib, :spawn_link, 3} => 0,
    {:proc_lib, :spawn_link, 4} => 1,
    {:proc_lib, :spawn_opt, 4} => 0,
    {:proc_lib, :spawn_opt, 5} => 1,
    {:proc_lib, :start, 3} => 0,
    {:proc_lib, :start, 4} => 0,
    {:proc_lib, :start, 5} => 0,
    {:proc_lib, :start_link, 3} => 0,
    {:proc_lib, :start_link, 4} => 0,
    {:proc_lib, :start_link, 5} => 0,
    {:proc_lib, :start_monitor, 3} => 0,
    {:proc_lib, :start_monitor, 4} => 0,
    {:proc_lib, :start_monitor, 5} => 0,
    {:rpc, :async_call, 4} => 1,
    {:rpc, :block_call, 4} => 1,
    {:rpc, :block_call, 5} => 1,
    {:rpc, :call, 4} => 1,
    {:rpc, :call, 5} => 1,
    {:rpc, :cast, 4} => 1,
    {:rpc, :eval_everywhere, 3} => 0,
    {:rpc, :eval_everywhere, 4} => 1,
    {:rpc, :multicall, 3} => 0,
    {:rpc, :multicall, 4} => :by_third_arg,
    {:rpc, :multicall, 5} => 1,
    {:timer, :apply_after, 4} => 1,
    {:timer, :apply_interval, 4} => 1,
    {:timer, :apply_repeatedly, 4} => 1,
    {:timer, :tc, 3} => 0,
    {:timer, :tc, 4} => 0,
    {Agent, :start, 3} => 0,
    {Agent, :start, 4} => 0,
    {Agent, :start_link, 3} => 0,
    {Agent, :start_link, 4} => 0,
    {Kernel, :apply, 3} => 0,
    {Kernel, :spawn, 3} => 0,
    {Kernel, :spawn_link, 3} => 0,
    {Kernel, :spawn_monitor, 3} => 0,
    {Node, :spawn, 4} => 1,
    {Node, :spawn, 5} => 1,
    {Node, :spawn_link, 4} => 1,
    {Node, :spawn_monitor, 4} => 1,
    {Process, :hibernate, 3} => 0,
    {Process, :spawn, 4} => 0,
    {Task, :async, 3} => 0,
    {Task, :start, 3} => 0,
    {Task, :start_link, 3} => 0,
    {Task.Supervisor, :async, 4} => 1,
    {Task.Supervisor, :async, 5} => 1,
    {Task.Supervisor, :async_nolink, 4} => 1,
    {Task.Supervisor, :async_nolink, 5} => 1,
    {Task.Supervisor, :start_child, 4} => 1,
    {Task.Supervisor, :start_child, 5} => 1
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
  an argument is an atom, which tells the two forms of erlang:spawn_request/4 and rpc:multicall/4
  apart. Returns nil for a function that doesn't run the function its args name.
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
