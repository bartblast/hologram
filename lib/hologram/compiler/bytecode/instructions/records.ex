defmodule Hologram.Compiler.Bytecode.Instructions.Records do
  @moduledoc false

  # Native records (#2416).
  #
  # Module and record names reach the runtime as atom texts (JS strings), the keys
  # Interpreter.defineNativeRecord registers records under. The current module's name is the output's
  # constant m.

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
      :get_record_elements,
      :put_record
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
    {jump, jump_context} = Context.jump(src_context, label)

    {"if (!Interpreter.isNativeRecordOf(#{src}, #{string(module)}, #{string(name)})) #{jump}",
     Context.put_call(jump_context, {:records, module})}
  end

  # external: an exported record passes. auto_local: so does a record of the current module.
  def encode({:test, :is_record_accessible, {:f, label}, src, {:atom, access}}, context) do
    {src, src_context} = Context.operand(context, src)
    {jump, new_context} = Context.jump(src_context, label)

    module =
      case access do
        :external -> "null"
        :auto_local -> "m"
      end

    {"if (!Interpreter.isNativeRecordAccessible(#{src}, #{module})) #{jump}", new_context}
  end

  # Reads one field. Fail 0 (a body read) raises badrecord or badfield from the function's own
  # frame. A fail label (a guard read) jumps on any failure. The value is read before the
  # destination is written, since the destination may be the source register.
  def encode({:test, :get_record_field, {:f, label}, src, id, {:atom, field}, dst}, context) do
    {src, src_context} = Context.operand(context, src)
    {dst, dst_context} = Context.operand(src_context, dst)
    {{module, name}, id_context} = record_id(id, dst_context)
    args = "#{src}, #{module}, #{name}, #{string(field)}"

    case label do
      0 ->
        {[
           Context.location_js(context),
           "#{dst} = Interpreter.getNativeRecordField(#{args}, true);"
         ], id_context}

      _label ->
        {jump, new_context} = Context.jump(id_context, label)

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

  # Creates (no source) or updates a record. Fail 0 raises badrecord, badfield or novalue from the
  # function's own frame. A fail label jumps on any of them: erlc emits one in place of a try whose
  # catch ignores the error. The values are read before the destination is written, since the
  # destination may be the source register. With a fail label it's written only on success, since the
  # code at the label may read the register's old value.
  def encode({:put_record, {:f, label}, id, src, dst, {:list, fields_values}}, context) do
    {fields, values} =
      fields_values
      |> Enum.chunk_every(2)
      |> Enum.map(fn [{:atom, field}, value] -> {string(field), value} end)
      |> Enum.unzip()

    {value_operands, values_context} =
      Enum.map_reduce(values, context, &Context.operand(&2, &1))

    {call, call_context} = put_record_call(id, src, values_context)
    {dst, dst_context} = Context.operand(call_context, dst)
    args = "[#{Enum.join(fields, ", ")}], [#{Enum.join(value_operands, ", ")}]"

    case label do
      0 ->
        {[Context.location_js(context), "#{dst} = #{call}#{args}, true);"], dst_context}

      _label ->
        {jump, new_context} = Context.jump(dst_context, label)

        {"{\nconst v = #{call}#{args}, false);\nif (v === undefined) #{jump}\n#{dst} = v;\n}",
         new_context}
    end
  end

  # The module and name args of a field read: an external id checks both, a local one only the
  # name, the anonymous one neither.
  defp record_id({:literal, {module, name}}, context),
    do: {{string(module), string(name)}, Context.put_call(context, {:records, module})}

  defp record_id({:atom, :_}, context), do: {{"null", "null"}, context}
  defp record_id({:atom, name}, context), do: {{"null", string(name)}, context}

  # The call a put_record compiles to, up to its field names and values: a create without a source
  # (a local one in the current module, an external one checking the export), an update with one.
  defp put_record_call({:atom, name}, nil, context) do
    {"Interpreter.createNativeRecord(m, #{string(name)}, false, ",
     Context.put_call(context, {:records, context.module})}
  end

  defp put_record_call({:literal, {module, name}}, nil, context) do
    {"Interpreter.createNativeRecord(#{string(module)}, #{string(name)}, true, ",
     Context.put_call(context, {:records, module})}
  end

  defp put_record_call(id, src, context) do
    {_names, id_context} = record_id(id, context)
    {src, new_context} = Context.operand(id_context, src)
    {"Interpreter.updateNativeRecord(#{src}, ", new_context}
  end

  defp string(atom) do
    atom
    |> Atom.to_string()
    |> Encoder.encode_as_string()
  end
end
