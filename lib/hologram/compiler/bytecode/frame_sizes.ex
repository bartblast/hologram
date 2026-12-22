defmodule Hologram.Compiler.Bytecode.FrameSizes do
  @moduledoc false

  # Works out how many y registers the stack frame of a function has at each of its instructions,
  # which is how many of them a pausable call has to save.
  #
  # The instructions don't say it: a call names only the size of the frame it drops, if any, and
  # code after a jump or a raise belongs to whatever jumps there. So the sizes are carried along the
  # control flow, from the function's entry to the instruction that follows and to each label an
  # instruction names, until nothing changes.
  #
  # Two paths can reach a label with different sizes, as erlc shares code that only raises between
  # them: such code never drops the frame. The size is :ambiguous there, up to the next instruction
  # that sets it.

  alias Hologram.Compiler.Bytecode.BeamFile

  # The instructions that never go on to the next one. raw_raise isn't one: it returns when the
  # class it's given isn't a class.
  @ends [
    :apply_last,
    :badmatch,
    :badrecord,
    :call_ext_last,
    :call_ext_only,
    :call_fun2_last,
    :call_fun_last,
    :call_last,
    :call_only,
    :case_end,
    :if_end,
    :jump,
    :loop_rec_end,
    :return,
    :select_tuple_arity,
    :select_val,
    :try_case_end,
    :wait
  ]

  # The functions that always raise. erlang:raise/3 isn't one: it returns badarg when the class or
  # the stacktrace it's given is wrong.
  @raising_mfas [
    {:erlang, :error, 1},
    {:erlang, :error, 2},
    {:erlang, :error, 3},
    {:erlang, :exit, 1},
    {:erlang, :throw, 1}
  ]

  @type size :: non_neg_integer | :ambiguous

  @doc """
  Returns the frame size before each of the given instructions, in their order: the number of y
  registers, 0 without a frame, `:ambiguous` where paths with different sizes meet, and `nil` for an
  instruction that's never reached.

  The instructions are a function's body, with its tail fun calls already folded into
  `call_fun_last` and `call_fun2_last`. Other folded instructions don't change the sizes.
  """
  @spec list([BeamFile.instruction()]) :: [size | nil]
  def list([]), do: []

  def list(instructions) do
    code = List.to_tuple(instructions)

    labels =
      for {{:label, label}, index} <- Enum.with_index(instructions), into: %{}, do: {label, index}

    sizes = visit([{0, 0}], %{}, code, labels)

    Enum.map(0..(tuple_size(code) - 1), &Map.get(sizes, &1))
  end

  # A size only ever goes from none to a number to :ambiguous, so the walk ends.
  defp visit([], sizes, _code, _labels), do: sizes

  defp visit([{index, size} | rest], sizes, code, labels) when index < tuple_size(code) do
    known = Map.get(sizes, index)
    new_size = merge(known, size)

    if new_size == known do
      visit(rest, sizes, code, labels)
    else
      instruction = elem(code, index)

      # A label outside the body is the function's func_info or the {:f, 0} of no label.
      jumps = for label <- targets(instruction), target = labels[label], do: {target, new_size}

      next = if ends?(instruction), do: [], else: [{index + 1, size_after(instruction, new_size)}]

      visit(next ++ jumps ++ rest, Map.put(sizes, index, new_size), code, labels)
    end
  end

  defp visit([_past_end | rest], sizes, code, labels), do: visit(rest, sizes, code, labels)

  defp merge(nil, size), do: size

  defp merge(size, size), do: size

  defp merge(_known, _size), do: :ambiguous

  defp size_after({opcode, size, _live}, _size) when opcode in [:allocate, :allocate_zero],
    do: size

  defp size_after({opcode, size, _heap, _live}, _size)
       when opcode in [:allocate_heap, :allocate_heap_zero],
       do: size

  defp size_after({:deallocate, _n}, _size), do: 0

  # The second operand is how many registers are left, so it holds for an ambiguous size too.
  defp size_after({:trim, _n, remaining}, _size), do: remaining

  defp size_after(_instruction, size), do: size

  defp ends?(instruction) when is_atom(instruction), do: instruction in @ends

  defp ends?({:bif, :raise, _fail, _args, _dst}), do: true

  defp ends?({:call_ext, _arity, {:extfunc, module, name, arity}}),
    do: {module, name, arity} in @raising_mfas

  defp ends?(instruction), do: elem(instruction, 0) in @ends

  # The labels an instruction can go to: every one it names, also in the list of a select. The label
  # of a call_fun2 is the entry of the lambda it calls.
  defp targets({:call_fun2, _tag, _arity, _fun}), do: []

  defp targets({:call_fun2_last, _tag, _arity, _fun}), do: []

  defp targets(instruction) when is_tuple(instruction) do
    instruction
    |> Tuple.to_list()
    |> Enum.flat_map(&operand_targets/1)
  end

  defp targets(_opcode), do: []

  defp operand_targets({:f, label}), do: [label]

  defp operand_targets({:list, operands}), do: Enum.flat_map(operands, &operand_targets/1)

  defp operand_targets(_operand), do: []
end
