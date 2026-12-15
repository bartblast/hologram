defmodule Hologram.Compiler.Bytecode.Instructions.Collections do
  @moduledoc false

  # Tuples, lists and maps (#2280).

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Context

  @doc """
  Returns the instruction keys this family encodes.
  """
  @spec instructions() :: [atom | {atom, atom}]
  def instructions do
    [
      :put_tuple2,
      :get_tuple_element,
      :set_tuple_element,
      :update_record,
      :put_list,
      :get_list,
      :get_hd,
      :get_tl,
      {:test, :is_record}
    ]
  end

  @doc """
  Returns the JS of the given instruction.
  """
  @spec encode(BeamFile.instruction(), Context.t()) :: {iodata, Context.t()}
  def encode(instruction, context)

  def encode({:put_tuple2, dst, {:list, elems}}, context) do
    {elems, elems_context} = operands(context, elems)
    {dst, new_context} = Context.operand(elems_context, dst)
    {"#{dst} = Type.tuple([#{Enum.join(elems, ", ")}]);", new_context}
  end

  # The index is 0-based. The validator guarantees a tuple big enough.
  def encode({:get_tuple_element, src, index, dst}, context) do
    {[src, dst], new_context} = operands(context, [src, dst])
    {"#{dst} = Type.tupleGet(#{src}, #{index});", new_context}
  end

  # Follows a setelement/3 call whose fresh result no other register holds, which the BEAM then
  # changes in place. A new tuple in the register gives the same result without changing a term.
  # The index is 0-based.
  def encode({:set_tuple_element, value, tuple, index}, context) do
    {[value, tuple], new_context} = operands(context, [value, tuple])

    {"{const t = Type.tupleToArray(#{tuple}).slice(); t[#{index}] = #{value}; " <>
       "#{tuple} = Type.tuple(t);}", new_context}
  end

  # The hint (copy, reuse or inplace) is ignored, since no term is changed in place. The indexes
  # are 1-based. slice/0 copies, as tupleToArray/1 may return the tuple's own storage.
  def encode({:update_record, _hint, _size, src, dst, {:list, updates}}, context) do
    {src, src_context} = Context.operand(context, src)

    {sets, sets_context} =
      updates
      |> Enum.chunk_every(2)
      |> Enum.map_reduce(src_context, fn [index, value], acc ->
        {value, new_acc} = Context.operand(acc, value)
        {"t[#{index - 1}] = #{value}; ", new_acc}
      end)

    {dst, new_context} = Context.operand(sets_context, dst)

    {["{const t = Type.tupleToArray(", src, ").slice(); ", sets, dst, " = Type.tuple(t);}"],
     new_context}
  end

  # A tail that isn't a list makes an improper list.
  def encode({:put_list, head, tail, dst}, context) do
    {[head, tail, dst], new_context} = operands(context, [head, tail, dst])
    {"#{dst} = Type.cons(#{head}, #{tail});", new_context}
  end

  # The validator guarantees a nonempty list. The source is kept in l, since head may be the
  # source register.
  def encode({:get_list, src, head, tail}, context) do
    {[src, head, tail], new_context} = operands(context, [src, head, tail])

    {"{const l = #{src}; #{head} = Type.listHead(l); #{tail} = Type.listTail(l);}", new_context}
  end

  # The validator guarantees a nonempty list.
  def encode({:get_hd, src, dst}, context) do
    {[src, dst], new_context} = operands(context, [src, dst])
    {"#{dst} = Type.listHead(#{src});", new_context}
  end

  # The validator guarantees a nonempty list.
  def encode({:get_tl, src, dst}, context) do
    {[src, dst], new_context} = operands(context, [src, dst])
    {"#{dst} = Type.listTail(#{src});", new_context}
  end

  # OTP 29's is_any_native_record and is_native_record tests. The client has no native record
  # type yet, so no term there is one and the test always fails (#2406).
  def encode({:test, :is_record, {:f, label}, _src}, context), do: Context.jump(context, label)

  def encode({:test, :is_record, {:f, label}, _src, _module, _name}, context),
    do: Context.jump(context, label)

  defp operands(context, operands),
    do: Enum.map_reduce(operands, context, &Context.operand(&2, &1))
end
