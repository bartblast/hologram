defmodule Hologram.Compiler.Bytecode.OptionCalls do
  @moduledoc false

  # Finds the signs that a compiled function can need the code only some option values need (see
  # Hologram.Compiler.FixedOptions): its calls of guarded functions, the funs of them it holds or
  # makes, and the modules and the options of the rules it names.
  #
  # The scan goes through the instructions in order, keeping which registers are known to hold a term
  # written in the code, or a list or a tuple built at run time, whose elements can be unknown. An
  # instruction it doesn't know makes it forget everything, and so does a label, which other code can
  # jump to. Forgetting an arg is safe, since a call with an unknown arg counts as one that needs all
  # the code.
  #
  # Forgetting the name of a function called by its name isn't safe that way, and erlc leaves out the
  # move of a name a register was just matched with. So a call whose function name isn't known is
  # checked with every atom the function's code holds, and the code of the functions erlc made out of
  # it, like its funs, which get values from each other.
  #
  # The one call whose result it follows is a protocol's impl_for!/1, which returns the implementation
  # that the protocol's functions then call by name.

  require Hologram.NativeRecord

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.RegisterValues
  alias Hologram.Compiler.FixedOptions
  alias Hologram.NativeRecord

  @external_calls [:call_ext, :call_ext_last, :call_ext_only]

  @local_calls [:call, :call_last, :call_only]

  @no_writes RegisterValues.no_writes()

  # The tests that hold the register they write among their args.
  @writing_tests [:bs_get_utf8, :bs_get_utf16, :bs_get_utf32, :bs_start_match2]

  @doc """
  Returns the signs of each of the given functions of the given module, for the functions that have
  any. The functions must be all the functions of the module.
  """
  @spec list([BeamFile.function_info()], module) :: %{{atom, arity} => [FixedOptions.sign()]}
  def list(functions, module) do
    # The protocol whose functions these are, or nil.
    protocol =
      if Enum.any?(functions, &match?(%{name: :__protocol__, arity: 1}, &1)), do: module

    functions
    |> Enum.group_by(&FixedOptions.source_function(&1.name, &1.arity))
    |> Enum.flat_map(fn {_source, group} -> group_signs(group, module, protocol) end)
    |> Map.new()
  end

  @doc """
  Returns the signs of the given function for the given funs it can give, which can get any args.
  """
  @spec list_fun_signs([mfa], mfa) :: [FixedOptions.sign()]
  def list_fun_signs(funs, from), do: Enum.flat_map(funs, &fun_signs(&1, from))

  defp args(known, arity), do: Enum.map(0..(arity - 1)//1, &value({:x, &1}, known))

  defp collect_literal(term, {atoms, funs}) when is_atom(term),
    do: {MapSet.put(atoms, term), funs}

  defp collect_literal(term, {atoms, funs}) when is_function(term) do
    info = Function.info(term)
    {atoms, [{info[:module], info[:name], info[:arity]} | funs]}
  end

  # A list may be improper.
  defp collect_literal([head | tail], acc),
    do: collect_literal(tail, collect_literal(head, acc))

  defp collect_literal(term, acc) when is_tuple(term) do
    term
    |> Tuple.to_list()
    |> collect_literal(acc)
  end

  defp collect_literal(term, acc) when is_map(term) do
    term
    |> Map.to_list()
    |> collect_literal(acc)
  end

  if NativeRecord.supported?() do
    defp collect_literal(term, acc) when :erlang.is_record(term) do
      {_module, _name, _exported?, pairs} = NativeRecord.to_parts(term)
      collect_literal(pairs, acc)
    end
  end

  defp collect_literal(_term, acc), do: acc

  # Collects the atoms and the external funs the operands of an instruction hold.
  defp collect_terms({:make_fun3, mfa, _index, _old_uniq, _dst, _env}, {atoms, funs}),
    do: {atoms, [mfa | funs]}

  defp collect_terms({:atom, atom}, {atoms, funs}) when is_atom(atom),
    do: {MapSet.put(atoms, atom), funs}

  defp collect_terms({:literal, term}, acc), do: collect_literal(term, acc)

  # The type erlc knows a register to have.
  defp collect_terms({:tr, _register, _type}, acc), do: acc

  defp collect_terms({:line, _location}, acc), do: acc

  defp collect_terms(operand, acc) when is_tuple(operand) do
    operand
    |> Tuple.to_list()
    |> Enum.reduce(acc, &collect_terms/2)
  end

  defp collect_terms(operand, acc) when is_list(operand),
    do: Enum.reduce(operand, acc, &collect_terms/2)

  defp collect_terms(_operand, acc), do: acc

  defp forget(known, kind), do: Map.reject(known, &match?({{^kind, _n}, _term}, &1))

  # A fun can get any args.
  defp fun_signs({module, function, arity}, from) do
    args = List.duplicate(:unknown, arity)
    FixedOptions.call_signs(from, {:fixed, module}, {:fixed, function}, args)
  end

  # atoms are the ones an unknown function name can be, own_atoms and funs the function's terms.
  defp function_signs(function, {own_atoms, funs}, atoms, module, protocol) do
    from = {module, function.name, function.arity}

    atom_signs = Enum.flat_map(own_atoms, &FixedOptions.atom_signs(from, &1))
    fun_signs = list_fun_signs(funs, from)

    {call_signs, _known} =
      Enum.flat_map_reduce(function.body, %{}, fn instruction, known ->
        {signs(instruction, known, atoms, from), track(instruction, known, protocol)}
      end)

    Enum.uniq(atom_signs ++ fun_signs ++ call_signs)
  end

  # The signs of the functions whose code is written in one function.
  defp group_signs(group, module, protocol) do
    functions_with_terms = Enum.map(group, &{&1, terms(&1)})

    atoms =
      for {_function, {atoms, _funs}} <- functions_with_terms,
          atom <- atoms,
          into: MapSet.new() do
        atom
      end

    for {function, terms} <- functions_with_terms,
        signs = function_signs(function, terms, atoms, module, protocol),
        signs != [],
        do: {{function.name, function.arity}, signs}
  end

  # A list with the given head and tail, unknown when the tail isn't known to be a proper list.
  defp list_value(head, {:list, items}), do: {:list, [head | items]}

  defp list_value(head, {:fixed, tail}) when is_list(tail) do
    case {List.improper?(tail), head} do
      {true, _head} -> :unknown
      {false, {:fixed, term}} -> {:fixed, [term | tail]}
      {false, _head} -> {:list, [head | Enum.map(tail, &{:fixed, &1})]}
    end
  end

  defp list_value(_head, _tail), do: :unknown

  defp put(known, dst, :unknown), do: Map.delete(known, dst)

  defp put(known, dst, value), do: Map.put(known, dst, value)

  defp register({:tr, register, _type}), do: register

  defp register({kind, _n} = register) when kind in [:x, :y], do: register

  defp register(_operand), do: nil

  # The args of an apply instruction are in the first registers, then come the module and the
  # function.
  defp signs({:apply, arity}, known, atoms, from) do
    FixedOptions.named_call_signs(
      from,
      {value({:x, arity}, known), value({:x, arity + 1}, known), args(known, arity)},
      atoms
    )
  end

  defp signs({:apply_last, arity, _dealloc}, known, atoms, from),
    do: signs({:apply, arity}, known, atoms, from)

  defp signs(instruction, known, atoms, from)
       when elem(instruction, 0) in @external_calls do
    {:extfunc, module, function, arity} = elem(instruction, 2)
    args = args(known, arity)

    case FixedOptions.split_named({module, function, arity}, args) do
      nil ->
        FixedOptions.call_signs(from, {:fixed, module}, {:fixed, function}, args)

      named_calls ->
        Enum.flat_map(named_calls, &FixedOptions.named_call_signs(from, &1, atoms))
    end
  end

  defp signs(instruction, known, _atoms, from) when elem(instruction, 0) in @local_calls do
    {module, function, arity} = elem(instruction, 2)
    FixedOptions.call_signs(from, {:fixed, module}, {:fixed, function}, args(known, arity))
  end

  defp signs(_instruction, _known, _atoms, _from), do: []

  # The atoms and the external funs the code of a function holds.
  defp terms(function), do: Enum.reduce(function.body, {MapSet.new(), []}, &collect_terms/2)

  # What the registers are known to hold after an instruction of a function of the given protocol, or
  # of a module that isn't one.
  defp track({:call, 1, {protocol, :impl_for!, 1}}, _known, protocol),
    do: %{{:x, 0} => :implementation}

  defp track(instruction, known, _protocol), do: track(instruction, known)

  defp track({:move, src, dst}, known), do: put(known, dst, value(src, known))

  # erlc leaves out the move of a value the register was just matched with. The code after the test
  # runs only when it succeeded.
  defp track({:test, :is_eq_exact, _fail, [left, right]}, known) do
    case {register(left), value(right, known)} do
      {nil, _value} -> known
      {_register, :unknown} -> known
      {register, value} -> put(known, register, value)
    end
  end

  # The other tests that write a register have more elements.
  defp track({:test, name, _fail, _args}, known) when name not in @writing_tests, do: known

  defp track({:put_list, head, tail, dst}, known),
    do: put(known, dst, list_value(value(head, known), value(tail, known)))

  defp track({:put_tuple2, dst, {:list, elements}}, known) do
    values = Enum.map(elements, &value(&1, known))
    put(known, dst, tuple_value(values))
  end

  defp track({:get_tuple_element, _src, _index, dst}, known), do: Map.delete(known, dst)

  defp track({:bif, _name, _fail, _args, dst}, known), do: Map.delete(known, dst)

  defp track({:gc_bif, _name, _fail, _live, _args, dst}, known), do: Map.delete(known, dst)

  defp track({opcode, _fail, _src, dst, _live, _pairs}, known)
       when opcode in [:put_map_assoc, :put_map_exact],
       do: Map.delete(known, dst)

  defp track({:bs_create_bin, _fail, _alloc, _live, _unit, dst, _items}, known),
    do: Map.delete(known, dst)

  defp track({:make_fun3, _mfa, _index, _old_uniq, dst, _env}, known), do: Map.delete(known, dst)

  # They write the y register that marks the block.
  defp track({opcode, dst, _fail}, known) when opcode in [:catch, :try],
    do: Map.delete(known, dst)

  # They clear or renumber y registers.
  defp track(instruction, known) when elem(instruction, 0) in [:init_yregs, :trim],
    do: forget(known, :y)

  defp track(instruction, known) when elem(instruction, 0) in @no_writes, do: known

  defp track(_instruction, _known), do: %{}

  defp tuple_value(values) do
    if Enum.all?(values, &match?({:fixed, _term}, &1)) do
      terms = Enum.map(values, fn {:fixed, term} -> term end)
      {:fixed, List.to_tuple(terms)}
    else
      {:tuple, values}
    end
  end

  # What an operand is known to hold.
  defp value({kind, term}, _known) when kind in [:atom, :integer, :literal], do: {:fixed, term}

  defp value(nil, _known), do: {:fixed, []}

  defp value({:tr, register, _type}, known), do: value(register, known)

  defp value(register, known) do
    case known do
      %{^register => value} -> value
      _unknown -> :unknown
    end
  end
end
