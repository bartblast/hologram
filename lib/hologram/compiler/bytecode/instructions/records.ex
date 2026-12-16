defmodule Hologram.Compiler.Bytecode.Instructions.Records do
  @moduledoc false

  # Native records (#2416).
  #
  # Module and record names reach the runtime as atom texts (JS strings), the keys
  # Interpreter.defineNativeRecord registers records under.

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Context
  alias Hologram.Compiler.Encoder

  @doc """
  Returns the instruction keys this family encodes.
  """
  @spec instructions() :: [atom | {atom, atom}]
  def instructions do
    [
      {:test, :is_record},
      {:test, :is_record_accessible},
      {:test, :get_record_field},
      :get_record_elements
    ]
  end

  @doc """
  Returns the JS of the given instruction.
  """
  @spec encode(BeamFile.instruction(), Context.t()) :: {iodata, Context.t()}
  def encode(instruction, context)

  # is_any_native_record: any native record passes.
  def encode({:test, :is_record, {:f, label}, src}, context) do
    {src, src_context} = Context.operand(context, src)
    {jump, new_context} = Context.jump(src_context, label)
    {"if (!Type.isNativeRecord(#{src})) #{jump}", new_context}
  end

  # is_native_record: a record with the given module and name passes, exported or not.
  def encode({:test, :is_record, {:f, label}, src, {:atom, module}, {:atom, name}}, context) do
    {src, src_context} = Context.operand(context, src)
    {jump, new_context} = Context.jump(src_context, label)

    {"if (!Interpreter.isNativeRecordOf(#{src}, #{string(module)}, #{string(name)})) #{jump}",
     new_context}
  end

  # external: an exported record passes. auto_local: so does a record of the current module.
  def encode({:test, :is_record_accessible, {:f, label}, src, {:atom, access}}, context) do
    {src, src_context} = Context.operand(context, src)
    {jump, new_context} = Context.jump(src_context, label)

    module =
      case access do
        :external -> "null"
        :auto_local -> string(context.module)
      end

    {"if (!Interpreter.isNativeRecordAccessible(#{src}, #{module})) #{jump}", new_context}
  end

  # Reads one field. Fail 0 (a body read) raises badrecord or badfield from the function's own
  # frame. A fail label (a guard read) jumps on any failure. The value is read before the
  # destination is written, since the destination may be the source register.
  def encode({:test, :get_record_field, {:f, label}, src, id, {:atom, field}, dst}, context) do
    {src, src_context} = Context.operand(context, src)
    {dst, dst_context} = Context.operand(src_context, dst)
    {module, name} = record_id(id)
    args = "#{src}, #{module}, #{name}, #{string(field)}"

    case label do
      0 ->
        {[
           Context.location_js(context),
           "#{dst} = Interpreter.getNativeRecordField(#{args}, true);"
         ], dst_context}

      _label ->
        {jump, new_context} = Context.jump(dst_context, label)

        {"{\nconst v = Interpreter.getNativeRecordField(#{args}, false);\n" <>
           "if (v === undefined) #{jump}\n#{dst} = v;\n}", new_context}
    end
  end

  # Jumps unless the source is a record holding every field. The validator guarantees a fail
  # label. All values are read before any destination is written, since a destination may be the
  # source register.
  def encode({:get_record_elements, {:f, label}, src, {:list, fields_dsts}}, context) do
    {src, src_context} = Context.operand(context, src)
    {check_jump, check_context} = Context.jump(src_context, label)

    {reads, reads_context} =
      fields_dsts
      |> Enum.chunk_every(2)
      |> Enum.with_index()
      |> Enum.map_reduce(check_context, fn {[{:atom, field}, _dst], i}, acc ->
        {jump, new_acc} = Context.jump(acc, label)

        {"const v#{i} = Type.nativeRecordGet(#{src}, #{string(field)});\n" <>
           "if (v#{i} === undefined) #{jump}\n", new_acc}
      end)

    {writes, new_context} =
      fields_dsts
      |> Enum.chunk_every(2)
      |> Enum.with_index()
      |> Enum.map_reduce(reads_context, fn {[_field, dst], i}, acc ->
        {dst, new_acc} = Context.operand(acc, dst)
        {"#{dst} = v#{i};\n", new_acc}
      end)

    {["{\n", "if (!Type.isNativeRecord(#{src})) #{check_jump}\n", reads, writes, "}"],
     new_context}
  end

  # The module and name args of a field read: an external id checks both, a local one only the
  # name, the anonymous one neither.
  defp record_id({:literal, {module, name}}), do: {string(module), string(name)}
  defp record_id({:atom, :_}), do: {"null", "null"}
  defp record_id({:atom, name}), do: {"null", string(name)}

  defp string(atom) do
    atom
    |> Atom.to_string()
    |> Encoder.encode_as_string()
  end
end
