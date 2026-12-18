defmodule Hologram.Compiler.Bytecode.Instructions.Funs do
  @moduledoc false

  # Funs (#2283).

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Context
  alias Hologram.Compiler.Encoder

  @doc """
  Returns the instruction keys this family encodes.
  """
  @spec instructions() :: [atom | {atom, atom}]
  def instructions, do: [:make_fun3, :call_fun, :call_fun2, :call_fun_last, :call_fun2_last]

  @doc """
  Returns the JS of the given instruction.
  """
  @spec encode(BeamFile.instruction(), Context.t()) :: {iodata, Context.t()}
  def encode(instruction, context)

  # The lambda takes the fun's args followed by the env values, so the fun's arity is the
  # lambda's arity minus the env size. Making a fun can't fail, so no location is written.
  def encode(
        {:make_fun3, {module, name, total_arity} = mfa, index, old_uniq, dst, {:list, env}},
        context
      ) do
    {module_js, module_context} = Context.constant(context, module)
    {new_uniq_js, new_uniq_context} = new_uniq(module_context)
    {env_js, env_context} = Enum.map_reduce(env, new_uniq_context, &Context.operand(&2, &1))
    {dst, dst_context} = Context.operand(env_context, dst)
    {lambda_js, lambda_context} = lambda(dst_context, mfa)

    new_context =
      Context.put_lambda(lambda_context, {name, total_arity, index, old_uniq}, lambda_js)

    name_js =
      name
      |> Atom.to_string()
      |> Encoder.encode_as_string()

    js =
      "#{dst} = Type.compiledFunction(#{module_js}, #{name_js}, #{total_arity - length(env)}, " <>
        "#{index}, #{old_uniq}, [#{Enum.join(env_js, ", ")}], #{lambda_js}#{new_uniq_js});"

    {js, new_context}
  end

  # The fun is in x(arity).
  def encode({:call_fun, arity}, context), do: encode_call(context, {:x, arity}, arity)

  # Every tag is compiled the same way: a {f, label} tag only tells the fun is that lambda.
  def encode({:call_fun2, _tag, arity, fun}, context), do: encode_call(context, fun, arity)

  # The pseudo-instructions the layout makes of a fun call followed by deallocate and return.
  # callFunLast() hides the caller's frame itself, after checking the call, since the BEAM keeps
  # it when the fun can't take the args.
  def encode({:call_fun_last, arity}, context),
    do: encode_tail_call(context, {:x, arity}, arity)

  def encode({:call_fun2_last, _tag, arity, fun}, context),
    do: encode_tail_call(context, fun, arity)

  defp encode_call(context, fun, arity) do
    {call, args_context} = call_js(context, "callFun", fun, arity)
    {x0, new_context} = Context.register(args_context, {:x, 0})
    {[Context.location_js(context), "#{x0} = #{call};"], new_context}
  end

  defp encode_tail_call(context, fun, arity) do
    {call, new_context} = call_js(context, "callFunLast", fun, arity)
    {[Context.location_js(context), "return #{call};"], new_context}
  end

  defp call_js(context, function, fun, arity) do
    {fun, fun_context} = Context.operand(context, fun)

    {args, args_context} =
      Enum.map_reduce(0..(arity - 1)//1, fun_context, &Context.register(&2, {:x, &1}))

    {"Interpreter.#{function}(#{fun}, [#{Enum.join(args, ", ")}])",
     Context.put_call(args_context, :callback)}
  end

  # The fun's new_uniq is the module's MD5, interned as a binary constant and passed as the last
  # arg. A context without an MD5 (a BeamFile built by hand) passes none.
  defp new_uniq(%Context{md5: nil} = context), do: {"", context}

  defp new_uniq(%Context{md5: md5} = context) do
    {md5_js, new_context} = Context.constant(context, md5)
    {", #{md5_js}", new_context}
  end

  # A function left out of the output (implemented in C or skipped) has no JS name, so its proxy
  # entry is read at call time.
  defp lambda(context, {module, name, arity} = mfa) do
    if Map.has_key?(context.functions, {name, arity}) do
      {Context.local_function(context, mfa), Context.put_call(context, {:local, {name, arity}})}
    else
      key = Encoder.encode_as_string("#{name}/#{arity}")

      {"(...args) => #{Encoder.encode_as_class_name(module)}[#{key}](...args)",
       Context.put_call(context, mfa)}
    end
  end
end
