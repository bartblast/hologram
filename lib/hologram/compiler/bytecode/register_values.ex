defmodule Hologram.Compiler.Bytecode.RegisterValues do
  @moduledoc false

  # Follows what each register is known to hold while a scan goes through a function's instructions in
  # order: an atom, a list built with all its elements or a tuple of at most three elements. An
  # instruction it doesn't know makes it forget everything, and so does a call, even what the y
  # registers keep across it, and a label, which other code can jump to. Forgetting is always safe: at
  # worst a scan misses something.

  alias Hologram.Compiler.Bytecode.BeamFile

  # The size of the largest tuple a scan reads from a register: the start function of a child spec.
  @max_tuple_size 3

  # The instructions that write no register.
  @no_writes [
    :allocate,
    :allocate_heap,
    :allocate_heap_zero,
    :allocate_zero,
    :deallocate,
    :debug_line,
    :executable_line,
    :line,
    :recv_marker_bind,
    :recv_marker_clear,
    :recv_marker_use,
    :test_heap
  ]

  # The tests that hold the register they write among their args.
  @utf_reads [:bs_get_utf8, :bs_get_utf16, :bs_get_utf32]

  # What the registers are known to hold. A register that isn't there can hold anything.
  @type t :: %{{:x | :y, non_neg_integer} => value}

  # The elements of a list or a tuple are operands for value/2, :unknown for one that can be anything.
  @type value :: {:atom, atom} | {:list, [term]} | {:tuple, [term]}

  @doc """
  Returns the names of the instructions that write no register, for the scans that keep what each
  register holds.
  """
  @spec no_writes() :: [atom]
  def no_writes, do: @no_writes

  @doc """
  Returns what the registers are known to hold after the given instruction, given what they are known
  to hold before it.
  """
  @spec update(t, BeamFile.instruction()) :: t
  def update(known, instruction)

  def update(known, {:move, src, dst}), do: put(known, dst, value(src, known))

  def update(known, {:swap, left, right}) do
    known
    |> put(left, known[right])
    |> put(right, known[left])
  end

  def update(known, {:put_list, head, tail, dst}) do
    new_value =
      case value(tail, known) do
        {:list, elements} -> {:list, [element(head, known) | elements]}
        _other -> nil
      end

    put(known, dst, new_value)
  end

  def update(known, {:put_tuple2, dst, {:list, elements}})
      when length(elements) <= @max_tuple_size do
    put(known, dst, {:tuple, Enum.map(elements, &element(&1, known))})
  end

  def update(known, {:put_tuple2, dst, _elements}), do: put(known, dst, nil)

  def update(known, {opcode, _fail, _src, dst, _live, _pairs})
      when opcode in [:put_map_assoc, :put_map_exact],
      do: put(known, dst, nil)

  # They write only the new record. erlc lets an update_record change its source in place only when no
  # code reads the source afterwards, so what the other registers hold stays the same.
  def update(known, {opcode, _fail_or_hint, _id_or_size, _src, dst, _fields_values})
      when opcode in [:put_record, :update_record],
      do: put(known, dst, nil)

  # They compute what goes in a list, a tuple or a map next to the known values.
  def update(known, {:bif, _name, _fail, _args, dst}), do: put(known, dst, nil)

  def update(known, {:gc_bif, _name, _fail, _live, _args, dst}), do: put(known, dst, nil)

  # They read another arg of the call, like the node, out of a tuple, a list or a map, and can come
  # after a value is built.
  def update(known, {:get_tuple_element, _src, _index, dst}), do: put(known, dst, nil)

  def update(known, {opcode, _src, dst}) when opcode in [:get_hd, :get_tl],
    do: put(known, dst, nil)

  def update(known, {:get_list, _src, head, tail}), do: Map.drop(known, [head, tail])

  def update(known, {:get_map_elements, _fail, _src, {:list, keys_dsts}}) do
    dsts =
      keys_dsts
      |> Enum.drop(1)
      |> Enum.take_every(2)

    Map.drop(known, dsts)
  end

  def update(known, {:make_fun3, _function, _index, _old_uniq, dst, _env}),
    do: put(known, dst, nil)

  # erlc leaves out the move of a value the register was just matched with. The code after the test
  # runs only when it succeeded.
  def update(known, {:test, :is_eq_exact, _fail, [left, right]}),
    do: put_matched(known, left, value(right, known))

  def update(known, {:test, :is_nil, _fail, [operand]}),
    do: put_matched(known, operand, {:list, []})

  # Any other test with a destination has more elements.
  def update(known, {:test, name, _fail, _args}) when name not in @utf_reads, do: known

  # They write the y register that marks the block, and can come after a value is built.
  def update(known, {opcode, dst, _fail}) when opcode in [:catch, :try], do: put(known, dst, nil)

  # They clear or renumber y registers, and can come between a value and the call that takes it.
  def update(known, instruction) when elem(instruction, 0) in [:init_yregs, :trim],
    do: Map.reject(known, &match?({{:y, _n}, _value}, &1))

  def update(known, instruction) when elem(instruction, 0) in @no_writes, do: known

  def update(_known, _instruction), do: %{}

  @doc """
  Returns what an operand, or an element of a list or a tuple value, is known to hold, nil when it isn't.
  """
  @spec value(term, t) :: value | nil
  def value(operand, known)

  def value({:atom, _atom} = value, _known), do: value

  def value(nil, _known), do: {:list, []}

  def value({:literal, term}, _known) when is_atom(term), do: {:atom, term}

  def value({:literal, term}, _known) when is_list(term) do
    if List.improper?(term), do: nil, else: {:list, Enum.map(term, &{:literal, &1})}
  end

  def value({:literal, term}, _known)
      when is_tuple(term) and tuple_size(term) <= @max_tuple_size do
    elements =
      term
      |> Tuple.to_list()
      |> Enum.map(&{:literal, &1})

    {:tuple, elements}
  end

  def value({:list, _elements} = value, _known), do: value

  def value({:tuple, _elements} = value, _known), do: value

  def value({:tr, register, _type}, known), do: value(register, known)

  def value({kind, _n} = register, known) when kind in [:x, :y], do: known[register]

  def value(_operand, _known), do: nil

  defp element(operand, known), do: value(operand, known) || :unknown

  defp put(known, register, nil), do: Map.delete(known, register)

  defp put(known, register, value), do: Map.put(known, register, value)

  # A test writes no register, so one matched with an unknown value keeps what's known.
  defp put_matched(known, _operand, nil), do: known

  defp put_matched(known, {:tr, register, _type}, value), do: put(known, register, value)

  defp put_matched(known, register, value), do: put(known, register, value)
end
