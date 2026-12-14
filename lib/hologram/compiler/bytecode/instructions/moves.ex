defmodule Hologram.Compiler.Bytecode.Instructions.Moves do
  @moduledoc false

  # Moves, type tests, jumps and select_val (#2278).

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Context
  alias Hologram.Compiler.Encoder

  # The JS predicate of each one-operand type test, with $ standing for the operand.
  # Improper lists are lists too, so a nonempty list is any list but [].
  @type_tests %{
    is_atom: "Type.isAtom($)",
    is_binary: "Type.isBinary($)",
    is_bitstr: "Type.isBitstring($)",
    is_boolean: "Type.isBoolean($)",
    is_float: "Type.isFloat($)",
    is_function: "Type.isAnonymousFunction($)",
    is_integer: "Type.isInteger($)",
    is_list: "Type.isList($)",
    is_map: "Type.isMap($)",
    is_nil: "Type.isEmptyList($)",
    is_nonempty_list: "Type.isList($) && !Type.isEmptyList($)",
    is_number: "Type.isNumber($)",
    is_pid: "Type.isPid($)",
    is_port: "Type.isPort($)",
    is_reference: "Type.isReference($)",
    is_tuple: "Type.isTuple($)"
  }

  @tests Map.keys(@type_tests) ++ [:is_function2, :is_tagged_tuple, :test_arity]

  @doc """
  Returns the instruction keys this family encodes.
  """
  @spec instructions() :: [atom | {atom, atom}]
  def instructions, do: [:move, :swap, :jump | Enum.map(@tests, &{:test, &1})]

  @doc """
  Returns the JS of the given instruction.
  """
  @spec encode(BeamFile.instruction(), Context.t()) :: {iodata, Context.t()}
  def encode(instruction, context)

  def encode({:move, src, dst}, context) do
    {[src, dst], new_context} = operands(context, [src, dst])
    {"#{dst} = #{src};", new_context}
  end

  def encode({:swap, a, b}, context) do
    {[a, b], new_context} = operands(context, [a, b])
    {"{const t = #{a}; #{a} = #{b}; #{b} = t;}", new_context}
  end

  def encode({:jump, {:f, label}}, context), do: Context.jump(context, label)

  def encode({:test, name, {:f, label}, args}, context) do
    {condition, condition_context} = condition(name, args, context)
    {jump, new_context} = Context.jump(condition_context, label)
    {"if (!(#{condition})) #{jump}", new_context}
  end

  defp condition(name, [arg], context) when is_map_key(@type_tests, name) do
    {js, new_context} = Context.operand(context, arg)
    {String.replace(@type_tests[name], "$", js), new_context}
  end

  defp condition(:is_function2, [fun, {:integer, arity}], context) do
    {fun, new_context} = Context.operand(context, fun)
    {"Type.isAnonymousFunction(#{fun}) && #{fun}.arity === #{arity}", new_context}
  end

  # A non-integer arity fails the test, as it does in a guard.
  defp condition(:is_function2, [fun, arity], context) do
    {[fun, arity], new_context} = operands(context, [fun, arity])

    {"Type.isAnonymousFunction(#{fun}) && Type.isInteger(#{arity}) && " <>
       "#{fun}.arity === Type.integerToNumber(#{arity})", new_context}
  end

  # The validator guarantees a tuple here.
  defp condition(:test_arity, [tuple, size], context) do
    {tuple, new_context} = Context.operand(context, tuple)
    {"Type.tupleSize(#{tuple}) === #{size}", new_context}
  end

  defp condition(:is_tagged_tuple, [term, size, {:atom, tag}], context) do
    {term, new_context} = Context.operand(context, term)

    tag_js =
      tag
      |> Atom.to_string()
      |> Encoder.encode_as_string()

    {"Type.isRecordTuple(#{term}, #{tag_js}, #{size})", new_context}
  end

  defp operands(context, operands),
    do: Enum.map_reduce(operands, context, &Context.operand(&2, &1))
end
