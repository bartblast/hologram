defmodule Hologram.Compiler.Bytecode.OtpTargets do
  @moduledoc false

  # Finds what a compiled function gives OTP to run: the module in a call that starts a server, like
  # gen_server:start_link(my_server, Args, []), or in one that hands sys a system message, like
  # sys:handle_system_msg(Msg, From, Parent, my_process, Debug, State) (see
  # Hologram.Compiler.OtpBehaviours.callback_module_functions/0), the module in a tuple that makes a
  # running server switch to it, like {change_callback_module, my_server} (see
  # Hologram.Compiler.OtpBehaviours.switch_tuples/0), and the start functions of child specs, along
  # with the module when the start function is one that starts a server itself, and with the function
  # its args name when it takes the function to run, like proc_lib:start_link/3 (see
  # Hologram.Compiler.MFARunners). No code calls the callbacks of the module, the start function or
  # the function it runs. A function that a call names, rather than a child spec, is found by
  # Hologram.Compiler.Bytecode.NamedTargets.
  #
  # The module of a call comes in a register, and a child spec or a switch tuple can be built from
  # registers, so the scan goes through the instructions in order, keeping what each register is known
  # to hold (see Hologram.Compiler.Bytecode.RegisterValues). A module, a start function or a restart
  # type that comes from a variable isn't found. Nor is one in a value that is built before a call or
  # a branch and used after it, since both make the scan forget what the registers hold:
  #
  #     Handler = {my_handler, Id}, foo:a(), {swap_handler, [], S, Handler, []}
  #
  # Unlike in Hologram.Compiler.OtpChildren, the arity of a start function is the one of the args in
  # the spec: args that the supervisor adds, like a simple_one_for_one one does, aren't counted, and a
  # start function whose args list comes from a variable isn't found. What a start function runs is
  # followed one level deep: the function that erlang:apply/3 runs as a start function isn't found,
  # nor the one that a function run by a start function runs in turn. Nor is a start function written
  # outside a child spec. A switch tuple is found wherever it is, since a helper can build it, and so
  # is a child spec in a literal, also in data that only looks like one, as in
  # Hologram.Compiler.OtpChildren. Either one in the default value of a native record's field isn't
  # found, since the instructions that create the record don't hold it.

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Context
  alias Hologram.Compiler.Bytecode.RegisterValues
  alias Hologram.Compiler.MFARunners
  alias Hologram.Compiler.OtpBehaviours

  @call_opcodes [:call_ext, :call_ext_last, :call_ext_only]

  @restarts OtpBehaviours.restarts()

  @callback_module_functions OtpBehaviours.callback_module_functions()

  @switch_tuples OtpBehaviours.switch_tuples()

  # The BIFs that return one of their arguments or a value held in one, which can be a literal.
  @selecting_bifs [:element, :map_get, :max, :min]

  # The instructions that put their operands in a register, on their own or in a value they build, like
  # a fun with the values it uses. In most of the others, a literal is only compared with something.
  @value_opcodes [
    :make_fun3,
    :move,
    :put_list,
    :put_map_assoc,
    :put_map_exact,
    :put_record,
    :put_tuple2,
    :update_record
  ]

  @doc """
  Returns the modules that the given instructions start servers with, make running servers switch to or
  hand `:sys` system messages with, as `{:otp, module}`, and the start functions of the child specs
  they hold, along with the functions those run, as MFAs.
  """
  @spec list([BeamFile.instruction()]) :: [Context.call()]
  def list(instructions) do
    {targets, _known} =
      Enum.flat_map_reduce(instructions, %{}, fn instruction, known ->
        {targets(instruction, known), RegisterValues.update(known, instruction)}
      end)

    targets
  end

  defp built_child_spec({opcode, _fail, _src, _dst, _live, {:list, pairs}}, known)
       when opcode in [:put_map_assoc, :put_map_exact] do
    pairs
    |> Enum.chunk_every(2)
    |> Enum.flat_map(fn
      [{:atom, :start}, value] -> start_function(value, known)
      _other_pair -> []
    end)
  end

  defp built_child_spec(
         {:put_tuple2, _dst, {:list, [_id, start, restart, _shutdown, _type, _modules]}},
         known
       ) do
    case RegisterValues.value(restart, known) do
      {:atom, restart} when restart in @restarts -> start_function(start, known)
      _other -> []
    end
  end

  defp built_child_spec(_instruction, _known), do: []

  defp built_switch({:put_tuple2, _dst, {:list, [tag | _rest] = elements}}, known) do
    case RegisterValues.value(tag, known) do
      {:atom, tag} -> switched_module(tag, elements, known)
      _other -> []
    end
  end

  defp built_switch(_instruction, _known), do: []

  defp literal_targets({:literal, term}), do: term_targets(term)

  defp literal_targets({:list, operands}) when is_list(operands),
    do: Enum.flat_map(operands, &literal_targets/1)

  defp literal_targets(_operand), do: []

  # The handler of a gen_event is a module or a tuple of a module and an id.
  defp module(operand, :handler, known) do
    case RegisterValues.value(operand, known) do
      {:tuple, [module, _id]} -> module(module, :module, known)
      _other -> module(operand, :module, known)
    end
  end

  defp module(operand, :module, known) do
    case RegisterValues.value(operand, known) do
      {:atom, module} -> [{:otp, module}]
      _other -> []
    end
  end

  defp module(operand, :new_handler, known) do
    case RegisterValues.value(operand, known) do
      {:tuple, [handler, _args]} -> module(handler, :handler, known)
      _other -> []
    end
  end

  # The functions that a start function of a child spec runs, when its args name them.
  defp named_functions({module, function, _arity}, args, known) do
    case MFARunners.split(module, function, args, &RegisterValues.value(&1, known)) do
      nil ->
        []

      {named_calls, _other_args} ->
        for {named_module, named_function, named_args, front_args} <- named_calls,
            {:atom, module} <- [RegisterValues.value(named_module, known)],
            {:atom, function} <- [RegisterValues.value(named_function, known)],
            {:list, elements} <- [RegisterValues.value(named_args, known)] do
          {module, function, front_args + length(elements)}
        end
    end
  end

  defp start_function(operand, known) do
    with {:tuple, [module, function, args]} <- RegisterValues.value(operand, known),
         {:atom, module} <- RegisterValues.value(module, known),
         {:atom, function} <- RegisterValues.value(function, known),
         {:list, args} <- RegisterValues.value(args, known) do
      mfa = {module, function, length(args)}
      [mfa | named_functions(mfa, args, known) ++ started_module(mfa, args, known)]
    else
      _unknown -> []
    end
  end

  defp started_module(mfa, args, known) do
    case @callback_module_functions do
      %{^mfa => {index, kind}} ->
        args
        |> Enum.at(index)
        |> module(kind, known)

      _other_functions ->
        []
    end
  end

  # The elements are operands, the tag's one included.
  defp switched_module(tag, elements, known) do
    key = {tag, length(elements)}

    case @switch_tuples do
      %{^key => {index, kind}} ->
        elements
        |> Enum.at(index)
        |> module(kind, known)

      _other_tuples ->
        []
    end
  end

  defp targets(instruction, known)
       when elem(instruction, 0) in @call_opcodes do
    case elem(instruction, 2) do
      {:extfunc, module, function, arity} ->
        args = Enum.map(0..(arity - 1)//1, &{:x, &1})
        started_module({module, function, arity}, args, known)

      _other_function ->
        []
    end
  end

  defp targets({:bif, name, _fail, args, _dst}, _known) when name in @selecting_bifs,
    do: Enum.flat_map(args, &literal_targets/1)

  defp targets(instruction, known) when elem(instruction, 0) in @value_opcodes do
    literal_targets =
      instruction
      |> Tuple.to_list()
      |> Enum.flat_map(&literal_targets/1)

    literal_targets ++ built_child_spec(instruction, known) ++ built_switch(instruction, known)
  end

  defp targets(_instruction, _known), do: []

  defp term_child_spec(%{start: start}), do: start_function({:literal, start}, %{})

  defp term_child_spec({_id, start, restart, _shutdown, _type, _modules})
       when restart in @restarts,
       do: start_function({:literal, start}, %{})

  defp term_child_spec(_term), do: []

  defp term_switch(term) when tuple_size(term) > 0 do
    elements =
      term
      |> Tuple.to_list()
      |> Enum.map(&{:literal, &1})

    term
    |> elem(0)
    |> switched_module(elements, %{})
  end

  defp term_switch(_term), do: []

  # A literal can be an improper list.
  defp term_targets([head | tail]), do: term_targets(head) ++ term_targets(tail)

  defp term_targets(term) when is_tuple(term) do
    nested =
      term
      |> Tuple.to_list()
      |> term_targets()

    term_child_spec(term) ++ term_switch(term) ++ nested
  end

  # The keys and the values are walked on their own, since a pair of them isn't a tuple of the code.
  defp term_targets(term) when is_map(term) do
    term_child_spec(term) ++ term_targets(Map.keys(term)) ++ term_targets(Map.values(term))
  end

  defp term_targets(_term), do: []
end
