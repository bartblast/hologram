defmodule Hologram.Compiler.Bytecode.Instructions.Funs do
  @moduledoc false

  # Funs (#2283).

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Blocks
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
    optional_js = optional_args_js([new_uniq_js, "null", async_lambda_js(lambda_context, mfa)])

    new_context =
      Context.put_lambda(lambda_context, {name, total_arity, index, old_uniq}, lambda_js)

    name_js =
      name
      |> Atom.to_string()
      |> Encoder.encode_as_string()

    js =
      "#{dst} = Type.compiledFunction(#{module_js}, #{name_js}, #{total_arity - length(env)}, " <>
        "#{index}, #{old_uniq}, [#{Enum.join(env_js, ", ")}], #{lambda_js}#{optional_js});"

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

  # Pausable code enters a fun that can pause through the scheduler loop, and calls any other fun, and
  # a term that can't be called, as plain code does.
  defp encode_call(%Context{mode: :pausable} = context, fun, arity) do
    {call_js, call_context} = call_js(context, "Interpreter.callFun", fun, arity)
    {entry_js, entry_context} = call_js(call_context, "$.funEntry", fun, arity)

    {js, new_context} =
      Blocks.split_dynamic_call(entry_context, entry_js, call_js, "the fun call")

    {[Context.location_js(context), js], new_context}
  end

  # Waiting code runs the fun's waiting version and waits for it.
  defp encode_call(context, fun, arity) do
    function =
      if context.mode == :waiting,
        do: "Interpreter.asyncCallAnonymousFunction",
        else: "Interpreter.callFun"

    {call, args_context} = call_js(context, function, fun, arity)
    {x0, new_context} = Context.register(args_context, {:x, 0})

    {[Context.location_js(context), "#{x0} = #{Context.maybe_await(context, call)};"],
     new_context}
  end

  defp encode_tail_call(%Context{mode: :pausable} = context, fun, arity) do
    {call_js, call_context} = call_js(context, "Interpreter.callFunLast", fun, arity)
    {entry_js, new_context} = call_js(call_context, "$.funEntry", fun, arity)

    {[
       Blocks.dynamic_tail_call_js(entry_js),
       Context.location_js(context),
       Context.return_js(context, call_js)
     ], new_context}
  end

  defp encode_tail_call(context, fun, arity) do
    function =
      if context.mode == :waiting,
        do: "Interpreter.asyncCallFunLast",
        else: "Interpreter.callFunLast"

    {call, new_context} = call_js(context, function, fun, arity)
    result = Context.maybe_await(context, call)

    {[Context.location_js(context), Context.return_js(context, result)], new_context}
  end

  defp call_js(context, function, fun, arity) do
    {fun, fun_context} = Context.operand(context, fun)

    {args, args_context} =
      Enum.map_reduce(0..(arity - 1)//1, fun_context, &Context.register(&2, {:x, &1}))

    {"#{function}(#{fun}, [#{Enum.join(args, ", ")}])", Context.put_call(args_context, :callback)}
  end

  # A fun made in waiting code carries the waiting version of its lambda, which a waiting fun call
  # runs: the lambda's copy, or for a function left out of the output, its waiting version looked
  # up at call time. A lambda in the output without a copy has none to carry: its function is in the
  # async set, or never waits. The registered lambda stays the plain one either way, so a fun made
  # in plain code or restored from its saved form can't wait.
  defp async_lambda_js(%Context{mode: mode}, _mfa) when mode in [:pausable, :plain], do: "null"

  defp async_lambda_js(context, {module, name, arity}) do
    if Map.has_key?(context.functions, {name, arity}) do
      Context.copy_function(context, {name, arity}) || "null"
    else
      name_js =
        name
        |> Atom.to_string()
        |> Encoder.encode_as_string()

      class = Encoder.encode_as_class_name(module)

      "(...args) => Interpreter.waitingFunction(#{class}, #{name_js}, #{arity})(...args)"
    end
  end

  # The fun's new_uniq is the module's MD5, interned as a binary constant. A context without an MD5
  # (a BeamFile built by hand) passes null.
  defp new_uniq(%Context{md5: nil} = context), do: {"null", context}

  defp new_uniq(%Context{md5: md5} = context), do: Context.constant(context, md5)

  # The args of Type.compiledFunction() after the lambda (new uniq, old index and waiting lambda),
  # without the trailing nulls their defaults give.
  defp optional_args_js(args_js) do
    args_js
    |> Enum.reverse()
    |> Enum.drop_while(&(&1 == "null"))
    |> Enum.reverse()
    |> Enum.map_join(&", #{&1}")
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
