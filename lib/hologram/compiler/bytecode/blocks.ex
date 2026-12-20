defmodule Hologram.Compiler.Bytecode.Blocks do
  @moduledoc false

  # The ways the code of a pausable function ends a block of the scheduler loop. See "Pausable
  # functions" in the docs of Hologram.Compiler.Bytecode, and assets/js/erts/scheduler.mjs for the
  # rules blocks follow.

  alias Hologram.Compiler.Bytecode.Context

  @doc """
  Returns the JS of a call that enters the callee's block and goes on in another block after it. The
  args must be in `X` already. `callee` names the call in an error, like "the fun call".

  Raises `ArgumentError` when the call is reached with different frame sizes.
  """
  @spec split_call(Context.t(), String.t(), String.t()) :: {iodata, Context.t()}
  def split_call(context, entry_js, callee) do
    {push_js, restore_js, new_context} = split(context, callee)

    {[push_js, " return ", entry_js, ";\n", restore_js], new_context}
  end

  @doc """
  Returns the JS of a call whose target is known only at run time. `target_js` holds the JS of the
  three ways to call it:

    * `:call` - the scheduler's call, like `$.callFun(...)`, which ends the block whether the target
      can pause or not
    * `:entry` - gives the target's entry block, with the args written to `X`, or null when the
      target can't pause or the call is a bad one
    * `:plain` - the call of a plain function

  Raises `ArgumentError` when the call is reached with different frame sizes.
  """
  @spec split_dynamic_call(
          Context.t(),
          %{call: String.t(), entry: String.t(), plain: String.t()},
          String.t()
        ) :: {iodata, Context.t()}
  def split_dynamic_call(context, target_js, callee)

  # An error the plain call raises goes to the function's own JS try, which would find what was
  # pushed for the call still on the stack. So nothing is pushed before the entry block is known, and
  # the plain call goes on in the same block, after the code that pops what was saved.
  def split_dynamic_call(%Context{catches?: true} = context, target_js, callee) do
    {push_js, restore_js, split_context} = split(context, callee)
    {label, label_context} = Context.new_label(split_context)
    {jump_js, new_context} = Context.jump(label_context, label)

    js = [
      "{ const next = #{target_js.entry}; if (next !== null) { ",
      push_js,
      " return next; } }\nx0 = #{target_js.plain};\n",
      jump_js,
      "\n",
      restore_js,
      "\ncase #{label}:"
    ]

    {js, new_context}
  end

  def split_dynamic_call(context, target_js, callee),
    do: split_call(context, target_js.call, callee)

  @doc """
  Returns the JS of a tail call that enters the callee's block. The args must be in `X` already.
  """
  @spec tail_call_js(String.t()) :: String.t()
  def tail_call_js(entry_js), do: "$.dropFrame(); return #{entry_js};"

  @doc """
  Returns the JS that makes the process wait for a message, and then goes on at the given label of
  the function in another block.

  Raises `ArgumentError` when the wait is reached with different frame sizes.
  """
  @spec wait(Context.t(), pos_integer) :: {iodata, Context.t()}
  def wait(context, loop_label) do
    # Not a resume label, because no callee raises into the function while it waits.
    {label, label_context} = Context.new_label(context)
    {saved, saved_context} = saved(label_context, "the receive")
    {jump_js, new_context} = Context.jump(saved_context, loop_label)

    # The scheduler is given the label itself, as the next block to run when a message arrives.
    js = [
      "S.push(",
      Enum.map(saved, &[&1, ", "]),
      "p); return $.waitForMessage(#{label});\ncase #{label}:",
      restore_js(saved),
      "\n",
      jump_js
    ]

    {js, new_context}
  end

  # The y registers of the stack frame go on the process's stack, under the function itself (p) and
  # the label it goes on at after the call. That block starts at the case after the return, with the
  # result already in x0, which every block declares from X[0].
  #
  # In a function with a try or a catch, the innermost active handler goes under them. When the
  # callee raises, the scheduler runs the function at the same label with the error, which is thrown
  # again once everything is restored, so the function's catch block treats it like an error of a
  # plain call.
  defp split(context, callee) do
    {label, label_context} = Context.resume_label(context)

    {saved, saved_context} = saved(label_context, callee)
    rethrow_js = if context.catches?, do: "\nif (thrown !== undefined) throw thrown;", else: []

    {_x0, new_context} = Context.register(saved_context, {:x, 0})

    push_js = ["S.push(", Enum.map(saved, &[&1, ", "]), "p, #{label});"]

    {push_js, ["case #{label}:", restore_js(saved), rethrow_js], new_context}
  end

  # The JS locals the function needs after it leaves the current block, in the order they're pushed.
  defp saved(context, callee) do
    {registers, new_context} =
      Enum.map_reduce(
        0..(frame_size!(context, callee) - 1)//1,
        context,
        &Context.register(&2, {:y, &1})
      )

    {if(context.catches?, do: ["handler" | registers], else: registers), new_context}
  end

  defp restore_js(saved) do
    saved
    |> Enum.reverse()
    |> Enum.map(&"\n#{&1} = S.pop();")
  end

  # A call the frame size pass doesn't reach never runs.
  defp frame_size!(%Context{frame_size: nil}, _callee), do: 0

  defp frame_size!(%Context{frame_size: :ambiguous} = context, callee) do
    raise ArgumentError,
          "#{callee} in " <>
            "#{Exception.format_mfa(context.module, context.function, context.arity)} " <>
            "is reached with different frame sizes"
  end

  defp frame_size!(%Context{frame_size: size}, _callee), do: size
end
