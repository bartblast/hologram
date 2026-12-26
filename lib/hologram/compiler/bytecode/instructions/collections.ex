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
      :put_map_assoc,
      :put_map_exact,
      :get_map_elements,
      {:test, :has_map_fields}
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

  # The validator allows it only on the fresh tuple a setelement/3 call just returned, which may
  # since have been moved to other registers. The BEAM changes that tuple in place, so every
  # register holding it sees the update, and so does the JS. The index is 0-based.
  def encode({:set_tuple_element, value, tuple, index}, context) do
    {[value, tuple], new_context} = operands(context, [value, tuple])
    {"Type.tupleSetInPlace(#{tuple}, #{index}, #{value});", new_context}
  end

  # The hint (copy, reuse or inplace) is ignored, since no term is changed in place. The indexes
  # are 1-based. slice/0 copies, as tupleToArray/1 returns the tuple itself.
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

  # The validator guarantees a map source, as the compiler tests for one first, and a fail label
  # of 0, as the update can't fail.
  def encode({:put_map_assoc, {:f, 0}, src, dst, _live, {:list, pairs}}, context) do
    {src, src_context} = Context.operand(context, src)
    {update, update_context} = map_update(src_context, src, pairs)
    {dst, new_context} = Context.operand(update_context, dst)
    {"#{dst} = #{update};", new_context}
  end

  # The validator guarantees a map source. The BEAM reports the first missing key in the map's
  # internal key order, so the keys are checked in that order, not in the instruction's. It matches
  # the BEAM for all keys but atoms and terms with atoms: the BEAM orders atoms by their numbers,
  # which the client can't know, so they're ordered by name.
  def encode({:put_map_exact, fail, src, dst, _live, {:list, pairs}}, context) do
    {src, src_context} = Context.operand(context, src)

    {checks, checks_context} =
      pairs
      |> Enum.take_every(2)
      |> sort_keys()
      |> Enum.map_reduce(src_context, fn key, acc ->
        {key, key_acc} = Context.operand(acc, key)
        {miss, new_acc} = missing_key(key_acc, fail, key)
        {["if (!Type.mapHas(#{src}, #{key})) ", miss, "\n"], new_acc}
      end)

    {update, update_context} = map_update(checks_context, src, pairs)
    {dst, new_context} = Context.operand(update_context, dst)
    {[checks, "#{dst} = #{update};"], new_context}
  end

  # The validator guarantees a map source. All values are read before any destination is
  # written, since a destination may be the source register. mapGet/2 keys by exact term, so 1
  # and 1.0 differ, as on the BEAM.
  def encode({:get_map_elements, {:f, label}, src, {:list, keys_dsts}}, context) do
    {src, src_context} = Context.operand(context, src)

    {reads, reads_context} =
      keys_dsts
      |> Enum.chunk_every(2)
      |> Enum.with_index()
      |> Enum.map_reduce(src_context, fn {[key, _dst], i}, acc ->
        {key, key_acc} = Context.operand(acc, key)
        {jump, new_acc} = Context.jump(key_acc, label)

        {"const v#{i} = Type.mapGet(#{src}, #{key});\nif (v#{i} === undefined) #{jump}\n",
         new_acc}
      end)

    {writes, new_context} =
      keys_dsts
      |> Enum.chunk_every(2)
      |> Enum.with_index()
      |> Enum.map_reduce(reads_context, fn {[_key, dst], i}, acc ->
        {dst, new_acc} = Context.operand(acc, dst)
        {"#{dst} = v#{i};\n", new_acc}
      end)

    {["{\n", reads, writes, "}"], new_context}
  end

  # The validator guarantees a map source.
  def encode({:test, :has_map_fields, {:f, label}, src, {:list, keys}}, context) do
    {src, src_context} = Context.operand(context, src)

    {checks, checks_context} =
      Enum.map_reduce(keys, src_context, fn key, acc ->
        {key, new_acc} = Context.operand(acc, key)
        {"Type.mapHas(#{src}, #{key})", new_acc}
      end)

    {jump, new_context} = Context.jump(checks_context, label)

    condition =
      case checks do
        [check] -> "!#{check}"
        checks -> "!(#{Enum.join(checks, " && ")})"
      end

    {"if (#{condition}) #{jump}", new_context}
  end

  defp literal?(nil), do: true

  defp literal?({kind, _value}), do: kind in [:atom, :integer, :float, :literal]

  defp literal?(_operand), do: false

  defp literal_value(nil), do: []

  defp literal_value({_kind, value}), do: value

  # One pair is put directly. More are merged in one copy instead of one per key. Keys come
  # sorted and distinct from the compiler.
  defp map_update(context, src, [key, value]) do
    {[key, value], new_context} = operands(context, [key, value])
    {"Type.mapPut(#{src}, #{key}, #{value})", new_context}
  end

  defp map_update(context, src, pairs) do
    {entries, new_context} =
      pairs
      |> Enum.chunk_every(2)
      |> Enum.map_reduce(context, fn pair, acc ->
        {[key, value], new_acc} = operands(acc, pair)
        {"[#{key}, #{value}]", new_acc}
      end)

    {"Type.mapMerge(#{src}, Type.map([#{Enum.join(entries, ", ")}]))", new_context}
  end

  # error/1 always throws, so nothing follows the raise. It's called from the function itself, so
  # the error is attributed to it, as on the BEAM.
  defp missing_key(context, {:f, 0}, key) do
    {badkey, badkey_context} = Context.constant(context, :badkey)

    {[
       "{\n",
       Context.location_js(context),
       ~s/Erlang["error\/1"](Type.tuple([#{badkey}, #{key}]));\n}/
     ], Context.put_call(badkey_context, {:erlang, :error, 1})}
  end

  defp missing_key(context, {:f, label}, _key), do: Context.jump(context, label)

  defp operands(context, operands),
    do: Enum.map_reduce(operands, context, &Context.operand(&2, &1))

  # Sorts literal keys the way the BEAM's loader does, by exact term order, which puts integers
  # before floats. Compiled code has a register key only alone in its instruction, so keys with a
  # register among them, which only a hand-built instruction has, keep their order.
  defp sort_keys(keys) do
    if Enum.all?(keys, &literal?/1) do
      Enum.sort(keys, &(:erts_internal.cmp_term(literal_value(&1), literal_value(&2)) <= 0))
    else
      keys
    end
  end
end
