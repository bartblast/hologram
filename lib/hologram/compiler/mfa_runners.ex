defmodule Hologram.Compiler.MFARunners do
  @moduledoc false

  # The functions that run a function named by its module, its name and its args list, which come in
  # that order. The compiler gives a call that writes all three out an edge to the function it names,
  # so that the function is in the bundle. The ones that take a node or a list of nodes count too,
  # since a call on node() runs on the client. Some run it in the calling process, like timer:tc/3,
  # others in a new process, when a time is up or when the process wakes up.
  #
  # :erlang.apply/3 is left out: the compiler replaces its calls, and erlc turns one with everything
  # written out into a call of the function. Only named_functions/5 and run_calls/3 count it, since a
  # call that is itself named as data stays one of :erlang.apply/3. The Elixir compiler inlines the
  # functions of Kernel, Node and Process below to the ones of :erlang, so only calls from Erlang
  # modules name them.

  alias Hologram.Compiler.IR

  # What the code shows of an argument: an atom, the elements of a list or of a tuple, or nil for
  # anything else, like a variable.
  @type shape(arg) :: {:atom, atom} | {:list, [arg]} | {:tuple, [arg]} | nil

  # A function a call names: its module, its name and its args list, as the arguments that hold them,
  # and the number of front args.
  @type named_call(arg) :: {arg, arg, arg, non_neg_integer}

  # Each function with the index of its module argument and the number of front args: the arguments it
  # puts in front of the args list when it runs the named function. Agent.get/4 puts the agent's state
  # there, and Task.async_stream/4 the element. The value is :by_third_arg for a function that has two
  # forms, neither with front args. Both erlang:spawn_request/4 and rpc:multicall/4 take either a node
  # or nodes first, (Node, Module, Function, Args), or something else last,
  # (Module, Function, Args, Options), and the form is the first when the third argument is an atom.
  # That's how erlang.erl picks it. rpc.erl goes by the first argument, which is a list of nodes in the
  # first form and an atom in the other, and that gives the same form for a valid call.
  #
  # Some functions take a tuple instead, and have the kind of the tuple in front of its index:
  # :mfa_tuple for {Module, Function, Args}, :mfa_tuples for a list of such tuples, and :mf_tuple for
  # {Module, Function} with the args list in the next argument. Registry.dispatch/3 puts the
  # registered entries in front of the args list, and rpc:pmap/3 the element.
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
    {:rpc, :parallel_eval, 1} => {:mfa_tuples, 0, 0},
    {:rpc, :pmap, 3} => {:mf_tuple, 0, 1},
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
    {Registry, :dispatch, 3} => {:mfa_tuple, 2, 1},
    {Registry, :dispatch, 4} => {:mfa_tuple, 2, 1},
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

  # The IR of values a runner can't take a target from: a function written on the spot, and literals.
  # A tuple or a list that holds a target is split before.
  @no_target_types [
    IR.AnonymousFunctionType,
    IR.AtomType,
    IR.BitstringType,
    IR.FloatType,
    IR.IntegerType,
    IR.ListType,
    IR.MapType,
    IR.StringType,
    IR.TupleType
  ]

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
  Whether a call can be one of a function that runs the function its args name, when the IR of its
  module, its function or its args list isn't written out, like in
  `runner.start_link(MyModule, :run, [x])`. The parts that are written out have to be the ones of such
  a function, and to name a function in the place where it takes one.
  """
  @spec might_run?(IR.t(), IR.t(), IR.t()) :: boolean
  def might_run?(module, function, args) do
    Enum.any?(@functions, fn {runner_module, runner_function, arity} ->
      might_be?(module, runner_module) and might_be?(function, runner_function) and
        might_name_call?(runner_module, runner_function, arity, args)
    end)
  end

  @doc """
  Returns the functions that a call of the given function names, followed to any depth, and the values
  among its arguments.

  A named call with its module, its function and its args list written out names a function, whose arity
  counts the front args. When that function runs the function its args name too, like in
  `Task.start(:timer, :tc, [MyModule, :run, [x]])`, the ones it names are returned after it, and so on.
  `:erlang.apply/3` counts as such a function here, also as the given one.

  The values are the arguments that are left at every level, without the modules, the functions and the
  args lists that name a function. In a named call that isn't written out, these three are values. A call
  of any other function names nothing, and all its arguments are values.

  `shape` tells what the code shows of an argument, as in `split/4`. `front_arg` stands for each front
  arg, which the code doesn't show, so it's left out of the values.
  """
  @spec named_functions(module, atom, [arg], (arg -> shape(arg)), arg) :: {[mfa], [arg]}
        when arg: term
  def named_functions(module, function, args, shape, front_arg) do
    {named_calls, other_args} = split_with_apply(module, function, args, shape)

    {functions, values} =
      named_calls
      |> Enum.map(&follow_named_call(&1, shape, front_arg))
      |> Enum.unzip()

    {Enum.concat(functions), other_args ++ Enum.concat(values)}
  end

  @doc """
  Returns the functions that a call of the given function names and the values among its arguments like
  `named_functions/5`, for arguments that are IR.
  """
  @spec named_functions_ir(module, atom, [IR.t()]) :: {[mfa], [IR.t()]}
  def named_functions_ir(module, function, args),
    do: named_functions(module, function, args, &ir_shape/1, %IR.Variable{})

  @doc """
  Returns the calls the arguments of a call of the given function may name, for arguments that are IR.
  They are those `split_ir/3` names, and also:

    * when the function has two forms and its third argument isn't written out as an atom, a list or a
      tuple, the call of the form with a node or nodes first, since the code doesn't show which form it
      is
    * when the function takes a tuple, or a list of them, `:unknown` for each one that isn't written
      out, like one held in a variable, since it can name any function. A function written on the spot,
      which `Registry.dispatch/3` takes too, names none.

  The given function has to be one that runs the function its args name.
  """
  @spec possible_calls(module, atom, [IR.t()]) :: [named_call(IR.t()) | :unknown]
  def possible_calls(module, function, args) do
    {named_calls, _other_args} = split_ir(module, function, args)

    case Map.fetch!(@runners, {module, function, length(args)}) do
      :by_third_arg ->
        named_calls ++ node_first_calls(args)

      {kind, index, _front_args} ->
        named_calls ++ unknown_targets(kind, Enum.at(args, index))

      {_index, _front_args} ->
        named_calls
    end
  end

  @doc """
  Puts the given number of front args in the given args list, which is IR, and returns the list the
  named function is called with. Each one is a variable with no name, since the code doesn't show it.
  A list that isn't written out stays as it is.
  """
  @spec put_front_args(IR.t(), non_neg_integer) :: IR.t()
  def put_front_args(%IR.ListType{data: args} = list, front_args) do
    %{list | data: List.duplicate(%IR.Variable{}, front_args) ++ args}
  end

  def put_front_args(args, _front_args), do: args

  @doc """
  Returns the calls that a call may run when it's one of a function that runs the function its args
  name, for a module, a function and an args list that are IR and don't have to be written out.

  With all three written out, they are the ones `possible_calls/3` returns, or none when it isn't such
  a function. Otherwise it's `:unknown` when the call might be one of such a function (see
  `might_run?/3`), since then it can run any function.

  `:erlang.apply/3` counts as such a function here, with no front args.
  """
  @spec run_calls(IR.t(), IR.t(), IR.t()) :: [named_call(IR.t()) | :unknown]
  def run_calls(
        %IR.AtomType{value: :erlang},
        %IR.AtomType{value: :apply},
        %IR.ListType{data: [module, function, args]}
      ),
      do: [{module, function, args, 0}]

  def run_calls(%IR.AtomType{value: :erlang}, %IR.AtomType{value: :apply}, args) do
    if written_value?(args), do: [], else: [:unknown]
  end

  def run_calls(
        %IR.AtomType{value: module},
        %IR.AtomType{value: function},
        %IR.ListType{data: args}
      ) do
    if is_mfa_runner(module, function, length(args)),
      do: possible_calls(module, function, args),
      else: []
  end

  def run_calls(module, function, args) do
    if might_run?(module, function, args), do: [:unknown], else: []
  end

  @doc """
  Splits the arguments of a call of the given function into the calls it names and the other
  arguments, in their order. A named call holds the module argument, the function argument, the args
  list argument and the number of front args. The front args are the ones the given function puts in
  front of the args list, so the function it names has that many arguments more than the list.

  Most functions name one call. One that takes a tuple names none when the code doesn't show the
  tuple, and `:rpc.parallel_eval/1` names one for each tuple the code shows in its list. The rest of
  such a tuple or list is in the other arguments.

  `shape` tells what the code shows of an argument. Returns nil for a function that doesn't run the
  function its args name.
  """
  @spec split(module, atom, [arg], (arg -> shape(arg))) :: {[named_call(arg)], [arg]} | nil
        when arg: term
  def split(module, function, args, shape) do
    case Map.fetch(@runners, {module, function, length(args)}) do
      {:ok, :by_third_arg} ->
        third_arg = Enum.at(args, 2)
        index = if match?({:atom, _atom}, shape.(third_arg)), do: 1, else: 0
        split_at(args, index, 0)

      {:ok, {index, front_args}} ->
        split_at(args, index, front_args)

      {:ok, {kind, index, front_args}} ->
        {before, [arg | rest]} = Enum.split(args, index)
        {named_calls, other_args} = split_tuple(kind, shape.(arg), arg, rest, front_args, shape)
        {named_calls, before ++ other_args}

      :error ->
        nil
    end
  end

  @doc """
  Splits the arguments of a call of the given function like `split/4`, for arguments that are IR.
  """
  @spec split_ir(module, atom, [IR.t()]) :: {[named_call(IR.t())], [IR.t()]} | nil
  def split_ir(module, function, args), do: split(module, function, args, &ir_shape/1)

  @doc """
  Whether the given IR is a literal or a function written on the spot, and not an expression that can
  give any value, like a variable or a call.
  """
  @spec written_value?(IR.t()) :: boolean
  def written_value?(%type{}), do: type in @no_target_types

  defp follow_named_call({module, function, args_list, front_args}, shape, front_arg) do
    case {shape.(module), shape.(function), shape.(args_list)} do
      {{:atom, module_name}, {:atom, function_name}, {:list, args}} ->
        all_args = List.duplicate(front_arg, front_args) ++ args

        {functions, values} =
          named_functions(module_name, function_name, all_args, shape, front_arg)

        {[{module_name, function_name, length(all_args)} | functions],
         Enum.reject(values, &(&1 == front_arg))}

      _not_written_out ->
        {[], [module, function, args_list]}
    end
  end

  defp ir_shape(%IR.AtomType{value: value}), do: {:atom, value}

  defp ir_shape(%IR.ListType{data: data}), do: {:list, data}

  defp ir_shape(%IR.TupleType{data: data}), do: {:tuple, data}

  defp ir_shape(_ir), do: nil

  defp might_be?(%IR.AtomType{value: value}, atom), do: value == atom
  defp might_be?(ir, _atom), do: not written_value?(ir)

  defp might_be_atom?(%IR.AtomType{}), do: true
  defp might_be_atom?(ir), do: not written_value?(ir)

  defp might_be_list?(%IR.ListType{}), do: true
  defp might_be_list?(ir), do: not written_value?(ir)

  defp might_name_call?(module, function, arity, %IR.ListType{data: args}) do
    length(args) == arity and
      module
      |> possible_calls(function, args)
      |> Enum.any?(fn
        :unknown ->
          true

        {named_module, named_function, named_args, _front_args} ->
          might_be_atom?(named_module) and might_be_atom?(named_function) and
            might_be_list?(named_args)
      end)
  end

  defp might_name_call?(_module, _function, _arity, args), do: not written_value?(args)

  # The call of the form with a node or nodes first, when the third argument doesn't show the form.
  defp node_first_calls(args) do
    third_arg = Enum.at(args, 2)

    if ir_shape(third_arg) do
      []
    else
      {named_calls, _other_args} = split_at(args, 1, 0)
      named_calls
    end
  end

  defp split_at(args, index, front_args) do
    {before, [module, function, args_list | rest]} = Enum.split(args, index)
    {[{module, function, args_list, front_args}], before ++ rest}
  end

  defp split_tuple(
         :mfa_tuple,
         {:tuple, [module, function, args_list]},
         _arg,
         rest,
         front_args,
         _shape
       ) do
    {[{module, function, args_list, front_args}], rest}
  end

  defp split_tuple(
         :mf_tuple,
         {:tuple, [module, function]},
         _arg,
         [args_list | rest],
         front_args,
         _shape
       ) do
    {[{module, function, args_list, front_args}], rest}
  end

  defp split_tuple(:mfa_tuples, {:list, elements}, _arg, rest, front_args, shape) do
    {named_calls, other_elements} =
      elements
      |> Enum.map(&split_tuple(:mfa_tuple, shape.(&1), &1, [], front_args, shape))
      |> Enum.unzip()

    {Enum.concat(named_calls), Enum.concat(other_elements) ++ rest}
  end

  defp split_tuple(_kind, _arg_shape, arg, rest, _front_args, _shape), do: {[], [arg | rest]}

  # Splits the arguments like split/4, also for :erlang.apply/3. A call of any other function names none.
  defp split_with_apply(:erlang, :apply, [module, function, args_list], _shape),
    do: {[{module, function, args_list, 0}], []}

  defp split_with_apply(module, function, args, shape),
    do: split(module, function, args, shape) || {[], args}

  defp unknown_targets(:mfa_tuples, %IR.ListType{data: elements}) do
    Enum.flat_map(elements, &unknown_targets(:mfa_tuple, &1))
  end

  defp unknown_targets(_kind, arg), do: if(written_value?(arg), do: [], else: [:unknown])
end
