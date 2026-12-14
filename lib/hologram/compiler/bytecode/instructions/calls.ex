defmodule Hologram.Compiler.Bytecode.Instructions.Calls do
  @moduledoc false

  # Calls, returns and BIFs (#2279).

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Context
  alias Hologram.Compiler.Encoder

  # Registers are JS locals of the function, so a frame needs no setup, and no GC accounting is
  # kept.
  @no_ops [
    :allocate,
    :allocate_heap,
    :allocate_heap_zero,
    :allocate_zero,
    :deallocate,
    :init_yregs,
    :test_heap
  ]

  @doc """
  Returns the instruction keys this family encodes.
  """
  @spec instructions() :: [atom | {atom, atom}]
  def instructions do
    [
      :return,
      :call,
      :call_last,
      :call_only,
      :call_ext,
      :call_ext_last,
      :call_ext_only,
      :apply,
      :apply_last,
      :trim | @no_ops
    ]
  end

  @doc """
  Returns the JS of the given instruction.
  """
  @spec encode(BeamFile.instruction(), Context.t()) :: {iodata, Context.t()}
  def encode(instruction, context)

  def encode(:return, context) do
    {x0, new_context} = Context.register(context, {:x, 0})
    {"return #{x0};", new_context}
  end

  def encode({:call, _arity, mfa}, context) do
    {target, target_context} = local_target(context, mfa)
    {x0, new_context} = Context.register(target_context, {:x, 0})
    {[location_js(context), x0, " = ", target, ";"], new_context}
  end

  def encode({:call_last, arity, mfa, _dealloc}, context),
    do: encode({:call_only, arity, mfa}, context)

  # The args are already in x0..x(a-1), so a tail call to the function itself jumps back to its
  # entry, which keeps self-recursive loops from growing the JS stack.
  def encode(
        {:call_only, _arity, {module, name, arity}},
        %Context{
          module: module,
          function: name,
          arity: arity,
          entry: entry
        } = context
      ),
      do: Context.jump(context, entry)

  def encode({:call_only, _arity, mfa}, context) do
    {target, new_context} = local_target(context, mfa)
    {[location_js(context), "return ", target, ";"], new_context}
  end

  def encode({:call_ext, _arity, {:extfunc, module, name, arity}}, context) do
    {args, args_context} = args(context, arity)
    {x0, new_context} = Context.register(args_context, {:x, 0})

    {[location_js(context), x0, " = ", external_target(module, name, arity, args), ";"],
     new_context}
  end

  def encode({:call_ext_last, arity, mfa, _dealloc}, context),
    do: encode({:call_ext_only, arity, mfa}, context)

  def encode({:call_ext_only, _arity, {:extfunc, module, name, arity}}, context) do
    {args, new_context} = args(context, arity)

    {[location_js(context), "return ", external_target(module, name, arity, args), ";"],
     new_context}
  end

  # The hand-written apply/3 gives the BEAM's badarg and undef errors and checks exports.
  def encode({:apply, arity}, context) do
    {target, target_context} = apply_target(context, arity)
    {x0, new_context} = Context.register(target_context, {:x, 0})
    {[location_js(context), x0, " = ", target, ";"], new_context}
  end

  def encode({:apply_last, arity, _dealloc}, context) do
    {target, new_context} = apply_target(context, arity)
    {[location_js(context), "return ", target, ";"], new_context}
  end

  # Every source index is above its target, so copying in ascending order is safe.
  def encode({:trim, n, remaining}, context) do
    {statements, new_context} =
      Enum.map_reduce(0..(remaining - 1)//1, context, fn i, acc ->
        {dst, dst_context} = Context.register(acc, {:y, i})
        {src, new_acc} = Context.register(dst_context, {:y, n + i})
        {"#{dst} = #{src};", new_acc}
      end)

    {Enum.intersperse(statements, " "), new_context}
  end

  def encode(instruction, context)
      when is_tuple(instruction) and elem(instruction, 0) in @no_ops,
      do: {[], context}

  # A local function the BEAM implements in C has no JS name, so it's called through the module
  # proxy, like an external function.
  defp local_target(context, {module, name, arity}) do
    {args, new_context} = args(context, arity)

    if Map.has_key?(context.functions, {name, arity}) do
      {"#{Context.local_function(context, {module, name, arity})}(#{args})", new_context}
    else
      {external_target(module, name, arity, args), new_context}
    end
  end

  # The args are in x0..x(n-1), the module in x(n) and the function in x(n+1).
  defp apply_target(context, arity) do
    {args, args_context} = args(context, arity)
    {module, module_context} = Context.register(args_context, {:x, arity})
    {name, new_context} = Context.register(module_context, {:x, arity + 1})

    {~s/Erlang["apply\/3"](#{module}, #{name}, Type.list([#{args}]))/, new_context}
  end

  defp external_target(module, name, arity, args) do
    "#{Encoder.encode_as_class_name(module)}[#{Encoder.encode_as_string("#{name}/#{arity}")}](#{args})"
  end

  defp args(context, arity) do
    {names, new_context} =
      Enum.map_reduce(0..(arity - 1)//1, context, &Context.register(&2, {:x, &1}))

    {Enum.join(names, ", "), new_context}
  end

  defp location_js(%Context{location: nil}), do: []

  defp location_js(%Context{location: {file, line}}) do
    file_js =
      file
      |> List.to_string()
      |> Encoder.encode_as_string()

    "Interpreter.setFrameLocation(#{file_js}, #{line});\n"
  end
end
