defmodule Hologram.Compiler.Bytecode.ModuleInfoCalls do
  @moduledoc false

  # Finds the modules whose info a compiled function asks for without calling their module_info/0,1.
  # A bundle holds a module's info only when it has one of those two functions of the module (see
  # Hologram.Compiler.Bytecode), so such a call counts as a call of the one that gives the same answer:
  #
  #   1. erlang:get_module_info/1,2 with a known module,
  #   2. __info__/1 of an Elixir module with a key it reads from the module's info. A key that isn't
  #      known counts too, since it can be one of those. The other keys are answered by the function
  #      itself. A fun of __info__/1, like &Enum.__info__/1, can get any key, and so can one named in
  #      a call of a function that runs it, like in Task.async(Enum, :__info__, [:md5]), whose args
  #      Hologram.Compiler.Bytecode.NamedTargets doesn't give.
  #
  # The scan goes through the instructions in order, keeping what each register is known to hold (see
  # Hologram.Compiler.Bytecode.RegisterValues). When it forgets a key, the info is in the bundle
  # without need, which only costs size. When it can't tell the module, the call is missed. These rare
  # kinds of calls are left out on purpose, since M.module_info(...) works in their place:
  #
  #   * erlang:get_module_info/1,2 with a module known only per branch, like one matched by several
  #     clauses or by a guard like m in [Enum, List],
  #   * erlang:get_module_info/1,2 passed by name or as a fun,
  #   * __info__/1 passed by name where the bytecode doesn't show the args list.
  #
  # Every Elixir module has __info__/1, which calls erlang:get_module_info/2 for its own module. It
  # isn't scanned, or each bundle that has it would hold the module's info. Neither are
  # module_info/0,1, whose calls would only lead to themselves.

  require Hologram.NativeRecord

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.NamedTargets
  alias Hologram.Compiler.Bytecode.RegisterValues
  alias Hologram.NativeRecord

  # The keys that __info__/1 passes on to erlang:get_module_info/2.
  @info_keys [:attributes, :compile, :md5]

  @unscanned_functions [__info__: 1, module_info: 0, module_info: 1]

  @doc """
  Returns the `module_info/0,1` of each module whose info the given function asks for by a call of
  `:erlang.get_module_info/1,2` or `__info__/1`, a fun of `__info__/1` or a call that names it.
  """
  @spec list(BeamFile.function_info()) :: [mfa]
  def list(%{name: name, arity: arity}) when {name, arity} in @unscanned_functions, do: []

  def list(%{body: instructions}) do
    {calls, _known} =
      Enum.flat_map_reduce(instructions, %{}, fn instruction, known ->
        {calls(instruction, known), RegisterValues.update(known, instruction)}
      end)

    funs = collect_operand(instructions, [])
    any_key_calls = any_key_calls(funs ++ NamedTargets.list(instructions))

    Enum.uniq(calls ++ any_key_calls)
  end

  @doc """
  Returns the functions whose external funs the given term holds, nested ones too, with the
  `module_info/1` of each module whose `__info__/1` is among them, and `:re.import/1` when it holds
  the exported pattern of a regex, which the client imports when the regex runs.
  """
  @spec list_term_calls(term) :: [mfa]
  def list_term_calls(term) do
    funs = collect_term(term, [])

    Enum.uniq(funs ++ any_key_calls(funs))
  end

  @doc """
  Returns whether the given call, one of those a function makes or names, can ask for a module's info.
  """
  @spec module_info_call?(term) :: boolean
  def module_info_call?({:erlang, :get_module_info, arity}) when arity in [1, 2], do: true

  def module_info_call?({_module, :__info__, 1}), do: true

  def module_info_call?(_call), do: false

  defp any_key_calls(mfas) do
    for {module, :__info__, 1} <- mfas, do: {module, :module_info, 1}
  end

  defp calls({opcode, _arity, {:extfunc, module, function, arity}}, known)
       when opcode in [:call_ext, :call_ext_only],
       do: module_info_calls({module, function, arity}, known)

  defp calls({:call_ext_last, _arity, {:extfunc, module, function, arity}, _dealloc}, known),
    do: module_info_calls({module, function, arity}, known)

  defp calls(_instruction, _known), do: []

  # Collects the external funs the operands of the instructions hold.
  defp collect_operand({:literal, term}, funs), do: collect_term(term, funs)

  defp collect_operand(operand, funs) when is_tuple(operand) do
    operand
    |> Tuple.to_list()
    |> collect_operand(funs)
  end

  defp collect_operand(operands, funs) when is_list(operands),
    do: Enum.reduce(operands, funs, &collect_operand/2)

  defp collect_operand(_operand, funs), do: funs

  defp collect_term(term, funs) when is_function(term) do
    info = Function.info(term)
    [{info[:module], info[:name], info[:arity]} | funs]
  end

  # A list may be improper.
  defp collect_term([head | tail], funs), do: collect_term(tail, collect_term(head, funs))

  defp collect_term({:re_exported_pattern, _header, _source, _opts, _code}, funs),
    do: [{:re, :import, 1} | funs]

  defp collect_term(term, funs) when is_tuple(term) do
    term
    |> Tuple.to_list()
    |> collect_term(funs)
  end

  defp collect_term(term, funs) when is_map(term) do
    term
    |> Map.to_list()
    |> collect_term(funs)
  end

  if NativeRecord.supported?() do
    defp collect_term(term, funs) when :erlang.is_record(term) do
      {_module, _name, _exported?, pairs} = NativeRecord.to_parts(term)
      collect_term(pairs, funs)
    end
  end

  defp collect_term(_term, funs), do: funs

  defp module_info_calls({:erlang, :get_module_info, arity}, known) when arity in [1, 2] do
    case RegisterValues.value({:x, 0}, known) do
      {:atom, module} -> [{module, :module_info, arity - 1}]
      _other -> []
    end
  end

  defp module_info_calls({module, :__info__, 1}, known) do
    case RegisterValues.value({:x, 0}, known) do
      nil -> [{module, :module_info, 1}]
      {:atom, key} when key in @info_keys -> [{module, :module_info, 1}]
      _other -> []
    end
  end

  defp module_info_calls(_mfa, _known), do: []
end
