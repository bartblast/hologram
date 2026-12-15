defmodule Hologram.Compiler.Bytecode.Instructions.Binaries do
  @moduledoc false

  # Binary construction (#2281).

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Context

  @doc """
  Returns the instruction keys this family encodes.
  """
  @spec instructions() :: [atom | {atom, atom}]
  def instructions, do: [:bs_create_bin, :bs_init_writable]

  @doc """
  Returns the JS of the given instruction.
  """
  @spec encode(BeamFile.instruction(), Context.t()) :: {iodata, Context.t()}
  def encode(instruction, context)

  # Terms are never mutated, so the writable binary is a plain empty one: the bs_create_bin that
  # appends to it builds a new bitstring.
  def encode(:bs_init_writable, context) do
    {x0, new_context} = Context.register(context, {:x, 0})
    {~s/#{x0} = Type.bitstring("");/, new_context}
  end

  # The segments come flat, 6 items each. The allocation, the live count and the instruction's
  # unit only matter to the BEAM's memory management.
  def encode({:bs_create_bin, fail, _alloc, _live, _unit, dst, {:list, items}}, context) do
    {segments, segments_context} =
      items
      |> Enum.chunk_every(6)
      |> Enum.map_reduce(context, &segment(&2, &1))

    {dst, dst_context} = Context.operand(segments_context, dst)
    build = "#{dst} = Bitstring.build([#{Enum.join(segments, ", ")}]);"

    construction(dst_context, fail, build)
  end

  defp construction(context, {:f, 0}, build), do: {[Context.location_js(context), build], context}

  # A boxed error means the guard failed, a too-large segment's system_limit included. Any other
  # JS error keeps propagating: a bug, or segments that each fit but together need more memory
  # than the browser allocates. Nothing escapes, so no location is written.
  defp construction(context, {:f, label}, build) do
    {jump, new_context} = Context.jump(context, label)

    {"try { #{build} } catch (error) { " <>
       "if (!(error instanceof HologramBoxedError)) throw error; #{jump} }", new_context}
  end

  # A string segment holds a binary constant, which Bitstring.build/1 takes whole.
  defp segment(context, [{:atom, :string}, index, unit, flags, {:string, bin}, _size]) do
    {value, new_context} = Context.constant(context, bin)
    {segment_js("string", index, unit, flags, value, "null"), new_context}
  end

  # Bitstring.build/1 copies an append segment into a new bitstring instead of growing it in place
  # as the BEAM may (#2432).
  defp segment(context, [{:atom, type}, index, unit, flags, src, size]) do
    {value, value_context} = Context.operand(context, src)
    {size, new_context} = size(value_context, size)
    {segment_js(build_type(type), index, unit, flags, value, size), new_context}
  end

  defp build_type(type) when type in [:append, :private_append], do: "append"
  defp build_type(type), do: Atom.to_string(type)

  # A binary or append segment taking the whole value has size all, a utf segment undefined.
  defp size(context, {:atom, all}) when all in [:all, :undefined], do: {"null", context}
  defp size(context, size), do: Context.operand(context, size)

  defp segment_js(type, index, unit, flags, value, size),
    do: ~s/["#{type}", #{index}, #{unit}, #{little?(flags)}, #{value}, #{size}]/

  # Native order is little-endian on every machine Hologram runs on.
  defp little?(nil), do: false
  defp little?({:literal, flags}), do: :little in flags or :native in flags
end
