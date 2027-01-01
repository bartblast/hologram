defmodule Hologram.Compiler.Bytecode.Instructions.Funs do
  @moduledoc false

  # Funs (#2283).

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Blocks
  alias Hologram.Compiler.Bytecode.Context
  alias Hologram.Compiler.JsCode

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
  # lambda's arity minus the env size, which Type.compiledFunctionOf() takes from the lambda's
  # definition. The definition holds the new uniq, the module's MD5 for most lambdas (see
  # Context.new_uniq/2), so it's interned here for the constants block. Making a fun can't fail, so
  # no location is written.
  def encode(
        {:make_fun3, {module, name, total_arity} = mfa, index, old_uniq, dst, {:list, env}},
        context
      ) do
    new_uniq_context =
      context
      |> Context.put_alias(module)
      |> intern_new_uniq({name, total_arity})

    {env_js, env_context} = Enum.map_reduce(env, new_uniq_context, &Context.operand(&2, &1))
    {dst, dst_context} = Context.operand(env_context, dst)
    {lambda_js, lambda_context} = lambda(dst_context, mfa)

    {definition, new_context} =
      Context.put_lambda(lambda_context, {name, total_arity, index, old_uniq}, lambda_js)

    async_lambda_js =
      case async_lambda(new_context, mfa) do
        nil -> ""
        js -> ", #{js}"
      end

    {"#{dst} = Type.compiledFunctionOf(#{definition}, [#{Enum.join(env_js, ", ")}]" <>
       "#{async_lambda_js});", new_context}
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

  # In pausable code the scheduler makes the call: it enters a fun that can pause through its loop,
  # and calls any other fun as plain code does.
  defp encode_call(%Context{mode: :pausable} = context, fun, arity) do
    {args_js, args_context} = call_args_js(context, fun, arity)

    target_js = %{
      call: "$.callFun(#{args_js})",
      entry: "$.funEntry(#{args_js})",
      plain: "Interpreter.callFun(#{args_js})"
    }

    {js, new_context} = Blocks.split_dynamic_call(args_context, target_js, "the fun call")

    {[Context.location_js(context), js], new_context}
  end

  # Waiting code runs the fun's waiting version and waits for it.
  defp encode_call(context, fun, arity) do
    function =
      if context.mode == :waiting,
        do: "Interpreter.asyncCallAnonymousFunction",
        else: "Interpreter.callFun"

    {args_js, args_context} = call_args_js(context, fun, arity)
    call = "#{function}(#{args_js})"
    {x0, new_context} = Context.register(args_context, {:x, 0})

    {[Context.location_js(context), "#{x0} = #{Context.maybe_await(context, call)};"],
     new_context}
  end

  defp encode_tail_call(%Context{mode: :pausable} = context, fun, arity) do
    {args_js, new_context} = call_args_js(context, fun, arity)

    {[Context.location_js(context), "return $.callFunLast(", args_js, ");"], new_context}
  end

  defp encode_tail_call(context, fun, arity) do
    function =
      if context.mode == :waiting,
        do: "Interpreter.asyncCallFunLast",
        else: "Interpreter.callFunLast"

    {args_js, new_context} = call_args_js(context, fun, arity)
    result = Context.maybe_await(context, "#{function}(#{args_js})")

    {[Context.location_js(context), Context.return_js(context, result)], new_context}
  end

  # The args of the runtime function that calls the fun.
  defp call_args_js(context, fun, arity) do
    {fun, fun_context} = Context.operand(context, fun)

    {args, args_context} =
      Enum.map_reduce(0..(arity - 1)//1, fun_context, &Context.register(&2, {:x, &1}))

    {"#{fun}, [#{Enum.join(args, ", ")}]", Context.put_call(args_context, :callback)}
  end

  # A fun made in waiting code carries the waiting version of its lambda, which a waiting fun call
  # runs: the lambda's copy, or for a function left out of the output, its waiting version looked
  # up at call time. A lambda in the output without a copy has none to carry: its function is in the
  # async set, or never waits. The registered lambda stays the plain one either way, so a fun made
  # in plain code or restored from its saved form can't wait.
  defp async_lambda(%Context{mode: mode}, _mfa) when mode in [:pausable, :plain], do: nil

  defp async_lambda(context, {module, name, arity}) do
    if Map.has_key?(context.functions, {name, arity}) do
      Context.copy_function(context, {name, arity})
    else
      name_js =
        name
        |> Atom.to_string()
        |> JsCode.encode_as_string()

      class = JsCode.encode_as_class_name(module)

      "(...args) => Interpreter.waitingFunction(#{class}, #{name_js}, #{arity})(...args)"
    end
  end

  # A context without an MD5 (a BeamFile built by hand) has no new uniq.
  defp intern_new_uniq(context, lambda) do
    case Context.new_uniq(context, lambda) do
      nil ->
        context

      new_uniq ->
        {_new_uniq_js, new_context} = Context.constant(context, new_uniq)
        new_context
    end
  end

  # A function left out of the output (implemented in C, skipped or in another bundle) has no JS
  # name, so its proxy entry is read at call time. A hand port that waits for a promise needs an
  # entry block, so a fun of it can wait too: a block that goes on at the port's own one.
  defp lambda(context, {module, name, arity} = mfa) do
    if Map.has_key?(context.functions, {name, arity}) do
      {Context.local_function(context, mfa), Context.put_call(context, {:local, {name, arity}})}
    else
      key = JsCode.encode_as_string("#{name}/#{arity}")
      function = "#{JsCode.encode_as_class_name(module)}[#{key}]"
      wrapper = "(...args) => #{function}(...args)"

      js =
        if Context.waiting_port?(context, mfa),
          do: "Object.assign(#{wrapper}, {entry: () => #{function}.entry})",
          else: wrapper

      {js, Context.put_call(context, mfa)}
    end
  end
end
