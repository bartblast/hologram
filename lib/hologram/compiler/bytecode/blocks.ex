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
    {push_js, restore_js, _saved?, new_context} = split(context, callee)

    {[push_js, " return ", entry_js, ";\n", restore_js], new_context}
  end

  @doc """
  Returns the JS of a call whose target is known only at run time. `entry_js` gives the target's
  entry block, with the args written to `X`, or null when the target can't pause or the call is a bad
  one. With null, `call_js`, the call of a plain function, runs in the same block.

  Raises `ArgumentError` when the call is reached with different frame sizes.
  """
  @spec split_dynamic_call(Context.t(), String.t(), iodata, String.t()) :: {iodata, Context.t()}
  def split_dynamic_call(context, entry_js, call_js, callee) do
    {push_js, restore_js, saved?, split_context} = split(context, callee)
    direct_js = [enter_js(entry_js, push_js), "x0 = ", call_js, ";\n"]

    # The plain call pushed nothing, so it goes on after the code that pops what was saved.
    if saved? do
      {label, label_context} = Context.new_label(split_context)
      {jump_js, new_context} = Context.jump(label_context, label)
      {[direct_js, jump_js, "\n", restore_js, "\ncase #{label}:"], new_context}
    else
      {[direct_js, restore_js], split_context}
    end
  end

  @doc """
  Returns the JS of a tail call that enters the callee's block. The args must be in `X` already.
  """
  @spec tail_call_js(String.t()) :: String.t()
  def tail_call_js(entry_js), do: "$.dropFrame(); return #{entry_js};"

  @doc """
  Returns the JS that makes a tail call whose target is known only at run time when the target has an
  entry block (see `split_dynamic_call/4`). The code of the plain tail call has to follow it.
  """
  @spec dynamic_tail_call_js(String.t()) :: String.t()
  def dynamic_tail_call_js(entry_js), do: enter_js(entry_js, "$.dropFrame();")

  @doc """
  Returns the JS that makes the process wait for a message, and then goes on at the given label of
  the function in another block.

  Raises `ArgumentError` when the wait is reached with different frame sizes.
  """
  @spec wait(Context.t(), pos_integer) :: {iodata, Context.t()}
  def wait(context, loop_label) do
    {label, label_context} = Context.resume_label(context)
    {saved, saved_context} = saved(label_context, "the receive")
    {jump_js, new_context} = Context.jump(saved_context, loop_label)

    push_js = if saved == [], do: [], else: ["S.push(", Enum.intersperse(saved, ", "), "); "]

    # The scheduler runs the block itself when a message arrives, so it isn't pushed, and no callee
    # can raise into it.
    js = [
      push_js,
      "return $.waitForMessage(",
      Context.resume_block(context, label),
      ");\ncase #{label}:",
      restore_js(saved),
      "\n",
      jump_js
    ]

    {js, new_context}
  end

  # The entry block is asked for first, since nothing may be pushed or dropped for a plain call.
  defp enter_js(entry_js, before_js) do
    IO.iodata_to_binary([
      "{ const next = #{entry_js}; if (next !== null) { ",
      before_js,
      " return next; } }\n"
    ])
  end

  # The y registers of the stack frame go on the process's stack, under the block that goes on after
  # the call. That block starts at the case after the return, with the result already in x0, which
  # every block declares from X[0].
  #
  # In a function with a try or a catch, the innermost active handler goes under them. When the
  # callee raises, the scheduler runs the same block with the error, which is thrown again once
  # everything is restored, so the function's catch block treats it like an error of a plain call.
  defp split(context, callee) do
    {label, label_context} = Context.resume_label(context)

    {saved, saved_context} = saved(label_context, callee)
    rethrow_js = if context.catches?, do: "\nif (thrown !== undefined) throw thrown;", else: []

    {_x0, new_context} = Context.register(saved_context, {:x, 0})

    push_js = [
      "S.push(",
      Enum.map(saved, &[&1, ", "]),
      Context.resume_block(context, label),
      ");"
    ]

    {push_js, ["case #{label}:", restore_js(saved), rethrow_js], saved != [], new_context}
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
