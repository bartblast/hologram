defmodule Hologram.Compiler.Bytecode.ErrorInfoFormatters do
  @moduledoc false

  # Finds the formatters a compiled function names in the error_info maps it builds at runtime,
  # like #{cause => X, module => m}, which the client calls to format the message of an error
  # raised with erlang:error/3. A map that's a literal as a whole is found among the function's
  # constants instead (see Hologram.Compiler.Bytecode.Context.constant/2).
  #
  # The scan goes through the instructions in order, keeping what's known of the module and
  # function keys of the map each register holds, until one is put in an {error_info, Map} tuple.
  # An instruction it doesn't know makes it forget everything, and so does a label, which other
  # code can jump to. Forgetting is always safe: at worst a formatter isn't found. erlc usually
  # builds the map and the tuple right before the call. A map built in another function isn't
  # found, as in Hologram.Compiler.CallGraph.

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.RegisterValues

  # The calls that return to the function. They can overwrite each x register, but no y register.
  @call_opcodes [:apply, :call, :call_ext, :call_fun, :call_fun2]

  @formatter_keys [:function, :module]

  @no_writes RegisterValues.no_writes()

  # A map that may have a module and a function of its own, like one the function got as an arg.
  @unknown_map %{function: :unknown, module: :unknown}

  # The tests that hold the register they write among their args.
  @utf_reads [:bs_get_utf8, :bs_get_utf16, :bs_get_utf32]

  @doc """
  Returns the formatters the given instructions of a function of the given module name in the
  error_info maps they build, for the maps whose module and function are known. As in
  `:erlang.error/3`, the module is the given one and the function is `format_error` when the map
  doesn't have them.
  """
  @spec list([BeamFile.instruction()], module) :: [mfa]
  def list(instructions, module) do
    {formatters, _known} = Enum.flat_map_reduce(instructions, %{}, &scan(&1, &2, module))
    formatters
  end

  # The operand the map holds under each formatter key it has.
  defp add_pairs([key, value | rest], map) do
    case key do
      {:atom, atom} when atom in @formatter_keys -> add_pairs(rest, Map.put(map, atom, value))
      {kind, _n} when kind in [:x, :y] -> nil
      {:tr, _register, _type} -> nil
      _other_key -> add_pairs(rest, map)
    end
  end

  defp add_pairs([], map), do: map

  defp forget(known, kind), do: Map.reject(known, &match?({{^kind, _n}, _map}, &1))

  defp formatter(nil, _module), do: []

  defp formatter(map, module) do
    case Map.merge(%{module: {:atom, module}, function: {:atom, :format_error}}, map) do
      %{module: {:atom, format_module}, function: {:atom, format_function}} ->
        [{format_module, format_function, 2}]

      _unknown ->
        []
    end
  end

  # What's known of the map an operand holds, nil when it isn't known to hold one.
  defp map({:literal, %{} = term}, _known) do
    for {key, value} <- Map.take(term, @formatter_keys), into: %{} do
      {key, if(is_atom(value), do: {:atom, value}, else: {:literal, value})}
    end
  end

  defp map({:tr, register, _type}, known), do: map(register, known)

  defp map({kind, _n} = register, known) when kind in [:x, :y], do: known[register]

  defp map(_operand, _known), do: nil

  defp put(known, register, nil), do: Map.delete(known, register)

  defp put(known, register, map), do: Map.put(known, register, map)

  defp scan({opcode, _fail, src, dst, _live, {:list, pairs}}, known, _module)
       when opcode in [:put_map_assoc, :put_map_exact] do
    src_map = map(src, known) || @unknown_map
    {[], put(known, dst, add_pairs(pairs, src_map))}
  end

  defp scan({:move, src, dst}, known, _module), do: {[], put(known, dst, map(src, known))}

  defp scan({:put_tuple2, dst, {:list, elements}}, known, module) do
    formatters =
      case elements do
        [{:atom, :error_info}, operand] ->
          operand
          |> map(known)
          |> formatter(module)

        _other_tuple ->
          []
      end

    {formatters, put(known, dst, nil)}
  end

  defp scan({:put_list, _head, _tail, dst}, known, _module), do: {[], put(known, dst, nil)}

  defp scan({:bif, _name, _fail, _args, dst}, known, _module), do: {[], put(known, dst, nil)}

  defp scan({:gc_bif, _name, _fail, _live, _args, dst}, known, _module),
    do: {[], put(known, dst, nil)}

  # They build the binary or the fun of an option that comes after the map.
  defp scan({:bs_create_bin, _fail, _alloc, _live, _unit, dst, _items}, known, _module),
    do: {[], put(known, dst, nil)}

  defp scan({:make_fun3, _function, _index, _old_uniq, dst, _env}, known, _module),
    do: {[], put(known, dst, nil)}

  # Any other test with a destination has more elements.
  defp scan({:test, name, _fail, _args}, known, _module) when name not in @utf_reads,
    do: {[], known}

  defp scan(instruction, known, _module) when elem(instruction, 0) in @call_opcodes,
    do: {[], forget(known, :x)}

  # They clear or renumber y registers.
  defp scan(instruction, known, _module) when elem(instruction, 0) in [:init_yregs, :trim],
    do: {[], forget(known, :y)}

  defp scan(instruction, known, _module) when elem(instruction, 0) in @no_writes,
    do: {[], known}

  defp scan(_instruction, _known, _module), do: {[], %{}}
end
