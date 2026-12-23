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

  # Each function with the index of its module argument and the number of front args: the arguments it
  # puts in front of the args list when it runs the named function. Agent.get/4 puts the agent's state
  # there, and Task.async_stream/4 the element. The value is :by_third_arg for a function that has two
  # forms, neither with front args. Both erlang:spawn_request/4 and rpc:multicall/4 take either a node
  # or nodes first, (Node, Module, Function, Args), or something else last,
  # (Module, Function, Args, Options), and the form is the first when the third argument is an atom
  # (erlang.erl, rpc.erl).
  @runners %{
    {:erlang, :hibernate, 3} => {0, 0},
    {:erlang, :spawn, 3} => {0, 0},
    {:erlang, :spawn, 4} => {1, 0},
    {:erlang, :spawn_link, 3} => {0, 0},
    {:erlang, :spawn_link, 4} => {1, 0},
    {:erlang, :spawn_monitor, 3} => {0, 0},
    {:erlang, :spawn_monitor, 4} => {1, 0},
    {:erlang, :spawn_opt, 4} => {0, 0},
    {:erlang, :spawn_opt, 5} => {1, 0},
    {:erlang, :spawn_request, 3} => {0, 0},
    {:erlang, :spawn_request, 4} => :by_third_arg,
    {:erlang, :spawn_request, 5} => {1, 0},
    {:erpc, :call, 4} => {1, 0},
    {:erpc, :call, 5} => {1, 0},
    {:erpc, :cast, 4} => {1, 0},
    {:erpc, :multicall, 4} => {1, 0},
    {:erpc, :multicall, 5} => {1, 0},
    {:erpc, :multicast, 4} => {1, 0},
    {:erpc, :send_request, 4} => {1, 0},
    {:erpc, :send_request, 6} => {1, 0},
    {:net, :broadcast, 3} => {0, 0},
    {:net, :call, 4} => {1, 0},
    {:net, :cast, 4} => {1, 0},
    {:pool, :pspawn, 3} => {0, 0},
    {:pool, :pspawn_link, 3} => {0, 0},
    {:proc_lib, :hibernate, 3} => {0, 0},
    {:proc_lib, :spawn, 3} => {0, 0},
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
    {:rpc, :async_call, 4} => {1, 0},
    {:rpc, :block_call, 4} => {1, 0},
    {:rpc, :block_call, 5} => {1, 0},
    {:rpc, :call, 4} => {1, 0},
    {:rpc, :call, 5} => {1, 0},
    {:rpc, :cast, 4} => {1, 0},
    {:rpc, :eval_everywhere, 3} => {0, 0},
    {:rpc, :eval_everywhere, 4} => {1, 0},
    {:rpc, :multicall, 3} => {0, 0},
    {:rpc, :multicall, 4} => :by_third_arg,
    {:rpc, :multicall, 5} => {1, 0},
    {:timer, :apply_after, 4} => {1, 0},
    {:timer, :apply_interval, 4} => {1, 0},
    {:timer, :apply_repeatedly, 4} => {1, 0},
    {:timer, :tc, 3} => {0, 0},
    {:timer, :tc, 4} => {0, 0},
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
    {Kernel, :apply, 3} => {0, 0},
    {Kernel, :spawn, 3} => {0, 0},
    {Kernel, :spawn_link, 3} => {0, 0},
    {Kernel, :spawn_monitor, 3} => {0, 0},
    {Node, :spawn, 4} => {1, 0},
    {Node, :spawn, 5} => {1, 0},
    {Node, :spawn_link, 4} => {1, 0},
    {Node, :spawn_monitor, 4} => {1, 0},
    {Process, :hibernate, 3} => {0, 0},
    {Process, :spawn, 4} => {0, 0},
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
  argument, its args list argument, the number of front args and the other arguments, in their
  order. The front args are the ones the given function puts in front of the args list, so the
  function it names has that many arguments more than the list. `atom?` tells whether an argument is
  an atom, which tells the two forms of erlang:spawn_request/4 and rpc:multicall/4 apart. Returns nil
  for a function that doesn't run the function its args name.
  """
  @spec split(module, atom, [arg], (arg -> boolean)) ::
          {arg, arg, arg, non_neg_integer, [arg]} | nil
        when arg: term
  def split(module, function, args, atom?) do
    case Map.fetch(@runners, {module, function, length(args)}) do
      {:ok, :by_third_arg} ->
        third_arg = Enum.at(args, 2)
        index = if atom?.(third_arg), do: 1, else: 0
        split_at(args, index, 0)

      {:ok, {index, front_args}} ->
        split_at(args, index, front_args)

      :error ->
        nil
    end
  end

  defp split_at(args, index, front_args) do
    {before, [module, function, args_list | rest]} = Enum.split(args, index)
    {module, function, args_list, front_args, before ++ rest}
  end
end
